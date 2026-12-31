import AppKit
import ApplicationServices
import Combine
import CoreGraphics
import Foundation
import os
nonisolated let finderLogger = Logger(subsystem: Bundle.main.bundleIdentifier ?? "NewNet", category: "FinderCutPaste")

@MainActor
final class FinderCutPasteService: ObservableObject {
    private static let finderBundleID = "com.apple.finder"

    @Published var isEnabled: Bool = false {
        didSet {
            if isEnabled {
                start()
            } else {
                stop()
            }
        }
    }
    @Published private(set) var isRunning: Bool = false
    @Published private(set) var markedURLs: [URL] = []
    @Published private(set) var hasPermissionError: Bool = false

    private let tapController = CGEventTapController()
    private var markedPasteboardChangeCount: Int = 0
    private var cutGeneration: UInt64 = 0
    private var cancellables: Set<AnyCancellable> = []

    // Virtual key codes for ANSI
    private enum KeyCode {
        static let x: Int64 = 7
        static let v: Int64 = 9
        static let escape: Int64 = 53
    }

    init() {
        let stored = UserDefaults.standard.bool(forKey: "settings.finderCutPasteEnabled")
        if stored {
            self.isEnabled = true
            start()
        }

        PermissionsManager.shared.$isAccessibilityGranted
            .receive(on: DispatchQueue.main)
            .sink { [weak self] granted in
                guard let self else { return }
                if granted {
                    if self.hasPermissionError {
                        self.hasPermissionError = false
                    }
                    if self.isEnabled && !self.isRunning {
                        self.start()
                    }
                } else if self.isRunning {
                    self.stop()
                    if self.isEnabled {
                        self.hasPermissionError = true
                    }
                }
            }
            .store(in: &cancellables)
    }

    isolated deinit {
        tapController.stop()
    }

    func toggle() {
        isEnabled.toggle()
        UserDefaults.standard.set(isEnabled, forKey: "settings.finderCutPasteEnabled")
    }

    // MARK: - Lifecycle

    func start() {
        guard !isRunning else { return }

        guard SystemPermissionsHelper.isAccessibilityGranted else {
            hasPermissionError = true
            finderLogger.warning("Accessibility permission missing for Finder Cut & Paste")
            return
        }
        hasPermissionError = false

        let eventMask = CGEventMask(1 << CGEventType.keyDown.rawValue)
        let started = tapController.start(
            place: .headInsertEventTap,
            options: .defaultTap,
            eventsOfInterest: eventMask
        ) { [weak self] proxy, type, event in
            guard let self else { return Unmanaged.passUnretained(event) }
            return self.handleEvent(proxy: proxy, type: type, event: event)
        }

        guard started else {
            hasPermissionError = true
            finderLogger.error("Failed to create CGEvent tap for Finder Cut & Paste")
            return
        }

        self.isRunning = true
        finderLogger.info("Finder Cut & Paste event tap installed")
    }

    func stop() {
        guard isRunning else { return }

        tapController.stop()
        self.isRunning = false
        self.markedURLs.removeAll()

        finderLogger.info("Finder Cut & Paste event tap removed")
    }

    // MARK: - Event Tap Callback

    private func handleEvent(proxy: CGEventTapProxy, type: CGEventType, event: CGEvent) -> Unmanaged<CGEvent>? {
        _ = proxy
        guard type == .keyDown else {
            return Unmanaged.passUnretained(event)
        }

        // Only intercept when Finder is the frontmost application
        guard isFinderFrontmost() else {
            return Unmanaged.passUnretained(event)
        }

        let keyCode = event.getIntegerValueField(.keyboardEventKeycode)
        let flags = event.flags

        // Check for Escape to cancel cut
        if keyCode == KeyCode.escape && !markedURLs.isEmpty {
            Task { @MainActor [weak self] in
                self?.markedURLs.removeAll()
            }
            return Unmanaged.passUnretained(event)
        }

        // Check for Cmd key without Shift, Control, or Option
        let cmdPressed = flags.contains(.maskCommand)
        let otherModifiers = flags.contains(.maskAlternate) || flags.contains(.maskControl) || flags.contains(.maskShift)
        guard cmdPressed && !otherModifiers else {
            return Unmanaged.passUnretained(event)
        }

        // If user is editing text (renaming or search box), do NOT intercept
        if isFinderEditingText() {
            return Unmanaged.passUnretained(event)
        }

        if keyCode == KeyCode.x {
            // ⌘X: Cut selected items
            return handleCut(event: event)
        } else if keyCode == KeyCode.v {
            // ⌘V: Paste / Move cut items
            return handlePaste(event: event)
        }

        return Unmanaged.passUnretained(event)
    }

    private func isFinderFrontmost() -> Bool {
        NSWorkspace.shared.frontmostApplication?.bundleIdentifier == Self.finderBundleID
    }

    private func isFinderEditingText() -> Bool {
        guard let frontApp = NSWorkspace.shared.frontmostApplication,
              frontApp.bundleIdentifier == Self.finderBundleID else { return false }

        let appElement = AXUIElementCreateApplication(frontApp.processIdentifier)
        var focusedElementRef: CFTypeRef?
        guard AXUIElementCopyAttributeValue(appElement, kAXFocusedUIElementAttribute as CFString, &focusedElementRef) == .success,
              let focusedElement = focusedElementRef,
              CFGetTypeID(focusedElement) == AXUIElementGetTypeID() else {
            return false
        }

        let focusedAX = unsafeBitCast(focusedElement, to: AXUIElement.self)
        var roleRef: CFTypeRef?
        if AXUIElementCopyAttributeValue(focusedAX, kAXRoleAttribute as CFString, &roleRef) == .success,
           let role = roleRef as? String {
            if role == kAXTextFieldRole as String || role == kAXTextAreaRole as String {
                return true
            }
        }
        return false
    }

    // MARK: - Cut Operation

    private func handleCut(event: CGEvent) -> Unmanaged<CGEvent>? {
        _ = event
        cutGeneration &+= 1
        let generation = cutGeneration

        Task { [weak self] in
            let urls = await Self.fetchFinderSelection()
            guard !urls.isEmpty else { return }

            guard let self, self.isRunning, self.cutGeneration == generation else { return }
            self.markedURLs = urls
            let pb = NSPasteboard.general
            pb.clearContents()
            pb.writeObjects(urls.map { $0 as NSURL })
            self.markedPasteboardChangeCount = pb.changeCount
            NSSound(named: "Pop")?.play()
            finderLogger.info("Marked \(urls.count) files for cut")
        }

        // Swallow the key event so Finder does not beep
        return nil
    }

    // MARK: - Paste / Move Operation

    private func handlePaste(event: CGEvent) -> Unmanaged<CGEvent>? {
        let pb = NSPasteboard.general
        // Verify clipboard changeCount matches: if user copied something else, leave ⌘V as normal paste
        guard !markedURLs.isEmpty, pb.changeCount == markedPasteboardChangeCount else {
            if !markedURLs.isEmpty {
                markedURLs.removeAll()
            }
            return Unmanaged.passUnretained(event)
        }

        let urlsToMove = markedURLs
        markedURLs.removeAll()
        cutGeneration &+= 1

        Task {
            guard let targetFolder = await Self.fetchFinderInsertionLocation() else {
                finderLogger.warning("Could not determine Finder insertion location for paste")
                return
            }

            await Task.detached(priority: .userInitiated) {
                Self.moveFiles(urlsToMove, to: targetFolder)
            }.value
            NSSound(named: "Blow")?.play()
        }

        // Swallow the event so Finder does not execute standard paste
        return nil
    }

    // MARK: - AppleScript Finder Integration

    nonisolated private static func fetchFinderSelection() async -> [URL] {
        let script = """
        tell application "Finder"
            set out to ""
            repeat with f in (get selection)
                set out to out & (POSIX path of (f as alias)) & linefeed
            end repeat
            return out
        end tell
        """
        guard let result = await AppleScriptRunner.execute(script) else { return [] }
        return result.split(whereSeparator: \.isNewline)
            .map { URL(fileURLWithPath: String($0)) }
    }

    nonisolated private static func fetchFinderInsertionLocation() async -> URL? {
        let script = """
        tell application "Finder"
            try
                return POSIX path of (insertion location as alias)
            on error
                return ""
            end try
        end tell
        """
        guard let result = await AppleScriptRunner.execute(script)?.trimmingCharacters(in: .whitespacesAndNewlines),
              !result.isEmpty else {
            return nil
        }
        return URL(fileURLWithPath: result, isDirectory: true)
    }

    nonisolated private static func moveFiles(_ urls: [URL], to targetFolder: URL) {
        let fm = FileManager.default
        var movedCount = 0

        for source in urls {
            let destination = targetFolder.appendingPathComponent(source.lastPathComponent)
            do {
                if fm.fileExists(atPath: destination.path) {
                    guard let uniqueDest = generateUniqueURL(for: destination) else {
                        finderLogger.error("Could not find unique destination name for \(source.lastPathComponent)")
                        continue
                    }
                    try fm.moveItem(at: source, to: uniqueDest)
                } else {
                    try fm.moveItem(at: source, to: destination)
                }
                movedCount += 1
            } catch {
                finderLogger.error("Failed to move \(source.lastPathComponent): \(error.localizedDescription)")
            }
        }
        finderLogger.info("Successfully moved \(movedCount) of \(urls.count) files to \(targetFolder.path)")
    }

    nonisolated private static func generateUniqueURL(for url: URL) -> URL? {
        let fm = FileManager.default
        let ext = url.pathExtension
        let base = url.deletingPathExtension().lastPathComponent
        let dir = url.deletingLastPathComponent()

        for counter in 2...10_000 {
            let newName = ext.isEmpty ? "\(base) \(counter)" : "\(base) \(counter).\(ext)"
            let candidate = dir.appendingPathComponent(newName)
            if !fm.fileExists(atPath: candidate.path) {
                return candidate
            }
        }
        return nil
    }
}
