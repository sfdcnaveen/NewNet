import SwiftUI
import AppKit

struct MusicDashboardView: View {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorSchemeContrast) private var contrast
    @ObservedObject var scrobbleCoordinator: ScrobbleCoordinator
    @ObservedObject var settings: AppSettings
    var onOpenSettings: (() -> Void)?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            headerSection
            currentTrackSection
            recentScrobblesSection
        }
    }

    private var headerSection: some View {
        HStack {
            Text("Music Scrobbling")
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(.secondary)
            Spacer()
            if let onOpenSettings = onOpenSettings {
                Button {
                    onOpenSettings()
                } label: {
                    Image(systemName: "slider.horizontal.3")
                        .font(.system(size: 11, weight: .medium))
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Music Scrobbling Settings")
                .help("Music Scrobbling Settings")
            }
        }
    }

    private var currentTrackSection: some View {
        Group {
            if let track = scrobbleCoordinator.currentTrack {
                let glowPrimary = resolvedPrimaryGlowColor
                let glowSecondary = resolvedSecondaryGlowColor

                VStack(alignment: .leading, spacing: DesignTokens.Spacing.medium) {
                    // Header row: player name + provider fill-state symbols
                    HStack(spacing: DesignTokens.Spacing.small) {
                        Label(track.player.rawValue, systemImage: track.player.iconName)
                            .font(.system(size: 10, weight: .medium))
                            .foregroundStyle(.secondary)
                        Spacer()
                        providerSymbolsCluster
                    }

                    // Horizontal hero layout inspired by macOS Now Playing
                    HStack(alignment: .center, spacing: 14) {
                        NowPlayingArtworkView(
                            image: scrobbleCoordinator.currentTrackArtworkImage,
                            primaryGlow: glowPrimary,
                            secondaryGlow: glowSecondary
                        )

                        VStack(alignment: .leading, spacing: 3) {
                            Text(track.title)
                                .font(.system(size: 15, weight: .bold))
                                .foregroundStyle(.primary)
                                .lineLimit(1)

                            Text(track.artist)
                                .font(.system(size: 12, weight: .medium))
                                .foregroundStyle(.secondary)
                                .lineLimit(1)

                            if let album = track.album, !album.isEmpty {
                                Text(album)
                                    .font(.system(size: 11, weight: .regular))
                                    .foregroundStyle(.tertiary)
                                    .lineLimit(1)
                            }

                            mediaControlsSection
                                .padding(.top, 8)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }

                    PlaybackProgressView(
                        scrobbleCoordinator: scrobbleCoordinator,
                        track: track,
                        accentColor: glowPrimary
                    )
                }
                .padding(14)
                .liquidGlassCard(cornerRadius: 18)
                .animation(reduceMotion ? nil : .easeInOut(duration: 0.45), value: scrobbleCoordinator.currentTrackArtworkURL)
            } else {
                HStack(spacing: 10) {
                    Image(systemName: "music.note")
                        .font(.system(size: 16))
                        .foregroundStyle(.secondary)

                    VStack(alignment: .leading, spacing: 2) {
                        Text("No Music Playing")
                            .font(.system(size: 12, weight: .medium))
                        Text("Play a track in Apple Music or Spotify to scrobble.")
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    providerSymbolsCluster
                }
                .padding(12)
                .liquidGlassCard(cornerRadius: DesignTokens.Radius.medium)
            }
        }
    }

    private var resolvedPrimaryGlowColor: Color {
        if let rgb = scrobbleCoordinator.currentTrackPrimaryColor {
            return Color(red: rgb.red, green: rgb.green, blue: rgb.blue)
        }
        return DesignTokens.Colors.adaptiveAccent(for: colorScheme)
    }

    private var resolvedSecondaryGlowColor: Color {
        if let rgb = scrobbleCoordinator.currentTrackSecondaryColor {
            return Color(red: rgb.red, green: rgb.green, blue: rgb.blue)
        }
        return resolvedPrimaryGlowColor.opacity(0.6)
    }

    private var providerSymbolsCluster: some View {
        let lastFMEnabled = settings.isLastFMEnabled && scrobbleCoordinator.lastFMStatus.isConnected
        let lastFMFilled = lastFMEnabled && scrobbleCoordinator.currentTrackLastFMScrobbled
        let lastFMFailed = lastFMEnabled && scrobbleCoordinator.currentTrackLastFMFailed

        let listenBrainzEnabled = settings.isListenBrainzEnabled && scrobbleCoordinator.listenBrainzStatus.isConnected
        let listenBrainzFilled = listenBrainzEnabled && scrobbleCoordinator.currentTrackListenBrainzScrobbled
        let listenBrainzFailed = listenBrainzEnabled && scrobbleCoordinator.currentTrackListenBrainzFailed

        let discordEnabled = settings.isDiscordRichPresenceEnabled
        let discordFilled = discordEnabled
            && scrobbleCoordinator.discordStatus.isConnected
            && scrobbleCoordinator.isDiscordActivityActive
        let discordFailed: Bool = {
            guard discordEnabled else { return false }
            if case .error = scrobbleCoordinator.discordStatus { return true }
            return false
        }()

        return HStack(spacing: DesignTokens.Spacing.small) {
            providerStatusSymbol(
                symbolName: lastFMFilled ? "provider.lastfm.fill" : "provider.lastfm",
                isEnabled: lastFMEnabled,
                isFilled: lastFMFilled,
                isFailed: lastFMFailed,
                helpText: lastFMHelpText
            )

            providerStatusSymbol(
                symbolName: listenBrainzFilled ? "provider.metabrainz.fill" : "provider.metabrainz",
                isEnabled: listenBrainzEnabled,
                isFilled: listenBrainzFilled,
                isFailed: listenBrainzFailed,
                helpText: listenBrainzHelpText
            )

            providerStatusSymbol(
                symbolName: discordFilled ? "provider.discord.fill" : "provider.discord",
                isEnabled: discordEnabled,
                isFilled: discordFilled,
                isFailed: discordFailed,
                helpText: discordHelpText
            )
        }
    }

    private func providerStatusSymbol(
        symbolName: String,
        isEnabled: Bool,
        isFilled: Bool,
        isFailed: Bool,
        helpText: String
    ) -> some View {
        let tint: Color = {
            if isFailed { return .red }
            if isFilled { return DesignTokens.Colors.adaptiveAccent(for: colorScheme) }
            return isEnabled ? .secondary : Color.secondary.opacity(0.32)
        }()

        return Image(symbolName)
            .renderingMode(.template)
            .font(.system(size: 13, weight: .regular))
            .foregroundStyle(tint)
            .frame(width: 18, height: 18)
            .contentTransition(reduceMotion ? .identity : .opacity)
            .animation(reduceMotion ? nil : .easeInOut(duration: 0.2), value: isFilled)
            .help(helpText)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(helpText)
    }

    private var lastFMHelpText: String {
        guard settings.isLastFMEnabled else { return "Last.fm: Off" }
        guard scrobbleCoordinator.lastFMStatus.isConnected else {
            return "Last.fm: \(scrobbleCoordinator.lastFMStatus.displayTitle)"
        }
        if scrobbleCoordinator.currentTrackLastFMScrobbled { return "Last.fm: Scrobbled" }
        if scrobbleCoordinator.currentTrackLastFMFailed { return "Last.fm: Scrobble failed" }
        return "Last.fm: Waiting to scrobble"
    }

    private var listenBrainzHelpText: String {
        guard settings.isListenBrainzEnabled else { return "ListenBrainz: Off" }
        guard scrobbleCoordinator.listenBrainzStatus.isConnected else {
            return "ListenBrainz: \(scrobbleCoordinator.listenBrainzStatus.displayTitle)"
        }
        if scrobbleCoordinator.currentTrackListenBrainzScrobbled { return "ListenBrainz: Scrobbled" }
        if scrobbleCoordinator.currentTrackListenBrainzFailed { return "ListenBrainz: Scrobble failed" }
        return "ListenBrainz: Waiting to scrobble"
    }

    private var discordHelpText: String {
        guard settings.isDiscordRichPresenceEnabled else { return "Discord: Off" }
        if scrobbleCoordinator.discordStatus.isConnected && scrobbleCoordinator.isDiscordActivityActive {
            return "Discord: Active on profile"
        }
        return "Discord: \(scrobbleCoordinator.discordStatus.detailLabel)"
    }

    private var mediaControlsSection: some View {
        HStack(spacing: 16) {
            Button {
                scrobbleCoordinator.previousTrack()
            } label: {
                Image(systemName: "backward.fill")
                    .font(.system(size: 14))
                    .frame(width: 28, height: 28)
            }
            .buttonStyle(MediaControlGlyphButtonStyle())
            .accessibilityLabel("Previous Track")
            .help("Previous Track")

            Button {
                scrobbleCoordinator.togglePlayPause()
            } label: {
                Image(systemName: scrobbleCoordinator.playbackState.isPlaying ? "pause.fill" : "play.fill")
                    .font(.system(size: 15, weight: .bold))
                    .foregroundStyle(colorScheme == .dark ? Color.black : Color.white)
                    .frame(width: 36, height: 36)
                    .background(Circle().fill(colorScheme == .dark ? Color.white : Color.primary))
                    .shadow(color: Color.black.opacity(0.22), radius: 5, y: 2)
            }
            .buttonStyle(ScaleButtonStyle())
            .accessibilityLabel(scrobbleCoordinator.playbackState.isPlaying ? "Pause" : "Play")
            .help(scrobbleCoordinator.playbackState.isPlaying ? "Pause" : "Play")

            Button {
                scrobbleCoordinator.nextTrack()
            } label: {
                Image(systemName: "forward.fill")
                    .font(.system(size: 14))
                    .frame(width: 28, height: 28)
            }
            .buttonStyle(MediaControlGlyphButtonStyle())
            .accessibilityLabel("Next Track")
            .help("Next Track")
        }
    }

    private var recentScrobblesSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Recent Scrobbles")
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(.secondary)

            if scrobbleCoordinator.scrobbleHistory.isEmpty {
                Text("No recent scrobbles")
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .center)
                    .padding(.vertical, 12)
                    .liquidGlassCard(cornerRadius: DesignTokens.Radius.medium)
            } else {
                VStack(spacing: 6) {
                    ForEach(scrobbleCoordinator.scrobbleHistory.prefix(5)) { item in
                        HStack(spacing: 8) {
                            Image(systemName: item.track.player.iconName)
                                .font(.system(size: 11))
                                .foregroundStyle(.secondary)
                                .frame(width: 16)

                            VStack(alignment: .leading, spacing: 1) {
                                Text(item.track.title)
                                    .font(.system(size: 11, weight: .medium))
                                    .lineLimit(1)
                                Text(item.track.artist)
                                    .font(.system(size: 10))
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                            }

                            Spacer()

                            Text(TimeFormatting.relativeTimeString(from: item.timestamp))
                                .font(.system(size: 9))
                                .foregroundStyle(.tertiary)
                                .monospacedDigit()
                        }
                        .padding(.horizontal, 10)
                        .padding(.vertical, 6)
                        .liquidGlassCard(cornerRadius: DesignTokens.Radius.small)
                    }
                }
            }
        }
    }
}

private struct NowPlayingArtworkView: View {
    let image: NSImage?
    let primaryGlow: Color
    let secondaryGlow: Color

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorSchemeContrast) private var contrast

    var body: some View {
        let size: CGFloat = 88
        let cornerRadius: CGFloat = 12
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)

        ZStack {
            if !reduceTransparency && contrast != .increased {
                if let image {
                    Image(nsImage: image)
                        .resizable()
                        .aspectRatio(contentMode: .fill)
                        .frame(width: size, height: size)
                        .blur(radius: 10)
                        .opacity(colorScheme == .dark ? 0.38 : 0.24)
                        .scaleEffect(1.03)
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                } else {
                    shape
                        .fill(
                            LinearGradient(
                                colors: [primaryGlow.opacity(0.24), secondaryGlow.opacity(0.12)],
                                startPoint: .topLeading,
                                endPoint: .bottomTrailing
                            )
                        )
                        .frame(width: size, height: size)
                        .blur(radius: 8)
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                }
            }

            if let image {
                Image(nsImage: image)
                    .resizable()
                    .aspectRatio(contentMode: .fill)
                    .frame(width: size, height: size)
                    .clipShape(shape)
                    .overlay {
                        shape.strokeBorder(
                            Color.white.opacity(colorScheme == .dark ? 0.18 : 0.45),
                            lineWidth: 0.75
                        )
                    }
                    .shadow(color: primaryGlow.opacity(colorScheme == .dark ? 0.28 : 0.18), radius: 8, x: 0, y: 2)
                    .transition(.opacity)
                    .accessibilityLabel("Album artwork")
            } else {
                shape
                    .fill(Color.primary.opacity(colorScheme == .dark ? 0.08 : 0.05))
                    .frame(width: size, height: size)
                    .overlay {
                        Image(systemName: "music.note")
                            .font(.system(size: 26, weight: .medium))
                            .foregroundStyle(.secondary.opacity(0.65))
                    }
                    .overlay {
                        shape.strokeBorder(
                            Color.white.opacity(colorScheme == .dark ? 0.14 : 0.35),
                            lineWidth: 0.75
                        )
                    }
                    .accessibilityHidden(true)
            }
        }
        .frame(width: size, height: size)
    }
}

private struct PlaybackProgressView: View {
    @ObservedObject var scrobbleCoordinator: ScrobbleCoordinator
    let track: TrackMetadata
    let accentColor: Color

    var body: some View {
        let pos = scrobbleCoordinator.playbackState.position
        let dur = track.duration
        let progress = dur > 0 ? min(max(pos / dur, 0), 1.0) : 0

        VStack(spacing: 4) {
            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    Capsule()
                        .fill(Color.secondary.opacity(0.22))
                        .frame(height: 3.5)
                    Capsule()
                        .fill(accentColor)
                        .frame(width: geo.size.width * CGFloat(progress), height: 3.5)
                    Circle()
                        .fill(Color.white)
                        .frame(width: 9, height: 9)
                        .shadow(color: Color.black.opacity(0.18), radius: 2)
                        .offset(x: max(0, min(geo.size.width * CGFloat(progress) - 4.5, geo.size.width - 9)))
                }
            }
            .frame(height: 9)

            HStack {
                Text(TimeFormatting.formatTimestamp(pos))
                    .font(.system(size: 9, weight: .medium))
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
                Spacer()
                Text(TimeFormatting.formatTimestamp(dur))
                    .font(.system(size: 9, weight: .medium))
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Playback progress")
        .accessibilityValue("\(TimeFormatting.formatTimestamp(pos)) of \(TimeFormatting.formatTimestamp(dur))")
    }
}

extension DiscordIPCStatus {
    func indicatorColor(isEnabled: Bool) -> Color {
        guard isEnabled else { return Color.secondary.opacity(0.4) }
        switch self {
        case .connected:
            return .green
        case .waitingForDiscord, .needsApplicationID:
            return .orange
        case .error:
            return .red
        case .disabled:
            return Color.secondary.opacity(0.4)
        }
    }
}
