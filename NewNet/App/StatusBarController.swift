import AppKit
import Combine
import SwiftUI

@MainActor
final class StatusBarController: NSObject, NSPopoverDelegate {
    fileprivate static let basePopoverSize = NSSize(width: 420, height: 500)

    private let statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
    private let indicatorView = MenuBarSpeedIndicator(frame: .zero)
    private let popover = NSPopover()
    private let settings: AppSettings
    private let utilitiesCoordinator: UtilitiesCoordinator
    private var cancellables: Set<AnyCancellable> = []
    private var deferredWidth: CGFloat?
    private var globalMouseMonitor: Any?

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
        super.init()
        configureStatusItem()
        configurePopover(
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

    deinit {
        MainActor.assumeIsolated {
            if let globalMouseMonitor {
                NSEvent.removeMonitor(globalMouseMonitor)
            }
            NotificationCenter.default.removeObserver(self)
        }
    }

    private func configureStatusItem() {
        guard let button = statusItem.button else { return }

        button.title = ""
        button.image = nil
        button.target = self
        button.action = #selector(togglePopover(_:))
        button.sendAction(on: [.leftMouseUp])

        button.setAccessibilityHelp("Click to open NewNet")
        indicatorView.setAccessibilityElement(false)
        indicatorView.autoresizingMask = [.width, .height]
        button.addSubview(indicatorView)
        updateIndicatorFrame(for: button, width: indicatorView.preferredWidth)
        updateStatusButtonAccessibility()
    }

    private func configurePopover(
        menuBarViewModel: MenuBarViewModel,
        downloadManagerViewModel: DownloadManagerViewModel,
        settings: AppSettings,
        updateManager: UpdateManager,
        networkMonitor: NetworkSpeedMonitor,
        speedTestService: SpeedTestService,
        scrobbleCoordinator: ScrobbleCoordinator,
        utilitiesCoordinator: UtilitiesCoordinator
    ) {
        popover.delegate = self
        popover.behavior = .transient
        popover.animates = true
        popover.contentSize = Self.popoverSize(for: settings.menuBarPanelScale)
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
        popover.contentViewController = hostingController
    }

    private func updatePopoverAppearance() {
        let appearanceName: NSAppearance.Name
        switch settings.appTheme {
        case .light:
            appearanceName = .aqua
        case .dark:
            appearanceName = .darkAqua
        case .system:
            appearanceName = NSApp.effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) ?? .aqua
        }
        popover.appearance = NSAppearance(named: appearanceName)
        configurePopoverWindow()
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

        Publishers.CombineLatest3(
            utilitiesCoordinator.speechTranscription.$phase,
            utilitiesCoordinator.speechTranscription.audioLevelPublisher,
            utilitiesCoordinator.speechTranscription.modelManager.$runtimeLoadState
        )
        .receive(on: DispatchQueue.main)
        .sink { [weak self] phase, level, loadState in
            guard let self else { return }
            let resolved = Self.resolveMenuBarSpeechPresentation(
                phase: phase,
                audioLevel: level,
                loadState: loadState
            )
            self.indicatorView.speechState = resolved.state
            self.statusItem.button?.toolTip = resolved.toolTip
            self.updateIndicatorLayout()
            self.updateStatusButtonAccessibility()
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
                return (.loadingModel, "Loading Whisper Large v3 Turbo…")
            }
            return (.transcribing, "Transcribing…")
        case .error(let message):
            return (.failed, message)
        case .idle, .completed:
            switch loadState {
            case .loading:
                return (.loadingModel, "Loading Whisper Large v3 Turbo…")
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
        if popover.isShown {
            deferredWidth = width
            updateIndicatorFrame(for: button, width: button.bounds.width)
            return
        }
        applyWidth(width, to: button)
    }

    private func observeDismissalEvents() {
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(closePopoverForExternalInteraction),
            name: NSApplication.didResignActiveNotification,
            object: nil
        )

        globalMouseMonitor = NSEvent.addGlobalMonitorForEvents(
            matching: [.leftMouseDown, .rightMouseDown, .otherMouseDown]
        ) { [weak self] _ in
            Task { @MainActor in
                self?.closePopoverForExternalInteraction()
            }
        }
    }

    private static func popoverSize(for scale: Double) -> NSSize {
        let clampedScale = min(max(scale, 0.85), 1.25)
        return NSSize(
            width: basePopoverSize.width * clampedScale,
            height: basePopoverSize.height * clampedScale
        )
    }

    private func updatePopoverSize(scale: Double) {
        popover.contentSize = Self.popoverSize(for: scale)
    }

    private func apply(snapshot: NetworkSpeedSnapshot) {
        indicatorView.snapshot = snapshot
        let width = indicatorView.preferredWidth
        updateStatusButtonAccessibility()

        if let button = statusItem.button {
            if popover.isShown {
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
        guard let button = statusItem.button else { return }

        if popover.isShown {
            popover.performClose(sender)
            applyDeferredWidthIfNeeded()
            return
        }

        popover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
        updatePopoverAppearance()
        configurePopoverWindow()
        DispatchQueue.main.async { [weak self] in
            self?.configurePopoverWindow()
        }
        NSApp.activate(ignoringOtherApps: true)
        PermissionsManager.shared.refresh(prompt: false)
    }

    @objc
    private func closePopoverForExternalInteraction() {
        guard popover.isShown else { return }
        popover.performClose(nil)
        applyDeferredWidthIfNeeded()
    }

    private func applyDeferredWidthIfNeeded() {
        guard let width = deferredWidth, let button = statusItem.button else { return }
        applyWidth(width, to: button)
    }

    // MARK: - NSPopoverDelegate

    func popoverWillShow(_ notification: Notification) {
        configurePopoverWindow()
    }

    func popoverDidShow(_ notification: Notification) {
        configurePopoverWindow()
    }

    func popoverDidClose(_ notification: Notification) {
        applyDeferredWidthIfNeeded()
    }

    private func configurePopoverWindow() {
        guard let window = popover.contentViewController?.view.window else { return }
        window.isOpaque = false
        window.backgroundColor = .clear
        window.hasShadow = true
        if let frameView = window.contentView?.superview {
            frameView.wantsLayer = true
        }
    }

}

private struct MenuBarPanelHost: View {
    @ObservedObject var settings: AppSettings
    let menuBarViewModel: MenuBarViewModel
    let downloadManagerViewModel: DownloadManagerViewModel
    @State private var showingSettings = false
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
    }

    var body: some View {
        ZStack {
            if showingSettings {
                VStack(spacing: 0) {
                    HStack(alignment: .center) {
                        Button {
                            withAnimation(reduceMotion ? .easeInOut(duration: 0.12) : DesignTokens.Animation.transition) {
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
                    onSettingsTapped: {
                        withAnimation(reduceMotion ? .easeInOut(duration: 0.12) : DesignTokens.Animation.transition) {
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
        .animation(reduceMotion ? .easeInOut(duration: 0.12) : DesignTokens.Animation.transition, value: showingSettings)
    }
}
