import Foundation

enum RuntimeEnvironment {
    nonisolated static var isRunningTests: Bool {
        ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil
            || NSClassFromString("XCTestCase") != nil
    }
}

nonisolated struct SpeechModelSpec: Equatable, Sendable {
    let id: String
    let displayName: String
    let subtitle: String
    let repository: String
    let languageCode: String
    let languageDisplayName: String
    let approximateSizeBytes: Int64

    static let whisperLargeV3Turbo = SpeechModelSpec(
        id: "openai_whisper-large-v3-v20240930_turbo_632MB",
        displayName: "Whisper Large v3 Turbo",
        subtitle: "On-device English speech-to-text",
        repository: "argmaxinc/whisperkit-coreml",
        languageCode: "en",
        languageDisplayName: "English only",
        approximateSizeBytes: 632_000_000
    )

    var formattedApproximateSize: String {
        ByteCountFormatter.string(fromByteCount: approximateSizeBytes, countStyle: .file)
    }
}

enum SpeechModelState: Equatable, Sendable {
    case notDownloaded
    case downloading(progress: Double)
    case preparing
    case ready(sizeOnDiskBytes: Int64)
    case failed(message: String)

    var isReady: Bool {
        if case .ready = self { return true }
        return false
    }

    var isDownloading: Bool {
        if case .downloading = self { return true }
        return false
    }

    var isBusy: Bool {
        switch self {
        case .downloading, .preparing:
            return true
        default:
            return false
        }
    }
}

enum SpeechModelRuntimeState: Equatable, Sendable {
    case unloaded
    case loading
    case loaded
    case failed(String)

    var isLoading: Bool {
        if case .loading = self { return true }
        return false
    }

    var isLoaded: Bool {
        if case .loaded = self { return true }
        return false
    }
}

enum SpeechTranscriptionPhase: Equatable, Sendable {
    case idle
    case recording
    case transcribing
    case completed(String)
    case error(String)

    var isRecording: Bool {
        if case .recording = self { return true }
        return false
    }

    var isTranscribing: Bool {
        if case .transcribing = self { return true }
        return false
    }
}

struct TranscriptionShortcut: Codable, Equatable, Hashable, Sendable {
    enum Kind: String, Codable, Sendable {
        case functionKey
        case keyCombination
    }

    let kind: Kind
    let keyCode: UInt16
    let modifiersRawValue: UInt64
    let displayName: String

    nonisolated static let functionKeyCode: UInt16 = 63
    nonisolated static let globeKeyCode: UInt16 = 179

    nonisolated static let functionKey = TranscriptionShortcut(
        kind: .functionKey,
        keyCode: functionKeyCode,
        modifiersRawValue: 0,
        displayName: "Fn (🌐)"
    )

    nonisolated var isFunctionKey: Bool {
        kind == .functionKey
    }

    nonisolated func conflicts(with other: TranscriptionShortcut) -> Bool {
        if isFunctionKey && other.isFunctionKey {
            return true
        }
        return kind == other.kind && keyCode == other.keyCode && modifiersRawValue == other.modifiersRawValue
    }
}

enum TranscriptOutputCleaner {
    nonisolated private static let artifactPatterns: [String] = [
        #"\[BLANK_AUDIO\]"#,
        #"\[SILENCE\]"#,
        #"\[NO_AUDIO\]"#,
        #"\[MUSIC\]"#,
        #"\[APPLAUSE\]"#,
        #"\(silence\)"#,
        #"\(blank audio\)"#,
        #"<\|[^|>]+\|>"#
    ]

    nonisolated static func clean(_ raw: String) -> String {
        var text = raw

        for pattern in artifactPatterns {
            if let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) {
                let range = NSRange(location: 0, length: (text as NSString).length)
                text = regex.stringByReplacingMatches(in: text, range: range, withTemplate: "")
            }
        }

        let lines = text
            .components(separatedBy: .newlines)
            .map { line in
                line
                    .components(separatedBy: .whitespaces)
                    .filter { !$0.isEmpty }
                    .joined(separator: " ")
            }
            .filter { !$0.isEmpty }

        return lines.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
