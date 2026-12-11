import AppKit
import SwiftUI
import UniformTypeIdentifiers
import Sparkle

struct DropdownPanel: View {
    @ObservedObject var menuBarViewModel: MenuBarViewModel
    @ObservedObject var downloadManagerViewModel: DownloadManagerViewModel
    @ObservedObject var settings: AppSettings
    let updateManager: UpdateManager
    let networkMonitor: NetworkSpeedMonitor
    let speedTestService: SpeedTestService
    let scrobbleCoordinator: ScrobbleCoordinator
    let utilitiesCoordinator: UtilitiesCoordinator
    var onSettingsTapped: (() -> Void)?

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorSchemeContrast) private var contrast
    @State private var isDropTarget = false
    @State private var shouldShowYTDLPPrompt = false
    @State private var selectedTab: NewNetTab = .network
    @Namespace private var tabNamespace

    var body: some View {
        ZStack(alignment: .topTrailing) {
            panelCard {
                if let pendingSelection = downloadManagerViewModel.pendingMediaSelection {
                    MediaFormatSelectionScreen(
                        pendingSelection: pendingSelection,
                        downloadManagerViewModel: downloadManagerViewModel,
                        onSettingsTapped: onSettingsTapped
                    )
                } else {
                    mainPanel
                }
            }

            if isDropTarget && downloadManagerViewModel.pendingMediaSelection == nil {
                Text("Drop URL to download")
                    .font(.system(size: 11, weight: .semibold))
                    .padding(.horizontal, 10)
                    .padding(.vertical, 6)
                    .liquidGlassControl()
                    .padding(20)
                    .transition(.opacity)
            }
        }
        .contentShape(Rectangle())
        .onDrop(of: [.url, .fileURL, .text], isTargeted: $isDropTarget) { providers in
            downloadManagerViewModel.handleDrop(providers: providers)
        }
        .onAppear {
            shouldShowYTDLPPrompt = !downloadManagerViewModel.isYTDLPInstalled
            if !settings.visibleTabs.contains(selectedTab) {
                selectedTab = settings.visibleTabs.first ?? .network
            }
        }
        .onChange(of: settings.visibleTabs) { _, newVisible in
            if !newVisible.contains(selectedTab) {
                withAnimation(reduceMotion ? nil : DesignTokens.Animation.transition) {
                    selectedTab = newVisible.first ?? .network
                }
            }
        }
        .alert("Download yt-dlp to enable social-media downloads?", isPresented: $shouldShowYTDLPPrompt) {
            Button("Download yt-dlp") {
                downloadManagerViewModel.installYTDLP()
            }
            Button("Not Now", role: .cancel) {}
        } message: {
            Text("NewNet uses the open-source yt-dlp command-line tool to download media from supported platforms. It is stored in your user Application Support folder.")
        }
        .animation(reduceMotion ? nil : DesignTokens.Animation.transition, value: isDropTarget)
    }

    private var mainPanel: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                headerBar

                UpdateBannerSection(updateManager: updateManager)

                if selectedTab == .ytdlp, downloadManagerViewModel.isInstallingYTDLP {
                    HStack(spacing: 10) {
                        ProgressView()
                            .controlSize(.small)
                        Text("Downloading yt-dlp…")
                            .font(.system(size: 12, weight: .medium))
                        Spacer()
                    }
                    .padding(12)
                    .liquidGlassControl()
                } else if selectedTab == .ytdlp, let error = downloadManagerViewModel.ytdlpInstallError {
                    HStack(alignment: .top, spacing: 8) {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .foregroundStyle(.orange)
                        Text(error)
                            .font(.system(size: 11, weight: .medium))
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .padding(12)
                    .liquidGlassControl()
                }

                switch selectedTab {
                case .network:
                    NetworkDashboardView(
                        settings: settings,
                        networkMonitor: networkMonitor,
                        speedTestService: speedTestService
                    )
                case .ytdlp:
                    addDownloadSection
                    downloadsSection
                case .music:
                    MusicDashboardView(
                        scrobbleCoordinator: scrobbleCoordinator,
                        settings: settings,
                        onOpenSettings: onSettingsTapped
                    )
                case .clipboard:
                    ClipboardHistoryView(
                        clipboardService: utilitiesCoordinator.clipboardHistory
                    )
                case .utilities:
                    UtilitiesDashboardView(
                        coordinator: utilitiesCoordinator,
                        settings: settings,
                        onOpenSettings: onSettingsTapped
                    )
                }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
        }
        .scrollContentBackground(.hidden)
        .scrollIndicators(.hidden)
    }

    private var headerBar: some View {
        HStack(spacing: 8) {
            // Left section: Tabs wrapped in GlassEffectContainer with sliding morphing indicator
            GlassEffectContainer {
                HStack(spacing: 3) {
                    ForEach(settings.visibleTabs) { tab in
                        tabButton(tab: tab)
                    }
                }
                .padding(3)
                .liquidGlassPill()
            }

            Spacer()

            // Right section: Keep Awake, Theme toggle, Settings, and Quit buttons
            HStack(spacing: 5) {
                KeepAwakeHeaderButton(keepAwake: utilitiesCoordinator.keepAwake)

                let isDark = settings.appTheme == .dark || (settings.appTheme == .system && colorScheme == .dark)

                Button {
                    withAnimation(reduceMotion ? nil : DesignTokens.Animation.transition) {
                        settings.appTheme = isDark ? .light : .dark
                    }
                } label: {
                    Image(systemName: isDark ? "sun.max.fill" : "moon.fill")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(isDark ? Color.yellow : Color.primary)
                        .frame(width: 24, height: 24)
                }
                .buttonStyle(LiquidGlassButtonStyle(isCircular: true))
                .help(isDark ? "Switch to Light Mode" : "Switch to Dark Mode")
                .accessibilityLabel("Toggle Appearance")
                .accessibilityValue(isDark ? "Dark" : "Light")

                Button {
                    onSettingsTapped?()
                } label: {
                    Image(systemName: "gearshape")
                        .font(.system(size: 11, weight: .semibold))
                        .frame(width: 24, height: 24)
                }
                .buttonStyle(LiquidGlassButtonStyle(isCircular: true))
                .help("Settings")
                .accessibilityLabel("Settings")

                Button(role: .destructive) {
                    NSApplication.shared.terminate(nil)
                } label: {
                    Image(systemName: "power")
                        .font(.system(size: 11, weight: .semibold))
                        .frame(width: 24, height: 24)
                }
                .buttonStyle(LiquidGlassButtonStyle(tint: .red, isCircular: true))
                .help("Quit NewNet")
                .accessibilityLabel("Quit NewNet")
            }
        }
        .frame(maxWidth: .infinity)
        .frame(height: 32)
        .padding(.horizontal, 2)
    }

    private func tabButton(tab: NewNetTab) -> some View {
        let accent = DesignTokens.Colors.adaptiveAccent(for: colorScheme)
        return Button {
            withAnimation(reduceMotion ? nil : DesignTokens.Animation.tabMorph) {
                selectedTab = tab
            }
        } label: {
            ZStack {
                if selectedTab == tab {
                    Circle()
                        .fill(accent.opacity(colorScheme == .dark ? 0.24 : 0.16))
                        .overlay {
                            Circle()
                                .strokeBorder(accent.opacity(colorScheme == .dark ? 0.65 : 0.45), lineWidth: 0.75)
                        }
                        .matchedGeometryEffect(id: "activeTabIndicator", in: tabNamespace)
                }

                Image(systemName: tab.systemImage)
                    .font(.system(size: 12, weight: selectedTab == tab ? .bold : .medium))
                    .foregroundStyle(selectedTab == tab ? accent : Color.secondary)
            }
            .frame(width: 26, height: 26)
            .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .help(tab.title)
        .accessibilityLabel(tab.title)
        .accessibilityAddTraits(selectedTab == tab ? .isSelected : [])
    }

    private func panelCard<Content: View>(@ViewBuilder content: () -> Content) -> some View {
        content()
            .liquidGlassPanel()
    }

    private var addDownloadSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            sectionTitle("Add Download")

            if let clipboardURL = menuBarViewModel.clipboardURL, settings.clipboardMonitoringEnabled {
                let accent = DesignTokens.Colors.adaptiveAccent(for: colorScheme)
                Button {
                    downloadManagerViewModel.fillURLField(with: clipboardURL)
                    menuBarViewModel.dismissClipboardSuggestion()
                } label: {
                    HStack(spacing: 8) {
                        ZStack {
                            Circle()
                                .fill(accent.opacity(colorScheme == .dark ? 0.22 : 0.16))
                                .frame(width: 24, height: 24)
                            Image(systemName: "doc.on.clipboard.fill")
                                .font(.system(size: 11, weight: .semibold))
                                .foregroundStyle(accent)
                        }

                        Text("Use Copied Link")
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(.primary)

                        if let host = clipboardURL.host?.replacingOccurrences(of: "www.", with: "") {
                            Text("•")
                                .foregroundStyle(.tertiary)
                            Text(host)
                                .font(.system(size: 11, weight: .medium))
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        }

                        Spacer(minLength: 6)

                        HStack(spacing: 3) {
                            Text("Paste")
                                .font(.system(size: 11, weight: .semibold))
                        }
                        .foregroundStyle(accent)
                        .padding(.horizontal, 9)
                        .padding(.vertical, 4)
                        .background {
                            Capsule(style: .continuous)
                                .fill(accent.opacity(colorScheme == .dark ? 0.20 : 0.12))
                                .overlay {
                                    Capsule(style: .continuous)
                                        .strokeBorder(accent.opacity(colorScheme == .dark ? 0.55 : 0.40), lineWidth: 0.75)
                                }
                        }
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 8)
                    .contentShape(RoundedRectangle(cornerRadius: DesignTokens.Radius.medium, style: .continuous))
                }
                .buttonStyle(.plain)
                .liquidGlassControl(cornerRadius: DesignTokens.Radius.medium)
            }

            let hasValidURL = !downloadManagerViewModel.urlField.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty

            TextField("Paste link or use copied link", text: $downloadManagerViewModel.urlField)
                .textFieldStyle(.plain)
                .font(.system(size: 13, weight: .medium))
                .padding(.leading, 12)
                .padding(.trailing, 64)
                .padding(.vertical, 9)
                .liquidGlassControl(cornerRadius: DesignTokens.Radius.medium)
                .disabled(downloadManagerViewModel.isInspectingURL)
                .overlay(alignment: .trailing) {
                    Button {
                        downloadManagerViewModel.submitURL()
                    } label: {
                        HStack(spacing: 4) {
                            if downloadManagerViewModel.isInspectingURL {
                                ProgressView()
                                    .controlSize(.small)
                                    .frame(width: 14, height: 14)
                            } else {
                                Image(systemName: "plus")
                                    .font(.system(size: 10, weight: .bold))
                                Text("Add")
                                    .font(.system(size: 11, weight: .semibold))
                            }
                        }
                        .foregroundStyle(
                            hasValidURL ? Color.white : Color.secondary.opacity(0.65)
                        )
                        .padding(.horizontal, 10)
                        .padding(.vertical, 5)
                        .background {
                            Capsule(style: .continuous)
                                .fill(
                                    hasValidURL
                                        ? AnyShapeStyle(Color.accentColor)
                                        : AnyShapeStyle(Color.white.opacity(colorScheme == .dark ? 0.08 : 0.20))
                                )
                                .overlay {
                                    Capsule(style: .continuous)
                                        .strokeBorder(
                                            hasValidURL
                                                ? LinearGradient(
                                                    colors: [Color.white.opacity(0.60), Color.white.opacity(0.15)],
                                                    startPoint: .topLeading,
                                                    endPoint: .bottomTrailing
                                                )
                                                : LinearGradient(
                                                    colors: [Color.white.opacity(colorScheme == .dark ? 0.15 : 0.40), Color.white.opacity(0.05)],
                                                    startPoint: .topLeading,
                                                    endPoint: .bottomTrailing
                                                ),
                                            lineWidth: 0.75
                                        )
                                }
                                .shadow(
                                    color: hasValidURL ? Color.accentColor.opacity(0.35) : Color.clear,
                                    radius: 4,
                                    x: 0,
                                    y: 1
                                )
                        }
                    }
                    .buttonStyle(.plain)
                    .disabled(!hasValidURL || downloadManagerViewModel.isInspectingURL)
                    .padding(.trailing, 6)
                    .animation(reduceMotion ? nil : DesignTokens.Animation.hover, value: hasValidURL)
                    .accessibilityLabel("Add download")
                }
                .onSubmit {
                    if hasValidURL {
                        downloadManagerViewModel.submitURL()
                    }
                }

            DownloadPreferenceControl(
                selection: $downloadManagerViewModel.contentPreference,
                options: DownloadContentPreference.allCases
            )

            if downloadManagerViewModel.isInspectingURL {
                HStack(spacing: 8) {
                    LoadingGlyph()
                    Text("Preparing download")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(.secondary)
                }
                .transition(.opacity.combined(with: .move(edge: .top)))
            }

            if let validationMessage = downloadManagerViewModel.validationMessage {
                VStack(alignment: .leading, spacing: 8) {
                    HStack(alignment: .top, spacing: 8) {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .font(.system(size: 14))
                            .foregroundStyle(.red)
                            .padding(.top, 2)
                        
                        Text(validationMessage)
                            .font(.system(size: 12, weight: .medium))
                            .foregroundStyle(.primary)
                            .fixedSize(horizontal: false, vertical: true)

                        Spacer(minLength: 0)

                        Button {
                            downloadManagerViewModel.validationMessage = nil
                        } label: {
                            Image(systemName: "xmark")
                                .font(.system(size: 10, weight: .semibold))
                                .foregroundStyle(.secondary)
                        }
                        .buttonStyle(.plain)
                        .padding(.top, 2)
                        .accessibilityLabel("Dismiss error")
                        .help("Dismiss")
                    }

                    if validationMessage.contains("Settings") || validationMessage.contains("Full Disk Access") {
                        HStack(spacing: 8) {
                            if validationMessage.contains("Full Disk Access") || validationMessage.contains("System Settings") {
                                Button {
                                    if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_AllFiles") {
                                        NSWorkspace.shared.open(url)
                                    }
                                } label: {
                                    HStack(spacing: 4) {
                                        Image(systemName: "lock.shield")
                                        Text("Open System Settings")
                                    }
                                }
                                .buttonStyle(LiquidGlassButtonStyle(tint: .accentColor, cornerRadius: DesignTokens.Radius.chip))
                                .controlSize(.small)
                            }

                            if let onSettingsTapped {
                                Button {
                                    onSettingsTapped()
                                } label: {
                                    HStack(spacing: 4) {
                                        Image(systemName: "gearshape")
                                        Text("NewNet Settings")
                                    }
                                }
                                .buttonStyle(LiquidGlassButtonStyle(cornerRadius: DesignTokens.Radius.chip))
                                .controlSize(.small)
                            }
                        }
                        .padding(.leading, 22)
                    }
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 10)
                .frame(maxWidth: .infinity, alignment: .leading)
                .liquidGlassCard(cornerRadius: DesignTokens.Radius.medium, tint: .red)
                .transition(.opacity.combined(with: .move(edge: .top)))
            }
        }
        .padding(.vertical, 8)
        .animation(reduceMotion ? nil : DesignTokens.Animation.transition, value: downloadManagerViewModel.isInspectingURL)
    }

    private var downloadsSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .center) {
                sectionTitle("Recent Downloads")

                Spacer()

                if downloadManagerViewModel.canClearRecentDownloads {
                    Button("Clear") {
                        downloadManagerViewModel.clearRecentDownloads()
                    }
                    .buttonStyle(.plain)
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(DesignTokens.Colors.adaptiveAccent(for: colorScheme))
                }
            }

            if downloadManagerViewModel.recentDownloads.isEmpty {
                Text("No downloads yet.")
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.vertical, 6)
            } else {
                LazyVStack(spacing: 6) {
                    ForEach(downloadManagerViewModel.recentDownloads) { item in
                        DownloadRow(
                            item: item,
                            onPause: { downloadManagerViewModel.pause(item) },
                            onResume: { downloadManagerViewModel.resume(item) },
                            onPlay: { downloadManagerViewModel.open(item) },
                            onShowInFinder: { downloadManagerViewModel.showInFinder(item) },
                            onDelete: { downloadManagerViewModel.remove(item) }
                        )
                    }
                }
            }
        }
        .padding(.vertical, 8)
    }

    private var activeDownloadCount: Int {
        downloadManagerViewModel.activeDownloads.count
    }

    private var activeIndicatorColor: Color {
        activeDownloadCount == 0 ? .secondary : .accentColor
    }

    private func sectionTitle(_ title: String) -> some View {
        Text(title)
            .font(.system(size: 12, weight: .semibold))
            .foregroundStyle(.secondary)
            .padding(.bottom, 2)
    }

    private func compactUsageMetric(
        symbol: String,
        tint: Color,
        amount: String
    ) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Image(systemName: symbol)
                .font(.system(size: 18))
                .foregroundStyle(tint)

            Text(amount)
                .font(.system(size: 16, weight: .semibold))
                .monospacedDigit()
                .lineLimit(1)
                .minimumScaleFactor(0.85)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 12)
        .padding(.vertical, 11)
        .liquidGlassControl()
    }

    private func actionRow(title: String, systemImage: String, role: ButtonRole? = nil, action: @escaping () -> Void) -> some View {
        Button(role: role, action: action) {
            HStack(spacing: 12) {
                Image(systemName: systemImage)
                    .font(.system(size: 14, weight: .medium))
                    .frame(width: 18)

                Text(title)
                    .font(.system(size: 15, weight: .medium))

                Spacer()
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .foregroundStyle(role == .destructive ? .red : .primary)
        .menuItemBackground()
    }
}

private struct MediaFormatSelectionScreen: View {
    let pendingSelection: PendingMediaSelection
    @ObservedObject var downloadManagerViewModel: DownloadManagerViewModel
    var onSettingsTapped: (() -> Void)? = nil
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            selectionHeader
            divider

            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    mediaHero

                    divider

                    Text("Select Format")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(.secondary)

                    DownloadPreferenceControl(
                        selection: preferenceBinding,
                        options: availablePreferenceOptions
                    )

                    if pendingSelection.selectedPreference == .gif {
                        GIFClipEditor(
                            pendingSelection: pendingSelection,
                            onChange: downloadManagerViewModel.setGIFRange,
                            onPreset: downloadManagerViewModel.applyGIFPreset
                        )
                    }

                    if pendingSelection.selectedPreference == .audio {
                        AudioClipEditor(
                            pendingSelection: pendingSelection,
                            onToggleTrim: downloadManagerViewModel.toggleAudioTrim,
                            onStartChange: downloadManagerViewModel.setAudioStartText,
                            onEndChange: downloadManagerViewModel.setAudioEndText,
                            onPreset: downloadManagerViewModel.applyAudioPreset,
                            onFormatChange: downloadManagerViewModel.setAudioFormat
                        )
                    }

                    LazyVStack(spacing: 8) {
                        ForEach(pendingSelection.availableOptions) { option in
                            MediaFormatOptionRow(
                                option: option,
                                isSelected: option.id == pendingSelection.selectedOptionID
                            ) {
                                downloadManagerViewModel.setPendingOption(id: option.id)
                            }
                        }
                    }
                    .padding(.vertical, 2)
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 14)
            }
            .scrollContentBackground(.hidden)
            .scrollIndicators(.automatic)

            if let validationMessage = downloadManagerViewModel.validationMessage {
                VStack(alignment: .leading, spacing: 8) {
                    HStack(alignment: .top, spacing: 8) {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .font(.system(size: 14))
                            .foregroundStyle(.red)
                            .padding(.top, 2)
                        
                        Text(validationMessage)
                            .font(.system(size: 12, weight: .medium))
                            .foregroundStyle(.primary)
                            .fixedSize(horizontal: false, vertical: true)

                        Spacer(minLength: 0)

                        Button {
                            downloadManagerViewModel.validationMessage = nil
                        } label: {
                            Image(systemName: "xmark")
                                .font(.system(size: 10, weight: .semibold))
                                .foregroundStyle(.secondary)
                        }
                        .buttonStyle(.plain)
                        .padding(.top, 2)
                        .accessibilityLabel("Dismiss error")
                        .help("Dismiss")
                    }

                    if validationMessage.contains("Settings") || validationMessage.contains("Full Disk Access") {
                        HStack(spacing: 8) {
                            if validationMessage.contains("Full Disk Access") || validationMessage.contains("System Settings") {
                                Button {
                                    if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_AllFiles") {
                                        NSWorkspace.shared.open(url)
                                    }
                                } label: {
                                    HStack(spacing: 4) {
                                        Image(systemName: "lock.shield")
                                        Text("Open System Settings")
                                    }
                                }
                                .buttonStyle(LiquidGlassButtonStyle(tint: .accentColor, cornerRadius: DesignTokens.Radius.chip))
                                .controlSize(.small)
                            }

                            if let onSettingsTapped {
                                Button {
                                    onSettingsTapped()
                                } label: {
                                    HStack(spacing: 4) {
                                        Image(systemName: "gearshape")
                                        Text("NewNet Settings")
                                    }
                                }
                                .buttonStyle(LiquidGlassButtonStyle(cornerRadius: DesignTokens.Radius.chip))
                                .controlSize(.small)
                            }
                        }
                        .padding(.leading, 22)
                    }
                }
                .padding(.horizontal, 16)
                .padding(.bottom, 8)
                .transition(.opacity.combined(with: .move(edge: .top)))
            }

            divider

            HStack(spacing: 10) {
                Button("Back") {
                    downloadManagerViewModel.cancelPendingSelection()
                }
                .buttonStyle(LiquidGlassButtonStyle(cornerRadius: DesignTokens.Radius.medium))
                .foregroundStyle(.secondary)
                .padding(.horizontal, 4)

                Spacer()

                Button("Download") {
                    downloadManagerViewModel.confirmPendingSelection()
                }
                .buttonStyle(LiquidGlassButtonStyle(tint: .accentColor, isProminent: true, cornerRadius: DesignTokens.Radius.medium))
                .disabled(pendingSelection.selectedOption == nil || (pendingSelection.selectedPreference == .audio && pendingSelection.isAudioTrimEnabled && !pendingSelection.isAudioRangeValid))
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 12)
        }
    }

    private var selectionHeader: some View {
        HStack(spacing: 12) {
            Button {
                downloadManagerViewModel.cancelPendingSelection()
            } label: {
                Image(systemName: "chevron.left")
                    .font(.system(size: 12, weight: .bold))
                    .foregroundStyle(.primary)
                    .frame(width: 30, height: 30)
                    .liquidGlassControl()
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Back")
            .help("Back")

            VStack(alignment: .leading, spacing: 3) {
                Text("Choose Format")
                    .font(.system(size: 17, weight: .semibold))
                Text("NewNet will download exactly what you select.")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(.secondary)
            }

            Spacer()
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 14)
    }

    private var mediaHero: some View {
        HStack(alignment: .top, spacing: 12) {
            AsyncImage(url: pendingSelection.mediaInfo.thumbnailURL) { image in
                image
                    .resizable()
                    .scaledToFill()
            } placeholder: {
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .fill(Color.primary.opacity(0.05))
                    .overlay(
                        Image(systemName: "play.rectangle.fill")
                            .font(.system(size: 22))
                            .foregroundStyle(.secondary)
                    )
            }
            .frame(width: 84, height: 58)
            .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .strokeBorder(Color.primary.opacity(0.1), lineWidth: 1)
            )
            .shadow(color: Color.black.opacity(colorScheme == .dark ? 0.3 : 0.15), radius: 6, x: 0, y: 3)

            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 6) {
                    Image(systemName: "pencil")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(.secondary)

                    TextField(
                        "File Name",
                        text: Binding(
                            get: { pendingSelection.customFileName },
                            set: { downloadManagerViewModel.setCustomFileName($0) }
                        )
                    )
                    .textFieldStyle(.plain)
                    .font(.system(size: 13, weight: .semibold))
                    .lineLimit(1)
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 5)
                .background(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .fill(Color.primary.opacity(0.05))
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .strokeBorder(Color.primary.opacity(0.08), lineWidth: 0.5)
                )

                HStack(spacing: 6) {
                    if let uploader = pendingSelection.mediaInfo.uploader, !uploader.isEmpty {
                        infoChip(text: uploader)
                    }

                    if let extractor = pendingSelection.mediaInfo.extractor, !extractor.isEmpty {
                        infoChip(text: extractor.uppercased())
                    }

                    if let duration = pendingSelection.mediaInfo.duration {
                        infoChip(text: durationString(for: duration))
                    }
                }
            }
        }
    }

    private var availablePreferenceOptions: [DownloadContentPreference] {
        var options: [DownloadContentPreference] = []
        if !pendingSelection.mediaInfo.videoOptions.isEmpty {
            options.append(.video)
            options.append(.gif)
        }
        if !pendingSelection.mediaInfo.audioOptions.isEmpty {
            options.append(.audio)
        }
        return options
    }

    private var preferenceBinding: Binding<DownloadContentPreference> {
        Binding(
            get: { pendingSelection.selectedPreference },
            set: { downloadManagerViewModel.setPendingPreference($0) }
        )
    }

    private var divider: some View {
        Divider()
            .overlay(Color.primary.opacity(0.1))
    }

    private func infoChip(text: String) -> some View {
        Text(text)
            .font(.system(size: 10, weight: .semibold))
            .foregroundStyle(.secondary)
            .lineLimit(1)
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
            .background(Capsule(style: .continuous).fill(Color.primary.opacity(0.08)))
    }

    private func durationString(for duration: TimeInterval) -> String {
        let formatter = DateComponentsFormatter()
        formatter.allowedUnits = duration >= 3600 ? [.hour, .minute, .second] : [.minute, .second]
        formatter.unitsStyle = .positional
        formatter.zeroFormattingBehavior = [.pad]
        return formatter.string(from: duration) ?? ""
    }
}

private struct GIFClipEditor: View {
    let pendingSelection: PendingMediaSelection
    let onChange: @MainActor @Sendable (TimeInterval, TimeInterval) -> Void
    let onPreset: @MainActor @Sendable (TimeInterval) -> Void
    @Environment(\.colorScheme) private var colorScheme

    private let presets: [TimeInterval] = [3, 5, 10]

    var body: some View {
        let accent = DesignTokens.Colors.adaptiveAccent(for: colorScheme)
        return VStack(alignment: .leading, spacing: 10) {
            HStack {
                HStack(spacing: 6) {
                    Text("GIF")
                        .font(.system(size: 9, weight: .black))
                        .padding(.horizontal, 5)
                        .padding(.vertical, 3)
                        .background(Capsule().fill(accent.opacity(0.18)))
                        .foregroundStyle(accent)
                    Text("GIF clip")
                        .font(.system(size: 12, weight: .semibold))
                }
                Spacer()
                Text("5 seconds is a good default")
                    .font(.system(size: 10, weight: .medium))
                    .foregroundStyle(.secondary)
            }

            HStack(spacing: 6) {
                ForEach(presets, id: \.self) { preset in
                    let selected = isPresetSelected(preset)
                    Button("\(Int(preset)) sec") {
                        onPreset(preset)
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(selected ? Color.white : Color.secondary)
                    .padding(.horizontal, 9)
                    .padding(.vertical, 6)
                    .background(
                        RoundedRectangle(cornerRadius: 9, style: .continuous)
                            .fill(selected ? Color.accentColor : Color.primary.opacity(0.06))
                    )
                    .accessibilityAddTraits(selected ? .isSelected : [])
                }
                Spacer()
            }

            HStack(spacing: 10) {
                timeField(title: "From", value: pendingSelection.gifStart) { value in
                    onChange(value, pendingSelection.gifEnd)
                }
                timeField(title: "To", value: pendingSelection.gifEnd) { value in
                    onChange(pendingSelection.gifStart, value)
                }
                Text(durationString(pendingSelection.gifDuration))
                    .font(.system(size: 11, weight: .semibold))
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
            }
        }
        .padding(12)
        .liquidGlassControl()
        .accessibilityElement(children: .contain)
        .accessibilityLabel("GIF clip range")
    }

    private func timeField(title: String, value: TimeInterval, onCommit: @escaping @MainActor @Sendable (TimeInterval) -> Void) -> some View {
        HStack(spacing: 5) {
            Text(title)
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(.secondary)
            TextField("0.0", value: Binding(get: { value }, set: onCommit), format: .number.precision(.fractionLength(1)))
                .textFieldStyle(.roundedBorder)
                .frame(width: 58)
                .accessibilityLabel(title)
        }
    }

    private func isPresetSelected(_ preset: TimeInterval) -> Bool {
        abs(pendingSelection.gifDuration - preset) < 0.05
    }

    private func durationString(_ duration: TimeInterval) -> String {
        let totalSeconds = Int(duration.rounded())
        return "\(totalSeconds / 60):\(String(format: "%02d", totalSeconds % 60))"
    }
}

private struct AudioClipEditor: View {
    let pendingSelection: PendingMediaSelection
    let onToggleTrim: @MainActor @Sendable () -> Void
    let onStartChange: @MainActor @Sendable (String) -> Void
    let onEndChange: @MainActor @Sendable (String) -> Void
    let onPreset: @MainActor @Sendable (TimeInterval, TimeInterval) -> Void
    let onFormatChange: @MainActor @Sendable (AudioOutputFormat) -> Void
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            // Header with toggle
            HStack(spacing: 8) {
                HStack(spacing: 6) {
                    Image(systemName: "scissors")
                        .font(.system(size: 11, weight: .bold))
                        .foregroundStyle(pendingSelection.isAudioTrimEnabled ? Color.orange : Color.secondary)
                        .padding(5)
                        .background(
                            Circle()
                                .fill(pendingSelection.isAudioTrimEnabled ? Color.orange.opacity(0.18) : Color.primary.opacity(0.06))
                        )

                    HStack(spacing: 6) {
                        Text("Audio Cutter")
                            .font(.system(size: 12, weight: .semibold))
                        if pendingSelection.isAudioTrimEnabled {
                            Text("ACTIVE")
                                .font(.system(size: 8, weight: .bold))
                                .foregroundStyle(.white)
                                .padding(.horizontal, 5)
                                .padding(.vertical, 1.5)
                                .background(Capsule().fill(Color.orange))
                        }
                    }
                }

                Spacer()

                Toggle("", isOn: Binding(
                    get: { pendingSelection.isAudioTrimEnabled },
                    set: { _ in
                        withAnimation(reduceMotion ? nil : DesignTokens.Animation.transition) {
                            onToggleTrim()
                        }
                    }
                ))
                .labelsHidden()
                .toggleStyle(.switch)
                .controlSize(.small)
                .accessibilityLabel("Audio Cutter")
            }

            // Expanded Cutter controls
            if pendingSelection.isAudioTrimEnabled {
                VStack(alignment: .leading, spacing: 8) {
                    HStack(spacing: 10) {
                        timeInput(
                            title: "From",
                            text: pendingSelection.audioStartText,
                            onChange: onStartChange
                        )

                        timeInput(
                            title: "To",
                            text: pendingSelection.audioEndText,
                            onChange: onEndChange
                        )

                        Spacer()

                        // Duration badge
                        HStack(spacing: 3) {
                            Image(systemName: "timer")
                                .font(.system(size: 9))
                            Text(TimeFormatting.formatTimestamp(pendingSelection.audioDuration))
                                .font(.system(size: 11, weight: .semibold, design: .monospaced))
                        }
                        .padding(.horizontal, 7)
                        .padding(.vertical, 4)
                        .background(
                            Capsule()
                                .fill(pendingSelection.isAudioRangeValid ? Color.orange.opacity(0.15) : Color.red.opacity(0.15))
                        )
                        .foregroundStyle(pendingSelection.isAudioRangeValid ? Color.orange : Color.red)
                        .help("Selected cut duration")
                    }

                    // Format selector: [ M4R (iPhone) | MP3 ]
                    HStack(spacing: 6) {
                        Text("Format:")
                            .font(.system(size: 10, weight: .medium))
                            .foregroundStyle(.secondary)

                        ForEach(AudioOutputFormat.allCases) { format in
                            Button {
                                onFormatChange(format)
                            } label: {
                                HStack(spacing: 3) {
                                    if format == .m4r {
                                        Image(systemName: "applelogo")
                                            .font(.system(size: 8))
                                    }
                                    Text(format.displayName)
                                }
                                .font(.system(size: 10, weight: pendingSelection.audioFormat == format ? .semibold : .regular))
                                .padding(.horizontal, 7)
                                .padding(.vertical, 3)
                                .background(
                                    RoundedRectangle(cornerRadius: DesignTokens.Radius.small, style: .continuous)
                                        .fill(pendingSelection.audioFormat == format ? Color.accentColor.opacity(0.18) : Color.primary.opacity(0.04))
                                )
                                .overlay(
                                    RoundedRectangle(cornerRadius: DesignTokens.Radius.small, style: .continuous)
                                        .stroke(pendingSelection.audioFormat == format ? Color.accentColor.opacity(0.4) : Color.clear, lineWidth: 1)
                                )
                                .foregroundStyle(pendingSelection.audioFormat == format ? DesignTokens.Colors.adaptiveAccent(for: colorScheme) : Color.secondary)
                            }
                            .buttonStyle(.plain)
                            .accessibilityAddTraits(pendingSelection.audioFormat == format ? .isSelected : [])
                        }

                        Spacer()
                    }

                    // Quick presets
                    HStack(spacing: 6) {
                        let totalDuration = pendingSelection.mediaInfo.duration ?? 180

                        presetButton(title: "Full Track") {
                            onPreset(0, totalDuration)
                        }

                        presetButton(title: "First 30s") {
                            onPreset(0, min(30, totalDuration))
                        }

                        presetButton(title: "First 60s") {
                            onPreset(0, min(60, totalDuration))
                        }

                        if pendingSelection.audioStart > 0 {
                            presetButton(title: "+30s from start") {
                                onPreset(pendingSelection.audioStart, min(pendingSelection.audioStart + 30, totalDuration))
                            }
                        }

                        Spacer()
                    }

                    if !pendingSelection.isAudioRangeValid {
                        Text("End time must be greater than start time.")
                            .font(.system(size: 10, weight: .medium))
                            .foregroundStyle(.red)
                    } else if pendingSelection.audioDuration > 0 {
                        Text("Extracts \(pendingSelection.audioFormat.displayName) from \(pendingSelection.audioStartText) to \(pendingSelection.audioEndText)")
                            .font(.system(size: 10))
                            .foregroundStyle(.secondary)
                    }
                }
                .transition(.opacity.combined(with: .move(edge: .top)))
            }
        }
        .padding(12)
        .liquidGlassControl()
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Audio cutter range")
    }

    private func timeInput(title: String, text: String, onChange: @escaping @MainActor @Sendable (String) -> Void) -> some View {
        HStack(spacing: 5) {
            Text(title)
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(.secondary)

            TextField("0:00", text: Binding(get: { text }, set: onChange))
                .textFieldStyle(.roundedBorder)
                .font(.system(size: 11, weight: .medium, design: .monospaced))
                .frame(width: 58)
                .multilineTextAlignment(.center)
                .accessibilityLabel("\(title) time in MM:SS")
        }
    }

    private func presetButton(title: String, action: @escaping @MainActor @Sendable () -> Void) -> some View {
        Button(title, action: action)
            .buttonStyle(.plain)
            .font(.system(size: 10, weight: .medium))
            .foregroundStyle(.secondary)
            .padding(.horizontal, 7)
            .padding(.vertical, 3.5)
            .background(
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .fill(Color.primary.opacity(0.06))
            )
    }
}

private struct DownloadPreferenceControl: View {
    @Binding var selection: DownloadContentPreference
    let options: [DownloadContentPreference]
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Namespace private var prefNamespace

    var body: some View {
        HStack(spacing: 4) {
            ForEach(options) { option in
                Button {
                    withAnimation(reduceMotion ? nil : DesignTokens.Animation.tabMorph) {
                        selection = option
                    }
                } label: {
                    ZStack {
                        if selection == option {
                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                .fill(Color.accentColor)
                                .overlay {
                                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                                        .strokeBorder(
                                            LinearGradient(
                                                colors: [Color.white.opacity(0.60), Color.white.opacity(0.15)],
                                                startPoint: .topLeading,
                                                endPoint: .bottomTrailing
                                            ),
                                            lineWidth: 0.75
                                        )
                                }
                                .shadow(color: Color.accentColor.opacity(0.35), radius: 4, x: 0, y: 2)
                                .matchedGeometryEffect(id: "activePref", in: prefNamespace)
                        }

                        HStack(spacing: 6) {
                            Image(systemName: option.icon)
                                .font(.system(size: 12, weight: .bold))
                            Text(option.title)
                                .font(.system(size: 11, weight: .semibold))
                        }
                        .foregroundStyle(selection == option ? Color.white : Color.primary.opacity(0.75))
                        .shadow(color: selection == option ? Color.black.opacity(0.20) : Color.clear, radius: 1, x: 0, y: 1)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 7)
                    }
                    .contentShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(selection == option ? .isSelected : [])
            }
        }
        .padding(3)
        .liquidGlassControl(cornerRadius: 11)
    }
}

private struct MediaFormatOptionRow: View {
    let option: YTDLPDownloadOption
    let isSelected: Bool
    let action: () -> Void
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var isHovering = false

    var body: some View {
        Button(action: action) {
            let accent = DesignTokens.Colors.adaptiveAccent(for: colorScheme)
            HStack(alignment: .center, spacing: 12) {
                ZStack {
                    Circle()
                        .fill(isSelected ? accent : Color.primary.opacity(0.08))
                        .frame(width: 24, height: 24)

                    Image(systemName: isSelected ? "checkmark" : "circle")
                        .font(.system(size: isSelected ? 11 : 15, weight: .bold))
                        .foregroundStyle(isSelected ? (colorScheme == .dark ? Color.black : Color.white) : Color.secondary)
                }

                Text(option.label)
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(.primary)
                    .lineLimit(1)

                Spacer(minLength: 8)

                if option.configuration.contentPreference != .audio && !option.detail.isEmpty {
                    Text(option.detail)
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 11)
            .frame(maxWidth: .infinity, alignment: .leading)
            .liquidGlassCard(cornerRadius: DesignTokens.Radius.medium, isHovered: isHovering, isActive: isSelected)
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
        .onHover { isHovering = $0 }
        .animation(reduceMotion ? nil : DesignTokens.Animation.hover, value: isHovering)
        .animation(reduceMotion ? nil : DesignTokens.Animation.transition, value: isSelected)
    }
}

private struct LoadingGlyph: View {
    @State private var isAnimating = false
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        HStack(spacing: 3) {
            ForEach(0..<3, id: \.self) { index in
                Circle()
                    .fill(dotColor.opacity(opacity(for: index)))
                    .frame(width: 5, height: 5)
            }
        }
        .onAppear {
            guard !reduceMotion else {
                isAnimating = false
                return
            }
            withAnimation(.easeInOut(duration: 0.8).repeatForever(autoreverses: true)) {
                isAnimating = true
            }
        }
    }

    private func opacity(for index: Int) -> Double {
        guard isAnimating else { return 0.35 }
        return 0.35 + (Double(index) * 0.18)
    }

    private var dotColor: Color {
        colorScheme == .dark ? Color.white : Color.primary
    }
}

private struct FlowLayout<Content: View>: View {
    let horizontalSpacing: CGFloat
    let verticalSpacing: CGFloat
    @ViewBuilder let content: Content

    var body: some View {
        content
            .frame(maxWidth: .infinity, alignment: .leading)
    }
}

private struct AddButtonStyle: ButtonStyle {
    @State private var isHovering = false
    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 12, weight: .bold))
            .foregroundStyle(Color.white)
            .padding(.horizontal, 14)
            .padding(.vertical, 5)
            .background(
                Capsule(style: .continuous)
                    .fill(Color.accentColor.opacity(isEnabled ? (configuration.isPressed ? 0.8 : (isHovering ? 0.9 : 1.0)) : 0.4))
            )
            .opacity(isEnabled ? 1.0 : 0.6)
            .onHover { hovering in
                isHovering = hovering
            }
            .animation(reduceMotion ? nil : DesignTokens.Animation.hover, value: isHovering)
            .animation(reduceMotion ? nil : DesignTokens.Animation.hover, value: configuration.isPressed)
            .animation(reduceMotion ? nil : DesignTokens.Animation.hover, value: isEnabled)
    }
}

private struct KeepAwakeHeaderButton: View {
    @ObservedObject var keepAwake: KeepAwakeService
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let isAwake = keepAwake.isActive
        Button {
            withAnimation(reduceMotion ? nil : DesignTokens.Animation.hover) {
                keepAwake.toggle()
            }
        } label: {
            Image(systemName: isAwake ? "cup.and.saucer.fill" : "cup.and.saucer")
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(isAwake ? Color.orange : Color.secondary)
                .frame(width: 24, height: 24)
        }
        .buttonStyle(LiquidGlassButtonStyle(tint: isAwake ? .orange : nil, isCircular: true))
        .help(isAwake ? "Keep Awake is active (\(keepAwake.remainingTimeFormatted))" : "Keep Awake")
        .accessibilityLabel("Toggle Keep Awake")
        .accessibilityValue(isAwake ? "On, \(keepAwake.remainingTimeFormatted)" : "Off")
    }
}

private struct UpdateBannerSection: View {
    @ObservedObject var updateManager: UpdateManager

    var body: some View {
        if let update = updateManager.availableUpdate, !updateManager.isUpdateNotificationSuppressed {
            HStack(spacing: 12) {
                Image(systemName: "arrow.down.app.fill")
                    .font(.system(size: 20))
                    .foregroundStyle(Color.accentColor)
                    .accessibilityHidden(true)

                VStack(alignment: .leading, spacing: 2) {
                    Text("Update Available")
                        .font(.system(size: 13, weight: .semibold))
                    Text("Version \(update.displayVersionString) is ready to install")
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                }

                Spacer()

                if updateManager.isDownloadingUpdate {
                    ProgressView(value: updateManager.updateDownloadProgress)
                        .progressViewStyle(.circular)
                        .controlSize(.small)
                        .accessibilityLabel("Downloading update")
                        .accessibilityValue("\(Int((updateManager.updateDownloadProgress * 100).rounded())) percent")
                } else {
                    Button("Install") {
                        updateManager.installUpdate()
                    }
                    .buttonStyle(LiquidGlassButtonStyle(tint: .accentColor, isProminent: true, cornerRadius: DesignTokens.Radius.chip))
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 10)
            .liquidGlassCard(cornerRadius: DesignTokens.Radius.medium, tint: Color.accentColor)
        }
    }
}
