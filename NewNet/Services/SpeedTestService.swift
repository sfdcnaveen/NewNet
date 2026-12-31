import Combine
import Foundation
import Security

struct SpeedTestResult: Codable, Equatable, Identifiable {
    let id: UUID
    let date: Date
    let latencyMilliseconds: Double
    let jitterMilliseconds: Double
    let downloadMegabitsPerSecond: Double
    let uploadMegabitsPerSecond: Double
    let serverDescription: String
}

enum SpeedTestError: LocalizedError, Equatable {
    case invalidResponse
    case insufficientLatencySamples
    case noDownloadData
    case noUploadConfirmation

    var errorDescription: String? {
        switch self {
        case .invalidResponse:
            return "Speed test server returned an unexpected response."
        case .insufficientLatencySamples:
            return "Could not measure latency reliably."
        case .noDownloadData:
            return "Download test failed to receive valid data."
        case .noUploadConfirmation:
            return "Upload test could not be confirmed by the server."
        }
    }
}

@MainActor
final class SpeedTestService: ObservableObject {
    enum Phase: Equatable {
        case idle
        case latency
        case download
        case upload
        case complete
        case failed(String)

        var label: String {
            switch self {
            case .idle: return ""
            case .latency: return "Latency…"
            case .download: return "Downloading…"
            case .upload: return "Uploading…"
            case .complete: return "Complete"
            case .failed(let message): return message
            }
        }
    }

    struct ThroughputSample: Equatable, Sendable {
        let elapsedSeconds: Double
        let megabitsPerSecond: Double
    }

    struct Configuration: Sendable {
        let baseURL: URL
        let streamCount: Int
        let phaseDurationSeconds: Double
        let rampUpSeconds: Double
        let sampleIntervalMilliseconds: Int
        let downloadChunkBytes: Int
        let initialUploadChunkBytes: Int
        let maxUploadChunkBytes: Int
        let latencyProbeCount: Int

        static let `default` = Configuration(
            baseURL: URL(string: "https://speed.cloudflare.com")!,
            streamCount: 4,
            phaseDurationSeconds: 10.0,
            rampUpSeconds: 1.5,
            sampleIntervalMilliseconds: 250,
            downloadChunkBytes: 50_000_000,
            initialUploadChunkBytes: 1_000_000,
            maxUploadChunkBytes: 8_000_000,
            latencyProbeCount: 7
        )
    }

    @Published private(set) var phase: Phase = .idle
    @Published private(set) var latencyMilliseconds: Double?
    @Published private(set) var jitterMilliseconds: Double?
    @Published private(set) var downloadMegabitsPerSecond: Double?
    @Published private(set) var uploadMegabitsPerSecond: Double?
    @Published private(set) var serverCode: String?
    @Published private(set) var progress: Double = 0
    @Published private(set) var history: [SpeedTestResult] = []

    private let defaults: UserDefaults
    private let configuration: Configuration
    private let protocolClasses: [AnyClass]?
    private var task: Task<Void, Never>?
    private var activeRunID = UUID()
    private let historyKey = "network.speedTest.history"

    init(
        defaults: UserDefaults = .standard,
        configuration: Configuration = .default,
        protocolClasses: [AnyClass]? = nil
    ) {
        self.defaults = defaults
        self.configuration = configuration
        self.protocolClasses = protocolClasses
        if let data = defaults.data(forKey: historyKey),
           let saved = try? HTTPClient.sharedDecoder.decode([SpeedTestResult].self, from: data) {
            history = saved
        }
    }

    isolated deinit {
        task?.cancel()
    }

    var isRunning: Bool {
        switch phase {
        case .latency, .download, .upload: return true
        default: return false
        }
    }

    func start() {
        guard !isRunning else { return }
        task?.cancel()
        let runID = UUID()
        activeRunID = runID
        latencyMilliseconds = nil
        jitterMilliseconds = nil
        downloadMegabitsPerSecond = nil
        uploadMegabitsPerSecond = nil
        serverCode = nil
        progress = 0.02
        phase = .latency

        task = Task { [weak self] in
            await self?.run(runID: runID)
        }
    }

    func cancel() {
        activeRunID = UUID()
        task?.cancel()
        task = nil
        phase = .idle
        progress = 0
    }

    // MARK: - Orchestration

    private func run(runID: UUID) async {
        defer {
            if activeRunID == runID {
                task = nil
            }
        }

        do {
            // 1. Latency (with warm-up probe + Server-Timing RTT / median filtering)
            let latencyResult = try await measureLatency(runID: runID)
            try Task.checkCancellation()
            guard activeRunID == runID else { return }
            latencyMilliseconds = latencyResult.medianMs
            jitterMilliseconds = latencyResult.jitterMs
            if let colo = latencyResult.colo {
                serverCode = colo
            }

            // 2. Multi-stream timed download
            phase = .download
            progress = 0.15
            let downloadResult = try await measureDownload(runID: runID)
            try Task.checkCancellation()
            guard activeRunID == runID else { return }
            downloadMegabitsPerSecond = downloadResult.mbps
            if serverCode == nil, let colo = downloadResult.colo {
                serverCode = colo
            }

            // 3. Multi-stream timed upload (refilling, random non-compressible bytes)
            phase = .upload
            progress = 0.58
            let uploadResult = try await measureUpload(runID: runID)
            try Task.checkCancellation()
            guard activeRunID == runID else { return }
            uploadMegabitsPerSecond = uploadResult.mbps
            if serverCode == nil, let colo = uploadResult.colo {
                serverCode = colo
            }

            let serverLabel: String
            if let serverCode, !serverCode.isEmpty {
                serverLabel = "Cloudflare (\(serverCode))"
            } else {
                serverLabel = "Cloudflare global speed endpoint"
            }

            let result = SpeedTestResult(
                id: UUID(),
                date: .now,
                latencyMilliseconds: latencyResult.medianMs,
                jitterMilliseconds: latencyResult.jitterMs,
                downloadMegabitsPerSecond: downloadResult.mbps,
                uploadMegabitsPerSecond: uploadResult.mbps,
                serverDescription: serverLabel
            )
            history.insert(result, at: 0)
            history = Array(history.prefix(10))
            if let data = try? JSONEncoder().encode(history) {
                defaults.set(data, forKey: historyKey)
            }

            progress = 1
            phase = .complete
        } catch is CancellationError {
            if activeRunID == runID {
                phase = .idle
                progress = 0
            }
        } catch let urlError as URLError where urlError.code == .cancelled {
            if activeRunID == runID {
                phase = .idle
                progress = 0
            }
        } catch {
            if activeRunID == runID {
                phase = .failed(error.localizedDescription)
                progress = 0
            }
        }
    }

    // MARK: - Phases

    private func measureLatency(runID: UUID) async throws -> (medianMs: Double, jitterMs: Double, colo: String?) {
        let session = Self.makeEphemeralSession(
            requestTimeout: 5,
            resourceTimeout: 6,
            protocolClasses: protocolClasses
        )
        defer { session.invalidateAndCancel() }

        var samples: [Double] = []
        var detectedColo: String?
        let totalProbes = configuration.latencyProbeCount + 1 // +1 warm-up probe

        for probeIndex in 0..<totalProbes {
            try Task.checkCancellation()
            guard let url = Self.makeDownloadURL(
                baseURL: configuration.baseURL,
                byteCount: 0,
                nonce: UUID().uuidString
            ) else {
                throw SpeedTestError.invalidResponse
            }

            var request = URLRequest(url: url)
            request.cachePolicy = .reloadIgnoringLocalCacheData
            request.setValue("no-cache", forHTTPHeaderField: "Cache-Control")

            let start = ContinuousClock.now
            let result: (Data, URLResponse)?
            do {
                result = try await session.data(for: request)
            } catch is CancellationError {
                throw CancellationError()
            } catch let urlError as URLError where urlError.code == .cancelled {
                throw CancellationError()
            } catch {
                // Skip isolated transient probe failures; enforce minimum valid count below.
                result = nil
            }
            let elapsedMs = Self.durationMilliseconds(start.duration(to: .now))

            if let (_, response) = result,
               let http = response as? HTTPURLResponse,
               Self.isValidHTTPResponse(http, rejectHTML: true) {
                if detectedColo == nil, let colo = http.value(forHTTPHeaderField: "cf-meta-colo"), !colo.isEmpty {
                    detectedColo = colo.uppercased()
                }
                // Discard warm-up probe (index 0) so DNS/TCP/TLS handshake does not inflate latency.
                if probeIndex >= 1 {
                    let serverTimingHeaders = Self.combinedServerTiming(from: http)
                    if let tcpRttMs = Self.parseServerTimingRTTMilliseconds(from: serverTimingHeaders) {
                        samples.append(tcpRttMs)
                    } else {
                        let processingMs = Self.parseServerProcessingMilliseconds(from: serverTimingHeaders)
                        samples.append(max(elapsedMs - processingMs, 1.0))
                    }
                }
            }

            if activeRunID == runID {
                progress = 0.02 + 0.13 * (Double(probeIndex + 1) / Double(totalProbes))
            }
        }

        let minimumRequired = min(3, configuration.latencyProbeCount)
        guard samples.count >= minimumRequired,
              let metrics = Self.computeLatencyMetrics(samplesMs: samples) else {
            throw SpeedTestError.insufficientLatencySamples
        }

        return (metrics.median, metrics.jitter, detectedColo)
    }

    private func measureDownload(runID: UUID) async throws -> (mbps: Double, colo: String?) {
        let runner = DownloadPhaseRunner(
            configuration: configuration,
            protocolClasses: protocolClasses
        )
        return try await withTaskCancellationHandler {
            try await runner.run { [weak self] fraction, liveMbps, colo in
                Task { @MainActor [weak self] in
                    guard let self, self.activeRunID == runID, self.phase == .download else { return }
                    self.progress = 0.15 + 0.43 * fraction
                    if let liveMbps, liveMbps > 0 {
                        self.downloadMegabitsPerSecond = liveMbps
                    }
                    if self.serverCode == nil, let colo {
                        self.serverCode = colo
                    }
                }
            }
        } onCancel: {
            runner.stop()
        }
    }

    private func measureUpload(runID: UUID) async throws -> (mbps: Double, colo: String?) {
        let payload = Self.generateRandomPayload(byteCount: configuration.maxUploadChunkBytes)
        let runner = UploadPhaseRunner(
            configuration: configuration,
            payloadPool: payload,
            protocolClasses: protocolClasses
        )
        return try await withTaskCancellationHandler {
            try await runner.run { [weak self] fraction, liveMbps, colo in
                Task { @MainActor [weak self] in
                    guard let self, self.activeRunID == runID, self.phase == .upload else { return }
                    self.progress = 0.58 + 0.40 * fraction
                    if let liveMbps, liveMbps > 0 {
                        self.uploadMegabitsPerSecond = liveMbps
                    }
                    if self.serverCode == nil, let colo {
                        self.serverCode = colo
                    }
                }
            }
        } onCancel: {
            runner.stop()
        }
    }

    // MARK: - Pure Helpers (Unit-Tested)

    nonisolated static func makeDownloadURL(baseURL: URL, byteCount: Int, nonce: String) -> URL? {
        guard var components = URLComponents(url: baseURL, resolvingAgainstBaseURL: false) else {
            return nil
        }
        components.path = "/__down"
        components.queryItems = [
            URLQueryItem(name: "bytes", value: String(max(byteCount, 0))),
            URLQueryItem(name: "nocache", value: nonce)
        ]
        return components.url
    }

    nonisolated static func makeUploadURL(baseURL: URL, nonce: String) -> URL? {
        guard var components = URLComponents(url: baseURL, resolvingAgainstBaseURL: false) else {
            return nil
        }
        components.path = "/__up"
        components.queryItems = [
            URLQueryItem(name: "nocache", value: nonce)
        ]
        return components.url
    }

    nonisolated static func isValidHTTPResponse(_ response: URLResponse?, rejectHTML: Bool = true) -> Bool {
        guard let http = response as? HTTPURLResponse,
              (200..<300).contains(http.statusCode) else {
            return false
        }
        if rejectHTML,
           let contentType = http.value(forHTTPHeaderField: "Content-Type")?.lowercased(),
           contentType.contains("text/html") {
            return false
        }
        return true
    }

    nonisolated static func combinedServerTiming(from response: HTTPURLResponse) -> String {
        response.allHeaderFields.compactMap { key, value -> String? in
            guard String(describing: key).lowercased() == "server-timing" else { return nil }
            return String(describing: value)
        }.joined(separator: ", ")
    }

    /// Parses Cloudflare's `cfL4;desc="...rtt=<microseconds>..."` TCP RTT metric into milliseconds.
    nonisolated static func parseServerTimingRTTMilliseconds(from header: String?) -> Double? {
        guard let header, !header.isEmpty else { return nil }
        guard let range = header.range(of: #"(?:^|[?&;,\s])rtt=(\d+(?:\.\d+)?)"#, options: .regularExpression) else {
            return nil
        }
        let match = header[range]
        guard let eqIndex = match.firstIndex(of: "=") else { return nil }
        let numberText = match[match.index(after: eqIndex)...]
        guard let microseconds = Double(numberText), microseconds > 0 else { return nil }
        let milliseconds = microseconds / 1_000.0
        guard milliseconds >= 0.1, milliseconds <= 10_000 else { return nil }
        return milliseconds
    }

    /// Sums server processing durations reported in Cloudflare `Server-Timing` (`cfSpeedEdge;dur=...`, `cfSpeedWorker;dur=...`).
    nonisolated static func parseServerProcessingMilliseconds(from header: String?) -> Double {
        guard let header, !header.isEmpty else { return 0 }
        var total: Double = 0
        for token in ["cfSpeedEdge", "cfSpeedWorker"] {
            let pattern = "\(token)\\s*;\\s*dur=(\\d+(?:\\.\\d+)?)"
            guard let regex = try? NSRegularExpression(pattern: pattern, options: .caseInsensitive) else { continue }
            let nsRange = NSRange(header.startIndex..<header.endIndex, in: header)
            for match in regex.matches(in: header, range: nsRange) {
                guard match.numberOfRanges > 1,
                      let valueRange = Range(match.range(at: 1), in: header),
                      let ms = Double(header[valueRange]),
                      ms >= 0, ms < 10_000 else { continue }
                total += ms
            }
        }
        return total
    }

    nonisolated static func computeLatencyMetrics(samplesMs: [Double]) -> (median: Double, jitter: Double)? {
        let valid = samplesMs.filter { $0.isFinite && $0 > 0 }
        guard !valid.isEmpty else { return nil }

        let sorted = valid.sorted()
        let rawMedian = median(ofSorted: sorted)

        // Filter extreme outliers when enough samples exist (e.g., transient stall spikes).
        let filtered: [Double]
        if valid.count >= 4 {
            let cap = max(rawMedian * 4.0, 250.0)
            let trimmed = valid.filter { $0 <= cap }
            filtered = trimmed.count >= 2 ? trimmed : valid
        } else {
            filtered = valid
        }

        let finalMedian = median(ofSorted: filtered.sorted())
        let jitter: Double
        if filtered.count > 1 {
            var sum: Double = 0
            for index in 1..<filtered.count {
                sum += abs(filtered[index] - filtered[index - 1])
            }
            jitter = sum / Double(filtered.count - 1)
        } else {
            jitter = 0
        }

        return (finalMedian, jitter)
    }

    /// Computes steady-state throughput (Mbps) by discarding the initial ramp-up window
    /// and applying a 10% trimmed mean across the remaining intervals.
    nonisolated static func computeThroughputMbps(
        samples: [ThroughputSample],
        rampUpSeconds: Double
    ) -> Double? {
        let positive = samples.filter { $0.megabitsPerSecond.isFinite && $0.megabitsPerSecond > 0 }
        guard !positive.isEmpty else { return nil }

        let steady = positive.filter { $0.elapsedSeconds >= rampUpSeconds }
        let pool = steady.count >= 4 ? steady : positive
        let sortedValues = pool.map(\.megabitsPerSecond).sorted()

        let trimmed: ArraySlice<Double>
        if sortedValues.count >= 5 {
            let trimCount = max(1, sortedValues.count / 10)
            if sortedValues.count > trimCount * 2 {
                trimmed = sortedValues[trimCount..<(sortedValues.count - trimCount)]
            } else {
                trimmed = sortedValues[...]
            }
        } else {
            trimmed = sortedValues[...]
        }

        guard !trimmed.isEmpty else { return nil }
        return trimmed.reduce(0, +) / Double(trimmed.count)
    }

    nonisolated static func nextUploadChunkSize(
        current: Int,
        durationSeconds: Double,
        minSize: Int = 1_000_000,
        maxSize: Int = 8_000_000
    ) -> Int {
        guard durationSeconds > 0 else { return current }
        if durationSeconds < 0.75 {
            return min(maxSize, max(minSize, current * 4))
        } else if durationSeconds < 1.5 {
            return min(maxSize, max(minSize, current * 2))
        }
        return min(maxSize, max(minSize, current))
    }

    nonisolated static func generateRandomPayload(byteCount: Int) -> Data {
        var data = Data(count: max(byteCount, 1))
        data.withUnsafeMutableBytes { rawBuffer in
            guard let base = rawBuffer.baseAddress else { return }
            let status = SecRandomCopyBytes(kSecRandomDefault, rawBuffer.count, base)
            if status != errSecSuccess {
                // Fallback deterministic pseudo-random non-zero fill (still incompressible compared to zeros).
                let ptr = base.assumingMemoryBound(to: UInt8.self)
                var state: UInt64 = 0x9E37_79B9_7F4A_7C15
                for index in 0..<rawBuffer.count {
                    state = state &* 6364136223846793005 &+ 1442695040888963407
                    ptr[index] = UInt8(truncatingIfNeeded: state >> 33)
                }
            }
        }
        return data
    }

    nonisolated static func durationSeconds(_ duration: Duration) -> Double {
        Double(duration.components.seconds) + Double(duration.components.attoseconds) / 1_000_000_000_000_000_000.0
    }

    nonisolated static func durationMilliseconds(_ duration: Duration) -> Double {
        Double(duration.components.seconds) * 1_000.0 + Double(duration.components.attoseconds) / 1_000_000_000_000_000.0
    }

    nonisolated private static func median(ofSorted values: [Double]) -> Double {
        guard !values.isEmpty else { return 0 }
        let mid = values.count / 2
        if values.count.isMultiple(of: 2) {
            return (values[mid - 1] + values[mid]) / 2.0
        }
        return values[mid]
    }

    nonisolated static func makeEphemeralSession(
        requestTimeout: TimeInterval,
        resourceTimeout: TimeInterval,
        protocolClasses: [AnyClass]? = nil,
        delegate: URLSessionDelegate? = nil
    ) -> URLSession {
        let config = URLSessionConfiguration.ephemeral
        config.urlCache = nil
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        config.httpMaximumConnectionsPerHost = 8
        config.timeoutIntervalForRequest = requestTimeout
        config.timeoutIntervalForResource = resourceTimeout
        config.waitsForConnectivity = false
        if let protocolClasses {
            config.protocolClasses = protocolClasses
        }
        return URLSession(configuration: config, delegate: delegate, delegateQueue: nil)
    }
}

// MARK: - Download Phase Runner (Multi-Stream, Refilling, Zero Buffering)

private final class DownloadPhaseRunner: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    private let configuration: SpeedTestService.Configuration
    private let protocolClasses: [AnyClass]?
    private let lock = NSLock()

    private var session: URLSession?
    private var activeTasks: [Int: URLSessionDataTask] = [:]
    private var validatedTaskIDs: Set<Int> = []
    private var rejectedTaskIDs: Set<Int> = []
    private var nextTaskID = 0
    private var totalBytes: Int64 = 0
    private var validatedResponseCount = 0
    private var failedTaskCount = 0
    private var detectedColo: String?
    private var isStopped = false

    init(configuration: SpeedTestService.Configuration, protocolClasses: [AnyClass]?) {
        self.configuration = configuration
        self.protocolClasses = protocolClasses
    }

    func run(
        onProgress: @escaping @Sendable (_ fraction: Double, _ liveMbps: Double?, _ colo: String?) -> Void
    ) async throws -> (mbps: Double, colo: String?) {
        let session = SpeedTestService.makeEphemeralSession(
            requestTimeout: 8,
            resourceTimeout: max(configuration.phaseDurationSeconds + 6, 12),
            protocolClasses: protocolClasses,
            delegate: self
        )

        let shouldAbortEarly = lock.withLock { () -> Bool in
            self.session = session
            return isStopped
        }

        guard !shouldAbortEarly else {
            session.invalidateAndCancel()
            throw CancellationError()
        }

        defer {
            stop()
            session.invalidateAndCancel()
        }

        let start = ContinuousClock.now
        for _ in 0..<max(configuration.streamCount, 1) {
            spawnNextTask()
        }

        var samples: [SpeedTestService.ThroughputSample] = []
        var prevBytes: Int64 = 0
        var prevTime = start
        let intervalMs = max(configuration.sampleIntervalMilliseconds, 50)
        let targetDuration = max(configuration.phaseDurationSeconds, 0.5)

        while true {
            try Task.checkCancellation()
            try await Task.sleep(for: .milliseconds(intervalMs))

            let now = ContinuousClock.now
            let elapsed = SpeedTestService.durationSeconds(start.duration(to: now))
            let dt = max(SpeedTestService.durationSeconds(prevTime.duration(to: now)), 0.001)

            let (currentBytes, currentColo, failures, validResponses, activeCount) = lock.withLock {
                (totalBytes, detectedColo, failedTaskCount, validatedResponseCount, activeTasks.count)
            }

            let deltaBytes = max(currentBytes - prevBytes, 0)
            let instantMbps = Double(deltaBytes) * 8.0 / dt / 1_000_000.0
            if deltaBytes > 0 {
                samples.append(.init(elapsedSeconds: elapsed, megabitsPerSecond: instantMbps))
            }

            let liveMbps = SpeedTestService.computeThroughputMbps(
                samples: samples,
                rampUpSeconds: configuration.rampUpSeconds
            )
            onProgress(min(elapsed / targetDuration, 1.0), liveMbps, currentColo)

            prevBytes = currentBytes
            prevTime = now

            // Abort early if every stream has failed without receiving any valid data.
            if validResponses == 0 && activeCount == 0 && failures >= max(configuration.streamCount, 1) {
                throw SpeedTestError.noDownloadData
            }
            // Also bail if repeated failures happen with zero valid data after half the window.
            if validResponses == 0 && failures >= max(configuration.streamCount * 2, 4) {
                throw SpeedTestError.noDownloadData
            }
            if elapsed >= targetDuration {
                break
            }
        }

        stop()

        let (finalBytes, finalColo, finalValidCount) = lock.withLock {
            (totalBytes, detectedColo, validatedResponseCount)
        }

        guard finalValidCount > 0, finalBytes > 0,
              let mbps = SpeedTestService.computeThroughputMbps(
                samples: samples,
                rampUpSeconds: configuration.rampUpSeconds
              ) else {
            throw SpeedTestError.noDownloadData
        }

        return (mbps, finalColo)
    }

    func stop() {
        lock.lock()
        guard !isStopped else {
            lock.unlock()
            return
        }
        isStopped = true
        let tasks = Array(activeTasks.values)
        activeTasks.removeAll()
        validatedTaskIDs.removeAll()
        lock.unlock()
        for task in tasks {
            task.cancel()
        }
    }

    private func spawnNextTask() {
        lock.lock()
        guard !isStopped,
              let session,
              failedTaskCount < max(configuration.streamCount * 4, 8),
              let url = SpeedTestService.makeDownloadURL(
                baseURL: configuration.baseURL,
                byteCount: configuration.downloadChunkBytes,
                nonce: UUID().uuidString
              ) else {
            lock.unlock()
            return
        }

        let id = nextTaskID
        nextTaskID += 1
        var request = URLRequest(url: url)
        request.cachePolicy = .reloadIgnoringLocalCacheData
        request.setValue("no-cache", forHTTPHeaderField: "Cache-Control")
        let task = session.dataTask(with: request)
        task.taskDescription = String(id)
        activeTasks[id] = task
        lock.unlock()

        task.resume()
    }

    func urlSession(
        _ session: URLSession,
        dataTask: URLSessionDataTask,
        didReceive response: URLResponse,
        completionHandler: @escaping (URLSession.ResponseDisposition) -> Void
    ) {
        guard let desc = dataTask.taskDescription, let id = Int(desc) else {
            completionHandler(.cancel)
            return
        }

        guard SpeedTestService.isValidHTTPResponse(response, rejectHTML: true) else {
            lock.lock()
            rejectedTaskIDs.insert(id)
            failedTaskCount += 1
            lock.unlock()
            completionHandler(.cancel)
            return
        }

        lock.lock()
        guard !isStopped else {
            lock.unlock()
            completionHandler(.cancel)
            return
        }
        validatedTaskIDs.insert(id)
        validatedResponseCount += 1
        if detectedColo == nil,
           let http = response as? HTTPURLResponse,
           let colo = http.value(forHTTPHeaderField: "cf-meta-colo"),
           !colo.isEmpty {
            detectedColo = colo.uppercased()
        }
        lock.unlock()

        completionHandler(.allow)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        guard let desc = dataTask.taskDescription, let id = Int(desc) else { return }
        lock.lock()
        if !isStopped && validatedTaskIDs.contains(id) {
            totalBytes += Int64(data.count)
        }
        lock.unlock()
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        guard let desc = task.taskDescription, let id = Int(desc) else { return }
        lock.lock()
        activeTasks.removeValue(forKey: id)
        let wasValidated = validatedTaskIDs.remove(id) != nil
        let wasRejected = rejectedTaskIDs.remove(id) != nil
        if error != nil && !isStopped && !wasValidated && !wasRejected {
            failedTaskCount += 1
        }
        let shouldRespawn = !isStopped && (wasValidated || failedTaskCount < max(configuration.streamCount * 4, 8))
        lock.unlock()

        if shouldRespawn {
            spawnNextTask()
        }
    }
}

// MARK: - Upload Phase Runner (Multi-Stream, Refilling, Adaptive Random Payloads)

private final class UploadPhaseRunner: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    private let configuration: SpeedTestService.Configuration
    private let payloadPool: Data
    private let protocolClasses: [AnyClass]?
    private let lock = NSLock()

    private var session: URLSession?
    private var activeTasks: [Int: URLSessionUploadTask] = [:]
    private var rejectedTaskIDs: Set<Int> = []
    private var taskStartTimes: [Int: ContinuousClock.Instant] = [:]
    private var taskChunkSizes: [Int: Int] = [:]
    private var nextTaskID = 0
    private var currentChunkSize: Int
    private var totalBytesSent: Int64 = 0
    private var confirmedResponses = 0
    private var failedTaskCount = 0
    private var detectedColo: String?
    private var isStopped = false

    init(
        configuration: SpeedTestService.Configuration,
        payloadPool: Data,
        protocolClasses: [AnyClass]?
    ) {
        self.configuration = configuration
        self.payloadPool = payloadPool
        self.protocolClasses = protocolClasses
        self.currentChunkSize = min(configuration.initialUploadChunkBytes, payloadPool.count)
    }

    func run(
        onProgress: @escaping @Sendable (_ fraction: Double, _ liveMbps: Double?, _ colo: String?) -> Void
    ) async throws -> (mbps: Double, colo: String?) {
        let session = SpeedTestService.makeEphemeralSession(
            requestTimeout: 8,
            resourceTimeout: max(configuration.phaseDurationSeconds + 6, 12),
            protocolClasses: protocolClasses,
            delegate: self
        )

        let shouldAbortEarly = lock.withLock { () -> Bool in
            self.session = session
            return isStopped
        }

        guard !shouldAbortEarly else {
            session.invalidateAndCancel()
            throw CancellationError()
        }

        defer {
            stop()
            session.invalidateAndCancel()
        }

        let start = ContinuousClock.now
        for _ in 0..<max(configuration.streamCount, 1) {
            spawnNextTask()
        }

        var samples: [SpeedTestService.ThroughputSample] = []
        var prevBytes: Int64 = 0
        var prevTime = start
        let intervalMs = max(configuration.sampleIntervalMilliseconds, 50)
        let targetDuration = max(configuration.phaseDurationSeconds, 0.5)

        while true {
            try Task.checkCancellation()
            try await Task.sleep(for: .milliseconds(intervalMs))

            let now = ContinuousClock.now
            let elapsed = SpeedTestService.durationSeconds(start.duration(to: now))
            let dt = max(SpeedTestService.durationSeconds(prevTime.duration(to: now)), 0.001)

            let (currentBytes, currentColo, failures, confirmed, activeCount) = lock.withLock {
                (totalBytesSent, detectedColo, failedTaskCount, confirmedResponses, activeTasks.count)
            }

            let deltaBytes = max(currentBytes - prevBytes, 0)
            let instantMbps = Double(deltaBytes) * 8.0 / dt / 1_000_000.0
            if deltaBytes > 0 {
                samples.append(.init(elapsedSeconds: elapsed, megabitsPerSecond: instantMbps))
            }

            let liveMbps = SpeedTestService.computeThroughputMbps(
                samples: samples,
                rampUpSeconds: configuration.rampUpSeconds
            )
            onProgress(min(elapsed / targetDuration, 1.0), liveMbps, currentColo)

            prevBytes = currentBytes
            prevTime = now

            if confirmed == 0 && activeCount == 0 && failures >= max(configuration.streamCount, 1) {
                throw SpeedTestError.noUploadConfirmation
            }
            if confirmed == 0 && failures >= max(configuration.streamCount * 2, 4) {
                throw SpeedTestError.noUploadConfirmation
            }
            if elapsed >= targetDuration {
                break
            }
        }

        stop()

        let (finalBytes, finalColo, finalConfirmed) = lock.withLock {
            (totalBytesSent, detectedColo, confirmedResponses)
        }

        guard finalConfirmed > 0, finalBytes > 0,
              let mbps = SpeedTestService.computeThroughputMbps(
                samples: samples,
                rampUpSeconds: configuration.rampUpSeconds
              ) else {
            throw SpeedTestError.noUploadConfirmation
        }

        return (mbps, finalColo)
    }

    func stop() {
        lock.lock()
        guard !isStopped else {
            lock.unlock()
            return
        }
        isStopped = true
        let tasks = Array(activeTasks.values)
        activeTasks.removeAll()
        taskStartTimes.removeAll()
        taskChunkSizes.removeAll()
        lock.unlock()
        for task in tasks {
            task.cancel()
        }
    }

    private func spawnNextTask() {
        lock.lock()
        guard !isStopped,
              let session,
              failedTaskCount < max(configuration.streamCount * 4, 8),
              let url = SpeedTestService.makeUploadURL(
                baseURL: configuration.baseURL,
                nonce: UUID().uuidString
              ) else {
            lock.unlock()
            return
        }

        let id = nextTaskID
        nextTaskID += 1
        let chunkSize = min(max(currentChunkSize, 1), payloadPool.count)
        let body = payloadPool.prefix(chunkSize)

        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.cachePolicy = .reloadIgnoringLocalCacheData
        request.setValue("application/octet-stream", forHTTPHeaderField: "Content-Type")
        request.setValue("no-cache", forHTTPHeaderField: "Cache-Control")

        let task = session.uploadTask(with: request, from: body)
        task.taskDescription = String(id)
        activeTasks[id] = task
        taskStartTimes[id] = .now
        taskChunkSizes[id] = chunkSize
        lock.unlock()

        task.resume()
    }

    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        didSendBodyData bytesSent: Int64,
        totalBytesSent: Int64,
        totalBytesExpectedToSend: Int64
    ) {
        lock.lock()
        if !isStopped {
            self.totalBytesSent += bytesSent
        }
        lock.unlock()
    }

    func urlSession(
        _ session: URLSession,
        dataTask: URLSessionDataTask,
        didReceive response: URLResponse,
        completionHandler: @escaping (URLSession.ResponseDisposition) -> Void
    ) {
        guard let desc = dataTask.taskDescription, let id = Int(desc) else {
            completionHandler(.cancel)
            return
        }

        guard SpeedTestService.isValidHTTPResponse(response, rejectHTML: false) else {
            lock.lock()
            rejectedTaskIDs.insert(id)
            failedTaskCount += 1
            lock.unlock()
            completionHandler(.cancel)
            return
        }

        lock.lock()
        if !isStopped {
            confirmedResponses += 1
            if detectedColo == nil,
               let http = response as? HTTPURLResponse,
               let colo = http.value(forHTTPHeaderField: "cf-meta-colo"),
               !colo.isEmpty {
                detectedColo = colo.uppercased()
            }
            if let started = taskStartTimes[id], let chunkSize = taskChunkSizes[id] {
                let elapsed = SpeedTestService.durationSeconds(started.duration(to: .now))
                let nextSize = SpeedTestService.nextUploadChunkSize(
                    current: chunkSize,
                    durationSeconds: elapsed,
                    minSize: min(configuration.initialUploadChunkBytes, payloadPool.count),
                    maxSize: payloadPool.count
                )
                currentChunkSize = max(currentChunkSize, nextSize)
            }
        }
        lock.unlock()

        completionHandler(.allow)
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        guard let desc = task.taskDescription, let id = Int(desc) else { return }
        lock.lock()
        activeTasks.removeValue(forKey: id)
        let wasRejected = rejectedTaskIDs.remove(id) != nil
        taskStartTimes.removeValue(forKey: id)
        taskChunkSizes.removeValue(forKey: id)
        if error != nil && !isStopped && !wasRejected {
            failedTaskCount += 1
        }
        let shouldRespawn = !isStopped && failedTaskCount < max(configuration.streamCount * 4, 8)
        lock.unlock()

        if shouldRespawn {
            spawnNextTask()
        }
    }
}
