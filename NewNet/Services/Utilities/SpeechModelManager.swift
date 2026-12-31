import Combine
import CryptoKit
import Darwin
import Foundation
import TinyASR
import os.log
import zlib

enum SpeechModelError: LocalizedError {
    case modelNotDownloaded
    case modelAssetsUnavailable
    case downloadFailed(String)
    case decompressionFailed(String)
    case integrityCheckFailed(String)
    case engineLoadFailed(String)
    case transcriptionFailed(String)
    case cancelled
    case emptyTranscription

    var errorDescription: String? {
        switch self {
        case .modelNotDownloaded:
            return "TinyASR (English) is not downloaded yet. Download it in Settings first."
        case .modelAssetsUnavailable:
            return "Speech model files could not be verified. Please try downloading again."
        case .downloadFailed(let reason):
            return "Speech model download failed: \(reason)"
        case .decompressionFailed(let reason):
            return "Failed to unpack speech model files: \(reason)"
        case .integrityCheckFailed(let reason):
            return "Speech model integrity check failed: \(reason)"
        case .engineLoadFailed(let reason):
            return "Failed to load TinyASR model: \(reason)"
        case .transcriptionFailed(let reason):
            return "Transcription failed: \(reason)"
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
    func prepareModelAssets(spec: SpeechModelSpec, storageDirectory: URL) async throws
    func loadModel(context: SpeechModelLoadContext) async throws
    func transcribeEnglish(
        samples: [Float],
        context: SpeechModelLoadContext,
        onModelLoaded: (@Sendable () -> Void)?
    ) async throws -> String
    func unload() async
}

private nonisolated struct TinyASRModelHandle: @unchecked Sendable {
    let pointer: OpaquePointer
}

enum GzipDecompressor {
    nonisolated static func decompressFile(
        at sourceURL: URL,
        to destinationURL: URL,
        maxOutputBytes: Int64
    ) throws {
        let chunkSize = 65_536
        let inputHandle = try FileHandle(forReadingFrom: sourceURL)
        defer { try? inputHandle.close() }

        let tempDestinationURL = destinationURL.appendingPathExtension("tmp")
        let fm = FileManager.default
        try? fm.removeItem(at: tempDestinationURL)
        guard fm.createFile(atPath: tempDestinationURL.path(percentEncoded: false), contents: nil) else {
            throw SpeechModelError.decompressionFailed("Could not create temporary file for \(destinationURL.lastPathComponent).")
        }

        let outputHandle: FileHandle
        do {
            outputHandle = try FileHandle(forWritingTo: tempDestinationURL)
        } catch {
            try? fm.removeItem(at: tempDestinationURL)
            throw error
        }

        var didSucceed = false
        defer {
            try? outputHandle.close()
            if !didSucceed {
                try? fm.removeItem(at: tempDestinationURL)
            }
        }

        var stream = z_stream()
        let initStatus = inflateInit2_(
            &stream,
            16 + MAX_WBITS,
            ZLIB_VERSION,
            Int32(MemoryLayout<z_stream>.size)
        )
        guard initStatus == Z_OK else {
            throw SpeechModelError.decompressionFailed("zlib initialization failed (\(initStatus)).")
        }
        defer { inflateEnd(&stream) }

        var outBuffer = [UInt8](repeating: 0, count: chunkSize)
        var reachedStreamEnd = false
        var needsReset = false
        var totalWrittenBytes: Int64 = 0

        while true {
            try Task.checkCancellation()
            let chunk = try inputHandle.read(upToCount: chunkSize) ?? Data()
            if chunk.isEmpty {
                break
            }

            if needsReset {
                let resetStatus = inflateReset(&stream)
                guard resetStatus == Z_OK else {
                    throw SpeechModelError.decompressionFailed("zlib reset failed (\(resetStatus)).")
                }
                needsReset = false
            }
            reachedStreamEnd = false

            try chunk.withUnsafeBytes { rawBuffer in
                guard let baseAddress = rawBuffer.bindMemory(to: Bytef.self).baseAddress else { return }
                stream.next_in = UnsafeMutablePointer(mutating: baseAddress)
                stream.avail_in = uInt(rawBuffer.count)

                while stream.avail_in > 0 {
                    try Task.checkCancellation()
                    if needsReset {
                        let resetStatus = inflateReset(&stream)
                        guard resetStatus == Z_OK else {
                            throw SpeechModelError.decompressionFailed("zlib reset failed (\(resetStatus)).")
                        }
                        needsReset = false
                        reachedStreamEnd = false
                    }

                    let status: Int32 = outBuffer.withUnsafeMutableBytes { outRaw in
                        guard let outPtr = outRaw.bindMemory(to: Bytef.self).baseAddress else {
                            return Z_STREAM_ERROR
                        }
                        stream.next_out = outPtr
                        stream.avail_out = uInt(chunkSize)
                        return inflate(&stream, Z_NO_FLUSH)
                    }

                    let produced = chunkSize - Int(stream.avail_out)
                    if produced > 0 {
                        totalWrittenBytes += Int64(produced)
                        guard totalWrittenBytes <= maxOutputBytes else {
                            throw SpeechModelError.decompressionFailed(
                                "\(destinationURL.lastPathComponent) exceeded maximum expected unpacked size."
                            )
                        }
                        try outputHandle.write(contentsOf: outBuffer[0..<produced])
                    }

                    if status == Z_STREAM_END {
                        reachedStreamEnd = true
                        needsReset = true
                    } else if status != Z_OK {
                        throw SpeechModelError.decompressionFailed("Corrupted gzip archive (\(status)).")
                    }
                }
            }
        }

        guard reachedStreamEnd else {
            throw SpeechModelError.decompressionFailed("Unexpected end of gzip stream for \(sourceURL.lastPathComponent).")
        }

        try outputHandle.synchronize()
        try outputHandle.close()
        try? fm.removeItem(at: destinationURL)
        try fm.moveItem(at: tempDestinationURL, to: destinationURL)
        didSucceed = true
    }
}

nonisolated enum SpeechAssetVerification {
    static func sha256Hex(ofFileAt url: URL) throws -> String {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }

        var hasher = SHA256()
        while autoreleasepool(invoking: {
            let chunk = handle.readData(ofLength: 1_048_576)
            if chunk.isEmpty {
                return false
            }
            hasher.update(data: chunk)
            return true
        }) {}

        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }

    static func verifyFile(at url: URL, expectedSHA256: String, label: String) throws {
        let actual = try sha256Hex(ofFileAt: url)
        guard actual == expectedSHA256.lowercased() else {
            throw SpeechModelError.integrityCheckFailed("SHA-256 mismatch for \(label).")
        }
    }
}

private nonisolated final class SpeechAssetDownloadDelegate: NSObject, URLSessionDownloadDelegate, @unchecked Sendable {
    private let allowedHosts: Set<String>
    private let maxCompressedBytes: Int64
    private let onProgress: @Sendable (Int64, Int64) -> Void
    private let lock = NSLock()
    private var continuation: CheckedContinuation<URL, Error>?
    private var exceededSizeLimit = false

    init(
        allowedHosts: Set<String>,
        maxCompressedBytes: Int64,
        onProgress: @escaping @Sendable (Int64, Int64) -> Void
    ) {
        self.allowedHosts = Set(allowedHosts.map { $0.lowercased() })
        self.maxCompressedBytes = maxCompressedBytes
        self.onProgress = onProgress
    }

    func download(request: URLRequest, using session: URLSession) async throws -> URL {
        let task = session.downloadTask(with: request)
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { cont in
                lock.withLock {
                    continuation = cont
                }
                task.resume()
            }
        } onCancel: {
            task.cancel()
        }
    }

    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest,
        completionHandler: @escaping @Sendable (URLRequest?) -> Void
    ) {
        guard let url = request.url,
              url.scheme?.lowercased() == "https",
              let host = url.host?.lowercased(),
              allowedHosts.contains(host) else {
            completionHandler(nil)
            return
        }
        completionHandler(request)
    }

    func urlSession(
        _ session: URLSession,
        downloadTask: URLSessionDownloadTask,
        didWriteData bytesWritten: Int64,
        totalBytesWritten: Int64,
        totalBytesExpectedToWrite: Int64
    ) {
        if totalBytesWritten > maxCompressedBytes {
            lock.withLock {
                exceededSizeLimit = true
            }
            downloadTask.cancel()
            return
        }
        onProgress(totalBytesWritten, totalBytesExpectedToWrite)
    }

    func urlSession(
        _ session: URLSession,
        downloadTask: URLSessionDownloadTask,
        didFinishDownloadingTo location: URL
    ) {
        if let httpResponse = downloadTask.response as? HTTPURLResponse,
           !(200..<300).contains(httpResponse.statusCode) {
            resumeOnce(with: .failure(SpeechModelError.downloadFailed("HTTP \(httpResponse.statusCode).")))
            return
        }

        let stagingURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("newnet-speech-\(UUID().uuidString).gz.part")
        do {
            try? FileManager.default.removeItem(at: stagingURL)
            try FileManager.default.moveItem(at: location, to: stagingURL)
            resumeOnce(with: .success(stagingURL))
        } catch {
            resumeOnce(with: .failure(error))
        }
    }

    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        didCompleteWithError error: Error?
    ) {
        guard let error else { return }
        let hitLimit = lock.withLock { exceededSizeLimit }
        if hitLimit {
            resumeOnce(with: .failure(SpeechModelError.downloadFailed("Downloaded archive exceeded maximum size limit.")))
        } else {
            resumeOnce(with: .failure(error))
        }
    }

    private func resumeOnce(with result: Result<URL, Error>) {
        let cont: CheckedContinuation<URL, Error>? = lock.withLock {
            let current = continuation
            continuation = nil
            return current
        }
        cont?.resume(with: result)
    }
}

private actor SpeechTinyASREngine: SpeechEngineProtocol {
    private static let logger = Logger(
        subsystem: Bundle.main.bundleIdentifier ?? "NewNet",
        category: "SpeechTinyASREngine"
    )
    private static let allowedDownloadHosts: Set<String> = [
        "raw.githubusercontent.com",
        "github.com"
    ]

    private var loadedModels: TinyASRModelHandle?
    private var loadedModelPath: String?
    private var activeLoadTask: Task<Void, Error>?
    private var activeLoadTaskID: UUID?
    private var activeTranscriptionTasks: [UUID: Task<Void, Never>] = [:]
    private var generation: UInt64 = 0

    deinit {
        if let loadedModels {
            tinyasr_free(loadedModels.pointer)
        }
    }

    func downloadModel(
        spec: SpeechModelSpec,
        storageDirectory: URL,
        onProgress: @escaping @Sendable (Double) -> Void
    ) async throws -> URL {
        let modelFolder = SpeechModelManager.modelFolderURL(for: spec, in: storageDirectory)
        let fm = FileManager.default
        try fm.createDirectory(at: modelFolder, withIntermediateDirectories: true)

        let totalBytes = max(spec.assets.reduce(Int64(0)) { $0 + $1.compressedSizeBytes }, 1)
        var completedBytes: Int64 = 0

        for asset in spec.assets {
            try Task.checkCancellation()
            guard asset.downloadURL.scheme?.lowercased() == "https",
                  let host = asset.downloadURL.host?.lowercased(),
                  Self.allowedDownloadHosts.contains(host) else {
                throw SpeechModelError.downloadFailed("Untrusted download host for \(asset.fileName).")
            }

            let archiveURL = modelFolder.appendingPathComponent("\(asset.fileName).gz", isDirectory: false)
            try? fm.removeItem(at: archiveURL)

            let maxBytes = max(asset.compressedSizeBytes * 2, asset.compressedSizeBytes + 1_048_576)
            let baseCompleted = completedBytes
            let delegate = SpeechAssetDownloadDelegate(
                allowedHosts: Self.allowedDownloadHosts,
                maxCompressedBytes: maxBytes,
                onProgress: { written, expected in
                    let denom = expected > 0 ? expected : asset.compressedSizeBytes
                    let scaled = denom > 0
                        ? Int64((Double(min(written, denom)) / Double(denom)) * Double(asset.compressedSizeBytes))
                        : min(written, asset.compressedSizeBytes)
                    let fraction = min(max(Double(baseCompleted + scaled) / Double(totalBytes), 0), 0.99)
                    onProgress(fraction)
                }
            )
            let session = URLSession(configuration: .ephemeral, delegate: delegate, delegateQueue: nil)
            defer { session.finishTasksAndInvalidate() }

            var request = URLRequest(url: asset.downloadURL)
            request.timeoutInterval = 120

            let tempDownloadedURL = try await delegate.download(request: request, using: session)
            var movedArchive = false
            defer {
                if !movedArchive {
                    try? fm.removeItem(at: tempDownloadedURL)
                }
            }

            try Task.checkCancellation()
            try SpeechAssetVerification.verifyFile(
                at: tempDownloadedURL,
                expectedSHA256: asset.compressedSHA256,
                label: "\(asset.fileName).gz"
            )

            try? fm.removeItem(at: archiveURL)
            try fm.moveItem(at: tempDownloadedURL, to: archiveURL)
            movedArchive = true

            completedBytes += asset.compressedSizeBytes
            onProgress(min(max(Double(completedBytes) / Double(totalBytes), 0), 1))
        }

        return modelFolder
    }

    func prepareModelAssets(spec: SpeechModelSpec, storageDirectory: URL) async throws {
        try Task.checkCancellation()
        let modelFolder = SpeechModelManager.modelFolderURL(for: spec, in: storageDirectory)

        try await Task.detached(priority: .userInitiated) {
            let fm = FileManager.default
            for asset in spec.assets {
                try Task.checkCancellation()
                let archiveURL = modelFolder.appendingPathComponent("\(asset.fileName).gz", isDirectory: false)
                let outputURL = modelFolder.appendingPathComponent(asset.fileName, isDirectory: false)

                guard fm.fileExists(atPath: archiveURL.path(percentEncoded: false)) else {
                    throw SpeechModelError.modelAssetsUnavailable
                }

                try SpeechAssetVerification.verifyFile(
                    at: archiveURL,
                    expectedSHA256: asset.compressedSHA256,
                    label: "\(asset.fileName).gz"
                )

                let maxUncompressed = max(asset.uncompressedSizeBytes * 2, asset.uncompressedSizeBytes + 1_048_576)
                try GzipDecompressor.decompressFile(
                    at: archiveURL,
                    to: outputURL,
                    maxOutputBytes: maxUncompressed
                )

                try SpeechAssetVerification.verifyFile(
                    at: outputURL,
                    expectedSHA256: asset.uncompressedSHA256,
                    label: asset.fileName
                )
                try? fm.removeItem(at: archiveURL)
            }

            // Clean up legacy WhisperKit directory if upgrading from an earlier NewNet version.
            let legacyWhisperDir = storageDirectory.appendingPathComponent("models", isDirectory: true)
            if fm.fileExists(atPath: legacyWhisperDir.path(percentEncoded: false)) {
                try? fm.removeItem(at: legacyWhisperDir)
            }
        }.value
    }

    func loadModel(context: SpeechModelLoadContext) async throws {
        _ = try await loadOrReuseModels(context: context)
    }

    private func loadOrReuseModels(context: SpeechModelLoadContext) async throws -> TinyASRModelHandle {
        let folderPath = context.modelFolderURL.path(percentEncoded: false)
        if let existing = loadedModels, loadedModelPath == folderPath {
            return existing
        }

        let requestGeneration = generation

        if let activeLoadTask {
            try await activeLoadTask.value
            guard generation == requestGeneration, !Task.isCancelled,
                  let loaded = loadedModels, loadedModelPath == folderPath else {
                throw CancellationError()
            }
            return loaded
        }

        let loadID = UUID()
        let asrURL = context.modelFolderURL.appendingPathComponent(context.spec.modelFileName, isDirectory: false)
        let vadURL = context.modelFolderURL.appendingPathComponent(context.spec.vadFileName, isDirectory: false)
        let paraURL = context.modelFolderURL.appendingPathComponent(context.spec.paragrapherFileName, isDirectory: false)
        let assets = context.spec.assets

        let task = Task<Void, Error> {
            let handle = try await Task.detached(priority: .userInitiated) { () -> TinyASRModelHandle in
                try Task.checkCancellation()

                // Verify model checksums before loading into native C/ONNX memory.
                for asset in assets {
                    let assetURL = context.modelFolderURL.appendingPathComponent(asset.fileName, isDirectory: false)
                    try SpeechAssetVerification.verifyFile(
                        at: assetURL,
                        expectedSHA256: asset.uncompressedSHA256,
                        label: asset.fileName
                    )
                }

                try Task.checkCancellation()
                let asrPath = asrURL.path(percentEncoded: false)
                let vadPath = vadURL.path(percentEncoded: false)
                let paraPath = paraURL.path(percentEncoded: false)

                var errBuf = [CChar](repeating: 0, count: 512)
                guard let ptr = asrPath.withCString({ asrCStr in
                    vadPath.withCString { vadCStr in
                        tinyasr_load_file(asrCStr, vadCStr, &errBuf, errBuf.count)
                    }
                }) else {
                    let reason = Self.cErrorString(from: errBuf, fallback: "Unable to initialize TinyASR model.")
                    throw SpeechModelError.engineLoadFailed(reason)
                }

                if FileManager.default.fileExists(atPath: paraPath) {
                    var paraErr = [CChar](repeating: 0, count: 512)
                    let ok = paraPath.withCString { paraCStr in
                        tinyasr_set_para_file(ptr, paraCStr, &paraErr, paraErr.count)
                    }
                    if ok != 1 {
                        let reason = Self.cErrorString(from: paraErr, fallback: "Unknown error")
                        Self.logger.warning("Optional tinypar load skipped: \(reason)")
                    }
                }

                tinyasr_set_parallel_for(ptr, Self.gcdParallelFor, nil, Self.performanceCoreCount())
                return TinyASRModelHandle(pointer: ptr)
            }.value

            guard !Task.isCancelled, self.generation == requestGeneration else {
                tinyasr_free(handle.pointer)
                throw CancellationError()
            }

            if let previous = self.loadedModels {
                tinyasr_free(previous.pointer)
            }
            self.loadedModels = handle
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
                  let loaded = loadedModels, loadedModelPath == folderPath else {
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
        let handle = try await loadOrReuseModels(context: context)
        onModelLoaded?()

        let languageCode = context.spec.languageCode
        let taskID = UUID()
        let workTask = Task.detached(priority: .userInitiated) { () -> String in
            try Task.checkCancellation()
            var errBuf = [CChar](repeating: 0, count: 512)
            guard let file = languageCode.withCString({ langCStr in
                tinyasr_file_new(handle.pointer, langCStr, 4, &errBuf, errBuf.count)
            }) else {
                let reason = Self.cErrorString(from: errBuf, fallback: "Failed to start transcription.")
                throw SpeechModelError.transcriptionFailed(reason)
            }
            defer { tinyasr_file_free(file) }

            let decoder = JSONDecoder()
            var transcript = ""
            let chunkSize = 160_000 // 10 seconds at 16 kHz

            var offset = 0
            while offset < samples.count {
                try Task.checkCancellation()
                let end = min(offset + chunkSize, samples.count)
                samples[offset..<end].withUnsafeBufferPointer { slice in
                    guard let base = slice.baseAddress else { return }
                    tinyasr_file_push(file, base, slice.count)
                }
                offset = end

                while let jsonPtr = tinyasr_file_next(file) {
                    try Task.checkCancellation()
                    try Self.appendJSONWords(from: jsonPtr, decoder: decoder, to: &transcript)
                }
            }

            try Task.checkCancellation()
            tinyasr_file_finish(file)

            while let jsonPtr = tinyasr_file_next(file) {
                try Task.checkCancellation()
                try Self.appendJSONWords(from: jsonPtr, decoder: decoder, to: &transcript)
            }

            return transcript.trimmingCharacters(in: .whitespacesAndNewlines)
        }

        let barrier = Task<Void, Never> {
            _ = try? await workTask.value
        }
        activeTranscriptionTasks[taskID] = barrier
        defer {
            activeTranscriptionTasks.removeValue(forKey: taskID)
        }

        return try await withTaskCancellationHandler {
            try await workTask.value
        } onCancel: {
            workTask.cancel()
        }
    }

    func unload() async {
        generation &+= 1
        let taskToCancel = activeLoadTask
        activeLoadTask = nil
        activeLoadTaskID = nil
        taskToCancel?.cancel()
        _ = try? await taskToCancel?.value

        let pendingTranscriptions = Array(activeTranscriptionTasks.values)
        for task in pendingTranscriptions {
            await task.value
        }

        let existing = loadedModels
        loadedModels = nil
        loadedModelPath = nil

        if let existing {
            tinyasr_free(existing.pointer)
        }
    }

    // MARK: - Helpers

    private nonisolated static func appendJSONWords(
        from jsonPtr: UnsafePointer<CChar>,
        decoder: JSONDecoder,
        to transcript: inout String
    ) throws {
        let jsonData = Data(bytes: jsonPtr, count: strlen(jsonPtr))
        let words = try decoder.decode([TinyASRWord].self, from: jsonData)
        TinyASRTranscriptFormatter.append(words: words, to: &transcript)
    }

    private nonisolated static func cErrorString(from buffer: [CChar], fallback: String) -> String {
        let prefix = buffer.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }
        let decoded = String(decoding: prefix, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        return decoded.isEmpty ? fallback : decoded
    }

    private nonisolated static func performanceCoreCount() -> UInt32 {
        var count: Int32 = 0
        var size = MemoryLayout<Int32>.size
        if sysctlbyname("hw.perflevel0.physicalcpu", &count, &size, nil, 0) == 0, count > 0 {
            return UInt32(count)
        }
        return UInt32(max(1, min(ProcessInfo.processInfo.activeProcessorCount, 4)))
    }

    private nonisolated static let gcdParallelFor: tinyasr_parallel_for = { _, count, task, ctx in
        guard let task, count > 0 else { return }
        nonisolated(unsafe) let unsafeCtx = ctx
        DispatchQueue.concurrentPerform(iterations: count) { index in
            task(unsafeCtx, index)
        }
    }
}

@MainActor
final class SpeechModelManager: ObservableObject {
    private static let logger = Logger(
        subsystem: Bundle.main.bundleIdentifier ?? "NewNet",
        category: "SpeechModelManager"
    )

    let spec: SpeechModelSpec = .tinyASREnglish
    let storageDirectoryURL: URL

    @Published private(set) var modelState: SpeechModelState = .notDownloaded
    @Published private(set) var runtimeLoadState: SpeechModelRuntimeState = .unloaded

    private let engine: any SpeechEngineProtocol
    private var downloadTask: Task<Void, Never>?
    private var pendingDownloadCleanupTask: Task<Void, Never>?
    private var prepareTask: Task<Void, Never>?
    private var pendingLifecycleTask: Task<Void, Never>?
    private var isDeleting = false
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

        self.engine = engine ?? SpeechTinyASREngine()
        refreshModelStateFromDisk()
    }

    var isModelReady: Bool {
        modelState.isReady && !isDeleting
    }

    func refreshModelStateFromDisk() {
        guard !modelState.isBusy, !isDeleting else { return }

        if let folder = findDownloadedModelFolder() {
            let size = Self.directorySize(at: folder)
            modelState = .ready(sizeOnDiskBytes: size)
            Self.logger.info("Found TinyASR model on disk at \(folder.path(percentEncoded: false))")
        } else {
            modelState = .notDownloaded
            if runtimeLoadState != .unloaded {
                runtimeLoadState = .unloaded
            }
        }
    }

    func refreshModelStateFromDiskAsync() {
        guard !modelState.isBusy, !isDeleting else { return }
        let storageDir = storageDirectoryURL
        let spec = self.spec
        let gen = downloadGeneration
        Task { [weak self] in
            let diskInfo = await Task.detached(priority: .utility) { () -> (URL, Int64)? in
                guard let folder = SpeechModelManager.locateModelFolder(in: storageDir, spec: spec) else {
                    return nil
                }
                let size = SpeechModelManager.directorySize(at: folder)
                return (folder, size)
            }.value

            guard let self, self.downloadGeneration == gen, !self.modelState.isBusy, !self.isDeleting else { return }
            if let (folder, size) = diskInfo {
                self.modelState = .ready(sizeOnDiskBytes: size)
                Self.logger.info("Found TinyASR model on disk at \(folder.path(percentEncoded: false))")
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
        let previousCleanupTask = pendingDownloadCleanupTask
        let previousLifecycleTask = pendingLifecycleTask

        modelState = .downloading(progress: 0)

        let spec = self.spec
        let storageDir = self.storageDirectoryURL
        let engine = self.engine

        downloadTask = Task { [weak self] in
            _ = await previousDownloadTask?.value
            _ = await previousCleanupTask?.value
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

                self.modelState = .preparing
                try await engine.prepareModelAssets(spec: spec, storageDirectory: storageDir)

                try Task.checkCancellation()
                guard self.downloadGeneration == downloadGen else { throw CancellationError() }
                guard Self.containsRequiredModelComponents(at: downloadedFolder, spec: spec) else {
                    throw SpeechModelError.modelAssetsUnavailable
                }

                let totalSize = Self.directorySize(at: downloadedFolder)
                self.modelState = .ready(sizeOnDiskBytes: totalSize)
                Self.logger.info("TinyASR model downloaded and verified (\(totalSize) bytes)")
            } catch is CancellationError {
                if self.downloadGeneration == downloadGen {
                    self.cleanupStorageDirectory()
                    self.modelState = .notDownloaded
                    Self.logger.info("TinyASR model download cancelled")
                }
            } catch {
                if self.downloadGeneration == downloadGen {
                    self.modelState = .failed(message: error.localizedDescription)
                    Self.logger.error("TinyASR model download failed: \(error.localizedDescription)")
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

        let previousCleanup = pendingDownloadCleanupTask
        pendingDownloadCleanupTask = Task { @MainActor [weak self] in
            _ = await previousCleanup?.value
            taskToCancel?.cancel()
            _ = await taskToCancel?.value
            guard let self, self.downloadGeneration == cancelGen else { return }
            self.cleanupStorageDirectory()
            self.pendingDownloadCleanupTask = nil
            Self.logger.info("TinyASR model download cancelled")
        }
    }

    func deleteModel() {
        downloadGeneration &+= 1
        downloadTask?.cancel()
        downloadTask = nil
        prepareTask?.cancel()
        prepareTask = nil
        lifecycleGeneration &+= 1
        isDeleting = true
        runtimeLoadState = .unloaded
        modelState = .notDownloaded

        let previousCleanup = pendingDownloadCleanupTask
        let previousTask = pendingLifecycleTask
        let engine = self.engine
        let gen = lifecycleGeneration
        let storageDir = self.storageDirectoryURL
        pendingLifecycleTask = Task { [weak self] in
            _ = await previousCleanup?.value
            _ = await previousTask?.value
            await engine.unload()
            await Task.detached(priority: .utility) {
                try? FileManager.default.removeItem(at: storageDir)
            }.value
            await MainActor.run {
                guard let self else { return }
                guard self.lifecycleGeneration == gen else { return }
                self.isDeleting = false
                self.runtimeLoadState = .unloaded
                self.modelState = .notDownloaded
                self.pendingLifecycleTask = nil
                Self.logger.info("Deleted TinyASR model from disk")
            }
        }
    }

    func prepareModelInMemory(prewarm: Bool) {
        guard !isDeleting, let folder = findDownloadedModelFolder(), !modelState.isBusy else { return }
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
            if Task.isCancelled {
                await MainActor.run {
                    guard let self, self.lifecycleGeneration == gen else { return }
                    self.runtimeLoadState = .unloaded
                    self.prepareTask = nil
                    self.pendingLifecycleTask = nil
                }
                return
            }
            do {
                try await engine.loadModel(context: context)
                await MainActor.run {
                    guard let self, self.lifecycleGeneration == gen else { return }
                    self.runtimeLoadState = .loaded
                    self.prepareTask = nil
                    self.pendingLifecycleTask = nil
                }
            } catch is CancellationError {
                await MainActor.run {
                    guard let self, self.lifecycleGeneration == gen else { return }
                    self.runtimeLoadState = .unloaded
                    self.prepareTask = nil
                    self.pendingLifecycleTask = nil
                }
            } catch {
                await MainActor.run {
                    guard let self, self.lifecycleGeneration == gen else { return }
                    self.runtimeLoadState = .failed(error.localizedDescription)
                    self.prepareTask = nil
                    self.pendingLifecycleTask = nil
                    Self.logger.error("Failed to load TinyASR model: \(error.localizedDescription)")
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
                self.pendingLifecycleTask = nil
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
        while let activeLifecycle = pendingLifecycleTask {
            await activeLifecycle.value
        }

        guard !isDeleting, let folder = findDownloadedModelFolder() else {
            refreshModelStateFromDisk()
            throw SpeechModelError.modelNotDownloaded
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
        Self.locateModelFolder(in: storageDirectoryURL, spec: spec)
    }

    nonisolated static func modelFolderURL(for spec: SpeechModelSpec, in rootURL: URL) -> URL {
        rootURL.appendingPathComponent(spec.id, isDirectory: true)
    }

    nonisolated static func locateModelFolder(in rootURL: URL, spec: SpeechModelSpec = .tinyASREnglish) -> URL? {
        let fm = FileManager.default
        guard fm.fileExists(atPath: rootURL.path(percentEncoded: false)) else {
            return nil
        }

        let candidates = [
            modelFolderURL(for: spec, in: rootURL),
            rootURL
        ]
        return candidates.first { containsRequiredModelComponents(at: $0, spec: spec) }
    }

    nonisolated static func containsRequiredModelComponents(at folderURL: URL, spec: SpeechModelSpec) -> Bool {
        let fm = FileManager.default
        let requiredFiles = [spec.modelFileName, spec.vadFileName, spec.paragrapherFileName]
        return requiredFiles.allSatisfy { fileName in
            let fileURL = folderURL.appendingPathComponent(fileName, isDirectory: false)
            guard fm.fileExists(atPath: fileURL.path(percentEncoded: false)),
                  let attributes = try? fm.attributesOfItem(atPath: fileURL.path(percentEncoded: false)),
                  let fileSize = (attributes[.size] as? NSNumber)?.int64Value else {
                return false
            }
            return fileSize > 0
        }
    }

    nonisolated private static func directorySize(at url: URL) -> Int64 {
        let fm = FileManager.default
        guard let contents = try? fm.contentsOfDirectory(
            at: url,
            includingPropertiesForKeys: [.isRegularFileKey, .fileSizeKey],
            options: [.skipsHiddenFiles]
        ) else {
            return 0
        }

        var total: Int64 = 0
        for fileURL in contents {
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
