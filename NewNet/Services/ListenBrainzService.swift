import Foundation

protocol ListenBrainzServiceProtocol: Sendable {
    func validateToken(_ token: String) async throws -> (valid: Bool, username: String)
    func updateNowPlaying(track: TrackMetadata, token: String) async throws
    func scrobble(track: TrackMetadata, timestamp: Date, token: String) async throws
}

final class ListenBrainzService: ListenBrainzServiceProtocol, Sendable {
    static let shared = ListenBrainzService()

    private let baseURL = URL(string: "https://api.listenbrainz.org/1/")!
    private let urlSession: URLSession

    init(session: URLSession = .shared) {
        self.urlSession = session
    }

    private struct ValidateResponse: Decodable {
        let code: Int?
        let message: String?
        let valid: Bool?
        let user_name: String?
    }

    private struct SubmitPayload: Encodable {
        struct Item: Encodable {
            struct TrackMetadataPayload: Encodable {
                struct AdditionalInfo: Encodable {
                    let media_player: String
                    let submission_client: String
                    let duration_ms: Int?
                }

                let artist_name: String
                let track_name: String
                let release_name: String?
                let additional_info: AdditionalInfo
            }

            let listened_at: Int?
            let track_metadata: TrackMetadataPayload
        }

        let listen_type: String
        let payload: [Item]
    }

    func validateToken(_ token: String) async throws -> (valid: Bool, username: String) {
        let cleanToken = try sanitizedToken(token)

        let url = baseURL.appendingPathComponent("validate-token")
        var request = URLRequest(url: url)
        request.setValue("Token \(cleanToken)", forHTTPHeaderField: "Authorization")

        let (data, response) = try await urlSession.data(for: request)
        guard let httpResponse = response as? HTTPURLResponse else {
            throw ListenBrainzError.invalidResponse
        }

        let decoded = try? HTTPClient.sharedDecoder.decode(ValidateResponse.self, from: data)
        guard httpResponse.statusCode == 200 else {
            throw ListenBrainzError.invalidToken(decoded?.message ?? "HTTP \(httpResponse.statusCode)")
        }
        guard let decoded, decoded.valid == true, let username = decoded.user_name else {
            throw ListenBrainzError.invalidToken(decoded?.message ?? "Invalid user token")
        }

        return (true, username)
    }

    func updateNowPlaying(track: TrackMetadata, token: String) async throws {
        try await submit(
            listenType: "playing_now",
            track: track,
            timestamp: nil,
            token: token
        )
    }

    func scrobble(track: TrackMetadata, timestamp: Date, token: String) async throws {
        try await submit(
            listenType: "single",
            track: track,
            timestamp: timestamp,
            token: token
        )
    }

    private func sanitizedToken(_ token: String) throws -> String {
        let cleanToken = token.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanToken.isEmpty else {
            throw ListenBrainzError.emptyToken
        }
        guard !cleanToken.contains(where: { $0 == "\r" || $0 == "\n" }) else {
            throw ListenBrainzError.invalidToken("Token contains invalid newline characters.")
        }
        return cleanToken
    }

    private func submit(
        listenType: String,
        track: TrackMetadata,
        timestamp: Date?,
        token: String
    ) async throws {
        let cleanToken = try sanitizedToken(token)

        let url = baseURL.appendingPathComponent("submit-listens")
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("Token \(cleanToken)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")

        let releaseName = (track.album?.isEmpty == false) ? track.album : nil
        let durationMs = track.duration > 0 ? Int(track.duration * 1000) : nil
        let payload = SubmitPayload(
            listen_type: listenType,
            payload: [
                SubmitPayload.Item(
                    listened_at: timestamp.map { Int($0.timeIntervalSince1970) },
                    track_metadata: SubmitPayload.Item.TrackMetadataPayload(
                        artist_name: track.artist,
                        track_name: track.title,
                        release_name: releaseName,
                        additional_info: SubmitPayload.Item.TrackMetadataPayload.AdditionalInfo(
                            media_player: track.player.rawValue,
                            submission_client: "NewNet",
                            duration_ms: durationMs
                        )
                    )
                )
            ]
        )

        request.httpBody = try HTTPClient.sharedEncoder.encode(payload)

        let (data, response) = try await urlSession.data(for: request)
        guard let httpResponse = response as? HTTPURLResponse else {
            throw ListenBrainzError.invalidResponse
        }

        guard (200...299).contains(httpResponse.statusCode) else {
            let errorText = String(data: data, encoding: .utf8) ?? "HTTP \(httpResponse.statusCode)"
            throw ListenBrainzError.submissionFailed(errorText)
        }
    }
}

enum ListenBrainzError: LocalizedError, Equatable {
    case emptyToken
    case invalidToken(String)
    case invalidResponse
    case submissionFailed(String)

    var errorDescription: String? {
        switch self {
        case .emptyToken: return "ListenBrainz user token cannot be empty."
        case .invalidToken(let msg): return "ListenBrainz token validation failed: \(msg)"
        case .invalidResponse: return "Received invalid response from ListenBrainz API."
        case .submissionFailed(let msg): return "ListenBrainz submission failed: \(msg)"
        }
    }
}
