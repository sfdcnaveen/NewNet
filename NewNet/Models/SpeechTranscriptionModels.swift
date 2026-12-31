import Foundation

enum RuntimeEnvironment {
    nonisolated static var isRunningTests: Bool {
        ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil
            || NSClassFromString("XCTestCase") != nil
    }
}

nonisolated struct SpeechModelAssetSpec: Equatable, Sendable {
    let fileName: String
    let downloadURL: URL
    let compressedSizeBytes: Int64
    let uncompressedSizeBytes: Int64
    let compressedSHA256: String
    let uncompressedSHA256: String
}

nonisolated struct SpeechModelSpec: Equatable, Sendable {
    let id: String
    let displayName: String
    let subtitle: String
    let repository: String
    let languageCode: String
    let languageDisplayName: String
    let approximateSizeBytes: Int64
    let modelFileName: String
    let vadFileName: String
    let paragrapherFileName: String
    let assets: [SpeechModelAssetSpec]

    static let tinyASREnglish = SpeechModelSpec(
        id: "en-es-it-pt",
        displayName: "TinyASR (English)",
        subtitle: "On-device English speech-to-text",
        repository: "dkaraush/tinyasr",
        languageCode: "en",
        languageDisplayName: "English only",
        approximateSizeBytes: 34_853_550,
        modelFileName: "en-es-it-pt.tzf",
        vadFileName: "silero_vad.onnx",
        paragrapherFileName: "tinypar.tpar",
        assets: [
            SpeechModelAssetSpec(
                fileName: "en-es-it-pt.tzf",
                downloadURL: URL(string: "https://raw.githubusercontent.com/dkaraush/tinyasr/c2e03f26442ab2e4b9e14c3919a85eede2f86d84/models/en-es-it-pt.tzf.gz")!,
                compressedSizeBytes: 32_201_841,
                uncompressedSizeBytes: 36_923_569,
                compressedSHA256: "7f2dcfcf16abd076769291aff538afa48ae08697c1ec69b90c7b9896f28b2e20",
                uncompressedSHA256: "93d31b5893148bc52012611ad0075fd84d1b51eee5b32bac8fca39fa1c8afdf3"
            ),
            SpeechModelAssetSpec(
                fileName: "silero_vad.onnx",
                downloadURL: URL(string: "https://raw.githubusercontent.com/dkaraush/tinyasr/c2e03f26442ab2e4b9e14c3919a85eede2f86d84/models/silero_vad.onnx.gz")!,
                compressedSizeBytes: 1_936_861,
                uncompressedSizeBytes: 2_204_103,
                compressedSHA256: "4f4fd094f7d05a852d037c5c190c91fd2c0b87047f4f788da63ad7322e7fbc13",
                uncompressedSHA256: "f6f4407b41e05e277e7f5cfd9b9ae957b1dfe763c6076a934734c0b448e09b31"
            ),
            SpeechModelAssetSpec(
                fileName: "tinypar.tpar",
                downloadURL: URL(string: "https://raw.githubusercontent.com/dkaraush/tinyasr/c2e03f26442ab2e4b9e14c3919a85eede2f86d84/models/tinypar.tpar.gz")!,
                compressedSizeBytes: 714_848,
                uncompressedSizeBytes: 809_036,
                compressedSHA256: "e8b35212b43fd673de7fd86ced813fe44a2b126132a52b1c394d227e04917f4c",
                uncompressedSHA256: "0a1d94dd4580a67ba3a38946ff66681e2640bf02e411604410a12b6103896ac9"
            )
        ]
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

nonisolated struct TinyASRWord: Decodable, Equatable, Sendable {
    let text: String
    let start: Double
    let end: Double
    let join: Bool?
}

enum TinyASRTranscriptFormatter {
    nonisolated static func append(words: [TinyASRWord], to output: inout String) {
        for word in words {
            if word.text == "\n" || word.text == "\n\n" {
                while output.hasSuffix(" ") {
                    output.removeLast()
                }
                if !output.isEmpty {
                    output.append(word.text)
                }
                continue
            }

            if !output.isEmpty,
               !output.hasSuffix(" "),
               !output.hasSuffix("\n"),
               word.join != true {
                output.append(" ")
            }
            output.append(word.text)
        }
    }

    nonisolated static func format(chunks: [[TinyASRWord]]) -> String {
        var output = ""
        for chunk in chunks {
            append(words: chunk, to: &output)
        }
        return output.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
