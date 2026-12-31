import Foundation
import Combine
import AppKit

@MainActor
final class ScrobbleCoordinator: ObservableObject {
    @Published private(set) var currentTrack: TrackMetadata?
    @Published private(set) var playbackState: PlaybackState = .stopped
    @Published private(set) var submissionStatus: ScrobbleSubmissionStatus = .idle
    @Published private(set) var scrobbleHistory: [ScrobbleHistoryItem] = []

    @Published private(set) var lastFMStatus: ProviderConnectionStatus = .disconnected
    @Published private(set) var listenBrainzStatus: ProviderConnectionStatus = .disconnected
    @Published private(set) var discordStatus: DiscordIPCStatus = .disabled
    @Published private(set) var currentTrackLastFMScrobbled = false
    @Published private(set) var currentTrackListenBrainzScrobbled = false
    @Published private(set) var currentTrackLastFMFailed = false
    @Published private(set) var currentTrackListenBrainzFailed = false
    @Published private(set) var isDiscordActivityActive = false
    @Published private(set) var currentTrackArtworkURL: URL?
    @Published private(set) var currentTrackArtworkImage: NSImage?
    @Published private(set) var currentTrackPrimaryColor: ArtworkRGB?
    @Published private(set) var currentTrackSecondaryColor: ArtworkRGB?

    private let settings: AppSettings
    private let detectionService: MusicDetectionServiceProtocol
    private let lastFMService: LastFMServiceProtocol
    private let listenBrainzService: ListenBrainzServiceProtocol
    private let discordService: DiscordRichPresenceServiceProtocol
    private let artworkService: AlbumArtworkServiceProtocol
    private let keychain: KeychainManager

    private var cancellables: Set<AnyCancellable> = []
    private var artworkLookupTask: Task<Void, Never>?
    private var pollTimer: Timer?
    private var isPolling = false
    private var hasScrobbledCurrentTrack = false
    private var hasAttemptedScrobble = false
    private var pendingLastFMAuth: (apiKey: String, apiSecret: String, token: String)?
    private var accumulatedPlayTime: TimeInterval = 0
    private var trackStartedAt: Date?
    private var lastPollDate: Date?
    private var lastObservedPosition: TimeInterval = 0
    private var hasSubmittedNowPlaying = false
    private var lastDiscordPayload: DiscordPresencePayload?
    private var isSyncingDiscord = false

    // Keychain keys
    static let keyLastFMSessionKey = "scrobble.lastfm.sessionKey"
    static let keyLastFMUsername = "scrobble.lastfm.username"
    static let keyLastFMAPIKey = "scrobble.lastfm.apiKey"
    static let keyLastFMAPISecret = "scrobble.lastfm.apiSecret"
    static let keyListenBrainzToken = "scrobble.listenbrainz.token"
    static let keyListenBrainzUsername = "scrobble.listenbrainz.username"

    init(
        settings: AppSettings,
        detectionService: MusicDetectionServiceProtocol? = nil,
        lastFMService: LastFMServiceProtocol = LastFMService.shared,
        listenBrainzService: ListenBrainzServiceProtocol = ListenBrainzService.shared,
        discordService: DiscordRichPresenceServiceProtocol = DiscordRichPresenceService(),
        artworkService: AlbumArtworkServiceProtocol = AlbumArtworkService.shared,
        keychain: KeychainManager = .shared
    ) {
        self.settings = settings
        self.detectionService = detectionService ?? MusicDetectionService()
        self.lastFMService = lastFMService
        self.listenBrainzService = listenBrainzService
        self.discordService = discordService
        self.artworkService = artworkService
        self.keychain = keychain

        observeDiscordSettings()

        Task { [weak self] in
            await self?.restoreProviderSessions()
        }
        let isTesting = ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil || NSClassFromString("XCTestCase") != nil
        if !isTesting {
            NotificationCenter.default.publisher(for: NSApplication.willTerminateNotification)
                .sink { [weak self] _ in
                    self?.discordService.disconnectSynchronously()
                }
                .store(in: &cancellables)
            startPolling()
        }
    }

    isolated deinit {
        pollTimer?.invalidate()
        artworkLookupTask?.cancel()
    }

    func startPolling() {
        pollTimer?.invalidate()
        pollTimer = Timer.scheduledTimer(withTimeInterval: 2.0, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                await self?.pollPlayback()
            }
        }
    }

    func pollPlayback() async {
        guard !isPolling else { return }
        isPolling = true
        defer { isPolling = false }
        let result = await detectionService.detectCurrentPlayback()
        handleDetectionResult(result)
    }

    private func handleDetectionResult(_ result: DetectionResult) {
        let now = Date()
        defer { lastPollDate = now }

        guard let detectedTrack = result.track else {
            if currentTrack != nil {
                currentTrack = nil
                playbackState = .stopped
                submissionStatus = .idle
                resetTrackSession()
                clearResolvedArtwork()
            }
            syncDiscordPresence(track: nil, state: .stopped, now: now)
            return
        }

        let isSameTrack = detectedTrack.isSameTrack(as: currentTrack)
        if !isSameTrack {
            // New track detected
            clearResolvedArtwork()
            currentTrack = detectedTrack
            playbackState = result.state
            resetTrackSession()
            trackStartedAt = now
            lastObservedPosition = result.state.position
            resolveArtworkIfNeeded(for: detectedTrack)

            if result.state.isPlaying {
                submissionStatus = .detected
                submitNowPlaying(for: detectedTrack)
            } else {
                submissionStatus = .idle
            }
            syncDiscordPresence(track: detectedTrack, state: result.state, now: now)
            return
        }

        // Same track continuing: preserve resolved artworkURL (e.g., Apple Music iTunes lookup)
        let effectiveTrack = trackWithResolvedArtwork(detectedTrack)
        currentTrack = effectiveTrack
        playbackState = result.state

        let currentPos = result.state.position

        // Handle loop / replay of the same track
        if currentPos < 5.0 && lastObservedPosition > 20.0 {
            hasScrobbledCurrentTrack = false
            hasAttemptedScrobble = false
            currentTrackLastFMScrobbled = false
            currentTrackListenBrainzScrobbled = false
            currentTrackLastFMFailed = false
            currentTrackListenBrainzFailed = false
            accumulatedPlayTime = currentPos
            trackStartedAt = now
        }

        guard result.state.isPlaying else {
            // Paused
            lastObservedPosition = currentPos
            syncDiscordPresence(track: effectiveTrack, state: result.state, now: now)
            return
        }

        syncDiscordPresence(track: effectiveTrack, state: result.state, now: now)

        if !hasSubmittedNowPlaying {
            submitNowPlaying(for: detectedTrack)
        }

        // Calculate delta playback
        let posDelta = currentPos - lastObservedPosition
        let timeDelta = lastPollDate != nil ? now.timeIntervalSince(lastPollDate!) : 2.0

        if posDelta > 0 {
            accumulatedPlayTime += posDelta
        } else if timeDelta > 0 && timeDelta < 5.0 {
            accumulatedPlayTime += timeDelta
        }
        lastObservedPosition = currentPos

        // Check eligibility: track scrobbles after 30 seconds of playback
        let duration = detectedTrack.duration
        let minDuration: TimeInterval = 30.0
        let threshold: TimeInterval = min(30.0, max(duration, 30.0))

        if duration < minDuration {
            submissionStatus = .idle
            return
        }

        if hasScrobbledCurrentTrack {
            submissionStatus = .scrobbled
        } else if hasAttemptedScrobble {
            // Scrobble was already attempted for this play session; prevent repeating failed submissions every poll
        } else {
            let effectivePlayTime = max(accumulatedPlayTime, currentPos)
            let remaining = max(0, threshold - effectivePlayTime)
            if remaining > 0 {
                submissionStatus = .waitingForEligibility(remainingSeconds: remaining)
            } else {
                // Eligible to scrobble!
                hasAttemptedScrobble = true
                scrobbleTrack(detectedTrack, at: trackStartedAt ?? now.addingTimeInterval(-effectivePlayTime))
            }
        }
    }

    private func resetTrackSession() {
        hasScrobbledCurrentTrack = false
        hasAttemptedScrobble = false
        hasSubmittedNowPlaying = false
        currentTrackLastFMScrobbled = false
        currentTrackListenBrainzScrobbled = false
        currentTrackLastFMFailed = false
        currentTrackListenBrainzFailed = false
        accumulatedPlayTime = 0
        lastObservedPosition = 0
    }

    private func submitNowPlaying(for track: TrackMetadata) {
        hasSubmittedNowPlaying = true

        if settings.isLastFMEnabled, case .connected = lastFMStatus {
            Task { [weak self] in
                guard let self else { return }
                guard let apiKey = await self.getEffectiveLastFMAPIKey(),
                      let apiSecret = await self.getEffectiveLastFMAPISecret(),
                      let sk = await self.keychain.get(key: Self.keyLastFMSessionKey) else {
                    return
                }
                do {
                    try await self.lastFMService.updateNowPlaying(
                        track: track,
                        apiKey: apiKey,
                        apiSecret: apiSecret,
                        sessionKey: sk
                    )
                } catch {
                    // Non-fatal, now-playing is best-effort
                }
            }
        }

        if settings.isListenBrainzEnabled, case .connected = listenBrainzStatus {
            Task { [weak self] in
                guard let self else { return }
                guard let token = await self.keychain.get(key: Self.keyListenBrainzToken) else {
                    return
                }
                do {
                    try await self.listenBrainzService.updateNowPlaying(track: track, token: token)
                } catch {
                    // Non-fatal, now-playing is best-effort
                }
            }
        }
    }

    private func scrobbleTrack(_ track: TrackMetadata, at timestamp: Date) {
        let lastFMActive = settings.isLastFMEnabled && lastFMStatus.isConnected
        let listenBrainzActive = settings.isListenBrainzEnabled && listenBrainzStatus.isConnected

        guard lastFMActive || listenBrainzActive else {
            return
        }

        // Clamp timestamp to safely be in the past (never in the future)
        let scrobbleDate = min(timestamp, Date().addingTimeInterval(-20))

        Task {
            var lastFMResult: ProviderScrobbleResult?
            var listenBrainzResult: ProviderScrobbleResult?

            if lastFMActive {
                if let apiKey = await getEffectiveLastFMAPIKey(),
                   let apiSecret = await getEffectiveLastFMAPISecret(),
                   let sk = await keychain.get(key: Self.keyLastFMSessionKey) {
                    do {
                        try await lastFMService.scrobble(
                            track: track,
                            timestamp: scrobbleDate,
                            apiKey: apiKey,
                            apiSecret: apiSecret,
                            sessionKey: sk
                        )
                        lastFMResult = ProviderScrobbleResult(success: true, message: nil)
                    } catch {
                        lastFMResult = ProviderScrobbleResult(success: false, message: error.localizedDescription)
                    }
                } else {
                    lastFMResult = ProviderScrobbleResult(
                        success: false,
                        message: "Last.fm API credentials are missing. Reconnect in Settings."
                    )
                }
            }

            if listenBrainzActive {
                if let token = await keychain.get(key: Self.keyListenBrainzToken) {
                    do {
                        try await listenBrainzService.scrobble(
                            track: track,
                            timestamp: scrobbleDate,
                            token: token
                        )
                        listenBrainzResult = ProviderScrobbleResult(success: true, message: nil)
                    } catch {
                        listenBrainzResult = ProviderScrobbleResult(success: false, message: error.localizedDescription)
                    }
                }
            }

            let historyItem = ScrobbleHistoryItem(
                timestamp: scrobbleDate,
                track: track,
                lastFMResult: lastFMResult,
                listenBrainzResult: listenBrainzResult
            )

            await MainActor.run {
                if let existingIndex = self.scrobbleHistory.firstIndex(where: { $0.track.isSameTrack(as: track) }) {
                    self.scrobbleHistory[existingIndex] = historyItem
                } else {
                    self.scrobbleHistory.insert(historyItem, at: 0)
                }

                if self.scrobbleHistory.count > 50 {
                    self.scrobbleHistory.removeLast()
                }

                guard self.currentTrack?.isSameTrack(as: track) == true else { return }

                // Check overall & per-provider status
                self.currentTrackLastFMScrobbled = (lastFMResult?.success == true)
                self.currentTrackListenBrainzScrobbled = (listenBrainzResult?.success == true)
                self.currentTrackLastFMFailed = (lastFMResult?.success == false)
                self.currentTrackListenBrainzFailed = (listenBrainzResult?.success == false)

                let hasFailure = (lastFMResult?.success == false) || (listenBrainzResult?.success == false)
                let hasSuccess = (lastFMResult?.success == true) || (listenBrainzResult?.success == true)

                if hasSuccess {
                    self.hasScrobbledCurrentTrack = true
                    self.submissionStatus = .scrobbled
                } else if hasFailure {
                    self.hasScrobbledCurrentTrack = false
                    let errMsg = lastFMResult?.message ?? listenBrainzResult?.message ?? "Submission failed"
                    self.submissionStatus = .failed(reason: errMsg)
                }
            }
        }
    }

    // MARK: - Playback Controls

    func togglePlayPause() {
        let player = currentTrack?.player
        Task {
            await detectionService.togglePlayPause(player: player)
            try? await Task.sleep(nanoseconds: 300_000_000)
            await pollPlayback()
        }
    }

    func nextTrack() {
        let player = currentTrack?.player
        Task {
            await detectionService.nextTrack(player: player)
            try? await Task.sleep(nanoseconds: 400_000_000)
            await pollPlayback()
        }
    }

    func previousTrack() {
        let player = currentTrack?.player
        Task {
            await detectionService.previousTrack(player: player)
            try? await Task.sleep(nanoseconds: 400_000_000)
            await pollPlayback()
        }
    }

    // MARK: - Last.fm Browser Authorization

    func startLastFMBrowserAuth(apiKey: String, apiSecret: String) async throws -> URL {
        let trimmedKey = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedSecret = apiSecret.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedKey.isEmpty, !trimmedSecret.isEmpty else {
            throw LastFMError.apiError(code: 0, message: "API Key and Shared Secret are required.")
        }

        let token = try await lastFMService.generateAuthToken(apiKey: trimmedKey)
        var components = URLComponents(string: "https://www.last.fm/api/auth/")
        components?.queryItems = [
            URLQueryItem(name: "api_key", value: trimmedKey),
            URLQueryItem(name: "token", value: token)
        ]
        guard let authURL = components?.url else {
            throw LastFMError.invalidURL
        }

        pendingLastFMAuth = (apiKey: trimmedKey, apiSecret: trimmedSecret, token: token)
        return authURL
    }

    func completeLastFMBrowserAuth() async throws -> String {
        guard let pending = pendingLastFMAuth else {
            throw LastFMError.noSession
        }

        lastFMStatus = .connecting
        do {
            let session = try await lastFMService.createSession(
                apiKey: pending.apiKey,
                apiSecret: pending.apiSecret,
                token: pending.token
            )
            await connectLastFMWithSession(
                username: session.username,
                sessionKey: session.sessionKey,
                apiKey: pending.apiKey,
                apiSecret: pending.apiSecret
            )
            pendingLastFMAuth = nil
            return session.username
        } catch {
            lastFMStatus = .error(message: error.localizedDescription)
            throw error
        }
    }

    func cancelLastFMBrowserAuth() {
        pendingLastFMAuth = nil
        Task { [weak self] in
            await self?.restoreProviderSessions()
        }
    }

    // MARK: - Last.fm Account Management

    func connectLastFMWithSession(username: String, sessionKey: String, apiKey: String? = nil, apiSecret: String? = nil) async {
        let savedUser = await keychain.save(key: Self.keyLastFMUsername, value: username)
        let savedSession = await keychain.save(key: Self.keyLastFMSessionKey, value: sessionKey)
        var savedSecrets = savedUser && savedSession
        if let apiKey, !apiKey.isEmpty {
            let savedAPIKey = await keychain.save(key: Self.keyLastFMAPIKey, value: apiKey)
            savedSecrets = savedSecrets && savedAPIKey
        }
        if let apiSecret, !apiSecret.isEmpty {
            let savedAPISecret = await keychain.save(key: Self.keyLastFMAPISecret, value: apiSecret)
            savedSecrets = savedSecrets && savedAPISecret
        }

        guard savedSecrets else {
            lastFMStatus = .error(message: "Failed to save Last.fm credentials securely.")
            return
        }

        settings.lastFMUsername = username
        settings.isLastFMEnabled = true
        lastFMStatus = .connected(username: username)
    }

    func disconnectLastFM() async {
        let deletedUser = await keychain.delete(key: Self.keyLastFMUsername)
        let deletedSession = await keychain.delete(key: Self.keyLastFMSessionKey)
        let deletedKey = await keychain.delete(key: Self.keyLastFMAPIKey)
        let deletedSecret = await keychain.delete(key: Self.keyLastFMAPISecret)

        guard deletedUser && deletedSession && deletedKey && deletedSecret else {
            lastFMStatus = .error(message: "Failed to remove saved Last.fm credentials.")
            return
        }

        settings.lastFMUsername = ""
        settings.isLastFMEnabled = false
        lastFMStatus = .disconnected
    }

    func getSavedLastFMAPIKey() async -> String? {
        await keychain.get(key: Self.keyLastFMAPIKey)
    }

    func getSavedLastFMAPISecret() async -> String? {
        await keychain.get(key: Self.keyLastFMAPISecret)
    }

    func getEffectiveLastFMAPIKey() async -> String? {
        guard let key = await keychain.get(key: Self.keyLastFMAPIKey), !key.isEmpty else {
            return nil
        }
        return key
    }

    func getEffectiveLastFMAPISecret() async -> String? {
        guard let secret = await keychain.get(key: Self.keyLastFMAPISecret), !secret.isEmpty else {
            return nil
        }
        return secret
    }

    // MARK: - ListenBrainz Account Management

    func connectListenBrainz(token: String) async throws -> String {
        listenBrainzStatus = .connecting
        do {
            let (_, username) = try await listenBrainzService.validateToken(token)
            let savedToken = await keychain.save(key: Self.keyListenBrainzToken, value: token)
            let savedUser = await keychain.save(key: Self.keyListenBrainzUsername, value: username)
            guard savedToken && savedUser else {
                throw ListenBrainzError.submissionFailed("Failed to save ListenBrainz token securely.")
            }

            settings.listenBrainzUsername = username
            settings.isListenBrainzEnabled = true
            listenBrainzStatus = .connected(username: username)
            return username
        } catch {
            listenBrainzStatus = .error(message: error.localizedDescription)
            throw error
        }
    }

    func disconnectListenBrainz() async {
        let deletedToken = await keychain.delete(key: Self.keyListenBrainzToken)
        let deletedUser = await keychain.delete(key: Self.keyListenBrainzUsername)
        guard deletedToken && deletedUser else {
            listenBrainzStatus = .error(message: "Failed to remove saved ListenBrainz token.")
            return
        }

        settings.listenBrainzUsername = ""
        settings.isListenBrainzEnabled = false
        listenBrainzStatus = .disconnected
    }

    // MARK: - Album Artwork Resolution

    private func clearResolvedArtwork() {
        artworkLookupTask?.cancel()
        artworkLookupTask = nil
        currentTrackArtworkURL = nil
        currentTrackArtworkImage = nil
        currentTrackPrimaryColor = nil
        currentTrackSecondaryColor = nil
    }

    private func trackWithResolvedArtwork(_ track: TrackMetadata) -> TrackMetadata {
        guard track.artworkURL == nil, let resolvedURL = currentTrackArtworkURL else {
            return track
        }
        return TrackMetadata(
            title: track.title,
            artist: track.artist,
            album: track.album,
            albumArtist: track.albumArtist,
            duration: track.duration,
            player: track.player,
            artworkData: track.artworkData,
            artworkURL: resolvedURL
        )
    }

    private func resolveArtworkIfNeeded(for track: TrackMetadata) {
        artworkLookupTask?.cancel()
        let service = self.artworkService
        artworkLookupTask = Task { [weak self] in
            let result = await service.resolveArtwork(for: track)
            guard !Task.isCancelled, let self else { return }
            guard let active = self.currentTrack, active.isSameTrack(as: track) else { return }

            let effectiveURL = active.artworkURL ?? result.artworkURL
            self.currentTrackArtworkURL = effectiveURL
            if let data = result.imageData, let image = NSImage(data: data) {
                self.currentTrackArtworkImage = image
            }
            self.currentTrackPrimaryColor = result.primaryColor
            self.currentTrackSecondaryColor = result.secondaryColor

            if effectiveURL != nil {
                let updatedTrack = self.trackWithResolvedArtwork(active)
                self.currentTrack = updatedTrack
                if self.playbackState.isPlaying {
                    self.syncDiscordPresence(track: updatedTrack, state: self.playbackState, now: Date())
                }
            }
        }
    }

    // MARK: - Discord Rich Presence

    func refreshDiscordPresence() {
        lastDiscordPayload = nil
        isDiscordActivityActive = false
        guard settings.isDiscordRichPresenceEnabled else {
            discordStatus = .disabled
            Task { [weak self] in
                await self?.discordService.disconnect()
            }
            return
        }

        let appID = settings.discordApplicationID.trimmingCharacters(in: .whitespacesAndNewlines)
        guard DiscordIPCFraming.isValidApplicationID(appID) else {
            discordStatus = .needsApplicationID
            Task { [weak self] in
                await self?.discordService.disconnect()
            }
            return
        }

        let track = currentTrack
        let state = playbackState
        Task { [weak self] in
            guard let self else { return }
            await self.discordService.disconnect()
            guard self.settings.isDiscordRichPresenceEnabled else {
                self.discordStatus = .disabled
                return
            }
            if let track, state.isPlaying {
                self.syncDiscordPresence(track: track, state: state, now: Date(), force: true)
            } else {
                self.discordStatus = .waitingForDiscord
            }
        }
    }

    private func observeDiscordSettings() {
        settings.$isDiscordRichPresenceEnabled
            .removeDuplicates()
            .dropFirst()
            .receive(on: RunLoop.main)
            .sink { [weak self] enabled in
                guard let self else { return }
                if !enabled {
                    self.lastDiscordPayload = nil
                    self.isDiscordActivityActive = false
                    self.discordStatus = .disabled
                    Task { [weak self] in
                        await self?.discordService.disconnect()
                    }
                } else {
                    self.refreshDiscordPresence()
                }
            }
            .store(in: &cancellables)

        settings.$discordApplicationID
            .removeDuplicates()
            .dropFirst()
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in
                guard let self, self.settings.isDiscordRichPresenceEnabled else { return }
                self.refreshDiscordPresence()
            }
            .store(in: &cancellables)

        updateInitialDiscordStatus()
    }

    private func updateInitialDiscordStatus() {
        if !settings.isDiscordRichPresenceEnabled {
            discordStatus = .disabled
        } else if !DiscordIPCFraming.isValidApplicationID(settings.discordApplicationID) {
            discordStatus = .needsApplicationID
        } else {
            discordStatus = .waitingForDiscord
        }
    }

    func syncDiscordPresence(
        track: TrackMetadata?,
        state: PlaybackState,
        now: Date = Date(),
        force: Bool = false
    ) {
        guard settings.isDiscordRichPresenceEnabled else {
            if discordStatus != .disabled {
                discordStatus = .disabled
            }
            return
        }

        let appID = settings.discordApplicationID.trimmingCharacters(in: .whitespacesAndNewlines)
        guard DiscordIPCFraming.isValidApplicationID(appID) else {
            discordStatus = .needsApplicationID
            return
        }

        guard !isSyncingDiscord else { return }

        if let track, state.isPlaying {
            let payload = DiscordPresencePayload(track: track, position: state.position, now: now)
            if !force,
               isDiscordActivityActive,
               discordStatus.isConnected,
               payload.isEquivalent(to: lastDiscordPayload) {
                return
            }

            isSyncingDiscord = true
            Task { [weak self] in
                guard let self else { return }
                let result = await self.discordService.updateActivity(payload, applicationID: appID)
                self.isSyncingDiscord = false
                guard self.settings.isDiscordRichPresenceEnabled else {
                    self.discordStatus = .disabled
                    return
                }
                self.discordStatus = result.status
                if result.status.isConnected {
                    if result.didSend {
                        self.lastDiscordPayload = payload
                        self.isDiscordActivityActive = true
                    }
                } else {
                    self.isDiscordActivityActive = false
                }
            }
        } else {
            // Track stopped or paused: clear once if active, or opportunistically reflect waiting state.
            guard force || isDiscordActivityActive || discordStatus == .needsApplicationID else {
                return
            }
            isSyncingDiscord = true
            Task { [weak self] in
                guard let self else { return }
                let status = await self.discordService.clearActivity(applicationID: appID)
                self.isSyncingDiscord = false
                guard self.settings.isDiscordRichPresenceEnabled else {
                    self.discordStatus = .disabled
                    return
                }
                self.discordStatus = status
                self.lastDiscordPayload = nil
                self.isDiscordActivityActive = false
            }
        }
    }

    // MARK: - Persistence Restoration

    private func restoreProviderSessions() async {
        if let username = await keychain.get(key: Self.keyLastFMUsername),
           let sk = await keychain.get(key: Self.keyLastFMSessionKey),
           !username.isEmpty, !sk.isEmpty {
            lastFMStatus = .connected(username: username)
            settings.lastFMUsername = username
        } else {
            lastFMStatus = .disconnected
        }

        if let username = await keychain.get(key: Self.keyListenBrainzUsername),
           let token = await keychain.get(key: Self.keyListenBrainzToken),
           !username.isEmpty, !token.isEmpty {
            listenBrainzStatus = .connected(username: username)
            settings.listenBrainzUsername = username
        } else {
            listenBrainzStatus = .disconnected
        }
    }
}
