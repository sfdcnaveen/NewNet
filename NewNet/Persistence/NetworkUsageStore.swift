import Foundation
import os.log

nonisolated final class NetworkUsageStore: @unchecked Sendable {
    private static let logger = Logger(
        subsystem: Bundle.main.bundleIdentifier ?? "NewNet",
        category: "NetworkUsageStore"
    )

    private struct UsageBaseline: Codable {
        var dayStamp: String
        var receivedBaseline: UInt64
        var sentBaseline: UInt64
    }

    private let fileURL: URL
    private let encoder = JSONEncoder()
    private let decoder = JSONDecoder()
    private let calendar = Calendar.current
    private let isoFormatter = ISO8601DateFormatter()
    private let lock = NSLock()

    private var cachedBaseline: UsageBaseline?

    init(fileManager: FileManager = .default) {
        let supportURL = try? fileManager.url(
            for: .applicationSupportDirectory,
            in: .userDomainMask,
            appropriateFor: nil,
            create: true
        )

        let baseURL = (supportURL ?? fileManager.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support", isDirectory: true))
            .appendingPathComponent("NewNet", isDirectory: true)

        try? fileManager.createDirectory(at: baseURL, withIntermediateDirectories: true)
        fileURL = baseURL.appendingPathComponent("usage-baseline.json")

        if fileManager.fileExists(atPath: fileURL.path(percentEncoded: false)) {
            do {
                let data = try Data(contentsOf: fileURL)
                cachedBaseline = try decoder.decode(UsageBaseline.self, from: data)
            } catch {
                Self.logger.error("Failed to decode usage baseline: \(error.localizedDescription)")
            }
        }
    }

    func usage(for snapshot: NetworkSpeedSnapshot) -> NetworkUsage {
        lock.withLock {
            let dayStamp = dayIdentifier(for: snapshot.sampledAt)

            if cachedBaseline?.dayStamp != dayStamp {
                let freshBaseline = UsageBaseline(
                    dayStamp: dayStamp,
                    receivedBaseline: snapshot.totalReceivedBytes,
                    sentBaseline: snapshot.totalSentBytes
                )
                cachedBaseline = freshBaseline
                persistLocked()
            }

            guard let baseline = cachedBaseline else {
                return .zero
            }

            if snapshot.totalReceivedBytes < baseline.receivedBaseline ||
                snapshot.totalSentBytes < baseline.sentBaseline
            {
                let refreshedBaseline = UsageBaseline(
                    dayStamp: dayStamp,
                    receivedBaseline: snapshot.totalReceivedBytes,
                    sentBaseline: snapshot.totalSentBytes
                )
                cachedBaseline = refreshedBaseline
                persistLocked()
                return .zero
            }

            return NetworkUsage(
                receivedBytes: snapshot.totalReceivedBytes &- baseline.receivedBaseline,
                sentBytes: snapshot.totalSentBytes &- baseline.sentBaseline
            )
        }
    }

    private func dayIdentifier(for date: Date) -> String {
        let startOfDay = calendar.startOfDay(for: date)
        return isoFormatter.string(from: startOfDay)
    }

    private func persistLocked() {
        guard let cachedBaseline else { return }
        do {
            let data = try encoder.encode(cachedBaseline)
            try data.write(to: fileURL, options: .atomic)
        } catch {
            Self.logger.error("Failed to persist usage baseline: \(error.localizedDescription)")
        }
    }
}
