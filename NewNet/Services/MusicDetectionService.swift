import AppKit
import Foundation

struct DetectionResult: Sendable {
    let track: TrackMetadata?
    let state: PlaybackState
    let player: MusicPlayerApp
}

@MainActor
protocol MusicDetectionServiceProtocol: Sendable {
    func detectCurrentPlayback() async -> DetectionResult
    func togglePlayPause(player: MusicPlayerApp?) async
    func nextTrack(player: MusicPlayerApp?) async
    func previousTrack(player: MusicPlayerApp?) async
}

@MainActor
final class MusicDetectionService: MusicDetectionServiceProtocol {
    func detectCurrentPlayback() async -> DetectionResult {
        let isMusicRunning = !NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.Music").isEmpty
        let isSpotifyRunning = !NSRunningApplication.runningApplications(withBundleIdentifier: "com.spotify.client").isEmpty

        if isMusicRunning, let result = await Self.queryAppleMusic() {
            return result
        }

        if isSpotifyRunning, let result = await Self.querySpotify() {
            return result
        }

        return DetectionResult(track: nil, state: .stopped, player: .other)
    }

    func togglePlayPause(player: MusicPlayerApp? = nil) async {
        await sendCommand("playpause", player: player)
    }

    func nextTrack(player: MusicPlayerApp? = nil) async {
        await sendCommand("next track", player: player)
    }

    func previousTrack(player: MusicPlayerApp? = nil) async {
        await sendCommand("previous track", player: player)
    }

    private func sendCommand(_ command: String, player: MusicPlayerApp?) async {
        let isMusicRunning = !NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.Music").isEmpty
        let isSpotifyRunning = !NSRunningApplication.runningApplications(withBundleIdentifier: "com.spotify.client").isEmpty

        let targetApp: String? = {
            if player == .appleMusic && isMusicRunning { return "Music" }
            if player == .spotify && isSpotifyRunning { return "Spotify" }
            if isMusicRunning { return "Music" }
            if isSpotifyRunning { return "Spotify" }
            return nil
        }()

        guard let targetApp else { return }
        _ = await AppleScriptRunner.execute("tell application \"\(targetApp)\" to \(command)")
    }

    private nonisolated static func queryAppleMusic() async -> DetectionResult? {
        let scriptSource = """
        tell application "Music"
            try
                set pState to player state
                if pState is playing or pState is paused then
                    set tName to name of current track
                    set tArtist to artist of current track
                    set tAlbum to album of current track
                    set tDuration to duration of current track
                    set tPos to player position
                    set tStateStr to (pState as string)
                    return tName & "|||" & tArtist & "|||" & tAlbum & "|||" & (tDuration as string) & "|||" & (tPos as string) & "|||" & tStateStr
                else
                    return "STOPPED"
                end if
            on error
                return "ERROR"
            end try
        end tell
        """

        guard let output = await AppleScriptRunner.execute(scriptSource), !output.isEmpty, output != "ERROR" else {
            return nil
        }
        if output == "STOPPED" {
            return DetectionResult(track: nil, state: .stopped, player: .appleMusic)
        }

        let parts = output.components(separatedBy: "|||")
        guard parts.count >= 6 else { return nil }

        let name = parts[0]
        let artist = parts[1]
        let album = parts[2].isEmpty ? nil : parts[2]
        let duration = Double(parts[3].replacingOccurrences(of: ",", with: ".")) ?? 0
        let position = Double(parts[4].replacingOccurrences(of: ",", with: ".")) ?? 0
        let stateStr = parts[5].lowercased()

        let state: PlaybackState = stateStr.contains("play") ? .playing(position: position) : .paused(position: position)
        let track = TrackMetadata(
            title: name,
            artist: artist,
            album: album,
            albumArtist: nil,
            duration: duration,
            player: .appleMusic,
            artworkData: nil,
            artworkURL: nil
        )

        return DetectionResult(track: track, state: state, player: .appleMusic)
    }

    private nonisolated static func querySpotify() async -> DetectionResult? {
        let scriptSource = """
        tell application "Spotify"
            try
                set pState to player state
                if pState is playing or pState is paused then
                    set tName to name of current track
                    set tArtist to artist of current track
                    set tAlbum to album of current track
                    set tDuration to (duration of current track) / 1000.0
                    set tPos to player position
                    set tStateStr to (pState as string)
                    set tArt to artwork url of current track
                    return tName & "|||" & tArtist & "|||" & tAlbum & "|||" & (tDuration as string) & "|||" & (tPos as string) & "|||" & tStateStr & "|||" & tArt
                else
                    return "STOPPED"
                end if
            on error
                return "ERROR"
            end try
        end tell
        """

        guard let output = await AppleScriptRunner.execute(scriptSource), !output.isEmpty, output != "ERROR" else {
            return nil
        }
        if output == "STOPPED" {
            return DetectionResult(track: nil, state: .stopped, player: .spotify)
        }

        let parts = output.components(separatedBy: "|||")
        guard parts.count >= 6 else { return nil }

        let name = parts[0]
        let artist = parts[1]
        let album = parts[2].isEmpty ? nil : parts[2]
        let duration = Double(parts[3].replacingOccurrences(of: ",", with: ".")) ?? 0
        let position = Double(parts[4].replacingOccurrences(of: ",", with: ".")) ?? 0
        let stateStr = parts[5].lowercased()
        let artworkURLStr = parts.count > 6 ? parts[6] : nil
        let artworkURL = artworkURLStr.flatMap { URL(string: $0) }

        let state: PlaybackState = stateStr.contains("play") ? .playing(position: position) : .paused(position: position)
        let track = TrackMetadata(
            title: name,
            artist: artist,
            album: album,
            albumArtist: nil,
            duration: duration,
            player: .spotify,
            artworkData: nil,
            artworkURL: artworkURL
        )

        return DetectionResult(track: track, state: state, player: .spotify)
    }
}
