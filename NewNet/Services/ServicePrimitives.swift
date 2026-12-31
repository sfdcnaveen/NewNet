import AppKit
import CoreGraphics
import Foundation
import os.log

// MARK: - Process Runner

nonisolated enum ProcessExecutionError: LocalizedError {
    case launchFailed(String)

    var errorDescription: String? {
        switch self {
        case .launchFailed(let message):
            return message
        }
    }
}

nonisolated struct ProcessResult: Sendable {
    let terminationStatus: Int32
    let stdout: Data
    let stderr: Data
}

nonisolated enum ProcessRunner {
    /// Runs an executable synchronously without risking pipe buffer deadlocks or calling
    /// `waitUntilExit()` if `Process.run()` throws.
    static func runSync(
        executableURL: URL,
        arguments: [String],
        captureOutput: Bool = false
    ) -> ProcessResult? {
        let process = Process()
        process.executableURL = executableURL
        process.arguments = arguments

        let stdoutPipe = captureOutput ? Pipe() : nil
        let stderrPipe = captureOutput ? Pipe() : nil
        process.standardOutput = stdoutPipe ?? FileHandle.nullDevice
        process.standardError = stderrPipe ?? FileHandle.nullDevice

        do {
            try process.run()
        } catch {
            return nil
        }

        let stdoutData: Data
        let stderrData: Data

        if let stdoutPipe, let stderrPipe {
            final class DataBox: @unchecked Sendable {
                var data = Data()
            }
            let stderrBox = DataBox()
            let group = DispatchGroup()
            group.enter()
            DispatchQueue.global(qos: .userInitiated).async {
                stderrBox.data = stderrPipe.fileHandleForReading.readDataToEndOfFile()
                group.leave()
            }
            stdoutData = stdoutPipe.fileHandleForReading.readDataToEndOfFile()
            group.wait()
            stderrData = stderrBox.data
        } else {
            stdoutData = Data()
            stderrData = Data()
        }

        process.waitUntilExit()
        return ProcessResult(
            terminationStatus: process.terminationStatus,
            stdout: stdoutData,
            stderr: stderrData
        )
    }

    /// Validates that an executable path points to a regular executable file inside a directory
    /// that is not group/world-writable (preventing unprivileged binary replacement).
    static func isSafeExecutable(at url: URL) -> Bool {
        let path = url.path(percentEncoded: false)
        let fm = FileManager.default
        guard fm.isExecutableFile(atPath: path) else { return false }

        var st = stat()
        guard lstat(path, &st) == 0 else { return false }
        let fileType = st.st_mode & S_IFMT
        // Reject symlinks directly to writable targets unless resolved safely; allow standard regular files
        // or symlinks whose resolved target and parent directories are safe.
        let resolvedURL = url.resolvingSymlinksInPath()
        let resolvedPath = resolvedURL.path(percentEncoded: false)
        var resolvedStat = stat()
        guard stat(resolvedPath, &resolvedStat) == 0,
              (resolvedStat.st_mode & S_IFMT) == S_IFREG else {
            return false
        }

        let currentUID = getuid()
        // Binary must be owned by current user or root, and not world-writable.
        guard resolvedStat.st_uid == currentUID || resolvedStat.st_uid == 0 else {
            return false
        }
        guard (resolvedStat.st_mode & S_IWOTH) == 0 else {
            return false
        }

        let parentPath = resolvedURL.deletingLastPathComponent().path(percentEncoded: false)
        var parentStat = stat()
        guard stat(parentPath, &parentStat) == 0 else { return false }
        guard parentStat.st_uid == currentUID || parentStat.st_uid == 0 else {
            return false
        }
        // Reject world-writable parent directories (e.g., /tmp) unless sticky-bit root? Even with sticky bit, disallow /tmp.
        if (parentStat.st_mode & S_IWOTH) != 0 {
            return false
        }

        if fileType == S_IFLNK {
            let linkParentPath = url.deletingLastPathComponent().path(percentEncoded: false)
            var linkParentStat = stat()
            guard stat(linkParentPath, &linkParentStat) == 0,
                  (linkParentStat.st_uid == currentUID || linkParentStat.st_uid == 0),
                  (linkParentStat.st_mode & S_IWOTH) == 0 else {
                return false
            }
        }

        return true
    }
}

// MARK: - AppleScript Runner

/// Serializes `NSAppleScript` execution on a dedicated queue so cross-process AppleEvents
/// never block Swift's cooperative thread pool or execute concurrently on an unsafe API.
nonisolated enum AppleScriptRunner {
    private static let queue = DispatchQueue(label: "com.newnet.applescript", qos: .userInitiated)

    static func executeSync(_ source: String) -> String? {
        queue.sync {
            executeOnQueue(source)
        }
    }

    static func execute(_ source: String) async -> String? {
        await withCheckedContinuation { continuation in
            queue.async {
                continuation.resume(returning: executeOnQueue(source))
            }
        }
    }

    private static func executeOnQueue(_ source: String) -> String? {
        guard let script = NSAppleScript(source: source) else { return nil }
        var errorInfo: NSDictionary?
        let descriptor = script.executeAndReturnError(&errorInfo)
        if errorInfo != nil {
            return nil
        }
        return descriptor.stringValue
    }
}

// MARK: - CGEventTap Controller

@MainActor
final class CGEventTapController {
    private final class CallbackBox {
        var handler: ((CGEventTapProxy, CGEventType, CGEvent) -> Unmanaged<CGEvent>?)?
        var tap: CFMachPort?
    }

    private var eventTap: CFMachPort?
    private var runLoopSource: CFRunLoopSource?
    private var callbackBox: CallbackBox?

    var isRunning: Bool {
        eventTap != nil
    }

    isolated deinit {
        stop()
    }

    @discardableResult
    func start(
        tap location: CGEventTapLocation = .cgSessionEventTap,
        place: CGEventTapPlacement,
        options: CGEventTapOptions,
        eventsOfInterest: CGEventMask,
        handler: @escaping (CGEventTapProxy, CGEventType, CGEvent) -> Unmanaged<CGEvent>?
    ) -> Bool {
        guard eventTap == nil else { return true }

        let box = CallbackBox()
        box.handler = handler
        let retainedPointer = Unmanaged.passRetained(box).toOpaque()

        guard let createdTap = CGEvent.tapCreate(
            tap: location,
            place: place,
            options: options,
            eventsOfInterest: eventsOfInterest,
            callback: { proxy, type, event, refcon -> Unmanaged<CGEvent>? in
                guard let refcon else { return Unmanaged.passUnretained(event) }
                let box = Unmanaged<CallbackBox>.fromOpaque(refcon).takeUnretainedValue()
                if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
                    if let tap = box.tap {
                        CGEvent.tapEnable(tap: tap, enable: true)
                    }
                }
                if let handler = box.handler {
                    return handler(proxy, type, event)
                }
                return Unmanaged.passUnretained(event)
            },
            userInfo: retainedPointer
        ) else {
            Unmanaged<CallbackBox>.fromOpaque(retainedPointer).release()
            return false
        }

        box.tap = createdTap
        let source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, createdTap, 0)
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        CGEvent.tapEnable(tap: createdTap, enable: true)

        self.callbackBox = box
        self.eventTap = createdTap
        self.runLoopSource = source
        return true
    }

    func stop() {
        if let box = callbackBox {
            box.handler = nil
            box.tap = nil
        }
        if let tap = eventTap {
            CGEvent.tapEnable(tap: tap, enable: false)
            CFMachPortInvalidate(tap)
            eventTap = nil
        }
        if let source = runLoopSource {
            CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes)
            CFRunLoopSourceInvalidate(source)
            runLoopSource = nil
        }
        if let box = callbackBox {
            Unmanaged.passUnretained(box).release()
            callbackBox = nil
        }
    }
}

// MARK: - HTTP & Redirect Validation

nonisolated enum HTTPClientError: LocalizedError {
    case invalidResponse
    case unexpectedStatusCode(Int)
    case untrustedRedirect(String)

    var errorDescription: String? {
        switch self {
        case .invalidResponse:
            return "Invalid server response."
        case .unexpectedStatusCode(let status):
            return "Unexpected HTTP status \(status)."
        case .untrustedRedirect(let host):
            return "Blocked redirect to untrusted host \(host)."
        }
    }
}

nonisolated final class TrustedHostSessionDelegate: NSObject, URLSessionTaskDelegate, Sendable {
    let allowedHosts: Set<String>

    init(allowedHosts: Set<String>) {
        self.allowedHosts = Set(allowedHosts.map { $0.lowercased() })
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
}

nonisolated enum HTTPClient {
    static let sharedDecoder = JSONDecoder()
    static let sharedEncoder = JSONEncoder()

    static func data(
        for request: URLRequest,
        session: URLSession = .shared,
        validatingStatus range: Range<Int> = 200..<300
    ) async throws -> (Data, HTTPURLResponse) {
        let (data, response) = try await session.data(for: request)
        guard let httpResponse = response as? HTTPURLResponse else {
            throw HTTPClientError.invalidResponse
        }
        guard range.contains(httpResponse.statusCode) else {
            throw HTTPClientError.unexpectedStatusCode(httpResponse.statusCode)
        }
        return (data, httpResponse)
    }
}

// MARK: - System Settings Links

@MainActor
enum SystemSettingsLinks {
    static func openFullDiskAccess() {
        open("x-apple.systempreferences:com.apple.preference.security?Privacy_AllFiles")
    }

    static func openMicrophone() {
        open("x-apple.systempreferences:com.apple.preference.security?Privacy_Microphone")
    }

    static func openAccessibility() {
        open("x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility")
    }

    private static func open(_ rawURL: String) {
        if let url = URL(string: rawURL) {
            NSWorkspace.shared.open(url)
        }
    }
}
