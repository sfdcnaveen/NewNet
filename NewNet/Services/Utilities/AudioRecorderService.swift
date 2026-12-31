import AVFoundation
import Combine
import Foundation
import os
import os.log

enum MicrophoneAuthorizationStatus: Equatable, Sendable {
    case authorized
    case notDetermined
    case denied
    case restricted

    var isAuthorized: Bool {
        self == .authorized
    }
}

enum AudioRecorderError: LocalizedError {
    case microphonePermissionDenied
    case audioEngineSetupFailed(String)
    case recordingNotActive

    var errorDescription: String? {
        switch self {
        case .microphonePermissionDenied:
            return "Microphone permission is required for speech-to-text transcription. Enable NewNet in System Settings > Privacy & Security > Microphone."
        case .audioEngineSetupFailed(let reason):
            return "Unable to start microphone capture: \(reason)"
        case .recordingNotActive:
            return "No active recording session."
        }
    }
}

private nonisolated final class AudioCaptureBuffer: @unchecked Sendable {
    private let lock = OSAllocatedUnfairLock(initialState: [Float]())
    private let levelLock = OSAllocatedUnfairLock(initialState: TimeInterval(0))

    func append(_ newSamples: [Float]) {
        guard !newSamples.isEmpty else { return }
        lock.withLock { samples in
            samples.append(contentsOf: newSamples)
        }
    }

    func drainAll() -> [Float] {
        lock.withLock { samples in
            let copy = samples
            samples.removeAll(keepingCapacity: false)
            return copy
        }
    }

    func clear() {
        lock.withLock { samples in
            samples.removeAll(keepingCapacity: false)
        }
    }

    func shouldEmitLevel(now: TimeInterval, minInterval: TimeInterval = 0.033) -> Bool {
        levelLock.withLock { lastEmit in
            if now - lastEmit >= minInterval {
                lastEmit = now
                return true
            }
            return false
        }
    }
}

@MainActor
protocol AudioRecordingControlling: AnyObject {
    var isRecording: Bool { get }
    var audioLevel: Float { get }
    var authorizationStatus: MicrophoneAuthorizationStatus { get }
    var audioLevelPublisher: AnyPublisher<Float, Never> { get }
    var objectWillChangePublisher: AnyPublisher<Void, Never> { get }

    @discardableResult
    func refreshAuthorizationStatus() -> MicrophoneAuthorizationStatus
    func requestMicrophonePermission() async -> Bool
    func startRecording() throws
    func stopRecording() -> [Float]
    func cancelRecording()
}

@MainActor
final class AudioRecorderService: ObservableObject, AudioRecordingControlling {
    private static let logger = Logger(
        subsystem: Bundle.main.bundleIdentifier ?? "NewNet",
        category: "AudioRecorder"
    )

    static let targetSampleRate: Double = 16_000

    @Published private(set) var isRecording: Bool = false
    @Published private(set) var authorizationStatus: MicrophoneAuthorizationStatus = .notDetermined

    var audioLevel: Float {
        audioLevelSubject.value
    }

    var audioLevelPublisher: AnyPublisher<Float, Never> {
        audioLevelSubject.eraseToAnyPublisher()
    }

    var objectWillChangePublisher: AnyPublisher<Void, Never> {
        objectWillChange.eraseToAnyPublisher()
    }

    private let audioLevelSubject = CurrentValueSubject<Float, Never>(0)
    private var audioEngine: AVAudioEngine?
    private var configChangeObserver: NSObjectProtocol?
    private let captureBuffer = AudioCaptureBuffer()

    init() {
        refreshAuthorizationStatus()
    }

    isolated deinit {
        if let configChangeObserver {
            NotificationCenter.default.removeObserver(configChangeObserver)
        }
        if isRecording {
            _ = teardownAudioEngine(drainSamples: false)
        }
    }

    @discardableResult
    func refreshAuthorizationStatus() -> MicrophoneAuthorizationStatus {
        let status: MicrophoneAuthorizationStatus
        switch AVCaptureDevice.authorizationStatus(for: .audio) {
        case .authorized:
            status = .authorized
        case .notDetermined:
            status = .notDetermined
        case .denied:
            status = .denied
        case .restricted:
            status = .restricted
        @unknown default:
            status = .denied
        }

        if authorizationStatus != status {
            authorizationStatus = status
        }
        return status
    }

    func requestMicrophonePermission() async -> Bool {
        let current = refreshAuthorizationStatus()
        switch current {
        case .authorized:
            return true
        case .notDetermined:
            let granted = await AVCaptureDevice.requestAccess(for: .audio)
            refreshAuthorizationStatus()
            return granted
        case .denied, .restricted:
            return false
        }
    }

    func startRecording() throws {
        guard !isRecording else { return }

        guard refreshAuthorizationStatus().isAuthorized else {
            throw AudioRecorderError.microphonePermissionDenied
        }

        let engine = AVAudioEngine()
        let inputNode = engine.inputNode
        let inputFormat = inputNode.outputFormat(forBus: 0)

        guard inputFormat.sampleRate > 0, inputFormat.channelCount > 0 else {
            throw AudioRecorderError.audioEngineSetupFailed("No active audio input device detected.")
        }

        guard let targetFormat = AVAudioFormat(
            commonFormat: .pcmFormatFloat32,
            sampleRate: Self.targetSampleRate,
            channels: 1,
            interleaved: false
        ) else {
            throw AudioRecorderError.audioEngineSetupFailed("Failed to configure 16 kHz mono audio format.")
        }

        guard let converter = AVAudioConverter(from: inputFormat, to: targetFormat) else {
            throw AudioRecorderError.audioEngineSetupFailed("Unable to convert input audio format.")
        }

        captureBuffer.clear()
        audioLevelSubject.send(0)

        let bufferStorage = captureBuffer
        let levelCallback: @Sendable (Float) -> Void = { [weak self] normalizedLevel in
            DispatchQueue.main.async { [weak self] in
                guard let self, self.isRecording else { return }
                self.audioLevelSubject.send(normalizedLevel)
            }
        }

        let tapBlock: AVAudioNodeTapBlock = { buffer, _ in
            Self.processAudioBuffer(
                buffer,
                inputFormat: inputFormat,
                targetFormat: targetFormat,
                converter: converter,
                storage: bufferStorage,
                onLevel: levelCallback
            )
        }

        inputNode.installTap(onBus: 0, bufferSize: 1024, format: inputFormat, block: tapBlock)

        configChangeObserver = NotificationCenter.default.addObserver(
            forName: .AVAudioEngineConfigurationChange,
            object: engine,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self, self.isRecording else { return }
                Self.logger.warning("Audio engine configuration changed during capture")
            }
        }

        do {
            engine.prepare()
            try engine.start()
            self.audioEngine = engine
            self.isRecording = true
            Self.logger.info("Audio recording started (\(inputFormat.sampleRate) Hz -> 16000 Hz)")
        } catch {
            if let configChangeObserver {
                NotificationCenter.default.removeObserver(configChangeObserver)
                self.configChangeObserver = nil
            }
            inputNode.removeTap(onBus: 0)
            captureBuffer.clear()
            throw AudioRecorderError.audioEngineSetupFailed(error.localizedDescription)
        }
    }

    func stopRecording() -> [Float] {
        guard isRecording else { return [] }
        let samples = teardownAudioEngine(drainSamples: true)
        Self.logger.info("Audio recording stopped (\(samples.count) samples captured)")
        return samples
    }

    func cancelRecording() {
        guard isRecording else { return }
        _ = teardownAudioEngine(drainSamples: false)
        Self.logger.info("Audio recording cancelled")
    }

    private func teardownAudioEngine(drainSamples: Bool) -> [Float] {
        if let configChangeObserver {
            NotificationCenter.default.removeObserver(configChangeObserver)
            self.configChangeObserver = nil
        }
        audioEngine?.inputNode.removeTap(onBus: 0)
        audioEngine?.stop()
        audioEngine = nil

        isRecording = false
        audioLevelSubject.send(0)

        if drainSamples {
            return captureBuffer.drainAll()
        }
        captureBuffer.clear()
        return []
    }

    // MARK: - Audio Conversion (Audio Thread)

    nonisolated private static func processAudioBuffer(
        _ inputBuffer: AVAudioPCMBuffer,
        inputFormat: AVAudioFormat,
        targetFormat: AVAudioFormat,
        converter: AVAudioConverter,
        storage: AudioCaptureBuffer,
        onLevel: @escaping @Sendable (Float) -> Void
    ) {
        let ratio = targetFormat.sampleRate / inputFormat.sampleRate
        let outputFrameCapacity = AVAudioFrameCount(ceil(Double(inputBuffer.frameLength) * ratio)) + 16
        guard let outputBuffer = AVAudioPCMBuffer(
            pcmFormat: targetFormat,
            frameCapacity: outputFrameCapacity
        ) else {
            return
        }

        var didProvideInput = false
        var conversionError: NSError?
        let status = converter.convert(to: outputBuffer, error: &conversionError) { _, outStatus in
            if didProvideInput {
                outStatus.pointee = .noDataNow
                return nil
            }
            didProvideInput = true
            outStatus.pointee = .haveData
            return inputBuffer
        }

        guard status != .error, conversionError == nil,
              let channelData = outputBuffer.floatChannelData?[0] else {
            return
        }

        let frameCount = Int(outputBuffer.frameLength)
        guard frameCount > 0 else { return }

        let samples = Array(UnsafeBufferPointer(start: channelData, count: frameCount))
        storage.append(samples)

        let now = ProcessInfo.processInfo.systemUptime
        if storage.shouldEmitLevel(now: now) {
            var sumSquares: Float = 0
            for sample in samples {
                sumSquares += sample * sample
            }
            let rms = sqrt(sumSquares / Float(frameCount))
            // Boost speech dynamic range into [0, 1] for crisp waveform feedback
            let normalized = min(max((rms - 0.005) / 0.14, 0), 1)
            onLevel(normalized)
        }
    }
}
