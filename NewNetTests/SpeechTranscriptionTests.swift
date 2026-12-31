import AppKit
import Combine
import CoreGraphics
import XCTest
import zlib
@testable import NewNet

private actor MockSpeechEngine: SpeechEngineProtocol {
    var downloadCallCount = 0
    var prepareAssetsCallCount = 0
    var loadCallCount = 0
    var transcribeCallCount = 0
    var unloadCallCount = 0
    var currentlyLoadedCount = 0
    var maxConcurrentLoadedCount = 0
    var lastPrewarmFlag: Bool?
    var downloadDelayNanoseconds: UInt64 = 0
    var prepareAssetsDelayNanoseconds: UInt64 = 0
    var loadDelayNanoseconds: UInt64 = 0
    var transcribeDelayNanoseconds: UInt64 = 0
    var shouldFailLoad = false
    var shouldFailPrepareAssets = false
    var shouldSkipModelAssetCreation = false
    var transcriptToReturn = "Hello world"

    func setDownloadDelay(_ ns: UInt64) {
        downloadDelayNanoseconds = ns
    }

    func setPrepareAssetsDelay(_ ns: UInt64) {
        prepareAssetsDelayNanoseconds = ns
    }

    func setLoadDelay(_ ns: UInt64) {
        loadDelayNanoseconds = ns
    }

    func setTranscribeDelay(_ ns: UInt64) {
        transcribeDelayNanoseconds = ns
    }

    func setShouldFailLoad(_ value: Bool) {
        shouldFailLoad = value
    }

    func setShouldFailPrepareAssets(_ value: Bool) {
        shouldFailPrepareAssets = value
    }

    func setShouldSkipModelAssetCreation(_ value: Bool) {
        shouldSkipModelAssetCreation = value
    }

    func downloadModel(
        spec: SpeechModelSpec,
        storageDirectory: URL,
        onProgress: @escaping @Sendable (Double) -> Void
    ) async throws -> URL {
        downloadCallCount += 1
        onProgress(0.5)
        if downloadDelayNanoseconds > 0 {
            try await Task.sleep(nanoseconds: downloadDelayNanoseconds)
        }
        try Task.checkCancellation()

        let modelFolder = SpeechModelManager.modelFolderURL(for: spec, in: storageDirectory)
        try FileManager.default.createDirectory(at: modelFolder, withIntermediateDirectories: true)
        for archive in ["\(spec.modelFileName).gz", "\(spec.vadFileName).gz", "\(spec.paragrapherFileName).gz"] {
            try Data("mock-gz".utf8).write(to: modelFolder.appendingPathComponent(archive))
        }
        onProgress(1.0)
        return modelFolder
    }

    func prepareModelAssets(spec: SpeechModelSpec, storageDirectory: URL) async throws {
        prepareAssetsCallCount += 1
        if prepareAssetsDelayNanoseconds > 0 {
            try await Task.sleep(nanoseconds: prepareAssetsDelayNanoseconds)
        }
        try Task.checkCancellation()
        if shouldFailPrepareAssets {
            throw NSError(domain: "MockSpeechEngine", code: 2, userInfo: [NSLocalizedDescriptionKey: "Asset unpacking failed"])
        }
        if !shouldSkipModelAssetCreation {
            let modelFolder = SpeechModelManager.modelFolderURL(for: spec, in: storageDirectory)
            try FileManager.default.createDirectory(at: modelFolder, withIntermediateDirectories: true)
            for asset in [spec.modelFileName, spec.vadFileName, spec.paragrapherFileName] {
                try Data("mock-weights".utf8).write(to: modelFolder.appendingPathComponent(asset))
            }
        }
    }

    func loadModel(context: SpeechModelLoadContext) async throws {
        if currentlyLoadedCount > 0 {
            return
        }
        loadCallCount += 1
        lastPrewarmFlag = context.prewarm
        if loadDelayNanoseconds > 0 {
            try await Task.sleep(nanoseconds: loadDelayNanoseconds)
        }
        try Task.checkCancellation()
        if shouldFailLoad {
            throw NSError(domain: "MockSpeechEngine", code: 1, userInfo: [NSLocalizedDescriptionKey: "Mock load failed"])
        }
        currentlyLoadedCount += 1
        maxConcurrentLoadedCount = max(maxConcurrentLoadedCount, currentlyLoadedCount)
    }

    func transcribeEnglish(
        samples: [Float],
        context: SpeechModelLoadContext,
        onModelLoaded: (@Sendable () -> Void)? = nil
    ) async throws -> String {
        transcribeCallCount += 1
        try await loadModel(context: context)
        onModelLoaded?()
        if transcribeDelayNanoseconds > 0 {
            try await Task.sleep(nanoseconds: transcribeDelayNanoseconds)
        }
        try Task.checkCancellation()
        return transcriptToReturn
    }

    func unload() async {
        unloadCallCount += 1
        currentlyLoadedCount = 0
    }
}

@MainActor
private final class MockAudioRecorder: AudioRecordingControlling {
    var isRecording: Bool = false
    var audioLevel: Float = 0
    var authorizationStatus: MicrophoneAuthorizationStatus = .authorized
    var samplesToReturn: [Float] = Array(repeating: 0.1, count: 8_000)

    private let levelSubject = PassthroughSubject<Float, Never>()
    private let changeSubject = PassthroughSubject<Void, Never>()

    var audioLevelPublisher: AnyPublisher<Float, Never> {
        levelSubject.eraseToAnyPublisher()
    }

    var objectWillChangePublisher: AnyPublisher<Void, Never> {
        changeSubject.eraseToAnyPublisher()
    }

    func refreshAuthorizationStatus() -> MicrophoneAuthorizationStatus {
        authorizationStatus
    }

    func requestMicrophonePermission() async -> Bool {
        authorizationStatus == .authorized
    }

    func startRecording() throws {
        isRecording = true
        changeSubject.send()
    }

    func stopRecording() -> [Float] {
        isRecording = false
        changeSubject.send()
        return samplesToReturn
    }

    func cancelRecording() {
        isRecording = false
        changeSubject.send()
    }
}

@MainActor
final class SpeechTranscriptionTests: XCTestCase {
    private var testDefaults: UserDefaults!
    private var suiteName: String!
    private var tempRootDir: URL!

    override func setUp() async throws {
        try await super.setUp()
        suiteName = "test.newnet.speech.\(UUID().uuidString)"
        testDefaults = UserDefaults(suiteName: suiteName)!
        tempRootDir = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("NewNet-SpeechTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempRootDir, withIntermediateDirectories: true)
    }

    override func tearDown() async throws {
        testDefaults.removePersistentDomain(forName: suiteName)
        try? FileManager.default.removeItem(at: tempRootDir)
        try await super.tearDown()
    }

    func testSingleTinyASREnglishModelSpecAndNotBundled() {
        let spec = SpeechModelSpec.tinyASREnglish
        XCTAssertEqual(spec.id, "en-es-it-pt")
        XCTAssertEqual(spec.displayName, "TinyASR (English)")
        XCTAssertEqual(spec.languageCode, "en")
        XCTAssertEqual(spec.languageDisplayName, "English only")

        // Ensure no TinyASR model is bundled inside the app bundle
        if let resourceURL = Bundle.main.resourceURL {
            XCTAssertNil(SpeechModelManager.locateModelFolder(in: resourceURL, spec: spec))
        }
    }

    func testDefaultSettingsDisabledAndFnShortcut() {
        let settings = AppSettings(defaults: testDefaults)
        XCTAssertFalse(settings.speechTranscriptionEnabled)
        XCTAssertEqual(settings.speechTranscriptionShortcut, .functionKey)
        XCTAssertTrue(settings.speechAutoPasteEnabled)
        XCTAssertTrue(settings.speechSoundFeedbackEnabled)
        XCTAssertFalse(settings.speechKeepModelReady)

        settings.speechKeepModelReady = true
        let reloaded = AppSettings(defaults: testDefaults)
        XCTAssertTrue(reloaded.speechKeepModelReady)
    }

    func testFnShortcutOverwritesExistingFeatureAssignment() throws {
        // Pre-populate UserDefaults where another screen/feature already holds Fn
        let conflictingMap: [String: TranscriptionShortcut] = [
            "otherScreenAction": .functionKey,
            "otherNonConflictingAction": TranscriptionShortcut(
                kind: .keyCombination,
                keyCode: 8,
                modifiersRawValue: CGEventFlags.maskCommand.rawValue,
                displayName: "⌘C"
            )
        ]
        let encoded = try JSONEncoder().encode(conflictingMap)
        testDefaults.set(encoded, forKey: "settings.featureShortcuts")

        let settings = AppSettings(defaults: testDefaults)
        XCTAssertEqual(settings.speechTranscriptionShortcut, .functionKey)
        XCTAssertEqual(
            settings.featureShortcuts[AppSettings.speechToTextShortcutKey],
            .functionKey
        )
        // Conflicting Fn assignment on otherScreenAction must have been overwritten/cleared
        XCTAssertNil(settings.featureShortcuts["otherScreenAction"])
        // Non-conflicting shortcut remains intact
        XCTAssertNotNil(settings.featureShortcuts["otherNonConflictingAction"])

        // Verify explicit assignSpeechShortcut overwrites conflicts dynamically as well
        let customShortcut = TranscriptionShortcut(
            kind: .keyCombination,
            keyCode: 49,
            modifiersRawValue: CGEventFlags.maskAlternate.rawValue,
            displayName: "⌥Space"
        )
        settings.featureShortcuts["otherScreenAction"] = customShortcut
        settings.assignSpeechShortcut(customShortcut)
        XCTAssertNil(settings.featureShortcuts["otherScreenAction"])

        // Resetting back to Fn overwrites any Fn assignment on another feature
        settings.featureShortcuts["otherScreenAction"] = .functionKey
        settings.resetSpeechShortcutToDefault()
        XCTAssertEqual(settings.speechTranscriptionShortcut, .functionKey)
        XCTAssertNil(settings.featureShortcuts["otherScreenAction"])
    }

    func testShortcutMatcherFnToggleBehavior() {
        var matcher = ShortcutMatcher(shortcut: .functionKey)

        // First press & release of Fn -> start toggle
        XCTAssertEqual(
            matcher.handleEvent(
                type: .flagsChanged,
                keyCode: TranscriptionShortcut.functionKeyCode,
                flags: .maskSecondaryFn,
                isAutoRepeat: false
            ),
            .consumeOnly
        )
        XCTAssertEqual(
            matcher.handleEvent(
                type: .flagsChanged,
                keyCode: TranscriptionShortcut.functionKeyCode,
                flags: [],
                isAutoRepeat: false
            ),
            .consumeAndTrigger
        )

        // Second press & release (Apple Globe keyCode 179) -> stop toggle
        XCTAssertEqual(
            matcher.handleEvent(
                type: .flagsChanged,
                keyCode: TranscriptionShortcut.globeKeyCode,
                flags: .maskSecondaryFn,
                isAutoRepeat: false
            ),
            .consumeOnly
        )
        XCTAssertEqual(
            matcher.handleEvent(
                type: .flagsChanged,
                keyCode: TranscriptionShortcut.globeKeyCode,
                flags: [],
                isAutoRepeat: false
            ),
            .consumeAndTrigger
        )
    }

    func testShortcutMatcherIgnoresFnComboAndModifierChords() {
        var matcher = ShortcutMatcher(shortcut: .functionKey)

        // Hold Fn, press Delete (keyCode 51), release Delete, release Fn -> must NOT trigger
        XCTAssertEqual(
            matcher.handleEvent(
                type: .flagsChanged,
                keyCode: TranscriptionShortcut.functionKeyCode,
                flags: .maskSecondaryFn,
                isAutoRepeat: false
            ),
            .consumeOnly
        )
        XCTAssertEqual(
            matcher.handleEvent(
                type: .keyDown,
                keyCode: 51,
                flags: .maskSecondaryFn,
                isAutoRepeat: false
            ),
            .passThrough
        )
        XCTAssertEqual(
            matcher.handleEvent(
                type: .flagsChanged,
                keyCode: TranscriptionShortcut.functionKeyCode,
                flags: [],
                isAutoRepeat: false
            ),
            .consumeOnly
        )

        // Cmd + Fn must pass through completely
        XCTAssertEqual(
            matcher.handleEvent(
                type: .flagsChanged,
                keyCode: TranscriptionShortcut.functionKeyCode,
                flags: [.maskSecondaryFn, .maskCommand],
                isAutoRepeat: false
            ),
            .passThrough
        )
    }

    func testShortcutMatcherCustomKeyCombination() {
        let optionSpace = TranscriptionShortcut(
            kind: .keyCombination,
            keyCode: 49,
            modifiersRawValue: CGEventFlags.maskAlternate.rawValue,
            displayName: "⌥Space"
        )
        var matcher = ShortcutMatcher(shortcut: optionSpace)

        XCTAssertEqual(
            matcher.handleEvent(type: .keyDown, keyCode: 49, flags: .maskAlternate, isAutoRepeat: false),
            .consumeAndTrigger
        )
        // Auto-repeat does not re-trigger
        XCTAssertEqual(
            matcher.handleEvent(type: .keyDown, keyCode: 49, flags: .maskAlternate, isAutoRepeat: true),
            .passThrough
        )
        // Wrong modifier passes through
        XCTAssertEqual(
            matcher.handleEvent(type: .keyDown, keyCode: 49, flags: .maskCommand, isAutoRepeat: false),
            .passThrough
        )
    }

    func testModelManagerDiskDetectionAndDeletion() throws {
        let spec = SpeechModelSpec.tinyASREnglish
        let manager = SpeechModelManager(storageDirectoryURL: tempRootDir)
        XCTAssertEqual(manager.modelState, .notDownloaded)
        XCTAssertFalse(manager.isModelReady)

        // Simulate partial TinyASR folder missing Silero VAD -> not ready yet
        let modelFolder = SpeechModelManager.modelFolderURL(for: spec, in: tempRootDir)
        try FileManager.default.createDirectory(at: modelFolder, withIntermediateDirectories: true)
        try Data("mock-tzf".utf8).write(to: modelFolder.appendingPathComponent(spec.modelFileName))

        manager.refreshModelStateFromDisk()
        XCTAssertFalse(manager.isModelReady)
        XCTAssertNil(manager.findDownloadedModelFolder())

        // Add VAD + paragrapher files -> now ready on disk
        try Data("mock-vad".utf8).write(to: modelFolder.appendingPathComponent(spec.vadFileName))
        try Data("mock-tpar".utf8).write(to: modelFolder.appendingPathComponent(spec.paragrapherFileName))

        manager.refreshModelStateFromDisk()
        XCTAssertTrue(manager.isModelReady)
        XCTAssertNotNil(manager.findDownloadedModelFolder())

        let expectation = expectation(description: "Model deleted from disk")
        manager.deleteModel()
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) {
            expectation.fulfill()
        }
        wait(for: [expectation], timeout: 2.0)

        XCTAssertFalse(manager.isModelReady)
        XCTAssertEqual(manager.modelState, .notDownloaded)
        XCTAssertNil(manager.findDownloadedModelFolder())
    }

    func testTinyASRTranscriptFormatterJoinsWordsAndParagraphsCleanly() {
        let chunk1 = [
            TinyASRWord(text: "Hello", start: 0.1, end: 0.4, join: nil),
            TinyASRWord(text: "world.", start: 0.45, end: 0.8, join: nil),
            TinyASRWord(text: "\n\n", start: 0.8, end: 0.8, join: true)
        ]
        let chunk2 = [
            TinyASRWord(text: "Next", start: 1.0, end: 1.3, join: nil),
            TinyASRWord(text: "line", start: 1.35, end: 1.6, join: nil),
            TinyASRWord(text: "!", start: 1.6, end: 1.7, join: true)
        ]

        let formatted = TinyASRTranscriptFormatter.format(chunks: [chunk1, chunk2])
        XCTAssertEqual(formatted, "Hello world.\n\nNext line!")
    }

    func testTranscriptOutputCleanerStripsArtifactsAndNormalizesSpacing() {
        let raw = "  <|startoftranscript|> [BLANK_AUDIO]  Hello   world!  \n\n  [SILENCE]  How are you? (silence)  "
        let cleaned = TranscriptOutputCleaner.clean(raw)
        XCTAssertEqual(cleaned, "Hello world!\nHow are you?")

        XCTAssertEqual(TranscriptOutputCleaner.clean("   [BLANK_AUDIO]   "), "")
    }

    func testPasteInjectionFallsBackToClipboardWithoutAccessibility() {
        let pasteboard = NSPasteboard.withUniqueName()
        let service = PasteInjectionService(pasteboard: pasteboard)

        XCTAssertEqual(service.pasteText("   \n ", accessibilityGranted: false), .emptyText)

        let outcome = service.pasteText("Hello from NewNet", accessibilityGranted: false)
        if case .copiedOnly = outcome {
            XCTAssertEqual(pasteboard.string(forType: .string), "Hello from NewNet")
        } else {
            XCTFail("Expected .copiedOnly fallback when Accessibility is not granted")
        }
    }

    func testSpeechServiceRequiresEnableAndModelBeforeRecording() {
        let settings = AppSettings(defaults: testDefaults)
        let modelManager = SpeechModelManager(storageDirectoryURL: tempRootDir)
        let service = SpeechTranscriptionService(settings: settings, modelManager: modelManager)

        // Disabled by default -> toggle is a no-op
        service.toggleTranscription()
        XCTAssertEqual(service.phase, .idle)

        // Enabled without downloaded model -> reports friendly error
        settings.speechTranscriptionEnabled = true
        service.toggleTranscription()
        if case .error(let message) = service.phase {
            XCTAssertTrue(message.contains(modelManager.spec.displayName))
        } else {
            XCTFail("Expected .error when model is not downloaded")
        }

        // Cancelling resets cleanly to idle
        service.cancelTranscription()
        XCTAssertEqual(service.phase, .idle)
    }

    func testMenuBarSpeedIndicatorSpeechWaveformState() {
        let indicator = MenuBarSpeedIndicator(frame: NSRect(x: 0, y: 0, width: 48, height: 22))
        XCTAssertEqual(indicator.speechState, .inactive)
        let idleWidth = indicator.preferredWidth

        indicator.speechState = .recording(audioLevel: 0.6)
        let recordingWidth = indicator.preferredWidth
        XCTAssertGreaterThan(recordingWidth, idleWidth)

        // Keep Awake coffee icon still adds space cleanly when speech waveform is active
        indicator.isKeepAwakeActive = true
        let withCoffeeWidth = indicator.preferredWidth
        XCTAssertEqual(withCoffeeWidth - recordingWidth, 18, accuracy: 1)

        indicator.speechState = .transcribing
        XCTAssertEqual(indicator.preferredWidth, withCoffeeWidth)

        indicator.speechState = .inactive
        indicator.isKeepAwakeActive = false
        XCTAssertEqual(indicator.preferredWidth, idleWidth)
    }

    func testAudioRecorderIdleStopAndCancelAreSafe() {
        let recorder = AudioRecorderService()
        XCTAssertFalse(recorder.isRecording)
        XCTAssertTrue(recorder.stopRecording().isEmpty)
        recorder.cancelRecording()
        XCTAssertFalse(recorder.isRecording)
    }

    func testGlobalShortcutMonitorSyncsSettingsShortcut() {
        let settings = AppSettings(defaults: testDefaults)
        let modelManager = SpeechModelManager(storageDirectoryURL: tempRootDir)
        let service = SpeechTranscriptionService(settings: settings, modelManager: modelManager)

        XCTAssertEqual(service.shortcutMonitor.shortcut, .functionKey)
        XCTAssertFalse(service.shortcutMonitor.isRunning)

        let custom = TranscriptionShortcut(
            kind: .keyCombination,
            keyCode: 49,
            modifiersRawValue: CGEventFlags.maskAlternate.rawValue,
            displayName: "⌥Space"
        )
        settings.assignSpeechShortcut(custom)
        XCTAssertEqual(service.shortcutMonitor.shortcut, custom)

        settings.resetSpeechShortcutToDefault()
        XCTAssertEqual(service.shortcutMonitor.shortcut, .functionKey)
        service.shortcutMonitor.stop()
        XCTAssertFalse(service.shortcutMonitor.isRunning)
    }

    func testKeepModelReadyDisabledLoadsOnFirstDictationAndUnloadsAfterTranscription() async throws {
        try createMockModelFiles()
        let engine = MockSpeechEngine()
        await engine.setLoadDelay(40_000_000)
        let recorder = MockAudioRecorder()
        let settings = AppSettings(defaults: testDefaults)
        settings.speechAutoPasteEnabled = false
        settings.speechSoundFeedbackEnabled = false
        settings.speechKeepModelReady = false
        settings.speechTranscriptionEnabled = true

        let manager = SpeechModelManager(storageDirectoryURL: tempRootDir, engine: engine)
        let service = SpeechTranscriptionService(
            settings: settings,
            modelManager: manager,
            audioRecorder: recorder
        )

        try await Task.sleep(nanoseconds: 50_000_000)
        let initialLoads = await engine.loadCallCount
        XCTAssertEqual(initialLoads, 0)
        XCTAssertEqual(manager.runtimeLoadState, .unloaded)

        // Start first dictation -> loads model on demand (prewarm = false)
        service.toggleTranscription()
        try await Task.sleep(nanoseconds: 80_000_000)
        XCTAssertTrue(service.phase.isRecording)
        let prewarmUsed = await engine.lastPrewarmFlag
        XCTAssertEqual(prewarmUsed, false)

        // Stop dictation -> transcribes, then unloads model after completion
        service.toggleTranscription()
        try await Task.sleep(nanoseconds: 120_000_000)

        XCTAssertEqual(service.lastTranscript, "Hello world")
        XCTAssertEqual(manager.runtimeLoadState, .unloaded)
        let loads = await engine.loadCallCount
        let unloads = await engine.unloadCallCount
        let currentLoaded = await engine.currentlyLoadedCount
        XCTAssertEqual(loads, 1)
        XCTAssertGreaterThanOrEqual(unloads, 1)
        XCTAssertEqual(currentLoaded, 0)
    }

    func testKeepModelReadyEnabledPrewarmsAndRetainsModelAcrossDictation() async throws {
        try createMockModelFiles()
        let engine = MockSpeechEngine()
        let recorder = MockAudioRecorder()
        let settings = AppSettings(defaults: testDefaults)
        settings.speechAutoPasteEnabled = false
        settings.speechSoundFeedbackEnabled = false
        settings.speechKeepModelReady = true
        settings.speechTranscriptionEnabled = true

        let manager = SpeechModelManager(storageDirectoryURL: tempRootDir, engine: engine)
        let service = SpeechTranscriptionService(
            settings: settings,
            modelManager: manager,
            audioRecorder: recorder
        )

        try await Task.sleep(nanoseconds: 80_000_000)
        XCTAssertEqual(manager.runtimeLoadState, .loaded)
        let prewarmFlag = await engine.lastPrewarmFlag
        XCTAssertEqual(prewarmFlag, true)
        let loadsAfterInit = await engine.loadCallCount
        XCTAssertEqual(loadsAfterInit, 1)

        // Run a dictation -> reuses loaded model and keeps it loaded afterward
        service.toggleTranscription()
        try await Task.sleep(nanoseconds: 40_000_000)
        service.toggleTranscription()
        try await Task.sleep(nanoseconds: 80_000_000)

        XCTAssertEqual(service.lastTranscript, "Hello world")
        XCTAssertEqual(manager.runtimeLoadState, .loaded)
        let loadsAfterDictation = await engine.loadCallCount
        XCTAssertEqual(loadsAfterDictation, 1)

        // Disabling Keep Model Ready while idle unloads promptly
        settings.speechKeepModelReady = false
        try await Task.sleep(nanoseconds: 60_000_000)
        XCTAssertEqual(manager.runtimeLoadState, .unloaded)
        let currentLoaded = await engine.currentlyLoadedCount
        XCTAssertEqual(currentLoaded, 0)
    }

    func testDisablingKeepModelReadyDuringActiveRecordingOrTranscriptionWaitsUntilCompletion() async throws {
        try createMockModelFiles()
        let engine = MockSpeechEngine()
        await engine.setTranscribeDelay(100_000_000)
        let recorder = MockAudioRecorder()
        let settings = AppSettings(defaults: testDefaults)
        settings.speechAutoPasteEnabled = false
        settings.speechSoundFeedbackEnabled = false
        settings.speechKeepModelReady = true
        settings.speechTranscriptionEnabled = true

        let manager = SpeechModelManager(storageDirectoryURL: tempRootDir, engine: engine)
        let service = SpeechTranscriptionService(
            settings: settings,
            modelManager: manager,
            audioRecorder: recorder
        )

        try await Task.sleep(nanoseconds: 60_000_000)
        XCTAssertEqual(manager.runtimeLoadState, .loaded)

        // Start recording and disable Keep Model Ready mid-recording -> must NOT unload
        service.toggleTranscription()
        try await Task.sleep(nanoseconds: 40_000_000)
        XCTAssertTrue(service.phase.isRecording)
        settings.speechKeepModelReady = false
        try await Task.sleep(nanoseconds: 40_000_000)
        XCTAssertEqual(manager.runtimeLoadState, .loaded)

        // Stop recording -> transcribing starts, model stays loaded until transcription completes
        service.toggleTranscription()
        try await Task.sleep(nanoseconds: 40_000_000)
        XCTAssertTrue(service.phase.isTranscribing)
        XCTAssertEqual(manager.runtimeLoadState, .loaded)

        // After transcription completes -> unloads cleanly
        try await Task.sleep(nanoseconds: 140_000_000)
        XCTAssertEqual(service.lastTranscript, "Hello world")
        XCTAssertEqual(manager.runtimeLoadState, .unloaded)
    }

    func testDisablingSpeechToTextStopsRecordingAndReleasesModelRegardlessOfKeepModelReady() async throws {
        try createMockModelFiles()
        let engine = MockSpeechEngine()
        let recorder = MockAudioRecorder()
        let settings = AppSettings(defaults: testDefaults)
        settings.speechAutoPasteEnabled = false
        settings.speechSoundFeedbackEnabled = false
        settings.speechKeepModelReady = true
        settings.speechTranscriptionEnabled = true

        let manager = SpeechModelManager(storageDirectoryURL: tempRootDir, engine: engine)
        let service = SpeechTranscriptionService(
            settings: settings,
            modelManager: manager,
            audioRecorder: recorder
        )

        try await Task.sleep(nanoseconds: 60_000_000)
        service.toggleTranscription()
        try await Task.sleep(nanoseconds: 40_000_000)
        XCTAssertTrue(service.phase.isRecording)
        XCTAssertTrue(recorder.isRecording)

        settings.speechTranscriptionEnabled = false
        try await Task.sleep(nanoseconds: 60_000_000)

        XCTAssertFalse(recorder.isRecording)
        XCTAssertEqual(service.phase, .idle)
        XCTAssertEqual(manager.runtimeLoadState, .unloaded)
        let currentLoaded = await engine.currentlyLoadedCount
        XCTAssertEqual(currentLoaded, 0)
    }

    func testRapidTogglesAndOverlappingLoadsDoNotDuplicateInstances() async throws {
        try createMockModelFiles()
        let engine = MockSpeechEngine()
        await engine.setLoadDelay(80_000_000)
        let recorder = MockAudioRecorder()
        let settings = AppSettings(defaults: testDefaults)
        settings.speechAutoPasteEnabled = false
        settings.speechSoundFeedbackEnabled = false
        settings.speechTranscriptionEnabled = true

        let manager = SpeechModelManager(storageDirectoryURL: tempRootDir, engine: engine)
        let service = SpeechTranscriptionService(
            settings: settings,
            modelManager: manager,
            audioRecorder: recorder
        )

        // Rapid toggling ON -> OFF -> ON -> OFF -> ON
        settings.speechKeepModelReady = true
        manager.prepareModelInMemory(prewarm: true)
        settings.speechKeepModelReady = false
        settings.speechKeepModelReady = true

        try await Task.sleep(nanoseconds: 200_000_000)

        XCTAssertEqual(manager.runtimeLoadState, .loaded)
        let maxConcurrent = await engine.maxConcurrentLoadedCount
        XCTAssertEqual(maxConcurrent, 1)

        service.shutdown()
        try await Task.sleep(nanoseconds: 50_000_000)
        XCTAssertEqual(manager.runtimeLoadState, .unloaded)
    }

    func testModelLoadFailureSurfacesMenuBarStateAndRecovers() async throws {
        try createMockModelFiles()
        let engine = MockSpeechEngine()
        await engine.setShouldFailLoad(true)
        let recorder = MockAudioRecorder()
        let settings = AppSettings(defaults: testDefaults)
        settings.speechAutoPasteEnabled = false
        settings.speechSoundFeedbackEnabled = false
        settings.speechKeepModelReady = true
        settings.speechTranscriptionEnabled = true

        let manager = SpeechModelManager(storageDirectoryURL: tempRootDir, engine: engine)
        let service = SpeechTranscriptionService(
            settings: settings,
            modelManager: manager,
            audioRecorder: recorder
        )
        _ = service

        try await Task.sleep(nanoseconds: 80_000_000)
        if case .failed(let message) = manager.runtimeLoadState {
            XCTAssertTrue(message.contains("Mock load failed"))
        } else {
            XCTFail("Expected .failed runtimeLoadState")
        }

        let failedPresentation = StatusBarController.resolveMenuBarSpeechPresentation(
            phase: .idle,
            audioLevel: 0,
            loadState: manager.runtimeLoadState
        )
        XCTAssertEqual(failedPresentation.state, .failed)
        XCTAssertNotNil(failedPresentation.toolTip)

        let loadingPresentation = StatusBarController.resolveMenuBarSpeechPresentation(
            phase: .transcribing,
            audioLevel: 0,
            loadState: .loading
        )
        XCTAssertEqual(loadingPresentation.state, .loadingModel)
        XCTAssertNotNil(loadingPresentation.toolTip)

        await engine.setShouldFailLoad(false)
        manager.prepareModelInMemory(prewarm: true)
        try await Task.sleep(nanoseconds: 80_000_000)
        XCTAssertEqual(manager.runtimeLoadState, .loaded)
    }

    func testDownloadVerifiesAssetsAndDoesNotLoadModelWhenKeepReadyOff() async throws {
        let engine = MockSpeechEngine()
        let recorder = MockAudioRecorder()
        let settings = AppSettings(defaults: testDefaults)
        settings.speechAutoPasteEnabled = false
        settings.speechSoundFeedbackEnabled = false
        settings.speechKeepModelReady = false
        settings.speechTranscriptionEnabled = true

        let manager = SpeechModelManager(storageDirectoryURL: tempRootDir, engine: engine)
        let service = SpeechTranscriptionService(
            settings: settings,
            modelManager: manager,
            audioRecorder: recorder
        )
        _ = service

        manager.downloadModel()
        try await Task.sleep(nanoseconds: 80_000_000)

        XCTAssertTrue(manager.isModelReady)
        XCTAssertEqual(manager.runtimeLoadState, .unloaded)
        let prepareCalls = await engine.prepareAssetsCallCount
        let loadCalls = await engine.loadCallCount
        XCTAssertEqual(prepareCalls, 1)
        XCTAssertEqual(loadCalls, 0)

        // Missing unpacked model assets after preparation should fail verification instead of marking Ready
        let engineMissingAssets = MockSpeechEngine()
        await engineMissingAssets.setShouldSkipModelAssetCreation(true)
        let missingDir = tempRootDir.appendingPathComponent("missing-assets", isDirectory: true)
        let failingManager = SpeechModelManager(storageDirectoryURL: missingDir, engine: engineMissingAssets)
        failingManager.downloadModel()
        try await Task.sleep(nanoseconds: 80_000_000)

        XCTAssertFalse(failingManager.isModelReady)
        if case .failed = failingManager.modelState {
            // Expected verification failure
        } else {
            XCTFail("Expected .failed when unpacked model assets are missing")
        }
    }

    func testDownloadLoadsAndPrewarmsOnlyWhenKeepModelReadyIsOn() async throws {
        let engine = MockSpeechEngine()
        let recorder = MockAudioRecorder()
        let settings = AppSettings(defaults: testDefaults)
        settings.speechAutoPasteEnabled = false
        settings.speechSoundFeedbackEnabled = false
        settings.speechKeepModelReady = true
        settings.speechTranscriptionEnabled = true

        let manager = SpeechModelManager(storageDirectoryURL: tempRootDir, engine: engine)
        let service = SpeechTranscriptionService(
            settings: settings,
            modelManager: manager,
            audioRecorder: recorder
        )
        _ = service

        manager.downloadModel()
        try await Task.sleep(nanoseconds: 100_000_000)

        XCTAssertTrue(manager.isModelReady)
        XCTAssertEqual(manager.runtimeLoadState, .loaded)
        let prepareCalls = await engine.prepareAssetsCallCount
        let loadCalls = await engine.loadCallCount
        let prewarmUsed = await engine.lastPrewarmFlag
        XCTAssertEqual(prepareCalls, 1)
        XCTAssertEqual(loadCalls, 1)
        XCTAssertEqual(prewarmUsed, true)
    }

    func testCancelDuringPreparingStopsAndCleansUp() async throws {
        let engine = MockSpeechEngine()
        await engine.setPrepareAssetsDelay(250_000_000)
        let manager = SpeechModelManager(storageDirectoryURL: tempRootDir, engine: engine)

        manager.downloadModel()
        try await Task.sleep(nanoseconds: 60_000_000)
        XCTAssertEqual(manager.modelState, .preparing)

        manager.cancelDownload()
        XCTAssertEqual(manager.modelState, .notDownloaded)
        try await Task.sleep(nanoseconds: 250_000_000)
        XCTAssertEqual(manager.modelState, .notDownloaded)
        XCTAssertNil(manager.findDownloadedModelFolder())
    }

    func testSettingsChangesDuringDownloadAndPreparationDoNotCancelOrDelete() async throws {
        let engine = MockSpeechEngine()
        await engine.setDownloadDelay(100_000_000)
        await engine.setPrepareAssetsDelay(100_000_000)
        let recorder = MockAudioRecorder()
        let settings = AppSettings(defaults: testDefaults)
        settings.speechAutoPasteEnabled = false
        settings.speechSoundFeedbackEnabled = false
        settings.speechKeepModelReady = false
        settings.speechTranscriptionEnabled = true

        let manager = SpeechModelManager(storageDirectoryURL: tempRootDir, engine: engine)
        let service = SpeechTranscriptionService(
            settings: settings,
            modelManager: manager,
            audioRecorder: recorder
        )
        _ = service

        manager.downloadModel()
        try await Task.sleep(nanoseconds: 40_000_000)
        XCTAssertTrue(manager.modelState.isDownloading)

        // Toggle settings during active download -> must NOT cancel or delete
        settings.speechKeepModelReady = true
        settings.speechKeepModelReady = false
        settings.speechTranscriptionEnabled = false
        settings.speechTranscriptionEnabled = true

        try await Task.sleep(nanoseconds: 100_000_000)
        XCTAssertEqual(manager.modelState, .preparing)

        // Toggle settings again during preparation -> must NOT cancel or delete
        settings.speechKeepModelReady = true
        settings.speechTranscriptionEnabled = false

        try await Task.sleep(nanoseconds: 150_000_000)
        XCTAssertTrue(manager.isModelReady)
        XCTAssertNotNil(manager.findDownloadedModelFolder())
        XCTAssertEqual(manager.runtimeLoadState, .unloaded)
    }

    func testFirstModelReadyNotificationFiresOncePerDownloadAndResetsAfterDelete() async throws {
        let engine = MockSpeechEngine()
        await engine.setLoadDelay(40_000_000)
        let recorder = MockAudioRecorder()
        let settings = AppSettings(defaults: testDefaults)
        settings.speechAutoPasteEnabled = false
        settings.speechSoundFeedbackEnabled = false
        settings.speechKeepModelReady = true
        settings.speechTranscriptionEnabled = true

        var notificationCount = 0
        let manager = SpeechModelManager(storageDirectoryURL: tempRootDir, engine: engine)
        let service = SpeechTranscriptionService(
            settings: settings,
            modelManager: manager,
            audioRecorder: recorder,
            onFirstModelReadyNotification: {
                notificationCount += 1
            }
        )
        _ = service

        // First download + Keep Model Ready -> loads model -> notifies once
        manager.downloadModel()
        try await Task.sleep(nanoseconds: 120_000_000)
        XCTAssertEqual(manager.runtimeLoadState, .loaded)
        XCTAssertEqual(notificationCount, 1)
        XCTAssertTrue(settings.speechModelFirstReadyNotified)

        // Toggle Keep Model Ready OFF then ON -> reloads without duplicate notification
        settings.speechKeepModelReady = false
        try await Task.sleep(nanoseconds: 50_000_000)
        XCTAssertEqual(manager.runtimeLoadState, .unloaded)
        settings.speechKeepModelReady = true
        try await Task.sleep(nanoseconds: 100_000_000)
        XCTAssertEqual(manager.runtimeLoadState, .loaded)
        XCTAssertEqual(notificationCount, 1)

        // Delete & re-download -> resets flag and notifies once again after first load
        manager.deleteModel()
        try await Task.sleep(nanoseconds: 80_000_000)
        XCTAssertFalse(settings.speechModelFirstReadyNotified)

        manager.downloadModel()
        try await Task.sleep(nanoseconds: 120_000_000)
        XCTAssertEqual(manager.runtimeLoadState, .loaded)
        XCTAssertEqual(notificationCount, 2)
        XCTAssertTrue(settings.speechModelFirstReadyNotified)
    }

    func testFirstDictationWithKeepReadyOffFiresReadyNotificationOnLoadCompletion() async throws {
        let engine = MockSpeechEngine()
        await engine.setLoadDelay(50_000_000)
        await engine.setTranscribeDelay(80_000_000)
        let recorder = MockAudioRecorder()
        let settings = AppSettings(defaults: testDefaults)
        settings.speechAutoPasteEnabled = false
        settings.speechSoundFeedbackEnabled = false
        settings.speechKeepModelReady = false
        settings.speechTranscriptionEnabled = true

        var notificationCount = 0
        let manager = SpeechModelManager(storageDirectoryURL: tempRootDir, engine: engine)
        let service = SpeechTranscriptionService(
            settings: settings,
            modelManager: manager,
            audioRecorder: recorder,
            onFirstModelReadyNotification: {
                notificationCount += 1
            }
        )

        manager.downloadModel()
        try await Task.sleep(nanoseconds: 80_000_000)
        XCTAssertTrue(manager.isModelReady)
        XCTAssertEqual(notificationCount, 0)

        // First dictation loads model on demand -> notifies once when model finishes loading
        service.toggleTranscription()
        try await Task.sleep(nanoseconds: 80_000_000)
        XCTAssertEqual(notificationCount, 1)
        service.toggleTranscription()
        try await Task.sleep(nanoseconds: 140_000_000)
        XCTAssertEqual(service.lastTranscript, "Hello world")
        XCTAssertEqual(manager.runtimeLoadState, .unloaded)

        // Second dictation should NOT trigger another first-ready notification
        service.toggleTranscription()
        try await Task.sleep(nanoseconds: 80_000_000)
        service.toggleTranscription()
        try await Task.sleep(nanoseconds: 140_000_000)
        XCTAssertEqual(notificationCount, 1)
    }

    func testDictationPausesPlayingAudioAndResumesAfterTranscription() async throws {
        try createMockModelFiles()
        let engine = MockSpeechEngine()
        await engine.setTranscribeDelay(40_000_000)
        let recorder = MockAudioRecorder()
        let playbackController = MockPlaybackController(pauseResult: .spotify)
        let settings = AppSettings(defaults: testDefaults)
        settings.speechAutoPasteEnabled = false
        settings.speechSoundFeedbackEnabled = false
        settings.speechKeepModelReady = true
        settings.speechTranscriptionEnabled = true

        let manager = SpeechModelManager(storageDirectoryURL: tempRootDir, engine: engine)
        let service = SpeechTranscriptionService(
            settings: settings,
            modelManager: manager,
            audioRecorder: recorder,
            playbackController: playbackController
        )

        service.toggleTranscription()
        try await Task.sleep(nanoseconds: 50_000_000)
        XCTAssertEqual(playbackController.pauseCallCount, 1)
        XCTAssertTrue(playbackController.resumedSources.isEmpty)
        XCTAssertEqual(service.phase, .recording)

        service.toggleTranscription()
        try await Task.sleep(nanoseconds: 100_000_000)
        XCTAssertEqual(service.lastTranscript, "Hello world")
        XCTAssertEqual(playbackController.resumedSources, [.spotify])
    }

    func testCancelDictationResumesInterruptedPlayback() async throws {
        try createMockModelFiles()
        let engine = MockSpeechEngine()
        let recorder = MockAudioRecorder()
        let playbackController = MockPlaybackController(pauseResult: .appleMusic)
        let settings = AppSettings(defaults: testDefaults)
        settings.speechAutoPasteEnabled = false
        settings.speechSoundFeedbackEnabled = false
        settings.speechKeepModelReady = true
        settings.speechTranscriptionEnabled = true

        let manager = SpeechModelManager(storageDirectoryURL: tempRootDir, engine: engine)
        let service = SpeechTranscriptionService(
            settings: settings,
            modelManager: manager,
            audioRecorder: recorder,
            playbackController: playbackController
        )

        service.toggleTranscription()
        try await Task.sleep(nanoseconds: 50_000_000)
        XCTAssertEqual(playbackController.pauseCallCount, 1)
        XCTAssertEqual(service.phase, .recording)

        service.cancelTranscription()
        try await Task.sleep(nanoseconds: 50_000_000)
        XCTAssertEqual(service.phase, .idle)
        XCTAssertEqual(playbackController.resumedSources, [.appleMusic])
    }

    func testDictationDoesNotResumeWhenNoPlaybackWasInterrupted() async throws {
        try createMockModelFiles()
        let engine = MockSpeechEngine()
        let recorder = MockAudioRecorder()
        let playbackController = MockPlaybackController(pauseResult: .none)
        let settings = AppSettings(defaults: testDefaults)
        settings.speechAutoPasteEnabled = false
        settings.speechSoundFeedbackEnabled = false
        settings.speechKeepModelReady = true
        settings.speechTranscriptionEnabled = true

        let manager = SpeechModelManager(storageDirectoryURL: tempRootDir, engine: engine)
        let service = SpeechTranscriptionService(
            settings: settings,
            modelManager: manager,
            audioRecorder: recorder,
            playbackController: playbackController
        )

        service.toggleTranscription()
        try await Task.sleep(nanoseconds: 50_000_000)
        XCTAssertEqual(playbackController.pauseCallCount, 1)

        service.toggleTranscription()
        try await Task.sleep(nanoseconds: 80_000_000)
        XCTAssertEqual(service.lastTranscript, "Hello world")
        XCTAssertTrue(playbackController.resumedSources.isEmpty)
    }

    func testSpeechAssetVerificationDetectsMismatch() throws {
        let fileURL = tempRootDir.appendingPathComponent("asset.bin")
        try Data("tinyasr-test-payload".utf8).write(to: fileURL)
        let actualSHA = try SpeechAssetVerification.sha256Hex(ofFileAt: fileURL)
        try SpeechAssetVerification.verifyFile(at: fileURL, expectedSHA256: actualSHA, label: "asset.bin")

        XCTAssertThrowsError(
            try SpeechAssetVerification.verifyFile(
                at: fileURL,
                expectedSHA256: String(repeating: "0", count: 64),
                label: "asset.bin"
            )
        ) { error in
            guard case SpeechModelError.integrityCheckFailed = error else {
                XCTFail("Expected integrityCheckFailed, got \(error)")
                return
            }
        }
    }

    func testGzipDecompressorEnforcesMaxOutputBytesLimit() throws {
        let uncompressed = Data(repeating: 0x41, count: 4096)
        let compressed = gzipCompress(uncompressed)
        let sourceURL = tempRootDir.appendingPathComponent("oversize.bin.gz")
        let destURL = tempRootDir.appendingPathComponent("oversize.bin")
        try compressed.write(to: sourceURL)

        XCTAssertThrowsError(
            try GzipDecompressor.decompressFile(at: sourceURL, to: destURL, maxOutputBytes: 512)
        ) { error in
            guard case SpeechModelError.decompressionFailed = error else {
                XCTFail("Expected decompressionFailed, got \(error)")
                return
            }
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: destURL.path))
    }

    private func gzipCompress(_ input: Data) -> Data {
        var stream = z_stream()
        let initStatus = deflateInit2_(
            &stream,
            Z_DEFAULT_COMPRESSION,
            Z_DEFLATED,
            15 + 16,
            8,
            Z_DEFAULT_STRATEGY,
            ZLIB_VERSION,
            Int32(MemoryLayout<z_stream>.size)
        )
        XCTAssertEqual(initStatus, Z_OK)
        defer { deflateEnd(&stream) }

        var output = Data()
        let chunkSize = 1024
        var buffer = [UInt8](repeating: 0, count: chunkSize)

        input.withUnsafeBytes { rawBuffer in
            guard let base = rawBuffer.bindMemory(to: Bytef.self).baseAddress else { return }
            stream.next_in = UnsafeMutablePointer(mutating: base)
            stream.avail_in = uInt(input.count)

            var status: Int32 = Z_OK
            repeat {
                let produced = buffer.withUnsafeMutableBufferPointer { outPtr -> Int in
                    stream.next_out = outPtr.baseAddress
                    stream.avail_out = uInt(chunkSize)
                    status = deflate(&stream, Z_FINISH)
                    return chunkSize - Int(stream.avail_out)
                }
                if produced > 0 {
                    output.append(contentsOf: buffer.prefix(produced))
                }
            } while status == Z_OK
            XCTAssertEqual(status, Z_STREAM_END)
        }
        return output
    }

    private func createMockModelFiles() throws {
        let spec = SpeechModelSpec.tinyASREnglish
        let modelFolder = SpeechModelManager.modelFolderURL(for: spec, in: tempRootDir)
        try FileManager.default.createDirectory(at: modelFolder, withIntermediateDirectories: true)
        for asset in [spec.modelFileName, spec.vadFileName, spec.paragrapherFileName] {
            try Data("mock-weights".utf8).write(to: modelFolder.appendingPathComponent(asset))
        }
    }
}

@MainActor
private final class MockPlaybackController: PlaybackInterrupting {
    let pauseResult: InterruptedPlaybackSource
    var pauseCallCount = 0
    var resumedSources: [InterruptedPlaybackSource] = []

    init(pauseResult: InterruptedPlaybackSource) {
        self.pauseResult = pauseResult
    }

    func pauseIfPlaying() async -> InterruptedPlaybackSource {
        pauseCallCount += 1
        return pauseResult
    }

    func resumeIfNeeded(_ source: InterruptedPlaybackSource) async {
        resumedSources.append(source)
    }
}
