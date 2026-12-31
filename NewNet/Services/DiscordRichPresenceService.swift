import Darwin
import Foundation
import os.log

// MARK: - Status & Models

nonisolated enum DiscordIPCStatus: Equatable, Sendable {
    case disabled
    case needsApplicationID
    case waitingForDiscord
    case connected
    case error(message: String)

    var isConnected: Bool {
        if case .connected = self { return true }
        return false
    }

    var shortLabel: String {
        switch self {
        case .disabled: return "Disabled"
        case .needsApplicationID: return "Needs App ID"
        case .waitingForDiscord: return "Waiting for app…"
        case .connected: return "Connected"
        case .error: return "Error"
        }
    }

    var detailLabel: String {
        switch self {
        case .disabled:
            return "Off"
        case .needsApplicationID:
            return "Enter a valid Discord Application ID"
        case .waitingForDiscord:
            return "Waiting for Discord desktop app…"
        case .connected:
            return "Connected to Discord"
        case .error(let message):
            return message
        }
    }
}

nonisolated enum DiscordIPCOpcode: UInt32, Sendable {
    case handshake = 0
    case frame = 1
    case close = 2
    case ping = 3
    case pong = 4
}

nonisolated struct DiscordPresencePayload: Equatable, Sendable {
    let title: String
    let artist: String
    let album: String?
    let playerName: String
    let startTimestamp: Int
    let endTimestamp: Int?
    let artworkURL: String?

    init(
        title: String,
        artist: String,
        album: String?,
        playerName: String,
        startTimestamp: Int,
        endTimestamp: Int?,
        artworkURL: String?
    ) {
        self.title = title
        self.artist = artist
        self.album = album
        self.playerName = playerName
        self.startTimestamp = startTimestamp
        self.endTimestamp = endTimestamp
        self.artworkURL = artworkURL
    }

    init(track: TrackMetadata, position: TimeInterval, now: Date = Date()) {
        let clampedPosition = max(0, position)
        let start = Int((now.timeIntervalSince1970 - clampedPosition).rounded())
        let end: Int?
        if track.duration > 0 {
            let computedEnd = Int((now.timeIntervalSince1970 + max(0, track.duration - clampedPosition)).rounded())
            end = computedEnd >= start ? computedEnd : nil
        } else {
            end = nil
        }

        let validatedArtworkURL: String?
        if let url = track.artworkURL,
           let scheme = url.scheme?.lowercased(),
           scheme == "https",
           let host = url.host, !host.isEmpty {
            validatedArtworkURL = url.absoluteString
        } else {
            validatedArtworkURL = nil
        }

        self.init(
            title: Self.normalizeField(track.title, fallback: "Unknown Track"),
            artist: Self.normalizeField(track.artist, fallback: "Unknown Artist"),
            album: track.album.flatMap { Self.trimmedOrNil($0) }.map { Self.normalizeField($0, fallback: "") },
            playerName: Self.normalizeField(track.player.rawValue, fallback: "NewNet"),
            startTimestamp: start,
            endTimestamp: end,
            artworkURL: validatedArtworkURL
        )
    }

    /// Returns `true` when two payloads represent the same track state within `seekTolerance` seconds,
    /// avoiding redundant IPC writes on normal polling ticks.
    func isEquivalent(to other: DiscordPresencePayload?, seekTolerance: Int = 3) -> Bool {
        guard let other else { return false }
        guard title == other.title,
              artist == other.artist,
              album == other.album,
              playerName == other.playerName,
              artworkURL == other.artworkURL else {
            return false
        }
        guard abs(startTimestamp - other.startTimestamp) <= seekTolerance else {
            return false
        }
        switch (endTimestamp, other.endTimestamp) {
        case (nil, nil):
            return true
        case let (lhs?, rhs?):
            return abs(lhs - rhs) <= seekTolerance
        default:
            return false
        }
    }

    private static func trimmedOrNil(_ value: String) -> String? {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    /// Discord requires text fields to be between 2 and 128 characters.
    static func normalizeField(_ value: String, fallback: String, maxLength: Int = 128) -> String {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        let candidate = trimmed.isEmpty ? fallback : trimmed
        if candidate.isEmpty {
            return ""
        }
        let bounded = candidate.count > maxLength ? String(candidate.prefix(maxLength - 1)) + "…" : candidate
        if bounded.count == 1 {
            return bounded + " "
        }
        return bounded
    }
}

// MARK: - Pure Framing & Protocol Helpers

nonisolated struct DiscordIPCUpdateResult: Equatable, Sendable {
    let status: DiscordIPCStatus
    let didSend: Bool
}

nonisolated enum DiscordIPCFraming {
    static let maxFrameBytes = 1_048_576
    static let headerLength = 8
    static let activityTypeListening = 2
    static let statusDisplayTypeDetails = 2

    static func isValidApplicationID(_ rawValue: String) -> Bool {
        let trimmed = rawValue.trimmingCharacters(in: .whitespacesAndNewlines)
        guard (17...22).contains(trimmed.count) else { return false }
        return trimmed.allSatisfy { $0.isASCII && $0.isNumber }
    }

    static func candidateSocketPaths(environment: [String: String] = ProcessInfo.processInfo.environment) -> [String] {
        var directories: [String] = []

        if let tmpDir = environment["TMPDIR"]?.trimmingCharacters(in: .whitespacesAndNewlines), !tmpDir.isEmpty {
            let normalized = tmpDir.hasSuffix("/") && tmpDir.count > 1
                ? String(tmpDir.dropLast())
                : tmpDir
            directories.append(normalized)
        }

        if !directories.contains("/tmp") {
            directories.append("/tmp")
        }

        var paths: [String] = []
        for dir in directories {
            for index in 0...9 {
                let candidate = "\(dir)/discord-ipc-\(index)"
                if !paths.contains(candidate) {
                    paths.append(candidate)
                }
            }
        }
        return paths
    }

    static func encodeFrame(opcode: DiscordIPCOpcode, payload: Data) -> Data {
        var frame = Data(capacity: headerLength + payload.count)
        var opLE = opcode.rawValue.littleEndian
        var lenLE = UInt32(payload.count).littleEndian
        withUnsafeBytes(of: &opLE) { frame.append(contentsOf: $0) }
        withUnsafeBytes(of: &lenLE) { frame.append(contentsOf: $0) }
        frame.append(payload)
        return frame
    }

    static func decodeHeader(_ data: Data) -> (opcode: UInt32, length: UInt32)? {
        guard data.count == headerLength else { return nil }
        let bytes = [UInt8](data)
        let opcode = UInt32(bytes[0])
            | (UInt32(bytes[1]) << 8)
            | (UInt32(bytes[2]) << 16)
            | (UInt32(bytes[3]) << 24)
        let length = UInt32(bytes[4])
            | (UInt32(bytes[5]) << 8)
            | (UInt32(bytes[6]) << 16)
            | (UInt32(bytes[7]) << 24)
        return (opcode, length)
    }

    static func handshakePayload(applicationID: String) throws -> Data {
        let dict: [String: Any] = [
            "v": 1,
            "client_id": applicationID.trimmingCharacters(in: .whitespacesAndNewlines)
        ]
        return try JSONSerialization.data(withJSONObject: dict, options: [])
    }

    static func setActivityPayload(
        _ presence: DiscordPresencePayload,
        pid: Int32 = getpid(),
        nonce: String = UUID().uuidString
    ) throws -> Data {
        var timestamps: [String: Int] = [
            "start": presence.startTimestamp
        ]
        if let end = presence.endTimestamp {
            timestamps["end"] = end
        }

        var activity: [String: Any] = [
            "type": activityTypeListening,
            "name": presence.playerName,
            "status_display_type": statusDisplayTypeDetails,
            "details": presence.title,
            "state": presence.artist,
            "timestamps": timestamps
        ]

        var assets: [String: String] = [
            "large_text": (presence.album?.isEmpty == false ? presence.album! : presence.playerName)
        ]
        if let artworkURL = presence.artworkURL {
            assets["large_image"] = artworkURL
        }
        activity["assets"] = assets

        let body: [String: Any] = [
            "cmd": "SET_ACTIVITY",
            "args": [
                "pid": Int(pid),
                "activity": activity
            ],
            "nonce": nonce
        ]
        return try JSONSerialization.data(withJSONObject: body, options: [])
    }

    static func clearActivityPayload(
        pid: Int32 = getpid(),
        nonce: String = UUID().uuidString
    ) throws -> Data {
        let body: [String: Any] = [
            "cmd": "SET_ACTIVITY",
            "args": [
                "pid": Int(pid),
                "activity": NSNull()
            ],
            "nonce": nonce
        ]
        return try JSONSerialization.data(withJSONObject: body, options: [])
    }
}

// MARK: - Protocol

nonisolated protocol DiscordRichPresenceServiceProtocol: Sendable {
    func updateActivity(_ payload: DiscordPresencePayload, applicationID: String) async -> DiscordIPCUpdateResult
    func clearActivity(applicationID: String) async -> DiscordIPCStatus
    func disconnect() async
    func disconnectSynchronously()
}

nonisolated extension DiscordRichPresenceServiceProtocol {
    func disconnectSynchronously() {}
}

// MARK: - Live Service

actor DiscordRichPresenceService: DiscordRichPresenceServiceProtocol {
    nonisolated private static let logger = Logger(
        subsystem: Bundle.main.bundleIdentifier ?? "NewNet",
        category: "DiscordIPC"
    )

    private nonisolated let ioQueue = DispatchQueue(label: "com.newnet.discord-ipc", qos: .utility)
    private let socketPathsOverride: [String]?
    private let minUpdateInterval: TimeInterval
    private let reconnectBackoff: TimeInterval

    private nonisolated let transport = DiscordUnixSocketTransport()
    private var connectedApplicationID: String?
    private var lastSentPayload: DiscordPresencePayload?
    private var lastWriteDate: Date?
    private var lastFailedConnectDate: Date?
    private var lastStatus: DiscordIPCStatus = .disabled

    init(
        socketPathsOverride: [String]? = nil,
        minUpdateInterval: TimeInterval = 1.0,
        reconnectBackoff: TimeInterval = 15.0
    ) {
        self.socketPathsOverride = socketPathsOverride
        self.minUpdateInterval = minUpdateInterval
        self.reconnectBackoff = reconnectBackoff
    }

    func updateActivity(_ payload: DiscordPresencePayload, applicationID: String) async -> DiscordIPCUpdateResult {
        let trimmedID = applicationID.trimmingCharacters(in: .whitespacesAndNewlines)
        guard DiscordIPCFraming.isValidApplicationID(trimmedID) else {
            await closeConnection()
            lastStatus = .needsApplicationID
            return DiscordIPCUpdateResult(status: lastStatus, didSend: false)
        }

        if connectedApplicationID != nil, connectedApplicationID != trimmedID {
            await closeConnection()
        }

        // Deduplicate unchanged presence updates.
        if lastStatus.isConnected, payload.isEquivalent(to: lastSentPayload) {
            return DiscordIPCUpdateResult(status: lastStatus, didSend: true)
        }

        // Throttle rapid skips/scrubbing to stay well within Discord IPC limits.
        // Return didSend: false so callers do not mark the skipped payload as already sent.
        if lastStatus.isConnected,
           let lastWriteDate,
           Date().timeIntervalSince(lastWriteDate) < minUpdateInterval,
           lastSentPayload != nil {
            return DiscordIPCUpdateResult(status: lastStatus, didSend: false)
        }

        // If disconnected, respect bounded backoff unless Discord connects or enough time passed.
        if connectedApplicationID == nil,
           let lastFailedConnectDate,
           Date().timeIntervalSince(lastFailedConnectDate) < reconnectBackoff {
            return DiscordIPCUpdateResult(status: lastStatus, didSend: false)
        }

        let ensureResult = await ensureConnected(applicationID: trimmedID)
        if !ensureResult.isConnected {
            lastStatus = ensureResult
            return DiscordIPCUpdateResult(status: lastStatus, didSend: false)
        }

        do {
            let data = try DiscordIPCFraming.setActivityPayload(payload)
            let result = await runIO { transport in
                try transport.sendCommand(payload: data)
            }
            switch result {
            case .success:
                lastSentPayload = payload
                lastWriteDate = Date()
                lastStatus = .connected
                return DiscordIPCUpdateResult(status: lastStatus, didSend: true)
            case .failure(let error):
                await handleIOFailure(error)
                return DiscordIPCUpdateResult(status: lastStatus, didSend: false)
            }
        } catch {
            lastStatus = .error(message: "Failed to encode Discord presence.")
            return DiscordIPCUpdateResult(status: lastStatus, didSend: false)
        }
    }

    func clearActivity(applicationID: String) async -> DiscordIPCStatus {
        let trimmedID = applicationID.trimmingCharacters(in: .whitespacesAndNewlines)
        guard DiscordIPCFraming.isValidApplicationID(trimmedID) else {
            await closeConnection()
            lastStatus = .needsApplicationID
            return lastStatus
        }

        guard connectedApplicationID == trimmedID else {
            lastSentPayload = nil
            lastStatus = .waitingForDiscord
            return lastStatus
        }

        guard lastSentPayload != nil else {
            return lastStatus
        }

        do {
            let data = try DiscordIPCFraming.clearActivityPayload()
            let result = await runIO { transport in
                try transport.sendCommand(payload: data)
            }
            switch result {
            case .success:
                lastSentPayload = nil
                lastWriteDate = Date()
                lastStatus = .connected
            case .failure(let error):
                await handleIOFailure(error)
            }
        } catch {
            lastSentPayload = nil
        }

        return lastStatus
    }

    func disconnect() async {
        if connectedApplicationID != nil, lastSentPayload != nil,
           let clearData = try? DiscordIPCFraming.clearActivityPayload() {
            _ = await runIO { transport in
                try transport.sendCommand(payload: clearData)
            }
        }
        await closeConnection()
        lastFailedConnectDate = nil
        lastStatus = .disabled
    }

    nonisolated func disconnectSynchronously() {
        let transportRef = self.transport
        ioQueue.sync {
            transportRef.clearAndCloseIfOpen()
        }
    }

    private func ensureConnected(applicationID: String) async -> DiscordIPCStatus {
        if connectedApplicationID == applicationID {
            return .connected
        }

        let candidates = socketPathsOverride ?? DiscordIPCFraming.candidateSocketPaths()
        let result = await runIO { transport -> Void in
            try transport.connectAndHandshake(applicationID: applicationID, candidates: candidates)
        }

        switch result {
        case .success:
            connectedApplicationID = applicationID
            lastFailedConnectDate = nil
            lastSentPayload = nil
            Self.logger.notice("Connected to Discord desktop IPC")
            return .connected
        case .failure(let error):
            connectedApplicationID = nil
            lastSentPayload = nil
            lastFailedConnectDate = Date()
            if case DiscordIPCError.rejected(let message) = error {
                Self.logger.warning("Discord IPC rejected client ID: \(message, privacy: .public)")
                return .error(message: message)
            }
            return .waitingForDiscord
        }
    }

    private func handleIOFailure(_ error: Error) async {
        await closeConnection()
        lastFailedConnectDate = Date()
        if case DiscordIPCError.rejected(let message) = error {
            lastStatus = .error(message: message)
        } else {
            lastStatus = .waitingForDiscord
        }
    }

    private func closeConnection() async {
        connectedApplicationID = nil
        lastSentPayload = nil
        lastWriteDate = nil
        _ = await runIO { transport in
            transport.close()
        }
    }

    private func runIO<T: Sendable>(
        _ operation: @escaping @Sendable (DiscordUnixSocketTransport) throws -> T
    ) async -> Result<T, Error> {
        let transportRef = self.transport
        return await withCheckedContinuation { continuation in
            ioQueue.async {
                do {
                    let value = try operation(transportRef)
                    continuation.resume(returning: .success(value))
                } catch {
                    continuation.resume(returning: .failure(error))
                }
            }
        }
    }
}

// MARK: - Internal Unix Socket Transport

nonisolated enum DiscordIPCError: Error, Sendable {
    case socketNotFound
    case connectionClosed
    case invalidFrame
    case ioError(Int32)
    case rejected(String)
}

/// Accessed strictly on `DiscordRichPresenceService.ioQueue`.
nonisolated final class DiscordUnixSocketTransport: @unchecked Sendable {
    private var fd: Int32 = -1

    deinit {
        close()
    }

    func connectAndHandshake(applicationID: String, candidates: [String]) throws {
        close()

        var connectedFD: Int32 = -1
        for path in candidates {
            if let descriptor = Self.openSocket(at: path) {
                connectedFD = descriptor
                break
            }
        }

        guard connectedFD >= 0 else {
            throw DiscordIPCError.socketNotFound
        }

        self.fd = connectedFD
        do {
            let handshake = try DiscordIPCFraming.handshakePayload(applicationID: applicationID)
            try writeFrame(opcode: .handshake, payload: handshake)
            let response = try readCommandResponse()
            try Self.throwIfErrorEvent(response, fallbackMessage: "Discord rejected the Application ID.")
        } catch {
            close()
            throw error
        }
    }

    func sendCommand(payload: Data) throws {
        guard fd >= 0 else {
            throw DiscordIPCError.connectionClosed
        }
        try writeFrame(opcode: .frame, payload: payload)
        let response = try readCommandResponse()
        try Self.throwIfErrorEvent(response, fallbackMessage: "Discord rejected the activity update.")
    }

    func clearAndCloseIfOpen() {
        if fd >= 0, let clearData = try? DiscordIPCFraming.clearActivityPayload() {
            try? writeFrame(opcode: .frame, payload: clearData)
        }
        close()
    }

    private static func throwIfErrorEvent(_ response: [String: Any], fallbackMessage: String) throws {
        guard let evt = response["evt"] as? String, evt == "ERROR" else { return }
        let msg = (response["data"] as? [String: Any])?["message"] as? String ?? fallbackMessage
        throw DiscordIPCError.rejected(msg)
    }

    func close() {
        if fd >= 0 {
            Darwin.close(fd)
            fd = -1
        }
    }

    private func writeFrame(opcode: DiscordIPCOpcode, payload: Data) throws {
        guard fd >= 0 else { throw DiscordIPCError.connectionClosed }
        let frame = DiscordIPCFraming.encodeFrame(opcode: opcode, payload: payload)
        try frame.withUnsafeBytes { rawBuffer in
            guard let basePtr = rawBuffer.baseAddress else { return }
            var totalWritten = 0
            while totalWritten < frame.count {
                let written = Darwin.send(fd, basePtr.advanced(by: totalWritten), frame.count - totalWritten, 0)
                if written < 0 {
                    if errno == EINTR { continue }
                    throw DiscordIPCError.ioError(errno)
                }
                if written == 0 {
                    throw DiscordIPCError.connectionClosed
                }
                totalWritten += written
            }
        }
    }

    private func readCommandResponse() throws -> [String: Any] {
        // Respond to any PING frames before returning the next FRAME payload.
        for _ in 0..<8 {
            let headerData = try readExact(count: DiscordIPCFraming.headerLength)
            guard let header = DiscordIPCFraming.decodeHeader(headerData),
                  header.length <= UInt32(DiscordIPCFraming.maxFrameBytes) else {
                throw DiscordIPCError.invalidFrame
            }

            let body = header.length > 0 ? try readExact(count: Int(header.length)) : Data()

            switch header.opcode {
            case DiscordIPCOpcode.ping.rawValue:
                try writeFrame(opcode: .pong, payload: body)
                continue
            case DiscordIPCOpcode.pong.rawValue:
                continue
            case DiscordIPCOpcode.close.rawValue:
                if let json = try? JSONSerialization.jsonObject(with: body) as? [String: Any],
                   let msg = json["message"] as? String, !msg.isEmpty {
                    throw DiscordIPCError.rejected(msg)
                }
                throw DiscordIPCError.connectionClosed
            case DiscordIPCOpcode.frame.rawValue:
                guard let json = try? JSONSerialization.jsonObject(with: body) as? [String: Any] else {
                    throw DiscordIPCError.invalidFrame
                }
                return json
            default:
                continue
            }
        }
        throw DiscordIPCError.invalidFrame
    }

    private func readExact(count: Int) throws -> Data {
        guard fd >= 0 else { throw DiscordIPCError.connectionClosed }
        var buffer = [UInt8](repeating: 0, count: count)
        var totalRead = 0
        while totalRead < count {
            let n = buffer.withUnsafeMutableBytes { rawBuffer -> Int in
                guard let base = rawBuffer.baseAddress else { return -1 }
                return Darwin.recv(fd, base.advanced(by: totalRead), count - totalRead, 0)
            }
            if n < 0 {
                if errno == EINTR { continue }
                throw DiscordIPCError.ioError(errno)
            }
            if n == 0 {
                throw DiscordIPCError.connectionClosed
            }
            totalRead += n
        }
        return Data(buffer)
    }

    private static func openSocket(at path: String) -> Int32? {
        guard isSafeSocketPath(path) else { return nil }

        var addr = sockaddr_un()
        let pathBytes = path.utf8CString
        let maxLen = MemoryLayout.size(ofValue: addr.sun_path)
        guard pathBytes.count <= maxLen else { return nil }

        let descriptor = Darwin.socket(AF_UNIX, SOCK_STREAM, 0)
        guard descriptor >= 0 else { return nil }

        // Prevent SIGPIPE if Discord exits mid-write.
        var noSigPipe: Int32 = 1
        _ = setsockopt(descriptor, SOL_SOCKET, SO_NOSIGPIPE, &noSigPipe, socklen_t(MemoryLayout<Int32>.size))

        // Bound blocking socket I/O so reads/writes never stall indefinitely.
        var timeout = timeval(tv_sec: 1, tv_usec: 500_000)
        _ = setsockopt(descriptor, SOL_SOCKET, SO_RCVTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))
        _ = setsockopt(descriptor, SOL_SOCKET, SO_SNDTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))

        addr.sun_family = sa_family_t(AF_UNIX)
        withUnsafeMutableBytes(of: &addr.sun_path) { sunPathBuffer in
            sunPathBuffer.copyBytes(from: pathBytes.map { UInt8(bitPattern: $0) })
        }

        let connectResult = withUnsafePointer(to: &addr) { ptr in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sockPtr in
                Darwin.connect(descriptor, sockPtr, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }

        guard connectResult == 0, isPeerOwnedByCurrentUser(descriptor) else {
            Darwin.close(descriptor)
            return nil
        }

        return descriptor
    }

    static func isSafeSocketPath(_ path: String) -> Bool {
        var st = stat()
        guard lstat(path, &st) == 0 else { return false }
        let type = st.st_mode & S_IFMT
        // Reject symlinks and non-socket files.
        guard type == S_IFSOCK else { return false }
        // Socket must be owned by the current user and not writable by group/others.
        guard st.st_uid == getuid(), (st.st_mode & (S_IWGRP | S_IWOTH)) == 0 else {
            return false
        }
        return true
    }

    private static func isPeerOwnedByCurrentUser(_ descriptor: Int32) -> Bool {
        var cred = xucred()
        var len = socklen_t(MemoryLayout<xucred>.size)
        guard getsockopt(descriptor, SOL_LOCAL, LOCAL_PEERCRED, &cred, &len) == 0,
              cred.cr_version == XUCRED_VERSION else {
            return false
        }
        return cred.cr_uid == getuid()
    }
}
