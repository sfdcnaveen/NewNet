import CryptoKit
import Darwin
import Foundation
import os

enum YTDLPEvent {
    case title(String)
    case progress(downloadedBytes: Int64, totalBytes: Int64?)
    case finalFile(URL)
    case terminated(exitCode: Int32, message: String?)
}

struct CookieConfiguration: Sendable {
    let source: BrowserCookieSource
    let customCookiesPath: String
    let isSafariCookiesReadable: Bool
    let arguments: [String]?

    @MainActor
    init(settings: AppSettings) {
        self.source = settings.browserCookieSource
        self.customCookiesPath = settings.customCookiesPath
        self.isSafariCookiesReadable = AppSettings.isSafariCookiesReadable
        self.arguments = Self.buildArguments(
            source: settings.browserCookieSource,
            customCookiesPath: settings.customCookiesPath,
            isSafariCookiesReadable: AppSettings.isSafariCookiesReadable
        )
    }

    init(
        source: BrowserCookieSource = .safari,
        customCookiesPath: String = "",
        isSafariCookiesReadable: Bool = AppSettings.isSafariCookiesReadable
    ) {
        self.source = source
        self.customCookiesPath = customCookiesPath
        self.isSafariCookiesReadable = isSafariCookiesReadable
        self.arguments = Self.buildArguments(
            source: source,
            customCookiesPath: customCookiesPath,
            isSafariCookiesReadable: isSafariCookiesReadable
        )
    }

    private static func buildArguments(
        source: BrowserCookieSource,
        customCookiesPath: String,
        isSafariCookiesReadable: Bool
    ) -> [String]? {
        switch source {
        case .none:
            return nil
        case .safari:
            if isSafariCookiesReadable {
                return ["--cookies-from-browser", "safari"]
            }
            return nil
        case .chrome, .brave, .edge, .firefox:
            if let browserArg = source.ytDLPBrowserArg {
                return ["--cookies-from-browser", browserArg]
            }
            return nil
        case .custom:
            let customPath = customCookiesPath.trimmingCharacters(in: .whitespacesAndNewlines)
            if !customPath.isEmpty, FileManager.default.fileExists(atPath: customPath) {
                return ["--cookies", customPath]
            }
            return nil
        }
    }
}

enum YTDLPHumanError: Sendable {
    nonisolated static func humanize(_ raw: String, cookieConfig: CookieConfiguration? = nil) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            return "Unable to prepare media download."
        }

        let lower = trimmed.lowercased()

        // 1. YouTube Bot Check / Sign in to confirm you're not a bot
        if lower.contains("confirm you're not a bot") ||
           lower.contains("confirm you’re not a bot") ||
           (lower.contains("sign in to confirm") && (lower.contains("bot") || lower.contains("robot") || lower.contains("not a"))) ||
           lower.contains("protect our community") {

            if let cookieConfig {
                if cookieConfig.source == .safari && !cookieConfig.isSafariCookiesReadable {
                    return "YouTube requires verification. Safari cookies are selected, but Full Disk Access is needed for NewNet to read them. Grant Full Disk Access in macOS System Settings > Privacy & Security, or choose another browser in NewNet Settings."
                } else if cookieConfig.source != .none {
                    return "YouTube is requesting human verification for this video. Please ensure you are signed in to YouTube in \(cookieConfig.source.displayName), or try again shortly."
                }
            }
            return "YouTube requires verification to confirm you are not a bot. You can resolve this by enabling Browser Cookies in NewNet Settings."
        }

        // 2. Safari Cookies Permission Denied
        if (lower.contains("operation not permitted") || lower.contains("errno 1")) &&
           (lower.contains("cookies.binarycookies") || lower.contains("safari")) {
            return "NewNet could not read Safari cookies because macOS requires Full Disk Access. Grant NewNet Full Disk Access in System Settings > Privacy & Security > Full Disk Access, or select another browser in NewNet Settings."
        }

        // 3. Browser Cookie Database Locked or Missing
        if lower.contains("could not find") && lower.contains("cookies database") {
            let browser = cookieConfig?.source.displayName ?? "the selected browser"
            return "Could not find \(browser) cookie data. Please make sure \(browser) is installed, or select another browser in Settings."
        }

        if lower.contains("database is locked") || (lower.contains("could not copy") && lower.contains("cookie")) {
            let browser = cookieConfig?.source.displayName ?? "Your browser"
            return "\(browser) cookie database is locked. Try quitting \(browser) temporarily so NewNet can read the session cookies."
        }

        // 4. Age Restriction
        if lower.contains("sign in to confirm your age") ||
           lower.contains("confirm your age") ||
           lower.contains("inappropriate for some users") ||
           lower.contains("age-restricted") {
            return "This video is age-restricted by YouTube. Enable Browser Cookies in NewNet Settings with an account of legal age to download it."
        }

        // 5. Private / Members Only
        if lower.contains("private video") ||
           lower.contains("this video is private") ||
           lower.contains("join this channel") ||
           lower.contains("members-only") {
            return "This video is private or members-only. To download it, enable Browser Cookies in Settings with an account that has access."
        }

        // 6. Geographic / Region Restriction
        if lower.contains("not made this video available in your country") ||
           lower.contains("not available in your country") ||
           lower.contains("geoblocked") ||
           lower.contains("geo-restricted") {
            return "This video is not available in your region due to geographic restrictions."
        }

        // 7. Video Removed or Unavailable
        if lower.contains("video unavailable") ||
           lower.contains("removed by the uploader") ||
           lower.contains("terminated") ||
           lower.contains("no longer available") {
            return "This video is unavailable or has been removed."
        }

        // 8. Live stream pending / ongoing
        if lower.contains("live stream recording is not available") ||
           lower.contains("live event will begin in") ||
           lower.contains("premieres in") {
            return "This live stream has not started or is still in progress. Please try again after the broadcast finishes."
        }

        // 9. Rate Limited
        if lower.contains("too many requests") || lower.contains("http error 429") {
            return "Too many requests sent. Please wait a few moments before trying again."
        }

        // 10. Clean up generic yt-dlp technical errors
        var cleaned = trimmed
        if let regex = try? NSRegularExpression(pattern: #"^ERROR:\s*(\[[^\]]+\]\s*)?([a-zA-Z0-9_-]+:\s*)?"#, options: .caseInsensitive) {
            let range = NSRange(location: 0, length: (cleaned as NSString).length)
            cleaned = regex.stringByReplacingMatches(in: cleaned, range: range, withTemplate: "")
        }
        if let urlRegex = try? NSRegularExpression(pattern: #"https?://\S+"#, options: .caseInsensitive) {
            let range = NSRange(location: 0, length: (cleaned as NSString).length)
            cleaned = urlRegex.stringByReplacingMatches(in: cleaned, range: range, withTemplate: "")
        }
        if let flagRegex = try? NSRegularExpression(pattern: #"Use --\S+.*"#, options: .caseInsensitive) {
            let range = NSRange(location: 0, length: (cleaned as NSString).length)
            cleaned = flagRegex.stringByReplacingMatches(in: cleaned, range: range, withTemplate: "")
        }

        cleaned = cleaned.trimmingCharacters(in: .whitespacesAndNewlines)
        if cleaned.isEmpty {
            return "Unable to process this link with the media engine."
        }
        return cleaned
    }

    @MainActor
    static func humanize(_ raw: String, settings: AppSettings?) -> String {
        let config = settings.map { CookieConfiguration(settings: $0) }
        return humanize(raw, cookieConfig: config)
    }
}

enum YTDLPServiceError: LocalizedError {
    case binaryNotFound
    case installFailed(String)
    case inspectionFailed(String)

    var errorDescription: String? {
        switch self {
        case .binaryNotFound:
            return "The media engine is unavailable."
        case .installFailed(let message):
            return message
        case .inspectionFailed(let message):
            return message
        }
    }
}

nonisolated enum BinaryDownloadVerification {
    private static let allowedHosts: Set<String> = [
        "github.com",
        "objects.githubusercontent.com",
        "release-assets.githubusercontent.com"
    ]

    nonisolated static func validateTrustedHTTPSURL(_ url: URL) throws {
        guard url.scheme?.lowercased() == "https",
              let host = url.host?.lowercased(),
              allowedHosts.contains(host) || host.hasSuffix(".githubusercontent.com") else {
            throw YTDLPServiceError.installFailed("Refused binary download from untrusted source.")
        }
    }

    nonisolated static func sha256Hex(ofFileAt fileURL: URL) throws -> String {
        let handle = try FileHandle(forReadingFrom: fileURL)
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

    nonisolated static func fetchExpectedSHA256(from checksumURL: URL, assetName: String) async throws -> String {
        try validateTrustedHTTPSURL(checksumURL)

        var request = URLRequest(url: checksumURL)
        request.setValue("NewNet", forHTTPHeaderField: "User-Agent")
        let (data, response) = try await URLSession.shared.data(for: request)
        guard let httpResponse = response as? HTTPURLResponse,
              (200..<300).contains(httpResponse.statusCode),
              let content = String(data: data, encoding: .utf8) else {
            throw YTDLPServiceError.installFailed("Unable to verify checksum manifest.")
        }

        for rawLine in content.split(whereSeparator: \.isNewline) {
            let line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !line.isEmpty else { continue }
            let parts = line.split(maxSplits: 1, omittingEmptySubsequences: true, whereSeparator: \.isWhitespace)
            guard parts.count == 2 else { continue }
            let digest = String(parts[0]).lowercased()
            let fileName = String(parts[1])
                .trimmingCharacters(in: CharacterSet(charactersIn: "* "))
            if (fileName == assetName || fileName.hasSuffix("/\(assetName)")),
               digest.count == 64,
               digest.allSatisfy(\.isHexDigit) {
                return digest
            }
        }

        throw YTDLPServiceError.installFailed("Missing SHA-256 checksum for \(assetName).")
    }
}

actor YTDLPInstaller {
    private let fileManager = FileManager.default
    private var installTask: Task<URL, Error>?

    func ensureInstalled(
        targetURL: URL,
        downloadURL: URL,
        checksumURL: URL?,
        pinnedSHA256: String?,
        releaseTag: String,
        force: Bool = false
    ) async throws -> URL {
        if !force,
           fileManager.isExecutableFile(atPath: targetURL.path(percentEncoded: false)),
           installedReleaseTag(for: targetURL) == releaseTag
        {
            return targetURL
        }

        if let installTask {
            return try await installTask.value
        }

        let task = Task<URL, Error> {
            try BinaryDownloadVerification.validateTrustedHTTPSURL(downloadURL)

            let expectedDigest: String
            if let checksumURL {
                expectedDigest = try await BinaryDownloadVerification.fetchExpectedSHA256(
                    from: checksumURL,
                    assetName: "yt-dlp_macos"
                )
            } else if let pinnedSHA256 {
                expectedDigest = pinnedSHA256.lowercased()
            } else {
                throw YTDLPServiceError.installFailed("Missing integrity checksum for yt-dlp.")
            }

            let parentDirectory = targetURL.deletingLastPathComponent()
            try self.fileManager.createDirectory(at: parentDirectory, withIntermediateDirectories: true)

            let (temporaryURL, response) = try await URLSession.shared.download(from: downloadURL)
            defer { try? self.fileManager.removeItem(at: temporaryURL) }

            if let httpResponse = response as? HTTPURLResponse,
               !(200..<300).contains(httpResponse.statusCode) {
                throw YTDLPServiceError.installFailed("Unexpected HTTP status \(httpResponse.statusCode) downloading yt-dlp.")
            }

            let actualDigest = try BinaryDownloadVerification.sha256Hex(ofFileAt: temporaryURL)
            guard actualDigest == expectedDigest else {
                throw YTDLPServiceError.installFailed("Checksum verification failed for yt-dlp.")
            }

            if self.fileManager.fileExists(atPath: targetURL.path(percentEncoded: false)) {
                try self.fileManager.removeItem(at: targetURL)
            }

            try self.fileManager.moveItem(at: temporaryURL, to: targetURL)
            let path = targetURL.path(percentEncoded: false)
            try self.fileManager.setAttributes(
                [.posixPermissions: NSNumber(value: Int16(0o755))],
                ofItemAtPath: path
            )

            try releaseTag.write(to: self.versionMarkerURL(for: targetURL), atomically: true, encoding: .utf8)

            return targetURL
        }

        installTask = task

        do {
            let result = try await task.value
            installTask = nil
            return result
        } catch {
            installTask = nil
            throw error
        }
    }

    private func installedReleaseTag(for targetURL: URL) -> String? {
        try? String(contentsOf: versionMarkerURL(for: targetURL), encoding: .utf8)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private func versionMarkerURL(for targetURL: URL) -> URL {
        targetURL.deletingLastPathComponent().appendingPathComponent(".ytdlp-release")
    }
}

actor FFmpegInstaller {
    private let fileManager = FileManager.default
    private var installTask: Task<URL, Error>?

    func ensureInstalled(
        targetURL: URL,
        downloadURL: URL,
        expectedSHA256: String,
        releaseTag: String,
        force: Bool = false
    ) async throws -> URL {
        if !force,
           fileManager.isExecutableFile(atPath: targetURL.path(percentEncoded: false)),
           installedReleaseTag(for: targetURL) == releaseTag
        {
            return targetURL
        }

        if let installTask {
            return try await installTask.value
        }

        let task = Task<URL, Error> {
            try BinaryDownloadVerification.validateTrustedHTTPSURL(downloadURL)

            let parentDirectory = targetURL.deletingLastPathComponent()
            try self.fileManager.createDirectory(at: parentDirectory, withIntermediateDirectories: true)

            let (temporaryURL, response) = try await URLSession.shared.download(from: downloadURL)
            defer { try? self.fileManager.removeItem(at: temporaryURL) }

            if let httpResponse = response as? HTTPURLResponse,
               !(200..<300).contains(httpResponse.statusCode) {
                throw YTDLPServiceError.installFailed("Unexpected HTTP status \(httpResponse.statusCode) downloading ffmpeg.")
            }

            let actualDigest = try BinaryDownloadVerification.sha256Hex(ofFileAt: temporaryURL)
            guard actualDigest == expectedSHA256.lowercased() else {
                throw YTDLPServiceError.installFailed("Checksum verification failed for ffmpeg.")
            }

            if self.fileManager.fileExists(atPath: targetURL.path(percentEncoded: false)) {
                try self.fileManager.removeItem(at: targetURL)
            }

            try self.fileManager.moveItem(at: temporaryURL, to: targetURL)
            let path = targetURL.path(percentEncoded: false)
            try self.fileManager.setAttributes(
                [.posixPermissions: NSNumber(value: Int16(0o755))],
                ofItemAtPath: path
            )

            try releaseTag.write(
                to: self.versionMarkerURL(for: targetURL),
                atomically: true,
                encoding: .utf8
            )

            return targetURL
        }

        installTask = task

        do {
            let result = try await task.value
            installTask = nil
            return result
        } catch {
            installTask = nil
            throw error
        }
    }

    private func installedReleaseTag(for targetURL: URL) -> String? {
        try? String(contentsOf: versionMarkerURL(for: targetURL), encoding: .utf8)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private func versionMarkerURL(for targetURL: URL) -> URL {
        targetURL.deletingLastPathComponent().appendingPathComponent(".ffmpeg-release")
    }
}

nonisolated final class YTDLPRunningTask: @unchecked Sendable {
    let process: Process

    private let stdoutPipe: Pipe
    private let stderrPipe: Pipe
    private let stdoutAccumulator: LineAccumulator
    private let stderrAccumulator: LineAccumulator

    fileprivate init(
        process: Process,
        stdoutPipe: Pipe,
        stderrPipe: Pipe,
        stdoutAccumulator: LineAccumulator,
        stderrAccumulator: LineAccumulator
    ) {
        self.process = process
        self.stdoutPipe = stdoutPipe
        self.stderrPipe = stderrPipe
        self.stdoutAccumulator = stdoutAccumulator
        self.stderrAccumulator = stderrAccumulator
    }

    fileprivate func finishIO() {
        stdoutPipe.fileHandleForReading.readabilityHandler = nil
        stderrPipe.fileHandleForReading.readabilityHandler = nil
        stdoutAccumulator.finish()
        stderrAccumulator.finish()
    }
}

final class YTDLPService {
    private static let ytDLPReleaseTag = "2026.12.06"
    private static let releaseBinaryURL = URL(string: "https://github.com/yt-dlp/yt-dlp/releases/download/\(ytDLPReleaseTag)/yt-dlp_macos")!
    private static let releaseChecksumURL = URL(string: "https://github.com/yt-dlp/yt-dlp/releases/download/\(ytDLPReleaseTag)/SHA2-256SUMS")!
    private static let ytDLPReleaseSHA256 = "4cc85940e10e5d7f8705d1461dba87fda6d9f703fc3ea3de978349c4492c1417"
    private static let ffmpegReleaseTag = "b6.1.1"
    private static let ffmpegDownloadBaseURL = URL(
        string: "https://github.com/eugeneware/ffmpeg-static/releases/download/\(ffmpegReleaseTag)/"
    )!
    private static let ffmpegArm64SHA256 = "a90e3db6a3fd35f6074b013f948b1aa45b31c6375489d39e572bea3f18336584"
    private static let ffmpegX64SHA256 = "ebdddc936f61e14049a2d4b549a412b8a40deeff6540e58a9f2a2da9e6b18894"
    private static let supportedHosts = [
        "youtube.com",
        "youtu.be",
        "m.youtube.com",
        "x.com",
        "twitter.com",
        "instagram.com",
        "reddit.com",
        "redd.it",
        "v.redd.it",
        "tiktok.com",
        "threads.net",
        "facebook.com",
        "fb.watch",
        "vimeo.com",
        "twitch.tv",
        "soundcloud.com"
    ]

    private static let directLatestBinaryURL = URL(string: "https://github.com/yt-dlp/yt-dlp/releases/latest/download/yt-dlp_macos")!
    private static let directLatestChecksumURL = URL(string: "https://github.com/yt-dlp/yt-dlp/releases/latest/download/SHA2-256SUMS")!

    private static var bundledYTDLPCandidates: [String] {
        var candidates: [String] = []

        if let auxPath = Bundle.main.path(forAuxiliaryExecutable: "yt-dlp"), !auxPath.isEmpty {
            candidates.append(auxPath)
        }

        if let resourceURL = Bundle.main.resourceURL {
            candidates.append(resourceURL.appendingPathComponent("yt-dlp").path(percentEncoded: false))
            candidates.append(resourceURL.appendingPathComponent("yt-dlp_macos").path(percentEncoded: false))
        }

        return candidates
    }

    private static var commonBinaryPaths: [String] {
        [
            optionalManagedBinaryURL?.path(percentEncoded: false),
            "/opt/homebrew/bin/yt-dlp",
            "/usr/local/bin/yt-dlp",
            "/usr/bin/yt-dlp"
        ].compactMap { $0 } + bundledYTDLPCandidates
    }

    private static var commonFFmpegPaths: [String] {
        bundledFFmpegCandidates + [
            optionalManagedFFmpegURL?.path(percentEncoded: false),
            "/opt/homebrew/bin/ffmpeg",
            "/usr/local/bin/ffmpeg",
            "/usr/bin/ffmpeg"
        ].compactMap { $0 }
    }

    private static let installer = YTDLPInstaller()
    private static let ffmpegInstaller = FFmpegInstaller()

    private struct LatestRelease: Decodable {
        let tagName: String
        let assets: [Asset]

        struct Asset: Decodable {
            let name: String
            let browserDownloadURL: URL

            enum CodingKeys: String, CodingKey {
                case name
                case browserDownloadURL = "browser_download_url"
            }
        }

        enum CodingKeys: String, CodingKey {
            case tagName = "tag_name"
            case assets
        }
    }

    private static var optionalManagedBinaryURL: URL? {
        guard let supportURL = try? FileManager.default.url(
            for: .applicationSupportDirectory,
            in: .userDomainMask,
            appropriateFor: nil,
            create: true
        ) else {
            return nil
        }

        return supportURL
            .appendingPathComponent("NewNet/Tools", isDirectory: true)
            .appendingPathComponent("yt-dlp")
    }

    private static func requireManagedBinaryURL() throws -> URL {
        guard let url = optionalManagedBinaryURL else {
            throw YTDLPServiceError.installFailed("Application Support directory is unavailable for yt-dlp.")
        }
        return url
    }

    private static var optionalManagedFFmpegURL: URL? {
        guard let supportURL = try? FileManager.default.url(
            for: .applicationSupportDirectory,
            in: .userDomainMask,
            appropriateFor: nil,
            create: true
        ) else {
            return nil
        }

        return supportURL
            .appendingPathComponent("NewNet/Tools", isDirectory: true)
            .appendingPathComponent("ffmpeg")
    }

    private static func requireManagedFFmpegURL() throws -> URL {
        guard let url = optionalManagedFFmpegURL else {
            throw YTDLPServiceError.installFailed("Application Support directory is unavailable for ffmpeg.")
        }
        return url
    }

    private static var bundledFFmpegCandidates: [String] {
        var candidates: [String] = []

        if let auxPath = Bundle.main.path(forAuxiliaryExecutable: "ffmpeg"), !auxPath.isEmpty {
            candidates.append(auxPath)
        }

        if let resourceURL = Bundle.main.resourceURL {
            let preferredName = prefersIntelFFmpeg ? "ffmpeg-x64" : "ffmpeg-arm64"
            let fallbackName = prefersIntelFFmpeg ? "ffmpeg-arm64" : "ffmpeg-x64"
            candidates.append(resourceURL.appendingPathComponent(preferredName).path(percentEncoded: false))
            candidates.append(resourceURL.appendingPathComponent(fallbackName).path(percentEncoded: false))
            candidates.append(resourceURL.appendingPathComponent("ffmpeg").path(percentEncoded: false))
        }

        return candidates
    }
    private static var prefersIntelFFmpeg: Bool {
        if ProcessInfo.processInfo.isTranslated {
            return true
        }
#if arch(arm64)
        return false
#else
        return true
#endif
    }

    private static var ffmpegDownloadInfo: (url: URL, sha256: String) {
        if prefersIntelFFmpeg {
            return (ffmpegDownloadBaseURL.appendingPathComponent("ffmpeg-darwin-x64"), ffmpegX64SHA256)
        }
        return (ffmpegDownloadBaseURL.appendingPathComponent("ffmpeg-darwin-arm64"), ffmpegArm64SHA256)
    }

    func canHandle(_ url: URL) -> Bool {
        guard let host = url.host?.lowercased() else { return false }
        return Self.supportedHosts.contains { host == $0 || host.hasSuffix(".\($0)") }
    }

    func resolvedBinaryURL(settings: AppSettings) -> URL? {
        let candidatePaths = [settings.ytDLPPath.trimmingCharacters(in: .whitespacesAndNewlines)] + Self.commonBinaryPaths

        for path in candidatePaths where !path.isEmpty {
            if FileManager.default.isExecutableFile(atPath: path) {
                return URL(fileURLWithPath: path)
            }
        }

        return nil
    }

    func ensureInstalled(settings: AppSettings) async throws -> URL {
        let customPath = settings.ytDLPPath.trimmingCharacters(in: .whitespacesAndNewlines)
        if !customPath.isEmpty, FileManager.default.isExecutableFile(atPath: customPath) {
            return URL(fileURLWithPath: customPath)
        }

        if let installedURL = resolvedBinaryURL(settings: settings) {
            return installedURL
        }

        // Auto-bootstrap yt-dlp on first launch/use if missing on the system
        return try await updateManagedBinary(force: false)
    }

    func isInstalled(settings: AppSettings) -> Bool {
        resolvedBinaryURL(settings: settings) != nil
    }

    func install(settings: AppSettings) async throws -> URL {
        if let binaryURL = resolvedBinaryURL(settings: settings) {
            return binaryURL
        }

        return try await updateManagedBinary(force: false)
    }

    func update(settings: AppSettings) async throws -> URL {
        _ = settings
        return try await updateManagedBinary(force: true)
    }

    static func preflightOrBootstrap(settings: AppSettings) async {
        let service = YTDLPService()
        if service.resolvedBinaryURL(settings: settings) == nil {
            _ = try? await service.ensureInstalled(settings: settings)
        }
    }

    func installedVersion(settings: AppSettings) async -> String? {
        guard let binaryURL = resolvedBinaryURL(settings: settings) else { return nil }

        if let managedURL = Self.optionalManagedBinaryURL,
           binaryURL.standardizedFileURL == managedURL.standardizedFileURL {
            let markerURL = managedURL.deletingLastPathComponent().appendingPathComponent(".ytdlp-release")
            if let marker = try? String(contentsOf: markerURL, encoding: .utf8) {
                let trimmed = marker.trimmingCharacters(in: .whitespacesAndNewlines)
                if !trimmed.isEmpty, trimmed != "latest" { return trimmed }
            }
        }

        return await Self.executableVersion(at: binaryURL)
    }

    func latestVersion() async throws -> String {
        if let release = try? await latestRelease() {
            let version = release.tagName.trimmingCharacters(in: .whitespacesAndNewlines)
            if !version.isEmpty { return version }
        }
        return "latest"
    }

    @concurrent
    nonisolated private static func executableVersion(at url: URL) async -> String? {
        let process = Process()
        let output = Pipe()
        process.executableURL = url
        process.arguments = ["--version"]
        process.standardOutput = output
        process.standardError = Pipe()

        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                let outputTask = Task.detached(priority: .utility) {
                    output.fileHandleForReading.readDataToEndOfFile()
                }
                process.terminationHandler = { proc in
                    Task.detached(priority: .utility) {
                        let data = await outputTask.value
                        guard proc.terminationStatus == 0 else {
                            continuation.resume(returning: nil)
                            return
                        }
                        let version = String(data: data, encoding: .utf8)?
                            .trimmingCharacters(in: .whitespacesAndNewlines)
                        continuation.resume(returning: version?.isEmpty == false ? version : nil)
                    }
                }
                do {
                    try process.run()
                } catch {
                    outputTask.cancel()
                    continuation.resume(returning: nil)
                }
            }
        } onCancel: {
            if process.isRunning {
                process.terminate()
            }
        }
    }

    private func updateManagedBinary(force: Bool = false) async throws -> URL {
        let targetURL = try Self.requireManagedBinaryURL()

        // Attempt 1: Fetch latest release metadata from GitHub API
        if let release = try? await latestRelease() {
            let downloadURL = release.assets.first(where: { $0.name == "yt-dlp_macos" })?.browserDownloadURL
                ?? Self.directLatestBinaryURL
            let checksumURL = release.assets.first(where: { $0.name == "SHA2-256SUMS" })?.browserDownloadURL
                ?? Self.directLatestChecksumURL
            let releaseTag = release.tagName.isEmpty ? Self.ytDLPReleaseTag : release.tagName
            if let installed = try? await Self.installer.ensureInstalled(
                targetURL: targetURL,
                downloadURL: downloadURL,
                checksumURL: checksumURL,
                pinnedSHA256: nil,
                releaseTag: releaseTag,
                force: force
            ) {
                return installed
            }
        }

        // Attempt 2: Direct release download URL (avoids GitHub API rate limiting)
        if let installed = try? await Self.installer.ensureInstalled(
            targetURL: targetURL,
            downloadURL: Self.directLatestBinaryURL,
            checksumURL: Self.directLatestChecksumURL,
            pinnedSHA256: nil,
            releaseTag: "latest",
            force: force
        ) {
            return installed
        }

        // Attempt 3: Pinned fallback release URL
        do {
            return try await Self.installer.ensureInstalled(
                targetURL: targetURL,
                downloadURL: Self.releaseBinaryURL,
                checksumURL: Self.releaseChecksumURL,
                pinnedSHA256: Self.ytDLPReleaseSHA256,
                releaseTag: Self.ytDLPReleaseTag,
                force: force
            )
        } catch {
            throw YTDLPServiceError.installFailed(
                "NewNet could not download or verify yt-dlp. Check your internet connection and try again."
            )
        }
    }

    private func latestRelease() async throws -> LatestRelease {
        var request = URLRequest(url: URL(string: "https://api.github.com/repos/yt-dlp/yt-dlp/releases/latest")!)
        request.setValue("NewNet", forHTTPHeaderField: "User-Agent")
        let (data, response) = try await URLSession.shared.data(for: request)
        guard let httpResponse = response as? HTTPURLResponse, (200..<300).contains(httpResponse.statusCode) else {
            throw URLError(.badServerResponse)
        }
        return try JSONDecoder().decode(LatestRelease.self, from: data)
    }

    func ensureFFmpegInstalled() async throws -> URL {
        if let binaryURL = resolvedExternalOrBundledFFmpegURL() {
            return binaryURL
        }

        do {
            let targetURL = try Self.requireManagedFFmpegURL()
            let downloadInfo = Self.ffmpegDownloadInfo
            return try await Self.ffmpegInstaller.ensureInstalled(
                targetURL: targetURL,
                downloadURL: downloadInfo.url,
                expectedSHA256: downloadInfo.sha256,
                releaseTag: Self.ffmpegReleaseTag
            )
        } catch {
            throw YTDLPServiceError.installFailed(
                "NewNet could not automatically install and verify ffmpeg. Check your connection and try again."
            )
        }
    }

    func resolvedFFmpegURL() -> URL? {
        for path in Self.commonFFmpegPaths where !path.isEmpty {
            if FileManager.default.isExecutableFile(atPath: path) {
                return URL(fileURLWithPath: path)
            }
        }

        return nil
    }

    private func resolvedExternalOrBundledFFmpegURL() -> URL? {
        let managedPath = Self.optionalManagedFFmpegURL?.path(percentEncoded: false)
        for path in Self.commonFFmpegPaths where !path.isEmpty && path != managedPath {
            if FileManager.default.isExecutableFile(atPath: path) {
                return URL(fileURLWithPath: path)
            }
        }

        return nil
    }

    func discoveredBinaryDescription(settings: AppSettings) -> String {
        if let binaryURL = resolvedBinaryURL(settings: settings) {
            return binaryURL.path(percentEncoded: false)
        }

        return "Not installed — use the download prompt"
    }

    func requiresFFmpeg(for item: DownloadItem) -> Bool {
        if item.contentPreference == .audio || item.contentPreference == .gif {
            return true
        }
        guard let configuration = item.ytDLPConfiguration else { return false }
        if configuration.contentPreference == .gif || configuration.contentPreference == .audio {
            return true
        }
        if configuration.formatExpression.contains("+") {
            return true
        }
        if configuration.extractAudio {
            return true
        }
        if configuration.clipStart != nil || configuration.clipEnd != nil {
            return true
        }
        if let mergeOutputFormat = configuration.mergeOutputFormat, !mergeOutputFormat.isEmpty {
            return true
        }
        return false
    }


    static func isReddit(url: URL) -> Bool {
        guard let host = url.host?.lowercased() else { return false }
        return host.contains("reddit.com") || host.contains("redd.it")
    }

    private struct ResolvedRedditMedia: Sendable {
        let streamURL: URL
        let title: String?
    }

    private func resolveCanonicalRedditURL(from url: URL) async -> URL {
        guard url.path.contains("/s/") else { return url }
        var request = URLRequest(url: url)
        request.httpMethod = "HEAD"
        request.setValue("Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/131.0.0.0 Safari/537.36", forHTTPHeaderField: "User-Agent")
        do {
            let (_, response) = try await URLSession.shared.data(for: request)
            if let httpResponse = response as? HTTPURLResponse, let finalURL = httpResponse.url, finalURL.path.contains("/comments/") {
                return finalURL
            }
        } catch {}
        return url
    }

    private func resolveRedditMedia(from redditURL: URL) async -> ResolvedRedditMedia? {
        let canonicalURL = await resolveCanonicalRedditURL(from: redditURL)
        let canonicalString = canonicalURL.absoluteString
        guard let encoded = canonicalString.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed),
              let infoURL = URL(string: "https://rapidsave.com/info?url=\(encoded)") else {
            return nil
        }

        var request = URLRequest(url: infoURL)
        request.setValue("Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/131.0.0.0 Safari/537.36", forHTTPHeaderField: "User-Agent")
        request.timeoutInterval = 10

        do {
            let (data, response) = try await URLSession.shared.data(for: request)
            guard (response as? HTTPURLResponse)?.statusCode == 200,
                  let html = String(data: data, encoding: .utf8) else {
                return nil
            }

            guard let regex = try? NSRegularExpression(pattern: #"https://v\.redd\.it/([a-zA-Z0-9]+)"#) else {
                return nil
            }
            let nsString = html as NSString
            let matches = regex.matches(in: html, range: NSRange(location: 0, length: nsString.length))
            if let firstMatch = matches.first, firstMatch.numberOfRanges > 1 {
                let videoId = nsString.substring(with: firstMatch.range(at: 1))
                if let streamURL = URL(string: "https://v.redd.it/\(videoId)/HLSPlaylist.m3u8") {
                    var title: String? = nil
                    if let permalinkRegex = try? NSRegularExpression(pattern: #"permalink=https://reddit\.com/r/[^/]+/comments/[^/]+/([^/&]+)"#) {
                        let pMatches = permalinkRegex.matches(in: html, range: NSRange(location: 0, length: nsString.length))
                        if let pMatch = pMatches.first, pMatch.numberOfRanges > 1 {
                            let slug = nsString.substring(with: pMatch.range(at: 1))
                            title = slug.replacingOccurrences(of: "_", with: " ")
                                .replacingOccurrences(of: "-", with: " ")
                                .capitalized
                        }
                    }
                    return ResolvedRedditMedia(streamURL: streamURL, title: title)
                }
            }
        } catch {
            print("Reddit resolution error:", error)
        }
        return nil
    }

    func inspectMedia(
        url: URL,
        settings: AppSettings,
        preferredContent: DownloadContentPreference
    ) async throws -> YTDLPMediaInfo {
        _ = preferredContent
        let binaryURL = try await ensureInstalled(settings: settings)
        let cookieConfig = CookieConfiguration(settings: settings)
        
        var effectiveURL = url
        var titleOverride: String? = nil

        let output: Data
        do {
            output = try await runInspection(binaryURL: binaryURL, url: effectiveURL, cookieConfig: cookieConfig)
        } catch {
            let errStr = error.localizedDescription
            let isRedditIssue = Self.isReddit(url: url) || errStr.localizedCaseInsensitiveContains("Reddit") || errStr.localizedCaseInsensitiveContains("authentication is required")
            
            if isRedditIssue, let resolved = await resolveRedditMedia(from: url) {
                effectiveURL = resolved.streamURL
                titleOverride = resolved.title
                output = try await runInspection(binaryURL: binaryURL, url: effectiveURL, cookieConfig: cookieConfig)
            } else if isRedditIssue {
                throw YTDLPServiceError.inspectionFailed(
                    "Reddit requires browser verification for this link. Please check that this Reddit post has media or try opening it in your browser."
                )
            } else {
                throw error
            }
        }

        let jsonData = extractJSONObject(from: output)
        let decoder = JSONDecoder()

        let response: YTDLPInspectionResponse
        do {
            response = try decoder.decode(YTDLPInspectionResponse.self, from: jsonData)
        } catch {
            print("yt-dlp inspection decode failure:", error)
            throw YTDLPServiceError.inspectionFailed(
                "NewNet could not read the available formats for this link."
            )
        }

        let videoOptions = buildVideoOptions(from: response.formats)
        let audioOptions = buildAudioOptions(from: response.formats)

        guard !videoOptions.isEmpty || !audioOptions.isEmpty else {
            throw YTDLPServiceError.inspectionFailed("No downloadable formats were found for this link.")
        }

        let thumbnailURL = response.thumbnails?
            .compactMap(\.url)
            .compactMap(URL.init(string:))
            .last ?? response.thumbnail.flatMap(URL.init(string:))

        let rawTitle = response.title?.trimmingCharacters(in: .whitespacesAndNewlines)
        let effectiveTitle: String = {
            if let titleOverride, !titleOverride.isEmpty {
                return titleOverride
            }
            if let rawTitle, !rawTitle.isEmpty, rawTitle != "HLSPlaylist" {
                let cleaned = rawTitle.replacingOccurrences(of: #"https?://\S+"#, with: "", options: .regularExpression)
                    .trimmingCharacters(in: .whitespacesAndNewlines.union(CharacterSet(charactersIn: "-–—:•| ")))
                if !cleaned.isEmpty {
                    return cleaned
                }
                if let uploader = response.uploader?.trimmingCharacters(in: .whitespacesAndNewlines), !uploader.isEmpty {
                    return uploader
                }
                return rawTitle
            }
            return url.host?.replacingOccurrences(of: "www.", with: "") ?? "Reddit Video"
        }()

        return YTDLPMediaInfo(
            sourceURL: effectiveURL,
            title: effectiveTitle,
            uploader: response.uploader,
            extractor: response.extractorKey ?? response.extractor ?? (Self.isReddit(url: url) ? "Reddit" : nil),
            duration: response.duration,
            thumbnailURL: thumbnailURL,
            videoOptions: videoOptions,
            audioOptions: audioOptions
        )
    }

    func startDownload(
        item: DownloadItem,
        settings: AppSettings,
        onEvent: @escaping @Sendable (YTDLPEvent) -> Void
    ) throws -> YTDLPRunningTask {
        guard let binaryURL = resolvedBinaryURL(settings: settings) else {
            throw YTDLPServiceError.binaryNotFound
        }

        if item.ytDLPConfiguration != nil,
           requiresFFmpeg(for: item),
           resolvedFFmpegURL() == nil
        {
            throw YTDLPServiceError.installFailed(
                "NewNet could not prepare ffmpeg. Check your connection and try again."
            )
        }

        let process = Process()
        process.executableURL = binaryURL
        process.arguments = arguments(for: item, settings: settings)
        process.environment = {
            var environment = ProcessInfo.processInfo.environment
            environment["PYTHONIOENCODING"] = "utf-8"

            let ffmpegDirectories = Self.commonFFmpegPaths
                .filter { !$0.isEmpty }
                .map { URL(fileURLWithPath: $0).deletingLastPathComponent().path(percentEncoded: false) }

            let existingPath = environment["PATH"] ?? ""
            var mergedPathEntries: [String] = []
            for entry in ffmpegDirectories + existingPath.split(separator: ":").map(String.init) {
                if !mergedPathEntries.contains(entry) {
                    mergedPathEntries.append(entry)
                }
            }
            environment["PATH"] = mergedPathEntries.joined(separator: ":")
            return environment
        }()

        let stdoutPipe = Pipe()
        let stderrPipe = Pipe()
        process.standardOutput = stdoutPipe
        process.standardError = stderrPipe

        let stdoutAccumulator = LineAccumulator { line in
            Self.handleStandardOutput(line, onEvent: onEvent)
        }

        let progressAccumulator = LineAccumulator(trackSignificantLine: false) { line in
            if line.contains("PROGRESS:") || line.contains("[download]") || line.contains("size=") || line.contains("[ffmpeg]") {
                Self.handleStandardOutput(line, onEvent: onEvent)
            }
        }
        let stderrAccumulator = LineAccumulator()
        let cookieConfig = CookieConfiguration(settings: settings)

        let runningTask = YTDLPRunningTask(
            process: process,
            stdoutPipe: stdoutPipe,
            stderrPipe: stderrPipe,
            stdoutAccumulator: stdoutAccumulator,
            stderrAccumulator: stderrAccumulator
        )

        stdoutPipe.fileHandleForReading.readabilityHandler = { handle in
            let data = handle.availableData
            if data.isEmpty {
                stdoutAccumulator.finish()
                return
            }

            stdoutAccumulator.append(data)
        }

        stderrPipe.fileHandleForReading.readabilityHandler = { handle in
            let data = handle.availableData
            if data.isEmpty {
                stderrAccumulator.finish()
                progressAccumulator.finish()
                return
            }

            stderrAccumulator.append(data)
            progressAccumulator.append(data)
        }

        process.terminationHandler = { process in
            runningTask.finishIO()
            progressAccumulator.finish()
            let rawMessage = stderrAccumulator.lastSignificantLine
            let humanizedMessage = rawMessage.map { YTDLPHumanError.humanize($0, cookieConfig: cookieConfig) }
            onEvent(.terminated(exitCode: process.terminationStatus, message: humanizedMessage))
        }

        try process.run()
        return runningTask
    }

    func arguments(for item: DownloadItem, settings: AppSettings) -> [String] {
        let downloadsDirectory = FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask).first!
        let outputTemplate: String
        let rawCustomName = item.fileName
            .replacingOccurrences(of: "\\", with: "/")
        let lastComponent = URL(fileURLWithPath: rawCustomName).lastPathComponent
        let customName = String(lastComponent.unicodeScalars.filter { !CharacterSet.controlCharacters.contains($0) })
            .trimmingCharacters(in: .whitespacesAndNewlines)
        var baseName = (customName == "." || customName == "..") ? "" : customName
        for ext in ["mp4", "m4a", "m4r", "mp3", "gif", "webm", "mov", "mkv", "aac", "wav", "flac"] {
            if baseName.lowercased().hasSuffix(".\(ext)") {
                baseName = String(baseName.dropLast(ext.count + 1))
                break
            }
        }

        if !baseName.isEmpty, baseName != "HLSPlaylist", !baseName.hasPrefix("HLSPlaylist.") {
            outputTemplate = "\(baseName).%(ext)s"
        } else {
            outputTemplate = "%(title).170B.%(ext)s"
        }

        var arguments = [
            "--newline",
            "--progress",
            "--continue",
            "--no-playlist",
            "--paths",
            downloadsDirectory.path(percentEncoded: false),
            "--output",
            outputTemplate,
            "--print",
            "before_dl:TITLE:%(title)s",
            "--print",
            "after_move:FILE:%(filepath)s",
            "--progress-template",
            "download:PROGRESS:%(progress.downloaded_bytes)s|%(progress.downloaded_bytes_estimate)s|%(progress.total_bytes)s|%(progress.total_bytes_estimate)s|%(progress._percent_str)s|%(progress._downloaded_bytes_str)s|%(progress._total_bytes_str)s",
            "--progress-template",
            "frag_download:PROGRESS:%(progress.downloaded_bytes)s|%(progress.downloaded_bytes_estimate)s|%(progress.total_bytes)s|%(progress.total_bytes_estimate)s|%(progress._percent_str)s|%(progress._downloaded_bytes_str)s|%(progress._total_bytes_str)s",
            "--concurrent-fragments",
            "\(max(settings.maxSegments, 1))"
        ]

        if let ffmpegURL = resolvedFFmpegURL() {
            arguments += ["--ffmpeg-location", ffmpegURL.path(percentEncoded: false)]
        }

        if settings.speedLimitKBps > 0 {
            arguments += ["--limit-rate", "\(settings.speedLimitKBps)K"]
        }

        if let configuration = item.ytDLPConfiguration {
            arguments += ["-f", configuration.formatExpression]

            if let clipStart = configuration.clipStart, let clipEnd = configuration.clipEnd {
                let start = max(0, clipStart)
                let end = max(start + 0.5, clipEnd)
                let startStr = start.truncatingRemainder(dividingBy: 1) == 0 ? "\(Int(start))" : "\(start)"
                let endStr = end.truncatingRemainder(dividingBy: 1) == 0 ? "\(Int(end))" : "\(end)"
                arguments += ["--download-sections", "*\(startStr)-\(endStr)"]
            }

            if configuration.contentPreference == .gif {
                arguments += ["--recode-video", "gif"]
                arguments += ["--postprocessor-args", "VideoConvertor+ffmpeg_o:-an"]
            }

            if configuration.extractAudio {
                arguments.append("--extract-audio")
                if configuration.audioFormat == "m4r" {
                    arguments += [
                        "--audio-format", "m4a",
                        "--audio-quality", "0",
                        "--postprocessor-args", "ExtractAudio:-b:a 256k"
                    ]
                } else {
                    if let audioFormat = configuration.audioFormat, !audioFormat.isEmpty {
                        arguments += ["--audio-format", audioFormat]
                    }
                    arguments += ["--audio-quality", "0"]
                }
            }

            if configuration.contentPreference != .gif,
               let mergeOutputFormat = configuration.mergeOutputFormat,
               !mergeOutputFormat.isEmpty {
                arguments += ["--merge-output-format", mergeOutputFormat]
            }
        } else {
            switch item.contentPreference {
            case .auto:
                arguments += ["-f", "bestvideo*+bestaudio/best"]
            case .video:
                arguments += ["-f", "bestvideo*+bestaudio/best"]
            case .audio:
                arguments += [
                    "-f", "bestaudio/best",
                    "--extract-audio",
                    "--audio-format", "mp3",
                    "--audio-quality", "0"
                ]
            case .gif:
                arguments += ["-f", "bestvideo*+bestaudio/best", "--recode-video", "gif"]
            }
        }

        if let cookieArgs = Self.cookieArguments(settings: settings) {
            arguments += cookieArgs
        }

        arguments.append(item.sourceURL.absoluteString)
        return arguments
    }

    @MainActor
    static func cookieArguments(settings: AppSettings) -> [String]? {
        CookieConfiguration(settings: settings).arguments
    }

    private func runInspection(binaryURL: URL, url: URL, cookieConfig: CookieConfiguration) async throws -> Data {
        try await Self.executeInspection(binaryURL: binaryURL, url: url, cookieConfig: cookieConfig)
    }

    @concurrent
    nonisolated private static func executeInspection(
        binaryURL: URL,
        url: URL,
        cookieConfig: CookieConfiguration
    ) async throws -> Data {
        let process = Process()
        process.executableURL = binaryURL

        var inspectionArgs = [
            "--dump-single-json",
            "--no-playlist",
            "--no-warnings",
            "--skip-download"
        ]
        if let cookieArgs = cookieConfig.arguments {
            inspectionArgs += cookieArgs
        }
        inspectionArgs.append("--")
        inspectionArgs.append(url.absoluteString)
        process.arguments = inspectionArgs

        process.environment = {
            var environment = ProcessInfo.processInfo.environment
            environment["PYTHONIOENCODING"] = "utf-8"
            return environment
        }()

        let stdoutPipe = Pipe()
        let stderrPipe = Pipe()
        process.standardOutput = stdoutPipe
        process.standardError = stderrPipe

        let stdoutTask = Task.detached(priority: .utility) {
            stdoutPipe.fileHandleForReading.readDataToEndOfFile()
        }
        let stderrTask = Task.detached(priority: .utility) {
            stderrPipe.fileHandleForReading.readDataToEndOfFile()
        }

        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                process.terminationHandler = { proc in
                    Task.detached(priority: .utility) {
                        let stdoutData = await stdoutTask.value
                        let stderrData = await stderrTask.value

                        guard proc.terminationStatus == 0 else {
                            let rawMessage = String(data: stderrData, encoding: .utf8)?
                                .trimmingCharacters(in: .whitespacesAndNewlines)
                                .ifEmpty("NewNet could not inspect this link.")
                                ?? "NewNet could not inspect this link."
                            let humanized = YTDLPHumanError.humanize(rawMessage, cookieConfig: cookieConfig)
                            continuation.resume(throwing: YTDLPServiceError.inspectionFailed(humanized))
                            return
                        }

                        continuation.resume(returning: stdoutData)
                    }
                }

                do {
                    try process.run()
                } catch {
                    stdoutTask.cancel()
                    stderrTask.cancel()
                    continuation.resume(throwing: error)
                }
            }
        } onCancel: {
            if process.isRunning {
                process.terminate()
            }
        }
    }

    private func extractJSONObject(from data: Data) -> Data {
        guard
            let firstBrace = data.firstIndex(of: UInt8(ascii: "{")),
            let lastBrace = data.lastIndex(of: UInt8(ascii: "}")),
            firstBrace <= lastBrace
        else {
            return data
        }

        return data[firstBrace...lastBrace]
    }

    func buildVideoOptions(from formats: [YTDLPInspectionFormat]) -> [YTDLPDownloadOption] {
        let combinedFormats = formats
            .filter(\.hasVideo)
            .filter(\.hasAudio)
            .sorted(by: Self.isPreferredVideoFormat)

        let videoOnlyFormats = formats
            .filter(\.hasVideo)
            .filter { !$0.hasAudio }
            .sorted(by: Self.isPreferredVideoFormat)

        let audioOnlyFormats = formats
            .filter(\.hasAudio)
            .filter { !$0.hasVideo }
            .sorted(by: Self.isPreferredAudioFormat)

        var options: [YTDLPDownloadOption] = []
        var seenIDs: Set<String> = []
        var seenVisualKeys: Set<String> = []

        for format in combinedFormats {
            let key = Self.visualDeduplicationKey(for: format)
            if seenVisualKeys.insert(key).inserted {
                let option = makeCombinedVideoOption(from: format)
                if seenIDs.insert(option.id).inserted {
                    options.append(option)
                }
            }
        }

        for format in videoOnlyFormats {
            let key = Self.visualDeduplicationKey(for: format)
            guard !seenVisualKeys.contains(key) else { continue }
            guard let audio = bestCompatibleAudio(for: format, from: audioOnlyFormats) else { continue }
            seenVisualKeys.insert(key)
            let option = makeMuxedVideoOption(video: format, audio: audio)
            if seenIDs.insert(option.id).inserted {
                options.append(option)
            }
        }

        return options
    }

    func buildAudioOptions(from formats: [YTDLPInspectionFormat]) -> [YTDLPDownloadOption] {
        let preferredFormat = formats
            .filter(\.hasAudio)
            .filter { !$0.hasVideo }
            .sorted(by: Self.isPreferredAudioFormat)
            .first ?? formats
            .filter(\.hasAudio)
            .sorted(by: Self.isPreferredAudioFormat)
            .first

        let formatExpression = preferredFormat?.formatId ?? "bestaudio/best"
        let estimatedBytes = preferredFormat?.fileSize

        let fullOption = YTDLPDownloadOption(
            id: "audio-mp3-high",
            label: "MP3 Audio High",
            detail: "",
            estimatedBytes: estimatedBytes,
            configuration: YTDLPDownloadConfiguration(
                formatExpression: formatExpression,
                displayName: "MP3 Audio High",
                detailText: "High quality MP3 audio",
                contentPreference: .audio,
                extractAudio: true,
                audioFormat: "mp3",
                mergeOutputFormat: nil,
                clipStart: nil,
                clipEnd: nil
            )
        )

        let m4rRingtoneOption = YTDLPDownloadOption(
            id: "audio-ringtone-m4r-29s",
            label: "iPhone Ringtone (M4R)",
            detail: "",
            estimatedBytes: nil,
            configuration: YTDLPDownloadConfiguration(
                formatExpression: formatExpression,
                displayName: "iPhone Ringtone (M4R)",
                detailText: "Native Apple 256k AAC (trimmed to 29 seconds)",
                contentPreference: .audio,
                extractAudio: true,
                audioFormat: "m4r",
                mergeOutputFormat: nil,
                clipStart: 0,
                clipEnd: 29
            )
        )

        let mp3RingtoneOption = YTDLPDownloadOption(
            id: "audio-ringtone-29s",
            label: "MP3 Ringtone",
            detail: "",
            estimatedBytes: nil,
            configuration: YTDLPDownloadConfiguration(
                formatExpression: formatExpression,
                displayName: "MP3 Ringtone",
                detailText: "High quality MP3 (trimmed to 29 seconds)",
                contentPreference: .audio,
                extractAudio: true,
                audioFormat: "mp3",
                mergeOutputFormat: nil,
                clipStart: 0,
                clipEnd: 29
            )
        )

        return [fullOption, m4rRingtoneOption, mp3RingtoneOption]
    }


    private func makeCombinedVideoOption(from format: YTDLPInspectionFormat) -> YTDLPDownloadOption {
        let size = format.fileSize
        let label = [Self.videoQualityLabel(for: format), format.ext?.uppercased()]
            .compactMap { $0 }
            .joined(separator: " • ")
        let detail = [
            format.formatNote?.nilIfNone,
            Self.codecSummary(for: format),
            size.map(ByteCountFormatter.compactFileSize)
        ]
        .compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }
        .filter { !$0.isEmpty }
        .joined(separator: "  ")

        return YTDLPDownloadOption(
            id: format.formatId,
            label: label.ifEmpty("Video"),
            detail: detail.ifEmpty("Combined video and audio"),
            estimatedBytes: size,
            configuration: YTDLPDownloadConfiguration(
                formatExpression: format.formatId,
                displayName: label.ifEmpty("Video"),
                detailText: detail.ifEmpty("Combined video and audio"),
                contentPreference: .video,
                extractAudio: false,
                audioFormat: nil,
                mergeOutputFormat: nil
            )
        )
    }

    private func makeMuxedVideoOption(video: YTDLPInspectionFormat, audio: YTDLPInspectionFormat) -> YTDLPDownloadOption {
        let combinedSize = video.fileSize.flatMap { videoSize in
            audio.fileSize.map { audioSize in videoSize + audioSize }
        } ?? video.fileSize ?? audio.fileSize

        let label = [
            Self.videoQualityLabel(for: video),
            "\(video.ext?.uppercased() ?? "video") + \(audio.ext?.uppercased() ?? "audio")"
        ]
        .joined(separator: " • ")

        let detail = [
            "Muxed on download",
            Self.codecSummary(for: video),
            audio.formatNote?.nilIfNone ?? Self.audioQualityLabel(for: audio),
            combinedSize.map(ByteCountFormatter.compactFileSize)
        ]
        .compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }
        .filter { !$0.isEmpty }
        .joined(separator: "  ")

        return YTDLPDownloadOption(
            id: "\(video.formatId)+\(audio.formatId)",
            label: label,
            detail: detail.ifEmpty("Video and audio merged during download"),
            estimatedBytes: combinedSize,
            configuration: YTDLPDownloadConfiguration(
                formatExpression: "\(video.formatId)+\(audio.formatId)",
                displayName: label,
                detailText: detail.ifEmpty("Video and audio merged during download"),
                contentPreference: .video,
                extractAudio: false,
                audioFormat: nil,
                mergeOutputFormat: Self.mergeOutputFormat(for: video, audio: audio)
            )
        )
    }



    private func bestCompatibleAudio(
        for video: YTDLPInspectionFormat,
        from audioFormats: [YTDLPInspectionFormat]
    ) -> YTDLPInspectionFormat? {
        let preferredExtensions = Self.preferredAudioExtensions(for: video.ext)

        return audioFormats.first(where: { preferredExtensions.contains($0.ext?.lowercased() ?? "") }) ?? audioFormats.first
    }

    nonisolated private static func preferredAudioExtensions(for videoExtension: String?) -> [String] {
        switch videoExtension?.lowercased() {
        case "mp4", "m4v", "mov":
            return ["m4a", "mp4", "aac"]
        case "webm":
            return ["webm", "weba", "opus", "ogg"]
        default:
            return []
        }
    }

    nonisolated private static func mergeOutputFormat(for video: YTDLPInspectionFormat, audio: YTDLPInspectionFormat) -> String? {
        let videoExt = video.ext?.lowercased()
        let audioExt = audio.ext?.lowercased()

        if ["mp4", "m4v", "mov"].contains(videoExt), ["m4a", "mp4", "aac"].contains(audioExt) {
            return "mp4"
        }

        if videoExt == "webm", ["webm", "weba", "opus", "ogg"].contains(audioExt) {
            return "webm"
        }

        return nil
    }

    nonisolated static func isPreferredVideoFormat(_ lhs: YTDLPInspectionFormat, _ rhs: YTDLPInspectionFormat) -> Bool {
        if lhs.height != rhs.height { return (lhs.height ?? 0) > (rhs.height ?? 0) }
        if lhs.fps != rhs.fps { return (lhs.fps ?? 0) > (rhs.fps ?? 0) }
        if lhs.dynamicRangePriority != rhs.dynamicRangePriority {
            return lhs.dynamicRangePriority > rhs.dynamicRangePriority
        }
        if lhs.protocolPriority != rhs.protocolPriority {
            return lhs.protocolPriority > rhs.protocolPriority
        }
        if lhs.videoCodecPriority != rhs.videoCodecPriority {
            return lhs.videoCodecPriority > rhs.videoCodecPriority
        }
        if lhs.tbr != rhs.tbr { return (lhs.tbr ?? 0) > (rhs.tbr ?? 0) }
        return (lhs.fileSize ?? 0) > (rhs.fileSize ?? 0)
    }

    nonisolated static func isPreferredAudioFormat(_ lhs: YTDLPInspectionFormat, _ rhs: YTDLPInspectionFormat) -> Bool {
        if lhs.protocolPriority != rhs.protocolPriority {
            return lhs.protocolPriority > rhs.protocolPriority
        }
        if lhs.audioBitrate != rhs.audioBitrate { return lhs.audioBitrate > rhs.audioBitrate }
        if lhs.audioCodecPriority != rhs.audioCodecPriority {
            return lhs.audioCodecPriority > rhs.audioCodecPriority
        }
        return (lhs.fileSize ?? 0) > (rhs.fileSize ?? 0)
    }

    nonisolated static func videoQualityLabel(for format: YTDLPInspectionFormat) -> String {
        if let height = format.height {
            if let fps = format.fps, fps >= 50 {
                return "\(height)p\(Int(fps.rounded()))"
            }

            return "\(height)p"
        }

        if let resolution = format.resolution?.nilIfNone {
            let parts = resolution.split(separator: "x")
            if parts.count == 2, let h = Int(parts[1]) {
                if let fps = format.fps, fps >= 50 {
                    return "\(h)p\(Int(fps.rounded()))"
                }
                return "\(h)p"
            }
            return resolution
        }

        return format.formatNote?.nilIfNone ?? "Video"
    }

    nonisolated static func visualDeduplicationKey(for format: YTDLPInspectionFormat) -> String {
        let quality = videoQualityLabel(for: format)
        let ext = format.ext?.lowercased() ?? "video"
        let dr = format.dynamicRangePriority
        return "\(quality)_\(ext)_\(dr)"
    }

    nonisolated private static func audioQualityLabel(for format: YTDLPInspectionFormat) -> String {
        if format.audioBitrate > 0 {
            return "\(Int(format.audioBitrate.rounded())) kbps"
        }

        return format.formatNote?.nilIfNone ?? "Audio"
    }

    nonisolated private static func codecSummary(for format: YTDLPInspectionFormat) -> String? {
        let parts = [
            format.vcodec?.nilIfNone,
            format.acodec?.nilIfNone
        ]
        .compactMap { $0 }
        .filter { !$0.isEmpty }

        guard !parts.isEmpty else { return nil }
        return parts.joined(separator: " + ")
    }

    nonisolated private static func audioCodecSummary(for format: YTDLPInspectionFormat) -> String? {
        format.acodec?.nilIfNone
    }

    nonisolated private static func handleStandardOutput(_ line: String, onEvent: @escaping @Sendable (YTDLPEvent) -> Void) {
        if line.hasPrefix("TITLE:") {
            let title = String(line.dropFirst("TITLE:".count)).trimmingCharacters(in: .whitespacesAndNewlines)
            guard !title.isEmpty else { return }
            onEvent(.title(title))
            return
        }

        if line.hasPrefix("FILE:") {
            let path = String(line.dropFirst("FILE:".count)).trimmingCharacters(in: .whitespacesAndNewlines)
            guard !path.isEmpty else { return }
            onEvent(.finalFile(URL(fileURLWithPath: path)))
            return
        }

        if let progressRange = line.range(of: "PROGRESS:") {
            let payload = String(line[progressRange.upperBound...])
            let components = payload.split(separator: "|", omittingEmptySubsequences: false).map(String.init)
            let downloadedBytes = parseByteValue(components[safe: 0]) ??
                parseByteValue(components[safe: 1]) ??
                parseFormattedByteValue(components[safe: 5])
            let explicitTotal = parseByteValue(components[safe: 2]) ??
                parseFormattedByteValue(components[safe: 6])
            let estimatedTotal = parseByteValue(components[safe: 3])
            let totalBytes = explicitTotal ?? estimatedTotal

            if let downloaded = downloadedBytes {
                onEvent(.progress(downloadedBytes: downloaded, totalBytes: totalBytes))
                return
            }

            guard let percent = parsePercentValue(components[safe: 4]),
                  let totalBytes,
                  totalBytes > 0
            else { return }

            let downloaded = Int64((Double(totalBytes) * percent / 100.0).rounded())
            onEvent(.progress(downloadedBytes: max(0, downloaded), totalBytes: totalBytes))
            return
        }

        if let fallback = parseLegacyProgressLine(line) {
            onEvent(.progress(downloadedBytes: fallback.downloadedBytes, totalBytes: fallback.totalBytes))
            return
        }

        if let ffmpegBytes = parseFFmpegProgressLine(line) {
            onEvent(.progress(downloadedBytes: ffmpegBytes, totalBytes: nil))
        }
    }
}

nonisolated private func parseFFmpegProgressLine(_ line: String) -> Int64? {
    let pattern = #"size=\s*([0-9]+(?:\.[0-9]+)?)\s*([a-zA-Z]+)"#
    if let match = firstRegexMatch(pattern: pattern, in: line) {
        return sizeToBytes(value: match.group(1), unit: match.group(2))
    }
    return nil
}

nonisolated private func parseLegacyProgressLine(_ line: String) -> (downloadedBytes: Int64, totalBytes: Int64?)? {
    guard line.contains("[download]") else { return nil }

    let percentPattern = #"([0-9]+(?:\.[0-9]+)?)%\s+of\s+~?\s*([0-9]+(?:\.[0-9]+)?)\s*([KMGTP]?i?B)"#
    if let match = firstRegexMatch(pattern: percentPattern, in: line) {
        let percent = match.group(1)
        let totalValue = match.group(2)
        let totalUnit = match.group(3)
        if let percentDouble = Double(percent),
           let totalBytes = sizeToBytes(value: totalValue, unit: totalUnit)
        {
            let downloaded = Int64((Double(totalBytes) * percentDouble / 100.0).rounded())
            return (downloadedBytes: max(0, downloaded), totalBytes: totalBytes)
        }
    }

    let ofPattern = #"([0-9]+(?:\.[0-9]+)?)\s*([KMGTP]?i?B)\s+of\s+~?\s*([0-9]+(?:\.[0-9]+)?)\s*([KMGTP]?i?B)"#
    if let match = firstRegexMatch(pattern: ofPattern, in: line) {
        let downloadedValue = match.group(1)
        let downloadedUnit = match.group(2)
        let totalValue = match.group(3)
        let totalUnit = match.group(4)
        if let downloadedBytes = sizeToBytes(value: downloadedValue, unit: downloadedUnit),
           let totalBytes = sizeToBytes(value: totalValue, unit: totalUnit)
        {
            return (downloadedBytes: downloadedBytes, totalBytes: totalBytes)
        }
    }

    let singlePattern = #"([0-9]+(?:\.[0-9]+)?)\s*([KMGTP]?i?B)"#
    if let match = firstRegexMatch(pattern: singlePattern, in: line) {
        let downloadedValue = match.group(1)
        let downloadedUnit = match.group(2)
        if let downloadedBytes = sizeToBytes(value: downloadedValue, unit: downloadedUnit) {
            return (downloadedBytes: downloadedBytes, totalBytes: nil)
        }
    }

    return nil
}

nonisolated private func firstRegexMatch(pattern: String, in text: String) -> RegexMatch? {
    guard let regex = try? NSRegularExpression(pattern: pattern, options: []) else { return nil }
    let range = NSRange(text.startIndex..<text.endIndex, in: text)
    guard let match = regex.firstMatch(in: text, options: [], range: range) else { return nil }
    return RegexMatch(match: match, text: text)
}

nonisolated private struct RegexMatch {
    let match: NSTextCheckingResult
    let text: String

    func group(_ index: Int) -> String {
        guard index < match.numberOfRanges, let range = Range(match.range(at: index), in: text) else { return "" }
        return String(text[range])
    }
}

nonisolated private func sizeToBytes(value: String, unit: String) -> Int64? {
    guard let numeric = Double(value) else { return nil }
    let normalized = unit.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    let multiplier: Double
    switch normalized {
    case "b":
        multiplier = 1
    case "kb":
        multiplier = 1_000
    case "mb":
        multiplier = 1_000_000
    case "gb":
        multiplier = 1_000_000_000
    case "tb":
        multiplier = 1_000_000_000_000
    case "kib":
        multiplier = 1_024
    case "mib":
        multiplier = 1_048_576
    case "gib":
        multiplier = 1_073_741_824
    case "tib":
        multiplier = 1_099_511_627_776
    default:
        return nil
    }
    return Int64((numeric * multiplier).rounded())
}

nonisolated private func parseByteValue(_ raw: String?) -> Int64? {
    guard let raw = raw?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty else { return nil }
    let lowered = raw.lowercased()
    if lowered == "na" || lowered == "nan" || lowered == "inf" {
        return nil
    }
    if let value = Double(raw), value.isFinite {
        return Int64(value)
    }
    return nil
}

nonisolated private func parseFormattedByteValue(_ raw: String?) -> Int64? {
    guard let raw = raw?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty else { return nil }
    let pattern = #"([0-9]+(?:\.[0-9]+)?)\s*([KMGTP]?i?B|B)"#
    guard let match = firstRegexMatch(pattern: pattern, in: raw) else { return nil }
    return sizeToBytes(value: match.group(1), unit: match.group(2))
}

nonisolated private func parsePercentValue(_ raw: String?) -> Double? {
    guard let raw = raw?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty else { return nil }
    let normalized = raw.replacingOccurrences(of: "%", with: "").trimmingCharacters(in: .whitespacesAndNewlines)
    guard let percent = Double(normalized), percent.isFinite else { return nil }
    return max(0, min(percent, 100))
}

private struct YTDLPInspectionResponse: Decodable {
    let title: String?
    let uploader: String?
    let duration: TimeInterval?
    let thumbnail: String?
    let thumbnails: [YTDLPInspectionThumbnail]?
    let extractorKey: String?
    let extractor: String?
    let formats: [YTDLPInspectionFormat]

    private enum CodingKeys: String, CodingKey {
        case title
        case uploader
        case duration
        case thumbnail
        case thumbnails
        case extractorKey = "extractor_key"
        case extractor
        case formats
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        title = try container.decodeIfPresent(String.self, forKey: .title)
        uploader = try container.decodeIfPresent(String.self, forKey: .uploader)
        duration = container.decodeLossyDouble(forKey: .duration)
        thumbnail = try container.decodeIfPresent(String.self, forKey: .thumbnail)
        thumbnails = try container.decodeIfPresent([YTDLPInspectionThumbnail].self, forKey: .thumbnails)
        extractorKey = try container.decodeIfPresent(String.self, forKey: .extractorKey)
        extractor = try container.decodeIfPresent(String.self, forKey: .extractor)
        formats = try container.decodeIfPresent([YTDLPInspectionFormat].self, forKey: .formats) ?? []
    }
}

private struct YTDLPInspectionThumbnail: Decodable {
    let url: String?
}

struct YTDLPInspectionFormat: Decodable, Sendable {
    let formatId: String
    let formatNote: String?
    let ext: String?
    let width: Int?
    let height: Int?
    let fps: Double?
    let tbr: Double?
    let abr: Double?
    let audioChannels: Int?
    let resolution: String?
    let format: String?
    let fileSizeExact: Int64?
    let fileSizeApprox: Int64?
    let vcodec: String?
    let acodec: String?
    let dynamicRange: String?
    let formatProtocol: String?

    init(
        formatId: String,
        formatNote: String? = nil,
        ext: String? = nil,
        width: Int? = nil,
        height: Int? = nil,
        fps: Double? = nil,
        tbr: Double? = nil,
        abr: Double? = nil,
        audioChannels: Int? = nil,
        resolution: String? = nil,
        format: String? = nil,
        fileSizeExact: Int64? = nil,
        fileSizeApprox: Int64? = nil,
        vcodec: String? = nil,
        acodec: String? = nil,
        dynamicRange: String? = nil,
        formatProtocol: String? = nil
    ) {
        self.formatId = formatId
        self.formatNote = formatNote
        self.ext = ext
        self.width = width
        self.height = height
        self.fps = fps
        self.tbr = tbr
        self.abr = abr
        self.audioChannels = audioChannels
        self.resolution = resolution
        self.format = format
        self.fileSizeExact = fileSizeExact
        self.fileSizeApprox = fileSizeApprox
        self.vcodec = vcodec
        self.acodec = acodec
        self.dynamicRange = dynamicRange
        self.formatProtocol = formatProtocol
    }

    nonisolated var hasVideo: Bool {
        vcodec?.lowercased() != "none"
    }

    nonisolated var hasAudio: Bool {
        acodec?.lowercased() != "none"
    }

    nonisolated var fileSize: Int64? {
        fileSizeExact ?? fileSizeApprox
    }

    nonisolated var audioBitrate: Double {
        abr ?? tbr ?? 0
    }

    nonisolated var isHLS: Bool {
        guard let proto = formatProtocol?.lowercased() else { return false }
        return proto.contains("m3u8")
    }

    nonisolated var protocolPriority: Int {
        guard let proto = formatProtocol?.lowercased() else { return 1 }
        if proto.starts(with: "http") || proto.starts(with: "https") {
            return 2
        }
        if proto.contains("m3u8") {
            return 0
        }
        return 1
    }

    nonisolated var videoCodecPriority: Int {
        guard let vcodec = vcodec?.lowercased(), !vcodec.isEmpty, vcodec != "none" else { return 0 }
        if vcodec.starts(with: "avc1") || vcodec.starts(with: "h264") {
            return 4
        }
        if vcodec.starts(with: "hvc1") || vcodec.starts(with: "hev1") || vcodec.starts(with: "hevc") {
            return 3
        }
        if vcodec.starts(with: "av01") || vcodec.starts(with: "av1") {
            return 2
        }
        if vcodec.starts(with: "vp09") || vcodec.starts(with: "vp9") {
            return 1
        }
        return 0
    }

    nonisolated var audioCodecPriority: Int {
        guard let acodec = acodec?.lowercased(), !acodec.isEmpty, acodec != "none" else { return 0 }
        if acodec.contains("mp4a") || acodec.contains("aac") {
            return 3
        }
        if acodec.contains("opus") {
            return 2
        }
        if acodec.contains("mp3") {
            return 1
        }
        return 0
    }

    nonisolated var dynamicRangePriority: Int {
        switch dynamicRange?.lowercased() {
        case "hdr", "hdr10", "hdr10+":
            return 2
        case "sdr":
            return 1
        default:
            return 0
        }
    }

    private enum CodingKeys: String, CodingKey {
        case formatId = "format_id"
        case formatNote = "format_note"
        case ext
        case width
        case height
        case fps
        case tbr
        case abr
        case audioChannels = "audio_channels"
        case resolution
        case format
        case fileSizeExact = "filesize"
        case fileSizeApprox = "filesize_approx"
        case vcodec
        case acodec
        case dynamicRange = "dynamic_range"
        case formatProtocol = "protocol"
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        formatId = try container.decode(String.self, forKey: .formatId)
        formatNote = try container.decodeIfPresent(String.self, forKey: .formatNote)
        ext = try container.decodeIfPresent(String.self, forKey: .ext)
        width = container.decodeLossyInt(forKey: .width)
        height = container.decodeLossyInt(forKey: .height)
        fps = container.decodeLossyDouble(forKey: .fps)
        tbr = container.decodeLossyDouble(forKey: .tbr)
        abr = container.decodeLossyDouble(forKey: .abr)
        audioChannels = container.decodeLossyInt(forKey: .audioChannels)
        resolution = try container.decodeIfPresent(String.self, forKey: .resolution)
        format = try container.decodeIfPresent(String.self, forKey: .format)
        fileSizeExact = container.decodeLossyInt64(forKey: .fileSizeExact)
        fileSizeApprox = container.decodeLossyInt64(forKey: .fileSizeApprox)
        vcodec = try container.decodeIfPresent(String.self, forKey: .vcodec)
        acodec = try container.decodeIfPresent(String.self, forKey: .acodec)
        dynamicRange = try container.decodeIfPresent(String.self, forKey: .dynamicRange)
        formatProtocol = try container.decodeIfPresent(String.self, forKey: .formatProtocol)
    }
}

nonisolated private final class LineAccumulator: @unchecked Sendable {
    private struct State {
        var buffer = Data()
        var lastSignificantLine: String?
    }

    private let state = OSAllocatedUnfairLock(initialState: State())
    private let onLine: @Sendable (String) -> Void
    private let trackSignificantLine: Bool

    var lastSignificantLine: String? {
        state.withLock { $0.lastSignificantLine }
    }

    init(trackSignificantLine: Bool = true, onLine: @escaping @Sendable (String) -> Void = { _ in }) {
        self.onLine = onLine
        self.trackSignificantLine = trackSignificantLine
    }

    func append(_ data: Data) {
        let emittedLines = state.withLock { state -> [String] in
            state.buffer.append(data)
            return Self.drainLines(from: &state, trackSignificantLine: trackSignificantLine)
        }
        for line in emittedLines {
            onLine(line)
        }
    }

    func finish() {
        let trailingLine = state.withLock { state -> String? in
            guard !state.buffer.isEmpty else { return nil }
            let remaining = state.buffer
            state.buffer.removeAll(keepingCapacity: false)
            return Self.extractLine(from: remaining, state: &state, trackSignificantLine: trackSignificantLine)
        }
        if let trailingLine {
            onLine(trailingLine)
        }
    }

    private static func drainLines(from state: inout State, trackSignificantLine: Bool) -> [String] {
        var results: [String] = []
        while let lineBreakIndex = state.buffer.firstIndex(where: { $0 == 0x0A || $0 == 0x0D }) {
            let slice = Data(state.buffer.prefix(upTo: lineBreakIndex))
            state.buffer.removeSubrange(...lineBreakIndex)
            if let line = extractLine(from: slice, state: &state, trackSignificantLine: trackSignificantLine) {
                results.append(line)
            }
        }
        return results
    }

    private static func extractLine(from data: Data, state: inout State, trackSignificantLine: Bool) -> String? {
        guard let line = String(data: data, encoding: .utf8)?
            .trimmingCharacters(in: .whitespacesAndNewlines),
            !line.isEmpty
        else {
            return nil
        }

        if trackSignificantLine && !line.hasPrefix("[debug]") {
            state.lastSignificantLine = line
        }

        return line
    }
}

nonisolated private extension Array {
    subscript(safe index: Int) -> Element? {
        indices.contains(index) ? self[index] : nil
    }
}

private extension String {
    nonisolated func ifEmpty(_ fallback: @autoclosure () -> String) -> String {
        isEmpty ? fallback() : self
    }

    nonisolated var nilIfNone: String? {
        let trimmed = trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }

        return trimmed.lowercased() == "none" ? nil : trimmed
    }
}

private extension Optional where Wrapped == String {
    nonisolated var nilIfNone: String? {
        switch self {
        case .some(let value):
            return value.nilIfNone
        case .none:
            return nil
        }
    }
}

private extension ProcessInfo {
    var isTranslated: Bool {
        var flag: Int32 = 0
        var size = size_t(MemoryLayout<Int32>.size)
        let result = sysctlbyname("sysctl.proc_translated", &flag, &size, nil, 0)
        return result == 0 && flag == 1
    }
}

private extension KeyedDecodingContainer {
    func decodeLossyDouble(forKey key: Key) -> Double? {
        if let value = try? decodeIfPresent(Double.self, forKey: key) {
            return value
        }

        if let value = try? decodeIfPresent(Int.self, forKey: key) {
            return Double(value)
        }

        if let value = try? decodeIfPresent(String.self, forKey: key) {
            return Double(value)
        }

        return nil
    }

    func decodeLossyInt(forKey key: Key) -> Int? {
        if let value = try? decodeIfPresent(Int.self, forKey: key) {
            return value
        }

        if let value = try? decodeIfPresent(Double.self, forKey: key) {
            return Int(value)
        }

        if let value = try? decodeIfPresent(String.self, forKey: key) {
            if let numeric = Double(value) {
                return Int(numeric)
            }
        }

        return nil
    }

    func decodeLossyInt64(forKey key: Key) -> Int64? {
        if let value = try? decodeIfPresent(Int64.self, forKey: key) {
            return value
        }

        if let value = try? decodeIfPresent(Int.self, forKey: key) {
            return Int64(value)
        }

        if let value = try? decodeIfPresent(Double.self, forKey: key) {
            return Int64(value)
        }

        if let value = try? decodeIfPresent(String.self, forKey: key) {
            if let numeric = Double(value) {
                return Int64(numeric)
            }
        }

        return nil
    }
}
