import AppKit
import ApplicationServices
import Combine
import CoreGraphics
import Foundation
import os.log

@MainActor
final class QuitOnCloseService: ObservableObject {
    private static let logger = Logger(subsystem: Bundle.main.bundleIdentifier ?? "NewNet", category: "QuitOnClose")
    static let enabledDefaultsKey = "settings.quitOnCloseEnabled"
    static let exceptionsDefaultsKey = "settings.autoQuitExceptions"

    enum CloseTriggerSource: Equatable, Sendable {
        case closeButtonClick
        case keyboardShortcut
        case menuItem
    }

    enum WindowQueryResult: Equatable, Sendable {
        case available(standardWindowCount: Int, containsTargetWindow: Bool)
        case unavailable
    }

    private enum WindowInspection {
        case standard
        case nonStandard
        case unavailable
    }

    private struct ArmedCloseTarget {
        let pid: pid_t
        let windowElement: AXUIElement?
        let point: CGPoint
        let frame: CGRect?
        let preClickWindowCount: Int?
        let wasHiddenBefore: Bool
        let timestamp: ContinuousClock.Instant
    }

    private struct ArmedMenuCloseTarget {
        let pid: pid_t
        let timestamp: ContinuousClock.Instant
    }

    private struct ResolvedCloseTarget {
        let pid: pid_t
        let windowElement: AXUIElement?
        let frame: CGRect?
        let preClickWindowCount: Int?
        let wasHiddenBefore: Bool
    }

    private struct UserCloseIntent {
        let source: CloseTriggerSource
        let targetWindow: AXUIElement?
        let preCloseWindowCount: Int?
        let wasHiddenBefore: Bool
        let timestamp: ContinuousClock.Instant
    }

    @Published var isEnabled: Bool = false {
        didSet {
            userDefaults.set(isEnabled, forKey: Self.enabledDefaultsKey)
            guard !suppressLiveMonitoringInTests else { return }
            if isEnabled {
                startMonitoring()
            } else {
                stopMonitoring()
            }
        }
    }

    @Published var exceptions: [String] = [] {
        didSet {
            exceptionSet = Set(exceptions)
            userDefaults.set(exceptions, forKey: Self.exceptionsDefaultsKey)
        }
    }

    @Published private(set) var hasPermissionError: Bool = false

    private let userDefaults: UserDefaults
    private let suppressLiveMonitoringInTests: Bool
    private var exceptionSet: Set<String> = []
    private var trackedWindows: [pid_t: [AXUIElement]] = [:]
    private var observers: [pid_t: AXObserver] = [:]
    private var pendingChecks: [pid_t: Task<Void, Never>] = [:]
    private var recentCloseIntents: [pid_t: UserCloseIntent] = [:]
    private var mouseEventTap: CFMachPort?
    private var mouseRunLoopSource: CFRunLoopSource?
    private var keyEventTap: CFMachPort?
    private var keyRunLoopSource: CFRunLoopSource?
    private var armedCloseTarget: ArmedCloseTarget?
    private var armedMenuCloseTarget: ArmedMenuCloseTarget?
    private var isMonitoring: Bool = false
    private var cancellables: Set<AnyCancellable> = []

    private static let closeIntentTTL: Duration = .milliseconds(1800)
    private nonisolated static let ansiKeyCodeW: Int64 = 13

    private lazy var systemWideElement: AXUIElement = {
        let element = AXUIElementCreateSystemWide()
        AXUIElementSetMessagingTimeout(element, 0.08)
        return element
    }()

    // Core macOS system UI/agent processes that should never be auto-quit.
    private static let defaultExcludedBundleIDs: Set<String> = [
        "com.apple.finder",
        "com.apple.dock",
        "com.apple.loginwindow",
        "com.apple.SystemUIServer",
        "com.apple.controlcenter",
        "com.apple.notificationcenterui",
        "com.apple.Spotlight",
        "com.apple.WindowManager",
        "com.apple.CoreServicesUIAgent",
        "com.apple.SecurityAgent",
        "com.apple.UserNotificationCenter",
        "com.apple.appkit.xpc.openAndSavePanelService",
        Bundle.main.bundleIdentifier ?? "NihanviBuilds.NewNet"
    ]

    private static let nonWindowAncestorRoles: Set<String> = [
        kAXTabGroupRole as String,
        "AXTab",
        kAXRadioButtonRole as String,
        kAXScrollAreaRole as String,
        kAXListRole as String,
        kAXTableRole as String,
        kAXOutlineRole as String,
        "AXWebArea",
        kAXSheetRole as String,
        kAXPopoverRole as String,
        kAXMenuRole as String,
        kAXMenuBarRole as String
    ]

    private static let appNotifications = [
        kAXWindowCreatedNotification,
        kAXMainWindowChangedNotification,
        kAXFocusedWindowChangedNotification
    ]

    func isExcluded(bundleID: String) -> Bool {
        guard !bundleID.isEmpty else { return false }
        if Self.defaultExcludedBundleIDs.contains(bundleID) {
            return true
        }
        return exceptionSet.contains(bundleID)
    }

    init(userDefaults: UserDefaults = .standard, monitorEventsInTests: Bool = false) {
        self.userDefaults = userDefaults
        let isRunningTests = ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil || NSClassFromString("XCTestCase") != nil
        self.suppressLiveMonitoringInTests = isRunningTests && !monitorEventsInTests

        let storedExceptions = userDefaults.stringArray(forKey: Self.exceptionsDefaultsKey) ?? []
        self.exceptions = storedExceptions
        self.exceptionSet = Set(storedExceptions)

        let storedEnabled = userDefaults.bool(forKey: Self.enabledDefaultsKey)
        if storedEnabled {
            self.isEnabled = true
            if !suppressLiveMonitoringInTests {
                startMonitoring()
            }
        }

        PermissionsManager.shared.$isAccessibilityGranted
            .receive(on: DispatchQueue.main)
            .sink { [weak self] granted in
                guard let self else { return }
                if granted {
                    if self.hasPermissionError {
                        self.hasPermissionError = false
                    }
                    if self.isEnabled && !self.isMonitoring && !self.suppressLiveMonitoringInTests {
                        self.startMonitoring()
                    }
                } else {
                    if self.isMonitoring {
                        self.stopMonitoring()
                    }
                    if self.isEnabled {
                        self.hasPermissionError = true
                    }
                }
            }
            .store(in: &cancellables)
    }

    isolated deinit {
        stopMonitoring()
    }

    func addException(bundleIdentifier: String) {
        let trimmed = bundleIdentifier.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !exceptions.contains(trimmed) else { return }
        exceptions.append(trimmed)
    }

    func removeException(bundleIdentifier: String) {
        exceptions.removeAll { $0 == bundleIdentifier }
    }

    func toggle() {
        isEnabled.toggle()
    }

    // MARK: - Monitoring

    func startMonitoring() {
        guard !isMonitoring else { return }
        guard SystemPermissionsHelper.isAccessibilityGranted else {
            hasPermissionError = true
            Self.logger.warning("Accessibility permission required for Quit on Close")
            return
        }
        hasPermissionError = false
        isMonitoring = true

        let center = NSWorkspace.shared.notificationCenter
        center.addObserver(
            self,
            selector: #selector(handleAppLaunched(_:)),
            name: NSWorkspace.didLaunchApplicationNotification,
            object: nil
        )
        center.addObserver(
            self,
            selector: #selector(handleAppActivated(_:)),
            name: NSWorkspace.didActivateApplicationNotification,
            object: nil
        )
        center.addObserver(
            self,
            selector: #selector(handleAppTerminated(_:)),
            name: NSWorkspace.didTerminateApplicationNotification,
            object: nil
        )

        installMouseEventTap()
        installKeyEventTap()

        for app in NSWorkspace.shared.runningApplications where app.activationPolicy == .regular {
            attach(app)
        }

        Self.logger.notice("Quit on Close monitoring started")
    }

    func stopMonitoring() {
        guard isMonitoring || mouseEventTap != nil || mouseRunLoopSource != nil || keyEventTap != nil || keyRunLoopSource != nil else { return }
        isMonitoring = false

        let center = NSWorkspace.shared.notificationCenter
        center.removeObserver(self, name: NSWorkspace.didLaunchApplicationNotification, object: nil)
        center.removeObserver(self, name: NSWorkspace.didActivateApplicationNotification, object: nil)
        center.removeObserver(self, name: NSWorkspace.didTerminateApplicationNotification, object: nil)

        removeMouseEventTap()
        removeKeyEventTap()

        for pid in Array(observers.keys) {
            detach(pid: pid)
        }
        observers.removeAll()
        trackedWindows.removeAll()
        pendingChecks.values.forEach { $0.cancel() }
        pendingChecks.removeAll()
        recentCloseIntents.removeAll()
        armedCloseTarget = nil
        armedMenuCloseTarget = nil

        Self.logger.notice("Quit on Close monitoring stopped")
    }

    // MARK: - Decision Logic

    nonisolated static func shouldTerminateApp(
        isEnabled: Bool,
        isMonitoring: Bool,
        isExcluded: Bool,
        isRegularApp: Bool,
        isTerminated: Bool,
        hasBlockingModalOrSheet: Bool,
        trigger: CloseTriggerSource?,
        wasHiddenBefore: Bool,
        isHiddenNow: Bool,
        preCloseWindowCount: Int?,
        windowQuery: WindowQueryResult
    ) -> Bool {
        guard isEnabled, isMonitoring, !isExcluded, isRegularApp, !isTerminated else {
            return false
        }
        guard !hasBlockingModalOrSheet else {
            return false
        }
        guard let trigger else {
            return false
        }

        // Support hide-on-close apps only when an explicit user close action hid the app's sole window.
        if isHiddenNow {
            guard !wasHiddenBefore,
                  let preCloseWindowCount,
                  preCloseWindowCount == 1 else {
                return false
            }
            switch trigger {
            case .closeButtonClick, .keyboardShortcut, .menuItem:
                return true
            }
        }

        switch windowQuery {
        case .unavailable:
            // Never infer 0 windows from an Accessibility IPC timeout or error.
            return false
        case .available(let standardWindowCount, let containsTargetWindow):
            if containsTargetWindow {
                return false
            }
            if standardWindowCount > 0 {
                return false
            }
            if let preCloseWindowCount, preCloseWindowCount <= 0 {
                return false
            }
            return true
        }
    }

    nonisolated static func isCloseWindowShortcut(
        keyCode: Int64,
        flags: CGEventFlags,
        charactersIgnoringModifiers: String?
    ) -> Bool {
        guard flags.contains(.maskCommand), !flags.contains(.maskControl) else {
            return false
        }
        if let chars = charactersIgnoringModifiers?.lowercased(), !chars.isEmpty {
            return chars == "w"
        }
        return keyCode == ansiKeyCodeW
    }

    // MARK: - Global Close-Button & Shortcut Monitoring

    private func installMouseEventTap() {
        guard mouseEventTap == nil else { return }

        let eventMask = (1 << CGEventType.leftMouseDown.rawValue) | (1 << CGEventType.leftMouseUp.rawValue)
        let refcon = UnsafeMutableRawPointer(Unmanaged.passUnretained(self).toOpaque())

        guard let tap = CGEvent.tapCreate(
            tap: .cgSessionEventTap,
            place: .headInsertEventTap,
            options: .listenOnly,
            eventsOfInterest: CGEventMask(eventMask),
            callback: { _, type, event, refcon -> Unmanaged<CGEvent>? in
                guard let refcon else { return Unmanaged.passUnretained(event) }
                let service = Unmanaged<QuitOnCloseService>.fromOpaque(refcon).takeUnretainedValue()
                let isDisabled = (type == .tapDisabledByTimeout || type == .tapDisabledByUserInput)
                let isMouseDown = (type == .leftMouseDown)
                let isMouseUp = (type == .leftMouseUp)
                let location = event.location
                MainActor.assumeIsolated {
                    if isDisabled {
                        service.reEnableMouseTap()
                    } else if isMouseDown {
                        service.handleLeftMouseDownCGEvent(at: location)
                    } else if isMouseUp {
                        service.handleLeftMouseUpCGEvent(at: location)
                    }
                }
                return Unmanaged.passUnretained(event)
            },
            userInfo: refcon
        ) else {
            hasPermissionError = true
            Self.logger.error("Failed to create mouse CGEvent tap for Quit on Close")
            return
        }

        let source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, tap, 0)
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)

        mouseEventTap = tap
        mouseRunLoopSource = source
        CGEvent.tapEnable(tap: tap, enable: true)
        Self.logger.notice("Quit on Close mouse tap installed")
    }

    private func removeMouseEventTap() {
        if let tap = mouseEventTap {
            CGEvent.tapEnable(tap: tap, enable: false)
            CFMachPortInvalidate(tap)
            mouseEventTap = nil
        }
        if let source = mouseRunLoopSource {
            CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes)
            CFRunLoopSourceInvalidate(source)
            mouseRunLoopSource = nil
        }
    }

    private func installKeyEventTap() {
        guard keyEventTap == nil else { return }

        let eventMask = (1 << CGEventType.keyDown.rawValue)
        let refcon = UnsafeMutableRawPointer(Unmanaged.passUnretained(self).toOpaque())

        guard let tap = CGEvent.tapCreate(
            tap: .cgSessionEventTap,
            place: .headInsertEventTap,
            options: .listenOnly,
            eventsOfInterest: CGEventMask(eventMask),
            callback: { _, type, event, refcon -> Unmanaged<CGEvent>? in
                guard let refcon else { return Unmanaged.passUnretained(event) }
                let service = Unmanaged<QuitOnCloseService>.fromOpaque(refcon).takeUnretainedValue()
                let isDisabled = (type == .tapDisabledByTimeout || type == .tapDisabledByUserInput)
                if isDisabled {
                    MainActor.assumeIsolated {
                        service.reEnableKeyTap()
                    }
                } else if type == .keyDown {
                    let keyCode = event.getIntegerValueField(.keyboardEventKeycode)
                    let flags = event.flags
                    let chars = NSEvent(cgEvent: event)?.charactersIgnoringModifiers
                    if QuitOnCloseService.isCloseWindowShortcut(
                        keyCode: keyCode,
                        flags: flags,
                        charactersIgnoringModifiers: chars
                    ) {
                        MainActor.assumeIsolated {
                            service.handleCloseShortcutCGEvent()
                        }
                    }
                }
                return Unmanaged.passUnretained(event)
            },
            userInfo: refcon
        ) else {
            Self.logger.warning("Failed to create key CGEvent tap for Quit on Close shortcut detection")
            return
        }

        let source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, tap, 0)
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)

        keyEventTap = tap
        keyRunLoopSource = source
        CGEvent.tapEnable(tap: tap, enable: true)
        Self.logger.notice("Quit on Close keyboard tap installed")
    }

    private func removeKeyEventTap() {
        if let tap = keyEventTap {
            CGEvent.tapEnable(tap: tap, enable: false)
            CFMachPortInvalidate(tap)
            keyEventTap = nil
        }
        if let source = keyRunLoopSource {
            CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes)
            CFRunLoopSourceInvalidate(source)
            keyRunLoopSource = nil
        }
    }

    private func reEnableMouseTap() {
        if let tap = mouseEventTap {
            CGEvent.tapEnable(tap: tap, enable: true)
            Self.logger.warning("Re-enabled Quit on Close mouse tap after system disable")
        }
    }

    private func reEnableKeyTap() {
        if let tap = keyEventTap {
            CGEvent.tapEnable(tap: tap, enable: true)
            Self.logger.warning("Re-enabled Quit on Close keyboard tap after system disable")
        }
    }

    private func handleLeftMouseDownCGEvent(at location: CGPoint) {
        guard isEnabled, isMonitoring else { return }
        // Arm synchronously on the main run-loop turn so trackpad tap-to-click resolves
        // the window's close button before mouse-up closes or hides the window.
        handleLeftMouseDown(at: location)
    }

    private func handleLeftMouseUpCGEvent(at location: CGPoint) {
        guard isEnabled, isMonitoring else { return }
        let armedClose = armedCloseTarget
        let armedMenu = armedMenuCloseTarget
        armedCloseTarget = nil
        armedMenuCloseTarget = nil
        Task { @MainActor [weak self] in
            self?.handleLeftMouseUp(at: location, armedClose: armedClose, armedMenu: armedMenu)
        }
    }

    private func handleCloseShortcutCGEvent() {
        guard isEnabled, isMonitoring else { return }
        Task { @MainActor [weak self] in
            self?.handleCloseShortcutTriggered()
        }
    }

    private func handleLeftMouseDown(at point: CGPoint) {
        guard isEnabled, isMonitoring else {
            armedCloseTarget = nil
            armedMenuCloseTarget = nil
            return
        }

        if let target = resolveCloseButtonTarget(at: point) {
            armedCloseTarget = ArmedCloseTarget(
                pid: target.pid,
                windowElement: target.windowElement,
                point: point,
                frame: target.frame,
                preClickWindowCount: target.preClickWindowCount,
                wasHiddenBefore: target.wasHiddenBefore,
                timestamp: .now
            )
            armedMenuCloseTarget = nil
            Self.logger.debug("QuitOnClose armed close target for pid \(target.pid, privacy: .public)")
        } else {
            armedCloseTarget = nil
            if let menuPID = resolveCloseMenuItemPID(at: point) {
                armedMenuCloseTarget = ArmedMenuCloseTarget(pid: menuPID, timestamp: .now)
            } else {
                armedMenuCloseTarget = nil
            }
        }
    }

    private func handleLeftMouseUp(at point: CGPoint, armedClose: ArmedCloseTarget?, armedMenu: ArmedMenuCloseTarget?) {
        guard isEnabled, isMonitoring else { return }

        if let armed = armedClose, ContinuousClock.now - armed.timestamp <= .seconds(5) {
            let upTarget = resolveCloseButtonTarget(at: point)
            let matchesSameCloseButton = upTarget?.pid == armed.pid
            let withinCloseHitArea = Self.isReleasePointWithinCloseButton(
                point,
                armedPoint: armed.point,
                armedFrame: armed.frame
            )

            guard matchesSameCloseButton || withinCloseHitArea else { return }

            Self.logger.notice("QuitOnClose close button clicked for pid \(armed.pid, privacy: .public)")
            recentCloseIntents[armed.pid] = UserCloseIntent(
                source: .closeButtonClick,
                targetWindow: armed.windowElement,
                preCloseWindowCount: armed.preClickWindowCount,
                wasHiddenBefore: armed.wasHiddenBefore,
                timestamp: .now
            )
            scheduleVerifiedQuitCheck(for: armed.pid, delay: .milliseconds(180))
            return
        }

        // Handle File > Close menu item click (either click-open or click-drag-release).
        if let menuPID = resolveCloseMenuItemPID(at: point) ?? armedMenu.flatMap({
            ContinuousClock.now - $0.timestamp <= .seconds(10) ? $0.pid : nil
        }) {
            recordMenuOrShortcutCloseIntent(for: menuPID, source: .menuItem)
        }
    }

    private func handleCloseShortcutTriggered() {
        guard isEnabled, isMonitoring else { return }
        guard let frontmost = NSWorkspace.shared.frontmostApplication,
              isEligibleApp(frontmost) else {
            return
        }
        recordMenuOrShortcutCloseIntent(for: frontmost.processIdentifier, source: .keyboardShortcut)
    }

    private func recordMenuOrShortcutCloseIntent(for pid: pid_t, source: CloseTriggerSource) {
        guard let app = NSRunningApplication(processIdentifier: pid), isEligibleApp(app) else {
            return
        }

        let appElement = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(appElement, 0.25)
        let (query, _) = queryStandardWindows(of: appElement, targetWindow: nil)

        guard case .available(let count, _) = query, count >= 1 else {
            // Do not record close intent when AX fails or the app currently has no standard windows
            // (e.g. closing an About or Preferences dialog in a background/windowless app).
            return
        }

        recentCloseIntents[pid] = UserCloseIntent(
            source: source,
            targetWindow: nil,
            preCloseWindowCount: count,
            wasHiddenBefore: app.isHidden,
            timestamp: .now
        )
        scheduleVerifiedQuitCheck(for: pid, delay: .milliseconds(250))
    }

    nonisolated static func isReleasePointWithinCloseButton(
        _ releasePoint: CGPoint,
        armedPoint: CGPoint,
        armedFrame: CGRect?
    ) -> Bool {
        if let armedFrame {
            return armedFrame.insetBy(dx: -8, dy: -8).contains(releasePoint)
        }
        return hypot(releasePoint.x - armedPoint.x, releasePoint.y - armedPoint.y) <= 20
    }

    private func resolveCloseButtonTarget(at point: CGPoint) -> ResolvedCloseTarget? {
        var elementRef: AXUIElement?
        let result = AXUIElementCopyElementAtPosition(systemWideElement, Float(point.x), Float(point.y), &elementRef)
        guard result == .success, let hitElement = elementRef else {
            return nil
        }

        if let (closeButton, owningWindow) = matchingWindowCloseButton(from: hitElement) {
            var hitPID: pid_t = 0
            AXUIElementGetPid(closeButton, &hitPID)
            if let resolvedApp = resolveEligibleApp(forPID: hitPID) {
                let appElement = AXUIElementCreateApplication(resolvedApp.processIdentifier)
                AXUIElementSetMessagingTimeout(appElement, 0.12)
                let (query, _) = queryStandardWindows(of: appElement, targetWindow: owningWindow)
                let preCount: Int? = if case .available(let count, _) = query { count } else { nil }
                return ResolvedCloseTarget(
                    pid: resolvedApp.processIdentifier,
                    windowElement: owningWindow,
                    frame: frame(of: closeButton),
                    preClickWindowCount: preCount,
                    wasHiddenBefore: resolvedApp.isHidden
                )
            }
        }

        // Fallback for Electron / Chromium / custom-titlebar windows where AXUIElementCopyElementAtPosition
        // returns an overlaid AXGroup / AXWebArea inside the window instead of the native AXCloseButton.
        var hitPID: pid_t = 0
        AXUIElementGetPid(hitElement, &hitPID)
        guard let resolvedApp = resolveEligibleApp(forPID: hitPID) else {
            return nil
        }

        let targetPID = resolvedApp.processIdentifier
        if let (closeFrame, hitWindow) = closeButtonFrameContaining(point: point, hitElement: hitElement) {
            let appElement = AXUIElementCreateApplication(targetPID)
            AXUIElementSetMessagingTimeout(appElement, 0.12)
            let (query, _) = queryStandardWindows(of: appElement, targetWindow: hitWindow)
            let preCount: Int? = if case .available(let count, _) = query { count } else { nil }
            return ResolvedCloseTarget(
                pid: targetPID,
                windowElement: hitWindow,
                frame: closeFrame,
                preClickWindowCount: preCount,
                wasHiddenBefore: resolvedApp.isHidden
            )
        }

        return nil
    }

    private func resolveCloseMenuItemPID(at point: CGPoint) -> pid_t? {
        var elementRef: AXUIElement?
        let result = AXUIElementCopyElementAtPosition(systemWideElement, Float(point.x), Float(point.y), &elementRef)
        guard result == .success, let hitElement = elementRef else {
            return nil
        }

        var current: AXUIElement? = hitElement
        for _ in 0..<2 {
            guard let candidate = current else { break }
            if attributeString(candidate, kAXRoleAttribute) == (kAXMenuItemRole as String) {
                guard attributeBool(candidate, kAXEnabledAttribute) != false else { return nil }
                let cmdChar = attributeString(candidate, "AXMenuItemCmdChar")?.uppercased()
                let title = attributeString(candidate, kAXTitleAttribute) ?? ""
                let isCloseCommand = (cmdChar == "W") || title.localizedCaseInsensitiveContains("close")
                guard isCloseCommand else { return nil }

                var pid: pid_t = 0
                AXUIElementGetPid(candidate, &pid)
                if let app = resolveEligibleApp(forPID: pid) {
                    return app.processIdentifier
                }
                return nil
            }
            current = parentElement(of: candidate)
        }

        return nil
    }

    private func isEligibleApp(_ app: NSRunningApplication) -> Bool {
        guard !app.isTerminated,
              app.activationPolicy == .regular,
              let bundleID = app.bundleIdentifier,
              !bundleID.isEmpty,
              !isExcluded(bundleID: bundleID) else {
            return false
        }
        return true
    }

    private func resolveEligibleApp(forPID pid: pid_t) -> NSRunningApplication? {
        guard pid != 0,
              let directApp = NSRunningApplication(processIdentifier: pid),
              isEligibleApp(directApp) else {
            return nil
        }
        return directApp
    }

    private func closeButtonFrameContaining(point: CGPoint, hitElement: AXUIElement) -> (CGRect, AXUIElement)? {
        guard let hitWindow = enclosingWindow(of: hitElement) else {
            return nil
        }

        // Fast reject clicks well below the titlebar area to avoid extra AX IPC on normal window clicks.
        if let windowFrame = frame(of: hitWindow) {
            guard windowFrame.insetBy(dx: -2, dy: -2).contains(point),
                  point.y <= windowFrame.minY + 100 else {
                return nil
            }
        }

        guard inspectStandardWindow(hitWindow) == .standard,
              attributeBool(hitWindow, kAXModalAttribute) != true,
              let closeButton = attributeElement(hitWindow, kAXCloseButtonAttribute),
              attributeBool(closeButton, kAXEnabledAttribute) != false,
              let closeFrame = frame(of: closeButton),
              closeFrame.insetBy(dx: -2, dy: -2).contains(point) else {
            return nil
        }

        return (closeFrame, hitWindow)
    }

    private func enclosingWindow(of element: AXUIElement) -> AXUIElement? {
        if attributeString(element, kAXRoleAttribute) == (kAXWindowRole as String) {
            return element
        }
        if let window = attributeElement(element, kAXWindowAttribute) {
            return window
        }

        var walker: AXUIElement? = parentElement(of: element)
        for _ in 0..<12 {
            guard let node = walker else { break }
            if attributeString(node, kAXRoleAttribute) == (kAXWindowRole as String) {
                return node
            }
            walker = parentElement(of: node)
        }
        return nil
    }

    private func matchingWindowCloseButton(from hitElement: AXUIElement) -> (AXUIElement, AXUIElement)? {
        var current: AXUIElement? = hitElement

        for _ in 0..<3 {
            guard let candidate = current else { break }

            if attributeString(candidate, kAXSubroleAttribute) == (kAXCloseButtonSubrole as String),
               attributeBool(candidate, kAXEnabledAttribute) != false,
               let owningWindow = verifiedOwningStandardWindow(forCloseButton: candidate) {
                return (candidate, owningWindow)
            }

            current = parentElement(of: candidate)
        }

        return nil
    }

    private func verifiedOwningStandardWindow(forCloseButton button: AXUIElement) -> AXUIElement? {
        var walker: AXUIElement? = parentElement(of: button)
        var owningWindow: AXUIElement?

        for _ in 0..<12 {
            guard let node = walker else { break }
            let role = attributeString(node, kAXRoleAttribute)

            if let role, Self.nonWindowAncestorRoles.contains(role) {
                return nil
            }

            if role == (kAXWindowRole as String) {
                owningWindow = node
                break
            }

            walker = parentElement(of: node)
        }

        if owningWindow == nil {
            owningWindow = attributeElement(button, kAXWindowAttribute)
        }

        guard let window = owningWindow,
              inspectStandardWindow(window) == .standard,
              attributeBool(window, kAXModalAttribute) != true else {
            return nil
        }

        if let windowCloseButton = attributeElement(window, kAXCloseButtonAttribute) {
            return CFEqual(windowCloseButton, button) ? window : nil
        }

        let directParentRole = parentElement(of: button).flatMap { attributeString($0, kAXRoleAttribute) }
        guard directParentRole == (kAXWindowRole as String) || directParentRole == "AXTitleBar" else {
            return nil
        }

        return window
    }

    // MARK: - AXObserver Attachment (Targeted Standard Window Tracking)

    private func attach(_ app: NSRunningApplication) {
        guard isEligibleApp(app) else { return }
        let pid = app.processIdentifier
        guard observers[pid] == nil else { return }

        var observerRef: AXObserver?
        guard AXObserverCreate(
            pid,
            { (observer, element, notification, refcon) in
                guard let refcon else { return }
                let service = Unmanaged<QuitOnCloseService>.fromOpaque(refcon).takeUnretainedValue()
                Task { @MainActor [weak service] in
                    service?.handleAXNotification(observer: observer, element: element, notification: notification as String)
                }
            },
            &observerRef
        ) == .success,
        let observer = observerRef else { return }

        let refcon = Unmanaged.passUnretained(self).toOpaque()
        let appElement = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(appElement, 0.35)

        for notification in Self.appNotifications {
            AXObserverAddNotification(observer, appElement, notification as CFString, refcon)
        }

        CFRunLoopAddSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(observer), .commonModes)
        observers[pid] = observer

        refreshWindows(pid: pid, observer: observer)
    }

    private func detach(pid: pid_t) {
        if let observer = observers.removeValue(forKey: pid) {
            let appElement = AXUIElementCreateApplication(pid)
            for notification in Self.appNotifications {
                AXObserverRemoveNotification(observer, appElement, notification as CFString)
            }
            let source = AXObserverGetRunLoopSource(observer)
            CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes)
            CFRunLoopSourceInvalidate(source)
        }
        trackedWindows.removeValue(forKey: pid)
        pendingChecks.removeValue(forKey: pid)?.cancel()
        recentCloseIntents.removeValue(forKey: pid)
    }

    private func refreshWindows(pid: pid_t, observer: AXObserver) {
        let appElement = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(appElement, 0.35)

        let (query, windows) = queryStandardWindows(of: appElement, targetWindow: nil)
        guard case .available = query else { return }

        for window in windows {
            trackStandardWindow(window, pid: pid, observer: observer)
        }
    }

    private func trackStandardWindow(_ window: AXUIElement, pid: pid_t, observer: AXObserver) {
        var existing = trackedWindows[pid] ?? []
        guard !existing.contains(where: { CFEqual($0, window) }) else { return }

        let refcon = Unmanaged.passUnretained(self).toOpaque()
        AXObserverAddNotification(observer, window, kAXUIElementDestroyedNotification as CFString, refcon)
        existing.append(window)
        trackedWindows[pid] = existing
    }

    func handleAXNotification(observer: AXObserver, element: AXUIElement, notification: String) {
        guard isEnabled, isMonitoring else { return }

        var pid: pid_t = 0
        AXUIElementGetPid(element, &pid)
        if pid == 0 {
            pid = observers.first(where: { CFEqual($0.value, observer) })?.key ?? 0
        }
        guard pid != 0, observers[pid] != nil else { return }

        if notification == (kAXWindowCreatedNotification as String) {
            pendingChecks.removeValue(forKey: pid)?.cancel()
            if inspectStandardWindow(element) == .standard {
                trackStandardWindow(element, pid: pid, observer: observer)
            } else {
                refreshWindows(pid: pid, observer: observer)
            }
            return
        }

        if notification == (kAXUIElementDestroyedNotification as String) {
            guard var windows = trackedWindows[pid],
                  let matchIndex = windows.firstIndex(where: { CFEqual($0, element) }) else {
                return
            }
            windows.remove(at: matchIndex)
            trackedWindows[pid] = windows

            // Only proceed if a user-initiated close action is active for this app.
            guard activeCloseIntent(for: pid) != nil else {
                return
            }
            scheduleVerifiedQuitCheck(for: pid, delay: .milliseconds(180))
            return
        }

        if notification == (kAXMainWindowChangedNotification as String)
            || notification == (kAXFocusedWindowChangedNotification as String) {
            // Focus/main window changes are only inspected when paired with an explicit user close intent
            // (for example, apps that hide/orderOut their last window on ⌘W instead of destroying it).
            guard activeCloseIntent(for: pid) != nil else {
                return
            }
            scheduleVerifiedQuitCheck(for: pid, delay: .milliseconds(180))
        }
    }

    private func activeCloseIntent(for pid: pid_t) -> UserCloseIntent? {
        guard let intent = recentCloseIntents[pid] else { return nil }
        if ContinuousClock.now - intent.timestamp <= Self.closeIntentTTL {
            return intent
        }
        recentCloseIntents.removeValue(forKey: pid)
        return nil
    }

    private func scheduleVerifiedQuitCheck(for pid: pid_t, delay: Duration) {
        pendingChecks.removeValue(forKey: pid)?.cancel()

        pendingChecks[pid] = Task { @MainActor [weak self] in
            try? await Task.sleep(for: delay)
            guard !Task.isCancelled, let self, self.isEnabled, self.isMonitoring else { return }
            self.pendingChecks.removeValue(forKey: pid)
            self.performVerifiedQuitCheck(for: pid)
        }
    }

    private func performVerifiedQuitCheck(for pid: pid_t) {
        guard let intent = activeCloseIntent(for: pid) else { return }

        guard let app = NSRunningApplication(processIdentifier: pid), !app.isTerminated else {
            detach(pid: pid)
            return
        }

        guard isEligibleApp(app) else {
            detach(pid: pid)
            return
        }

        let hasModalOrSheet = hasBlockingModalDialogOrSheet(pid: pid)
        let appElement = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(appElement, 0.35)
        let (windowQuery, _) = queryStandardWindows(of: appElement, targetWindow: intent.targetWindow)

        guard Self.shouldTerminateApp(
            isEnabled: isEnabled,
            isMonitoring: isMonitoring,
            isExcluded: isExcluded(bundleID: app.bundleIdentifier ?? ""),
            isRegularApp: app.activationPolicy == .regular,
            isTerminated: app.isTerminated,
            hasBlockingModalOrSheet: hasModalOrSheet,
            trigger: intent.source,
            wasHiddenBefore: intent.wasHiddenBefore,
            isHiddenNow: app.isHidden,
            preCloseWindowCount: intent.preCloseWindowCount,
            windowQuery: windowQuery
        ) else {
            if intent.source == .closeButtonClick,
               case .available(let count, let containsTarget) = windowQuery,
               count > 0, !containsTarget {
                // Target window closed while other standard windows remain open; consume this click intent.
                recentCloseIntents.removeValue(forKey: pid)
            }
            return
        }

        recentCloseIntents.removeValue(forKey: pid)
        let appName = app.localizedName ?? "\(pid)"
        Self.logger.notice("QuitOnClose gracefully terminating \(appName, privacy: .public) (pid \(pid, privacy: .public))")
        // Use graceful NSRunningApplication.terminate() only; never forceTerminate or SIGKILL,
        // so apps can prompt to save unsaved documents or finish critical work cleanly.
        let accepted = app.terminate()
        if !accepted {
            Self.logger.notice("QuitOnClose respected termination deferral/cancel from \(appName, privacy: .public)")
        }
    }

    // MARK: - Process Path Helper

    nonisolated static func isProcessPath(_ path: String, insideAppBundlePath bundlePath: String) -> Bool {
        guard !path.isEmpty,
              bundlePath.hasSuffix(".app"),
              !bundlePath.hasPrefix("/System/") else {
            return false
        }
        let normalizedPrefix = bundlePath.hasSuffix("/") ? bundlePath : bundlePath + "/"
        return path.hasPrefix(normalizedPrefix)
    }

    // MARK: - App Notifications

    @objc private func handleAppLaunched(_ notification: Notification) {
        guard isEnabled, isMonitoring else { return }
        guard let app = notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication else { return }
        attach(app)
    }

    @objc private func handleAppActivated(_ notification: Notification) {
        guard isEnabled, isMonitoring else { return }
        guard let app = notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication else { return }
        attach(app)
        let pid = app.processIdentifier
        if let observer = observers[pid] {
            refreshWindows(pid: pid, observer: observer)
        }
    }

    @objc private func handleAppTerminated(_ notification: Notification) {
        guard let app = notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication else { return }
        detach(pid: app.processIdentifier)
    }

    // MARK: - Window & Accessibility Inspection

    private func queryStandardWindows(
        of appElement: AXUIElement,
        targetWindow: AXUIElement?
    ) -> (result: WindowQueryResult, elements: [AXUIElement]) {
        var windowsRef: CFTypeRef?
        let axResult = AXUIElementCopyAttributeValue(appElement, kAXWindowsAttribute as CFString, &windowsRef)
        guard axResult == .success, let windows = windowsRef as? [AXUIElement] else {
            return (.unavailable, [])
        }

        var standard: [AXUIElement] = []
        for window in windows {
            switch inspectStandardWindow(window) {
            case .standard:
                standard.append(window)
            case .nonStandard:
                continue
            case .unavailable:
                return (.unavailable, [])
            }
        }

        let containsTarget = targetWindow.map { target in
            standard.contains { CFEqual($0, target) }
        } ?? false

        return (.available(standardWindowCount: standard.count, containsTargetWindow: containsTarget), standard)
    }

    private func inspectStandardWindow(_ window: AXUIElement) -> WindowInspection {
        var roleRef: CFTypeRef?
        let roleResult = AXUIElementCopyAttributeValue(window, kAXRoleAttribute as CFString, &roleRef)
        if roleResult == .cannotComplete || roleResult == .apiDisabled {
            return .unavailable
        }
        guard roleResult == .success, let role = roleRef as? String, role == (kAXWindowRole as String) else {
            return .nonStandard
        }

        var subroleRef: CFTypeRef?
        let subroleResult = AXUIElementCopyAttributeValue(window, kAXSubroleAttribute as CFString, &subroleRef)
        if subroleResult == .cannotComplete || subroleResult == .apiDisabled {
            return .unavailable
        }
        guard subroleResult == .success, let subrole = subroleRef as? String else {
            return .nonStandard
        }

        let isStandard = subrole == (kAXStandardWindowSubrole as String) || subrole == "AXFullScreenWindow"
        return isStandard ? .standard : .nonStandard
    }

    private func hasBlockingModalDialogOrSheet(pid: pid_t) -> Bool {
        let appElement = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(appElement, 0.25)

        var windowsRef: CFTypeRef?
        let result = AXUIElementCopyAttributeValue(appElement, kAXWindowsAttribute as CFString, &windowsRef)
        if result == .cannotComplete || result == .apiDisabled {
            // Fail closed when AX cannot inspect dialogs.
            return true
        }
        guard result == .success, let windows = windowsRef as? [AXUIElement] else {
            return false
        }

        for window in windows {
            if attributeBool(window, kAXModalAttribute) == true {
                return true
            }

            var childrenRef: CFTypeRef?
            if AXUIElementCopyAttributeValue(window, kAXChildrenAttribute as CFString, &childrenRef) == .success,
               let children = childrenRef as? [AXUIElement] {
                for child in children {
                    if attributeString(child, kAXRoleAttribute) == (kAXSheetRole as String) {
                        return true
                    }
                }
            }
        }

        return false
    }

    private func parentElement(of element: AXUIElement) -> AXUIElement? {
        attributeElement(element, kAXParentAttribute)
    }

    private func attributeElement(_ element: AXUIElement, _ attribute: String) -> AXUIElement? {
        var valueRef: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, attribute as CFString, &valueRef) == .success,
              let valueRef,
              CFGetTypeID(valueRef) == AXUIElementGetTypeID() else {
            return nil
        }
        return unsafeDowncast(valueRef, to: AXUIElement.self)
    }

    private func attributeBool(_ element: AXUIElement, _ attribute: String) -> Bool? {
        var valueRef: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, attribute as CFString, &valueRef) == .success else {
            return nil
        }
        return valueRef as? Bool
    }

    private func attributeString(_ element: AXUIElement, _ attribute: String) -> String? {
        var valueRef: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, attribute as CFString, &valueRef) == .success else {
            return nil
        }
        return valueRef as? String
    }

    private func frame(of element: AXUIElement) -> CGRect? {
        var posRef: CFTypeRef?
        var sizeRef: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, kAXPositionAttribute as CFString, &posRef) == .success,
              AXUIElementCopyAttributeValue(element, kAXSizeAttribute as CFString, &sizeRef) == .success,
              let posRef,
              let sizeRef,
              CFGetTypeID(posRef) == AXValueGetTypeID(),
              CFGetTypeID(sizeRef) == AXValueGetTypeID() else {
            return nil
        }

        let posValue = unsafeDowncast(posRef, to: AXValue.self)
        let sizeValue = unsafeDowncast(sizeRef, to: AXValue.self)
        var origin = CGPoint.zero
        var size = CGSize.zero
        guard AXValueGetValue(posValue, .cgPoint, &origin),
              AXValueGetValue(sizeValue, .cgSize, &size) else {
            return nil
        }
        return CGRect(origin: origin, size: size)
    }
}
