import AppKit
import Darwin
import Foundation
import os.log

nonisolated enum ScreenshotFileMatcher {
    static let supportedExtensions: Set<String> = [
        "png", "jpg", "jpeg", "heic", "tiff", "tif", "webp"
    ]

    private static let defaultPrefixes: [String] = [
        "screenshot",
        "screen shot",
        "simulator screenshot"
    ]

    static func resolveScreenshotDirectory(
        defaults: UserDefaults? = UserDefaults(suiteName: "com.apple.screencapture"),
        homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser
    ) -> URL {
        if let rawLocation = defaults?.string(forKey: "location")?
            .trimmingCharacters(in: .whitespacesAndNewlines),
           !rawLocation.isEmpty {
            let expanded = (rawLocation as NSString).expandingTildeInPath
            let url = URL(fileURLWithPath: expanded, isDirectory: true)
            var isDir: ObjCBool = false
            if FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir), isDir.boolValue {
                return url
            }
        }
        return homeDirectory.appendingPathComponent("Desktop", isDirectory: true)
    }

    static func resolveCustomPrefix(
        defaults: UserDefaults? = UserDefaults(suiteName: "com.apple.screencapture")
    ) -> String? {
        guard let name = defaults?.string(forKey: "name")?
            .trimmingCharacters(in: .whitespacesAndNewlines),
              !name.isEmpty else {
            return nil
        }
        return name
    }

    static func isLikelyScreenshot(url: URL, customPrefix: String? = nil) -> Bool {
        let filename = url.lastPathComponent
        guard !filename.isEmpty, !filename.hasPrefix(".") else { return false }

        let ext = url.pathExtension.lowercased()
        guard supportedExtensions.contains(ext) else { return false }

        if hasScreenCaptureMetadata(at: url) {
            return true
        }

        let lowerName = filename.lowercased()
        if defaultPrefixes.contains(where: { lowerName.hasPrefix($0) }) {
            return true
        }

        if let customPrefix = customPrefix?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
           !customPrefix.isEmpty,
           lowerName.hasPrefix(customPrefix) {
            return true
        }

        return false
    }

    static func hasScreenCaptureMetadata(at url: URL) -> Bool {
        let attrName = "com.apple.metadata:kMDItemIsScreenCapture"
        return url.withUnsafeFileSystemRepresentation { path in
            guard let path else { return false }
            let size = getxattr(path, attrName, nil, 0, 0, 0)
            return size > 0
        }
    }
}

@MainActor
final class ScreenshotClipboardMonitor {
    private static let logger = Logger(
        subsystem: Bundle.main.bundleIdentifier ?? "NewNet",
        category: "ScreenshotClipboard"
    )

    private let watchQueue = DispatchQueue(label: "com.newnet.screenshot-watch", qos: .utility)
    private let watchedDirectoryOverride: URL?
    private let customPrefixOverride: String?
    private let onScreenshotCaptured: @MainActor (URL, NSImage) -> Void

    private var directoryFD: Int32 = -1
    private var source: DispatchSourceFileSystemObject?
    private var debounceWorkItem: DispatchWorkItem?
    private var seenFiles: Set<String> = []
    private var isMonitoring = false
    private var currentDirectory: URL?
    private var currentCustomPrefix: String?

    init(
        watchedDirectoryURL: URL? = nil,
        customPrefix: String? = nil,
        onScreenshotCaptured: @escaping @MainActor (URL, NSImage) -> Void
    ) {
        self.watchedDirectoryOverride = watchedDirectoryURL
        self.customPrefixOverride = customPrefix
        self.onScreenshotCaptured = onScreenshotCaptured
    }

    isolated deinit {
        stop()
    }

    var isRunning: Bool {
        isMonitoring
    }

    func start() {
        stop()

        let dirURL = watchedDirectoryOverride ?? ScreenshotFileMatcher.resolveScreenshotDirectory()
        let prefix = customPrefixOverride ?? ScreenshotFileMatcher.resolveCustomPrefix()
        currentDirectory = dirURL
        currentCustomPrefix = prefix

        // Snapshot existing files so pre-existing screenshots are never copied on launch.
        seenFiles = snapshotFileKeys(in: dirURL)

        let fd = open(dirURL.path, O_EVTONLY)
        guard fd >= 0 else {
            Self.logger.warning("Unable to open screenshot directory for monitoring: \(dirURL.path, privacy: .public)")
            return
        }

        let dispatchSource = DispatchSource.makeFileSystemObjectSource(
            fileDescriptor: fd,
            eventMask: [.write, .rename],
            queue: watchQueue
        )

        dispatchSource.setEventHandler { [weak self] in
            Task { @MainActor [weak self] in
                self?.scheduleScan()
            }
        }

        dispatchSource.setCancelHandler {
            close(fd)
        }

        directoryFD = fd
        source = dispatchSource
        isMonitoring = true
        dispatchSource.resume()
    }

    func stop() {
        debounceWorkItem?.cancel()
        debounceWorkItem = nil

        if let source {
            source.cancel()
            self.source = nil
            directoryFD = -1
        } else if directoryFD >= 0 {
            close(directoryFD)
            directoryFD = -1
        }

        isMonitoring = false
        currentDirectory = nil
    }

    /// Scans the watched directory immediately for new screenshot files.
    func scanNow() {
        guard isMonitoring, let dirURL = currentDirectory ?? watchedDirectoryOverride else { return }
        let prefix = currentCustomPrefix ?? customPrefixOverride

        let fm = FileManager.default
        guard let entries = try? fm.contentsOfDirectory(
            at: dirURL,
            includingPropertiesForKeys: [.isRegularFileKey, .contentModificationDateKey, .fileSizeKey],
            options: [.skipsHiddenFiles]
        ) else {
            return
        }

        var newlyCaptured: [(URL, NSImage)] = []

        for url in entries {
            guard ScreenshotFileMatcher.isLikelyScreenshot(url: url, customPrefix: prefix) else {
                continue
            }

            guard let values = try? url.resourceValues(forKeys: [.isRegularFileKey, .contentModificationDateKey, .fileSizeKey]),
                  values.isRegularFile == true,
                  let fileSize = values.fileSize, fileSize > 0 else {
                continue
            }

            let key = fileKey(for: url, modifiedAt: values.contentModificationDate, size: fileSize)
            guard !seenFiles.contains(key) else { continue }

            // Ensure the screenshot has finished writing and decodes cleanly as an image.
            guard let data = try? Data(contentsOf: url),
                  let image = NSImage(data: data),
                  image.size.width > 0,
                  image.size.height > 0 else {
                continue
            }

            seenFiles.insert(key)
            newlyCaptured.append((url, image))
        }

        for (url, image) in newlyCaptured {
            onScreenshotCaptured(url, image)
        }
    }

    private func scheduleScan() {
        debounceWorkItem?.cancel()
        let item = DispatchWorkItem { [weak self] in
            Task { @MainActor [weak self] in
                self?.scanNow()
            }
        }
        debounceWorkItem = item
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3, execute: item)
    }

    private func snapshotFileKeys(in dirURL: URL) -> Set<String> {
        guard let entries = try? FileManager.default.contentsOfDirectory(
            at: dirURL,
            includingPropertiesForKeys: [.isRegularFileKey, .contentModificationDateKey, .fileSizeKey],
            options: [.skipsHiddenFiles]
        ) else {
            return []
        }

        var keys: Set<String> = []
        for url in entries {
            let values = try? url.resourceValues(forKeys: [.contentModificationDateKey, .fileSizeKey])
            keys.insert(fileKey(for: url, modifiedAt: values?.contentModificationDate, size: values?.fileSize ?? 0))
        }
        return keys
    }

    private func fileKey(for url: URL, modifiedAt: Date?, size: Int) -> String {
        let stamp = modifiedAt.map { String(Int($0.timeIntervalSince1970)) } ?? "0"
        return "\(url.path)|\(stamp)|\(size)"
    }
}
