import AppKit
import ApplicationServices
import Combine
import CoreGraphics
import Darwin
import Foundation
import os.log

@MainActor
final class QuitOnCloseService: ObservableObject {
    private static let logger = Logger(subsystem: Bundle.main.bundleIdentifier ?? "NewNet", category: "QuitOnClose")
    static let enabledDefaultsKey = "settings.quitOnCloseEnabled"
    static let exceptionsDefaultsKey = "settings.autoQuitExceptions"

    private struct ArmedCloseTarget {
        let pid: pid_t
        let point: CGPoint
        let frame: CGRect?
        let timestamp: ContinuousClock.Instant
    }

    private struct ResolvedCloseTarget {
        let pid: pid_t
        let frame: CGRect?
    }

    private enum TerminationTrigger {
        case closeButtonClick
        case lastWindowClosed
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
    private var eligiblePIDs: Set<pid_t> = []
    private var hadWindows: Set<pid_t> = []
    private var observers: [pid_t: AXObserver] = [:]
    private var pendingChecks: [pid_t: DispatchWorkItem] = [:]
    private var terminationTasks: [pid_t: Task<Void, Never>] = [:]
    private var intentionallyQuitBundlePaths: [pid_t: String] = [:]
    private var eventTap: CFMachPort?
    private var runLoopSource: CFRunLoopSource?
    private var armedCloseTarget: ArmedCloseTarget?
    private var isMonitoring: Bool = false
    private var cancellables: Set<AnyCancellable> = []

    private lazy var systemWideElement: AXUIElement = {
        let element = AXUIElementCreateSystemWide()
        AXUIElementSetMessagingTimeout(element, 0.08)
        return element
    }()

    // System apps that should never be auto-quit
    private static let defaultExcludedBundleIDs: Set<String> = [
        "com.apple.finder",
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

    private static let supportedWindowSubroles: Set<String> = [
        kAXStandardWindowSubrole as String,
        "AXFullScreenWindow",
        kAXDialogSubrole as String
    ]

    private static let appNotifications = [
        kAXWindowCreatedNotification,
        kAXUIElementDestroyedNotification,
        kAXMainWindowChangedNotification,
        kAXFocusedWindowChangedNotification,
        kAXApplicationHiddenNotification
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
            selector: #selector(handleAppDeactivated(_:)),
            name: NSWorkspace.didDeactivateApplicationNotification,
            object: nil
        )
        center.addObserver(
            self,
            selector: #selector(handleAppTerminated(_:)),
            name: NSWorkspace.didTerminateApplicationNotification,
            object: nil
        )

        installMouseEventTap()

        for app in NSWorkspace.shared.runningApplications where app.activationPolicy == .regular {
            attach(app)
        }

        Self.logger.notice("Quit on Close monitoring started")
    }

    func stopMonitoring() {
        guard isMonitoring || eventTap != nil || runLoopSource != nil else { return }
        isMonitoring = false

        let center = NSWorkspace.shared.notificationCenter
        center.removeObserver(self, name: NSWorkspace.didLaunchApplicationNotification, object: nil)
        center.removeObserver(self, name: NSWorkspace.didActivateApplicationNotification, object: nil)
        center.removeObserver(self, name: NSWorkspace.didDeactivateApplicationNotification, object: nil)
        center.removeObserver(self, name: NSWorkspace.didTerminateApplicationNotification, object: nil)

        removeMouseEventTap()

        for pid in Array(observers.keys) {
            detach(pid: pid)
        }
        observers.removeAll()
        pendingChecks.values.forEach { $0.cancel() }
        pendingChecks.removeAll()
        terminationTasks.values.forEach { $0.cancel() }
        terminationTasks.removeAll()
        intentionallyQuitBundlePaths.removeAll()
        armedCloseTarget = nil
        eligiblePIDs.removeAll()
        hadWindows.removeAll()

        Self.logger.notice("Quit on Close monitoring stopped")
    }

    // MARK: - Global Close-Button Click Tap

    private func installMouseEventTap() {
        guard eventTap == nil else { return }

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
                return service.handleCGEvent(type: type, event: event)
            },
            userInfo: refcon
        ) else {
            hasPermissionError = true
            Self.logger.error("Failed to create CGEvent tap for Quit on Close")
            return
        }

        let source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, tap, 0)
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)

        eventTap = tap
        runLoopSource = source
        CGEvent.tapEnable(tap: tap, enable: true)
        Self.logger.notice("Quit on Close mouse tap installed")
    }

    private func removeMouseEventTap() {
        if let tap = eventTap {
            CGEvent.tapEnable(tap: tap, enable: false)
        }
        if let source = runLoopSource {
            CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes)
            runLoopSource = nil
        }
        eventTap = nil
    }

    private func handleCGEvent(type: CGEventType, event: CGEvent) -> Unmanaged<CGEvent>? {
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            if let tap = eventTap {
                CGEvent.tapEnable(tap: tap, enable: true)
                Self.logger.warning("Re-enabled Quit on Close mouse tap after system disable")
            }
            return Unmanaged.passUnretained(event)
        }

        guard isEnabled, isMonitoring else {
            return Unmanaged.passUnretained(event)
        }

        let location = event.location
        if type == .leftMouseDown {
            // Arm synchronously on the main run-loop turn so trackpad tap-to-click resolves
            // the window's close button before mouse-up closes or hides the window.
            handleLeftMouseDown(at: location)
        } else if type == .leftMouseUp {
            let armedSnapshot = armedCloseTarget
            armedCloseTarget = nil
            Task { @MainActor [weak self] in
                self?.handleLeftMouseUp(at: location, armed: armedSnapshot)
            }
        }

        return Unmanaged.passUnretained(event)
    }

    private func handleLeftMouseDown(at point: CGPoint) {
        guard isEnabled, isMonitoring else {
            armedCloseTarget = nil
            return
        }

        if let target = resolveCloseButtonTarget(at: point) {
            armedCloseTarget = ArmedCloseTarget(
                pid: target.pid,
                point: point,
                frame: target.frame,
                timestamp: .now
            )
            Self.logger.debug("QuitOnClose armed close target for pid \(target.pid, privacy: .public)")
        } else {
            armedCloseTarget = nil
        }
    }

    private func handleLeftMouseUp(at point: CGPoint, armed: ArmedCloseTarget?) {
        guard isEnabled, isMonitoring, let armed else { return }
        guard ContinuousClock.now - armed.timestamp <= .seconds(5) else { return }

        let upTarget = resolveCloseButtonTarget(at: point)
        let matchesSameCloseButton = upTarget?.pid == armed.pid
        let withinCloseHitArea = Self.isReleasePointWithinCloseButton(
            point,
            armedPoint: armed.point,
            armedFrame: armed.frame
        )

        guard matchesSameCloseButton || withinCloseHitArea else { return }

        Self.logger.notice("QuitOnClose close button clicked for pid \(armed.pid, privacy: .public)")
        scheduleTermination(for: armed.pid, trigger: .closeButtonClick)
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

        if let closeButton = matchingWindowCloseButton(from: hitElement) {
            var hitPID: pid_t = 0
            AXUIElementGetPid(closeButton, &hitPID)
            if let resolvedApp = resolveEligibleApp(forPID: hitPID) {
                eligiblePIDs.insert(resolvedApp.processIdentifier)
                return ResolvedCloseTarget(pid: resolvedApp.processIdentifier, frame: frame(of: closeButton))
            }
        }

        // Fallback for Electron / Chromium / custom-titlebar windows where AXUIElementCopyElementAtPosition
        // returns an overlaid AXGroup / AXWebArea instead of the window's native AXCloseButton.
        var hitPID: pid_t = 0
        AXUIElementGetPid(hitElement, &hitPID)
        guard let resolvedApp = resolveEligibleApp(forPID: hitPID) else {
            return nil
        }

        let targetPID = resolvedApp.processIdentifier
        if let closeFrame = closeButtonFrameContaining(point: point, onAppPID: targetPID, hitElement: hitElement) {
            eligiblePIDs.insert(targetPID)
            return ResolvedCloseTarget(pid: targetPID, frame: closeFrame)
        }

        return nil
    }

    private func resolveEligibleApp(forPID pid: pid_t) -> NSRunningApplication? {
        guard pid != 0 else { return nil }

        if let directApp = NSRunningApplication(processIdentifier: pid), !directApp.isTerminated {
            let bundleID = directApp.bundleIdentifier ?? ""
            if !isExcluded(bundleID: bundleID) && (directApp.activationPolicy == .regular || eligiblePIDs.contains(pid)) {
                return directApp
            }

            if let exePath = directApp.executableURL?.path {
                for regularApp in NSWorkspace.shared.runningApplications where regularApp.activationPolicy == .regular && !regularApp.isTerminated {
                    guard let bundlePath = regularApp.bundleURL?.path,
                          !isExcluded(bundleID: regularApp.bundleIdentifier ?? ""),
                          Self.isProcessPath(exePath, insideAppBundlePath: bundlePath) else {
                        continue
                    }
                    return regularApp
                }
            }
        }

        return nil
    }

    private func closeButtonFrameContaining(point: CGPoint, onAppPID pid: pid_t, hitElement: AXUIElement) -> CGRect? {
        var windowsToInspect: [AXUIElement] = []

        if let hitWindow = enclosingWindow(of: hitElement) {
            windowsToInspect.append(hitWindow)
        }

        let appElement = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(appElement, 0.08)
        var windowsRef: CFTypeRef?
        if AXUIElementCopyAttributeValue(appElement, kAXWindowsAttribute as CFString, &windowsRef) == .success,
           let allWindows = windowsRef as? [AXUIElement] {
            for window in allWindows where !windowsToInspect.contains(where: { CFEqual($0, window) }) {
                windowsToInspect.append(window)
            }
        }

        for window in windowsToInspect {
            if let windowFrame = frame(of: window), !windowFrame.insetBy(dx: -4, dy: -4).contains(point) {
                continue
            }

            guard let closeButton = attributeElement(window, kAXCloseButtonAttribute),
                  let closeFrame = frame(of: closeButton),
                  closeFrame.insetBy(dx: -6, dy: -6).contains(point) else {
                continue
            }
            return closeFrame
        }

        return nil
    }

    private func enclosingWindow(of element: AXUIElement) -> AXUIElement? {
        if let window = attributeElement(element, kAXWindowAttribute) {
            return window
        }

        var walker: AXUIElement? = element
        for _ in 0..<12 {
            guard let node = walker else { break }
            if attributeString(node, kAXRoleAttribute) == (kAXWindowRole as String) {
                return node
            }
            walker = parentElement(of: node)
        }
        return nil
    }

    private func matchingWindowCloseButton(from hitElement: AXUIElement) -> AXUIElement? {
        var current: AXUIElement? = hitElement

        for _ in 0..<4 {
            guard let candidate = current else { break }

            if attributeString(candidate, kAXSubroleAttribute) == (kAXCloseButtonSubrole as String),
               isVerifiedWindowCloseButton(candidate) {
                return candidate
            }

            current = parentElement(of: candidate)
        }

        return nil
    }

    private func isVerifiedWindowCloseButton(_ button: AXUIElement) -> Bool {
        var walker: AXUIElement? = parentElement(of: button)
        var owningWindow: AXUIElement?

        for _ in 0..<12 {
            guard let node = walker else { break }
            let role = attributeString(node, kAXRoleAttribute)

            if let role, Self.nonWindowAncestorRoles.contains(role) {
                return false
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

        guard let window = owningWindow else { return false }

        if let windowCloseButton = attributeElement(window, kAXCloseButtonAttribute),
           CFEqual(windowCloseButton, button) {
            return true
        }

        let directParentRole = parentElement(of: button).flatMap { attributeString($0, kAXRoleAttribute) }
        guard directParentRole == (kAXWindowRole as String)
                || directParentRole == (kAXToolbarRole as String)
                || directParentRole == "AXTitleBar"
                || directParentRole == (kAXGroupRole as String)
                || directParentRole == (kAXSplitGroupRole as String) else {
            return false
        }

        if let subrole = attributeString(window, kAXSubroleAttribute) {
            return Self.supportedWindowSubroles.contains(subrole)
        }

        return true
    }

    // MARK: - AXObserver Attachment (⌘W / Background Hide Fallback)

    private func attach(_ app: NSRunningApplication) {
        let pid = app.processIdentifier
        let bundleID = app.bundleIdentifier ?? ""

        guard app.activationPolicy == .regular || eligiblePIDs.contains(pid) else { return }
        guard !isExcluded(bundleID: bundleID) else { return }
        eligiblePIDs.insert(pid)

        guard observers[pid] == nil else { return }

        var observerRef: AXObserver?
        guard AXObserverCreate(
            pid,
            { (observer, element, notification, refcon) in
                guard let refcon else { return }
                let service = Unmanaged<QuitOnCloseService>.fromOpaque(refcon).takeUnretainedValue()
                Task { @MainActor in
                    service.handleAXNotification(observer: observer, element: element, notification: notification as String)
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
        if let observer = observers[pid] {
            CFRunLoopRemoveSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(observer), .commonModes)
        }
        observers.removeValue(forKey: pid)
        hadWindows.remove(pid)
        eligiblePIDs.remove(pid)
        pendingChecks[pid]?.cancel()
        pendingChecks.removeValue(forKey: pid)
    }

    private func refreshWindows(pid: pid_t, observer: AXObserver) {
        let refcon = Unmanaged.passUnretained(self).toOpaque()
        let appElement = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(appElement, 0.35)

        let windows = standardWindows(of: appElement)
        if !windows.isEmpty {
            hadWindows.insert(pid)
        }

        for window in windows {
            AXObserverAddNotification(observer, window, kAXUIElementDestroyedNotification as CFString, refcon)
        }
    }

    func handleAXNotification(observer: AXObserver, element: AXUIElement, notification: String) {
        var pid: pid_t = 0
        AXUIElementGetPid(element, &pid)
        if pid == 0 {
            pid = observers.first(where: { CFEqual($0.value, observer) })?.key ?? 0
        }
        guard pid != 0 else { return }

        if notification == (kAXWindowCreatedNotification as String) {
            hadWindows.insert(pid)
            pendingChecks[pid]?.cancel()
            pendingChecks.removeValue(forKey: pid)
            refreshWindows(pid: pid, observer: observer)
            return
        }

        if notification == (kAXUIElementDestroyedNotification as String) {
            let role = attributeString(element, kAXRoleAttribute)
            if role == nil || role == (kAXWindowRole as String) {
                guard hadWindows.contains(pid) else { return }
                scheduleQuitCheck(pid: pid, delay: 0.08)
            }
            return
        }

        if notification == (kAXMainWindowChangedNotification as String)
            || notification == (kAXFocusedWindowChangedNotification as String)
            || notification == (kAXApplicationHiddenNotification as String) {
            let appElement = AXUIElementCreateApplication(pid)
            AXUIElementSetMessagingTimeout(appElement, 0.25)
            if !standardWindows(of: appElement).isEmpty {
                hadWindows.insert(pid)
            } else if hadWindows.contains(pid) {
                scheduleQuitCheck(pid: pid, delay: 0.12)
            }
        }
    }

    private func scheduleQuitCheck(pid: pid_t, delay: TimeInterval) {
        pendingChecks[pid]?.cancel()

        let workItem = DispatchWorkItem { [weak self] in
            Task { @MainActor [weak self] in
                guard let self, self.isMonitoring else { return }
                self.performLastWindowQuitCheck(pid: pid)
            }
        }
        pendingChecks[pid] = workItem
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: workItem)
    }

    private func performLastWindowQuitCheck(pid: pid_t) {
        pendingChecks.removeValue(forKey: pid)
        guard terminationTasks[pid] == nil else { return }

        guard let app = NSRunningApplication(processIdentifier: pid), !app.isTerminated else {
            detach(pid: pid)
            return
        }

        guard app.activationPolicy == .regular || eligiblePIDs.contains(pid) else {
            detach(pid: pid)
            return
        }

        // Preserve standard macOS ⌘H Hide behavior; explicit close-button clicks use .closeButtonClick.
        guard !app.isHidden else { return }

        let bundleID = app.bundleIdentifier ?? ""
        guard !isExcluded(bundleID: bundleID) else { return }

        let appElement = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(appElement, 0.35)
        let windows = standardWindows(of: appElement)

        if (windows.isEmpty && hadWindows.contains(pid)) || (app.activationPolicy != .regular && eligiblePIDs.contains(pid)) {
            Self.logger.notice("QuitOnClose last-window/background check terminating \(app.localizedName ?? "\(pid)", privacy: .public)")
            scheduleTermination(for: pid, trigger: .lastWindowClosed)
        }
    }

    // MARK: - Complete Termination (No Background Processes)

    private func scheduleTermination(for pid: pid_t, trigger: TerminationTrigger) {
        terminationTasks[pid]?.cancel()

        terminationTasks[pid] = Task { @MainActor [weak self] in
            guard let self else { return }
            defer {
                self.terminationTasks.removeValue(forKey: pid)
            }

            if trigger == .closeButtonClick {
                try? await Task.sleep(for: .milliseconds(140))
            }

            guard !Task.isCancelled, self.isEnabled, self.isMonitoring else { return }
            guard let app = NSRunningApplication(processIdentifier: pid) else {
                self.detach(pid: pid)
                return
            }

            let bundleID = app.bundleIdentifier ?? ""
            guard !self.isExcluded(bundleID: bundleID) else { return }
            guard app.activationPolicy == .regular || self.eligiblePIDs.contains(pid) else { return }

            let bundleURL = app.bundleURL
            let bundlePath = bundleURL?.path
            let appName = app.localizedName ?? "\(pid)"

            if !app.isTerminated {
                if self.hasBlockingModalDialogOrSheet(pid: pid) {
                    Self.logger.notice("QuitOnClose deferring quit for \(appName, privacy: .public) due to open modal sheet or dialog")
                    return
                }

                if let bundlePath {
                    self.intentionallyQuitBundlePaths[pid] = bundlePath
                }

                Self.logger.notice("QuitOnClose terminating \(appName, privacy: .public) (pid \(pid, privacy: .public))")
                let acceptedTerminate = app.terminate()
                self.terminateMatchingRunningApps(bundleID: bundleID, bundleURL: bundleURL, primaryPID: pid, force: false)

                let waitMs = acceptedTerminate ? 800 : 350
                try? await Task.sleep(for: .milliseconds(waitMs))
                guard !Task.isCancelled else { return }

                if !app.isTerminated {
                    if self.hasBlockingModalDialogOrSheet(pid: pid) {
                        self.intentionallyQuitBundlePaths.removeValue(forKey: pid)
                        Self.logger.notice("QuitOnClose respecting confirmation sheet or dialog for \(appName, privacy: .public)")
                        return
                    }

                    Self.logger.notice("QuitOnClose force terminating \(appName, privacy: .public) (pid \(pid, privacy: .public))")
                    _ = app.forceTerminate()
                }

                self.terminateMatchingRunningApps(bundleID: bundleID, bundleURL: bundleURL, primaryPID: pid, force: true)
            }

            self.detach(pid: pid)

            if let pathToClean = self.intentionallyQuitBundlePaths.removeValue(forKey: pid) ?? bundlePath {
                Self.scheduleOrphanedProcessCleanup(bundlePath: pathToClean)
            }
        }
    }

    private func terminateMatchingRunningApps(bundleID: String, bundleURL: URL?, primaryPID: pid_t, force: Bool) {
        var candidates: [NSRunningApplication] = []
        if !bundleID.isEmpty {
            candidates.append(contentsOf: NSRunningApplication.runningApplications(withBundleIdentifier: bundleID))
        }
        if let bundlePath = bundleURL?.path {
            for running in NSWorkspace.shared.runningApplications {
                if let exePath = running.executableURL?.path,
                   Self.isProcessPath(exePath, insideAppBundlePath: bundlePath) {
                    candidates.append(running)
                }
            }
        }

        var seenPIDs: Set<pid_t> = [primaryPID, ProcessInfo.processInfo.processIdentifier]
        for candidate in candidates {
            let candidatePID = candidate.processIdentifier
            guard seenPIDs.insert(candidatePID).inserted, !candidate.isTerminated else { continue }
            let candidateBundleID = candidate.bundleIdentifier ?? ""
            guard !isExcluded(bundleID: candidateBundleID) else { continue }
            _ = force ? candidate.forceTerminate() : candidate.terminate()
        }
    }

    nonisolated static func isProcessPath(_ path: String, insideAppBundlePath bundlePath: String) -> Bool {
        guard !path.isEmpty,
              bundlePath.hasSuffix(".app"),
              !bundlePath.hasPrefix("/System/") else {
            return false
        }
        let normalizedPrefix = bundlePath.hasSuffix("/") ? bundlePath : bundlePath + "/"
        return path.hasPrefix(normalizedPrefix)
    }

    nonisolated private static func scheduleOrphanedProcessCleanup(bundlePath: String) {
        guard bundlePath.hasSuffix(".app"), !bundlePath.hasPrefix("/System/") else { return }
        let selfPID = ProcessInfo.processInfo.processIdentifier
        Task.detached(priority: .utility) {
            try? await Task.sleep(for: .milliseconds(250))
            await terminateOrphanedBundleProcesses(bundlePath: bundlePath, excludedPIDs: [selfPID])
        }
    }

    @concurrent
    nonisolated private static func terminateOrphanedBundleProcesses(bundlePath: String, excludedPIDs: Set<pid_t>) async {
        guard bundlePath.hasSuffix(".app"), !bundlePath.hasPrefix("/System/") else { return }

        let targetUID = getuid()
        let matchingPIDs = findProcesses(insideAppBundlePath: bundlePath, ownerUID: targetUID, excludedPIDs: excludedPIDs)
        guard !matchingPIDs.isEmpty else { return }

        for pid in matchingPIDs {
            _ = Darwin.kill(pid, SIGTERM)
        }

        try? await Task.sleep(for: .milliseconds(350))

        for pid in matchingPIDs where Darwin.kill(pid, 0) == 0 {
            _ = Darwin.kill(pid, SIGKILL)
        }
    }

    nonisolated private static func findProcesses(insideAppBundlePath bundlePath: String, ownerUID: uid_t, excludedPIDs: Set<pid_t>) -> [pid_t] {
        let initialCount = Int(proc_listallpids(nil, 0))
        guard initialCount > 0 else { return [] }

        var pids = [pid_t](repeating: 0, count: initialCount + 32)
        let bytesReturned = pids.withUnsafeMutableBytes { rawBuffer in
            proc_listallpids(rawBuffer.baseAddress, Int32(rawBuffer.count))
        }
        guard bytesReturned > 0 else { return [] }

        let actualCount = min(Int(bytesReturned) / MemoryLayout<pid_t>.stride, pids.count)
        var pathBuffer = [CChar](repeating: 0, count: 4096)
        var matched: [pid_t] = []

        for index in 0..<actualCount {
            let pid = pids[index]
            guard pid > 1, !excludedPIDs.contains(pid) else { continue }

            var bsdInfo = proc_bsdinfo()
            let infoSize = Int32(MemoryLayout<proc_bsdinfo>.stride)
            let readSize = proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &bsdInfo, infoSize)
            guard readSize == infoSize, bsdInfo.pbi_uid == ownerUID else { continue }

            let pathLen = proc_pidpath(pid, &pathBuffer, UInt32(pathBuffer.count))
            guard pathLen > 0 else { continue }

            let executablePath = pathBuffer.withUnsafeBufferPointer { ptr -> String in
                guard let base = ptr.baseAddress else { return "" }
                return String(cString: base)
            }
            if isProcessPath(executablePath, insideAppBundlePath: bundlePath) {
                matched.append(pid)
            }
        }

        return matched
    }

    // MARK: - App Notifications

    @objc private func handleAppLaunched(_ notification: Notification) {
        guard isEnabled else { return }
        guard let app = notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication else { return }
        attach(app)
    }

    @objc private func handleAppActivated(_ notification: Notification) {
        guard isEnabled else { return }
        guard let app = notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication else { return }
        attach(app)
        let pid = app.processIdentifier
        if observers[pid] != nil {
            let appElement = AXUIElementCreateApplication(pid)
            AXUIElementSetMessagingTimeout(appElement, 0.25)
            if !standardWindows(of: appElement).isEmpty {
                hadWindows.insert(pid)
            }
        }
    }

    @objc private func handleAppDeactivated(_ notification: Notification) {
        guard isEnabled else { return }
        guard let app = notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication else { return }
        let pid = app.processIdentifier
        guard eligiblePIDs.contains(pid), hadWindows.contains(pid) else { return }
        scheduleQuitCheck(pid: pid, delay: 0.15)
    }

    @objc private func handleAppTerminated(_ notification: Notification) {
        guard let app = notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication else { return }
        let pid = app.processIdentifier
        terminationTasks[pid]?.cancel()
        terminationTasks.removeValue(forKey: pid)
        if let bundlePath = intentionallyQuitBundlePaths.removeValue(forKey: pid) {
            Self.scheduleOrphanedProcessCleanup(bundlePath: bundlePath)
        }
        detach(pid: pid)
    }

    // MARK: - Window & Accessibility Inspection

    private func standardWindows(of appElement: AXUIElement) -> [AXUIElement] {
        var windowsRef: CFTypeRef?
        let result = AXUIElementCopyAttributeValue(appElement, kAXWindowsAttribute as CFString, &windowsRef)

        guard result == .success, let windows = windowsRef as? [AXUIElement] else {
            return []
        }

        return windows.filter { isStandardWindow($0) }
    }

    private func isStandardWindow(_ window: AXUIElement) -> Bool {
        guard attributeString(window, kAXRoleAttribute) == (kAXWindowRole as String) else {
            return false
        }

        guard let subrole = attributeString(window, kAXSubroleAttribute) else {
            return false
        }

        return subrole == (kAXStandardWindowSubrole as String) || subrole == "AXFullScreenWindow"
    }

    private func hasBlockingModalDialogOrSheet(pid: pid_t) -> Bool {
        let appElement = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(appElement, 0.25)

        var windowsRef: CFTypeRef?
        guard AXUIElementCopyAttributeValue(appElement, kAXWindowsAttribute as CFString, &windowsRef) == .success,
              let windows = windowsRef as? [AXUIElement] else {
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
