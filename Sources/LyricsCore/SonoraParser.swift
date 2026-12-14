import Foundation

/// Schema-flexible parser for Sonora CLI JSON output (`current`, `watch`, `queue`).
/// Tolerates field renames, millisecond vs. second values, string vs. object artists,
/// and missing optional metadata so future Sonora updates keep working.
public enum SonoraParser {
    public struct Snapshot: Equatable, Sendable {
        public var isPlaying: Bool
        public var position: Double
        public var track: Track
    }

    public static func parseCurrent(_ data: Data) -> Snapshot? {
        guard let root = jsonObject(data) else { return nil }
        guard let isPlaying = parsePlayingState(root) else { return nil }

        let trackDict = (root["track"] as? [String: Any])
            ?? (root["item"] as? [String: Any])
            ?? (root["current"] as? [String: Any])
            ?? root
        guard let track = parseTrack(trackDict) else { return nil }

        guard let position = parseSeconds(
            from: root,
            secondsKeys: ["position", "position_secs", "positionSeconds", "elapsed", "elapsed_secs", "progress"],
            millisKeys: ["position_ms", "positionMs", "elapsed_ms", "elapsedMs", "progress_ms"]
        ) ?? parseSeconds(
            from: trackDict,
            secondsKeys: ["position", "position_secs", "elapsed"],
            millisKeys: ["position_ms", "elapsed_ms"]
        ) else { return nil }

        return Snapshot(isPlaying: isPlaying, position: max(0, position), track: track)
    }

    public static func parseUpcoming(_ data: Data) -> Track? {
        guard let root = jsonObject(data) else { return nil }
        let items = (root["upcoming"] as? [Any])
            ?? (root["next"] as? [Any])
            ?? (root["queue"] as? [Any])
        guard let first = items?.first as? [String: Any] else { return nil }
        let trackDict = (first["track"] as? [String: Any])
            ?? (first["item"] as? [String: Any])
            ?? first
        return parseTrack(trackDict)
    }

    /// Parses `sonora --json lyrics` output into standard LRC text when synced lines exist.
    public static func parseLyricsAsLRC(_ data: Data) -> String? {
        guard let root = jsonObject(data),
              (root["synced"] as? Bool) == true,
              let lines = root["lines"] as? [[String: Any]] else { return nil }
        var out: [String] = []
        out.reserveCapacity(lines.count)
        for line in lines {
            guard let ms = numberValue(line["start_ms"] ?? line["startMs"] ?? line["time_ms"]),
                  ms >= 0,
                  let text = (line["text"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !text.isEmpty else { continue }
            let totalMs = Int(ms.rounded())
            let minutes = totalMs / 60_000
            let seconds = (totalMs % 60_000) / 1000
            let millis = totalMs % 1000
            out.append(String(format: "[%02d:%02d.%03d]%@", minutes, seconds, millis, text))
        }
        return out.isEmpty ? nil : out.joined(separator: "\n")
    }

    private static func jsonObject(_ data: Data) -> [String: Any]? {
        guard !data.isEmpty,
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return nil
        }
        return obj
    }

    private static func parsePlayingState(_ dict: [String: Any]) -> Bool? {
        for key in ["state", "status", "playback_state", "playbackState"] {
            if let raw = dict[key] as? String {
                switch raw.lowercased() {
                case "playing", "play": return true
                case "paused", "pause": return false
                case "stopped", "stop", "idle", "none": return nil
                default: continue
                }
            }
        }
        for key in ["is_playing", "isPlaying", "playing"] {
            if let flag = dict[key] as? Bool { return flag }
        }
        return nil
    }

    private static func parseTrack(_ dict: [String: Any]) -> Track? {
        let title = (stringValue(dict, keys: ["title", "name", "track_name"]) ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty else { return nil }

        let artist = parseArtist(dict)
        let album = parseAlbum(dict)
        guard let duration = parseSeconds(
            from: dict,
            secondsKeys: ["duration", "duration_secs", "durationSeconds", "length"],
            millisKeys: ["duration_ms", "durationMs", "length_ms"]
        ), duration > 0, duration.isFinite else {
            return nil
        }

        let rawID = stringValue(dict, keys: ["id", "track_id", "trackId", "uri", "uid"])
            ?? "\(artist)|\(title)"
        var track = Track(
            id: "Sonora:\(rawID)",
            title: title,
            artist: artist,
            album: album,
            duration: duration,
            spotifyID: nil,
            bpmTag: nil
        )
        track.artworkURL = stringValue(dict, keys: ["cover", "cover_url", "coverUrl", "artwork", "artwork_url", "artworkUrl", "thumbnail"])
        return track
    }

    private static func parseArtist(_ dict: [String: Any]) -> String {
        if let list = dict["artists"] as? [String] {
            return list.map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }.joined(separator: ", ")
        }
        if let objects = dict["artists"] as? [[String: Any]] {
            let names = objects.compactMap { stringValue($0, keys: ["name", "title"]) }
            if !names.isEmpty { return names.joined(separator: ", ") }
        }
        return stringValue(dict, keys: ["artist", "artist_name", "artistName", "author"]) ?? ""
    }

    private static func parseAlbum(_ dict: [String: Any]) -> String {
        if let name = stringValue(dict, keys: ["album", "album_name", "albumName"]) { return name }
        if let obj = dict["album"] as? [String: Any] {
            return stringValue(obj, keys: ["title", "name"]) ?? ""
        }
        return ""
    }

    private static func stringValue(_ dict: [String: Any], keys: [String]) -> String? {
        for key in keys {
            guard let raw = dict[key], !(raw is NSNull) else { continue }
            if let str = raw as? String, !str.isEmpty { return str }
            if let num = raw as? NSNumber { return num.stringValue }
        }
        return nil
    }

    private static func parseSeconds(from dict: [String: Any], secondsKeys: [String], millisKeys: [String]) -> Double? {
        for key in secondsKeys {
            if let val = numberValue(dict[key]) { return val }
        }
        for key in millisKeys {
            if let val = numberValue(dict[key]) { return val / 1000 }
        }
        return nil
    }

    private static func numberValue(_ raw: Any?) -> Double? {
        if let num = raw as? NSNumber {
            let d = num.doubleValue
            return d.isFinite ? d : nil
        }
        if let str = raw as? String, let d = Double(str.trimmingCharacters(in: .whitespaces)), d.isFinite {
            return d
        }
        return nil
    }
}
