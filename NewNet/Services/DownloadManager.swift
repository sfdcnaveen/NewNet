import AppKit
import Combine
import Foundation
import UserNotifications
import os

enum DownloadSubmissionResult: Equatable {
    case accepted
    case rejected(String)
}

enum DownloadPreparationResult {
    case queued
    case requiresFormatSelection(YTDLPMediaInfo)
    case rejected(String)
}

actor TransferLimiter {
    private var windowStart = Date()
    private var bytesTransferredInWindow = 0

    func awaitPermit(for bytes: Int, limitKBps: Int) async throws {
        guard limitKBps > 0, bytes > 0 else { return }

        let byteLimit = max(limitKBps * 1024, 1024)
        var remainingBytes = bytes

        while remainingBytes > 0 {
            try Task.checkCancellation()

            let now = Date()
            if now.timeIntervalSince(windowStart) >= 1 {
                windowStart = now
                bytesTransferredInWindow = 0
            }

            let availableInWindow = byteLimit - bytesTransferredInWindow
            if availableInWindow > 0 {
                let grant = min(remainingBytes, availableInWindow)
                bytesTransferredInWindow += grant
                remainingBytes -= grant
                if remainingBytes == 0 {
                    return
                }
            }

            let sleepDuration = max(0.05, 1 - now.timeIntervalSince(windowStart))
            try await Task.sleep(nanoseconds: UInt64(sleepDuration * 1_000_000_000))
        }
    }
}

actor SegmentFileStore {
    private let baseURL: URL
    private var handles: [String: FileHandle] = [:]

    init(fileManager: FileManager = .default) {
        let supportURL = try? fileManager.url(
            for: .applicationSupportDirectory,
            in: .userDomainMask,
            appropriateFor: nil,
            create: true
        )

        baseURL = (supportURL ?? URL(fileURLWithPath: NSTemporaryDirectory()))
            .appendingPathComponent("NewNet/Segments", isDirectory: true)

        try? fileManager.createDirectory(at: baseURL, withIntermediateDirectories: true)
    }

    func prepareSegment(downloadID: UUID, segmentIndex: Int, preserveExisting: Bool) throws {
        let directory = baseURL.appendingPathComponent(downloadID.uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)

        let url = segmentURL(downloadID: downloadID, segmentIndex: segmentIndex)
        if !FileManager.default.fileExists(atPath: url.path(percentEncoded: false)) {
            FileManager.default.createFile(atPath: url.path(percentEncoded: false), contents: nil)
        } else if !preserveExisting {
            try FileManager.default.removeItem(at: url)
            FileManager.default.createFile(atPath: url.path(percentEncoded: false), contents: nil)
        }

        let key = handleKey(downloadID: downloadID, segmentIndex: segmentIndex)
        if handles[key] == nil {
            let handle = try FileHandle(forWritingTo: url)
            try handle.seekToEnd()
            handles[key] = handle
        }
    }

    func append(_ data: Data, downloadID: UUID, segmentIndex: Int) throws {
        try prepareSegment(downloadID: downloadID, segmentIndex: segmentIndex, preserveExisting: true)
        let key = handleKey(downloadID: downloadID, segmentIndex: segmentIndex)
        guard let handle = handles[key] else { return }
        try handle.write(contentsOf: data)
    }

    func closeHandles(for downloadID: UUID) {
        let prefix = downloadID.uuidString
        for key in handles.keys where key.hasPrefix(prefix) {
            try? handles[key]?.close()
            handles.removeValue(forKey: key)
        }
    }

    func merge(_ item: DownloadItem) throws {
        closeHandles(for: item.id)

        let destination = item.destinationURL
        let parent = destination.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: parent, withIntermediateDirectories: true)

        let stagingURL = parent.appendingPathComponent(".newnet-merge-\(UUID().uuidString).tmp")
        let fm = FileManager.default
        try? fm.removeItem(at: stagingURL)
        guard fm.createFile(atPath: stagingURL.path(percentEncoded: false), contents: nil) else {
            throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno))
        }

        let destinationHandle = try FileHandle(forWritingTo: stagingURL)
        var didComplete = false
        defer {
            try? destinationHandle.close()
            if !didComplete {
                try? fm.removeItem(at: stagingURL)
            }
        }

        let chunkSize = 1_048_576
        for segment in item.segments.sorted(by: { $0.index < $1.index }) {
            let segmentURL = segmentURL(downloadID: item.id, segmentIndex: segment.index)
            let readHandle = try FileHandle(forReadingFrom: segmentURL)
            defer { try? readHandle.close() }

            while autoreleasepool(invoking: {
                let chunk = readHandle.readData(ofLength: chunkSize)
                if chunk.isEmpty {
                    return false
                }
                destinationHandle.write(chunk)
                return true
            }) {}
        }

        try destinationHandle.synchronize()
        try destinationHandle.close()

        if fm.fileExists(atPath: destination.path(percentEncoded: false)) {
            _ = try fm.replaceItemAt(destination, withItemAt: stagingURL)
        } else {
            try fm.moveItem(at: stagingURL, to: destination)
        }
        didComplete = true
    }

    func removeArtifacts(for downloadID: UUID) throws {
        closeHandles(for: downloadID)
        let directory = baseURL.appendingPathComponent(downloadID.uuidString, isDirectory: true)
        if FileManager.default.fileExists(atPath: directory.path(percentEncoded: false)) {
            try FileManager.default.removeItem(at: directory)
        }
    }

    private func segmentURL(downloadID: UUID, segmentIndex: Int) -> URL {
        baseURL
            .appendingPathComponent(downloadID.uuidString, isDirectory: true)
            .appendingPathComponent("segment-\(segmentIndex).part")
    }

    private func handleKey(downloadID: UUID, segmentIndex: Int) -> String {
        "\(downloadID.uuidString)-\(segmentIndex)"
    }
}

@MainActor
final class DownloadManager: ObservableObject {
    @Published private(set) var items: [DownloadItem]

    private struct Metadata {
        var fileName: String
        var totalBytes: Int64
        var acceptsRanges: Bool
    }

    private let settings: AppSettings
    private let store: DownloadStore
    private let session: URLSession
    private let fileStore = SegmentFileStore()
    private let limiter = TransferLimiter()
    private let ytDLPService = YTDLPService()
    private let logger = Logger(subsystem: Bundle.main.bundleIdentifier ?? "com.newnet", category: "DownloadManager")

    private var segmentTasks: [UUID: [Int: Task<Void, Never>]] = [:]
    private var preparationTasks: [UUID: Task<Void, Never>] = [:]
    private var mergeTasks: [UUID: Task<Void, Never>] = [:]
    private var segmentGenerations: [UUID: UInt64] = [:]
    private var ytDLPTasks: [UUID: YTDLPRunningTask] = [:]
    private var ytDLPPausedIDs: Set<UUID> = []
    private var ytDLPResumePendingIDs: Set<UUID> = []
    private var saveTask: Task<Void, Never>?
    private var terminateObserver: NSObjectProtocol?

    init(settings: AppSettings, store: DownloadStore? = nil) {
        self.settings = settings
        self.store = store ?? DownloadStore()

        let configuration = URLSessionConfiguration.default
        configuration.waitsForConnectivity = true
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        configuration.timeoutIntervalForRequest = 60
        configuration.timeoutIntervalForResource = 60 * 60 * 24
        configuration.httpMaximumConnectionsPerHost = 8

        session = URLSession(configuration: configuration)

        items = self.store.load().sorted(by: { $0.createdAt > $1.createdAt })
        normalizeRestoredState()

        terminateObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.willTerminateNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.flushPendingSave()
            }
        }

        if settings.autoResumeDownloads {
            for item in items where !item.isTerminal {
                resume(id: item.id)
            }
        }
    }

    isolated deinit {
        if let terminateObserver {
            NotificationCenter.default.removeObserver(terminateObserver)
        }
    }

    func prepareDownload(
        from input: String,
        contentPreference: DownloadContentPreference? = nil
    ) async -> DownloadPreparationResult {
        guard let url = validatedURL(from: input) else {
            return .rejected("Enter a valid http or https URL.")
        }

        let effectivePreference = contentPreference ?? settings.preferredMediaType
        let engine: DownloadEngine = ytDLPService.canHandle(url) ? .ytDLP : .native

        if let existingItem = duplicateItem(for: url, engine: engine) {
            if existingItem.isTerminal {
                return .rejected("This link was already downloaded recently.")
            }

            return .rejected("This link is already in your downloads.")
        }

        switch engine {
        case .native:
            enqueue(
                url: url,
                engine: engine,
                contentPreference: effectivePreference,
                ytDLPConfiguration: nil,
                preferredFileName: nil
            )
            return .queued
        case .ytDLP:
            do {
                let mediaInfo = try await ytDLPService.inspectMedia(
                    url: url,
                    settings: settings,
                    preferredContent: effectivePreference
                )
                return .requiresFormatSelection(mediaInfo)
            } catch {
                return .rejected(error.localizedDescription)
            }
        }
    }

    func confirmMediaDownload(
        mediaInfo: YTDLPMediaInfo,
        option: YTDLPDownloadOption,
        customFileName: String? = nil
    ) -> DownloadSubmissionResult {
        if let existingItem = duplicateItem(for: mediaInfo.sourceURL, engine: .ytDLP) {
            let isDifferentClip = existingItem.ytDLPConfiguration?.clipStart != option.configuration.clipStart ||
                                  existingItem.ytDLPConfiguration?.clipEnd != option.configuration.clipEnd ||
                                  existingItem.ytDLPConfiguration?.contentPreference != option.configuration.contentPreference

            if !isDifferentClip {
                if existingItem.isTerminal {
                    return .rejected("This link was already downloaded recently.")
                }

                return .rejected("This link is already in your downloads.")
            }
        }

        let trimmedCustom = customFileName?.trimmingCharacters(in: .whitespacesAndNewlines)
        var baseTitle = (trimmedCustom?.isEmpty == false ? trimmedCustom : nil) ?? mediaInfo.title
        for ext in ["mp4", "m4a", "m4r", "mp3", "gif", "webm", "mov", "mkv", "aac", "wav", "flac"] {
            if baseTitle.lowercased().hasSuffix(".\(ext)") {
                baseTitle = String(baseTitle.dropLast(ext.count + 1))
                break
            }
        }
        let fileName = baseTitle

        enqueue(
            url: mediaInfo.sourceURL,
            engine: .ytDLP,
            contentPreference: option.configuration.contentPreference,
            ytDLPConfiguration: option.configuration,
            preferredFileName: fileName
        )

        return .accepted
    }

    func pause(_ item: DownloadItem) {
        pause(id: item.id)
    }

    func resume(_ item: DownloadItem) {
        resume(id: item.id)
    }

    func open(_ item: DownloadItem) {
        open(id: item.id)
    }

    func showInFinder(_ item: DownloadItem) {
        showInFinder(id: item.id)
    }

    func pause(id: UUID) {
        guard let index = indexOfItem(id: id) else { return }

        switch items[index].engine {
        case .native:
            cancelNativeTasks(for: id)
            items[index].state = .paused
            items[index].errorDescription = nil
            scheduleSave()
        case .ytDLP:
            pauseYTDLP(id: id)
        }
    }

    func resume(id: UUID) {
        guard let index = indexOfItem(id: id) else { return }
        guard items[index].state != .completed else { return }

        items[index].errorDescription = nil

        switch items[index].engine {
        case .native:
            if items[index].segments.isEmpty {
                prepareNativeDownload(id: id)
                return
            }

            items[index].state = .downloading
            scheduleSave()
            startSegments(for: id)
        case .ytDLP:
            startYTDLPDownload(id: id)
        }
    }

    func openDownloadsFolder() {
        NSWorkspace.shared.open(downloadsDirectory)
    }

    func clearRecentDownloads() {
        items.removeAll { $0.isTerminal }
        scheduleSave()
    }

    func removeItem(_ item: DownloadItem) {
        cancelDownloadWork(for: item.id)
        let resolvedItem = items.first(where: { $0.id == item.id }) ?? item
        deletePhysicalFiles(for: resolvedItem)
        if resolvedItem.destinationURL != item.destinationURL {
            deletePhysicalFiles(for: item)
        }
        items.removeAll { $0.id == item.id }
        scheduleSave()
    }

    func remove(id: UUID) {
        cancelDownloadWork(for: id)
        if let item = items.first(where: { $0.id == id }) {
            deletePhysicalFiles(for: item)
        }
        items.removeAll { $0.id == id }
        scheduleSave()
    }

    private func deletePhysicalFiles(for item: DownloadItem) {
        var candidateURLs: Set<URL> = []
        let dest = item.destinationURL.standardizedFileURL
        let downloadsDir = downloadsDirectory.standardizedFileURL

        // 1. Destination URL if inside downloads directory and not the directory itself
        if Self.isContained(dest, within: downloadsDir) && !dest.hasDirectoryPath {
            candidateURLs.insert(dest)
        }

        // 2. Candidate inside downloads directory with sanitized item.fileName
        let safeName = Self.sanitizedSingleFileName(item.fileName, fallback: "")
        if !safeName.isEmpty {
            let fileInDownloads = downloadsDir.appendingPathComponent(safeName).standardizedFileURL
            if Self.isContained(fileInDownloads, within: downloadsDir) {
                candidateURLs.insert(fileInDownloads)
            }
        }

        // 3. Include format extensions, partial or variant artifacts (.part, .ytdl, .m4a if m4r)
        for url in Array(candidateURLs) {
            if url.pathExtension.isEmpty {
                for ext in ["m4r", "mp4", "mp3", "gif", "m4a", "webm", "mov"] {
                    candidateURLs.insert(url.appendingPathExtension(ext))
                }
            }
            candidateURLs.insert(url.appendingPathExtension("part"))
            candidateURLs.insert(url.appendingPathExtension("ytdl"))
            if url.pathExtension.lowercased() == "m4r" {
                candidateURLs.insert(url.deletingPathExtension().appendingPathExtension("m4a"))
                candidateURLs.insert(url.deletingPathExtension().appendingPathExtension("m4a.part"))
            }
        }

        // 4. Attempt moving to Trash first (native macOS), falling back to removeItem
        for fileURL in candidateURLs where Self.isContained(fileURL, within: downloadsDir) {
            let path = fileURL.path(percentEncoded: false)
            if FileManager.default.fileExists(atPath: path) {
                do {
                    try FileManager.default.trashItem(at: fileURL, resultingItemURL: nil)
                    logger.info("Moved downloaded file to trash: \(path)")
                } catch {
                    do {
                        try FileManager.default.removeItem(at: fileURL)
                        logger.info("Removed downloaded file: \(path)")
                    } catch {
                        logger.error("Failed to delete physical file \(path): \(error.localizedDescription)")
                    }
                }
            }
        }
    }

    func ytDLPBinaryDescription() -> String {
        ytDLPService.discoveredBinaryDescription(settings: settings)
    }

    private var downloadsDirectory: URL {
        FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask).first
            ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Downloads", isDirectory: true)
    }

    private func enqueue(
        url: URL,
        engine: DownloadEngine,
        contentPreference: DownloadContentPreference,
        ytDLPConfiguration: YTDLPDownloadConfiguration?,
        preferredFileName: String?
    ) {
        let id = UUID()
        let defaultName = defaultFileName(for: url, engine: engine, preferredFileName: preferredFileName)

        let item = DownloadItem(
            id: id,
            sourceURL: url,
            destinationURL: engine == .ytDLP ? downloadsDirectory : resolvedDestinationURL(for: defaultName),
            fileName: defaultName,
            engine: engine,
            contentPreference: contentPreference,
            ytDLPConfiguration: ytDLPConfiguration,
            state: .queued,
            createdAt: .now,
            totalBytesExpected: 0,
            downloadedBytes: 0,
            supportsResuming: engine == .ytDLP,
            segments: [],
            errorDescription: nil
        )

        items.insert(item, at: 0)
        scheduleSave()
        resume(id: id)

    }

    private func defaultFileName(for url: URL, engine: DownloadEngine, preferredFileName: String?) -> String {
        switch engine {
        case .native:
            return url.lastPathComponent.ifEmpty("Download-\(UUID().uuidString.prefix(6))")
        case .ytDLP:
            return preferredFileName?.trimmingCharacters(in: .whitespacesAndNewlines)
                .ifEmpty(url.host?.replacingOccurrences(of: "www.", with: "") ?? "Media Download")
                ?? (url.host?.replacingOccurrences(of: "www.", with: "") ?? "Media Download")
        }
    }

    private func normalizeRestoredState() {
        for index in items.indices {
            switch items[index].state {
            case .preparing, .downloading, .completing, .queued:
                items[index].state = .paused
            default:
                break
            }

            if items[index].state == .completed,
               items[index].downloadedBytes == 0 || items[index].totalBytesExpected == 0
            {
                syncFileMetrics(for: index)
            }
        }
    }

    private func prepareNativeDownload(id: UUID) {
        guard let index = indexOfItem(id: id) else { return }

        let sourceURL = items[index].sourceURL
        items[index].state = .preparing
        items[index].errorDescription = nil
        scheduleSave()

        preparationTasks[id]?.cancel()
        var createdTask: Task<Void, Never>!
        createdTask = Task { [weak self] in
            guard let self else { return }
            defer {
                if self.preparationTasks[id] == createdTask {
                    self.preparationTasks[id] = nil
                }
            }

            do {
                let metadata = try await self.fetchMetadata(for: sourceURL)
                try Task.checkCancellation()
                guard let refreshedIndex = self.indexOfItem(id: id),
                      self.items[refreshedIndex].state == .preparing else {
                    return
                }

                self.items[refreshedIndex].fileName = metadata.fileName
                self.items[refreshedIndex].destinationURL = self.resolvedDestinationURL(for: metadata.fileName)
                self.items[refreshedIndex].totalBytesExpected = metadata.totalBytes
                self.items[refreshedIndex].supportsResuming = metadata.acceptsRanges && metadata.totalBytes > 0
                self.items[refreshedIndex].segments = self.makeSegments(
                    totalBytes: metadata.totalBytes,
                    supportsRanges: metadata.acceptsRanges
                )
                self.items[refreshedIndex].state = .downloading
                self.scheduleSave()
                self.startSegments(for: id)
            } catch is CancellationError {
                return
            } catch let urlError as URLError where urlError.code == .cancelled {
                return
            } catch {
                self.markFailed(id: id, message: error.localizedDescription)
            }
        }
        preparationTasks[id] = createdTask
    }

    private func startYTDLPDownload(id: UUID) {
        guard let index = indexOfItem(id: id) else { return }
        if ytDLPTasks[id] != nil {
            ytDLPPausedIDs.remove(id)
            ytDLPResumePendingIDs.insert(id)
            return
        }

        items[index].state = .preparing
        items[index].supportsResuming = true
        items[index].errorDescription = nil
        ytDLPPausedIDs.remove(id)
        scheduleSave()

        preparationTasks[id]?.cancel()
        var createdTask: Task<Void, Never>!
        createdTask = Task { [weak self] in
            guard let self else { return }
            defer {
                if self.preparationTasks[id] == createdTask {
                    self.preparationTasks[id] = nil
                }
            }

            do {
                _ = try await self.ytDLPService.ensureInstalled(settings: self.settings)
                try Task.checkCancellation()

                guard let currentIndex = self.indexOfItem(id: id),
                      self.items[currentIndex].state == .preparing else {
                    return
                }
                let itemRequiresFFmpeg = self.ytDLPService.requiresFFmpeg(for: self.items[currentIndex])
                if itemRequiresFFmpeg {
                    _ = try await self.ytDLPService.ensureFFmpegInstalled()
                    try Task.checkCancellation()
                }

                guard let refreshedIndex = self.indexOfItem(id: id),
                      self.items[refreshedIndex].state == .preparing,
                      !self.ytDLPPausedIDs.contains(id) else {
                    return
                }

                self.items[refreshedIndex].state = .downloading
                self.scheduleSave()

                let item = self.items[refreshedIndex]
                let task = try self.ytDLPService.startDownload(item: item, settings: self.settings) { [weak self] event in
                    Task { @MainActor [weak self] in
                        self?.handleYTDLPEvent(event, for: id)
                    }
                }
                self.ytDLPTasks[id] = task
            } catch is CancellationError {
                return
            } catch {
                self.markFailed(id: id, message: error.localizedDescription)
            }
        }
        preparationTasks[id] = createdTask
    }

    private func pauseYTDLP(id: UUID) {
        guard let index = indexOfItem(id: id) else { return }
        preparationTasks[id]?.cancel()
        preparationTasks[id] = nil
        items[index].state = .paused
        items[index].errorDescription = nil
        ytDLPPausedIDs.insert(id)
        ytDLPTasks[id]?.process.interrupt()
        scheduleSave()
    }

    private func handleYTDLPEvent(_ event: YTDLPEvent, for id: UUID) {
        guard let index = indexOfItem(id: id) else { return }

        switch event {
        case .title(let title):
            if items[index].fileName.isEmpty || items[index].fileName == "Media" || items[index].fileName.hasPrefix("HLSPlaylist") {
                items[index].fileName = title
                scheduleSave()
            }

        case .progress(let downloadedBytes, let totalBytes):
            var item = items[index]
            
            // Detect if a new stream started (e.g. video finished, audio starting)
            // If the reported downloaded bytes drop significantly, we reset our tracker.
            if downloadedBytes < item.downloadedBytes && (item.downloadedBytes - downloadedBytes) > 1024 * 1024 {
                item.downloadedBytes = downloadedBytes
            } else {
                item.downloadedBytes = max(item.downloadedBytes, downloadedBytes)
            }
            
            if let totalBytes, totalBytes > 0 {
                item.totalBytesExpected = totalBytes
            } else if item.totalBytesExpected < item.downloadedBytes {
                item.totalBytesExpected = item.downloadedBytes
            }
            item.state = .downloading
            items[index] = item
            scheduleSave()

        case .finalFile(let fileURL):
            guard Self.isContained(fileURL, within: downloadsDirectory) else {
                logger.error("Ignored yt-dlp file outside downloads directory: \(fileURL.path(percentEncoded: false))")
                return
            }
            var targetURL = fileURL
            if items[index].ytDLPConfiguration?.audioFormat == "m4r" && fileURL.pathExtension.lowercased() == "m4a" {
                let m4rURL = fileURL.deletingPathExtension().appendingPathExtension("m4r")
                guard Self.isContained(m4rURL, within: downloadsDirectory) else { return }
                if FileManager.default.fileExists(atPath: m4rURL.path(percentEncoded: false)) {
                    try? FileManager.default.removeItem(at: m4rURL)
                }
                do {
                    try FileManager.default.moveItem(at: fileURL, to: m4rURL)
                    targetURL = m4rURL
                } catch {
                    logger.error("Failed to rename m4a to m4r: \(error.localizedDescription)")
                }
            }

            items[index].destinationURL = targetURL
            items[index].fileName = targetURL.lastPathComponent
            syncFileMetrics(for: index, preferredURL: targetURL)
            items[index].state = .completing
            scheduleSave()

        case .terminated(let exitCode, let message):
            ytDLPTasks[id] = nil
            let wasPaused = ytDLPPausedIDs.remove(id) != nil
            let shouldResume = ytDLPResumePendingIDs.remove(id) != nil

            if exitCode == 0 {
                logger.info("yt-dlp download completed for id: \(id.uuidString)")
                syncFileMetrics(for: index)

                if items[index].totalBytesExpected < items[index].downloadedBytes {
                    items[index].totalBytesExpected = items[index].downloadedBytes
                }

                if items[index].totalBytesExpected == 0, items[index].downloadedBytes > 0 {
                    items[index].totalBytesExpected = items[index].downloadedBytes
                }

                items[index].state = .completed
                items[index].errorDescription = nil
                scheduleSave()
                sendCompletionNotification(for: items[index])
                return
            }

            if shouldResume {
                startYTDLPDownload(id: id)
                return
            }

            if wasPaused {
                logger.info("yt-dlp download paused for id: \(id.uuidString)")
                items[index].state = .paused
                items[index].errorDescription = nil
                scheduleSave()
                return
            }

            var errorMessage = "Media engine exited unexpectedly."
            if let message = message, !message.isEmpty {
                errorMessage = message.replacingOccurrences(of: "ERROR: ", with: "")
            }
            logger.error("yt-dlp download failed for id: \(id.uuidString). Exit code: \(exitCode). Message: \(errorMessage)")
            markFailed(id: id, message: errorMessage)
        }
    }

    private func makeSegments(totalBytes: Int64, supportsRanges: Bool) -> [DownloadSegment] {
        guard supportsRanges, totalBytes > 0 else {
            return [
                DownloadSegment(index: 0, lowerBound: 0, upperBound: max(totalBytes - 1, -1), receivedBytes: 0)
            ]
        }

        let segmentCount = min(settings.maxSegments, max(1, Int(totalBytes / (2 * 1024 * 1024))))
        let count = max(segmentCount, 1)
        let baseSize = totalBytes / Int64(count)
        let remainder = totalBytes % Int64(count)

        var segments: [DownloadSegment] = []
        var cursor: Int64 = 0

        for index in 0..<count {
            let extraByte: Int64 = Int64(index) < remainder ? 1 : 0
            let segmentSize = baseSize + extraByte
            let upperBound = cursor + segmentSize - 1
            segments.append(
                DownloadSegment(index: index, lowerBound: cursor, upperBound: upperBound, receivedBytes: 0)
            )
            cursor = upperBound + 1
        }

        return segments
    }

    private func startSegments(for id: UUID) {
        guard let index = indexOfItem(id: id) else { return }

        for segment in items[index].segments where !segment.isComplete {
            if segmentTasks[id]?[segment.index] != nil {
                continue
            }

        let task = Task(priority: .utility) { [weak self] in
            guard let self else { return }
            let config = await MainActor.run { self.segmentTransferInputs(downloadID: id, segmentIndex: segment.index) }
            guard let config else { return }

            do {
                try await Self.streamSegment(
                    sourceURL: config.sourceURL,
                    supportsResuming: config.supportsResuming,
                    segment: config.segment,
                    session: self.session,
                    fileStore: self.fileStore,
                    limiter: self.limiter,
                    downloadID: id,
                    limitProvider: { [weak self] in
                        await MainActor.run { self?.settings.speedLimitKBps ?? 0 }
                    },
                    onProgress: { [weak self] deltaBytes in
                        await MainActor.run {
                            self?.recordSegmentBytes(deltaBytes, downloadID: id, segmentIndex: segment.index)
                        }
                    }
                )
                await MainActor.run {
                    self.finishSegment(downloadID: id, segmentIndex: segment.index)
                }
            } catch is CancellationError {
                return
            } catch let urlError as URLError where urlError.code == .cancelled {
                return
            } catch {
                await MainActor.run {
                    self.markFailed(id: id, message: error.localizedDescription)
                }
            }
        }

                segmentTasks[id, default: [:]][segment.index] = task
        }
    }

    private struct SegmentTransferInputs: Sendable {
        let sourceURL: URL
        let supportsResuming: Bool
        let segment: DownloadSegment
    }

    private func segmentTransferInputs(downloadID: UUID, segmentIndex: Int) -> SegmentTransferInputs? {
        guard let itemIndex = indexOfItem(id: downloadID) else { return nil }
        let item = items[itemIndex]
        guard let segment = item.segments.first(where: { $0.index == segmentIndex }), !segment.isComplete else {
            return nil
        }
        return SegmentTransferInputs(sourceURL: item.sourceURL, supportsResuming: item.supportsResuming, segment: segment)
    }

    @concurrent
    nonisolated private static func streamSegment(
        sourceURL: URL,
        supportsResuming: Bool,
        segment: DownloadSegment,
        session: URLSession,
        fileStore: SegmentFileStore,
        limiter: TransferLimiter,
        downloadID: UUID,
        limitProvider: @escaping @Sendable () async -> Int,
        onProgress: @escaping @Sendable (Int64) async -> Void
    ) async throws {
        try await fileStore.prepareSegment(
            downloadID: downloadID,
            segmentIndex: segment.index,
            preserveExisting: segment.receivedBytes > 0
        )

        var request = URLRequest(url: sourceURL)
        request.timeoutInterval = 60

        let rangeStart = segment.resumeOffset
        if supportsResuming {
            if segment.upperBound >= rangeStart {
                request.setValue("bytes=\(rangeStart)-\(segment.upperBound)", forHTTPHeaderField: "Range")
            } else {
                request.setValue("bytes=\(rangeStart)-", forHTTPHeaderField: "Range")
            }
        }

        let (bytes, response) = try await session.bytes(for: request)
        guard let httpResponse = response as? HTTPURLResponse,
              (200..<300).contains(httpResponse.statusCode) else {
            throw URLError(.badServerResponse)
        }

        if supportsResuming,
           (segment.index > 0 || rangeStart > 0),
           httpResponse.statusCode != 206
        {
            throw URLError(.badServerResponse)
        }

        var buffer = Data()
        buffer.reserveCapacity(64 * 1024)
        var pendingProgressBytes: Int64 = 0
        var lastPublishTime = ContinuousClock.now

        do {
            for try await byte in bytes {
                try Task.checkCancellation()
                buffer.append(byte)

                if buffer.count >= 64 * 1024 {
                    let speedLimit = await limitProvider()
                    try await limiter.awaitPermit(for: buffer.count, limitKBps: speedLimit)
                    try Task.checkCancellation()
                    try await fileStore.append(buffer, downloadID: downloadID, segmentIndex: segment.index)
                    pendingProgressBytes += Int64(buffer.count)
                    buffer.removeAll(keepingCapacity: true)

                    let now = ContinuousClock.now
                    if now - lastPublishTime >= .milliseconds(100) {
                        let delta = pendingProgressBytes
                        pendingProgressBytes = 0
                        lastPublishTime = now
                        await onProgress(delta)
                    }
                }
            }

            if !buffer.isEmpty {
                let speedLimit = await limitProvider()
                try await limiter.awaitPermit(for: buffer.count, limitKBps: speedLimit)
                try Task.checkCancellation()
                try await fileStore.append(buffer, downloadID: downloadID, segmentIndex: segment.index)
                pendingProgressBytes += Int64(buffer.count)
            }

            if pendingProgressBytes > 0 {
                await onProgress(pendingProgressBytes)
                pendingProgressBytes = 0
            }
        } catch {
            if pendingProgressBytes > 0 {
                await onProgress(pendingProgressBytes)
            }
            throw error
        }
    }

    private func recordSegmentBytes(_ delta: Int64, downloadID: UUID, segmentIndex: Int) {
        guard delta > 0,
              let itemIndex = indexOfItem(id: downloadID),
              let segmentOffset = items[itemIndex].segments.firstIndex(where: { $0.index == segmentIndex }) else {
            return
        }

        items[itemIndex].segments[segmentOffset].receivedBytes += delta
        items[itemIndex].downloadedBytes += delta

        if items[itemIndex].totalBytesExpected == 0 {
            items[itemIndex].totalBytesExpected = items[itemIndex].downloadedBytes
        }

        scheduleSave()
    }

    private func finishSegment(downloadID: UUID, segmentIndex: Int) {
        guard let itemIndex = indexOfItem(id: downloadID) else { return }
        guard let segmentOffset = items[itemIndex].segments.firstIndex(where: { $0.index == segmentIndex }) else { return }

        if items[itemIndex].segments[segmentOffset].upperBound < items[itemIndex].segments[segmentOffset].lowerBound {
            items[itemIndex].segments[segmentOffset].upperBound =
                items[itemIndex].segments[segmentOffset].lowerBound +
                items[itemIndex].segments[segmentOffset].receivedBytes - 1
            items[itemIndex].totalBytesExpected = items[itemIndex].downloadedBytes
        }

        segmentTasks[downloadID]?[segmentIndex] = nil

        let expectedBytes = items[itemIndex].segments[segmentOffset].expectedBytes
        if expectedBytes > 0 {
            items[itemIndex].segments[segmentOffset].receivedBytes = expectedBytes
        }

        if items[itemIndex].segments.allSatisfy(\.isComplete) {
            items[itemIndex].state = .completing
            scheduleSave()
            completeNativeDownload(id: downloadID)
        } else {
            items[itemIndex].state = .downloading
            scheduleSave()
        }
    }

    private func completeNativeDownload(id: UUID) {
        mergeTasks[id]?.cancel()
        var createdTask: Task<Void, Never>!
        createdTask = Task { [weak self] in
            guard let self else { return }
            defer {
                if self.mergeTasks[id] == createdTask {
                    self.mergeTasks[id] = nil
                }
            }
            guard let itemIndex = self.indexOfItem(id: id),
                  self.items[itemIndex].state == .completing else { return }
            let item = self.items[itemIndex]

            do {
                try await self.fileStore.merge(item)
                try Task.checkCancellation()
                try await self.fileStore.removeArtifacts(for: id)

                guard let refreshedIndex = self.indexOfItem(id: id),
                      self.items[refreshedIndex].state == .completing else { return }
                self.items[refreshedIndex].state = .completed
                self.items[refreshedIndex].errorDescription = nil
                self.scheduleSave()
                self.sendCompletionNotification(for: self.items[refreshedIndex])
            } catch is CancellationError {
                return
            } catch {
                self.markFailed(id: id, message: error.localizedDescription)
            }
        }
        mergeTasks[id] = createdTask
    }

    private func markFailed(id: UUID, message: String) {
        cancelDownloadWork(for: id)
        guard let index = indexOfItem(id: id) else { return }
        items[index].state = .failed
        items[index].errorDescription = message
        scheduleSave()
    }

    private func cancelDownloadWork(for id: UUID) {
        cancelNativeTasks(for: id)

        ytDLPPausedIDs.remove(id)
        ytDLPResumePendingIDs.remove(id)
        if let task = ytDLPTasks.removeValue(forKey: id) {
            task.process.terminate()
        }
    }

    private func cancelNativeTasks(for id: UUID) {
        preparationTasks[id]?.cancel()
        preparationTasks[id] = nil

        mergeTasks[id]?.cancel()
        mergeTasks[id] = nil

        segmentTasks[id]?.values.forEach { $0.cancel() }
        segmentTasks[id] = nil

        segmentGenerations[id, default: 0] &+= 1
        let expectedGen = segmentGenerations[id, default: 0]
        Task { [weak self] in
            guard let self else { return }
            guard await MainActor.run(body: { self.segmentGenerations[id] == expectedGen }) else { return }
            await self.fileStore.closeHandles(for: id)
        }
    }

    private func fetchMetadata(for url: URL) async throws -> Metadata {
        var request = URLRequest(url: url)
        request.httpMethod = "HEAD"
        request.timeoutInterval = 30

        do {
            let (_, httpResponse) = try await HTTPClient.data(for: request, session: session)
            return metadata(from: httpResponse, fallbackURL: url)
        } catch {
            var fallback = URLRequest(url: url)
            fallback.httpMethod = "GET"
            fallback.setValue("bytes=0-0", forHTTPHeaderField: "Range")
            fallback.timeoutInterval = 30

            let (_, httpResponse) = try await HTTPClient.data(for: fallback, session: session)
            return metadata(from: httpResponse, fallbackURL: url)
        }
    }

    private func metadata(from response: URLResponse, fallbackURL: URL) -> Metadata {
        let rawName = response.suggestedFilename ?? fallbackURL.lastPathComponent
        let fileName = Self.sanitizedSingleFileName(rawName, fallback: "Download")
        let totalBytes = max(response.expectedContentLength, 0)

        let acceptsRanges: Bool
        if let httpResponse = response as? HTTPURLResponse {
            acceptsRanges = httpResponse.value(forHTTPHeaderField: "Accept-Ranges")?.contains("bytes") == true
        } else {
            acceptsRanges = false
        }

        return Metadata(fileName: fileName, totalBytes: totalBytes, acceptsRanges: acceptsRanges)
    }

    private func resolvedDestinationURL(for fileName: String) -> URL {
        let sanitized = Self.sanitizedSingleFileName(fileName, fallback: "Download")

        let fileExtension = URL(fileURLWithPath: sanitized).pathExtension
        let baseName = URL(fileURLWithPath: sanitized).deletingPathExtension().lastPathComponent

        var candidate = downloadsDirectory.appendingPathComponent(sanitized)
        var attempt = 1

        while FileManager.default.fileExists(atPath: candidate.path(percentEncoded: false)) {
            let suffix = " \(attempt)"
            let name = Self.sanitizedSingleFileName(
                baseName + suffix + (fileExtension.isEmpty ? "" : ".\(fileExtension)"),
                fallback: "Download \(attempt)"
            )
            candidate = downloadsDirectory.appendingPathComponent(name)
            attempt += 1
        }

        return candidate
    }

    nonisolated private static func sanitizedSingleFileName(_ rawName: String, fallback: String) -> String {
        let baseComponent = URL(fileURLWithPath: rawName.replacingOccurrences(of: "\\", with: "/"))
            .lastPathComponent
        let stripped = String(baseComponent.unicodeScalars.filter { !CharacterSet.controlCharacters.contains($0) })
            .replacingOccurrences(of: "/", with: "-")
            .replacingOccurrences(of: ":", with: "-")
            .trimmingCharacters(in: .whitespacesAndNewlines)

        if stripped.isEmpty || stripped == "." || stripped == ".." {
            return fallback
        }
        return stripped
    }

    nonisolated private static func isContained(_ url: URL, within directoryURL: URL) -> Bool {
        let basePath = directoryURL.resolvingSymlinksInPath().standardizedFileURL.path(percentEncoded: false)
        let normalizedPrefix = basePath.hasSuffix("/") ? basePath : basePath + "/"
        let candidatePath = url.resolvingSymlinksInPath().standardizedFileURL.path(percentEncoded: false)
        return candidatePath.hasPrefix(normalizedPrefix)
    }

    private func indexOfItem(id: UUID) -> Int? {
        items.firstIndex(where: { $0.id == id })
    }

    private func open(id: UUID) {
        guard let index = indexOfItem(id: id) else { return }

        let destinationURL = items[index].destinationURL
        let destinationPath = destinationURL.path(percentEncoded: false)

        if FileManager.default.fileExists(atPath: destinationPath) {
            NSWorkspace.shared.open(destinationURL)
            return
        }

        NSWorkspace.shared.open(downloadsDirectory)
    }

    private func showInFinder(id: UUID) {
        guard let index = indexOfItem(id: id) else { return }

        let destinationURL = items[index].destinationURL
        let destinationPath = destinationURL.path(percentEncoded: false)

        if FileManager.default.fileExists(atPath: destinationPath) {
            NSWorkspace.shared.activateFileViewerSelecting([destinationURL])
            return
        }

        NSWorkspace.shared.open(downloadsDirectory)
    }

    private func duplicateItem(for url: URL, engine: DownloadEngine) -> DownloadItem? {
        let normalizedCandidate = normalizedURLString(for: url)
        let now = Date()

        return items.first { item in
            guard item.engine == engine else { return false }
            guard normalizedURLString(for: item.sourceURL) == normalizedCandidate else { return false }

            if !item.isTerminal {
                return true
            }

            if item.state == .completed {
                return now.timeIntervalSince(item.createdAt) < 120
            }

            return false
        }
    }

    private func validatedURL(from input: String) -> URL? {
        guard
            let url = URL(string: input.trimmingCharacters(in: .whitespacesAndNewlines)),
            let scheme = url.scheme?.lowercased(),
            ["http", "https"].contains(scheme)
        else {
            return nil
        }

        return url
    }

    private func normalizedURLString(for url: URL) -> String {
        var components = URLComponents(url: url, resolvingAgainstBaseURL: false)
        components?.fragment = nil
        if let host = components?.host?.lowercased() {
            components?.host = host
        }
        if let scheme = components?.scheme?.lowercased() {
            components?.scheme = scheme
        }

        return components?.string ?? url.absoluteString
    }

    private func syncFileMetrics(for index: Int, preferredURL: URL? = nil) {
        let candidateURLs = [preferredURL, items[index].destinationURL].compactMap { $0 }

        for fileURL in candidateURLs {
            guard let values = try? fileURL.resourceValues(forKeys: [.fileSizeKey]),
                  let fileSize = values.fileSize,
                  fileSize > 0 else {
                continue
            }

            let byteCount = Int64(fileSize)
            items[index].downloadedBytes = byteCount
            items[index].totalBytesExpected = byteCount
            return
        }
    }

    private func scheduleSave() {
        saveTask?.cancel()
        saveTask = Task { [weak self] in
            do {
                try await Task.sleep(nanoseconds: 400_000_000)
            } catch {
                return
            }
            guard let self, !Task.isCancelled else { return }
            let snapshot = self.items
            let store = self.store
            await Task.detached(priority: .utility) {
                try? store.save(snapshot)
            }.value
            self.saveTask = nil
        }
    }

    private func flushPendingSave() {
        guard saveTask != nil else { return }
        saveTask?.cancel()
        saveTask = nil
        try? store.save(items)
    }

    private func sendCompletionNotification(for item: DownloadItem) {
        let content = UNMutableNotificationContent()
        content.title = "Download finished"
        content.body = item.fileName
        content.sound = .default

        let request = UNNotificationRequest(
            identifier: item.id.uuidString,
            content: content,
            trigger: nil
        )

        UNUserNotificationCenter.current().add(request)
    }
}

private extension String {
    func ifEmpty(_ fallback: @autoclosure () -> String) -> String {
        isEmpty ? fallback() : self
    }
}
