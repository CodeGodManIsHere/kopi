import Foundation

/// Sources that time each word. Every failure just means "not here".
struct WordSources: Sendable {
    private struct Cached: Codable {
        var source: LyricSource
        var text: String
    }

    private struct MissRecord: Codable {
        var timestamp: Double
    }

    private static let missTTL: TimeInterval = 7 * 86_400

    struct Answer {
        var timed: (lines: [LyricLine], source: LyricSource)?
        /// NetEase's line-timed text, for when nothing better exists.
        var netEaseLines: String?
        /// True when the result came from a cached negative lookup (skip redundant network calls).
        var cachedMiss = false
    }

    /// Checks cached word timing, then AMLL (Spotify ID, NetEase ID, and title/artist index),
    /// NetEase YRC, and Karalyr. Caches both hits and misses cleanly.
    func answer(for track: Track) async -> Answer {
        let file = DiskCache.file("words", track)
        if let cached: Cached = DiskCache.read(file) {
            let lines = parse(cached.text, cached.source)
            if !lines.isEmpty { return Answer(timed: (lines, cached.source)) }
        }
        let missFile = DiskCache.file("words-miss", track)
        if let miss: MissRecord = DiskCache.read(missFile),
           Date().timeIntervalSince1970 - miss.timestamp < Self.missTTL {
            let cachedLines: Cached? = DiskCache.read(DiskCache.file("netease-lines", track))
            return Answer(netEaseLines: cachedLines?.text, cachedMiss: true)
        }

        var found: Cached?
        if let id = track.spotifyID, let text = await database("spotify-lyrics", id) {
            found = Cached(source: .database, text: text)
        }
        if found == nil, let indexFile = await AMLLIndex.shared.match(for: track),
           let text = await rawDatabase(indexFile) {
            found = Cached(source: .database, text: text)
        }
        var lineText: String?
        if found == nil {
            (found, lineText) = await netEase(track)
        }
        if found == nil, let rawJSON = await karalyr(track) {
            found = Cached(source: .karalyr, text: rawJSON)
        }

        if let lineText, !lineText.isEmpty {
            DiskCache.write(Cached(source: .netEaseLines, text: lineText),
                            to: DiskCache.file("netease-lines", track))
        }
        guard let found else {
            DiskCache.write(MissRecord(timestamp: Date().timeIntervalSince1970), to: missFile)
            return Answer(netEaseLines: lineText)
        }
        let lines = parse(found.text, found.source)
        guard !lines.isEmpty else {
            DiskCache.write(MissRecord(timestamp: Date().timeIntervalSince1970), to: missFile)
            return Answer(netEaseLines: lineText)
        }
        try? FileManager.default.removeItem(at: missFile)
        DiskCache.write(found, to: file)
        return Answer(timed: (lines, found.source))
    }

    private func parse(_ text: String, _ source: LyricSource) -> [LyricLine] {
        switch source {
        case .netEase: YRCParser.parse(text)
        case .karalyr: KaralyrParser.parse(Data(text.utf8))
        default: TTMLParser.parse(Data(text.utf8))
        }
    }

    private func database(_ folder: String, _ id: String) async -> String? {
        let url = "https://raw.githubusercontent.com/amll-dev/amll-ttml-db/refs/heads/main/\(folder)/\(id).ttml"
        guard let data = try? await HTTP.data(url, timeout: 6) else { return nil }
        return String(data: data, encoding: .utf8)
    }

    private func rawDatabase(_ fileName: String) async -> String? {
        guard !fileName.contains("/"), !fileName.contains("..") else { return nil }
        let url = "https://raw.githubusercontent.com/amll-dev/amll-ttml-db/main/raw-lyrics/\(fileName)"
        guard let data = try? await HTTP.data(url, timeout: 6) else { return nil }
        return String(data: data, encoding: .utf8)
    }

    /// Karalyr open keyless API (`www.karalyr.com/api/get`). Only accepts tracks with word timing
    /// and a duration within ±3 s.
    private func karalyr(_ track: Track) async -> String? {
        guard !track.title.isEmpty, !track.artist.isEmpty else { return nil }
        let query = [
            "artist_name": track.artist,
            "track_name": track.title,
            "duration": String(Int(exactly: track.duration.rounded()) ?? 0),
        ]
        guard let data = try? await HTTP.data("https://www.karalyr.com/api/get", query, timeout: 6),
              let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let meta = root["karalyr"] as? [String: Any],
              (meta["has_word_timing"] as? Bool) == true else { return nil }
        if let duration = root["duration"] as? Double, abs(duration - track.duration) > 3 { return nil }
        guard !KaralyrParser.parse(data).isEmpty else { return nil }
        return String(data: data, encoding: .utf8)
    }

    /// Unofficial, anonymous endpoints. If NetEase refuses, nothing else is tried to get around it.
    private func netEase(_ track: Track) async -> (Cached?, String?) {
        struct Search: Decodable {
            struct Result: Decodable { var songs: [NetEaseSong]? }
            var result: Result?
        }
        struct Lyric: Decodable {
            struct Body: Decodable { var lyric: String? }
            var yrc: Body?
            var lrc: Body?
        }
        let referer = ["Referer": "https://music.163.com/"]
        let search: Search? = try? await HTTP.get(
            "https://music.163.com/api/search/get",
            ["s": "\(track.title) \(track.artist)", "type": "1", "limit": "10"],
            headers: referer, timeout: 6)
        let matches = (search?.result?.songs ?? []).filter { $0.matches(track) }
            .sorted { abs($0.seconds - track.duration) < abs($1.seconds - track.duration) }

        var lineText: String?
        for song in matches.prefix(3) {
            if let text = await database("ncm-lyrics", String(song.id)) {
                return (Cached(source: .database, text: text), nil)
            }
            let lyric: Lyric? = try? await HTTP.get(
                "https://music.163.com/api/song/lyric/v1",
                ["id": String(song.id), "lv": "0", "yv": "0"], headers: referer, timeout: 6)
            if let text = lyric?.yrc?.lyric, !text.isEmpty { return (Cached(source: .netEase, text: text), nil) }
            if lineText == nil, let text = lyric?.lrc?.lyric, !text.isEmpty { lineText = text }
        }
        return (nil, lineText)
    }
}

/// Caches AMLL's `raw-lyrics-index.jsonl` (~1.7 MB, refreshed weekly) and indexes entries by
/// simplified title so Sonora/YouTube/local songs without Spotify/NetEase IDs still match AMLL.
public actor AMLLIndex {
    public static let shared = AMLLIndex()
    public struct Entry: Equatable, Sendable {
        public var title: String
        public var artists: [String]
        public var file: String
    }

    private static let indexURL = "https://raw.githubusercontent.com/amll-dev/amll-ttml-db/main/metadata/raw-lyrics-index.jsonl"
    private static let maxAge: TimeInterval = 7 * 86_400
    private var table: [String: [Entry]]?

    public func match(for track: Track) async -> String? {
        guard !track.title.isEmpty, !track.artist.isEmpty else { return nil }
        let index = await loadIndex()
        let key = NetEaseSong.simplify(track.title)
        guard !key.isEmpty, let candidates = index[key] else { return nil }
        let wantedArtist = NetEaseSong.simplify(track.artist)
        guard !wantedArtist.isEmpty else { return nil }
        return candidates.first { entry in
            entry.artists.contains { other in
                let simple = NetEaseSong.simplify(other)
                return !simple.isEmpty && (wantedArtist.contains(simple) || simple.contains(wantedArtist))
            }
        }?.file
    }

    private func loadIndex() async -> [String: [Entry]] {
        if let table { return table }
        let file = DiskCache.rawFile("amll-index.jsonl")
        var data: Data?
        if DiskCache.isFresh(file, maxAge: Self.maxAge) {
            data = try? Data(contentsOf: file)
        }
        if data == nil {
            if let fresh = try? await HTTP.data(Self.indexURL, timeout: 10) {
                try? FileManager.default.createDirectory(at: DiskCache.directory, withIntermediateDirectories: true)
                try? fresh.write(to: file, options: .atomic)
                data = fresh
            } else {
                data = try? Data(contentsOf: file)
            }
        }
        let parsed = data.map(Self.parseIndex) ?? [:]
        table = parsed
        return parsed
    }

    public static func parseIndex(_ data: Data) -> [String: [Entry]] {
        guard let text = String(data: data, encoding: .utf8) else { return [:] }
        var map: [String: [Entry]] = [:]
        for line in text.split(whereSeparator: \.isNewline) {
            guard let rowData = line.data(using: .utf8),
                  let obj = try? JSONSerialization.jsonObject(with: rowData) as? [String: Any],
                  let file = obj["rawLyricFile"] as? String, !file.isEmpty,
                  let metadata = obj["metadata"] as? [[Any]] else { continue }
            var title = ""
            var artists: [String] = []
            for pair in metadata where pair.count >= 2 {
                guard let key = pair[0] as? String, let values = pair[1] as? [String] else { continue }
                if key == "musicName", let first = values.first { title = first }
                else if key == "artists" { artists = values }
            }
            let simpleTitle = NetEaseSong.simplify(title)
            guard !simpleTitle.isEmpty, !artists.isEmpty else { continue }
            map[simpleTitle, default: []].append(Entry(title: title, artists: artists, file: file))
        }
        return map
    }
}

/// Parses Karalyr JSON responses (`karalyr.payload.lines`), grouping character-level Latin tokens
/// into whole words while keeping CJK characters separate.
public enum KaralyrParser {
    public static func parse(_ data: Data) -> [LyricLine] {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let meta = root["karalyr"] as? [String: Any],
              let payload = meta["payload"] as? [String: Any],
              let rawLines = payload["lines"] as? [[String: Any]] else { return [] }

        var result: [LyricLine] = []
        for rawLine in rawLines {
            guard let startMs = (rawLine["start_ms"] as? NSNumber)?.doubleValue, startMs.isFinite else { continue }
            let rawTokens = rawLine["words"] as? [[String: Any]] ?? []
            var words: [Word] = []
            for token in rawTokens {
                guard let rawText = token["text"] as? String,
                      let sMs = (token["start_ms"] as? NSNumber)?.doubleValue,
                      let eMs = (token["end_ms"] as? NSNumber)?.doubleValue,
                      sMs.isFinite, eMs.isFinite, eMs >= sMs else { continue }
                let cleaned = rawText.replacingOccurrences(of: "\r", with: "").replacingOccurrences(of: "\n", with: "")
                guard !cleaned.isEmpty else { continue }
                let startsWithSpace = cleaned.first?.isWhitespace == true
                let trimmed = cleaned.trimmingCharacters(in: .whitespaces)
                guard !trimmed.isEmpty else { continue }
                let start = sMs / 1000
                let end = max(start, eMs / 1000)
                let isWide = trimmed.unicodeScalars.contains { scalar in
                    (0x3000...0x9FFF).contains(scalar.value) || (0xAC00...0xD7AF).contains(scalar.value)
                }
                if isWide || startsWithSpace || words.isEmpty {
                    let prevWide = words.last?.text.unicodeScalars.contains { scalar in
                        (0x3000...0x9FFF).contains(scalar.value) || (0xAC00...0xD7AF).contains(scalar.value)
                    } == true
                    words.append(Word(
                        text: trimmed,
                        start: start,
                        end: end,
                        effect: Effect.tag(for: trimmed),
                        spaceBefore: !words.isEmpty && !(isWide && prevWide)
                    ))
                } else {
                    words[words.count - 1].text += trimmed
                    words[words.count - 1].end = max(words[words.count - 1].end, end)
                    words[words.count - 1].effect = Effect.tag(for: words[words.count - 1].text)
                }
            }
            guard !words.isEmpty else { continue }
            let joined = words.enumerated().map { idx, w in
                (idx > 0 && w.spaceBefore ? " " : "") + w.text
            }.joined()
            result.append(LyricLine(start: startMs / 1000, text: joined, words: words))
        }
        return result.sorted { $0.start < $1.start }
    }
}

public struct NetEaseSong: Decodable, Sendable {
    public struct Artist: Decodable, Sendable {
        public var name: String
        public init(name: String) { self.name = name }
    }
    public var id: Int
    public var name: String
    public var artists: [Artist]
    /// Milliseconds.
    public var duration: Double
    var seconds: Double { duration / 1000 }

    public init(id: Int, name: String, artists: [Artist], duration: Double) {
        self.id = id
        self.name = name
        self.artists = artists
        self.duration = duration
    }

    /// Same title, a shared artist and nearly the same length, so wrong lyrics are unlikely.
    public func matches(_ track: Track) -> Bool {
        let wanted = Self.simplify(track.artist)
        return abs(seconds - track.duration) <= 3
            && Self.simplify(name) == Self.simplify(track.title)
            && artists.contains { artist in
                let other = Self.simplify(artist.name)
                return !wanted.isEmpty && !other.isEmpty && (wanted.contains(other) || other.contains(wanted))
            }
    }

    /// Drops bracketed notes, "- Remastered" style suffixes, accents and punctuation.
    static func simplify(_ text: String) -> String {
        let base = String(text.prefix(300))
            .replacingOccurrences(of: "[\\(\\[（【].*?[\\)\\]）】]", with: "", options: .regularExpression)
            .replacingOccurrences(of: " - .*$", with: "", options: .regularExpression)
            .folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: nil)
        return String(base.filter { $0.isLetter || $0.isNumber })
    }
}
