import AppKit
import CoreGraphics
import Foundation
import os.log

enum InterruptedPlaybackSource: Equatable, Sendable {
    case none
    case appleMusic
    case spotify
    case mediaRemote
    case mediaKey
}

@MainActor
protocol PlaybackInterrupting: Sendable {
    func pauseIfPlaying() async -> InterruptedPlaybackSource
    func resumeIfNeeded(_ source: InterruptedPlaybackSource) async
}

@MainActor
struct NoOpPlaybackController: PlaybackInterrupting {
    func pauseIfPlaying() async -> InterruptedPlaybackSource { .none }
    func resumeIfNeeded(_ source: InterruptedPlaybackSource) async {}
}

@MainActor
final class SystemMediaPlaybackController: PlaybackInterrupting {
    nonisolated private static let logger = Logger(
        subsystem: Bundle.main.bundleIdentifier ?? "NewNet",
        category: "PlaybackInterrupt"
    )

    private nonisolated static let mediaRemotePlayCommand: UInt32 = 0
    private nonisolated static let mediaRemotePauseCommand: UInt32 = 1
    private nonisolated static let nxKeyTypePlay: Int = 16

    func pauseIfPlaying() async -> InterruptedPlaybackSource {
        await Task.detached(priority: .userInitiated) {
            await Self.pauseSystemPlaybackIfNeeded()
        }.value
    }

    func resumeIfNeeded(_ source: InterruptedPlaybackSource) async {
        guard source != .none else { return }
        await Task.detached(priority: .userInitiated) {
            await Self.resumeSystemPlayback(source: source)
        }.value
    }

    // MARK: - Pause / Resume Execution

    private nonisolated static func pauseSystemPlaybackIfNeeded() async -> InterruptedPlaybackSource {
        let wasNowPlaying = await queryMediaRemoteIsPlaying()

        if wasNowPlaying, sendMediaRemoteCommand(mediaRemotePauseCommand) {
            try? await Task.sleep(for: .milliseconds(70))
            let stillPlaying = await queryMediaRemoteIsPlaying()
            if !stillPlaying {
                logger.notice("Paused active playback via MediaRemote before dictation")
                return .mediaRemote
            }
        }

        if await isAppleMusicRunning(), pauseAppleMusicIfPlaying() {
            logger.notice("Paused Apple Music before dictation")
            return .appleMusic
        }

        if await isSpotifyRunning(), pauseSpotifyIfPlaying() {
            logger.notice("Paused Spotify before dictation")
            return .spotify
        }

        if wasNowPlaying {
            postMediaPlayPauseKey()
            logger.notice("Paused active playback via media key before dictation")
            return .mediaKey
        }

        return .none
    }

    private nonisolated static func resumeSystemPlayback(source: InterruptedPlaybackSource) async {
        switch source {
        case .none:
            return
        case .mediaRemote:
            if sendMediaRemoteCommand(mediaRemotePlayCommand) {
                try? await Task.sleep(for: .milliseconds(70))
                if await queryMediaRemoteIsPlaying() {
                    logger.notice("Resumed playback via MediaRemote after dictation")
                    return
                }
            }
            if await !(queryMediaRemoteIsPlaying()) {
                postMediaPlayPauseKey()
                logger.notice("Resumed playback via media key fallback after dictation")
            }
        case .appleMusic:
            if await isAppleMusicRunning() {
                resumeAppleMusicIfPaused()
                logger.notice("Resumed Apple Music after dictation")
            }
        case .spotify:
            if await isSpotifyRunning() {
                resumeSpotifyIfPaused()
                logger.notice("Resumed Spotify after dictation")
            }
        case .mediaKey:
            let currentlyPlaying = await queryMediaRemoteIsPlaying()
            if !currentlyPlaying {
                postMediaPlayPauseKey()
                logger.notice("Resumed playback via media key after dictation")
            }
        }
    }

    @MainActor
    private static func isAppleMusicRunning() -> Bool {
        !NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.Music").isEmpty
    }

    @MainActor
    private static func isSpotifyRunning() -> Bool {
        !NSRunningApplication.runningApplications(withBundleIdentifier: "com.spotify.client").isEmpty
    }

    // MARK: - MediaRemote Helpers

    private nonisolated static func mediaRemoteHandle() -> UnsafeMutableRawPointer? {
        dlopen("/System/Library/PrivateFrameworks/MediaRemote.framework/MediaRemote", RTLD_LAZY)
    }

    private nonisolated static func queryMediaRemoteIsPlaying() async -> Bool {
        guard let handle = mediaRemoteHandle(),
              let symbol = dlsym(handle, "MRMediaRemoteGetNowPlayingApplicationIsPlaying") else {
            return false
        }

        typealias GetIsPlayingFn = @convention(c) (DispatchQueue, @escaping @Sendable (Bool) -> Void) -> Void
        let fn = unsafeBitCast(symbol, to: GetIsPlayingFn.self)

        return await withCheckedContinuation { continuation in
            final class ResumeGuard: @unchecked Sendable {
                private let lock = NSLock()
                private var resumed = false
                func claim() -> Bool {
                    lock.lock()
                    defer { lock.unlock() }
                    guard !resumed else { return false }
                    resumed = true
                    return true
                }
            }

            let guardFlag = ResumeGuard()
            DispatchQueue.global(qos: .userInitiated).asyncAfter(deadline: .now() + 0.25) {
                if guardFlag.claim() {
                    continuation.resume(returning: false)
                }
            }
            fn(DispatchQueue.global(qos: .userInitiated)) { isPlaying in
                if guardFlag.claim() {
                    continuation.resume(returning: isPlaying)
                }
            }
        }
    }

    @discardableResult
    private nonisolated static func sendMediaRemoteCommand(_ command: UInt32) -> Bool {
        guard let handle = mediaRemoteHandle(),
              let symbol = dlsym(handle, "MRMediaRemoteSendCommand") else {
            return false
        }

        typealias SendCommandFn = @convention(c) (UInt32, CFDictionary?) -> Bool
        let fn = unsafeBitCast(symbol, to: SendCommandFn.self)
        return fn(command, nil)
    }

    // MARK: - Apple Music & Spotify AppleScript Fallbacks

    private nonisolated static func pauseAppleMusicIfPlaying() -> Bool {
        let script = """
        tell application "Music"
            try
                if player state is playing then
                    pause
                    return "PAUSED"
                end if
            end try
        end tell
        return ""
        """
        return executeAppleScript(script) == "PAUSED"
    }

    private nonisolated static func resumeAppleMusicIfPaused() {
        let script = """
        tell application "Music"
            try
                if player state is paused then
                    play
                end if
            end try
        end tell
        """
        _ = executeAppleScript(script)
    }

    private nonisolated static func pauseSpotifyIfPlaying() -> Bool {
        let script = """
        tell application "Spotify"
            try
                if player state is playing then
                    pause
                    return "PAUSED"
                end if
            end try
        end tell
        return ""
        """
        return executeAppleScript(script) == "PAUSED"
    }

    private nonisolated static func resumeSpotifyIfPaused() {
        let script = """
        tell application "Spotify"
            try
                if player state is paused then
                    play
                end if
            end try
        end tell
        """
        _ = executeAppleScript(script)
    }

    private nonisolated static func executeAppleScript(_ source: String) -> String? {
        guard let script = NSAppleScript(source: source) else { return nil }
        var error: NSDictionary?
        let descriptor = script.executeAndReturnError(&error)
        if error != nil {
            return nil
        }
        return descriptor.stringValue
    }

    // MARK: - Hardware Media Key Event

    private nonisolated static func postMediaPlayPauseKey() {
        func post(keyDown: Bool) {
            let flagsValue: UInt = keyDown ? 0xa00 : 0xb00
            let data1 = (nxKeyTypePlay << 16) | Int((keyDown ? 0xa : 0xb) << 8)
            let event = NSEvent.otherEvent(
                with: .systemDefined,
                location: .zero,
                modifierFlags: NSEvent.ModifierFlags(rawValue: flagsValue),
                timestamp: 0,
                windowNumber: 0,
                context: nil,
                subtype: 8,
                data1: data1,
                data2: -1
            )
            event?.cgEvent?.post(tap: .cghidEventTap)
        }

        post(keyDown: true)
        post(keyDown: false)
    }
}
