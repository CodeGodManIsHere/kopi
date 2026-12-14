import Foundation

public struct Track: Equatable, Sendable {
    public var id: String
    public var title: String
    public var artist: String
    public var album: String
    public var duration: Double
    /// Spotify's own track ID, when the song came from Spotify.
    public var spotifyID: String?
    /// BPM tag stored in the Music library, when it has one.
    public var bpmTag: Double?
    /// Address of the album cover, when the player gives one.
    public var artworkURL: String?

    public init(id: String, title: String, artist: String, album: String, duration: Double,
                spotifyID: String? = nil, bpmTag: Double? = nil) {
        self.id = id
        self.title = title
        self.artist = artist
        self.album = album
        self.duration = duration
        self.spotifyID = spotifyID
        self.bpmTag = bpmTag
    }
}

public struct Word: Equatable, Sendable, Codable {
    public var text: String
    public var start: Double
    public var end: Double
    public var effect: Effect?
    /// False where a script is written without spaces between timed pieces.
    public var spaceBefore: Bool

    public init(text: String, start: Double, end: Double, effect: Effect? = nil,
                spaceBefore: Bool = true) {
        self.spaceBefore = spaceBefore
        self.text = text
        self.start = start
        self.end = end
        self.effect = effect
    }
}

public struct LyricLine: Equatable, Sendable, Codable {
    public var start: Double
    public var text: String
    public var words: [Word]

    /// The same line, later by `seconds`; earlier when negative.
    public func moved(by seconds: Double) -> LyricLine {
        var line = self
        line.start += seconds
        for index in line.words.indices {
            line.words[index].start += seconds
            line.words[index].end += seconds
        }
        return line
    }
}

public enum LyricSource: String, Equatable, Sendable, Codable {
    case database = "AMLL database"
    case netEase = "NetEase"
    case karalyr = "Karalyr"
    case lrclib = "LRCLIB"
    case sonora = "Sonora"
    case netEaseLines = "NetEase lines"
    case tapped = "Your taps"

    public var timesWords: Bool {
        self != .lrclib && self != .netEaseLines && self != .sonora
    }
}

/// What is known about how a song sounds. Every field is optional.
public extension Double {
    /// A tempo a real song could have. Anything else from a source is ignored.
    var isMusicalTempo: Bool { isFinite && self >= 30 && self <= 300 }
}

public struct SongFeatures: Equatable, Sendable, Codable {
    public var tempo: Double?
    public var energy: Double?
    public var positivity: Double?

    public init(tempo: Double? = nil, energy: Double? = nil, positivity: Double? = nil) {
        self.tempo = tempo
        self.energy = energy
        self.positivity = positivity
    }
}
