import Combine
import Foundation
import WhisperKit
import os.log

enum SpeechModelError: LocalizedError {
    case modelNotDownloaded
    case tokenizerUnavailable
    case cancelled
    case emptyTranscription

    var errorDescription: String? {
        switch self {
        case .modelNotDownloaded:
            return "Whisper Large v3 Turbo is not downloaded yet. Download it in Settings first."
        case .tokenizerUnavailable:
            return "Speech tokenizer files could not be verified. Please try downloading again."
        case .cancelled:
            return "Download was cancelled."
        case .emptyTranscription:
            return "No speech detected in the recording."
        }
    }
}

nonisolated struct SpeechModelLoadContext: Sendable {
    let spec: SpeechModelSpec
    let modelFolderURL: URL
    let storageDirectory: URL
    let prewarm: Bool
}

nonisolated protocol SpeechEngineProtocol: Sendable {
    func downloadModel(
        spec: SpeechModelSpec,
        storageDirectory: URL,
        onProgress: @escaping @Sendable (Double) -> Void
    ) async throws -> URL
    func prepareTokenizer(spec: SpeechModelSpec, storageDirectory: URL) async throws
    func loadModel(context: SpeechModelLoadContext) async throws
    func transcribeEnglish(
        samples: [Float],
        context: SpeechModelLoadContext,
        onModelLoaded: (@Sendable () -> Void)?
    ) async throws -> String
    func unload() async
}

private actor SpeechWhisperEngine: SpeechEngineProtocol {
    private var whisperKit: WhisperKit?
    private var loadedModelPath: String?
    private var activeLoadTask: Task<Void, Error>?
    private var activeLoadTaskID: UUID?
    private var generation: UInt64 = 0

    func downloadModel(
        spec: SpeechModelSpec,
        storageDirectory: URL,
        onProgress: @escaping @Sendable (Double) -> Void
    ) async throws -> URL {
        try await WhisperKit.download(
            variant: spec.id,
            downloadBase: storageDirectory,
            useBackgroundSession: false,
            from: spec.repository,
            progressCallback: { progress in
                let fraction = min(max(progress.fractionCompleted, 0), 1)
                onProgress(fraction)
            }
        )
    }

    func prepareTokenizer(spec: SpeechModelSpec, storageDirectory: URL) async throws {
        try Task.checkCancellation()
        _ = try await ModelUtilities.loadTokenizer(
            for: Self.modelVariant(for: spec),
            tokenizerFolder: storageDirectory,
            useBackgroundSession: false
        )
        try Task.checkCancellation()
    }

    nonisolated private static func modelVariant(for spec: SpeechModelSpec) -> ModelVariant {
        if spec.id.localizedCaseInsensitiveContains("large-v2") {
            return .largev2
        }
        return .largev3
    }

    func loadModel(context: SpeechModelLoadContext) async throws {
        _ = try await loadOrReuseWhisperKit(context: context)
    }

    private func loadOrReuseWhisperKit(context: SpeechModelLoadContext) async throws -> WhisperKit {
        let folderPath = context.modelFolderURL.path(percentEncoded: false)
        if let existing = whisperKit, loadedModelPath == folderPath {
            return existing
        }

        let requestGeneration = generation

        if let activeLoadTask {
            try await activeLoadTask.value
            guard generation == requestGeneration, !Task.isCancelled,
                  let loaded = whisperKit, loadedModelPath == folderPath else {
                throw CancellationError()
            }
            return loaded
        }

        let loadID = UUID()
        let task = Task<Void, Error> {
            let config = WhisperKitConfig(
                model: context.spec.id,
                downloadBase: context.storageDirectory,
                modelRepo: context.spec.repository,
                modelFolder: folderPath,
                tokenizerFolder: context.storageDirectory,
                verbose: false,
                logLevel: .none,
                prewarm: context.prewarm,
                load: true,
                download: false
            )
            let instance = try await WhisperKit(config)
            guard !Task.isCancelled, self.generation == requestGeneration else {
                await instance.unloadModels()
                throw CancellationError()
            }
            self.whisperKit = instance
            self.loadedModelPath = folderPath
        }

        activeLoadTask = task
        activeLoadTaskID = loadID
        do {
            try await task.value
            if activeLoadTaskID == loadID {
                activeLoadTask = nil
                activeLoadTaskID = nil
            }
            guard generation == requestGeneration, !Task.isCancelled,
                  let loaded = whisperKit, loadedModelPath == folderPath else {
                throw CancellationError()
            }
            return loaded
        } catch {
            if activeLoadTaskID == loadID {
                activeLoadTask = nil
                activeLoadTaskID = nil
            }
            throw error
        }
    }

    func transcribeEnglish(
        samples: [Float],
        context: SpeechModelLoadContext,
        onModelLoaded: (@Sendable () -> Void)? = nil
    ) async throws -> String {
        let instance = try await loadOrReuseWhisperKit(context: context)
        onModelLoaded?()

        let options = DecodingOptions(
            verbose: false,
            task: .transcribe,
            language: context.spec.languageCode,
            usePrefillPrompt: true,
            detectLanguage: false,
            skipSpecialTokens: true,
            withoutTimestamps: true,
            suppressBlank: true,
            chunkingStrategy: .vad
        )

        let results = try await instance.transcribe(
            audioArray: samples,
            decodeOptions: options
        )

        let rawText = results.map(\.text).joined(separator: " ")
        return TranscriptOutputCleaner.clean(rawText)
    }

    func unload() async {
        generation &+= 1
        let taskToCancel = activeLoadTask
        activeLoadTask = nil
        activeLoadTaskID = nil
        taskToCancel?.cancel()

        let existing = whisperKit
        whisperKit = nil
        loadedModelPath = nil

        _ = try? await taskToCancel?.value
        if let existing {
            await existing.unloadModels()
        }
    }
}

@MainActor
final class SpeechModelManager: ObservableObject {
    private static let logger = Logger(
        subsystem: Bundle.main.bundleIdentifier ?? "NewNet",
        category: "SpeechModelManager"
    )

    let spec: SpeechModelSpec = .whisperLargeV3Turbo
    let storageDirectoryURL: URL

    @Published private(set) var modelState: SpeechModelState = .notDownloaded
    @Published private(set) var runtimeLoadState: SpeechModelRuntimeState = .unloaded

    private let engine: any SpeechEngineProtocol
    private var downloadTask: Task<Void, Never>?
    private var prepareTask: Task<Void, Never>?
    private var pendingLifecycleTask: Task<Void, Never>?
    private var downloadGeneration: UInt64 = 0
    private var lifecycleGeneration: UInt64 = 0

    init(
        storageDirectoryURL: URL? = nil,
        engine: (any SpeechEngineProtocol)? = nil
    ) {
        if let storageDirectoryURL {
            self.storageDirectoryURL = storageDirectoryURL
        } else {
            if RuntimeEnvironment.isRunningTests {
                let tempDir = URL(fileURLWithPath: NSTemporaryDirectory())
                    .appendingPathComponent("NewNet-Tests", isDirectory: true)
                    .appendingPathComponent("SpeechToTextModels-\(UUID().uuidString)", isDirectory: true)
                self.storageDirectoryURL = tempDir
            } else {
                let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
                    ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support", isDirectory: true)
                self.storageDirectoryURL = appSupport
                    .appendingPathComponent("NewNet", isDirectory: true)
                    .appendingPathComponent("SpeechToTextModels", isDirectory: true)
            }
        }

        self.engine = engine ?? SpeechWhisperEngine()
        refreshModelStateFromDisk()
    }

    var isModelReady: Bool {
        modelState.isReady
    }

    func refreshModelStateFromDisk() {
        guard !modelState.isBusy else { return }

        if let folder = findDownloadedModelFolder() {
            let size = Self.directorySize(at: storageDirectoryURL)
            modelState = .ready(sizeOnDiskBytes: size)
            Self.logger.info("Found Whisper Large v3 Turbo on disk at \(folder.path(percentEncoded: false))")
        } else {
            modelState = .notDownloaded
            if runtimeLoadState != .unloaded {
                runtimeLoadState = .unloaded
            }
        }
    }

    func refreshModelStateFromDiskAsync() {
        guard !modelState.isBusy else { return }
        let storageDir = storageDirectoryURL
        let gen = downloadGeneration
        Task { [weak self] in
            let diskInfo = await Task.detached(priority: .utility) { () -> (URL, Int64)? in
                guard let folder = SpeechModelManager.locateModelFolder(in: storageDir) else {
                    return nil
                }
                let size = SpeechModelManager.directorySize(at: storageDir)
                return (folder, size)
            }.value

            guard let self, self.downloadGeneration == gen, !self.modelState.isBusy else { return }
            if let (folder, size) = diskInfo {
                self.modelState = .ready(sizeOnDiskBytes: size)
                Self.logger.info("Found Whisper Large v3 Turbo on disk at \(folder.path(percentEncoded: false))")
            } else {
                self.modelState = .notDownloaded
                if self.runtimeLoadState != .unloaded {
                    self.runtimeLoadState = .unloaded
                }
            }
        }
    }

    func downloadModel() {
        guard !modelState.isBusy else { return }

        downloadGeneration &+= 1
        let downloadGen = downloadGeneration
        let previousDownloadTask = downloadTask
        let previousLifecycleTask = pendingLifecycleTask

        modelState = .downloading(progress: 0)

        let spec = self.spec
        let storageDir = self.storageDirectoryURL
        let engine = self.engine

        downloadTask = Task { [weak self] in
            _ = await previousDownloadTask?.value
            _ = await previousLifecycleTask?.value
            guard let self, self.downloadGeneration == downloadGen, !Task.isCancelled else { return }

            do {
                try FileManager.default.createDirectory(at: storageDir, withIntermediateDirectories: true)

                let downloadedFolder = try await engine.downloadModel(
                    spec: spec,
                    storageDirectory: storageDir,
                    onProgress: { [weak self] fraction in
                        Task { @MainActor [weak self] in
                            guard let self, self.downloadGeneration == downloadGen else { return }
                            if case .downloading = self.modelState {
                                self.modelState = .downloading(progress: fraction)
                            }
                        }
                    }
                )

                try Task.checkCancellation()
                guard self.downloadGeneration == downloadGen else { throw CancellationError() }
                guard Self.containsRequiredModelComponents(at: downloadedFolder) else {
                    throw SpeechModelError.modelNotDownloaded
                }

                self.modelState = .preparing
                try await engine.prepareTokenizer(spec: spec, storageDirectory: storageDir)

                try Task.checkCancellation()
                guard self.downloadGeneration == downloadGen else { throw CancellationError() }
                guard Self.locateTokenizerFolder(in: storageDir, modelFolder: downloadedFolder) != nil else {
                    throw SpeechModelError.tokenizerUnavailable
                }

                let totalSize = Self.directorySize(at: storageDir)
                self.modelState = .ready(sizeOnDiskBytes: totalSize)
                Self.logger.info("Whisper Large v3 Turbo downloaded and tokenizer verified (\(totalSize) bytes)")
            } catch is CancellationError {
                if self.downloadGeneration == downloadGen {
                    self.cleanupStorageDirectory()
                    self.modelState = .notDownloaded
                    Self.logger.info("Whisper Large v3 Turbo download cancelled")
                }
            } catch {
                if self.downloadGeneration == downloadGen {
                    self.modelState = .failed(message: error.localizedDescription)
                    Self.logger.error("Whisper Large v3 Turbo download failed: \(error.localizedDescription)")
                }
            }

            if self.downloadGeneration == downloadGen {
                self.downloadTask = nil
            }
        }
    }

    func cancelDownload() {
        guard modelState.isBusy || downloadTask != nil else { return }
        downloadGeneration &+= 1
        let cancelGen = downloadGeneration
        let taskToCancel = downloadTask
        downloadTask = nil
        modelState = .notDownloaded

        Task { @MainActor [weak self] in
            taskToCancel?.cancel()
            _ = await taskToCancel?.value
            guard let self, self.downloadGeneration == cancelGen else { return }
            self.cleanupStorageDirectory()
            Self.logger.info("Whisper Large v3 Turbo download cancelled")
        }
    }

    func deleteModel() {
        downloadGeneration &+= 1
        downloadTask?.cancel()
        downloadTask = nil
        prepareTask?.cancel()
        prepareTask = nil
        lifecycleGeneration &+= 1
        runtimeLoadState = .unloaded

        let previousTask = pendingLifecycleTask
        let engine = self.engine
        let gen = lifecycleGeneration
        let storageDir = self.storageDirectoryURL
        pendingLifecycleTask = Task { [weak self] in
            _ = await previousTask?.value
            await engine.unload()
            await Task.detached(priority: .utility) {
                try? FileManager.default.removeItem(at: storageDir)
            }.value
            await MainActor.run {
                guard let self else { return }
                guard self.lifecycleGeneration == gen else { return }
                self.runtimeLoadState = .unloaded
                self.modelState = .notDownloaded
                Self.logger.info("Deleted Whisper Large v3 Turbo model from disk")
            }
        }
    }

    func prepareModelInMemory(prewarm: Bool) {
        guard let folder = findDownloadedModelFolder(), !modelState.isBusy else { return }
        if runtimeLoadState.isLoaded { return }
        if runtimeLoadState.isLoading, prepareTask != nil { return }

        lifecycleGeneration &+= 1
        let gen = lifecycleGeneration
        let previousTask = pendingLifecycleTask

        let context = SpeechModelLoadContext(
            spec: spec,
            modelFolderURL: folder,
            storageDirectory: storageDirectoryURL,
            prewarm: prewarm
        )
        let engine = self.engine

        runtimeLoadState = .loading
        let task = Task<Void, Never> { [weak self] in
            _ = await previousTask?.value
            guard !Task.isCancelled else { return }
            do {
                try await engine.loadModel(context: context)
                await MainActor.run {
                    guard let self, self.lifecycleGeneration == gen else { return }
                    self.runtimeLoadState = .loaded
                    self.prepareTask = nil
                }
            } catch is CancellationError {
                await MainActor.run {
                    guard let self, self.lifecycleGeneration == gen else { return }
                    self.runtimeLoadState = .unloaded
                    self.prepareTask = nil
                }
            } catch {
                await MainActor.run {
                    guard let self, self.lifecycleGeneration == gen else { return }
                    self.runtimeLoadState = .failed(error.localizedDescription)
                    self.prepareTask = nil
                    Self.logger.error("Failed to load Whisper Large v3 Turbo: \(error.localizedDescription)")
                }
            }
        }
        prepareTask = task
        pendingLifecycleTask = task
    }

    func unloadFromMemory() {
        if runtimeLoadState == .unloaded, prepareTask == nil, pendingLifecycleTask == nil {
            return
        }

        lifecycleGeneration &+= 1
        let gen = lifecycleGeneration
        prepareTask?.cancel()
        prepareTask = nil
        runtimeLoadState = .unloaded

        let previousTask = pendingLifecycleTask
        let engine = self.engine
        let task = Task<Void, Never> { [weak self] in
            _ = await previousTask?.value
            await engine.unload()
            await MainActor.run {
                guard let self, self.lifecycleGeneration == gen else { return }
                if self.pendingLifecycleTask != nil {
                    self.pendingLifecycleTask = nil
                }
            }
        }
        pendingLifecycleTask = task
    }

    func clearFailureStateIfNeeded() {
        if case .failed = runtimeLoadState {
            runtimeLoadState = .unloaded
        }
    }

    func transcribeEnglish(samples: [Float]) async throws -> String {
        guard let folder = findDownloadedModelFolder() else {
            refreshModelStateFromDisk()
            throw SpeechModelError.modelNotDownloaded
        }

        if let activeLifecycle = pendingLifecycleTask {
            await activeLifecycle.value
        }

        if case .failed(let message) = runtimeLoadState {
            runtimeLoadState = .unloaded
            Self.logger.info("Retrying model load after prior failure: \(message)")
        }

        let wasLoaded = runtimeLoadState.isLoaded
        lifecycleGeneration &+= 1
        let gen = lifecycleGeneration
        if !wasLoaded {
            runtimeLoadState = .loading
        }

        let context = SpeechModelLoadContext(
            spec: spec,
            modelFolderURL: folder,
            storageDirectory: storageDirectoryURL,
            prewarm: false
        )

        let engine = self.engine
        let transcriptionTask = Task<String, Error> { [weak self] in
            try await engine.transcribeEnglish(
                samples: samples,
                context: context,
                onModelLoaded: { [weak self] in
                    Task { @MainActor [weak self] in
                        guard let self, self.lifecycleGeneration == gen else { return }
                        if self.runtimeLoadState.isLoading {
                            self.runtimeLoadState = .loaded
                        }
                    }
                }
            )
        }

        let lifecycleBarrier = Task<Void, Never> { [weak self] in
            _ = try? await transcriptionTask.value
            await MainActor.run {
                guard let self, self.lifecycleGeneration == gen else { return }
                self.pendingLifecycleTask = nil
            }
        }
        pendingLifecycleTask = lifecycleBarrier

        do {
            let text = try await withTaskCancellationHandler {
                try await transcriptionTask.value
            } onCancel: {
                transcriptionTask.cancel()
            }
            if lifecycleGeneration == gen {
                runtimeLoadState = .loaded
            }
            return text
        } catch is CancellationError {
            if lifecycleGeneration == gen, !wasLoaded {
                runtimeLoadState = .unloaded
            }
            throw CancellationError()
        } catch {
            if lifecycleGeneration == gen {
                runtimeLoadState = .failed(error.localizedDescription)
            }
            throw error
        }
    }

    // MARK: - Disk Lookup

    func findDownloadedModelFolder() -> URL? {
        Self.locateModelFolder(in: storageDirectoryURL)
    }

    nonisolated static func locateModelFolder(in rootURL: URL) -> URL? {
        let fm = FileManager.default
        guard fm.fileExists(atPath: rootURL.path(percentEncoded: false)) else {
            return nil
        }

        if containsRequiredModelComponents(at: rootURL),
           locateTokenizerFolder(in: rootURL, modelFolder: rootURL) != nil {
            return rootURL
        }

        guard let enumerator = fm.enumerator(
            at: rootURL,
            includingPropertiesForKeys: [.isDirectoryKey],
            options: [.skipsHiddenFiles]
        ) else {
            return nil
        }

        for case let candidate as URL in enumerator {
            guard (try? candidate.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true else {
                continue
            }
            if containsRequiredModelComponents(at: candidate),
               locateTokenizerFolder(in: rootURL, modelFolder: candidate) != nil {
                return candidate
            }
        }

        return nil
    }

    nonisolated static func locateTokenizerFolder(in rootURL: URL, modelFolder: URL? = nil) -> URL? {
        let fm = FileManager.default
        var candidates: [URL] = [
            rootURL
                .appendingPathComponent("models", isDirectory: true)
                .appendingPathComponent("openai", isDirectory: true)
                .appendingPathComponent("whisper-large-v3", isDirectory: true),
            rootURL
        ]
        if let modelFolder {
            candidates.append(modelFolder)
            candidates.append(
                modelFolder
                    .appendingPathComponent("models", isDirectory: true)
                    .appendingPathComponent("openai", isDirectory: true)
                    .appendingPathComponent("whisper-large-v3", isDirectory: true)
            )
        }

        return candidates.first { folder in
            containsVerifiedTokenizerFiles(at: folder, fileManager: fm)
        }
    }

    nonisolated private static func containsVerifiedTokenizerFiles(at folderURL: URL, fileManager: FileManager) -> Bool {
        let requiredFiles = ["tokenizer.json", "tokenizer_config.json"]
        return requiredFiles.allSatisfy { fileName in
            let fileURL = folderURL.appendingPathComponent(fileName, isDirectory: false)
            guard fileManager.fileExists(atPath: fileURL.path(percentEncoded: false)),
                  let attributes = try? fileManager.attributesOfItem(atPath: fileURL.path(percentEncoded: false)),
                  let fileSize = (attributes[.size] as? NSNumber)?.int64Value else {
                return false
            }
            return fileSize > 0
        }
    }

    nonisolated private static func containsRequiredModelComponents(at folderURL: URL) -> Bool {
        let fm = FileManager.default
        let required = ["AudioEncoder.mlmodelc", "MelSpectrogram.mlmodelc", "TextDecoder.mlmodelc"]
        return required.allSatisfy { component in
            fm.fileExists(atPath: folderURL.appendingPathComponent(component, isDirectory: true).path(percentEncoded: false))
        }
    }

    nonisolated private static func directorySize(at url: URL) -> Int64 {
        let fm = FileManager.default
        guard let enumerator = fm.enumerator(
            at: url,
            includingPropertiesForKeys: [.isRegularFileKey, .fileSizeKey],
            options: [.skipsHiddenFiles]
        ) else {
            return 0
        }

        var total: Int64 = 0
        for case let fileURL as URL in enumerator {
            guard let values = try? fileURL.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey]),
                  values.isRegularFile == true,
                  let size = values.fileSize else {
                continue
            }
            total += Int64(size)
        }
        return total
    }

    private func cleanupStorageDirectory() {
        try? FileManager.default.removeItem(at: storageDirectoryURL)
    }
}
