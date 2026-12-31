import AppKit
import Combine
import Foundation
import UserNotifications
import os.log

@MainActor
final class SpeechTranscriptionService: ObservableObject {
    nonisolated private static let logger = Logger(
        subsystem: Bundle.main.bundleIdentifier ?? "NewNet",
        category: "SpeechTranscription"
    )

    @Published var isEnabled: Bool = false {
        didSet {
            guard oldValue != isEnabled else { return }
            applyEnabledState()
        }
    }

    @Published private(set) var phase: SpeechTranscriptionPhase = .idle
    @Published private(set) var lastTranscript: String = ""

    private let audioLevelSubject = CurrentValueSubject<Float, Never>(0)

    var audioLevel: Float {
        audioLevelSubject.value
    }

    var audioLevelPublisher: AnyPublisher<Float, Never> {
        audioLevelSubject.eraseToAnyPublisher()
    }

    let settings: AppSettings
    let modelManager: SpeechModelManager
    let audioRecorder: any AudioRecordingControlling
    let shortcutMonitor: GlobalShortcutMonitor
    let pasteService: PasteInjectionService
    let playbackController: any PlaybackInterrupting

    private static let minimumRecordingSampleCount = 4_000 // ~0.25s at 16 kHz

    private let onFirstModelReadyNotification: @MainActor () -> Void
    private var startRecordingTask: Task<Void, Never>?
    private var activeTranscriptionTask: Task<Void, Never>?
    private var errorResetTask: Task<Void, Never>?
    private var sessionGeneration: UInt64 = 0
    private var isStartingRecording = false
    private var interruptedPlaybackSource: InterruptedPlaybackSource = .none
    private var cancellables: Set<AnyCancellable> = []

    var isSessionActive: Bool {
        isStartingRecording || phase.isRecording || phase.isTranscribing
    }

    init(
        settings: AppSettings,
        modelManager: SpeechModelManager? = nil,
        audioRecorder: (any AudioRecordingControlling)? = nil,
        shortcutMonitor: GlobalShortcutMonitor? = nil,
        pasteService: PasteInjectionService? = nil,
        playbackController: (any PlaybackInterrupting)? = nil,
        onFirstModelReadyNotification: (@MainActor () -> Void)? = nil
    ) {
        self.settings = settings
        self.modelManager = modelManager ?? SpeechModelManager()
        self.audioRecorder = audioRecorder ?? AudioRecorderService()
        self.shortcutMonitor = shortcutMonitor ?? GlobalShortcutMonitor(shortcut: settings.speechTranscriptionShortcut)
        self.pasteService = pasteService ?? PasteInjectionService()
        self.playbackController = playbackController ?? (
            RuntimeEnvironment.isRunningTests
                ? NoOpPlaybackController()
                : SystemMediaPlaybackController()
        )
        self.onFirstModelReadyNotification = onFirstModelReadyNotification ?? {
            SpeechTranscriptionService.postFirstModelReadyNotification()
        }

        self.isEnabled = settings.speechTranscriptionEnabled

        self.shortcutMonitor.onTrigger = { [weak self] in
            Task { @MainActor [weak self] in
                self?.toggleTranscription()
            }
        }

        bindDependencies()
        observeTermination()
        applyEnabledState()
    }

    deinit {
        NotificationCenter.default.removeObserver(self)
    }

    private func bindDependencies() {
        settings.$speechTranscriptionEnabled
            .sink { [weak self] enabled in
                guard let self else { return }
                if self.isEnabled != enabled {
                    self.isEnabled = enabled
                }
            }
            .store(in: &cancellables)

        settings.$speechKeepModelReady
            .dropFirst()
            .sink { [weak self] keepReady in
                self?.applyKeepModelReadyPolicy(keepReady: keepReady)
            }
            .store(in: &cancellables)

        settings.$speechTranscriptionShortcut
            .sink { [weak self] newShortcut in
                self?.shortcutMonitor.shortcut = newShortcut
            }
            .store(in: &cancellables)

        modelManager.$modelState
            .dropFirst()
            .receive(on: DispatchQueue.main)
            .sink { [weak self] state in
                guard let self else { return }
                switch state {
                case .notDownloaded, .downloading:
                    if self.settings.speechModelFirstReadyNotified {
                        self.settings.speechModelFirstReadyNotified = false
                    }
                case .ready:
                    self.applyKeepModelReadyPolicy()
                case .preparing, .failed:
                    break
                }
            }
            .store(in: &cancellables)

        modelManager.$runtimeLoadState
            .sink { [weak self] loadState in
                guard let self else { return }
                switch loadState {
                case .loaded:
                    if self.modelManager.isModelReady && !self.settings.speechModelFirstReadyNotified {
                        self.settings.speechModelFirstReadyNotified = true
                        self.onFirstModelReadyNotification()
                    }
                case .failed:
                    self.scheduleFailureAutoClear()
                case .unloaded, .loading:
                    break
                }
            }
            .store(in: &cancellables)

        audioRecorder.audioLevelPublisher
            .receive(on: DispatchQueue.main)
            .sink { [weak self] level in
                self?.audioLevelSubject.send(level)
            }
            .store(in: &cancellables)

        modelManager.objectWillChange
            .sink { [weak self] _ in self?.objectWillChange.send() }
            .store(in: &cancellables)

        shortcutMonitor.objectWillChange
            .sink { [weak self] _ in self?.objectWillChange.send() }
            .store(in: &cancellables)
    }

    private func observeTermination() {
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(handleAppWillTerminate),
            name: NSApplication.willTerminateNotification,
            object: nil
        )
    }

    @objc private func handleAppWillTerminate() {
        shutdown()
    }

    func shutdown() {
        errorResetTask?.cancel()
        errorResetTask = nil
        cancelTranscription(resumePlayback: false)
        shortcutMonitor.isEnabled = false
        modelManager.unloadFromMemory()
    }

    private func applyEnabledState() {
        if isEnabled {
            if !RuntimeEnvironment.isRunningTests {
                shortcutMonitor.isEnabled = true
            }
            applyKeepModelReadyPolicy()
        } else {
            errorResetTask?.cancel()
            errorResetTask = nil
            cancelTranscription()
            shortcutMonitor.isEnabled = false
            modelManager.unloadFromMemory()
        }
    }

    func applyKeepModelReadyPolicy(keepReady: Bool? = nil) {
        let shouldKeepReady = keepReady ?? settings.speechKeepModelReady
        guard isEnabled else {
            if !isSessionActive {
                modelManager.unloadFromMemory()
            }
            return
        }

        if shouldKeepReady {
            if modelManager.isModelReady {
                modelManager.prepareModelInMemory(prewarm: true)
            }
        } else if !isSessionActive {
            modelManager.unloadFromMemory()
        }
    }

    func toggleTranscription() {
        guard settings.speechTranscriptionEnabled || isEnabled else { return }

        switch phase {
        case .recording:
            stopAndTranscribe()
        case .transcribing:
            return
        case .idle, .completed, .error:
            guard !isStartingRecording else { return }
            startRecordingSession()
        }
    }

    func cancelTranscription(resumePlayback: Bool = true) {
        sessionGeneration &+= 1
        isStartingRecording = false
        startRecordingTask?.cancel()
        startRecordingTask = nil
        activeTranscriptionTask?.cancel()
        activeTranscriptionTask = nil

        if audioRecorder.isRecording {
            audioRecorder.cancelRecording()
        }
        audioLevelSubject.send(0)
        phase = .idle
        if resumePlayback {
            scheduleResumeInterruptedPlayback()
        } else {
            interruptedPlaybackSource = .none
        }

        if !isEnabled || !settings.speechKeepModelReady {
            modelManager.unloadFromMemory()
        }
    }

    func copyLastTranscript() {
        guard !lastTranscript.isEmpty else { return }
        pasteService.copyToClipboard(lastTranscript)
    }

    // MARK: - Recording & Transcription Flow

    private func startRecordingSession() {
        guard modelManager.isModelReady else {
            let modelName = modelManager.spec.displayName
            let message = "Download \(modelName) in Settings first."
            setErrorPhase(message)
            Self.logger.warning("Cannot start transcription: \(modelName) not downloaded")
            return
        }

        errorResetTask?.cancel()
        errorResetTask = nil
        modelManager.clearFailureStateIfNeeded()
        sessionGeneration &+= 1
        let expectedGeneration = sessionGeneration
        isStartingRecording = true

        startRecordingTask?.cancel()
        startRecordingTask = Task { @MainActor [weak self] in
            guard let self else { return }
            defer {
                if self.sessionGeneration == expectedGeneration {
                    self.isStartingRecording = false
                    self.startRecordingTask = nil
                }
            }

            let micGranted = await self.audioRecorder.requestMicrophonePermission()
            guard !Task.isCancelled, self.sessionGeneration == expectedGeneration, self.isEnabled else { return }
            guard micGranted else {
                let message = AudioRecorderError.microphonePermissionDenied.localizedDescription
                self.setErrorPhase(message)
                return
            }

            let pausedPlayback = await self.playbackController.pauseIfPlaying()
            guard !Task.isCancelled, self.sessionGeneration == expectedGeneration, self.isEnabled else {
                if pausedPlayback != .none {
                    await self.playbackController.resumeIfNeeded(pausedPlayback)
                }
                return
            }
            self.interruptedPlaybackSource = pausedPlayback

            do {
                try self.audioRecorder.startRecording()
                self.phase = .recording
                self.playCueSound(named: "Tink")

                if !self.settings.speechKeepModelReady && !self.modelManager.runtimeLoadState.isLoaded {
                    self.modelManager.prepareModelInMemory(prewarm: false)
                }
            } catch {
                await self.resumeInterruptedPlaybackIfNeeded()
                guard self.sessionGeneration == expectedGeneration else { return }
                self.setErrorPhase(error.localizedDescription)
                Self.logger.error("Failed to start audio capture: \(error.localizedDescription)")
            }
        }
    }

    private func stopAndTranscribe() {
        let samples = audioRecorder.stopRecording()
        playCueSound(named: "Pop")

        guard samples.count >= Self.minimumRecordingSampleCount else {
            sessionGeneration &+= 1
            phase = .idle
            scheduleResumeInterruptedPlayback()
            unloadModelIfNotKeptReady()
            return
        }

        sessionGeneration &+= 1
        let expectedGeneration = sessionGeneration
        phase = .transcribing

        activeTranscriptionTask?.cancel()
        activeTranscriptionTask = Task { @MainActor [weak self] in
            guard let self else { return }
            do {
                let text = try await self.modelManager.transcribeEnglish(samples: samples)
                try Task.checkCancellation()
                guard self.sessionGeneration == expectedGeneration else { return }

                if text.isEmpty {
                    self.phase = .idle
                } else {
                    self.lastTranscript = text
                    self.phase = .completed(text)

                    if self.settings.speechAutoPasteEnabled {
                        _ = self.pasteService.pasteText(text, restorePreviousClipboard: true)
                    } else {
                        self.pasteService.copyToClipboard(text)
                    }
                }
            } catch is CancellationError {
                guard self.sessionGeneration == expectedGeneration else { return }
                self.phase = .idle
            } catch {
                guard self.sessionGeneration == expectedGeneration else { return }
                self.setErrorPhase(error.localizedDescription)
                Self.logger.error("Transcription failed: \(error.localizedDescription)")
            }

            guard self.sessionGeneration == expectedGeneration else { return }
            await self.resumeInterruptedPlaybackIfNeeded()
            guard self.sessionGeneration == expectedGeneration else { return }
            self.activeTranscriptionTask = nil
            self.unloadModelIfNotKeptReady()
        }
    }

    private func scheduleResumeInterruptedPlayback() {
        let source = interruptedPlaybackSource
        interruptedPlaybackSource = .none
        guard source != .none else { return }

        let controller = playbackController
        Task { @MainActor in
            await controller.resumeIfNeeded(source)
        }
    }

    private func resumeInterruptedPlaybackIfNeeded() async {
        let source = interruptedPlaybackSource
        interruptedPlaybackSource = .none
        guard source != .none else { return }
        await playbackController.resumeIfNeeded(source)
    }

    private func unloadModelIfNotKeptReady() {
        guard !isSessionActive else { return }
        if !isEnabled || !settings.speechKeepModelReady {
            modelManager.unloadFromMemory()
        }
    }

    private func setErrorPhase(_ message: String) {
        phase = .error(message)
        scheduleFailureAutoClear()
    }

    private func scheduleFailureAutoClear() {
        errorResetTask?.cancel()
        errorResetTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(3))
            guard let self, !Task.isCancelled else { return }
            if case .error = self.phase {
                self.phase = .idle
            }
            self.modelManager.clearFailureStateIfNeeded()
        }
    }

    private func playCueSound(named name: String) {
        guard settings.speechSoundFeedbackEnabled else { return }
        guard let sound = NSSound(named: NSSound.Name(name)) else { return }
        sound.volume = 0.35
        sound.play()
    }

    private static func postFirstModelReadyNotification() {
        guard !RuntimeEnvironment.isRunningTests else { return }

        let content = UNMutableNotificationContent()
        content.title = "Speech-to-Text Ready"
        content.body = "Speech-to-text transcription is ready in NewNet."
        content.sound = .default

        let request = UNNotificationRequest(
            identifier: "newnet.speech.modelReady.\(UUID().uuidString)",
            content: content,
            trigger: nil
        )

        UNUserNotificationCenter.current().add(request) { error in
            if let error {
                logger.debug("Could not post speech-to-text ready notification: \(error.localizedDescription)")
            }
        }
    }
}
