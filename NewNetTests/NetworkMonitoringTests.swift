import XCTest
import CryptoKit
import Darwin
@testable import NewNet

@MainActor
final class NetworkMonitoringTests: XCTestCase {
    func testNetworkProcessParserKeepsCommaInProcessName() {
        let output = "time,,bytes_in,bytes_out,\n12:00:00,Codex (Aperitif,123.456,1000,200,\n"
        let samples = NetworkSpeedMonitor.parseProcessOutput(output)

        XCTAssertEqual(samples.count, 1)
        XCTAssertEqual(samples.first?.name, "Codex (Aperitif,123")
        XCTAssertEqual(samples.first?.downloadBytesPerSecond, 1000)
        XCTAssertEqual(samples.first?.uploadBytesPerSecond, 200)
    }

    func testNetworkProcessUsageTotal() {
        let usage = NetworkProcessUsage(id: 1, name: "Test", downloadBytesPerSecond: 10, uploadBytesPerSecond: 5)
        XCTAssertEqual(usage.totalBytesPerSecond, 15)
    }
}

@MainActor
final class TabOrderAndNavigationTests: XCTestCase {
    private var testDefaults: UserDefaults!
    private var suiteName: String!

    override func setUp() async throws {
        try await super.setUp()
        suiteName = "test.newnet.tabs.\(UUID().uuidString)"
        testDefaults = UserDefaults(suiteName: suiteName)!
    }

    override func tearDown() async throws {
        testDefaults.removePersistentDomain(forName: suiteName)
        try await super.tearDown()
    }

    func testDefaultTabOrder() {
        let settings = AppSettings(defaults: testDefaults)
        XCTAssertEqual(settings.tabOrder, [.network, .ytdlp, .music, .clipboard, .utilities])
    }

    func testReorderTabs() {
        let settings = AppSettings(defaults: testDefaults)
        settings.tabOrder = [.music, .network, .ytdlp, .clipboard, .utilities]
        XCTAssertEqual(settings.tabOrder, [.music, .network, .ytdlp, .clipboard, .utilities])

        // Verify persistence across new instance
        let reloaded = AppSettings(defaults: testDefaults)
        XCTAssertEqual(reloaded.tabOrder, [.music, .network, .ytdlp, .clipboard, .utilities])
    }

    func testRestoreDefaultTabOrder() {
        let settings = AppSettings(defaults: testDefaults)
        settings.tabOrder = [.ytdlp, .music, .network, .clipboard, .utilities]
        XCTAssertEqual(settings.tabOrder, [.ytdlp, .music, .network, .clipboard, .utilities])

        settings.restoreDefaultTabOrder()
        XCTAssertEqual(settings.tabOrder, [.network, .ytdlp, .music, .clipboard, .utilities])
    }

    func testTabOrderDeduplicationAndFallback() {
        // Storing invalid/partial tab list in UserDefaults
        testDefaults.set(["music", "invalid_tab", "music"], forKey: "settings.tabOrder")
        let settings = AppSettings(defaults: testDefaults)

        // Missing default tabs should be appended automatically without duplicates
        XCTAssertEqual(settings.tabOrder, [.music, .network, .ytdlp, .clipboard, .utilities])
    }

    func testTabVisibilityToggleAndPersistence() {
        let settings = AppSettings(defaults: testDefaults)
        XCTAssertTrue(settings.isTabVisible(.music))
        XCTAssertEqual(settings.visibleTabs.count, 5)

        // Hide .music
        settings.toggleTabVisibility(.music)
        XCTAssertFalse(settings.isTabVisible(.music))
        XCTAssertEqual(settings.visibleTabs, [.network, .ytdlp, .clipboard, .utilities])

        // Verify persistence across new instance
        let reloaded = AppSettings(defaults: testDefaults)
        XCTAssertFalse(reloaded.isTabVisible(.music))
        XCTAssertEqual(reloaded.visibleTabs, [.network, .ytdlp, .clipboard, .utilities])

        // Unhide .music
        reloaded.toggleTabVisibility(.music)
        XCTAssertTrue(reloaded.isTabVisible(.music))
        XCTAssertEqual(reloaded.visibleTabs, [.network, .ytdlp, .music, .clipboard, .utilities])
    }

    func testCannotHideAllTabs() {
        let settings = AppSettings(defaults: testDefaults)
        // Hide 4 tabs
        settings.toggleTabVisibility(.network)
        settings.toggleTabVisibility(.ytdlp)
        settings.toggleTabVisibility(.music)
        settings.toggleTabVisibility(.clipboard)
        XCTAssertEqual(settings.visibleTabs, [.utilities])

        // Attempting to hide the last visible tab should be blocked
        settings.toggleTabVisibility(.utilities)
        XCTAssertEqual(settings.visibleTabs, [.utilities])
        XCTAssertTrue(settings.isTabVisible(.utilities))
    }

    func testRestoreDefaultOrderUnhidesAllTabs() {
        let settings = AppSettings(defaults: testDefaults)
        settings.tabOrder = [.utilities, .clipboard, .music, .ytdlp, .network]
        settings.toggleTabVisibility(.music)
        settings.toggleTabVisibility(.ytdlp)
        XCTAssertEqual(settings.visibleTabs, [.utilities, .clipboard, .network])

        settings.restoreDefaultTabOrder()
        XCTAssertEqual(settings.tabOrder, [.network, .ytdlp, .music, .clipboard, .utilities])
        XCTAssertEqual(settings.visibleTabs, [.network, .ytdlp, .music, .clipboard, .utilities])
        XCTAssertTrue(settings.isTabVisible(.music))
        XCTAssertTrue(settings.isTabVisible(.ytdlp))
    }
}

@MainActor
final class KeychainManagerTests: XCTestCase {
    private var testService: String!
    private var tempDir: URL!
    private var keychain: KeychainManager!

    override func setUp() async throws {
        try await super.setUp()
        testService = "com.newnet.test.\(UUID().uuidString)"
        tempDir = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("NewNet-KeychainTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        keychain = KeychainManager(service: testService, storageDirectory: tempDir, forceEncryptedFallback: true)
    }

    override func tearDown() async throws {
        if let keychain {
            _ = await keychain.delete(key: "test_key")
        }
        try? FileManager.default.removeItem(at: tempDir)
        try await super.tearDown()
    }

    func testSaveAndRetrieveCredential() async {
        let saved = await keychain.save(key: "test_key", value: "secret_token_123")
        XCTAssertTrue(saved)

        let retrieved = await keychain.get(key: "test_key")
        XCTAssertEqual(retrieved, "secret_token_123")
    }

    func testDeleteCredential() async {
        _ = await keychain.save(key: "test_key", value: "secret_to_delete")
        let deleted = await keychain.delete(key: "test_key")
        XCTAssertTrue(deleted)

        let retrieved = await keychain.get(key: "test_key")
        XCTAssertNil(retrieved)
    }

    func testOverwriteCredential() async {
        _ = await keychain.save(key: "test_key", value: "old_value")
        _ = await keychain.save(key: "test_key", value: "new_value")

        let retrieved = await keychain.get(key: "test_key")
        XCTAssertEqual(retrieved, "new_value")
    }

    func testVaultUsesRandomKeyAndOwnerOnlyPermissionsAndMigratesLegacyVault() async throws {
        let sanitized = testService.replacingOccurrences(of: "/", with: "-")
        let legacyURL = tempDir.appendingPathComponent("vault-\(sanitized).dat")
        let legacySeed = "\(NSUserName())-NewNet-Storage-\(sanitized)"
        let legacyKey = SymmetricKey(data: SHA256.hash(data: Data(legacySeed.utf8)))
        let legacyPayload = try JSONEncoder().encode(["migrated_secret": "token_xyz"])
        let legacySealed = try AES.GCM.seal(legacyPayload, using: legacyKey)
        XCTAssertNotNil(legacySealed.combined)
        try legacySealed.combined!.write(to: legacyURL)

        let migrated = await keychain.get(key: "migrated_secret")
        XCTAssertEqual(migrated, "token_xyz")
        XCTAssertFalse(FileManager.default.fileExists(atPath: legacyURL.path(percentEncoded: false)))

        let v2VaultURL = tempDir.appendingPathComponent("vault-v2-\(sanitized).dat")
        let masterKeyURL = tempDir.appendingPathComponent(".vault-key-\(sanitized)")
        let v2Data = try Data(contentsOf: v2VaultURL)

        // Cannot be decrypted with legacy username-derived key
        let sealedBox = try AES.GCM.SealedBox(combined: v2Data)
        XCTAssertThrowsError(try AES.GCM.open(sealedBox, using: legacyKey))

        let vaultAttrs = try FileManager.default.attributesOfItem(atPath: v2VaultURL.path(percentEncoded: false))
        let keyAttrs = try FileManager.default.attributesOfItem(atPath: masterKeyURL.path(percentEncoded: false))
        XCTAssertEqual((vaultAttrs[.posixPermissions] as? NSNumber)?.intValue, 0o600)
        XCTAssertEqual((keyAttrs[.posixPermissions] as? NSNumber)?.intValue, 0o600)
    }

    func testReadsEncryptedVaultAcrossFreshInstanceWithoutPriorSave() async {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("NewNetKeychainPersistence-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let serviceName = "com.newnet.tests.\(UUID().uuidString)"
        let writer = KeychainManager(
            service: serviceName,
            storageDirectory: tempDir,
            forceEncryptedFallback: true
        )

        let savedLastFM = await writer.save(key: "scrobble.lastfm.sessionKey", value: "session-123")
        let savedLB = await writer.save(key: "scrobble.listenbrainz.token", value: "lb-token-456")
        XCTAssertTrue(savedLastFM)
        XCTAssertTrue(savedLB)

        // Simulate a fresh launch/update reading credentials BEFORE any save() runs,
        // even when Data Protection Keychain returns errSecItemNotFound (-25300).
        let freshReader = KeychainManager(
            service: serviceName,
            storageDirectory: tempDir,
            forceEncryptedFallback: false
        )

        let readLastFM = await freshReader.get(key: "scrobble.lastfm.sessionKey")
        let readLB = await freshReader.get(key: "scrobble.listenbrainz.token")
        XCTAssertEqual(readLastFM, "session-123")
        XCTAssertEqual(readLB, "lb-token-456")

        let deleted = await freshReader.delete(key: "scrobble.listenbrainz.token")
        XCTAssertTrue(deleted)
        let deletedRead = await freshReader.get(key: "scrobble.listenbrainz.token")
        let remainingRead = await freshReader.get(key: "scrobble.lastfm.sessionKey")
        XCTAssertNil(deletedRead)
        XCTAssertEqual(remainingRead, "session-123")
    }
}

@MainActor
final class LastFMServiceTests: XCTestCase {
    func testCalculateSignature() {
        // Last.fm signature: sorted alphabetically, concatenated, append secret, md5
        let params: [String: String] = [
            "method": "auth.getSession",
            "api_key": "my_api_key",
            "token": "my_token",
            "format": "json" // Must be excluded from signature
        ]
        let secret = "my_secret"

        let sig = LastFMService.calculateSignature(parameters: params, secret: secret)

        // Expected concatenation: "api_keymy_api_keymethodauth.getSessiontokenmy_tokenmy_secret"
        let expectedString = "api_keymy_api_keymethodauth.getSessiontokenmy_tokenmy_secret"
        let expectedDigest = Insecure.MD5.hash(data: Data(expectedString.utf8))
        let expectedSig = expectedDigest.map { String(format: "%02x", $0) }.joined()

        XCTAssertEqual(sig, expectedSig)
    }

    func testSignatureExcludesFormatAndCallback() {
        let params: [String: String] = [
            "track": "Song",
            "artist": "Artist",
            "format": "json",
            "callback": "cb"
        ]
        let secret = "sec"
        let sig = LastFMService.calculateSignature(parameters: params, secret: secret)

        let expectedString = "artistArtisttrackSongsec"
        let expectedDigest = Insecure.MD5.hash(data: Data(expectedString.utf8))
        let expectedSig = expectedDigest.map { String(format: "%02x", $0) }.joined()

        XCTAssertEqual(sig, expectedSig)
    }
}

@MainActor
final class ListenBrainzServiceTests: XCTestCase {
    func testEmptyTokenThrows() async {
        let service = ListenBrainzService()
        do {
            _ = try await service.validateToken("   ")
            XCTFail("Should have thrown ListenBrainzError.emptyToken")
        } catch let error as ListenBrainzError {
            XCTAssertEqual(error, .emptyToken)
        } catch {
            XCTFail("Unexpected error: \(error)")
        }
    }
}

// MARK: - Mocks for Scrobble Coordinator Testing

@MainActor
private final class MockMusicDetection: MusicDetectionServiceProtocol {
    var stubbedResult: DetectionResult = DetectionResult(track: nil, state: .stopped, player: .appleMusic)
    var togglePlayPauseCount = 0
    var nextTrackCount = 0
    var previousTrackCount = 0

    func detectCurrentPlayback() async -> DetectionResult {
        return stubbedResult
    }

    func togglePlayPause(player: MusicPlayerApp?) async {
        togglePlayPauseCount += 1
    }

    func nextTrack(player: MusicPlayerApp?) async {
        nextTrackCount += 1
    }

    func previousTrack(player: MusicPlayerApp?) async {
        previousTrackCount += 1
    }
}

private final class MockLastFM: LastFMServiceProtocol, @unchecked Sendable {
    var nowPlayingCallCount = 0
    var scrobbleCallCount = 0
    var lastScrobbledTrack: TrackMetadata?
    var shouldFail = false

    func generateAuthToken(apiKey: String) async throws -> String {
        return "mock_token"
    }

    func createSession(apiKey: String, apiSecret: String, token: String) async throws -> (username: String, sessionKey: String) {
        return ("mock_user", "mock_session_key")
    }

    func updateNowPlaying(track: TrackMetadata, apiKey: String, apiSecret: String, sessionKey: String) async throws {
        nowPlayingCallCount += 1
    }

    func scrobble(track: TrackMetadata, timestamp: Date, apiKey: String, apiSecret: String, sessionKey: String) async throws {
        if shouldFail {
            throw LastFMError.serverError("Simulated failure")
        }
        scrobbleCallCount += 1
        lastScrobbledTrack = track
    }
}

private final class MockListenBrainz: ListenBrainzServiceProtocol, @unchecked Sendable {
    var nowPlayingCallCount = 0
    var scrobbleCallCount = 0
    var lastScrobbledTrack: TrackMetadata?
    var shouldFail = false

    func validateToken(_ token: String) async throws -> (valid: Bool, username: String) {
        if shouldFail {
            throw ListenBrainzError.invalidToken("Invalid")
        }
        return (true, "mock_lb_user")
    }

    func updateNowPlaying(track: TrackMetadata, token: String) async throws {
        nowPlayingCallCount += 1
    }

    func scrobble(track: TrackMetadata, timestamp: Date, token: String) async throws {
        if shouldFail {
            throw ListenBrainzError.submissionFailed("Simulated LB failure")
        }
        scrobbleCallCount += 1
        lastScrobbledTrack = track
    }
}

@MainActor
final class ScrobbleCoordinatorTests: XCTestCase {
    private var testDefaults: UserDefaults!
    private var suiteName: String!
    private var settings: AppSettings!
    private var keychain: KeychainManager!
    private var mockDetection: MockMusicDetection!
    private var mockLastFM: MockLastFM!
    private var mockListenBrainz: MockListenBrainz!
    private var coordinator: ScrobbleCoordinator!

    override func setUp() async throws {
        try await super.setUp()
        suiteName = "test.newnet.scrobble.\(UUID().uuidString)"
        testDefaults = UserDefaults(suiteName: suiteName)!
        settings = AppSettings(defaults: testDefaults)
        let tempVaultDir = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("NewNet-ScrobbleKeychain-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempVaultDir, withIntermediateDirectories: true)
        keychain = KeychainManager(
            service: "com.newnet.test.\(UUID().uuidString)",
            storageDirectory: tempVaultDir,
            forceEncryptedFallback: true
        )
        mockDetection = MockMusicDetection()
        mockLastFM = MockLastFM()
        mockListenBrainz = MockListenBrainz()

        coordinator = ScrobbleCoordinator(
            settings: settings,
            detectionService: mockDetection,
            lastFMService: mockLastFM,
            listenBrainzService: mockListenBrainz,
            artworkService: MockAlbumArtworkService(),
            keychain: keychain
        )
    }

    override func tearDown() async throws {
        testDefaults.removePersistentDomain(forName: suiteName)
        try await super.tearDown()
    }

    func testTrackDetectionAndNowPlaying() async {
        await coordinator.connectLastFMWithSession(
            username: "testuser",
            sessionKey: "test_sk",
            apiKey: "test_api_key",
            apiSecret: "test_api_secret"
        )
        settings.isLastFMEnabled = true

        let track = TrackMetadata(
            title: "Midnight City",
            artist: "M83",
            album: "Hurry Up, We're Dreaming",
            duration: 243.0,
            player: .appleMusic
        )

        mockDetection.stubbedResult = DetectionResult(
            track: track,
            state: .playing(position: 10.0),
            player: .appleMusic
        )

        await coordinator.pollPlayback()

        XCTAssertEqual(coordinator.currentTrack?.title, "Midnight City")
        XCTAssertEqual(coordinator.currentTrack?.artist, "M83")
        XCTAssertTrue(coordinator.playbackState.isPlaying)

        // Give Task a brief tick to fire now playing
        try? await Task.sleep(nanoseconds: 50_000_000)
        XCTAssertEqual(mockLastFM.nowPlayingCallCount, 1)
    }

    func testEligibilityAndDuplicatePrevention() async {
        await coordinator.connectLastFMWithSession(
            username: "testuser",
            sessionKey: "test_sk",
            apiKey: "test_api_key",
            apiSecret: "test_api_secret"
        )
        settings.isLastFMEnabled = true

        let track = TrackMetadata(
            title: "Get Lucky",
            artist: "Daft Punk",
            duration: 100.0,
            player: .spotify
        )

        // Initial play at pos 0
        mockDetection.stubbedResult = DetectionResult(
            track: track,
            state: .playing(position: 0.0),
            player: .spotify
        )
        await coordinator.pollPlayback()

        // Track is 100s, threshold is 30s. At pos 20, not eligible yet
        mockDetection.stubbedResult = DetectionResult(
            track: track,
            state: .playing(position: 20.0),
            player: .spotify
        )
        await coordinator.pollPlayback()
        XCTAssertEqual(mockLastFM.scrobbleCallCount, 0)

        // At pos 32s, threshold (30s) exceeded -> Scrobble triggers!
        mockDetection.stubbedResult = DetectionResult(
            track: track,
            state: .playing(position: 32.0),
            player: .spotify
        )
        await coordinator.pollPlayback()

        // Wait for scrobble Task
        try? await Task.sleep(nanoseconds: 250_000_000)
        XCTAssertEqual(mockLastFM.scrobbleCallCount, 1)
        XCTAssertEqual(mockLastFM.lastScrobbledTrack?.title, "Get Lucky")

        // Subsequent poll of the same track continuing must NOT scrobble again (Duplicate Prevention)
        mockDetection.stubbedResult = DetectionResult(
            track: track,
            state: .playing(position: 70.0),
            player: .spotify
        )
        await coordinator.pollPlayback()
        try? await Task.sleep(nanoseconds: 100_000_000)
        XCTAssertEqual(mockLastFM.scrobbleCallCount, 1, "Duplicate scrobble must be prevented")
    }

    func testScrobbleFailureDoesNotDuplicateHistory() async {
        await coordinator.connectLastFMWithSession(
            username: "testuser",
            sessionKey: "test_sk",
            apiKey: "test_api_key",
            apiSecret: "test_api_secret"
        )
        settings.isLastFMEnabled = true
        mockLastFM.shouldFail = true

        let track = TrackMetadata(
            title: "Aeroplane",
            artist: "Sushin Shyam",
            duration: 147.0,
            player: .appleMusic
        )

        // Initial play at pos 0
        mockDetection.stubbedResult = DetectionResult(track: track, state: .playing(position: 0.0), player: .appleMusic)
        await coordinator.pollPlayback()

        // At pos 35s, threshold exceeded -> Scrobble triggers but fails
        mockDetection.stubbedResult = DetectionResult(track: track, state: .playing(position: 35.0), player: .appleMusic)
        await coordinator.pollPlayback()
        try? await Task.sleep(nanoseconds: 250_000_000)

        XCTAssertEqual(coordinator.scrobbleHistory.count, 1)
        XCTAssertEqual(coordinator.scrobbleHistory.first?.lastFMResult?.success, false)

        // Subsequent polls must NOT trigger scrobble again or add duplicate history entries
        mockDetection.stubbedResult = DetectionResult(track: track, state: .playing(position: 37.0), player: .appleMusic)
        await coordinator.pollPlayback()
        try? await Task.sleep(nanoseconds: 100_000_000)

        mockDetection.stubbedResult = DetectionResult(track: track, state: .playing(position: 40.0), player: .appleMusic)
        await coordinator.pollPlayback()
        try? await Task.sleep(nanoseconds: 100_000_000)

        XCTAssertEqual(coordinator.scrobbleHistory.count, 1, "Failed scrobbles must NOT duplicate in history")
        XCTAssertEqual(mockLastFM.scrobbleCallCount, 0, "Failed scrobble must not be retried every poll tick")
    }

    func testLastFMBrowserAuthFlow() async throws {
        let authURL = try await coordinator.startLastFMBrowserAuth(apiKey: "custom_key", apiSecret: "custom_secret")
        XCTAssertTrue(authURL.absoluteString.contains("api_key=custom_key"))
        XCTAssertTrue(authURL.absoluteString.contains("token=mock_token"))

        let username = try await coordinator.completeLastFMBrowserAuth()
        XCTAssertEqual(username, "mock_user")
        XCTAssertTrue(coordinator.lastFMStatus.isConnected)
        let savedSession = await keychain.get(key: ScrobbleCoordinator.keyLastFMSessionKey)
        let savedAPIKey = await keychain.get(key: ScrobbleCoordinator.keyLastFMAPIKey)
        let savedAPISecret = await keychain.get(key: ScrobbleCoordinator.keyLastFMAPISecret)
        XCTAssertEqual(savedSession, "mock_session_key")
        XCTAssertEqual(savedAPIKey, "custom_key")
        XCTAssertEqual(savedAPISecret, "custom_secret")
    }

    func testPlaybackControls() async {
        coordinator.togglePlayPause()
        try? await Task.sleep(nanoseconds: 350_000_000)
        XCTAssertEqual(mockDetection.togglePlayPauseCount, 1)

        coordinator.nextTrack()
        try? await Task.sleep(nanoseconds: 450_000_000)
        XCTAssertEqual(mockDetection.nextTrackCount, 1)

        coordinator.previousTrack()
        try? await Task.sleep(nanoseconds: 450_000_000)
        XCTAssertEqual(mockDetection.previousTrackCount, 1)
    }

    func testShortTrackNotEligible() async {
        await coordinator.connectLastFMWithSession(
            username: "testuser",
            sessionKey: "test_sk",
            apiKey: "test_api_key",
            apiSecret: "test_api_secret"
        )
        settings.isLastFMEnabled = true

        // Track under 30 seconds
        let shortTrack = TrackMetadata(
            title: "Intro",
            artist: "The xx",
            duration: 20.0,
            player: .appleMusic
        )

        mockDetection.stubbedResult = DetectionResult(
            track: shortTrack,
            state: .playing(position: 15.0),
            player: .appleMusic
        )
        await coordinator.pollPlayback()
        try? await Task.sleep(nanoseconds: 100_000_000)

        XCTAssertEqual(mockLastFM.scrobbleCallCount, 0, "Tracks under 30 seconds must not be scrobbled")
    }

    func testProviderIndependence() async {
        // Connect both Last.fm and ListenBrainz
        await coordinator.connectLastFMWithSession(
            username: "test_lastfm",
            sessionKey: "sk",
            apiKey: "test_api_key",
            apiSecret: "test_api_secret"
        )
        _ = try? await coordinator.connectListenBrainz(token: "lb_token")

        settings.isLastFMEnabled = true
        settings.isListenBrainzEnabled = true

        // Simulate Last.fm network error while ListenBrainz succeeds
        mockLastFM.shouldFail = true
        mockListenBrainz.shouldFail = false

        let track = TrackMetadata(
            title: "Starboy",
            artist: "The Weeknd",
            duration: 60.0,
            player: .appleMusic
        )

        mockDetection.stubbedResult = DetectionResult(track: track, state: .playing(position: 0), player: .appleMusic)
        await coordinator.pollPlayback()

        mockDetection.stubbedResult = DetectionResult(track: track, state: .playing(position: 35), player: .appleMusic)
        await coordinator.pollPlayback()

        try? await Task.sleep(nanoseconds: 250_000_000)

        // ListenBrainz succeeded even though Last.fm failed
        XCTAssertEqual(mockListenBrainz.scrobbleCallCount, 1)
        XCTAssertEqual(mockLastFM.scrobbleCallCount, 0)
        XCTAssertFalse(coordinator.currentTrackLastFMScrobbled)
        XCTAssertTrue(coordinator.currentTrackLastFMFailed)
        XCTAssertTrue(coordinator.currentTrackListenBrainzScrobbled)
        XCTAssertFalse(coordinator.currentTrackListenBrainzFailed)
    }

    func testDisconnectRemovesCredentialsAndDisables() async {
        await coordinator.connectLastFMWithSession(
            username: "lfm_user",
            sessionKey: "lfm_sk",
            apiKey: "test_api_key",
            apiSecret: "test_api_secret"
        )
        XCTAssertTrue(coordinator.lastFMStatus.isConnected)
        let savedSession = await keychain.get(key: ScrobbleCoordinator.keyLastFMSessionKey)
        XCTAssertEqual(savedSession, "lfm_sk")

        await coordinator.disconnectLastFM()
        XCTAssertFalse(coordinator.lastFMStatus.isConnected)
        XCTAssertFalse(settings.isLastFMEnabled)
        let deletedSession = await keychain.get(key: ScrobbleCoordinator.keyLastFMSessionKey)
        XCTAssertNil(deletedSession)
    }

    func testNoHardcodedLastFMCredentialsWhenNotSaved() async {
        let effectiveKey = await coordinator.getEffectiveLastFMAPIKey()
        let effectiveSecret = await coordinator.getEffectiveLastFMAPISecret()
        XCTAssertNil(effectiveKey)
        XCTAssertNil(effectiveSecret)
    }

    func testTransferLimiterSupportsSub64KBLimitsAndCancellation() async throws {
        let limiter = TransferLimiter()
        try await limiter.awaitPermit(for: 2048, limitKBps: 10)

        let cancelledTask = Task {
            // 200 KB at 1 KB/s triggers multi-window sleep that must cancel promptly
            try await limiter.awaitPermit(for: 200_000, limitKBps: 1)
        }
        cancelledTask.cancel()
        do {
            try await cancelledTask.value
            XCTFail("Expected CancellationError")
        } catch is CancellationError {
            // Expected
        }
    }

    func testBinaryDownloadVerificationRejectsUntrustedURLsAndComputesSHA256() throws {
        XCTAssertThrowsError(try BinaryDownloadVerification.validateTrustedHTTPSURL(URL(string: "http://github.com/yt-dlp/yt-dlp")!))
        XCTAssertThrowsError(try BinaryDownloadVerification.validateTrustedHTTPSURL(URL(string: "https://evil.example.com/yt-dlp")!))
        XCTAssertNoThrow(try BinaryDownloadVerification.validateTrustedHTTPSURL(URL(string: "https://github.com/yt-dlp/yt-dlp/releases/latest/download/yt-dlp_macos")!))

        let sampleFile = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("sha-test-\(UUID().uuidString)")
        try Data("hello newnet".utf8).write(to: sampleFile)
        defer { try? FileManager.default.removeItem(at: sampleFile) }
        let digest = try BinaryDownloadVerification.sha256Hex(ofFileAt: sampleFile)
        let expected = SHA256.hash(data: Data("hello newnet".utf8)).map { String(format: "%02x", $0) }.joined()
        XCTAssertEqual(digest, expected)
    }
}

@MainActor
final class YTDLPServiceHostTests: XCTestCase {
    func testCanHandleRedditAndSocialUrls() {
        let service = YTDLPService()
        XCTAssertTrue(service.canHandle(URL(string: "https://www.reddit.com/r/videos/comments/xyz/test/")!))
        XCTAssertTrue(service.canHandle(URL(string: "https://redd.it/xyz123")!))
        XCTAssertTrue(service.canHandle(URL(string: "https://v.redd.it/xyz123")!))
        XCTAssertTrue(service.canHandle(URL(string: "https://tiktok.com/@user/video/123")!))
        XCTAssertTrue(service.canHandle(URL(string: "https://www.youtube.com/watch?v=dQw4w9WgXcQ")!))
        XCTAssertFalse(service.canHandle(URL(string: "https://example.com/file.zip")!))
    }

    func testIsRedditDetection() {
        XCTAssertTrue(YTDLPService.isReddit(url: URL(string: "https://www.reddit.com/r/TeluguMusicMelodies/comments/1jhucee")!))
        XCTAssertTrue(YTDLPService.isReddit(url: URL(string: "https://reddit.com/r/videos/s/7I6q5d2a9x")!))
        XCTAssertTrue(YTDLPService.isReddit(url: URL(string: "https://v.redd.it/381tdwqjceqe1")!))
        XCTAssertTrue(YTDLPService.isReddit(url: URL(string: "https://redd.it/1jhucee")!))
        XCTAssertFalse(YTDLPService.isReddit(url: URL(string: "https://youtube.com/watch?v=123")!))
    }

    func testBuildAudioOptionsReturnsThreeOptions() {
        let service = YTDLPService()
        let formats = [
            YTDLPInspectionFormat(
                formatId: "140",
                formatNote: "medium",
                ext: "m4a",
                tbr: 128,
                abr: 128,
                vcodec: "none",
                acodec: "mp4a.40.2"
            ),
            YTDLPInspectionFormat(
                formatId: "251",
                formatNote: "high",
                ext: "webm",
                tbr: 160,
                abr: 160,
                vcodec: "none",
                acodec: "opus"
            ),
            YTDLPInspectionFormat(
                formatId: "18",
                ext: "mp4",
                tbr: 300,
                vcodec: "avc1",
                acodec: "mp4a.40.2"
            )
        ]

        let options = service.buildAudioOptions(from: formats)
        XCTAssertEqual(options.count, 3, "There must be three audio options (Full MP3, iPhone M4R, and MP3 Ringtone)")

        let fullOption = options[0]
        XCTAssertEqual(fullOption.id, "audio-mp3-high")
        XCTAssertEqual(fullOption.label, "MP3 Audio High")
        XCTAssertEqual(fullOption.configuration.formatExpression, "251")
        XCTAssertEqual(fullOption.configuration.contentPreference, .audio)
        XCTAssertTrue(fullOption.configuration.extractAudio)
        XCTAssertEqual(fullOption.configuration.audioFormat, "mp3")
        XCTAssertNil(fullOption.configuration.clipStart)
        XCTAssertNil(fullOption.configuration.clipEnd)

        let m4rRingtoneOption = options[1]
        XCTAssertEqual(m4rRingtoneOption.id, "audio-ringtone-m4r-29s")
        XCTAssertEqual(m4rRingtoneOption.label, "iPhone Ringtone (M4R)")
        XCTAssertEqual(m4rRingtoneOption.configuration.formatExpression, "251")
        XCTAssertEqual(m4rRingtoneOption.configuration.contentPreference, .audio)
        XCTAssertTrue(m4rRingtoneOption.configuration.extractAudio)
        XCTAssertEqual(m4rRingtoneOption.configuration.audioFormat, "m4r")
        XCTAssertEqual(m4rRingtoneOption.configuration.clipStart, 0)
        XCTAssertEqual(m4rRingtoneOption.configuration.clipEnd, 29)

        let mp3RingtoneOption = options[2]
        XCTAssertEqual(mp3RingtoneOption.id, "audio-ringtone-29s")
        XCTAssertEqual(mp3RingtoneOption.label, "MP3 Ringtone")
        XCTAssertEqual(mp3RingtoneOption.configuration.formatExpression, "251")
        XCTAssertEqual(mp3RingtoneOption.configuration.contentPreference, .audio)
        XCTAssertTrue(mp3RingtoneOption.configuration.extractAudio)
        XCTAssertEqual(mp3RingtoneOption.configuration.audioFormat, "mp3")
        XCTAssertEqual(mp3RingtoneOption.configuration.clipStart, 0)
        XCTAssertEqual(mp3RingtoneOption.configuration.clipEnd, 29)
    }

    func testBuildAudioOptionsFallbackWhenEmpty() {
        let service = YTDLPService()
        let options = service.buildAudioOptions(from: [])
        XCTAssertEqual(options.count, 3)
        XCTAssertEqual(options[0].id, "audio-mp3-high")
        XCTAssertEqual(options[0].label, "MP3 Audio High")
        XCTAssertEqual(options[0].configuration.formatExpression, "bestaudio/best")
        XCTAssertEqual(options[1].id, "audio-ringtone-m4r-29s")
        XCTAssertEqual(options[1].label, "iPhone Ringtone (M4R)")
        XCTAssertEqual(options[1].configuration.formatExpression, "bestaudio/best")
        XCTAssertEqual(options[1].configuration.audioFormat, "m4r")
        XCTAssertEqual(options[2].id, "audio-ringtone-29s")
        XCTAssertEqual(options[2].label, "MP3 Ringtone")
        XCTAssertEqual(options[2].configuration.formatExpression, "bestaudio/best")
    }

    func testBuildVideoOptionsDeduplicatesDuplicateFormatsAndPrefersHTTPS() {
        let service = YTDLPService()
        let formats = [
            // 720p HLS (higher reported tbr, but fragmented m3u8)
            YTDLPInspectionFormat(
                formatId: "232",
                ext: "mp4",
                height: 720,
                fps: 25,
                tbr: 1248,
                vcodec: "avc1.4d401f",
                acodec: "none",
                formatProtocol: "m3u8_native"
            ),
            // 720p Direct HTTPS (DASH)
            YTDLPInspectionFormat(
                formatId: "136",
                formatNote: "720p",
                ext: "mp4",
                height: 720,
                fps: 25,
                tbr: 993,
                fileSizeExact: 25_000_000,
                vcodec: "avc1.4d401f",
                acodec: "none",
                formatProtocol: "https"
            ),
            // 480p HLS
            YTDLPInspectionFormat(
                formatId: "231",
                ext: "mp4",
                height: 480,
                fps: 25,
                tbr: 863,
                vcodec: "avc1.4d401e",
                acodec: "none",
                formatProtocol: "m3u8_native"
            ),
            // 480p Direct HTTPS
            YTDLPInspectionFormat(
                formatId: "135",
                formatNote: "480p",
                ext: "mp4",
                height: 480,
                fps: 25,
                tbr: 530,
                fileSizeExact: 13_000_000,
                vcodec: "avc1.4d401e",
                acodec: "none",
                formatProtocol: "https"
            ),
            // Audio HLS
            YTDLPInspectionFormat(
                formatId: "233",
                formatNote: "Default, low",
                ext: "mp4",
                vcodec: "none",
                acodec: "unknown",
                formatProtocol: "m3u8_native"
            ),
            // Audio Direct HTTPS (clean AAC medium)
            YTDLPInspectionFormat(
                formatId: "140",
                formatNote: "medium",
                ext: "m4a",
                tbr: 129,
                abr: 129,
                fileSizeExact: 3_500_000,
                vcodec: "none",
                acodec: "mp4a.40.2",
                formatProtocol: "https"
            )
        ]

        let options = service.buildVideoOptions(from: formats)

        // Must only show 2 distinct options: one 720p and one 480p (no duplicates)
        XCTAssertEqual(options.count, 2, "Duplicate HLS streams must be deduplicated when direct HTTPS exists")

        // First option: 720p MP4 using direct HTTPS stream (136) and direct AAC audio (140)
        let option720p = options[0]
        XCTAssertEqual(option720p.label, "720p • MP4 + M4A")
        XCTAssertEqual(option720p.configuration.formatExpression, "136+140")

        // Second option: 480p MP4 using direct HTTPS stream (135) and direct AAC audio (140)
        let option480p = options[1]
        XCTAssertEqual(option480p.label, "480p • MP4 + M4A")
        XCTAssertEqual(option480p.configuration.formatExpression, "135+140")
    }

    func testBuildVideoOptionsPreservesDistinctContainers() {
        let service = YTDLPService()
        let formats = [
            YTDLPInspectionFormat(
                formatId: "137",
                formatNote: "1080p",
                ext: "mp4",
                height: 1080,
                fps: 30,
                tbr: 2500,
                vcodec: "avc1.640028",
                acodec: "none",
                formatProtocol: "https"
            ),
            YTDLPInspectionFormat(
                formatId: "248",
                formatNote: "1080p",
                ext: "webm",
                height: 1080,
                fps: 30,
                tbr: 2000,
                vcodec: "vp9",
                acodec: "none",
                formatProtocol: "https"
            ),
            YTDLPInspectionFormat(
                formatId: "140",
                ext: "m4a",
                abr: 128,
                vcodec: "none",
                acodec: "mp4a.40.2",
                formatProtocol: "https"
            ),
            YTDLPInspectionFormat(
                formatId: "251",
                ext: "webm",
                abr: 160,
                vcodec: "none",
                acodec: "opus",
                formatProtocol: "https"
            )
        ]

        let options = service.buildVideoOptions(from: formats)
        // Both 1080p MP4 and 1080p WEBM should be kept because container and codec differ
        XCTAssertEqual(options.count, 2)
        XCTAssertTrue(options.contains(where: { $0.configuration.formatExpression.starts(with: "137+") }))
        XCTAssertTrue(options.contains(where: { $0.configuration.formatExpression.starts(with: "248+") }))
    }

    func testM4RIPhoneRingtoneYTDLPArguments() {
        let service = YTDLPService()
        let settings = AppSettings()
        let m4rConfig = YTDLPDownloadConfiguration(
            formatExpression: "251",
            displayName: "iPhone Ringtone (M4R)",
            detailText: "Native Apple 256k AAC",
            contentPreference: .audio,
            extractAudio: true,
            audioFormat: "m4r",
            clipStart: 0,
            clipEnd: 29
        )
        let item = DownloadItem(
            sourceURL: URL(string: "https://youtube.com/watch?v=123")!,
            fileName: "song.m4r",
            contentPreference: .audio,
            ytDLPConfiguration: m4rConfig
        )

        let args = service.arguments(for: item, settings: settings)
        XCTAssertTrue(args.contains("--extract-audio"))
        XCTAssertTrue(args.contains("--audio-format"))
        if let formatIdx = args.firstIndex(of: "--audio-format") {
            XCTAssertEqual(args[formatIdx + 1], "m4a", "m4r is extracted as m4a with 256k AAC prior to rename")
        }
        XCTAssertTrue(args.contains("--postprocessor-args"))
        if let ppaIdx = args.firstIndex(of: "--postprocessor-args") {
            XCTAssertEqual(args[ppaIdx + 1], "ExtractAudio:-b:a 256k", "AAC must be encoded at 256 kbps")
        }
        XCTAssertTrue(args.contains("--download-sections"))
        if let secIdx = args.firstIndex(of: "--download-sections") {
            XCTAssertEqual(args[secIdx + 1], "*0-29")
        }
        XCTAssertTrue(service.requiresFFmpeg(for: item))
    }

    func testRequiresFFmpegForAudioAndRingtone() {
        let service = YTDLPService()
        let ringtoneConfig = YTDLPDownloadConfiguration(
            formatExpression: "251",
            displayName: "Ringtone",
            detailText: "29s",
            contentPreference: .audio,
            extractAudio: true,
            audioFormat: "mp3",
            clipStart: 0,
            clipEnd: 29
        )
        let item = DownloadItem(
            sourceURL: URL(string: "https://youtube.com/watch?v=123")!,
            fileName: "song.mp3",
            contentPreference: .audio,
            ytDLPConfiguration: ringtoneConfig
        )
        XCTAssertTrue(service.requiresFFmpeg(for: item))
    }

    func testTimeFormattingParsingAndFormatting() {
        // MM:SS parsing
        XCTAssertEqual(TimeFormatting.parseTimestamp("1:12"), 72)
        XCTAssertEqual(TimeFormatting.parseTimestamp("2:22"), 142)
        XCTAssertEqual(TimeFormatting.parseTimestamp("01:12"), 72)
        XCTAssertEqual(TimeFormatting.parseTimestamp("0:05"), 5)
        XCTAssertEqual(TimeFormatting.parseTimestamp("0:00"), 0)

        // Raw seconds
        XCTAssertEqual(TimeFormatting.parseTimestamp("72"), 72)
        XCTAssertEqual(TimeFormatting.parseTimestamp("142.5"), 142.5)

        // H:MM:SS
        XCTAssertEqual(TimeFormatting.parseTimestamp("1:02:15"), 3735)

        // Invalid cases
        XCTAssertNil(TimeFormatting.parseTimestamp(""))
        XCTAssertNil(TimeFormatting.parseTimestamp("   "))
        XCTAssertNil(TimeFormatting.parseTimestamp("-5"))
        XCTAssertNil(TimeFormatting.parseTimestamp("invalid"))

        // Formatting back to MM:SS
        XCTAssertEqual(TimeFormatting.formatTimestamp(72), "1:12")
        XCTAssertEqual(TimeFormatting.formatTimestamp(142), "2:22")
        XCTAssertEqual(TimeFormatting.formatTimestamp(5), "0:05")
        XCTAssertEqual(TimeFormatting.formatTimestamp(0), "0:00")
        XCTAssertEqual(TimeFormatting.formatTimestamp(3735), "1:02:15")
    }

    func testAudioCutterDownloadSectionsArguments() {
        let service = YTDLPService()
        let settings = AppSettings()
        let cutConfig = YTDLPDownloadConfiguration(
            formatExpression: "bestaudio/best",
            displayName: "MP3 Audio [1:12 - 2:22]",
            detailText: "Trimmed Audio",
            contentPreference: .audio,
            extractAudio: true,
            audioFormat: "mp3",
            clipStart: 72,
            clipEnd: 142
        )
        let item = DownloadItem(
            sourceURL: URL(string: "https://www.youtube.com/watch?v=dQw4w9WgXcQ")!,
            fileName: "song.mp3",
            contentPreference: .audio,
            ytDLPConfiguration: cutConfig
        )

        let args = service.arguments(for: item, settings: settings)
        XCTAssertTrue(args.contains("--download-sections"), "Arguments must contain --download-sections")
        if let index = args.firstIndex(of: "--download-sections") {
            XCTAssertEqual(args[index + 1], "*72-142", "Must specify exact *72-142 time range")
        }
        XCTAssertTrue(args.contains("--extract-audio"), "Must extract audio")
        XCTAssertTrue(args.contains("mp3"), "Must output mp3")
        XCTAssertTrue(service.requiresFFmpeg(for: item), "Trimmed audio requires FFmpeg")
    }

    func testCustomYTDLPPathOverrideResolution() {
        let settings = AppSettings()
        let service = YTDLPService()
        
        // Custom valid executable path (e.g. /bin/ls)
        settings.ytDLPPath = "/bin/ls"
        let resolved = service.resolvedBinaryURL(settings: settings)
        XCTAssertEqual(resolved?.path(percentEncoded: false), "/bin/ls")

        // Reset
        settings.ytDLPPath = ""
    }

    func testYTDLPLatestVersionFallback() async throws {
        let service = YTDLPService()
        let version = try await service.latestVersion()
        XCTAssertFalse(version.isEmpty)
    }

    @MainActor
    func testHumanizeYouTubeBotCheckError() {
        let rawBotError = "ERROR: [youtube] yfHDJWWm0LE: Sign in to confirm you’re not a bot. Use --cookies-from-browser or --cookies for the authentication. See  https://github.com/yt-dlp/yt-dlp/wiki/FAQ#how-do-i-pass-cookies-to-yt-dlp  for how to manually pass cookies. Also see  https://github.com/yt-dlp/yt-dlp/wiki/Extractors#exporting-youtube-cookies  for tips on effectively exporting YouTube cookies"

        // Default / no settings
        let humanizedDefault = YTDLPHumanError.humanize(rawBotError, settings: nil)
        XCTAssertTrue(humanizedDefault.contains("YouTube requires verification"))
        XCTAssertTrue(humanizedDefault.contains("Browser Cookies in NewNet Settings"))
        XCTAssertFalse(humanizedDefault.contains("https://"))
        XCTAssertFalse(humanizedDefault.contains("--cookies-from-browser"))

        // Chrome configured
        let chromeSettings = AppSettings()
        chromeSettings.browserCookieSource = .chrome
        let humanizedChrome = YTDLPHumanError.humanize(rawBotError, settings: chromeSettings)
        XCTAssertTrue(humanizedChrome.contains("Google Chrome"))
        XCTAssertTrue(humanizedChrome.contains("signed in to YouTube"))
    }

    func testHumanizeSafariOperationNotPermittedError() {
        let rawSafariError = "ERROR: [Errno 1] Operation not permitted: '/Users/nn/Library/Containers/com.apple.Safari/Data/Library/Cookies/Cookies.binarycookies'"
        let humanized = YTDLPHumanError.humanize(rawSafariError)
        XCTAssertTrue(humanized.contains("Full Disk Access"))
        XCTAssertTrue(humanized.contains("Safari cookies"))
        XCTAssertTrue(humanized.contains("System Settings"))
    }

    func testHumanizeAgeRestrictionAndPrivateErrors() {
        let ageError = "ERROR: [youtube] 12345: Sign in to confirm your age. This video may be inappropriate for some users."
        let humanizedAge = YTDLPHumanError.humanize(ageError)
        XCTAssertTrue(humanizedAge.contains("age-restricted"))
        XCTAssertFalse(humanizedAge.contains("ERROR: [youtube]"))

        let privateError = "ERROR: [youtube] 12345: Private video. Sign in if you've been granted access to this video"
        let humanizedPrivate = YTDLPHumanError.humanize(privateError)
        XCTAssertTrue(humanizedPrivate.contains("private or members-only"))

        let geoError = "ERROR: [youtube] 12345: The uploader has not made this video available in your country"
        let humanizedGeo = YTDLPHumanError.humanize(geoError)
        XCTAssertTrue(humanizedGeo.contains("geographic restrictions"))
    }

    @MainActor
    func testBrowserCookieArguments() {
        let settings = AppSettings()
        let service = YTDLPService()
        let item = DownloadItem(
            sourceURL: URL(string: "https://www.youtube.com/watch?v=dQw4w9WgXcQ")!,
            fileName: "video.mp4",
            contentPreference: .video
        )

        // None
        settings.browserCookieSource = .none
        XCTAssertNil(YTDLPService.cookieArguments(settings: settings))

        // Chrome
        settings.browserCookieSource = .chrome
        let chromeArgs = YTDLPService.cookieArguments(settings: settings)
        XCTAssertEqual(chromeArgs, ["--cookies-from-browser", "chrome"])

        let downloadArgs = service.arguments(for: item, settings: settings)
        XCTAssertTrue(downloadArgs.contains("--cookies-from-browser"))
        XCTAssertTrue(downloadArgs.contains("chrome"))

        // Firefox
        settings.browserCookieSource = .firefox
        let firefoxArgs = YTDLPService.cookieArguments(settings: settings)
        XCTAssertEqual(firefoxArgs, ["--cookies-from-browser", "firefox"])

        // Reset
        settings.browserCookieSource = .safari
    }

    func testYTDLPOutputTemplateExactFileName() {
        let service = YTDLPService()
        let settings = AppSettings()

        // 1. Exact custom name without extension
        let item1 = DownloadItem(
            sourceURL: URL(string: "https://x.com/user/status/123")!,
            fileName: "DC Ringtone",
            contentPreference: .audio
        )
        let args1 = service.arguments(for: item1, settings: settings)
        if let outIdx = args1.firstIndex(of: "--output") {
            XCTAssertEqual(args1[outIdx + 1], "DC Ringtone.%(ext)s")
        } else {
            XCTFail("Missing --output argument")
        }

        // 2. Custom name where user included extension (.m4r or .mp4)
        let item2 = DownloadItem(
            sourceURL: URL(string: "https://x.com/user/status/123")!,
            fileName: "DC Ringtone.m4r",
            contentPreference: .audio
        )
        let args2 = service.arguments(for: item2, settings: settings)
        if let outIdx = args2.firstIndex(of: "--output") {
            XCTAssertEqual(args2[outIdx + 1], "DC Ringtone.%(ext)s")
        } else {
            XCTFail("Missing --output argument")
        }
    }

    func testConfirmMediaDownloadDoesNotAppendClipTimestampsOrTags() {
        let settings = AppSettings()
        let downloadManager = DownloadManager(settings: settings)
        let mediaInfo = YTDLPMediaInfo(
            sourceURL: URL(string: "https://x.com/user/status/123")!,
            title: "Original Raw Title - https://t.co/abc",
            uploader: "DC",
            extractor: "Twitter",
            duration: 30,
            thumbnailURL: nil,
            videoOptions: [],
            audioOptions: []
        )
        let option = YTDLPDownloadOption(
            id: "audio-ringtone-m4r-29s",
            label: "iPhone Ringtone (M4R)",
            detail: "",
            estimatedBytes: nil,
            configuration: YTDLPDownloadConfiguration(
                formatExpression: "bestaudio",
                displayName: "iPhone Ringtone (M4R)",
                detailText: "",
                contentPreference: .audio,
                extractAudio: true,
                audioFormat: "m4r",
                mergeOutputFormat: nil,
                clipStart: 0,
                clipEnd: 29
            )
        )

        let result = downloadManager.confirmMediaDownload(
            mediaInfo: mediaInfo,
            option: option,
            customFileName: "DC Ringtone"
        )
        XCTAssertEqual(result, .accepted)
        XCTAssertEqual(downloadManager.items.first?.fileName, "DC Ringtone")
    }

    func testDownloadManagerRemoveSingleItem() {
        let settings = AppSettings()
        let downloadManager = DownloadManager(settings: settings)
        let initialCount = downloadManager.items.count
        let mediaInfo = YTDLPMediaInfo(
            sourceURL: URL(string: "https://example.com/unique_item_\(UUID().uuidString)")!,
            title: "File1",
            uploader: nil,
            extractor: nil,
            duration: nil,
            thumbnailURL: nil,
            videoOptions: [],
            audioOptions: []
        )
        let option = YTDLPDownloadOption(
            id: "opt1",
            label: "720p",
            detail: "",
            estimatedBytes: nil,
            configuration: YTDLPDownloadConfiguration(
                formatExpression: "best",
                displayName: "720p",
                detailText: "",
                contentPreference: .video,
                extractAudio: false
            )
        )
        _ = downloadManager.confirmMediaDownload(mediaInfo: mediaInfo, option: option, customFileName: "File1")
        XCTAssertEqual(downloadManager.items.count, initialCount + 1)

        guard let addedItem = downloadManager.items.first(where: { $0.fileName == "File1" }) else {
            XCTFail("Item was not added")
            return
        }
        downloadManager.removeItem(addedItem)
        XCTAssertEqual(downloadManager.items.count, initialCount)
        XCTAssertFalse(downloadManager.items.contains(where: { $0.id == addedItem.id }))
    }

    func testDownloadManagerRemoveSingleItemDeletesPhysicalFile() throws {
        let settings = AppSettings()
        let downloadManager = DownloadManager(settings: settings)
        let downloadsDir = FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask).first!
        let uniqueBaseName = "test-delete-\(UUID().uuidString)"
        let uniqueFileName = "\(uniqueBaseName).m4r"
        let testFileURL = downloadsDir.appendingPathComponent(uniqueFileName)

        // Create test file on disk
        try "test audio data".write(to: testFileURL, atomically: true, encoding: .utf8)
        XCTAssertTrue(FileManager.default.fileExists(atPath: testFileURL.path))

        let mediaInfo = YTDLPMediaInfo(
            sourceURL: URL(string: "https://example.com/unique_item_\(UUID().uuidString)")!,
            title: uniqueBaseName,
            uploader: nil,
            extractor: nil,
            duration: nil,
            thumbnailURL: nil,
            videoOptions: [],
            audioOptions: []
        )
        let option = YTDLPDownloadOption(
            id: "opt-del",
            label: "M4R",
            detail: "",
            estimatedBytes: nil,
            configuration: YTDLPDownloadConfiguration(
                formatExpression: "best",
                displayName: "M4R",
                detailText: "",
                contentPreference: .audio,
                extractAudio: true,
                audioFormat: "m4r"
            )
        )
        _ = downloadManager.confirmMediaDownload(mediaInfo: mediaInfo, option: option, customFileName: uniqueBaseName)

        guard let addedItem = downloadManager.items.first(where: { $0.fileName == uniqueBaseName }) else {
            XCTFail("Item was not added")
            try? FileManager.default.removeItem(at: testFileURL)
            return
        }

        downloadManager.removeItem(addedItem)
        XCTAssertFalse(downloadManager.items.contains(where: { $0.id == addedItem.id }), "Item should be removed from UI list")
        XCTAssertFalse(FileManager.default.fileExists(atPath: testFileURL.path), "Physical file must be deleted from storage")
    }
}

@MainActor
final class UtilitiesServicesTests: XCTestCase {

    // MARK: - Keep Awake Tests

    func testKeepAwakeActivationAndDeactivation() {
        let service = KeepAwakeService()
        XCTAssertFalse(service.isActive)
        XCTAssertNil(service.remainingSeconds)

        // Indefinite
        service.activate(minutes: 0)
        XCTAssertTrue(service.isActive)
        XCTAssertNil(service.remainingSeconds)
        XCTAssertEqual(service.remainingTimeFormatted, "Indefinite")

        // Deactivate
        service.deactivate()
        XCTAssertFalse(service.isActive)
        XCTAssertNil(service.remainingSeconds)

        // Timed
        service.activate(minutes: 30)
        XCTAssertTrue(service.isActive)
        XCTAssertNotNil(service.remainingSeconds)
        XCTAssertGreaterThan(service.remainingSeconds ?? 0, 0)
        XCTAssertTrue(service.remainingTimeFormatted.contains(":"))

        service.deactivate()
        XCTAssertFalse(service.isActive)
    }

    func testKeepAwakeToggle() {
        let service = KeepAwakeService()
        XCTAssertFalse(service.isActive)

        service.toggle(minutes: 15)
        XCTAssertTrue(service.isActive)

        service.toggle()
        XCTAssertFalse(service.isActive)
    }

    func testKeepAwakeAddMinutesAndLidClosedMode() {
        let service = KeepAwakeService()
        XCTAssertFalse(service.isActive)

        // Starting from inactive by adding minutes activates the session
        service.addMinutes(15)
        XCTAssertTrue(service.isActive)
        let initialRemaining = service.remainingSeconds ?? 0
        XCTAssertGreaterThan(initialRemaining, 0)

        // Adding 30 minutes extends remaining time
        service.addMinutes(30)
        let extendedRemaining = service.remainingSeconds ?? 0
        XCTAssertGreaterThan(extendedRemaining, initialRemaining + (25 * 60))

        // Lid sleep mode toggle
        XCTAssertFalse(service.preventLidSleep)
        service.preventLidSleep = true
        XCTAssertTrue(service.preventLidSleep)
        XCTAssertTrue(service.preventDisplaySleep) // alias consistency

        service.deactivate()
        XCTAssertFalse(service.isActive)
    }

    func testKeepAwakeLidClosedAndDisplayAssertions() {
        let service = KeepAwakeService()
        XCTAssertFalse(service.isActive)
        XCTAssertFalse(service.hasDisplayAssertion)
        XCTAssertFalse(service.hasSystemAssertion)
        XCTAssertFalse(service.hasLidAssertion)

        // Scenario 1: Keep Awake Enabled, Lid-closed mode Disabled
        // Expected: Display & System assertions active (Macbook stays awake unless lid is closed), Lid assertion inactive
        service.preventLidSleep = false
        service.activate(minutes: 0)
        XCTAssertTrue(service.isActive)
        XCTAssertTrue(service.hasDisplayAssertion, "Display assertion must be active when Keep Awake is enabled with lid-closed mode disabled")
        XCTAssertTrue(service.hasSystemAssertion, "System idle assertion must be active")
        XCTAssertFalse(service.hasLidAssertion, "Lid-close assertion must NOT be active when lid-closed mode is disabled")

        // Scenario 2: Keep Awake Enabled, Lid-closed mode Enabled
        // Expected: Display, System, and Lid assertions all active (Macbook stays awake even if lid is closed)
        service.preventLidSleep = true
        XCTAssertTrue(service.isActive)
        XCTAssertTrue(service.hasDisplayAssertion)
        XCTAssertTrue(service.hasSystemAssertion)
        XCTAssertTrue(service.hasLidAssertion, "Lid-close assertion must be active when lid-closed mode is enabled")

        // Toggling Lid-closed mode back to Disabled while Keep Awake is still active
        service.preventLidSleep = false
        XCTAssertTrue(service.isActive)
        XCTAssertTrue(service.hasDisplayAssertion, "Display assertion must remain active")
        XCTAssertTrue(service.hasSystemAssertion, "System assertion must remain active")
        XCTAssertFalse(service.hasLidAssertion, "Lid-close assertion must be released")

        // Deactivation releases all assertions
        service.deactivate()
        XCTAssertFalse(service.isActive)
        XCTAssertFalse(service.hasDisplayAssertion)
        XCTAssertFalse(service.hasSystemAssertion)
        XCTAssertFalse(service.hasLidAssertion)
    }

    // MARK: - Clipboard History Tests

    func testClipboardHistoryItemCreationAndFiltering() {
        let textItem = ClipboardItem(text: "Hello World", kind: .text)
        let linkItem = ClipboardItem(text: "https://example.com/test", kind: .link)
        let fileItem = ClipboardItem(text: "test.pdf", kind: .files, filePaths: ["/Users/test/test.pdf"])
        let imageItem = ClipboardItem(text: "photo.jpg", kind: .image, filePaths: ["/Users/test/photo.jpg"])

        XCTAssertEqual(textItem.kind, .text)
        XCTAssertEqual(linkItem.kind, .link)
        XCTAssertEqual(fileItem.kind, .files)
        XCTAssertEqual(imageItem.kind, .image)
        XCTAssertEqual(textItem.charCount, 11)
    }

    func testClipboardServicePinningAndDeletion() {
        let tempDir = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("test-clipboard-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        let tempStorage = tempDir.appendingPathComponent("clipboard_history.json")
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let service = ClipboardHistoryService(storageURL: tempStorage, startMonitoringImmediately: false)
        service.clearAllIncludingPinned()
        XCTAssertEqual(service.items.count, 0)

        let item1 = ClipboardItem(id: UUID(), text: "Item 1", kind: .text, createdAt: Date().addingTimeInterval(-100))
        let item2 = ClipboardItem(id: UUID(), text: "Item 2", kind: .text, createdAt: Date())

        service.record(item: item1)
        service.record(item: item2)

        XCTAssertEqual(service.items.count, 2)

        if let first = service.items.first {
            XCTAssertFalse(first.isPinned)
            service.togglePin(first)
            XCTAssertTrue(service.items.first?.isPinned ?? false)

            service.deleteItem(first)
            XCTAssertFalse(service.items.contains { $0.id == first.id })
        }
    }

    func testClipboardHistoryStorageIsolatesFromRealUserFiles() {
        let service = ClipboardHistoryService(startMonitoringImmediately: false)
        XCTAssertFalse(service.storageURL.path.contains("Application Support/NewNet/clipboard_history.json"))
        XCTAssertTrue(service.storageURL.path.contains("NewNet-Tests"))
    }

    func testClipboardHistoryBackupAndCorruptRecovery() {
        let tempDir = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("test-backup-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        let tempStorage = tempDir.appendingPathComponent("clipboard_history.json")
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let service = ClipboardHistoryService(storageURL: tempStorage, startMonitoringImmediately: false)
        let item = ClipboardItem(text: "Persistent Item", kind: .text)
        service.record(item: item)

        XCTAssertTrue(FileManager.default.fileExists(atPath: service.storageURL.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: service.backupStorageURL.path))

        // Corrupt primary file
        try? "corrupted json content".data(using: .utf8)?.write(to: service.storageURL)

        // New service instance should gracefully restore from backup
        let restoredService = ClipboardHistoryService(storageURL: tempStorage, startMonitoringImmediately: false)
        XCTAssertEqual(restoredService.items.count, 1)
        XCTAssertEqual(restoredService.items.first?.text, "Persistent Item")
    }

    func testClipboardHistoryFiltersTransientAndRestoredTypes() {
        let tempDir = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("test-filter-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        let tempStorage = tempDir.appendingPathComponent("clipboard_history.json")
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let customPasteboard = NSPasteboard.withUniqueName()
        let service = ClipboardHistoryService(pasteboard: customPasteboard, storageURL: tempStorage, startMonitoringImmediately: false)

        // 1. Normal copy should not be ignored
        customPasteboard.clearContents()
        customPasteboard.setString("Hello World", forType: .string)
        XCTAssertFalse(service.shouldIgnorePasteboard())

        // 2. Restored type (e.g. org.nspasteboard.RestoredType from system/utility restore) must be ignored
        customPasteboard.setString("", forType: NSPasteboard.PasteboardType("org.nspasteboard.RestoredType"))
        XCTAssertTrue(service.shouldIgnorePasteboard())

        // 3. Transient type must also be ignored
        customPasteboard.clearContents()
        customPasteboard.setString("https://example.com", forType: .string)
        customPasteboard.setString("", forType: NSPasteboard.PasteboardType("org.nspasteboard.TransientType"))
        XCTAssertTrue(service.shouldIgnorePasteboard())
    }

    func testClipboardHistoryCopyDoesNotChangeCreationDate() {
        let tempDir = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("test-copy-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        let tempStorage = tempDir.appendingPathComponent("clipboard_history.json")
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let customPasteboard = NSPasteboard.withUniqueName()
        let service = ClipboardHistoryService(pasteboard: customPasteboard, storageURL: tempStorage, startMonitoringImmediately: false)

        let yesterday = Date().addingTimeInterval(-86400)
        let originalItem = ClipboardItem(text: "Yesterday Link", kind: .link, createdAt: yesterday)
        service.record(item: originalItem)

        let loadedItem = service.items.first!
        XCTAssertEqual(loadedItem.createdAt.timeIntervalSince1970, yesterday.timeIntervalSince1970, accuracy: 1.0)

        // When user copies to pasteboard, original createdAt should remain intact
        service.copyToPasteboard(loadedItem)
        XCTAssertEqual(service.items.first?.createdAt.timeIntervalSince1970 ?? 0, yesterday.timeIntervalSince1970, accuracy: 1.0)
    }

    // MARK: - Scroll Inverter Tests

    func testScrollInverterToggleAndSettings() {
        let service = ScrollInverterService()
        let initial = service.isEnabled

        service.toggle()
        XCTAssertEqual(service.isEnabled, !initial)

        // Test axis flags
        service.invertVertical = true
        service.invertHorizontal = true
        XCTAssertTrue(service.invertVertical)
        XCTAssertTrue(service.invertHorizontal)

        service.isEnabled = false
    }

    // MARK: - Finder Cut & Paste Tests

    func testFinderCutPasteToggleAndInitialState() {
        let service = FinderCutPasteService()
        XCTAssertTrue(service.markedURLs.isEmpty)

        service.isEnabled = false
        XCTAssertFalse(service.isEnabled)
        XCTAssertFalse(service.isRunning)
    }

    // MARK: - Quit on Close Tests

    func testQuitOnCloseExceptions() {
        let suiteName = "NewNet.QuitOnCloseTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let service = QuitOnCloseService(userDefaults: defaults)
        let testBundle = "com.test.uniqueApp"

        service.addException(bundleIdentifier: testBundle)
        XCTAssertTrue(service.exceptions.contains(testBundle))

        service.removeException(bundleIdentifier: testBundle)
        XCTAssertFalse(service.exceptions.contains(testBundle))
    }

    func testQuitOnCloseBrowserAndFinderExclusion() {
        let suiteName = "NewNet.QuitOnCloseExclusions.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let service = QuitOnCloseService(userDefaults: defaults)

        // Finder and own app remain protected
        XCTAssertTrue(service.isExcluded(bundleID: "com.apple.finder"))
        XCTAssertTrue(service.isExcluded(bundleID: Bundle.main.bundleIdentifier ?? "NihanviBuilds.NewNet"))

        // Browsers and regular apps quit on close unless explicitly added to exceptions
        XCTAssertFalse(service.isExcluded(bundleID: "com.apple.Safari"))
        XCTAssertFalse(service.isExcluded(bundleID: "com.google.Chrome"))
        XCTAssertFalse(service.isExcluded(bundleID: "org.mozilla.firefox"))
        XCTAssertFalse(service.isExcluded(bundleID: "com.brave.Browser"))
        XCTAssertFalse(service.isExcluded(bundleID: "company.thebrowser.Browser"))
        XCTAssertFalse(service.isExcluded(bundleID: "com.apple.calculator"))
        XCTAssertFalse(service.isExcluded(bundleID: "com.apple.TextEdit"))

        // Explicit user exceptions are honored
        service.addException(bundleIdentifier: "com.apple.TextEdit")
        XCTAssertTrue(service.isExcluded(bundleID: "com.apple.TextEdit"))
        service.removeException(bundleIdentifier: "com.apple.TextEdit")
        XCTAssertFalse(service.isExcluded(bundleID: "com.apple.TextEdit"))
    }

    func testQuitOnCloseEnabledPersistence() {
        let suiteName = "NewNet.QuitOnClosePersistence.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let first = QuitOnCloseService(userDefaults: defaults)
        XCTAssertFalse(first.isEnabled)

        first.isEnabled = true
        XCTAssertTrue(defaults.bool(forKey: QuitOnCloseService.enabledDefaultsKey))

        let restored = QuitOnCloseService(userDefaults: defaults)
        XCTAssertTrue(restored.isEnabled)
    }

    func testQuitOnCloseBundleProcessPathMatching() {
        let bundle = "/Applications/Google Chrome.app"
        XCTAssertTrue(QuitOnCloseService.isProcessPath(
            "/Applications/Google Chrome.app/Contents/MacOS/Google Chrome",
            insideAppBundlePath: bundle
        ))
        XCTAssertTrue(QuitOnCloseService.isProcessPath(
            "/Applications/Google Chrome.app/Contents/Frameworks/Google Chrome Framework.framework/Helpers/Google Chrome Helper.app/Contents/MacOS/Google Chrome Helper",
            insideAppBundlePath: bundle
        ))
        XCTAssertFalse(QuitOnCloseService.isProcessPath(
            "/Applications/Google Chrome.app-helper/helper",
            insideAppBundlePath: bundle
        ))
        XCTAssertFalse(QuitOnCloseService.isProcessPath(
            "/System/Library/Frameworks/WebKit.framework/XPCServices/com.apple.WebKit.WebContent.xpc/Contents/MacOS/com.apple.WebKit.WebContent",
            insideAppBundlePath: "/System/Applications/Safari.app"
        ))
    }

    func testQuitOnCloseReleaseHitArea() {
        let buttonFrame = CGRect(x: 100, y: 40, width: 14, height: 14)

        XCTAssertTrue(QuitOnCloseService.isReleasePointWithinCloseButton(
            CGPoint(x: 107, y: 47),
            armedPoint: CGPoint(x: 107, y: 47),
            armedFrame: buttonFrame
        ))
        XCTAssertTrue(QuitOnCloseService.isReleasePointWithinCloseButton(
            CGPoint(x: 118, y: 47),
            armedPoint: CGPoint(x: 107, y: 47),
            armedFrame: buttonFrame
        ))
        XCTAssertFalse(QuitOnCloseService.isReleasePointWithinCloseButton(
            CGPoint(x: 150, y: 47),
            armedPoint: CGPoint(x: 107, y: 47),
            armedFrame: buttonFrame
        ))

        XCTAssertTrue(QuitOnCloseService.isReleasePointWithinCloseButton(
            CGPoint(x: 112, y: 50),
            armedPoint: CGPoint(x: 100, y: 40),
            armedFrame: nil
        ))
        XCTAssertFalse(QuitOnCloseService.isReleasePointWithinCloseButton(
            CGPoint(x: 140, y: 40),
            armedPoint: CGPoint(x: 100, y: 40),
            armedFrame: nil
        ))
    }

    func testQuitOnCloseRequiresExplicitUserTrigger() {
        XCTAssertFalse(QuitOnCloseService.shouldTerminateApp(
            isEnabled: true,
            isMonitoring: true,
            isExcluded: false,
            isRegularApp: true,
            isTerminated: false,
            hasBlockingModalOrSheet: false,
            trigger: nil,
            wasHiddenBefore: false,
            isHiddenNow: false,
            preCloseWindowCount: 1,
            windowQuery: .available(standardWindowCount: 0, containsTargetWindow: false)
        ))
    }

    func testQuitOnCloseFailsClosedWhenAXUnavailable() {
        XCTAssertFalse(QuitOnCloseService.shouldTerminateApp(
            isEnabled: true,
            isMonitoring: true,
            isExcluded: false,
            isRegularApp: true,
            isTerminated: false,
            hasBlockingModalOrSheet: false,
            trigger: .closeButtonClick,
            wasHiddenBefore: false,
            isHiddenNow: false,
            preCloseWindowCount: 1,
            windowQuery: .unavailable
        ))
    }

    func testQuitOnClosePreservesMultiWindowAndOpenTargetApps() {
        // Closing one window while another remains open must not quit the app
        XCTAssertFalse(QuitOnCloseService.shouldTerminateApp(
            isEnabled: true,
            isMonitoring: true,
            isExcluded: false,
            isRegularApp: true,
            isTerminated: false,
            hasBlockingModalOrSheet: false,
            trigger: .closeButtonClick,
            wasHiddenBefore: false,
            isHiddenNow: false,
            preCloseWindowCount: 2,
            windowQuery: .available(standardWindowCount: 1, containsTargetWindow: false)
        ))

        // Canceled close click where the target window is still open must not quit
        XCTAssertFalse(QuitOnCloseService.shouldTerminateApp(
            isEnabled: true,
            isMonitoring: true,
            isExcluded: false,
            isRegularApp: true,
            isTerminated: false,
            hasBlockingModalOrSheet: false,
            trigger: .closeButtonClick,
            wasHiddenBefore: false,
            isHiddenNow: false,
            preCloseWindowCount: 1,
            windowQuery: .available(standardWindowCount: 1, containsTargetWindow: true)
        ))

        // Closing a dialog in an app with 0 standard windows must not quit
        XCTAssertFalse(QuitOnCloseService.shouldTerminateApp(
            isEnabled: true,
            isMonitoring: true,
            isExcluded: false,
            isRegularApp: true,
            isTerminated: false,
            hasBlockingModalOrSheet: false,
            trigger: .keyboardShortcut,
            wasHiddenBefore: false,
            isHiddenNow: false,
            preCloseWindowCount: 0,
            windowQuery: .available(standardWindowCount: 0, containsTargetWindow: false)
        ))
    }

    func testQuitOnCloseGuardsAndHideOnCloseBehavior() {
        // Non-regular apps (menu bar / background agents) must never be auto-quit
        XCTAssertFalse(QuitOnCloseService.shouldTerminateApp(
            isEnabled: true,
            isMonitoring: true,
            isExcluded: false,
            isRegularApp: false,
            isTerminated: false,
            hasBlockingModalOrSheet: false,
            trigger: .closeButtonClick,
            wasHiddenBefore: false,
            isHiddenNow: false,
            preCloseWindowCount: 1,
            windowQuery: .available(standardWindowCount: 0, containsTargetWindow: false)
        ))

        // Modal sheet or dialog blocks termination
        XCTAssertFalse(QuitOnCloseService.shouldTerminateApp(
            isEnabled: true,
            isMonitoring: true,
            isExcluded: false,
            isRegularApp: true,
            isTerminated: false,
            hasBlockingModalOrSheet: true,
            trigger: .closeButtonClick,
            wasHiddenBefore: false,
            isHiddenNow: false,
            preCloseWindowCount: 1,
            windowQuery: .available(standardWindowCount: 0, containsTargetWindow: false)
        ))

        // ⌘H (no close trigger) must never terminate
        XCTAssertFalse(QuitOnCloseService.shouldTerminateApp(
            isEnabled: true,
            isMonitoring: true,
            isExcluded: false,
            isRegularApp: true,
            isTerminated: false,
            hasBlockingModalOrSheet: false,
            trigger: nil,
            wasHiddenBefore: false,
            isHiddenNow: true,
            preCloseWindowCount: 1,
            windowQuery: .available(standardWindowCount: 0, containsTargetWindow: false)
        ))

        // Explicit close-button click hiding a single-window app (hide-on-close) terminates
        XCTAssertTrue(QuitOnCloseService.shouldTerminateApp(
            isEnabled: true,
            isMonitoring: true,
            isExcluded: false,
            isRegularApp: true,
            isTerminated: false,
            hasBlockingModalOrSheet: false,
            trigger: .closeButtonClick,
            wasHiddenBefore: false,
            isHiddenNow: true,
            preCloseWindowCount: 1,
            windowQuery: .available(standardWindowCount: 1, containsTargetWindow: true)
        ))

        // Standard last-window close via click, ⌘W, or Close menu terminates
        for trigger in [
            QuitOnCloseService.CloseTriggerSource.closeButtonClick,
            .keyboardShortcut,
            .menuItem
        ] {
            XCTAssertTrue(QuitOnCloseService.shouldTerminateApp(
                isEnabled: true,
                isMonitoring: true,
                isExcluded: false,
                isRegularApp: true,
                isTerminated: false,
                hasBlockingModalOrSheet: false,
                trigger: trigger,
                wasHiddenBefore: false,
                isHiddenNow: false,
                preCloseWindowCount: 1,
                windowQuery: .available(standardWindowCount: 0, containsTargetWindow: false)
            ))
        }
    }

    func testQuitOnCloseShortcutDetectionAndSystemExclusions() {
        XCTAssertTrue(QuitOnCloseService.isCloseWindowShortcut(
            keyCode: 13,
            flags: .maskCommand,
            charactersIgnoringModifiers: "w"
        ))
        XCTAssertTrue(QuitOnCloseService.isCloseWindowShortcut(
            keyCode: 13,
            flags: [.maskCommand, .maskShift],
            charactersIgnoringModifiers: "W"
        ))
        XCTAssertFalse(QuitOnCloseService.isCloseWindowShortcut(
            keyCode: 13,
            flags: [.maskCommand, .maskControl],
            charactersIgnoringModifiers: "w"
        ))
        XCTAssertFalse(QuitOnCloseService.isCloseWindowShortcut(
            keyCode: 12,
            flags: .maskCommand,
            charactersIgnoringModifiers: "q"
        ))
        XCTAssertFalse(QuitOnCloseService.isCloseWindowShortcut(
            keyCode: 13,
            flags: [],
            charactersIgnoringModifiers: "w"
        ))

        let suiteName = "NewNet.QuitOnCloseSystemExclusions.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let service = QuitOnCloseService(userDefaults: defaults)

        XCTAssertTrue(service.isExcluded(bundleID: "com.apple.dock"))
        XCTAssertTrue(service.isExcluded(bundleID: "com.apple.SystemUIServer"))
        XCTAssertTrue(service.isExcluded(bundleID: "com.apple.SecurityAgent"))
        XCTAssertTrue(service.isExcluded(bundleID: "com.apple.CoreServicesUIAgent"))
    }

    func testStatusBarPopoverExternalDismissalGuards() {
        let baseTime = ContinuousClock.now
        let withinGrace = baseTime + .milliseconds(100)
        let afterGrace = baseTime + .milliseconds(350)

        XCTAssertFalse(StatusBarController.shouldDismissForExternalInteraction(
            openedAt: baseTime,
            now: withinGrace,
            pointerInStatusButton: false,
            pointerInPopover: false
        ))
        XCTAssertFalse(StatusBarController.shouldDismissForExternalInteraction(
            openedAt: baseTime,
            now: afterGrace,
            pointerInStatusButton: true,
            pointerInPopover: false
        ))
        XCTAssertFalse(StatusBarController.shouldDismissForExternalInteraction(
            openedAt: baseTime,
            now: afterGrace,
            pointerInStatusButton: false,
            pointerInPopover: true
        ))
        XCTAssertTrue(StatusBarController.shouldDismissForExternalInteraction(
            openedAt: baseTime,
            now: afterGrace,
            pointerInStatusButton: false,
            pointerInPopover: false
        ))
    }

    func testStatusBarPanelOriginPositioningAndClamping() {
        let visibleScreen = NSRect(x: 0, y: 0, width: 1440, height: 875)
        let panelSize = NSSize(width: 420, height: 500)

        // Centered under an item safely away from right edge
        let middleButton = NSRect(x: 800, y: 875, width: 80, height: 25)
        let centeredOrigin = StatusBarController.panelOrigin(
            forButtonFrame: middleButton,
            panelSize: panelSize,
            visibleScreenFrame: visibleScreen
        )
        XCTAssertEqual(centeredOrigin.x, 630)
        XCTAssertEqual(centeredOrigin.y, 369)

        // Clamped within right screen margin for items near right corner
        let rightEdgeButton = NSRect(x: 1360, y: 875, width: 60, height: 25)
        let clampedOrigin = StatusBarController.panelOrigin(
            forButtonFrame: rightEdgeButton,
            panelSize: panelSize,
            visibleScreenFrame: visibleScreen
        )
        XCTAssertEqual(clampedOrigin.x, 1012)
        XCTAssertEqual(clampedOrigin.y, 369)
    }

    // MARK: - NewNetTab Tests

    func testNewNetTabIncludesUtilitiesAndClipboard() {
        XCTAssertTrue(NewNetTab.allCases.contains(.clipboard))
        XCTAssertTrue(NewNetTab.allCases.contains(.utilities))
        XCTAssertEqual(NewNetTab.clipboard.title, "Clipboard")
        XCTAssertEqual(NewNetTab.utilities.title, "Utilities")
        XCTAssertEqual(NewNetTab.clipboard.systemImage, "doc.on.clipboard")
        XCTAssertEqual(NewNetTab.utilities.systemImage, "wrench.and.screwdriver")
    }

    @MainActor
    func testMenuBarSpeedIndicatorKeepAwakeIndicator() {
        let indicator = MenuBarSpeedIndicator(frame: .zero)
        let initialWidth = indicator.preferredWidth
        XCTAssertFalse(indicator.isKeepAwakeActive)

        indicator.isKeepAwakeActive = true
        let activeWidth = indicator.preferredWidth
        // Width must expand to accommodate the coffee cup icon (14pt + 4pt spacing = 18pt)
        XCTAssertGreaterThan(activeWidth, initialWidth)
        XCTAssertEqual(activeWidth - initialWidth, 18, accuracy: 1)

        indicator.isKeepAwakeActive = false
        XCTAssertEqual(indicator.preferredWidth, initialWidth)
    }

    // MARK: - Coordinator Integration

    func testUtilitiesCoordinatorInitialization() {
        let settings = AppSettings()
        let coordinator = UtilitiesCoordinator(settings: settings)

        XCTAssertNotNil(coordinator.keepAwake)
        XCTAssertNotNil(coordinator.clipboardHistory)
        XCTAssertNotNil(coordinator.quitOnClose)
        XCTAssertNotNil(coordinator.scrollInverter)
        XCTAssertNotNil(coordinator.finderCutPaste)
    }

    // MARK: - Accessibility Permission Tests

    func testAccessibilityPermissionStatusAndHelper() {
        let granted = AccessibilityPermissionStatus.granted
        let notGranted = AccessibilityPermissionStatus.notGranted
        let unknown = AccessibilityPermissionStatus.unknown

        XCTAssertEqual(granted, .granted)
        XCTAssertEqual(notGranted, .notGranted)
        XCTAssertEqual(unknown, .unknown)

        // Verify SystemPermissionsHelper reflection of PermissionsManager
        let currentStatus = SystemPermissionsHelper.status
        let isGranted = SystemPermissionsHelper.isAccessibilityGranted
        XCTAssertEqual(isGranted, currentStatus == .granted)

        // Nonisolated queries
        let passiveChecked = SystemPermissionsHelper.checkAccessibility(prompt: false)
        XCTAssertEqual(passiveChecked, isGranted)
        _ = SystemPermissionsHelper.checkListenEventAccess(prompt: false)

        // Stop polling cleanly in test environment
        PermissionsManager.shared.stopPolling()
    }
}

// MARK: - Discord Rich Presence Tests

private actor MockAlbumArtworkService: AlbumArtworkServiceProtocol {
    var resultToReturn: AlbumArtworkResult = .empty
    var resolveCallCount = 0

    func setResult(_ result: AlbumArtworkResult) {
        resultToReturn = result
    }

    func resolveArtwork(for track: TrackMetadata) async -> AlbumArtworkResult {
        resolveCallCount += 1
        return resultToReturn
    }
}

private actor MockDiscordRichPresence: DiscordRichPresenceServiceProtocol {
    var updateCalls: [(payload: DiscordPresencePayload, applicationID: String)] = []
    var clearCallCount = 0
    var disconnectCallCount = 0
    var statusToReturn: DiscordIPCStatus = .connected
    var didSendToReturn: Bool = true

    func updateActivity(_ payload: DiscordPresencePayload, applicationID: String) async -> DiscordIPCUpdateResult {
        updateCalls.append((payload: payload, applicationID: applicationID))
        return DiscordIPCUpdateResult(status: statusToReturn, didSend: didSendToReturn)
    }

    func setDidSend(_ value: Bool) {
        didSendToReturn = value
    }

    func clearActivity(applicationID: String) async -> DiscordIPCStatus {
        clearCallCount += 1
        return statusToReturn
    }

    func disconnect() async {
        disconnectCallCount += 1
    }
}

nonisolated private final class MockDiscordIPCServer: @unchecked Sendable {
    let socketPath: String
    private let listenFD: Int32
    private var clientFD: Int32 = -1
    private let queue = DispatchQueue(label: "test.discord.ipc.server")
    private let lock = NSLock()
    private var _receivedFrames: [(opcode: UInt32, json: [String: Any])] = []
    private var stopped = false

    var receivedFrames: [(opcode: UInt32, json: [String: Any])] {
        lock.lock()
        defer { lock.unlock() }
        return _receivedFrames
    }

    init() throws {
        // Keep socket path short enough for macOS sockaddr_un.sun_path (104 bytes).
        let shortID = UUID().uuidString.prefix(8)
        self.socketPath = "/tmp/nn-drpc-\(shortID).sock"
        unlink(socketPath)

        let fd = Darwin.socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else {
            throw NSError(domain: "MockDiscordIPCServer", code: Int(errno))
        }
        self.listenFD = fd

        var addr = sockaddr_un()
        addr.sun_family = sa_family_t(AF_UNIX)
        let bytes = socketPath.utf8CString.map { UInt8(bitPattern: $0) }
        withUnsafeMutableBytes(of: &addr.sun_path) { buf in
            buf.copyBytes(from: bytes)
        }

        let bindRes = withUnsafePointer(to: &addr) { ptr in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sockPtr in
                Darwin.bind(fd, sockPtr, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        guard bindRes == 0, Darwin.listen(fd, 1) == 0 else {
            Darwin.close(fd)
            unlink(socketPath)
            throw NSError(domain: "MockDiscordIPCServer", code: Int(errno))
        }

        queue.async { [weak self] in
            self?.serve()
        }
    }

    deinit {
        stop()
    }

    func stop() {
        lock.lock()
        guard !stopped else {
            lock.unlock()
            return
        }
        stopped = true
        let cfd = clientFD
        clientFD = -1
        lock.unlock()

        if cfd >= 0 { Darwin.close(cfd) }
        Darwin.close(listenFD)
        unlink(socketPath)
    }

    private func serve() {
        let accepted = Darwin.accept(listenFD, nil, nil)
        guard accepted >= 0 else { return }

        lock.lock()
        if stopped {
            lock.unlock()
            Darwin.close(accepted)
            return
        }
        clientFD = accepted
        lock.unlock()

        var didSendPing = false
        while true {
            guard let headerData = readExact(fd: accepted, count: DiscordIPCFraming.headerLength),
                  let header = DiscordIPCFraming.decodeHeader(headerData) else {
                break
            }
            let body = header.length > 0 ? (readExact(fd: accepted, count: Int(header.length)) ?? Data()) : Data()
            let json = (try? JSONSerialization.jsonObject(with: body) as? [String: Any]) ?? [:]

            lock.lock()
            _receivedFrames.append((opcode: header.opcode, json: json))
            lock.unlock()

            if header.opcode == DiscordIPCOpcode.handshake.rawValue {
                let ready: [String: Any] = ["cmd": "DISPATCH", "evt": "READY", "data": ["v": 1]]
                if let readyData = try? JSONSerialization.data(withJSONObject: ready) {
                    sendFrame(fd: accepted, opcode: .frame, payload: readyData)
                }
            } else if header.opcode == DiscordIPCOpcode.frame.rawValue {
                // Inject a PING once before replying to verify client PONG handling.
                if !didSendPing {
                    didSendPing = true
                    sendFrame(fd: accepted, opcode: .ping, payload: Data("{\"p\":1}".utf8))
                } else {
                    let reply: [String: Any] = [
                        "cmd": "SET_ACTIVITY",
                        "evt": NSNull(),
                        "nonce": json["nonce"] as? String ?? ""
                    ]
                    if let replyData = try? JSONSerialization.data(withJSONObject: reply) {
                        sendFrame(fd: accepted, opcode: .frame, payload: replyData)
                    }
                }
            } else if header.opcode == DiscordIPCOpcode.pong.rawValue {
                let reply: [String: Any] = [
                    "cmd": "SET_ACTIVITY",
                    "evt": NSNull(),
                    "nonce": "after-pong"
                ]
                if let replyData = try? JSONSerialization.data(withJSONObject: reply) {
                    sendFrame(fd: accepted, opcode: .frame, payload: replyData)
                }
            }
        }
    }

    private func sendFrame(fd: Int32, opcode: DiscordIPCOpcode, payload: Data) {
        let frame = DiscordIPCFraming.encodeFrame(opcode: opcode, payload: payload)
        frame.withUnsafeBytes { raw in
            guard let base = raw.baseAddress else { return }
            _ = Darwin.send(fd, base, frame.count, 0)
        }
    }

    private func readExact(fd: Int32, count: Int) -> Data? {
        var buffer = [UInt8](repeating: 0, count: count)
        var total = 0
        while total < count {
            let n = buffer.withUnsafeMutableBytes { raw in
                guard let base = raw.baseAddress else { return -1 }
                return Darwin.recv(fd, base.advanced(by: total), count - total, 0)
            }
            if n <= 0 { return nil }
            total += n
        }
        return Data(buffer)
    }
}

@MainActor
final class DiscordRichPresenceTests: XCTestCase {
    private let validAppID = "123456789012345678"
    private var testDefaults: UserDefaults!
    private var suiteName: String!
    private var settings: AppSettings!
    private var mockDetection: MockMusicDetection!
    private var mockLastFM: MockLastFM!
    private var mockListenBrainz: MockListenBrainz!
    private var mockDiscord: MockDiscordRichPresence!
    private var mockArtwork: MockAlbumArtworkService!
    private var keychain: KeychainManager!
    private var coordinator: ScrobbleCoordinator!

    override func setUp() async throws {
        try await super.setUp()
        suiteName = "test.newnet.discord.\(UUID().uuidString)"
        testDefaults = UserDefaults(suiteName: suiteName)!
        settings = AppSettings(defaults: testDefaults)
        mockDetection = MockMusicDetection()
        mockLastFM = MockLastFM()
        mockListenBrainz = MockListenBrainz()
        mockDiscord = MockDiscordRichPresence()
        mockArtwork = MockAlbumArtworkService()

        let tempVaultDir = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("NewNet-DiscordKeychain-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempVaultDir, withIntermediateDirectories: true)
        keychain = KeychainManager(
            service: "com.newnet.discord.test.\(UUID().uuidString)",
            storageDirectory: tempVaultDir,
            forceEncryptedFallback: true
        )

        coordinator = ScrobbleCoordinator(
            settings: settings,
            detectionService: mockDetection,
            lastFMService: mockLastFM,
            listenBrainzService: mockListenBrainz,
            discordService: mockDiscord,
            artworkService: mockArtwork,
            keychain: keychain
        )
    }

    override func tearDown() async throws {
        testDefaults.removePersistentDomain(forName: suiteName)
        try await super.tearDown()
    }

    func testApplicationIDValidation() {
        XCTAssertTrue(DiscordIPCFraming.isValidApplicationID("12345678901234567"))
        XCTAssertTrue(DiscordIPCFraming.isValidApplicationID("1234567890123456789012"))
        XCTAssertTrue(DiscordIPCFraming.isValidApplicationID("  123456789012345678  "))
        XCTAssertFalse(DiscordIPCFraming.isValidApplicationID(""))
        XCTAssertFalse(DiscordIPCFraming.isValidApplicationID("12345"))
        XCTAssertFalse(DiscordIPCFraming.isValidApplicationID("12345678901234567a"))
        XCTAssertFalse(DiscordIPCFraming.isValidApplicationID("12345678901234567890123"))
    }

    func testCandidateSocketPathsDeduplicatesAndTrimsTrailingSlash() {
        let paths = DiscordIPCFraming.candidateSocketPaths(environment: [
            "TMPDIR": "/var/folders/test/T/"
        ])
        XCTAssertTrue(paths.contains("/var/folders/test/T/discord-ipc-0"))
        XCTAssertTrue(paths.contains("/tmp/discord-ipc-9"))
        XCTAssertEqual(Set(paths).count, paths.count)
        XCTAssertEqual(paths.count, 20)

        let tmpOnly = DiscordIPCFraming.candidateSocketPaths(environment: ["TMPDIR": "/tmp/"])
        XCTAssertEqual(tmpOnly.count, 10)
    }

    func testFrameEncodeDecodeRoundTripAndPayloads() throws {
        let payload = Data("{\"v\":1}".utf8)
        let frame = DiscordIPCFraming.encodeFrame(opcode: .handshake, payload: payload)
        XCTAssertEqual(frame.count, 8 + payload.count)
        let decoded = DiscordIPCFraming.decodeHeader(frame.prefix(8))
        XCTAssertEqual(decoded?.opcode, DiscordIPCOpcode.handshake.rawValue)
        XCTAssertEqual(decoded?.length, UInt32(payload.count))

        let track = TrackMetadata(
            title: "A",
            artist: String(repeating: "B", count: 140),
            album: "Discovery",
            duration: 240,
            player: .spotify,
            artworkURL: URL(string: "https://i.scdn.co/image/abc123")
        )
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        let presence = DiscordPresencePayload(track: track, position: 30, now: now)
        XCTAssertEqual(presence.title, "A ")
        XCTAssertEqual(presence.artist.count, 128)
        XCTAssertTrue(presence.artist.hasSuffix("…"))
        XCTAssertEqual(presence.startTimestamp, 1_699_999_970)
        XCTAssertEqual(presence.endTimestamp, 1_700_000_210)
        XCTAssertEqual(presence.artworkURL, "https://i.scdn.co/image/abc123")

        let data = try DiscordIPCFraming.setActivityPayload(presence, pid: 42, nonce: "n1")
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        XCTAssertEqual(json["cmd"] as? String, "SET_ACTIVITY")
        XCTAssertEqual(json["nonce"] as? String, "n1")
        let args = try XCTUnwrap(json["args"] as? [String: Any])
        XCTAssertEqual(args["pid"] as? Int, 42)
        let activity = try XCTUnwrap(args["activity"] as? [String: Any])
        XCTAssertEqual(activity["type"] as? Int, 2)
        XCTAssertEqual(activity["status_display_type"] as? Int, 2)
        XCTAssertEqual(activity["name"] as? String, "Spotify")
        let timestamps = try XCTUnwrap(activity["timestamps"] as? [String: Int])
        XCTAssertEqual(timestamps["start"], 1_699_999_970)
        XCTAssertEqual(timestamps["end"], 1_700_000_210)
        let assets = try XCTUnwrap(activity["assets"] as? [String: String])
        XCTAssertEqual(assets["large_image"], "https://i.scdn.co/image/abc123")
        XCTAssertEqual(assets["large_text"], "Discovery")

        let clearData = try DiscordIPCFraming.clearActivityPayload(pid: 42, nonce: "c1")
        let clearJSON = try XCTUnwrap(JSONSerialization.jsonObject(with: clearData) as? [String: Any])
        let clearArgs = try XCTUnwrap(clearJSON["args"] as? [String: Any])
        XCTAssertTrue(clearArgs["activity"] is NSNull)
    }

    func testPresenceArtworkRejectsNonHTTPS() {
        let track = TrackMetadata(
            title: "Song",
            artist: "Artist",
            duration: 180,
            player: .spotify,
            artworkURL: URL(string: "http://insecure.example.com/art.png")
        )
        let presence = DiscordPresencePayload(track: track, position: 0)
        XCTAssertNil(presence.artworkURL)
    }

    func testPresenceDeduplicationAndSeekTolerance() {
        let base = DiscordPresencePayload(
            title: "Midnight City",
            artist: "M83",
            album: "Hurry Up",
            playerName: "Apple Music",
            startTimestamp: 1_700_000_000,
            endTimestamp: 1_700_000_240,
            artworkURL: nil
        )
        let minorDrift = DiscordPresencePayload(
            title: "Midnight City",
            artist: "M83",
            album: "Hurry Up",
            playerName: "Apple Music",
            startTimestamp: 1_700_000_002,
            endTimestamp: 1_700_000_242,
            artworkURL: nil
        )
        let seeked = DiscordPresencePayload(
            title: "Midnight City",
            artist: "M83",
            album: "Hurry Up",
            playerName: "Apple Music",
            startTimestamp: 1_700_000_020,
            endTimestamp: 1_700_000_260,
            artworkURL: nil
        )
        XCTAssertTrue(base.isEquivalent(to: minorDrift))
        XCTAssertFalse(base.isEquivalent(to: seeked))
    }

    func testSettingsPersistenceDefaultsToDisabled() {
        XCTAssertFalse(settings.isDiscordRichPresenceEnabled)
        XCTAssertEqual(settings.discordApplicationID, "")

        settings.discordApplicationID = "  \(validAppID)  "
        settings.isDiscordRichPresenceEnabled = true

        let reloaded = AppSettings(defaults: testDefaults)
        XCTAssertTrue(reloaded.isDiscordRichPresenceEnabled)
        XCTAssertEqual(reloaded.discordApplicationID, validAppID)
    }

    func testCoordinatorDisabledByDefaultDoesNotCallDiscord() async {
        let track = TrackMetadata(title: "Track", artist: "Artist", duration: 200, player: .appleMusic)
        mockDetection.stubbedResult = DetectionResult(track: track, state: .playing(position: 10), player: .appleMusic)
        await coordinator.pollPlayback()
        try? await Task.sleep(nanoseconds: 50_000_000)

        let updates = await mockDiscord.updateCalls.count
        XCTAssertEqual(updates, 0)
        XCTAssertEqual(coordinator.discordStatus, .disabled)
    }

    func testCoordinatorDeduplicatesSeekAndClearsOnPauseAndToggleOff() async {
        settings.discordApplicationID = validAppID
        settings.isDiscordRichPresenceEnabled = true
        try? await Task.sleep(nanoseconds: 50_000_000)

        let track = TrackMetadata(title: "Starboy", artist: "The Weeknd", album: "Starboy", duration: 230, player: .spotify)
        let baseNow = Date(timeIntervalSince1970: 1_700_000_000)

        // Start playing -> updates Discord even without Last.fm / ListenBrainz connected
        coordinator.syncDiscordPresence(track: track, state: .playing(position: 10), now: baseNow)
        try? await Task.sleep(nanoseconds: 50_000_000)
        let countAfterStart = await mockDiscord.updateCalls.count
        XCTAssertEqual(countAfterStart, 1)
        XCTAssertEqual(coordinator.discordStatus, .connected)

        // 2s later at position 12 (no drift) -> deduplicated
        coordinator.syncDiscordPresence(track: track, state: .playing(position: 12), now: baseNow.addingTimeInterval(2))
        try? await Task.sleep(nanoseconds: 50_000_000)
        let countAfterNoDrift = await mockDiscord.updateCalls.count
        XCTAssertEqual(countAfterNoDrift, 1)

        // Seek forward by 40s -> sends updated timestamp
        coordinator.syncDiscordPresence(track: track, state: .playing(position: 52), now: baseNow.addingTimeInterval(4))
        try? await Task.sleep(nanoseconds: 50_000_000)
        let countAfterSeek = await mockDiscord.updateCalls.count
        XCTAssertEqual(countAfterSeek, 2)

        // Pause -> clears once
        coordinator.syncDiscordPresence(track: track, state: .paused(position: 52), now: baseNow.addingTimeInterval(6))
        try? await Task.sleep(nanoseconds: 50_000_000)
        let clearsAfterPause = await mockDiscord.clearCallCount
        XCTAssertEqual(clearsAfterPause, 1)

        // Repeated pause -> does not spam clear
        coordinator.syncDiscordPresence(track: track, state: .paused(position: 52), now: baseNow.addingTimeInterval(8))
        try? await Task.sleep(nanoseconds: 50_000_000)
        let clearsAfterSecondPause = await mockDiscord.clearCallCount
        XCTAssertEqual(clearsAfterSecondPause, 1)

        // Toggle off -> disconnects and resets status
        let disconnectsBeforeOff = await mockDiscord.disconnectCallCount
        settings.isDiscordRichPresenceEnabled = false
        try? await Task.sleep(nanoseconds: 50_000_000)
        let disconnectsAfterOff = await mockDiscord.disconnectCallCount
        XCTAssertGreaterThan(disconnectsAfterOff, disconnectsBeforeOff)
        XCTAssertEqual(coordinator.discordStatus, .disabled)
    }

    func testLoopbackUnixSocketHandshakePingPongSetAndClear() async throws {
        let server = try MockDiscordIPCServer()
        defer { server.stop() }

        let service = DiscordRichPresenceService(
            socketPathsOverride: [server.socketPath],
            minUpdateInterval: 0.0,
            reconnectBackoff: 0.0
        )
        let track = TrackMetadata(
            title: "Instant Crush",
            artist: "Daft Punk",
            album: "Random Access Memories",
            duration: 337,
            player: .appleMusic
        )
        let payload = DiscordPresencePayload(track: track, position: 15, now: Date(timeIntervalSince1970: 1_700_000_000))

        let updateResult = await service.updateActivity(payload, applicationID: validAppID)
        XCTAssertEqual(updateResult.status, .connected)
        XCTAssertTrue(updateResult.didSend)

        let clearStatus = await service.clearActivity(applicationID: validAppID)
        XCTAssertEqual(clearStatus, .connected)

        await service.disconnect()

        let frames = server.receivedFrames
        XCTAssertTrue(frames.contains { $0.opcode == DiscordIPCOpcode.handshake.rawValue })
        XCTAssertTrue(frames.contains { $0.opcode == DiscordIPCOpcode.pong.rawValue })
        let setFrames = frames.filter { $0.opcode == DiscordIPCOpcode.frame.rawValue && ($0.json["cmd"] as? String) == "SET_ACTIVITY" }
        XCTAssertEqual(setFrames.count, 2)
    }

    func testThrottledUpdateIsNotMarkedSentAndRetriesOnNextSync() async {
        settings.discordApplicationID = validAppID
        settings.isDiscordRichPresenceEnabled = true
        try? await Task.sleep(nanoseconds: 50_000_000)

        let trackA = TrackMetadata(title: "Track A", artist: "Artist A", duration: 200, player: .appleMusic)
        let trackB = TrackMetadata(title: "Track B", artist: "Artist B", duration: 200, player: .appleMusic)
        let now = Date(timeIntervalSince1970: 1_700_000_000)

        // Track A sends normally
        coordinator.syncDiscordPresence(track: trackA, state: .playing(position: 0), now: now)
        try? await Task.sleep(nanoseconds: 50_000_000)

        // Track B is throttled (didSend == false)
        await mockDiscord.setDidSend(false)
        coordinator.syncDiscordPresence(track: trackB, state: .playing(position: 0), now: now.addingTimeInterval(0.2))
        try? await Task.sleep(nanoseconds: 50_000_000)

        // Next poll for Track B must retry because previous attempt was throttled (not sent).
        await mockDiscord.setDidSend(true)
        coordinator.syncDiscordPresence(track: trackB, state: .playing(position: 2), now: now.addingTimeInterval(2.2))
        try? await Task.sleep(nanoseconds: 50_000_000)

        let callCount = await mockDiscord.updateCalls.count
        XCTAssertEqual(callCount, 3)

        // Once sent, identical Track B poll is deduplicated.
        coordinator.syncDiscordPresence(track: trackB, state: .playing(position: 4), now: now.addingTimeInterval(4.2))
        try? await Task.sleep(nanoseconds: 50_000_000)
        let finalCallCount = await mockDiscord.updateCalls.count
        XCTAssertEqual(finalCallCount, 3)
    }

    func testServiceThrottleReturnsDidSendFalse() async throws {
        let server = try MockDiscordIPCServer()
        defer { server.stop() }

        let service = DiscordRichPresenceService(
            socketPathsOverride: [server.socketPath],
            minUpdateInterval: 5.0,
            reconnectBackoff: 0.0
        )
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        let first = DiscordPresencePayload(
            track: TrackMetadata(title: "One", artist: "Artist", duration: 180, player: .appleMusic),
            position: 0,
            now: now
        )
        let second = DiscordPresencePayload(
            track: TrackMetadata(title: "Two", artist: "Artist", duration: 180, player: .appleMusic),
            position: 0,
            now: now
        )

        let r1 = await service.updateActivity(first, applicationID: validAppID)
        XCTAssertEqual(r1, DiscordIPCUpdateResult(status: .connected, didSend: true))

        let r2 = await service.updateActivity(second, applicationID: validAppID)
        XCTAssertEqual(r2, DiscordIPCUpdateResult(status: .connected, didSend: false))

        service.disconnectSynchronously()
    }

    func testAlbumArtworkURLUpgradeAndMatching() {
        let upgraded = AlbumArtworkMatcher.upgradedArtworkURL(
            from: "https://is1-ssl.mzstatic.com/image/thumb/Music211/v4/0b/ae/ae/cover/100x100bb.jpg"
        )
        XCTAssertEqual(
            upgraded?.absoluteString,
            "https://is1-ssl.mzstatic.com/image/thumb/Music211/v4/0b/ae/ae/cover/600x600bb.jpg"
        )
        XCTAssertNil(AlbumArtworkMatcher.upgradedArtworkURL(from: "http://example.com/100x100bb.jpg"))

        let track = TrackMetadata(
            title: "O Vasumathi",
            artist: "Yazin Nizar & RiTA",
            album: "Bharat Ane Nenu",
            duration: 274,
            player: .appleMusic
        )
        let wrong = ITunesTrackResult(
            trackName: "Completely Different",
            artistName: "Someone Else",
            collectionName: "Other",
            artworkUrl100: "https://is1-ssl.mzstatic.com/wrong/100x100bb.jpg"
        )
        let exact = ITunesTrackResult(
            trackName: "O Vasumathi",
            artistName: "Yazin Nizar & RiTA",
            collectionName: "Bharat Ane Nenu (Original Motion Picture Soundtrack)",
            artworkUrl100: "https://is1-ssl.mzstatic.com/right/100x100bb.jpg"
        )
        XCTAssertNil(AlbumArtworkMatcher.selectBestMatch(from: [wrong], for: track))
        XCTAssertEqual(
            AlbumArtworkMatcher.selectBestMatch(from: [wrong, exact], for: track)?.artworkUrl100,
            exact.artworkUrl100
        )
    }

    func testCoordinatorResolvesAndPreservesAppleMusicArtworkForDiscord() async throws {
        let artURL = URL(string: "https://is1-ssl.mzstatic.com/image/thumb/test/600x600bb.jpg")!
        await mockArtwork.setResult(
            AlbumArtworkResult(
                artworkURL: artURL,
                imageData: nil,
                primaryColor: ArtworkRGB(red: 0.9, green: 0.3, blue: 0.2),
                secondaryColor: ArtworkRGB(red: 0.2, green: 0.4, blue: 0.9)
            )
        )

        settings.discordApplicationID = validAppID
        settings.isDiscordRichPresenceEnabled = true
        try? await Task.sleep(nanoseconds: 50_000_000)

        let appleMusicTrack = TrackMetadata(
            title: "O Vasumathi",
            artist: "Yazin Nizar & RiTA",
            album: "Bharat Ane Nenu",
            duration: 274,
            player: .appleMusic,
            artworkURL: nil
        )
        mockDetection.stubbedResult = DetectionResult(
            track: appleMusicTrack,
            state: .playing(position: 10),
            player: .appleMusic
        )
        await coordinator.pollPlayback()
        try? await Task.sleep(nanoseconds: 80_000_000)

        XCTAssertEqual(coordinator.currentTrackArtworkURL, artURL)
        XCTAssertEqual(coordinator.currentTrack?.artworkURL, artURL)
        XCTAssertEqual(coordinator.currentTrackPrimaryColor, ArtworkRGB(red: 0.9, green: 0.3, blue: 0.2))

        // Second poll where AppleScript again returns artworkURL: nil must PRESERVE resolved artworkURL
        mockDetection.stubbedResult = DetectionResult(
            track: appleMusicTrack,
            state: .playing(position: 12),
            player: .appleMusic
        )
        await coordinator.pollPlayback()
        try? await Task.sleep(nanoseconds: 50_000_000)

        XCTAssertEqual(coordinator.currentTrackArtworkURL, artURL)
        let lastSent = await mockDiscord.updateCalls.last
        XCTAssertEqual(lastSent?.payload.artworkURL, artURL.absoluteString)
    }
}

// MARK: - Screenshot Auto-Copy Tests

@MainActor
final class ScreenshotClipboardTests: XCTestCase {
    private var tempDir: URL!
    private var testDefaults: UserDefaults!
    private var suiteName: String!

    override func setUp() async throws {
        try await super.setUp()
        tempDir = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("NewNet-ScreenshotTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        suiteName = "test.newnet.screenshot.\(UUID().uuidString)"
        testDefaults = UserDefaults(suiteName: suiteName)!
    }

    override func tearDown() async throws {
        testDefaults.removePersistentDomain(forName: suiteName)
        try? FileManager.default.removeItem(at: tempDir)
        try await super.tearDown()
    }

    private func writeSamplePNG(to url: URL) throws {
        let rep = NSBitmapImageRep(
            bitmapDataPlanes: nil,
            pixelsWide: 32,
            pixelsHigh: 32,
            bitsPerSample: 8,
            samplesPerPixel: 4,
            hasAlpha: true,
            isPlanar: false,
            colorSpaceName: .deviceRGB,
            bytesPerRow: 0,
            bitsPerPixel: 0
        )!
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
        NSColor.systemBlue.setFill()
        NSRect(x: 0, y: 0, width: 32, height: 32).fill()
        NSGraphicsContext.restoreGraphicsState()
        let pngData = rep.representation(using: .png, properties: [:])!
        try pngData.write(to: url)
    }

    func testScreenshotDirectoryResolutionAndMatching() {
        let fakeHome = tempDir.appendingPathComponent("Home", isDirectory: true)
        let customDir = tempDir.appendingPathComponent("CustomShots", isDirectory: true)
        try? FileManager.default.createDirectory(at: customDir, withIntermediateDirectories: true)

        XCTAssertEqual(
            ScreenshotFileMatcher.resolveScreenshotDirectory(defaults: testDefaults, homeDirectory: fakeHome),
            fakeHome.appendingPathComponent("Desktop", isDirectory: true)
        )

        testDefaults.set(customDir.path, forKey: "location")
        XCTAssertEqual(
            ScreenshotFileMatcher.resolveScreenshotDirectory(defaults: testDefaults, homeDirectory: fakeHome),
            customDir
        )

        XCTAssertTrue(ScreenshotFileMatcher.isLikelyScreenshot(url: customDir.appendingPathComponent("Screenshot 2026-12-23 at 11.45.00 AM.png")))
        XCTAssertTrue(ScreenshotFileMatcher.isLikelyScreenshot(url: customDir.appendingPathComponent("Screen Shot 2026-12-23.png")))
        XCTAssertTrue(ScreenshotFileMatcher.isLikelyScreenshot(url: customDir.appendingPathComponent("MyCap_1.jpg"), customPrefix: "MyCap"))
        XCTAssertFalse(ScreenshotFileMatcher.isLikelyScreenshot(url: customDir.appendingPathComponent(".Screenshot 2026-12-23.png")))
        XCTAssertFalse(ScreenshotFileMatcher.isLikelyScreenshot(url: customDir.appendingPathComponent("vacation.png")))
        XCTAssertFalse(ScreenshotFileMatcher.isLikelyScreenshot(url: customDir.appendingPathComponent("Screenshot notes.txt")))
    }

    func testNewScreenshotIsRecordedAndCopiedWithoutDuplication() throws {
        // Pre-existing screenshot must be ignored on start.
        let existingURL = tempDir.appendingPathComponent("Screenshot 2026-12-20 at 09.00.00 AM.png")
        try writeSamplePNG(to: existingURL)

        let pasteboard = NSPasteboard.withUniqueName()
        let storageURL = tempDir.appendingPathComponent("clipboard.json")
        let history = ClipboardHistoryService(
            pasteboard: pasteboard,
            storageURL: storageURL,
            startMonitoringImmediately: false
        )

        let monitor = ScreenshotClipboardMonitor(watchedDirectoryURL: tempDir) { url, image in
            history.recordScreenshot(from: url, image: image)
        }
        monitor.start()
        defer { monitor.stop() }

        // Add a non-screenshot image and a real new screenshot.
        let randomPhotoURL = tempDir.appendingPathComponent("random_photo.png")
        try writeSamplePNG(to: randomPhotoURL)
        let newShotURL = tempDir.appendingPathComponent("Screenshot 2026-12-23 at 11.46.00 AM.png")
        try writeSamplePNG(to: newShotURL)

        monitor.scanNow()

        XCTAssertEqual(history.items.count, 1)
        XCTAssertEqual(history.items.first?.kind, .image)
        XCTAssertEqual(history.items.first?.text, "Screenshot 2026-12-23 at 11.46.00 AM.png")
        XCTAssertEqual(history.items.first?.filePaths?.map { URL(fileURLWithPath: $0).resolvingSymlinksInPath().path }, [newShotURL.resolvingSymlinksInPath().path])
        XCTAssertNotNil(history.items.first?.imageThumbnailData)

        // System pasteboard must contain a single clean PNG+TIFF image item (no conflicting fileURL item).
        XCTAssertEqual(pasteboard.pasteboardItems?.count, 1)
        let pngData = try XCTUnwrap(pasteboard.data(forType: .png))
        XCTAssertEqual(Array(pngData.prefix(4)), [0x89, 0x50, 0x4E, 0x47])
        XCTAssertNotNil(pasteboard.data(forType: .tiff))
        XCTAssertNil(pasteboard.data(forType: .fileURL))
        XCTAssertNotNil(NSImage(pasteboard: pasteboard))
        history.pollPasteboard()
        XCTAssertEqual(history.items.count, 1)

        // Copying from history must also emit a single valid full-resolution PNG+TIFF item.
        if let saved = history.items.first {
            history.copyToPasteboard(saved)
            XCTAssertEqual(pasteboard.pasteboardItems?.count, 1)
            let copiedPNG = try XCTUnwrap(pasteboard.data(forType: .png))
            XCTAssertEqual(Array(copiedPNG.prefix(4)), [0x89, 0x50, 0x4E, 0x47])
            XCTAssertNil(pasteboard.data(forType: .fileURL))
        }

        // Re-scanning the same directory must NOT duplicate it either.
        monitor.scanNow()
        XCTAssertEqual(history.items.count, 1)
    }

    func testAutoCopyScreenshotsSettingDefaultsTrueAndPersists() {
        let settings = AppSettings(defaults: testDefaults)
        XCTAssertTrue(settings.autoCopyScreenshotsToClipboard)

        settings.autoCopyScreenshotsToClipboard = false
        let reloaded = AppSettings(defaults: testDefaults)
        XCTAssertFalse(reloaded.autoCopyScreenshotsToClipboard)
    }
}

// MARK: - SpeedTestService Tests

private final class StubSpeedTestURLProtocol: URLProtocol {
    typealias Handler = @Sendable (URLRequest) -> (HTTPURLResponse, Data)

    private static let lock = NSLock()
    private nonisolated(unsafe) static var _handler: Handler?

    static var handler: Handler? {
        get { lock.withLock { _handler } }
        set { lock.withLock { _handler = newValue } }
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        guard let handler = Self.handler else {
            client?.urlProtocol(self, didFailWithError: URLError(.badServerResponse))
            return
        }
        let (response, data) = handler(request)
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        if !data.isEmpty {
            client?.urlProtocol(self, didLoad: data)
        }
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}

@MainActor
final class SpeedTestServiceTests: XCTestCase {
    private let baseURL = URL(string: "https://speed.cloudflare.com")!

    override func tearDown() {
        StubSpeedTestURLProtocol.handler = nil
        super.tearDown()
    }

    func testURLBuildersDoNotPercentEncodeQuerySeparator() throws {
        let downURL = try XCTUnwrap(SpeedTestService.makeDownloadURL(baseURL: baseURL, byteCount: 25_000_000, nonce: "abc-123"))
        XCTAssertFalse(downURL.absoluteString.contains("%3F"))
        XCTAssertEqual(downURL.path, "/__down")
        let downComponents = try XCTUnwrap(URLComponents(url: downURL, resolvingAgainstBaseURL: false))
        XCTAssertEqual(downComponents.queryItems?.first(where: { $0.name == "bytes" })?.value, "25000000")
        XCTAssertEqual(downComponents.queryItems?.first(where: { $0.name == "nocache" })?.value, "abc-123")

        let upURL = try XCTUnwrap(SpeedTestService.makeUploadURL(baseURL: baseURL, nonce: "xyz-789"))
        XCTAssertFalse(upURL.absoluteString.contains("%3F"))
        XCTAssertEqual(upURL.path, "/__up")
        let upComponents = try XCTUnwrap(URLComponents(url: upURL, resolvingAgainstBaseURL: false))
        XCTAssertEqual(upComponents.queryItems?.first(where: { $0.name == "nocache" })?.value, "xyz-789")
    }

    func testHTTPResponseValidationRejectsErrorsAndHTML() {
        let okBinary = HTTPURLResponse(url: baseURL, statusCode: 200, httpVersion: nil, headerFields: ["Content-Type": "application/octet-stream"])
        let okEmpty = HTTPURLResponse(url: baseURL, statusCode: 200, httpVersion: nil, headerFields: nil)
        let okHTML = HTTPURLResponse(url: baseURL, statusCode: 200, httpVersion: nil, headerFields: ["Content-Type": "text/html; charset=utf-8"])
        let notFound = HTTPURLResponse(url: baseURL, statusCode: 404, httpVersion: nil, headerFields: ["Content-Type": "text/html"])
        let serverError = HTTPURLResponse(url: baseURL, statusCode: 500, httpVersion: nil, headerFields: nil)

        XCTAssertTrue(SpeedTestService.isValidHTTPResponse(okBinary, rejectHTML: true))
        XCTAssertTrue(SpeedTestService.isValidHTTPResponse(okEmpty, rejectHTML: true))
        XCTAssertFalse(SpeedTestService.isValidHTTPResponse(okHTML, rejectHTML: true))
        XCTAssertTrue(SpeedTestService.isValidHTTPResponse(okHTML, rejectHTML: false))
        XCTAssertFalse(SpeedTestService.isValidHTTPResponse(notFound, rejectHTML: true))
        XCTAssertFalse(SpeedTestService.isValidHTTPResponse(notFound, rejectHTML: false))
        XCTAssertFalse(SpeedTestService.isValidHTTPResponse(serverError, rejectHTML: false))
        XCTAssertFalse(SpeedTestService.isValidHTTPResponse(nil, rejectHTML: false))
    }

    func testServerTimingParsing() {
        let combined = #"cfSpeedEdge;dur=2.5, cfSpeedWorker;dur=17.5, cfL4;desc="?proto=TCP&rtt=26771&min_rtt=26699""#
        let rtt = SpeedTestService.parseServerTimingRTTMilliseconds(from: combined)
        XCTAssertNotNil(rtt)
        XCTAssertEqual(rtt ?? 0, 26.771, accuracy: 0.001)

        let processing = SpeedTestService.parseServerProcessingMilliseconds(from: combined)
        XCTAssertEqual(processing, 20.0, accuracy: 0.001)

        XCTAssertNil(SpeedTestService.parseServerTimingRTTMilliseconds(from: "cfSpeedEdge;dur=2"))
        XCTAssertEqual(SpeedTestService.parseServerProcessingMilliseconds(from: nil), 0)
    }

    func testLatencyMetricsRejectsOutliersAndEmptyInput() {
        XCTAssertNil(SpeedTestService.computeLatencyMetrics(samplesMs: []))
        XCTAssertNil(SpeedTestService.computeLatencyMetrics(samplesMs: [0, -5, .nan]))

        let metrics = SpeedTestService.computeLatencyMetrics(samplesMs: [24, 26, 25, 27, 2500])
        XCTAssertNotNil(metrics)
        XCTAssertEqual(metrics?.median ?? 0, 25.5, accuracy: 0.01)
        XCTAssertLessThan(metrics?.jitter ?? 999, 5.0)
    }

    func testThroughputTrimmedMeanDiscardsRampUpAndOutliers() {
        XCTAssertNil(SpeedTestService.computeThroughputMbps(samples: [], rampUpSeconds: 1.5))

        let samples: [SpeedTestService.ThroughputSample] = [
            .init(elapsedSeconds: 0.25, megabitsPerSecond: 10),
            .init(elapsedSeconds: 0.50, megabitsPerSecond: 20),
            .init(elapsedSeconds: 1.00, megabitsPerSecond: 40),
            .init(elapsedSeconds: 1.50, megabitsPerSecond: 180),
            .init(elapsedSeconds: 1.75, megabitsPerSecond: 190),
            .init(elapsedSeconds: 2.00, megabitsPerSecond: 195),
            .init(elapsedSeconds: 2.25, megabitsPerSecond: 200),
            .init(elapsedSeconds: 2.50, megabitsPerSecond: 205),
            .init(elapsedSeconds: 2.75, megabitsPerSecond: 200),
            .init(elapsedSeconds: 3.00, megabitsPerSecond: 400), // burst outlier
            .init(elapsedSeconds: 3.25, megabitsPerSecond: 50),  // dip outlier
            .init(elapsedSeconds: 3.50, megabitsPerSecond: 198),
            .init(elapsedSeconds: 3.75, megabitsPerSecond: 202),
            .init(elapsedSeconds: 4.00, megabitsPerSecond: 199),
        ]
        let result = SpeedTestService.computeThroughputMbps(samples: samples, rampUpSeconds: 1.5)
        XCTAssertNotNil(result)
        XCTAssertEqual(result ?? 0, 196.6, accuracy: 2.0)
    }

    func testAdaptiveUploadChunkSizing() {
        XCTAssertEqual(SpeedTestService.nextUploadChunkSize(current: 1_000_000, durationSeconds: 0.4), 4_000_000)
        XCTAssertEqual(SpeedTestService.nextUploadChunkSize(current: 4_000_000, durationSeconds: 0.5), 8_000_000)
        XCTAssertEqual(SpeedTestService.nextUploadChunkSize(current: 2_000_000, durationSeconds: 1.2), 4_000_000)
        XCTAssertEqual(SpeedTestService.nextUploadChunkSize(current: 1_000_000, durationSeconds: 3.0), 1_000_000)
    }

    func testServiceFailsCleanlyOn404InsteadOfSavingBogusResult() async {
        let suiteName = "test.newnet.speedtest.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        StubSpeedTestURLProtocol.handler = { request in
            let url = request.url ?? URL(string: "https://speed.cloudflare.com")!
            let response = HTTPURLResponse(
                url: url,
                statusCode: 404,
                httpVersion: nil,
                headerFields: ["Content-Type": "text/html"]
            )!
            return (response, Data(repeating: 0x41, count: 9_332))
        }

        let config = SpeedTestService.Configuration(
            baseURL: baseURL,
            streamCount: 2,
            phaseDurationSeconds: 1.0,
            rampUpSeconds: 0.25,
            sampleIntervalMilliseconds: 100,
            downloadChunkBytes: 100_000,
            initialUploadChunkBytes: 50_000,
            maxUploadChunkBytes: 100_000,
            latencyProbeCount: 3
        )
        let service = SpeedTestService(
            defaults: defaults,
            configuration: config,
            protocolClasses: [StubSpeedTestURLProtocol.self]
        )
        service.start()

        for _ in 0..<60 {
            if case .failed = service.phase { break }
            if service.phase == .complete { break }
            try? await Task.sleep(for: .milliseconds(50))
        }

        if case .failed = service.phase {
            // Expected: 404 must fail cleanly, never record a fake 1.8 Mbps download.
        } else {
            XCTFail("Expected .failed phase on HTTP 404 responses, got \(service.phase)")
        }
        XCTAssertNil(service.downloadMegabitsPerSecond)
        XCTAssertNil(service.uploadMegabitsPerSecond)
        XCTAssertTrue(service.history.isEmpty)
    }
}

final class HardeningRegressionTests: XCTestCase {
    func testKeychainVaultDoesNotWipeExistingVaultWhenMasterKeyMissing() async throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("newnet-keychain-safety-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let serviceName = "com.newnet.test.\(UUID().uuidString)"
        let manager = KeychainManager(
            service: serviceName,
            storageDirectory: tempDir,
            forceEncryptedFallback: true
        )

        let saved = await manager.save(key: "api_key", value: "secret-123")
        XCTAssertTrue(saved)

        let vaultURL = tempDir.appendingPathComponent("vault-v2-\(serviceName).dat")
        let keyURL = tempDir.appendingPathComponent(".vault-key-\(serviceName)")
        XCTAssertTrue(FileManager.default.fileExists(atPath: vaultURL.path))
        let originalVaultData = try Data(contentsOf: vaultURL)

        try FileManager.default.removeItem(at: keyURL)

        let freshManager = KeychainManager(
            service: serviceName,
            storageDirectory: tempDir,
            forceEncryptedFallback: true
        )
        let loaded = await freshManager.get(key: "api_key")
        XCTAssertNil(loaded)

        // Saving while an existing vault's master key is unreadable must fail closed rather than overwriting it.
        let overwriteAttempt = await freshManager.save(key: "other_key", value: "new-secret")
        XCTAssertFalse(overwriteAttempt)
        let preservedVaultData = try Data(contentsOf: vaultURL)
        XCTAssertEqual(preservedVaultData, originalVaultData)
    }

    func testDiscordSocketPathRejectsRegularFileAndSymlink() throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("newnet-discord-sock-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let regularFile = tempDir.appendingPathComponent("discord-ipc-0")
        try Data("not-a-socket".utf8).write(to: regularFile)
        XCTAssertFalse(DiscordUnixSocketTransport.isSafeSocketPath(regularFile.path))

        let symlinkURL = tempDir.appendingPathComponent("discord-ipc-1")
        try FileManager.default.createSymbolicLink(at: symlinkURL, withDestinationURL: regularFile)
        XCTAssertFalse(DiscordUnixSocketTransport.isSafeSocketPath(symlinkURL.path))
    }

    func testTimeFormattingPaddingAndRelativeTimestamps() {
        XCTAssertEqual(TimeFormatting.formatTimestamp(0, padMinutes: true), "00:00")
        XCTAssertEqual(TimeFormatting.formatTimestamp(72, padMinutes: true), "01:12")
        XCTAssertEqual(TimeFormatting.formatTimestamp(3735, padMinutes: true), "1:02:15")

        let reference = Date(timeIntervalSince1970: 1_000_000)
        XCTAssertEqual(TimeFormatting.relativeTimeString(from: reference.addingTimeInterval(-2), now: reference), "Just now")
        XCTAssertEqual(TimeFormatting.relativeTimeString(from: reference.addingTimeInterval(-12), now: reference), "12s ago")
        XCTAssertEqual(TimeFormatting.relativeTimeString(from: reference.addingTimeInterval(-300), now: reference), "5m ago")
        XCTAssertEqual(TimeFormatting.relativeTimeString(from: reference.addingTimeInterval(-7200), now: reference), "2h ago")
        XCTAssertEqual(TimeFormatting.relativeTimeString(from: reference.addingTimeInterval(-259_200), now: reference), "3d ago")
    }
}



