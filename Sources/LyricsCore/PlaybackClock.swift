import Foundation

/// Estimates the song position between player reports without jumping on every small difference.
public struct PlaybackClock: Sendable {
    /// Differences larger than this are a seek or a stall, and are applied at once.
    public static let snapThreshold = 0.3
    /// Snap threshold when a player reports whole-second positions.
    public static let coarseSnapThreshold = 1.25

    private var anchor = 0.0
    private var anchorDate = Date.distantPast
    public private(set) var isPlaying = false

    public init() {}

    public func position(at date: Date) -> Double {
        anchor + (isPlaying ? date.timeIntervalSince(anchorDate) : 0)
    }

    /// Takes a report from the player. Returns how far the estimate was behind it.
    /// Set `coarse` to true for players that report truncated whole-second positions.
    @discardableResult
    public mutating func report(position: Double, at date: Date, playing: Bool, reset: Bool = false,
                                coarse: Bool = false) -> Double {
        let current = self.position(at: date)
        let drift = position - current
        if reset || playing != isPlaying || !playing {
            anchor = position
        } else if coarse {
            if abs(drift) > Self.coarseSnapThreshold {
                // Real seek or stall.
                anchor = position
            } else if current < position {
                // Real position is at least `position`.
                anchor = position
            } else if current > position + 1.0 {
                // Whole-second floor means true position is strictly below `position + 1`.
                anchor = position + 0.99
            } else {
                // Inside [position, position + 1]: keep running smoothly with zero jitter.
                anchor = current
            }
        } else if abs(drift) > Self.snapThreshold {
            anchor = position
        } else {
            // Small differences are mostly measurement noise: move part of the way.
            anchor = current + drift * 0.35
        }
        anchorDate = date
        isPlaying = playing
        return drift
    }
}

/// Shared rounding and formatting for the lyric timing offset.
public enum LyricOffset {
    /// Positive values show lyrics earlier.
    public static let defaultValue = 0.1
    public static let range: ClosedRange<Double> = -10.0...10.0

    public static func normalized(_ value: Double) -> Double {
        guard value.isFinite else { return defaultValue }
        let clamped = min(range.upperBound, max(range.lowerBound, value))
        let rounded = (clamped * 10).rounded() / 10
        return abs(rounded) < 0.05 ? 0 : rounded
    }

    public static func label(for value: Double) -> String {
        let clean = normalized(value)
        if clean == 0 { return "As the song has it" }
        return String(format: "%.1f s %@", abs(clean), clean > 0 ? "earlier" : "later")
    }
}

/// How long to wait for a player that has stopped answering before giving up on it.
public struct Patience: Sendable {
    private let seconds: Double
    private var since: Date?

    public init(seconds: Double) { self.seconds = seconds }

    /// True while a silence that began at the first of these calls is still short.
    public mutating func keepWaiting(at date: Date) -> Bool {
        let began = since ?? date
        since = began
        return date.timeIntervalSince(began) < seconds
    }

    /// The player answered, so the next silence is timed afresh.
    public mutating func answered() { since = nil }
}
