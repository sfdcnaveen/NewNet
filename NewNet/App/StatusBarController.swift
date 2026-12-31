import AppKit
import Combine
import SwiftUI

@MainActor
final class StatusBarController: NSObject {
    fileprivate static let basePopoverSize = NSSize(width: 420, height: 500)

    private let statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
    private let indicatorView = MenuBarSpeedIndicator(frame: .zero)
    private let panel: MenuBarPanel
    private var hostingController: NSHostingController<MenuBarPanelHost>?
    private let settings: AppSettings
    private let utilitiesCoordinator: UtilitiesCoordinator
    private var cancellables: Set<AnyCancellable> = []
    private var deferredWidth: CGFloat?
    private var globalMouseMonitor: Any?
    private var lastPopoverOpenedAt: ContinuousClock.Instant?
    private var lastPopoverClosedAt: ContinuousClock.Instant?

    init(
        menuBarViewModel: MenuBarViewModel,
        downloadManagerViewModel: DownloadManagerViewModel,
        settings: AppSettings,
        updateManager: UpdateManager,
        networkMonitor: NetworkSpeedMonitor,
        speedTestService: SpeedTestService,
        scrobbleCoordinator: ScrobbleCoordinator,
        utilitiesCoordinator: UtilitiesCoordinator
    ) {
        self.settings = settings
        self.utilitiesCoordinator = utilitiesCoordinator
        self.panel = MenuBarPanel(contentRect: NSRect(origin: .zero, size: Self.popoverSize(for: settings.menuBarPanelScale)))
        super.init()
        configureStatusItem()
        configurePanel(
            menuBarViewModel: menuBarViewModel,
            downloadManagerViewModel: downloadManagerViewModel,
            settings: settings,
            updateManager: updateManager,
            networkMonitor: networkMonitor,
            speedTestService: speedTestService,
            scrobbleCoordinator: scrobbleCoordinator,
            utilitiesCoordinator: utilitiesCoordinator
        )
        bindSnapshot(menuBarViewModel)
        bindSettings(settings)
        bindUtilities(utilitiesCoordinator)
        observeDismissalEvents()
    }

    isolated deinit {
        if let globalMouseMonitor {
            NSEvent.removeMonitor(globalMouseMonitor)
        }
        NotificationCenter.default.removeObserver(self)
        panel.orderOut(nil)
        panel.close()
        NSStatusBar.system.removeStatusItem(statusItem)
    }

    private func configureStatusItem() {
        guard let button = statusItem.button else { return }

        button.title = ""
        button.image = nil
        button.target = self
        button.action = #selector(togglePopover(_:))
        button.sendAction(on: [.leftMouseDown])

        button.setAccessibilityHelp("Click to open NewNet")
        indicatorView.setAccessibilityElement(false)
        indicatorView.autoresizingMask = [.width, .height]
        button.addSubview(indicatorView)
        updateIndicatorFrame(for: button, width: indicatorView.preferredWidth)
        updateStatusButtonAccessibility()
    }

    private func configurePanel(
        menuBarViewModel: MenuBarViewModel,
        downloadManagerViewModel: DownloadManagerViewModel,
        settings: AppSettings,
        updateManager: UpdateManager,
        networkMonitor: NetworkSpeedMonitor,
        speedTestService: SpeedTestService,
        scrobbleCoordinator: ScrobbleCoordinator,
        utilitiesCoordinator: UtilitiesCoordinator
    ) {
        let size = Self.popoverSize(for: settings.menuBarPanelScale)
        let hostingController = NSHostingController(
            rootView: MenuBarPanelHost(
                menuBarViewModel: menuBarViewModel,
                downloadManagerViewModel: downloadManagerViewModel,
                settings: settings,
                updateManager: updateManager,
                networkMonitor: networkMonitor,
                speedTestService: speedTestService,
                scrobbleCoordinator: scrobbleCoordinator,
                utilitiesCoordinator: utilitiesCoordinator
            )
        )
        hostingController.view.wantsLayer = true
        hostingController.view.layer?.backgroundColor = NSColor.clear.cgColor
        hostingController.view.frame = NSRect(origin: .zero, size: size)

        self.hostingController = hostingController
        panel.contentViewController = hostingController
        panel.setContentSize(size)
        panel.onCancel = { [weak self] in
            self?.closePanel()
        }
    }

    private func updatePopoverAppearance() {
        switch settings.appTheme {
        case .light:
            panel.appearance = NSAppearance(named: .aqua)
        case .dark:
            panel.appearance = NSAppearance(named: .darkAqua)
        case .system:
            panel.appearance = nil
        }
    }

    private func bindSnapshot(_ menuBarViewModel: MenuBarViewModel) {
        menuBarViewModel.$snapshot
            .receive(on: RunLoop.main)
            .sink { [weak self] snapshot in
                self?.apply(snapshot: snapshot)
            }
            .store(in: &cancellables)

        apply(snapshot: menuBarViewModel.snapshot)
    }

    private func bindSettings(_ settings: AppSettings) {
        settings.$menuBarPanelScale
            .receive(on: RunLoop.main)
            .sink { [weak self] scale in
                self?.updatePopoverSize(scale: scale)
            }
            .store(in: &cancellables)

        settings.$appTheme
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in
                self?.updatePopoverAppearance()
            }
            .store(in: &cancellables)

        updatePopoverSize(scale: settings.menuBarPanelScale)
        updatePopoverAppearance()
    }

    private func bindUtilities(_ utilitiesCoordinator: UtilitiesCoordinator) {
        utilitiesCoordinator.keepAwake.$isActive
            .receive(on: DispatchQueue.main)
            .sink { [weak self] active in
                guard let self else { return }
                self.indicatorView.isKeepAwakeActive = active
                self.updateIndicatorLayout()
                self.updateStatusButtonAccessibility()
            }
            .store(in: &cancellables)

        Publishers.CombineLatest(
            utilitiesCoordinator.speechTranscription.$phase,
            utilitiesCoordinator.speechTranscription.modelManager.$runtimeLoadState
        )
        .receive(on: DispatchQueue.main)
        .sink { [weak self] phase, loadState in
            guard let self else { return }
            let resolved = Self.resolveMenuBarSpeechPresentation(
                phase: phase,
                audioLevel: self.utilitiesCoordinator.speechTranscription.audioLevel,
                loadState: loadState
            )
            self.indicatorView.speechState = resolved.state
            self.statusItem.button?.toolTip = resolved.toolTip
            self.updateIndicatorLayout()
            self.updateStatusButtonAccessibility()
        }
        .store(in: &cancellables)

        utilitiesCoordinator.speechTranscription.audioLevelPublisher
            .receive(on: DispatchQueue.main)
            .sink { [weak self] level in
                guard let self,
                      self.utilitiesCoordinator.speechTranscription.phase.isRecording else { return }
                self.indicatorView.speechState = .recording(audioLevel: level)
                self.updateIndicatorLayout()
            }
            .store(in: &cancellables)
    }

    static func resolveMenuBarSpeechPresentation(
        phase: SpeechTranscriptionPhase,
        audioLevel: Float,
        loadState: SpeechModelRuntimeState
    ) -> (state: MenuBarSpeechState, toolTip: String?) {
        switch phase {
        case .recording:
            return (.recording(audioLevel: audioLevel), "Listening…")
        case .transcribing:
            if loadState.isLoading {
                return (.loadingModel, "Loading speech model…")
            }
            return (.transcribing, "Transcribing…")
        case .error(let message):
            return (.failed, message)
        case .idle, .completed:
            switch loadState {
            case .loading:
                return (.loadingModel, "Loading speech model…")
            case .failed(let message):
                return (.failed, "Model load failed: \(message)")
            case .unloaded, .loaded:
                return (.inactive, nil)
            }
        }
    }

    static func accessibleStatusDescription(
        snapshot: NetworkSpeedSnapshot,
        speechState: MenuBarSpeechState,
        isKeepAwakeActive: Bool
    ) -> String {
        var components: [String] = ["NewNet"]

        switch speechState {
        case .inactive:
            let down = ByteCountFormatter.menuBarSpeedString(for: snapshot.downloadBytesPerSecond)
            let up = ByteCountFormatter.menuBarSpeedString(for: snapshot.uploadBytesPerSecond)
            components.append("Download \(down), Upload \(up)")
        case .loadingModel:
            components.append("Loading speech model")
        case .recording:
            components.append("Speech to text listening")
        case .transcribing:
            components.append("Transcribing speech")
        case .failed:
            components.append("Speech recognition failed")
        }

        if isKeepAwakeActive {
            components.append("Keep Awake active")
        }

        return components.joined(separator: ", ")
    }

    private func updateStatusButtonAccessibility() {
        statusItem.button?.setAccessibilityLabel(
            Self.accessibleStatusDescription(
                snapshot: indicatorView.snapshot,
                speechState: indicatorView.speechState,
                isKeepAwakeActive: indicatorView.isKeepAwakeActive
            )
        )
    }

    private func updateIndicatorLayout() {
        let width = indicatorView.preferredWidth
        guard let button = statusItem.button else { return }
        if panel.isVisible {
            deferredWidth = width
            updateIndicatorFrame(for: button, width: button.bounds.width)
            return
        }
        applyWidth(width, to: button)
    }

    private func observeDismissalEvents() {
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(handleAppDidResignActive(_:)),
            name: NSApplication.didResignActiveNotification,
            object: nil
        )

        globalMouseMonitor = NSEvent.addGlobalMonitorForEvents(
            matching: [.leftMouseDown, .rightMouseDown, .otherMouseDown]
        ) { [weak self] _ in
            Task { @MainActor in
                self?.closePopoverForExternalInteraction(fromMouseEvent: true)
            }
        }
    }

    @objc
    private func handleAppDidResignActive(_ notification: Notification) {
        _ = notification
        closePopoverForExternalInteraction(fromMouseEvent: false)
    }

    private static func popoverSize(for scale: Double) -> NSSize {
        let clampedScale = min(max(scale, 0.85), 1.25)
        return NSSize(
            width: basePopoverSize.width * clampedScale,
            height: basePopoverSize.height * clampedScale
        )
    }

    private func updatePopoverSize(scale: Double) {
        let size = Self.popoverSize(for: scale)
        hostingController?.view.frame = NSRect(origin: .zero, size: size)
        panel.setContentSize(size)
        if panel.isVisible {
            positionPanel()
        }
    }

    private func apply(snapshot: NetworkSpeedSnapshot) {
        indicatorView.snapshot = snapshot
        let width = indicatorView.preferredWidth
        updateStatusButtonAccessibility()

        if let button = statusItem.button {
            if panel.isVisible {
                deferredWidth = width
                updateIndicatorFrame(for: button, width: button.bounds.width)
                return
            }

            applyWidth(width, to: button)
        }
    }

    private func applyWidth(_ width: CGFloat, to button: NSStatusBarButton) {
        deferredWidth = nil

        if statusItem.length != width {
            statusItem.length = width
        }

        updateIndicatorFrame(for: button, width: width)
    }

    private func updateIndicatorFrame(for button: NSStatusBarButton, width: CGFloat) {
        indicatorView.frame = NSRect(
            x: 0,
            y: 0,
            width: width,
            height: button.bounds.height
        )
    }

    @objc
    private func togglePopover(_ sender: Any?) {
        if panel.isVisible {
            closePanel()
            return
        }

        if let closedAt = lastPopoverClosedAt, ContinuousClock.now - closedAt < .milliseconds(150) {
            return
        }

        lastPopoverOpenedAt = .now
        lastPopoverClosedAt = nil
        updatePopoverAppearance()
        positionPanel()
        panel.orderFrontRegardless()
        panel.makeKey()
        NSApp.activate(ignoringOtherApps: true)
        PermissionsManager.shared.refresh(prompt: false)
    }

    private func closePanel() {
        guard panel.isVisible else { return }
        lastPopoverClosedAt = .now
        panel.orderOut(nil)
        applyDeferredWidthIfNeeded()
    }

    @objc
    private func closePopoverForExternalInteraction(fromMouseEvent: Bool = false) {
        guard panel.isVisible else { return }

        let pointerLocation = NSEvent.mouseLocation
        let inStatusButton = fromMouseEvent && isScreenPointInStatusButton(pointerLocation)
        let inPopover = fromMouseEvent && isScreenPointInPopoverWindow(pointerLocation)

        guard Self.shouldDismissForExternalInteraction(
            openedAt: lastPopoverOpenedAt,
            now: .now,
            pointerInStatusButton: inStatusButton,
            pointerInPopover: inPopover
        ) else {
            return
        }

        closePanel()
    }

    nonisolated static func shouldDismissForExternalInteraction(
        openedAt: ContinuousClock.Instant?,
        now: ContinuousClock.Instant,
        pointerInStatusButton: Bool,
        pointerInPopover: Bool
    ) -> Bool {
        if let openedAt, now - openedAt < .milliseconds(250) {
            return false
        }
        if pointerInStatusButton || pointerInPopover {
            return false
        }
        return true
    }

    nonisolated static func panelOrigin(
        forButtonFrame buttonFrame: NSRect,
        panelSize: NSSize,
        visibleScreenFrame: NSRect
    ) -> NSPoint {
        let margin: CGFloat = 8
        let verticalGap: CGFloat = 6

        let centeredX = buttonFrame.midX - (panelSize.width / 2)
        let minX = visibleScreenFrame.minX + margin
        let maxX = max(minX, visibleScreenFrame.maxX - panelSize.width - margin)
        let clampedX = min(max(centeredX, minX), maxX)

        let desiredY = buttonFrame.minY - verticalGap - panelSize.height
        let minY = visibleScreenFrame.minY + margin
        let maxY = max(minY, visibleScreenFrame.maxY - panelSize.height - verticalGap)
        let clampedY = min(max(desiredY, minY), maxY)

        return NSPoint(x: round(clampedX), y: round(clampedY))
    }

    private func positionPanel() {
        let size = Self.popoverSize(for: settings.menuBarPanelScale)
        if let button = statusItem.button, let buttonWindow = button.window {
            let buttonFrameInWindow = button.convert(button.bounds, to: nil)
            let buttonFrameOnScreen = buttonWindow.convertToScreen(buttonFrameInWindow)
            let visibleFrame = buttonWindow.screen?.visibleFrame ?? NSScreen.main?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
            let origin = Self.panelOrigin(forButtonFrame: buttonFrameOnScreen, panelSize: size, visibleScreenFrame: visibleFrame)
            panel.setFrame(NSRect(origin: origin, size: size), display: true)
        } else if let screenFrame = NSScreen.main?.visibleFrame {
            let origin = NSPoint(
                x: round(screenFrame.maxX - size.width - 12),
                y: round(screenFrame.maxY - size.height - 6)
            )
            panel.setFrame(NSRect(origin: origin, size: size), display: true)
        }
    }

    private func isScreenPointInStatusButton(_ screenPoint: NSPoint) -> Bool {
        guard let button = statusItem.button, let window = button.window else { return false }
        let frameInWindow = button.convert(button.bounds, to: nil)
        let frameOnScreen = window.convertToScreen(frameInWindow)
        return frameOnScreen.insetBy(dx: -2, dy: -2).contains(screenPoint)
    }

    private func isScreenPointInPopoverWindow(_ screenPoint: NSPoint) -> Bool {
        panel.isVisible && panel.frame.contains(screenPoint)
    }

    private func applyDeferredWidthIfNeeded() {
        guard let width = deferredWidth, let button = statusItem.button else { return }
        applyWidth(width, to: button)
    }
}

private final class MenuBarPanel: NSPanel {
    var onCancel: (() -> Void)?

    init(contentRect: NSRect) {
        super.init(
            contentRect: contentRect,
            styleMask: [.borderless, .nonactivatingPanel, .fullSizeContentView],
            backing: .buffered,
            defer: true
        )
        isFloatingPanel = true
        becomesKeyOnlyIfNeeded = false
        hidesOnDeactivate = false
        isReleasedWhenClosed = false
        isOpaque = false
        backgroundColor = .clear
        hasShadow = true
        level = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.popUpMenuWindow)) - 1)
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle, .stationary]
    }

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }

    override func cancelOperation(_ sender: Any?) {
        onCancel?()
    }
}

private struct MenuBarPanelHost: View {
    @ObservedObject var settings: AppSettings
    let menuBarViewModel: MenuBarViewModel
    let downloadManagerViewModel: DownloadManagerViewModel
    @State private var showingSettings = false
    @State private var selectedTab: NewNetTab
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let updateManager: UpdateManager
    let networkMonitor: NetworkSpeedMonitor
    let speedTestService: SpeedTestService
    let scrobbleCoordinator: ScrobbleCoordinator
    let utilitiesCoordinator: UtilitiesCoordinator

    init(
        menuBarViewModel: MenuBarViewModel,
        downloadManagerViewModel: DownloadManagerViewModel,
        settings: AppSettings,
        updateManager: UpdateManager,
        networkMonitor: NetworkSpeedMonitor,
        speedTestService: SpeedTestService,
        scrobbleCoordinator: ScrobbleCoordinator,
        utilitiesCoordinator: UtilitiesCoordinator
    ) {
        self.menuBarViewModel = menuBarViewModel
        self.downloadManagerViewModel = downloadManagerViewModel
        self.settings = settings
        self.updateManager = updateManager
        self.networkMonitor = networkMonitor
        self.speedTestService = speedTestService
        self.scrobbleCoordinator = scrobbleCoordinator
        self.utilitiesCoordinator = utilitiesCoordinator
        self._selectedTab = State(initialValue: settings.visibleTabs.first ?? .network)
    }

    var body: some View {
        ZStack {
            if showingSettings {
                VStack(spacing: 0) {
                    HStack(alignment: .center) {
                        Button {
                            withAnimation(reduceMotion ? nil : DesignTokens.Animation.transition) {
                                showingSettings = false
                            }
                        } label: {
                            Image(systemName: "chevron.left")
                                .font(.system(size: 12, weight: .semibold))
                                .foregroundStyle(.primary)
                                .frame(width: 28, height: 28)
                                .contentShape(Circle())
                        }
                        .buttonStyle(LiquidGlassButtonStyle(cornerRadius: 14, isCircular: true))
                        .clipShape(Circle())
                        .accessibilityLabel("Back")
                        .help("Back")
                        
                        Text("Settings")
                            .font(.system(size: 15, weight: .semibold))
                            .padding(.leading, DesignTokens.Spacing.small)
                        
                        Spacer()
                    }
                    .padding(.horizontal, DesignTokens.Spacing.large)
                    .padding(.top, DesignTokens.Spacing.large)
                    .padding(.bottom, DesignTokens.Spacing.small)
                    
                    Divider()
                    
                    SettingsView(
                        settings: settings,
                        updateManager: updateManager,
                        networkMonitor: networkMonitor,
                        speedTestService: speedTestService,
                        scrobbleCoordinator: scrobbleCoordinator,
                        utilitiesCoordinator: utilitiesCoordinator
                    )
                    .padding(.top, -12)
                }
                .liquidGlassPanel()
                .transition(reduceMotion ? .opacity : .move(edge: .trailing).combined(with: .opacity))
            } else {
                DropdownPanel(
                    menuBarViewModel: menuBarViewModel,
                    downloadManagerViewModel: downloadManagerViewModel,
                    settings: settings,
                    updateManager: updateManager,
                    networkMonitor: networkMonitor,
                    speedTestService: speedTestService,
                    scrobbleCoordinator: scrobbleCoordinator,
                    utilitiesCoordinator: utilitiesCoordinator,
                    selectedTab: $selectedTab,
                    onSettingsTapped: {
                        withAnimation(reduceMotion ? nil : DesignTokens.Animation.transition) {
                            showingSettings = true
                        }
                    }
                )
                .transition(reduceMotion ? .opacity : .move(edge: .leading).combined(with: .opacity))
            }
        }
        .frame(
            width: StatusBarController.basePopoverSize.width * settings.menuBarPanelScale,
            height: StatusBarController.basePopoverSize.height * settings.menuBarPanelScale
        )
        .background(Color.clear)
        .preferredColorScheme(settings.appTheme.colorScheme)
        .animation(reduceMotion ? nil : DesignTokens.Animation.transition, value: showingSettings)
    }
}
