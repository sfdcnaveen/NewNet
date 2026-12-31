import CoreGraphics
import Foundation
import ImageIO

nonisolated struct ArtworkRGB: Equatable, Sendable {
    let red: Double
    let green: Double
    let blue: Double
}

nonisolated struct AlbumArtworkResult: Equatable, Sendable {
    let artworkURL: URL?
    let imageData: Data?
    let primaryColor: ArtworkRGB?
    let secondaryColor: ArtworkRGB?

    static let empty = AlbumArtworkResult(
        artworkURL: nil,
        imageData: nil,
        primaryColor: nil,
        secondaryColor: nil
    )
}

nonisolated struct ITunesSearchResponse: Decodable, Sendable {
    let resultCount: Int?
    let results: [ITunesTrackResult]?
}

nonisolated struct ITunesTrackResult: Decodable, Sendable {
    let trackName: String?
    let artistName: String?
    let collectionName: String?
    let artworkUrl100: String?
}

nonisolated enum AlbumArtworkMatcher {
    static func cacheKey(for track: TrackMetadata) -> String {
        let artist = track.artist.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let title = track.title.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let album = (track.album ?? "").trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return "\(artist)|\(title)|\(album)"
    }

    static func searchURL(for track: TrackMetadata) -> URL? {
        let term = [track.artist, track.title]
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
            .joined(separator: " ")
        guard !term.isEmpty else { return nil }

        var components = URLComponents(string: "https://itunes.apple.com/search")
        components?.queryItems = [
            URLQueryItem(name: "term", value: term),
            URLQueryItem(name: "entity", value: "song"),
            URLQueryItem(name: "limit", value: "5")
        ]
        return components?.url
    }

    static func upgradedArtworkURL(from rawURL: String) -> URL? {
        let upgraded = rawURL
            .replacingOccurrences(of: "/100x100bb.", with: "/600x600bb.")
            .replacingOccurrences(of: "/100x100bb-", with: "/600x600bb-")
            .replacingOccurrences(of: "/100x100.", with: "/600x600.")
        guard let url = URL(string: upgraded),
              let scheme = url.scheme?.lowercased(),
              scheme == "https",
              let host = url.host, !host.isEmpty else {
            return nil
        }
        return url
    }

    static func selectBestMatch(
        from results: [ITunesTrackResult],
        for track: TrackMetadata
    ) -> ITunesTrackResult? {
        let targetTitle = normalize(track.title)
        let targetArtist = normalize(track.artist)
        let targetAlbum = normalize(track.album ?? "")

        var bestItem: ITunesTrackResult?
        var bestScore = 0

        for item in results {
            guard let artStr = item.artworkUrl100, !artStr.isEmpty else { continue }
            let itemTitle = normalize(item.trackName ?? "")
            let itemArtist = normalize(item.artistName ?? "")
            let itemAlbum = normalize(item.collectionName ?? "")

            var score = 0
            if !targetTitle.isEmpty {
                if itemTitle == targetTitle {
                    score += 5
                } else if itemTitle.contains(targetTitle) || targetTitle.contains(itemTitle) {
                    score += 3
                }
            }
            if !targetArtist.isEmpty {
                if itemArtist == targetArtist {
                    score += 5
                } else if itemArtist.contains(targetArtist) || targetArtist.contains(itemArtist) {
                    score += 3
                }
            }
            if !targetAlbum.isEmpty && !itemAlbum.isEmpty {
                if itemAlbum == targetAlbum {
                    score += 3
                } else if itemAlbum.contains(targetAlbum) || targetAlbum.contains(itemAlbum) {
                    score += 1
                }
            }

            if score > bestScore {
                bestScore = score
                bestItem = item
            }
        }

        // Require at least a reasonable title or artist match to avoid wrong album covers.
        return bestScore >= 5 ? bestItem : nil
    }

    /// Samples the image on a 16×16 grid to extract two ambient glow colors quickly off the main thread.
    static func extractDominantColors(from imageData: Data) -> (primary: ArtworkRGB, secondary: ArtworkRGB)? {
        guard let source = CGImageSourceCreateWithData(imageData as CFData, nil),
              let cgImage = CGImageSourceCreateImageAtIndex(source, 0, nil) else {
            return nil
        }

        let side = 16
        let bytesPerPixel = 4
        let bytesPerRow = side * bytesPerPixel
        var pixels = [UInt8](repeating: 0, count: side * side * bytesPerPixel)

        guard let colorSpace = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(
                data: &pixels,
                width: side,
                height: side,
                bitsPerComponent: 8,
                bytesPerRow: bytesPerRow,
                space: colorSpace,
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
              ) else {
            return nil
        }

        context.interpolationQuality = .low
        context.draw(cgImage, in: CGRect(x: 0, y: 0, width: side, height: side))

        // Bucket colors by 12 hue slices (weighted by saturation so colorful highlights beat grey backgrounds).
        struct Bucket {
            var weight: Double = 0
            var r: Double = 0
            var g: Double = 0
            var b: Double = 0
        }
        var hueBuckets = Array(repeating: Bucket(), count: 12)
        var fallbackR = 0.0
        var fallbackG = 0.0
        var fallbackB = 0.0
        var fallbackWeight = 0.0

        for idx in stride(from: 0, to: pixels.count, by: bytesPerPixel) {
            let a = Double(pixels[idx + 3]) / 255.0
            guard a > 0.5 else { continue }
            let r = Double(pixels[idx]) / 255.0
            let g = Double(pixels[idx + 1]) / 255.0
            let b = Double(pixels[idx + 2]) / 255.0

            let maxC = max(r, max(g, b))
            let minC = min(r, min(g, b))
            let delta = maxC - minC
            let brightness = maxC
            let saturation = maxC > 0 ? delta / maxC : 0

            // General fallback average (excluding pure black/white extremes)
            if brightness > 0.08 && brightness < 0.96 {
                fallbackR += r
                fallbackG += g
                fallbackB += b
                fallbackWeight += 1.0
            }

            // Prefer reasonably bright, saturated pixels for vibrant glow buckets
            guard saturation > 0.14, brightness > 0.12, brightness < 0.95 else { continue }

            var hue = 0.0
            if delta > 0 {
                if maxC == r {
                    hue = ((g - b) / delta).truncatingRemainder(dividingBy: 6)
                } else if maxC == g {
                    hue = ((b - r) / delta) + 2
                } else {
                    hue = ((r - g) / delta) + 4
                }
                if hue < 0 { hue += 6 }
            }
            let bucketIndex = min(Int((hue / 6.0) * 12.0), 11)
            let w = saturation * (0.4 + brightness * 0.6)
            hueBuckets[bucketIndex].weight += w
            hueBuckets[bucketIndex].r += r * w
            hueBuckets[bucketIndex].g += g * w
            hueBuckets[bucketIndex].b += b * w
        }

        let ranked = hueBuckets.filter { $0.weight > 0 }.sorted { $0.weight > $1.weight }
        if let first = ranked.first {
            let p = ArtworkRGB(red: first.r / first.weight, green: first.g / first.weight, blue: first.b / first.weight)
            let s: ArtworkRGB
            if ranked.count > 1 {
                let second = ranked[1]
                s = ArtworkRGB(red: second.r / second.weight, green: second.g / second.weight, blue: second.b / second.weight)
            } else {
                s = ArtworkRGB(red: min(p.red * 0.8 + 0.05, 1), green: min(p.green * 0.8 + 0.05, 1), blue: min(p.blue * 0.8 + 0.05, 1))
            }
            return (p, s)
        }

        if fallbackWeight > 0 {
            let avg = ArtworkRGB(red: fallbackR / fallbackWeight, green: fallbackG / fallbackWeight, blue: fallbackB / fallbackWeight)
            let muted = ArtworkRGB(red: max(avg.red * 0.72, 0.08), green: max(avg.green * 0.72, 0.08), blue: max(avg.blue * 0.72, 0.08))
            return (avg, muted)
        }

        return nil
    }

    private static func normalize(_ text: String) -> String {
        text.trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
            .components(separatedBy: CharacterSet.alphanumerics.inverted)
            .filter { !$0.isEmpty }
            .joined(separator: " ")
    }
}

nonisolated protocol AlbumArtworkServiceProtocol: Sendable {
    func resolveArtwork(for track: TrackMetadata) async -> AlbumArtworkResult
}

actor AlbumArtworkService: AlbumArtworkServiceProtocol {
    static let shared = AlbumArtworkService()

    private let session: URLSession
    private let maxCacheEntries: Int
    private var cache: [String: AlbumArtworkResult] = [:]
    private var inFlightTasks: [String: Task<AlbumArtworkResult, Never>] = [:]
    private var insertionOrder: [String] = []

    init(session: URLSession? = nil, maxCacheEntries: Int = 50) {
        if let session {
            self.session = session
        } else {
            let config = URLSessionConfiguration.ephemeral
            config.timeoutIntervalForRequest = 6.0
            config.timeoutIntervalForResource = 8.0
            self.session = URLSession(configuration: config)
        }
        self.maxCacheEntries = maxCacheEntries
    }

    func resolveArtwork(for track: TrackMetadata) async -> AlbumArtworkResult {
        let key = AlbumArtworkMatcher.cacheKey(for: track)
        if let cached = cache[key] {
            return cached
        }

        if let existingTask = inFlightTasks[key] {
            return await existingTask.value
        }

        let task = Task<AlbumArtworkResult, Never> {
            var resolvedURL: URL? = validatedHTTPSURL(track.artworkURL)
            if resolvedURL == nil {
                resolvedURL = await fetchITunesArtworkURL(for: track)
            }

            if Task.isCancelled {
                return AlbumArtworkResult(artworkURL: nil, imageData: nil, primaryColor: nil, secondaryColor: nil)
            }

            var imageData: Data?
            var colors: (primary: ArtworkRGB, secondary: ArtworkRGB)?

            if let resolvedURL {
                do {
                    let (data, response) = try await session.data(from: resolvedURL)
                    if let http = response as? HTTPURLResponse,
                       (200...299).contains(http.statusCode),
                       !data.isEmpty,
                       data.count <= 8_000_000 {
                        imageData = data
                        colors = AlbumArtworkMatcher.extractDominantColors(from: data)
                    }
                } catch is CancellationError {
                    return AlbumArtworkResult(artworkURL: nil, imageData: nil, primaryColor: nil, secondaryColor: nil)
                } catch let urlError as URLError where urlError.code == .cancelled {
                    return AlbumArtworkResult(artworkURL: nil, imageData: nil, primaryColor: nil, secondaryColor: nil)
                } catch {
                    // Leave imageData nil on network failure.
                }
            }

            let result = AlbumArtworkResult(
                artworkURL: resolvedURL,
                imageData: imageData,
                primaryColor: colors?.primary,
                secondaryColor: colors?.secondary
            )

            if !Task.isCancelled, (imageData != nil || resolvedURL == nil) {
                storeInCache(result, for: key)
            }
            return result
        }

        inFlightTasks[key] = task
        let result = await task.value
        inFlightTasks.removeValue(forKey: key)
        return result
    }

    private func fetchITunesArtworkURL(for track: TrackMetadata) async -> URL? {
        guard let url = AlbumArtworkMatcher.searchURL(for: track) else { return nil }
        guard let (data, response) = try? await session.data(from: url),
              let http = response as? HTTPURLResponse,
              (200...299).contains(http.statusCode) else {
            return nil
        }

        guard let decoded = try? HTTPClient.sharedDecoder.decode(ITunesSearchResponse.self, from: data),
              let results = decoded.results,
              let best = AlbumArtworkMatcher.selectBestMatch(from: results, for: track),
              let artStr = best.artworkUrl100 else {
            return nil
        }

        return AlbumArtworkMatcher.upgradedArtworkURL(from: artStr)
    }

    private func validatedHTTPSURL(_ url: URL?) -> URL? {
        guard let url,
              let scheme = url.scheme?.lowercased(),
              scheme == "https",
              let host = url.host, !host.isEmpty else {
            return nil
        }
        return url
    }

    private func storeInCache(_ result: AlbumArtworkResult, for key: String) {
        if cache[key] == nil {
            insertionOrder.append(key)
        }
        cache[key] = result
        while insertionOrder.count > maxCacheEntries {
            let evicted = insertionOrder.removeFirst()
            cache.removeValue(forKey: evicted)
        }
    }
}
