import Foundation

public enum LyricsResult: Equatable, Sendable {
    case synced([LyricLine], LyricSource)
    case untimed
    case instrumental
    case notFound
}

/// Thread-safe in-memory cache of the most recent resolved lyrics for instant replay/skip.
private final class MemoryLyricsCache: @unchecked Sendable {
    static let shared = MemoryLyricsCache()
    private let lock = NSLock()
    private var entries: [String: LyricsResult] = [:]
    private var order: [String] = []
    private let limit = 64

    static func key(for track: Track, useTapped: Bool) -> String {
        "\(track.artist)|\(track.title)|\(Int(exactly: track.duration.rounded()) ?? 0)|\(useTapped)".lowercased()
    }

    func get(_ key: String) -> LyricsResult? {
        lock.withLock { entries[key] }
    }

    func set(_ value: LyricsResult, for key: String) {
        lock.withLock {
            entries[key] = value
            order.removeAll { $0 == key }
            order.append(key)
            while order.count > limit {
                let oldest = order.removeFirst()
                entries.removeValue(forKey: oldest)
            }
        }
    }

    func remove(for track: Track) {
        let k0 = Self.key(for: track, useTapped: false)
        let k1 = Self.key(for: track, useTapped: true)
        lock.withLock {
            entries.removeValue(forKey: k0)
            entries.removeValue(forKey: k1)
            order.removeAll { $0 == k0 || $0 == k1 }
        }
    }
}

/// Finds lyrics, word-timed where possible, and caches all answers (including fallbacks and misses).
public struct LyricsStore: Sendable {
    struct Record: Codable {
        var duration: Double?
        var instrumental: Bool?
        var plainLyrics: String?
        var syncedLyrics: String?
    }

    private struct CachedText: Codable {
        var source: LyricSource
        var text: String
    }

    private struct MissRecord: Codable {
        var timestamp: Double
    }

    private static let missTTL: TimeInterval = 7 * 86_400

    public init() {}

    /// Removes saved lyrics so the next lookup asks the sources again.
    public func forget(_ track: Track) {
        MemoryLyricsCache.shared.remove(for: track)
        for kind in ["words", "words-miss", "lyrics", "lyrics-miss", "netease-lines", "sonora-lyrics"] {
            try? FileManager.default.removeItem(at: DiskCache.file(kind, track))
        }
    }

    /// Throws only when no source has the song and LRCLIB could not be reached.
    /// `early` receives LRCLIB's line timing if it arrives while word sources are still being asked.
    /// `sonoraFallback` optionally reads Sonora's built-in synced lyrics as LRC text.
    public func lyrics(for track: Track, useTapped: Bool = false,
                       sonoraFallback: (@Sendable () async -> String?)? = nil,
                       early: (@MainActor @Sendable ([LyricLine], LyricSource) -> Void)? = nil) async throws -> LyricsResult {
        if useTapped, let own = TimingStore().lines(for: track) { return .synced(own, .tapped) }

        let memKey = MemoryLyricsCache.key(for: track, useTapped: useTapped)
        if let hit = MemoryLyricsCache.shared.get(memKey) { return hit }

        let wordsAnswered = Flag()
        async let fallback = attempt {
            let answer = try await fromLRCLIB(track)
            if let early, case .synced(let lines, let source) = answer, !wordsAnswered.isSet {
                await early(lines, source)
            }
            return answer
        }
        let words = await WordSources().answer(for: track)
        wordsAnswered.set()
        if let found = words.timed {
            let result = LyricsResult.synced(found.lines, found.source)
            MemoryLyricsCache.shared.set(result, for: memKey)
            return result
        }

        var lrclib = LyricsResult.notFound
        var failure: Error?
        switch await fallback {
        case .success(let answer): lrclib = answer
        case .failure(let error): failure = error
        }
        if case .synced = lrclib {
            MemoryLyricsCache.shared.set(lrclib, for: memKey)
            return lrclib
        }

        // Sonora's own cached/loaded synced lyrics (zero extra HTTP call).
        if let sonoraResult = await fromSonora(track, provider: sonoraFallback) {
            MemoryLyricsCache.shared.set(sonoraResult, for: memKey)
            return sonoraResult
        }

        // NetEase's line timing (now cached on disk as well).
        if let text = words.netEaseLines ?? readCachedLines("netease-lines", track) {
            let lines = LRCParser.parse(Self.withoutCredits(text), trackDuration: track.duration)
            if lines.contains(where: { !$0.words.isEmpty }) {
                DiskCache.write(CachedText(source: .netEaseLines, text: text),
                                to: DiskCache.file("netease-lines", track))
                let result = LyricsResult.synced(lines, .netEaseLines)
                MemoryLyricsCache.shared.set(result, for: memKey)
                return result
            }
        }

        if let failure { throw failure }
        MemoryLyricsCache.shared.set(lrclib, for: memKey)
        return lrclib
    }

    private func fromSonora(_ track: Track, provider: (@Sendable () async -> String?)?) async -> LyricsResult? {
        let file = DiskCache.file("sonora-lyrics", track)
        if let cached: CachedText = DiskCache.read(file) {
            let lines = LRCParser.parse(cached.text, trackDuration: track.duration)
            if lines.contains(where: { !$0.words.isEmpty }) { return .synced(lines, .sonora) }
        }
        guard let provider, let lrc = await provider(), !lrc.isEmpty else { return nil }
        let lines = LRCParser.parse(lrc, trackDuration: track.duration)
        guard lines.contains(where: { !$0.words.isEmpty }) else { return nil }
        DiskCache.write(CachedText(source: .sonora, text: lrc), to: file)
        return .synced(lines, .sonora)
    }

    private func readCachedLines(_ kind: String, _ track: Track) -> String? {
        let cached: CachedText? = DiskCache.read(DiskCache.file(kind, track))
        return cached?.text
    }

    private func attempt<T: Sendable>(_ work: @Sendable () async throws -> T) async -> Result<T, Error> {
        do { return .success(try await work()) } catch { return .failure(error) }
    }

    /// Drops lines naming writers and producers, which NetEase puts among the lyrics.
    public static func withoutCredits(_ lrc: String) -> String {
        let credit = "\\](\\s*)(作词|作曲|编曲|制作人|词|曲|混音|母带|和声|监制|录音|吉他|(?i:lyrics? by|composed by|produced by|written by))\\s*[:：]"
        return lrc.split(whereSeparator: \.isNewline)
            .filter { $0.range(of: credit, options: .regularExpression) == nil }
            .joined(separator: "\n")
    }

    private func fromLRCLIB(_ track: Track) async throws -> LyricsResult {
        let file = DiskCache.file("lyrics", track)
        if let record: Record = DiskCache.read(file) {
            return result(from: record, duration: track.duration)
        }
        let missFile = DiskCache.file("lyrics-miss", track)
        if let miss: MissRecord = DiskCache.read(missFile),
           Date().timeIntervalSince1970 - miss.timestamp < Self.missTTL {
            return .notFound
        }
        guard let record = try await fetch(track) else {
            DiskCache.write(MissRecord(timestamp: Date().timeIntervalSince1970), to: missFile)
            return .notFound
        }
        try? FileManager.default.removeItem(at: missFile)
        DiskCache.write(record, to: file)
        return result(from: record, duration: track.duration)
    }

    private func result(from record: Record, duration: Double) -> LyricsResult {
        if let synced = record.syncedLyrics {
            let lines = LRCParser.parse(synced, trackDuration: duration)
            if !lines.isEmpty { return .synced(lines, .lrclib) }
        }
        if record.instrumental == true { return .instrumental }
        return record.plainLyrics?.isEmpty == false ? .untimed : .notFound
    }

    private func fetch(_ track: Track) async throws -> Record? {
        let names = ["track_name": track.title, "artist_name": track.artist]
        let full = names.merging(["album_name": track.album,
                                  "duration": String(Int(exactly: track.duration.rounded()) ?? 0)]) { a, _ in a }
        let exact: Record? = try await HTTP.get("https://lrclib.net/api/get", full)
        if let exact, exact.syncedLyrics != nil { return exact }

        let found: [Record] = (try? await HTTP.get("https://lrclib.net/api/search", names)) ?? []
        let distance = { (record: Record) in abs((record.duration ?? 0) - track.duration) }
        let close = found
            .filter { $0.syncedLyrics != nil && distance($0) <= 3 }
            .min { distance($0) < distance($1) }
        return close ?? exact
    }
}

/// Set once, read from another task.
private final class Flag: @unchecked Sendable {
    private let lock = NSLock()
    private var value = false
    var isSet: Bool { lock.withLock { value } }
    func set() { lock.withLock { value = true } }
}
