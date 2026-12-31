import Darwin
import Foundation
import os.log

nonisolated final class DownloadStore: @unchecked Sendable {
    private static let logger = Logger(
        subsystem: Bundle.main.bundleIdentifier ?? "NewNet",
        category: "DownloadStore"
    )

    private let fileURL: URL
    private let queue = DispatchQueue(label: "com.newnet.download-store", qos: .utility)

    init(fileManager: FileManager = .default, storageURL: URL? = nil) {
        if let storageURL {
            try? fileManager.createDirectory(at: storageURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            fileURL = storageURL
        } else {
            let supportURL = try? fileManager.url(
                for: .applicationSupportDirectory,
                in: .userDomainMask,
                appropriateFor: nil,
                create: true
            )

            let baseURL = (supportURL ?? fileManager.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support", isDirectory: true))
                .appendingPathComponent("NewNet", isDirectory: true)

            try? fileManager.createDirectory(at: baseURL, withIntermediateDirectories: true)
            fileURL = baseURL.appendingPathComponent("downloads.json")
        }
    }

    func load() -> [DownloadItem] {
        queue.sync {
            let fm = FileManager.default
            let path = fileURL.path(percentEncoded: false)
            guard fm.fileExists(atPath: path) else { return [] }

            do {
                let data = try Data(contentsOf: fileURL)
                return try HTTPClient.sharedDecoder.decode([DownloadItem].self, from: data)
            } catch {
                Self.logger.error("Failed to load downloads store: \(error.localizedDescription)")
                let backupURL = fileURL.appendingPathExtension("corrupt-\(Int(Date().timeIntervalSince1970))")
                try? fm.copyItem(at: fileURL, to: backupURL)
                return []
            }
        }
    }

    func save(_ items: [DownloadItem]) throws {
        try queue.sync {
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            let data = try encoder.encode(items)
            try Self.writeAtomicallyOwnerOnly(data, to: fileURL)
        }
    }

    private static func writeAtomicallyOwnerOnly(_ data: Data, to destinationURL: URL) throws {
        let directory = destinationURL.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let tempURL = directory.appendingPathComponent(".tmp-\(UUID().uuidString)")
        let tempPath = tempURL.path(percentEncoded: false)
        let destPath = destinationURL.path(percentEncoded: false)

        let fd = Darwin.open(tempPath, O_WRONLY | O_CREAT | O_EXCL, S_IRUSR | S_IWUSR)
        guard fd >= 0 else {
            throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno))
        }

        var wroteAll = false
        defer {
            Darwin.close(fd)
            if !wroteAll {
                try? FileManager.default.removeItem(at: tempURL)
            }
        }

        try data.withUnsafeBytes { rawBuffer in
            guard let baseAddress = rawBuffer.baseAddress else { return }
            var remaining = rawBuffer.count
            var offset = 0
            while remaining > 0 {
                let written = Darwin.write(fd, baseAddress.advanced(by: offset), remaining)
                if written < 0 {
                    if errno == EINTR { continue }
                    throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno))
                }
                offset += written
                remaining -= written
            }
        }

        guard Darwin.rename(tempPath, destPath) == 0 else {
            throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno))
        }
        wroteAll = true
    }
}
