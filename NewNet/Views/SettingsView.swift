import SwiftUI
import Sparkle
import UniformTypeIdentifiers

struct SettingsView: View {
    @ObservedObject var settings: AppSettings
    @ObservedObject var updateManager: UpdateManager
    @ObservedObject var networkMonitor: NetworkSpeedMonitor
    @ObservedObject var speedTestService: SpeedTestService
    @ObservedObject var scrobbleCoordinator: ScrobbleCoordinator
    var utilitiesCoordinator: UtilitiesCoordinator? = nil
    private let ytDLPService = YTDLPService()

    @State private var loginErrorMessage: String?
    @State private var showLoginError = false
    @State private var isUpdatingYTDLP = false
    @State private var ytdlpUpdateMessage: String?
    @State private var installedYTDLPVersion: String?
    @State private var showCustomYTDLPPath = false

    @State private var inputLastFMAPIKey = ""
    @State private var inputLastFMAPISecret = ""
    @State private var isAuthorizingLastFM = false
    @State private var isConnectingLastFM = false
    @State private var lastFMErrorMessage: String?
    @State private var showManualLastFM = false
    @State private var inputLastFMUsername = ""
    @State private var inputLastFMSessionKey = ""
    @State private var inputListenBrainzToken = ""
    @State private var isValidatingListenBrainz = false
    @State private var listenBrainzError: String?
    @State private var inputDiscordAppID = ""
    @State private var discordAppIDError: String?
    @State private var isEditingDiscordAppID = false
    @State private var draggedTab: NewNetTab?
    @State private var availableCookieSources: [BrowserCookieSource] = []
    @State private var isSafariCookiesReadable = false

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Form {
            // MARK: - 1. General
            Section("General") {
                Toggle("Open NewNet at login", isOn: launchAtLoginBinding)

                HStack(spacing: 12) {
                    Text("Panel size")
                        .font(.system(size: 13, weight: .regular))

                    Spacer()

                    Slider(value: menuBarPanelScaleBinding, in: 0.85...1.25, step: 0.05) {
                        Text("Panel size")
                    } minimumValueLabel: {
                        AnyView(
                            RoundedRectangle(cornerRadius: 2, style: .continuous)
                                .strokeBorder(Color.secondary, lineWidth: 1.25)
                                .frame(width: 9, height: 9)
                                .accessibilityHidden(true)
                        )
                    } maximumValueLabel: {
                        AnyView(
                            RoundedRectangle(cornerRadius: 2.5, style: .continuous)
                                .fill(Color.secondary)
                                .frame(width: 13, height: 13)
                                .accessibilityHidden(true)
                        )
                    }
                    .labelsHidden()
                    .frame(width: 160)
                    .accessibilityLabel("Panel size")
                    .accessibilityValue("\(Int((settings.menuBarPanelScale * 100).rounded())) percent")
                }

                Toggle("Resume downloads after app restart", isOn: autoResumeBinding)
            }

            // MARK: - Clipboard
            Section("Clipboard") {
                Toggle("Auto-copy screenshots", isOn: autoCopyScreenshotsBinding)
                    .help("Automatically copy new macOS screenshots to clipboard and history.")
            }

            // MARK: - 2. Speech-to-Text
            if let utilitiesCoordinator {
                Section("Speech-to-Text") {
                    SpeechTranscriptionSettingsSection(
                        settings: settings,
                        speechService: utilitiesCoordinator.speechTranscription
                    )
                }
            }

            // MARK: - 3. Navigation & Tabs
            Section("Navigation & Tab Ordering") {
                VStack(alignment: .leading, spacing: 8) {
                    Text("Drag or use arrows to customize tab order. Toggle the eye to show or hide tabs in the menu bar:")
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)

                    ForEach(Array(settings.tabOrder.enumerated()), id: \.element.id) { index, tab in
                        HStack(spacing: 10) {
                            Image(systemName: "line.3.horizontal")
                                .font(.system(size: 11, weight: .semibold))
                                .foregroundStyle(.secondary.opacity(0.8))
                                .frame(width: 16)
                                .help("Drag to reorder")
                                .accessibilityHidden(true)

                            Image(systemName: tab.systemImage)
                                .font(.system(size: 13, weight: .semibold))
                                .frame(width: 20)
                                .foregroundStyle(DesignTokens.Colors.adaptiveAccent(for: colorScheme))

                            Text(tab.title)
                                .font(.system(size: 12, weight: .medium))

                            Spacer()

                            HStack(spacing: 8) {
                                Button {
                                    withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.2)) {
                                        settings.toggleTabVisibility(tab)
                                    }
                                } label: {
                                    Image(systemName: settings.isTabVisible(tab) ? "eye" : "eye.slash")
                                        .font(.system(size: 11, weight: .semibold))
                                        .foregroundStyle(settings.isTabVisible(tab) ? Color.primary : Color.secondary.opacity(0.6))
                                        .frame(width: 20, height: 20)
                                }
                                .buttonStyle(.plain)
                                .accessibilityLabel(settings.isTabVisible(tab) ? "Hide \(tab.title) tab" : "Show \(tab.title) tab")
                                .help(settings.isTabVisible(tab) ? "Hide tab from menu bar" : "Show tab in menu bar")
                                .disabled(settings.isTabVisible(tab) && settings.visibleTabs.count <= 1)

                                Button {
                                    moveTabUp(at: index)
                                } label: {
                                    Image(systemName: "chevron.up")
                                        .font(.system(size: 11, weight: .bold))
                                }
                                .buttonStyle(.plain)
                                .disabled(index == 0)
                                .accessibilityLabel("Move \(tab.title) up")
                                .help("Move up")

                                Button {
                                    moveTabDown(at: index)
                                } label: {
                                    Image(systemName: "chevron.down")
                                        .font(.system(size: 11, weight: .bold))
                                }
                                .buttonStyle(.plain)
                                .disabled(index == settings.tabOrder.count - 1)
                                .accessibilityLabel("Move \(tab.title) down")
                                .help("Move down")
                            }
                        }
                        .padding(.vertical, 6)
                        .padding(.horizontal, 10)
                        .opacity(settings.isTabVisible(tab) ? 1.0 : 0.65)
                        .liquidGlassControl(isActive: draggedTab == tab)
                        .onDrag {
                            draggedTab = tab
                            return NSItemProvider(object: tab.rawValue as NSString)
                        }
                        .onDrop(of: [.text], delegate: TabDropDelegate(destinationTab: tab, settings: settings, draggedTab: $draggedTab))
                    }

                    HStack {
                        Spacer()
                        Button("Restore Default Order") {
                            withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.2)) {
                                settings.restoreDefaultTabOrder()
                            }
                        }
                        .controlSize(.small)
                    }
                    .padding(.top, 4)
                }
            }

            // MARK: - 3. Media Downloader Engine
            Section("Media Downloader Engine") {
                VStack(alignment: .leading, spacing: 10) {
                    HStack {
                        Image(systemName: "arrow.down.circle.fill")
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(DesignTokens.Colors.adaptiveAccent(for: colorScheme))

                        Text("yt-dlp Engine")
                            .font(.system(size: 12, weight: .semibold))

                        Spacer()

                        Button {
                            updateYTDLP()
                        } label: {
                            if isUpdatingYTDLP {
                                HStack(spacing: 4) {
                                    ProgressView()
                                        .controlSize(.small)
                                    Text("Updating…")
                                }
                            } else {
                                Text("Update yt-dlp")
                            }
                        }
                        .buttonStyle(LiquidGlassButtonStyle(tint: .accentColor, cornerRadius: DesignTokens.Radius.chip))
                        .controlSize(.small)
                        .disabled(isUpdatingYTDLP)
                    }

                    HStack {
                        Text("Status")
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)

                        Spacer()

                        if let version = installedYTDLPVersion {
                            HStack(spacing: 5) {
                                Circle()
                                    .fill(Color.green)
                                    .frame(width: 6, height: 6)
                                Text(version)
                                    .font(.system(size: 11, weight: .medium))
                                    .foregroundStyle(.primary)
                                    .monospacedDigit()
                            }
                        } else if isUpdatingYTDLP {
                            Text("Installing…")
                                .font(.system(size: 11))
                                .foregroundStyle(.secondary)
                        } else {
                            Text("Ready on demand")
                                .font(.system(size: 11))
                                .foregroundStyle(.secondary)
                        }
                    }

                    if let message = ytdlpUpdateMessage {
                        Text(message)
                            .font(.system(size: 10, weight: .medium))
                            .foregroundStyle(.secondary)
                    }

                    DisclosureGroup("Custom Binary Path (Advanced)", isExpanded: $showCustomYTDLPPath) {
                        VStack(alignment: .leading, spacing: 4) {
                            TextField("/opt/homebrew/bin/yt-dlp", text: ytDLPPathBinding)
                                .textFieldStyle(.roundedBorder)
                                .font(.system(size: 11))

                            Text("Leave blank to use the bundled or auto-managed version.")
                                .font(.system(size: 9))
                                .foregroundStyle(.tertiary)
                        }
                        .padding(.top, 4)
                    }
                    .font(.system(size: 10))
                    .foregroundStyle(.secondary)
                }
                .padding(12)
                .liquidGlassCard(cornerRadius: DesignTokens.Radius.medium)

                // Browser Cookies & Authentication Card
                VStack(alignment: .leading, spacing: 10) {
                    HStack {
                        Image(systemName: settings.browserCookieSource.iconName)
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(DesignTokens.Colors.adaptiveAccent(for: colorScheme))

                        Text("Browser Cookies")
                            .font(.system(size: 12, weight: .semibold))

                        Spacer()

                        Picker("Browser Cookies", selection: $settings.browserCookieSource) {
                            ForEach(resolvedCookieSources) { source in
                                Text(source.displayName).tag(source)
                            }
                        }
                        .labelsHidden()
                        .pickerStyle(.menu)
                        .frame(width: 140)
                        .accessibilityLabel("Browser Cookies")
                    }

                    Text("Uses your active browser login to prevent YouTube bot verification and access age-restricted or members-only videos.")
                        .font(.system(size: 10))
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)

                    if settings.browserCookieSource == .safari {
                        if isSafariCookiesReadable {
                            HStack(spacing: 5) {
                                Image(systemName: "checkmark.circle.fill")
                                    .foregroundStyle(.green)
                                    .font(.system(size: 11))
                                Text("Safari cookies connected")
                                    .font(.system(size: 11, weight: .medium))
                                    .foregroundStyle(.secondary)
                            }
                        } else {
                            VStack(alignment: .leading, spacing: 6) {
                                HStack(alignment: .top, spacing: 6) {
                                    Image(systemName: "lock.shield")
                                        .foregroundStyle(.orange)
                                        .font(.system(size: 12))
                                        .padding(.top, 1)

                                    Text("Safari cookies require Full Disk Access in macOS System Settings so NewNet can use your active YouTube login.")
                                        .font(.system(size: 10))
                                        .foregroundStyle(.secondary)
                                        .fixedSize(horizontal: false, vertical: true)
                                }

                                Button {
                                    if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_AllFiles") {
                                        NSWorkspace.shared.open(url)
                                    }
                                } label: {
                                    HStack(spacing: 4) {
                                        Image(systemName: "arrow.up.forward.app")
                                        Text("Grant Full Disk Access…")
                                    }
                                }
                                .buttonStyle(LiquidGlassButtonStyle(tint: .accentColor, cornerRadius: DesignTokens.Radius.chip))
                                .controlSize(.small)
                                .padding(.top, 2)
                            }
                            .padding(8)
                            .liquidGlassCard(cornerRadius: DesignTokens.Radius.small, tint: .orange.opacity(0.12))
                        }
                    } else if settings.browserCookieSource == .custom {
                        VStack(alignment: .leading, spacing: 6) {
                            HStack(spacing: 6) {
                                TextField("Path to cookies.txt", text: $settings.customCookiesPath)
                                    .textFieldStyle(.roundedBorder)
                                    .font(.system(size: 11))

                                Button("Browse…") {
                                    selectCustomCookiesFile()
                                }
                                .buttonStyle(LiquidGlassButtonStyle(cornerRadius: DesignTokens.Radius.chip))
                                .controlSize(.small)
                            }

                            Text("Select a Netscape-formatted cookies.txt file exported from your browser.")
                                .font(.system(size: 9))
                                .foregroundStyle(.tertiary)
                        }
                    } else if settings.browserCookieSource != .none {
                        HStack(spacing: 5) {
                            Image(systemName: "info.circle")
                                .foregroundStyle(.secondary)
                                .font(.system(size: 11))
                            Text("NewNet will read YouTube cookies directly from \(settings.browserCookieSource.displayName).")
                                .font(.system(size: 10))
                                .foregroundStyle(.secondary)
                        }
                    }
                }
                .padding(12)
                .liquidGlassCard(cornerRadius: DesignTokens.Radius.medium)
            }

            // MARK: - 4. Music Scrobbling
            Section("Music Scrobbling") {
                VStack(spacing: 10) {
                    // Last.fm Card
                    VStack(alignment: .leading, spacing: 8) {
                        HStack {
                            Image("provider.lastfm.fill")
                                .renderingMode(.template)
                                .font(.system(size: 13, weight: .semibold))
                                .foregroundStyle(.red)
                            Text("Last.fm")
                                .font(.system(size: 12, weight: .semibold))
                            Spacer()
                            Toggle("", isOn: lastFMEnabledBinding)
                                .labelsHidden()
                                .toggleStyle(.switch)
                                .controlSize(.small)
                                .disabled(!scrobbleCoordinator.lastFMStatus.isConnected && !settings.isLastFMEnabled)
                                .accessibilityLabel("Enable Last.fm scrobbling")
                        }

                        if scrobbleCoordinator.lastFMStatus.isConnected {
                            HStack {
                                Text("Account")
                                    .font(.system(size: 11))
                                    .foregroundStyle(.secondary)
                                Spacer()
                                Text(scrobbleCoordinator.lastFMStatus.username ?? settings.lastFMUsername)
                                    .font(.system(size: 11, weight: .medium))
                                    .foregroundStyle(.primary)
                                Button("Disconnect") {
                                    isAuthorizingLastFM = false
                                    lastFMErrorMessage = nil
                                    Task {
                                        await scrobbleCoordinator.disconnectLastFM()
                                    }
                                }
                                .buttonStyle(.link)
                                .font(.system(size: 11))
                            }
                        } else if isAuthorizingLastFM {
                            VStack(alignment: .leading, spacing: 8) {
                                HStack(spacing: 6) {
                                    ProgressView()
                                        .controlSize(.small)
                                    Text("Waiting for authorization in browser…")
                                        .font(.system(size: 11, weight: .medium))
                                }

                                Text("1. In your browser, log in to Last.fm and click 'Yes, allow access'.\n2. Once approved, return here and click 'Complete Connection'.")
                                    .font(.system(size: 10))
                                    .foregroundStyle(.secondary)

                                HStack(spacing: 8) {
                                    Button(isConnectingLastFM ? "Connecting…" : "Complete Connection") {
                                        completeLastFMAuth()
                                    }
                                    .buttonStyle(LiquidGlassButtonStyle(tint: .accentColor, isProminent: true, cornerRadius: DesignTokens.Radius.chip))
                                    .controlSize(.small)
                                    .disabled(isConnectingLastFM)

                                    Button("Cancel") {
                                        scrobbleCoordinator.cancelLastFMBrowserAuth()
                                        isAuthorizingLastFM = false
                                        lastFMErrorMessage = nil
                                    }
                                    .buttonStyle(LiquidGlassButtonStyle(cornerRadius: DesignTokens.Radius.chip))
                                    .controlSize(.small)
                                    }

                                if let error = lastFMErrorMessage {
                                    Text(error)
                                        .font(.system(size: 10))
                                        .foregroundStyle(.red)
                                }
                            }
                        } else {
                            VStack(alignment: .leading, spacing: 8) {
                                Text("Connect your Last.fm account using 1-Click Official Browser Authorization.")
                                    .font(.system(size: 10))
                                    .foregroundStyle(.secondary)

                                HStack(spacing: 6) {
                                    TextField("API Key", text: $inputLastFMAPIKey)
                                        .textFieldStyle(.roundedBorder)
                                    SecureField("Shared Secret", text: $inputLastFMAPISecret)
                                        .textFieldStyle(.roundedBorder)
                                }

                                HStack {
                                    Button {
                                        startLastFMBrowserAuth()
                                    } label: {
                                        HStack(spacing: 5) {
                                            Image(systemName: "safari")
                                            Text("Connect Last.fm (Browser)")
                                        }
                                    }
                                    .buttonStyle(LiquidGlassButtonStyle(tint: .accentColor, isProminent: true, cornerRadius: DesignTokens.Radius.chip))
                                    .controlSize(.small)
                                    .disabled(inputLastFMAPIKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || inputLastFMAPISecret.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)

                                    Spacer()

                                    Link("Get API Key ↗", destination: URL(string: "https://www.last.fm/api/account/create")!)
                                        .font(.system(size: 10))
                                        .buttonStyle(.link)
                                }

                                if let error = lastFMErrorMessage {
                                    Text(error)
                                        .font(.system(size: 10))
                                        .foregroundStyle(.red)
                                }

                                DisclosureGroup("Manual Session Key (Advanced)", isExpanded: $showManualLastFM) {
                                    VStack(alignment: .leading, spacing: 6) {
                                        HStack {
                                            TextField("Username", text: $inputLastFMUsername)
                                                .textFieldStyle(.roundedBorder)
                                                .frame(width: 110)
                                            SecureField("Session Key", text: $inputLastFMSessionKey)
                                                .textFieldStyle(.roundedBorder)
                                            Button("Connect") {
                                                connectLastFMManual()
                                            }
                                            .buttonStyle(LiquidGlassButtonStyle(tint: .accentColor, isProminent: true, cornerRadius: DesignTokens.Radius.chip))
                                            .controlSize(.small)
                                            .disabled(
                                                inputLastFMUsername.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                                                    || inputLastFMSessionKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                                                    || inputLastFMAPIKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                                                    || inputLastFMAPISecret.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                                            )
                                        }
                                    }
                                    .padding(.top, 4)
                                }
                                .font(.system(size: 10))
                                .foregroundStyle(.secondary)

                                Text("Credentials are saved securely in NewNet's private encrypted vault.")
                                    .font(.system(size: 9))
                                    .foregroundStyle(.tertiary)
                            }
                        }
                    }
                    .padding(12)
                    .liquidGlassCard(cornerRadius: DesignTokens.Radius.medium)

                    // ListenBrainz Card
                    VStack(alignment: .leading, spacing: 8) {
                        HStack {
                            Image("provider.metabrainz.fill")
                                .renderingMode(.template)
                                .font(.system(size: 13, weight: .semibold))
                                .foregroundStyle(.orange)
                            Text("ListenBrainz")
                                .font(.system(size: 12, weight: .semibold))
                            Spacer()
                            Toggle("", isOn: listenBrainzEnabledBinding)
                                .labelsHidden()
                                .toggleStyle(.switch)
                                .controlSize(.small)
                                .disabled(!scrobbleCoordinator.listenBrainzStatus.isConnected && !settings.isListenBrainzEnabled)
                                .accessibilityLabel("Enable ListenBrainz scrobbling")
                        }

                        if scrobbleCoordinator.listenBrainzStatus.isConnected {
                            HStack {
                                Text("Account")
                                    .font(.system(size: 11))
                                    .foregroundStyle(.secondary)
                                Spacer()
                                Text(scrobbleCoordinator.listenBrainzStatus.username ?? settings.listenBrainzUsername)
                                    .font(.system(size: 11, weight: .medium))
                                    .foregroundStyle(.primary)
                                Button("Disconnect") {
                                    Task {
                                        await scrobbleCoordinator.disconnectListenBrainz()
                                    }
                                }
                                .buttonStyle(.link)
                                .font(.system(size: 11))
                            }
                        } else {
                            VStack(alignment: .leading, spacing: 6) {
                                HStack {
                                    SecureField("User Token", text: $inputListenBrainzToken)
                                        .textFieldStyle(.roundedBorder)
                                    Button(isValidatingListenBrainz ? "Connecting…" : "Connect") {
                                        connectListenBrainz()
                                    }
                                    .buttonStyle(LiquidGlassButtonStyle(tint: .accentColor, isProminent: true, cornerRadius: DesignTokens.Radius.chip))
                                    .disabled(inputListenBrainzToken.isEmpty || isValidatingListenBrainz)
                                }
                                if let error = listenBrainzError {
                                    Text(error)
                                        .font(.system(size: 10))
                                        .foregroundStyle(.red)
                                }
                                Text("Find your User Token in your ListenBrainz profile.")
                                    .font(.system(size: 10))
                                    .foregroundStyle(.secondary)
                            }
                        }
                    }
                    .padding(12)
                    .liquidGlassCard(cornerRadius: DesignTokens.Radius.medium)

                    // Discord Rich Presence Card
                    VStack(alignment: .leading, spacing: DesignTokens.Spacing.small) {
                        HStack(spacing: DesignTokens.Spacing.small) {
                            Image("provider.discord.fill")
                                .renderingMode(.template)
                                .font(.callout.weight(.semibold))
                                .foregroundStyle(DesignTokens.Colors.adaptiveAccent(for: colorScheme))
                            Text("Discord Rich Presence")
                                .font(.subheadline.weight(.semibold))
                            Spacer()
                            Toggle("", isOn: discordEnabledBinding)
                                .labelsHidden()
                                .toggleStyle(.switch)
                                .controlSize(.small)
                                .disabled(!hasValidSavedDiscordAppID && !settings.isDiscordRichPresenceEnabled)
                                .accessibilityLabel("Enable Discord Rich Presence")
                        }

                        if hasValidSavedDiscordAppID && !isEditingDiscordAppID {
                            HStack(spacing: DesignTokens.Spacing.small) {
                                discordStatusDot
                                Text(discordCompactStatusText)
                                    .font(.caption.weight(.medium))
                                    .foregroundStyle(.secondary)
                                Spacer()
                                if settings.isDiscordRichPresenceEnabled && !scrobbleCoordinator.discordStatus.isConnected {
                                    Button("Retry") {
                                        scrobbleCoordinator.refreshDiscordPresence()
                                    }
                                    .buttonStyle(.link)
                                    .font(.caption)
                                    .accessibilityLabel("Retry Discord connection")
                                }
                                Button("Change") {
                                    inputDiscordAppID = ""
                                    discordAppIDError = nil
                                    isEditingDiscordAppID = true
                                }
                                .buttonStyle(.link)
                                .font(.caption)
                                .accessibilityLabel("Change Discord Application ID")
                            }
                        } else {
                            HStack(alignment: .center, spacing: DesignTokens.Spacing.small) {
                                TextField("Application ID", text: $inputDiscordAppID)
                                    .labelsHidden()
                                    .textFieldStyle(.roundedBorder)
                                    .font(.caption)
                                    .monospacedDigit()
                                    .onSubmit {
                                        saveDiscordApplicationID()
                                    }
                                    .accessibilityLabel("Discord Application ID")
                                    .accessibilityHint("17 to 22 digit numeric ID from the Discord Developer Portal")

                                Button("Save") {
                                    saveDiscordApplicationID()
                                }
                                .buttonStyle(LiquidGlassButtonStyle(tint: .accentColor, isProminent: true, cornerRadius: DesignTokens.Radius.chip))
                                .controlSize(.small)
                                .disabled(inputDiscordAppID.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && !hasValidSavedDiscordAppID)

                                if isEditingDiscordAppID && hasValidSavedDiscordAppID {
                                    Button("Cancel") {
                                        inputDiscordAppID = ""
                                        discordAppIDError = nil
                                        isEditingDiscordAppID = false
                                    }
                                    .buttonStyle(.link)
                                    .font(.caption)
                                }
                            }

                            if let error = discordAppIDError {
                                Text(error)
                                    .font(.caption2)
                                    .foregroundStyle(.red)
                            }

                            HStack {
                                Spacer()
                                if let portalURL = Self.discordDeveloperPortalURL {
                                    Link("Developer Portal", destination: portalURL)
                                        .font(.caption2)
                                        .buttonStyle(.link)
                                        .accessibilityLabel("Open Discord Developer Portal")
                                }
                            }
                        }
                    }
                    .padding(DesignTokens.Spacing.medium)
                    .liquidGlassCard(cornerRadius: DesignTokens.Radius.medium)

                    // Privacy notice
                    HStack(spacing: 6) {
                        Image(systemName: "lock.shield.fill")
                            .font(.system(size: 12))
                            .foregroundStyle(.secondary)
                        Text("Privacy focused, no telemetry, no analytics")
                            .font(.system(size: 11, weight: .medium))
                            .foregroundStyle(.secondary)
                    }
                    .padding(.top, 2)
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
        }
        .formStyle(.grouped)
        .scrollContentBackground(.hidden)
        .padding(DesignTokens.Spacing.small)
        .task {
            availableCookieSources = BrowserCookieSource.availableSources
            isSafariCookiesReadable = await Task.detached(priority: .utility) {
                AppSettings.isSafariCookiesReadable
            }.value

            if let savedKey = await scrobbleCoordinator.getSavedLastFMAPIKey() {
                inputLastFMAPIKey = savedKey
            }
            if let savedSecret = await scrobbleCoordinator.getSavedLastFMAPISecret() {
                inputLastFMAPISecret = savedSecret
            }
            inputDiscordAppID = ""
            isEditingDiscordAppID = false
            installedYTDLPVersion = await ytDLPService.installedVersion(settings: settings)
        }
        .onChange(of: settings.browserCookieSource) { _, newValue in
            guard newValue == .safari else { return }
            Task { @MainActor in
                isSafariCookiesReadable = await Task.detached(priority: .utility) {
                    AppSettings.isSafariCookiesReadable
                }.value
            }
        }
        .alert("Unable to Update Login Item", isPresented: $showLoginError) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(loginErrorMessage ?? "NewNet could not update the login item.")
        }
    }

    private var resolvedCookieSources: [BrowserCookieSource] {
        guard !availableCookieSources.isEmpty else {
            return settings.browserCookieSource == .none ? [.none] : [.none, settings.browserCookieSource]
        }
        if availableCookieSources.contains(settings.browserCookieSource) {
            return availableCookieSources
        }
        return availableCookieSources + [settings.browserCookieSource]
    }

    private var ytDLPPathBinding: Binding<String> {
        Binding(
            get: { settings.ytDLPPath },
            set: { settings.ytDLPPath = $0 }
        )
    }

    private func updateYTDLP() {
        isUpdatingYTDLP = true
        ytdlpUpdateMessage = nil

        Task { @MainActor in
            do {
                _ = try await ytDLPService.update(settings: settings)
                let version = await ytDLPService.installedVersion(settings: settings) ?? "Up to date"
                installedYTDLPVersion = version
                ytdlpUpdateMessage = "yt-dlp is updated to \(version)."
            } catch {
                ytdlpUpdateMessage = error.localizedDescription
            }
            isUpdatingYTDLP = false
        }
    }

    private var autoResumeBinding: Binding<Bool> {
        Binding(
            get: { settings.autoResumeDownloads },
            set: { settings.autoResumeDownloads = $0 }
        )
    }

    private var autoCopyScreenshotsBinding: Binding<Bool> {
        Binding(
            get: { settings.autoCopyScreenshotsToClipboard },
            set: { settings.autoCopyScreenshotsToClipboard = $0 }
        )
    }

    private var launchAtLoginBinding: Binding<Bool> {
        Binding(
            get: { settings.launchAtLogin },
            set: { newValue in
                do {
                    try LaunchAtLoginManager.setEnabled(newValue)
                    settings.launchAtLogin = LaunchAtLoginManager.isEnabled
                } catch {
                    loginErrorMessage = error.localizedDescription
                    showLoginError = true
                    settings.launchAtLogin = LaunchAtLoginManager.isEnabled
                }
            }
        )
    }

    private var menuBarPanelScaleBinding: Binding<Double> {
        Binding(
            get: { settings.menuBarPanelScale },
            set: { settings.menuBarPanelScale = $0 }
        )
    }

    private var lastFMEnabledBinding: Binding<Bool> {
        Binding(
            get: { settings.isLastFMEnabled },
            set: { settings.isLastFMEnabled = $0 }
        )
    }

    private var listenBrainzEnabledBinding: Binding<Bool> {
        Binding(
            get: { settings.isListenBrainzEnabled },
            set: { settings.isListenBrainzEnabled = $0 }
        )
    }

    private var discordEnabledBinding: Binding<Bool> {
        Binding(
            get: { settings.isDiscordRichPresenceEnabled },
            set: { settings.isDiscordRichPresenceEnabled = $0 }
        )
    }

    private static let discordDeveloperPortalURL = URL(string: "https://discord.com/developers/applications")

    private var hasValidSavedDiscordAppID: Bool {
        DiscordIPCFraming.isValidApplicationID(settings.discordApplicationID)
    }

    private var discordCompactStatusText: String {
        guard settings.isDiscordRichPresenceEnabled else { return "Off" }
        switch scrobbleCoordinator.discordStatus {
        case .connected: return "Connected"
        case .waitingForDiscord: return "Waiting for Discord"
        case .needsApplicationID: return "Needs Application ID"
        case .error(let message): return message
        case .disabled: return "Off"
        }
    }

    @ViewBuilder
    private var discordStatusDot: some View {
        Circle()
            .fill(scrobbleCoordinator.discordStatus.indicatorColor(isEnabled: settings.isDiscordRichPresenceEnabled))
            .frame(width: 6, height: 6)
            .accessibilityHidden(true)
    }

    private func saveDiscordApplicationID() {
        let trimmed = inputDiscordAppID.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty {
            discordAppIDError = nil
            settings.discordApplicationID = ""
            if settings.isDiscordRichPresenceEnabled {
                settings.isDiscordRichPresenceEnabled = false
            }
            isEditingDiscordAppID = false
            return
        }
        guard DiscordIPCFraming.isValidApplicationID(trimmed) else {
            discordAppIDError = "Enter 17–22 digits."
            return
        }
        discordAppIDError = nil
        inputDiscordAppID = ""
        isEditingDiscordAppID = false
        settings.discordApplicationID = trimmed
    }

    private func moveTabUp(at index: Int) {
        guard index > 0 else { return }
        var order = settings.tabOrder
        order.swapAt(index, index - 1)
        settings.tabOrder = order
    }

    private func moveTabDown(at index: Int) {
        guard index < settings.tabOrder.count - 1 else { return }
        var order = settings.tabOrder
        order.swapAt(index, index + 1)
        settings.tabOrder = order
    }

    private func startLastFMBrowserAuth() {
        lastFMErrorMessage = nil
        Task { @MainActor in
            do {
                let url = try await scrobbleCoordinator.startLastFMBrowserAuth(
                    apiKey: inputLastFMAPIKey,
                    apiSecret: inputLastFMAPISecret
                )
                NSWorkspace.shared.open(url)
                isAuthorizingLastFM = true
            } catch {
                lastFMErrorMessage = error.localizedDescription
            }
        }
    }

    private func completeLastFMAuth() {
        lastFMErrorMessage = nil
        isConnectingLastFM = true
        Task { @MainActor in
            do {
                _ = try await scrobbleCoordinator.completeLastFMBrowserAuth()
                isAuthorizingLastFM = false
            } catch {
                lastFMErrorMessage = error.localizedDescription
            }
            isConnectingLastFM = false
        }
    }

    private func connectLastFMManual() {
        let username = inputLastFMUsername.trimmingCharacters(in: .whitespacesAndNewlines)
        let sessionKey = inputLastFMSessionKey.trimmingCharacters(in: .whitespacesAndNewlines)
        let apiKey = inputLastFMAPIKey.trimmingCharacters(in: .whitespacesAndNewlines)
        let apiSecret = inputLastFMAPISecret.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !username.isEmpty, !sessionKey.isEmpty, !apiKey.isEmpty, !apiSecret.isEmpty else { return }
        inputLastFMSessionKey = ""
        Task { @MainActor in
            await scrobbleCoordinator.connectLastFMWithSession(
                username: username,
                sessionKey: sessionKey,
                apiKey: apiKey,
                apiSecret: apiSecret
            )
        }
    }

    private func connectListenBrainz() {
        let token = inputListenBrainzToken.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !token.isEmpty else { return }
        isValidatingListenBrainz = true
        listenBrainzError = nil

        Task { @MainActor in
            do {
                _ = try await scrobbleCoordinator.connectListenBrainz(token: token)
                inputListenBrainzToken = ""
            } catch {
                listenBrainzError = error.localizedDescription
            }
            isValidatingListenBrainz = false
        }
    }

    private func selectCustomCookiesFile() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.prompt = "Choose"
        panel.message = "Choose a Netscape cookies.txt file"

        if panel.runModal() == .OK, let url = panel.url {
            settings.customCookiesPath = url.path(percentEncoded: false)
        }
    }
}

struct TabDropDelegate: DropDelegate {
    let destinationTab: NewNetTab
    let settings: AppSettings
    @Binding var draggedTab: NewNetTab?

    func dropEntered(info: DropInfo) {
        guard let dragged = draggedTab,
              dragged != destinationTab,
              let from = settings.tabOrder.firstIndex(of: dragged),
              let to = settings.tabOrder.firstIndex(of: destinationTab) else { return }

        withAnimation(.easeInOut(duration: 0.2)) {
            settings.tabOrder.swapAt(from, to)
        }
    }

    func dropUpdated(info: DropInfo) -> DropProposal? {
        DropProposal(operation: .move)
    }

    func performDrop(info: DropInfo) -> Bool {
        draggedTab = nil
        return true
    }
}
