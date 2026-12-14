import AppKit
import LyricsCore

enum Player: String, CaseIterable, Sendable {
    case sonora = "Sonora"
    case spotify = "Spotify"
    case music = "Music"
    case swinsian = "Swinsian"
    case vox = "Vox"
    case cog = "Cog"
    case vlc = "VLC"

    var bundleID: String {
        switch self {
        case .sonora: "dev.nolight.sonora"
        case .spotify: "com.spotify.client"
        case .music: "com.apple.Music"
        case .swinsian: "com.swinsian.Swinsian"
        case .vox: "com.coppertino.Vox"
        case .cog: "org.losnoco.Cog"
        case .vlc: "org.videolan.vlc"
        }
    }

    /// Finds the running instance, including beta/nightly bundle variants for Sonora.
    func runningApplication() -> NSRunningApplication? {
        if let exact = NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).first {
            return exact
        }
        if self == .sonora {
            return NSWorkspace.shared.runningApplications.first { Self.matchesSonora($0) }
        }
        return nil
    }

    nonisolated static func matchesSonora(_ app: NSRunningApplication) -> Bool {
        if let bid = app.bundleIdentifier?.lowercased(),
           bid == "dev.nolight.sonora" || bid.hasPrefix("dev.nolight.sonora.") {
            return true
        }
        return app.localizedName?.lowercased() == "sonora"
    }

    var isRunning: Bool { runningApplication() != nil }

    /// Resolves the player owning a prefixed track ID such as `Sonora:abc`.
    static func from(trackID: String) -> Player? {
        allCases.first { trackID.hasPrefix($0.rawValue + ":") }
    }

    static var notificationNames: [String] {
        [
            "com.spotify.client.PlaybackStateChanged",
            "com.apple.Music.playerInfo",
            "com.swinsian.Swinsian-Track-Playing",
            "com.swinsian.Swinsian-Track-Paused",
            "com.swinsian.Swinsian-Track-Stopped",
            "com.coppertino.Vox.trackChanged",
        ]
    }
}

struct Playback: Sendable {
    var player: Player
    /// Actual running bundle ID (supports nightly/beta variants for audio beat capture).
    var bundleID: String
    var track: Track
    var position: Double
    /// The moment `position` was true.
    var measuredAt: Date
    var roundTrip: Double
    var isPlaying: Bool
    /// True while a player has only reported whole-second positions.
    var isCoarsePosition: Bool
    /// Local cover art file path when announced by a player such as Swinsian.
    var localArtworkPath: String?
}

enum PlayerState: Sendable {
    case playing(Playback)
    case idle
    case denied(Player)
    /// The followed player is too busy to answer. What is on screen still stands.
    case unanswered
}

enum PlayerCommand: String, Sendable {
    case playPause = "PlPs", next = "Next", previous = "Prev"
}

private struct EventError: Error { var code: Int }
/// The Apple event error for a reply that never came.
private let errAETimeout = -1712
private let errAEAccessDenied = -1743

/// Keeps a lightweight `sonora watch` stream alive while Sonora is running so
/// play, pause, skip and seek updates arrive immediately. If a future Sonora update
/// changes CLI flags, it backs off cleanly and falls back to polling `current`.
@MainActor
final class SonoraWatcher {
    private static let flagVariants: [[String]] = [["--json", "watch"], ["watch", "--json"], ["watch"]]
    private var variantIndex = 0
    private var process: Process?
    private var pipe: Pipe?
    private var buffer = Data()
    private var observers: [NSObjectProtocol] = []
    private var startedAt = Date.distantPast
    private var retryAfter = Date.distantPast
    private let onEvent: () -> Void

    init(onEvent: @escaping () -> Void) {
        self.onEvent = onEvent
    }

    func start() {
        guard observers.isEmpty else { return }
        let ws = NSWorkspace.shared.notificationCenter
        observers.append(ws.addObserver(forName: NSWorkspace.didLaunchApplicationNotification, object: nil, queue: .main) { [weak self] note in
            guard let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication,
                  Player.matchesSonora(app) else { return }
            MainActor.assumeIsolated {
                self?.retryAfter = .distantPast
                self?.ensureRunning()
            }
        })
        observers.append(ws.addObserver(forName: NSWorkspace.didTerminateApplicationNotification, object: nil, queue: .main) { [weak self] note in
            guard let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication,
                  Player.matchesSonora(app) else { return }
            MainActor.assumeIsolated { self?.stopProcess() }
        })
        ensureRunning()
    }

    func stop() {
        let ws = NSWorkspace.shared.notificationCenter
        observers.forEach { ws.removeObserver($0) }
        observers = []
        stopProcess()
    }

    func ensureRunning() {
        guard process == nil, Date() >= retryAfter,
              Player.sonora.isRunning, let exe = PlayerBridge.sonoraExecutable() else { return }
        let args = Self.flagVariants[variantIndex % Self.flagVariants.count]
        let proc = Process()
        let out = Pipe()
        proc.executableURL = exe
        proc.arguments = args
        proc.standardOutput = out
        proc.standardError = FileHandle.nullDevice
        proc.standardInput = FileHandle.nullDevice
        buffer = Data()
        startedAt = Date()
        out.fileHandleForReading.readabilityHandler = { [weak self] handle in
            let chunk = handle.availableData
            guard !chunk.isEmpty else { return }
            Task { @MainActor [weak self] in
                guard let self, self.process === proc else { return }
                self.consume(chunk)
            }
        }
        proc.terminationHandler = { [weak self] ended in
            out.fileHandleForReading.readabilityHandler = nil
            Task { @MainActor [weak self] in
                guard let self, self.process === proc else { return }
                let ranFor = Date().timeIntervalSince(self.startedAt)
                self.process = nil
                self.pipe = nil
                if ranFor < 3 {
                    // Future CLI flag change or crash: cycle variant and back off so we never busy-loop.
                    self.variantIndex = (self.variantIndex + 1) % Self.flagVariants.count
                    self.retryAfter = Date().addingTimeInterval(30)
                    SyncLog.write("sonora: watcher exited quickly (status \(ended.terminationStatus)), backing off 30s")
                }
            }
        }
        do {
            try proc.run()
            process = proc
            pipe = out
            SyncLog.write("sonora: watcher started (\(args.joined(separator: " ")))")
        } catch {
            out.fileHandleForReading.readabilityHandler = nil
            retryAfter = Date().addingTimeInterval(30)
            SyncLog.write("sonora: watcher failed (\(error.localizedDescription))")
        }
    }

    private func consume(_ chunk: Data) {
        buffer.append(chunk)
        var sawLine = false
        while let newline = buffer.firstIndex(of: 0x0A) {
            buffer.removeSubrange(...newline)
            sawLine = true
        }
        if sawLine { onEvent() }
    }

    private func stopProcess() {
        pipe?.fileHandleForReading.readabilityHandler = nil
        if let process, process.isRunning { process.terminate() }
        process = nil
        pipe = nil
        buffer = Data()
    }
}

/// Reads playback state from compatible Mac music players using their documented interfaces:
/// Sonora CLI (future-proof schema/flag detection), Spotify/Music AppleEvents, and
/// Swinsian/Vox/Cog/VLC AppleScript. Runs as an actor so polling never stalls animations.
actor PlayerBridge {
    private var cache: [Player: Track] = [:]
    private var swinsianArtworkPath: String?
    /// Tracks players that have emitted fractional seconds (automatically switches off coarse mode).
    private var subsecondPlayers: Set<Player> = []
    /// Cached working CLI flag order for Sonora `current` and `queue`.
    private var sonoraCurrentArgs: [String] = ["--json", "current"]
    private var sonoraQueueArgs: [String] = ["--json", "queue"]
    /// The player last read from, and how long it may stay silent before it counts as gone.
    private var followed: Player?
    private var patience = Patience(seconds: 10)

    /// Locates the `sonora` executable dynamically across app bundles (reading `CFBundleExecutable`)
    /// and standard CLI install locations so future app updates/renames keep working.
    nonisolated static func sonoraExecutable() -> URL? {
        var candidates: [URL] = []
        if let running = Player.sonora.runningApplication()?.bundleURL {
            candidates.append(contentsOf: bundleExecutables(in: running))
        }
        if let app = NSWorkspace.shared.urlForApplication(withBundleIdentifier: Player.sonora.bundleID) {
            candidates.append(contentsOf: bundleExecutables(in: app))
        }
        candidates.append(contentsOf: bundleExecutables(in: URL(fileURLWithPath: "/Applications/Sonora.app")))
        candidates.append(contentsOf: bundleExecutables(in: FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Applications/Sonora.app")))
        candidates.append(URL(fileURLWithPath: "/opt/homebrew/bin/sonora"))
        candidates.append(URL(fileURLWithPath: "/usr/local/bin/sonora"))
        if let path = ProcessInfo.processInfo.environment["PATH"] {
            for dir in path.split(separator: ":") {
                candidates.append(URL(fileURLWithPath: String(dir)).appendingPathComponent("sonora"))
            }
        }
        return candidates.first { FileManager.default.isExecutableFile(atPath: $0.path) }
    }

    private nonisolated static func bundleExecutables(in appURL: URL) -> [URL] {
        var urls: [URL] = []
        if let info = NSDictionary(contentsOf: appURL.appendingPathComponent("Contents/Info.plist")),
           let exe = info["CFBundleExecutable"] as? String, !exe.isEmpty {
            urls.append(appURL.appendingPathComponent("Contents/MacOS/\(exe)"))
        }
        urls.append(appURL.appendingPathComponent("Contents/MacOS/sonora"))
        return urls
    }

    func updateSwinsianArtwork(_ path: String?) {
        swinsianArtworkPath = path
    }

    /// Prefers the currently playing player (keeping the already-followed player when still playing).
    /// When nothing is playing, returns the followed player if paused, otherwise the first paused player.
    func read() -> PlayerState {
        var order = Player.allCases
        if let followed, let idx = order.firstIndex(of: followed) {
            order.remove(at: idx)
            order.insert(followed, at: 0)
        }
        var paused: [Playback] = []
        var denied: Player?
        var stalled = false
        for player in order {
            guard let app = player.runningApplication() else { continue }
            let bundleID = app.bundleIdentifier ?? player.bundleID
            do {
                let playback = try readPlayback(of: player, bundleID: bundleID)
                if playback.isPlaying { return answer(player, playback) }
                paused.append(playback)
            } catch let error as EventError where error.code == errAETimeout {
                if player == followed { stalled = true }
            } catch let error as EventError where error.code == errAEAccessDenied {
                denied = denied ?? player
            } catch {
                continue
            }
        }
        if stalled, patience.keepWaiting(at: Date()) { return .unanswered }
        if let followed, let match = paused.first(where: { $0.player == followed }) {
            return answer(followed, match)
        }
        if let firstPaused = paused.first {
            return answer(firstPaused.player, firstPaused)
        }
        if let denied { return .denied(denied) }
        return .idle
    }

    private func answer(_ player: Player, _ playback: Playback) -> PlayerState {
        followed = player
        patience.answered()
        return .playing(playback)
    }

    private func detectCoarsePosition(_ position: Double, for player: Player) -> Bool {
        if abs(position - position.rounded(.towardZero)) > 0.001 {
            subsecondPlayers.insert(player)
        }
        if subsecondPlayers.contains(player) { return false }
        return player == .sonora || player == .vlc
    }

    /// Play, pause or skip. Only ever called from a button press.
    func send(_ command: PlayerCommand, to player: Player) {
        switch player {
        case .sonora:
            let arg = switch command {
            case .playPause: "toggle"
            case .next: "next"
            case .previous: "prev"
            }
            _ = runSonora([arg], timeout: 2.0)
        case .spotify, .music:
            let suite = player == .spotify ? "spfy" : "hook"
            let event = NSAppleEventDescriptor(
                eventClass: code(suite), eventID: code(command.rawValue),
                targetDescriptor: NSAppleEventDescriptor(bundleIdentifier: player.bundleID),
                returnID: -1, transactionID: 0)
            _ = try? event.sendEvent(options: [.waitForReply], timeout: 2)
        case .swinsian:
            let verb = switch command {
            case .playPause: "playpause"
            case .next: "next track"
            case .previous: "previous track"
            }
            _ = try? runAppleScript(#"tell application id "com.swinsian.Swinsian" to \#(verb)"#)
        case .vox:
            let verb = switch command {
            case .playPause: "playpause"
            case .next: "next"
            case .previous: "previous"
            }
            _ = try? runAppleScript(#"tell application id "com.coppertino.Vox" to \#(verb)"#)
        case .cog:
            let verb = switch command {
            case .playPause: "pause"
            case .next: "next"
            case .previous: "previous"
            }
            _ = try? runAppleScript(#"tell application id "org.losnoco.Cog" to \#(verb)"#)
        case .vlc:
            let verb = switch command {
            case .playPause: "play"
            case .next: "next"
            case .previous: "previous"
            }
            _ = try? runAppleScript(#"tell application id "org.videolan.vlc" to \#(verb)"#)
        }
    }

    /// Moves the player back to the start of its song.
    func rewind(_ player: Player) {
        seek(to: 0, on: player)
    }

    /// Seeks the player to `seconds`. Sonora CLI expects `M:SS` / `H:MM:SS` (bare integers mean percent).
    func seek(to seconds: Double, on player: Player) {
        let target = max(0, seconds)
        switch player {
        case .sonora:
            let whole = Int(target.rounded())
            let formatted = whole >= 3600
                ? String(format: "%d:%02d:%02d", whole / 3600, (whole % 3600) / 60, whole % 60)
                : String(format: "%d:%02d", whole / 60, whole % 60)
            _ = runSonora(["seek", formatted], timeout: 2.0)
        case .spotify, .music:
            let event = NSAppleEventDescriptor(
                eventClass: code("core"), eventID: code("setd"),
                targetDescriptor: NSAppleEventDescriptor(bundleIdentifier: player.bundleID),
                returnID: -1, transactionID: 0)
            event.setParam(specifier("pPos"), forKeyword: code("----"))
            event.setParam(NSAppleEventDescriptor(double: target), forKeyword: code("data"))
            _ = try? event.sendEvent(options: [.waitForReply], timeout: 2)
        case .swinsian:
            _ = try? runAppleScript(String(format: #"tell application id "com.swinsian.Swinsian" to set player position to %.2f"#, target))
        case .vox:
            _ = try? runAppleScript(String(format: #"tell application id "com.coppertino.Vox" to set current time to %.2f"#, target))
        case .cog:
            _ = try? runAppleScript(String(format: #"tell application id "org.losnoco.Cog" to seek %.2f"#, target))
        case .vlc:
            _ = try? runAppleScript(String(format: #"tell application id "org.videolan.vlc" to set current time to %.2f"#, target))
        }
    }

    /// Reads synced lyrics straight from Sonora's built-in CLI when playing via Sonora.
    func sonoraLyrics() -> String? {
        guard Player.sonora.isRunning else { return nil }
        for args in [["--json", "lyrics"], ["lyrics", "--json"]] {
            guard let result = runSonora(args, timeout: 1.5),
                  let lrc = SonoraParser.parseLyricsAsLRC(result.data) else { continue }
            return lrc
        }
        return nil
    }

    /// The current song's cover from Music, which hands over the picture itself.
    func musicCover() -> Data? {
        let record = NSAppleEventDescriptor.record()
        record.setDescriptor(NSAppleEventDescriptor(typeCode: code("cArt")), forKeyword: code("want"))
        record.setDescriptor(NSAppleEventDescriptor(enumCode: code("indx")), forKeyword: code("form"))
        record.setDescriptor(NSAppleEventDescriptor(int32: 1), forKeyword: code("seld"))
        record.setDescriptor(specifier("pTrk"), forKeyword: code("from"))
        guard let first = record.coerce(toDescriptorType: code("obj ")),
              let picture = try? get("pRaw", of: first, from: .music) else { return nil }
        return picture.data
    }

    /// The song after the current one, so its lyrics and cover art can be fetched early.
    func upcoming(_ player: Player) -> Track? {
        switch player {
        case .sonora: upcomingSonora()
        case .music: upcomingMusic()
        default: nil
        }
    }

    private func readPlayback(of player: Player, bundleID: String) throws -> Playback {
        switch player {
        case .sonora: try playbackSonora(bundleID: bundleID)
        case .spotify, .music: try playbackAppleEvent(of: player, bundleID: bundleID)
        case .swinsian: try playbackSwinsian(bundleID: bundleID)
        case .vox: try playbackVox(bundleID: bundleID)
        case .cog: try playbackCog(bundleID: bundleID)
        case .vlc: try playbackVLC(bundleID: bundleID)
        }
    }

    // MARK: - Sonora (future-proof CLI)

    private func runSonora(_ args: [String], timeout: Double) -> (data: Data, elapsed: Double)? {
        guard let exe = Self.sonoraExecutable() else { return nil }
        let proc = Process()
        let out = Pipe()
        proc.executableURL = exe
        proc.arguments = args
        proc.standardOutput = out
        proc.standardError = FileHandle.nullDevice
        proc.standardInput = FileHandle.nullDevice
        let start = Date()
        let done = DispatchSemaphore(value: 0)
        var captured = Data()
        let readGroup = DispatchGroup()
        readGroup.enter()
        DispatchQueue.global(qos: .userInitiated).async {
            captured = out.fileHandleForReading.readDataToEndOfFile()
            readGroup.leave()
        }
        proc.terminationHandler = { _ in done.signal() }
        do {
            try proc.run()
        } catch {
            try? out.fileHandleForWriting.close()
            return nil
        }
        if done.wait(timeout: .now() + timeout) == .timedOut {
            proc.terminate()
            _ = done.wait(timeout: .now() + 0.5)
            return nil
        }
        _ = readGroup.wait(timeout: .now() + 0.5)
        guard proc.terminationStatus == 0 else { return nil }
        return (captured, Date().timeIntervalSince(start))
    }

    private func playbackSonora(bundleID: String) throws -> Playback {
        let before = Date()
        let variants = [sonoraCurrentArgs] + [["--json", "current"], ["current", "--json"], ["current"]]
            .filter { $0 != sonoraCurrentArgs }
        var matched: (data: Data, elapsed: Double)?
        for args in variants {
            guard let result = runSonora(args, timeout: 1.5) else { continue }
            if SonoraParser.parseCurrent(result.data) != nil {
                sonoraCurrentArgs = args
                matched = result
                break
            }
            if (try? JSONSerialization.jsonObject(with: result.data)) != nil {
                // Valid JSON indicating stopped/idle; stop trying alternate flag orders.
                sonoraCurrentArgs = args
                throw EventError(code: 0)
            }
        }
        guard let result = matched else { throw EventError(code: errAETimeout) }
        guard let snapshot = SonoraParser.parseCurrent(result.data) else { throw EventError(code: 0) }
        cache[.sonora] = snapshot.track
        return Playback(
            player: .sonora,
            bundleID: bundleID,
            track: snapshot.track,
            position: snapshot.position,
            measuredAt: before.addingTimeInterval(result.elapsed / 2),
            roundTrip: result.elapsed,
            isPlaying: snapshot.isPlaying,
            isCoarsePosition: detectCoarsePosition(snapshot.position, for: .sonora))
    }

    private func upcomingSonora() -> Track? {
        guard Player.sonora.isRunning else { return nil }
        let variants = [sonoraQueueArgs] + [["--json", "queue"], ["queue", "--json"], ["queue"]]
            .filter { $0 != sonoraQueueArgs }
        for args in variants {
            guard let result = runSonora(args, timeout: 1.5) else { continue }
            if let next = SonoraParser.parseUpcoming(result.data) {
                sonoraQueueArgs = args
                return next
            }
            if (try? JSONSerialization.jsonObject(with: result.data)) != nil {
                sonoraQueueArgs = args
                return nil
            }
        }
        return nil
    }

    // MARK: - Spotify & Apple Music (AppleEvents)

    private func upcomingMusic() -> Track? {
        guard (try? get("pShE", from: .music))?.booleanValue == false,
              let index = (try? get("pidx", of: specifier("pTrk"), from: .music))?.int32Value else { return nil }
        let record = NSAppleEventDescriptor.record()
        record.setDescriptor(NSAppleEventDescriptor(typeCode: code("cTrk")), forKeyword: code("want"))
        record.setDescriptor(NSAppleEventDescriptor(enumCode: code("indx")), forKeyword: code("form"))
        record.setDescriptor(NSAppleEventDescriptor(int32: index + 1), forKeyword: code("seld"))
        record.setDescriptor(specifier("pPla"), forKeyword: code("from"))
        guard let next = record.coerce(toDescriptorType: code("obj ")) else { return nil }
        func text(_ property: String) -> String? {
            (try? get(property, of: next, from: .music))?.stringValue
        }
        guard let id = text("pDID"), let title = text("pnam"), !title.isEmpty,
              let duration = (try? get("pDur", of: next, from: .music))?.doubleValue,
              duration > 0, duration.isFinite else { return nil }
        return Track(id: "\(Player.music.rawValue):\(id)", title: title, artist: text("pArt") ?? "",
                     album: text("pAlb") ?? "", duration: duration, spotifyID: nil, bpmTag: nil)
    }

    private func playbackAppleEvent(of player: Player, bundleID: String) throws -> Playback {
        let state = try get("pPlS", from: player).enumCodeValue
        guard state != code("kPSS") else { throw EventError(code: 0) }

        let before = Date()
        let position = try get("pPos", from: player)
        let roundTrip = Date().timeIntervalSince(before)
        guard position.descriptorType != code("type") else { throw EventError(code: 0) }

        let current = specifier("pTrk")
        let idCode = player == .spotify ? "ID  " : "pDID"
        guard let id = try get(idCode, of: current, from: player).stringValue else { throw EventError(code: 0) }
        let trackID = "\(player.rawValue):\(id)"

        let track: Track
        if let cached = cache[player], cached.id == trackID {
            track = cached
        } else {
            func text(_ property: String) throws -> String {
                try get(property, of: current, from: player).stringValue ?? ""
            }
            let duration = try get("pDur", of: current, from: player).doubleValue
            let title = try text("pnam")
            guard !title.isEmpty, duration > 0, duration.isFinite else { throw EventError(code: 0) }
            let bpm = player == .music ? (try? get("pBPM", of: current, from: player).doubleValue) ?? 0 : 0
            var found = Track(
                id: trackID, title: title, artist: try text("pArt"), album: try text("pAlb"),
                duration: player == .spotify ? duration / 1000 : duration,
                spotifyID: player == .spotify && id.hasPrefix("spotify:track:")
                    ? String(id.dropFirst("spotify:track:".count)) : nil,
                bpmTag: bpm > 0 ? bpm : nil)
            if player == .spotify { found.artworkURL = try? get("aUrl", of: current, from: player).stringValue }
            track = found
            cache[player] = track
        }
        return Playback(player: player, bundleID: bundleID, track: track, position: position.doubleValue,
                        measuredAt: before.addingTimeInterval(roundTrip / 2),
                        roundTrip: roundTrip, isPlaying: state == code("kPSP"),
                        isCoarsePosition: false)
    }

    // MARK: - Swinsian, Vox, Cog & VLC (AppleScript)

    private func playbackSwinsian(bundleID: String) throws -> Playback {
        let before = Date()
        let script = """
        tell application id "com.swinsian.Swinsian"
            set pState to player state as text
            if pState is "stopped" then return {"stopped"}
            set pos to player position as real
            set t to current track
            set tid to id of t as text
            set tname to name of t as text
            set tartist to artist of t as text
            set talbum to album of t as text
            set tdur to duration of t as real
            return {pState, pos, tid, tname, tartist, talbum, tdur}
        end tell
        """
        let desc = try runAppleScript(script)
        let roundTrip = Date().timeIntervalSince(before)
        guard desc.numberOfItems >= 7,
              let state = desc.atIndex(1)?.stringValue,
              state == "playing" || state == "paused",
              let position = desc.atIndex(2)?.doubleValue, position.isFinite,
              let id = desc.atIndex(3)?.stringValue,
              let title = desc.atIndex(4)?.stringValue, !title.isEmpty,
              let duration = desc.atIndex(7)?.doubleValue, duration > 0, duration.isFinite else {
            throw EventError(code: 0)
        }
        let artist = desc.atIndex(5)?.stringValue ?? ""
        let album = desc.atIndex(6)?.stringValue ?? ""
        let track = Track(id: "\(Player.swinsian.rawValue):\(id)", title: title, artist: artist,
                          album: album, duration: duration)
        cache[.swinsian] = track
        return Playback(player: .swinsian, bundleID: bundleID, track: track, position: max(0, position),
                        measuredAt: before.addingTimeInterval(roundTrip / 2),
                        roundTrip: roundTrip, isPlaying: state == "playing",
                        isCoarsePosition: false,
                        localArtworkPath: swinsianArtworkPath)
    }

    private func playbackVox(bundleID: String) throws -> Playback {
        let before = Date()
        let script = """
        tell application id "com.coppertino.Vox"
            set ps to player state
            if ps is 0 then return {"stopped"}
            set pState to "paused"
            if ps is 1 then set pState to "playing"
            set pos to current time as real
            set tdur to total time as real
            set tname to track as text
            set tartist to artist as text
            set talbum to album as text
            set tid to ""
            try
                set tid to unique ID as text
            on error
                set tid to tartist & "|" & tname
            end try
            return {pState, pos, tid, tname, tartist, talbum, tdur}
        end tell
        """
        let desc = try runAppleScript(script)
        let roundTrip = Date().timeIntervalSince(before)
        guard desc.numberOfItems >= 7,
              let state = desc.atIndex(1)?.stringValue,
              state == "playing" || state == "paused",
              let position = desc.atIndex(2)?.doubleValue, position.isFinite,
              let id = desc.atIndex(3)?.stringValue, !id.isEmpty,
              let title = desc.atIndex(4)?.stringValue, !title.isEmpty,
              let duration = desc.atIndex(7)?.doubleValue, duration > 0, duration.isFinite else {
            throw EventError(code: 0)
        }
        let artist = desc.atIndex(5)?.stringValue ?? ""
        let album = desc.atIndex(6)?.stringValue ?? ""
        let track = Track(id: "\(Player.vox.rawValue):\(id)", title: title, artist: artist,
                          album: album, duration: duration)
        cache[.vox] = track
        return Playback(player: .vox, bundleID: bundleID, track: track, position: max(0, position),
                        measuredAt: before.addingTimeInterval(roundTrip / 2),
                        roundTrip: roundTrip, isPlaying: state == "playing",
                        isCoarsePosition: false)
    }

    private func playbackCog(bundleID: String) throws -> Playback {
        let before = Date()
        let script = """
        tell application id "org.losnoco.Cog"
            set pState to playback as text
            if pState is "stopped" then return {"stopped"}
            set t to current entry
            set tname to name of t as text
            set tartist to artist of t as text
            set talbum to album of t as text
            set tpath to ""
            try
                set tpath to location of t as text
            end try
            set tdur to 0
            try
                set tdur to duration of t as real
            end try
            set pos to 0
            try
                set pos to currentTime of t as real
            end try
            return {pState, pos, tpath, tname, tartist, talbum, tdur}
        end tell
        """
        let desc = try runAppleScript(script)
        let roundTrip = Date().timeIntervalSince(before)
        guard desc.numberOfItems >= 7,
              let state = desc.atIndex(1)?.stringValue?.lowercased(),
              state == "playing" || state == "paused",
              let position = desc.atIndex(2)?.doubleValue, position.isFinite,
              let title = desc.atIndex(4)?.stringValue, !title.isEmpty,
              let duration = desc.atIndex(7)?.doubleValue, duration > 0, duration.isFinite else {
            throw EventError(code: 0)
        }
        let rawPath = desc.atIndex(3)?.stringValue ?? ""
        let artist = desc.atIndex(5)?.stringValue ?? ""
        let album = desc.atIndex(6)?.stringValue ?? ""
        let id = rawPath.isEmpty ? "\(artist)|\(title)" : rawPath
        let track = Track(id: "\(Player.cog.rawValue):\(id)", title: title, artist: artist,
                          album: album, duration: duration)
        cache[.cog] = track
        return Playback(player: .cog, bundleID: bundleID, track: track, position: max(0, position),
                        measuredAt: before.addingTimeInterval(roundTrip / 2),
                        roundTrip: roundTrip, isPlaying: state == "playing",
                        isCoarsePosition: false)
    }

    private func playbackVLC(bundleID: String) throws -> Playback {
        let before = Date()
        let script = """
        tell application id "org.videolan.vlc"
            set tname to name of current item
            if tname is missing value then return {"stopped"}
            set isPlay to playing
            set pos to current time as real
            set tdur to duration of current item as real
            set tpath to ""
            try
                set tpath to path of current item as text
            end try
            return {isPlay, pos, tpath, tname, tdur}
        end tell
        """
        let desc = try runAppleScript(script)
        let roundTrip = Date().timeIntervalSince(before)
        guard desc.numberOfItems >= 5,
              let rawName = desc.atIndex(4)?.stringValue, !rawName.isEmpty,
              let position = desc.atIndex(2)?.doubleValue, position.isFinite,
              let duration = desc.atIndex(5)?.doubleValue, duration > 0, duration.isFinite else {
            throw EventError(code: 0)
        }
        let playing = desc.atIndex(1)?.booleanValue ?? false
        let rawPath = desc.atIndex(3)?.stringValue ?? ""
        let cleaned = Self.parseVLCTitle(rawName)
        let id = rawPath.isEmpty ? rawName : rawPath
        let track = Track(id: "\(Player.vlc.rawValue):\(id)", title: cleaned.title,
                          artist: cleaned.artist, album: "", duration: duration)
        cache[.vlc] = track
        return Playback(player: .vlc, bundleID: bundleID, track: track, position: max(0, position),
                        measuredAt: before.addingTimeInterval(roundTrip / 2),
                        roundTrip: roundTrip, isPlaying: playing,
                        isCoarsePosition: detectCoarsePosition(position, for: .vlc))
    }

    private static func parseVLCTitle(_ raw: String) -> (artist: String, title: String) {
        let stem = URL(fileURLWithPath: raw).deletingPathExtension().lastPathComponent
        let base = stem.isEmpty ? raw : stem
        if let range = base.range(of: " - ") {
            let left = String(base[..<range.lowerBound]).trimmingCharacters(in: .whitespaces)
            let right = String(base[range.upperBound...]).trimmingCharacters(in: .whitespaces)
            if !left.isEmpty, !right.isEmpty { return (left, right) }
        }
        return ("", base)
    }

    private func runAppleScript(_ source: String) throws -> NSAppleEventDescriptor {
        guard let script = NSAppleScript(source: source) else { throw EventError(code: 0) }
        var errorInfo: NSDictionary?
        let result = script.executeAndReturnError(&errorInfo)
        if let errorInfo {
            let num = (errorInfo[NSAppleScript.errorNumber] as? NSNumber)?.intValue ?? 0
            throw EventError(code: num)
        }
        return result
    }

    // MARK: - AppleEvent helpers

    private func code(_ text: String) -> FourCharCode {
        text.utf8.reduce(0) { ($0 << 8) | FourCharCode($1) }
    }

    private func specifier(_ property: String,
                           of container: NSAppleEventDescriptor = .null()) -> NSAppleEventDescriptor {
        let record = NSAppleEventDescriptor.record()
        record.setDescriptor(NSAppleEventDescriptor(typeCode: code("prop")), forKeyword: code("want"))
        record.setDescriptor(NSAppleEventDescriptor(enumCode: code("prop")), forKeyword: code("form"))
        record.setDescriptor(NSAppleEventDescriptor(typeCode: code(property)), forKeyword: code("seld"))
        record.setDescriptor(container, forKeyword: code("from"))
        return record.coerce(toDescriptorType: code("obj "))!
    }

    private func get(_ property: String, of container: NSAppleEventDescriptor = .null(),
                     from player: Player) throws -> NSAppleEventDescriptor {
        let event = NSAppleEventDescriptor(
            eventClass: code("core"), eventID: code("getd"),
            targetDescriptor: NSAppleEventDescriptor(bundleIdentifier: player.bundleID),
            returnID: -1, transactionID: 0)
        event.setParam(specifier(property, of: container), forKeyword: code("----"))
        do {
            let reply = try event.sendEvent(options: [.waitForReply], timeout: 2)
            if let error = reply.paramDescriptor(forKeyword: code("errn"))?.int32Value, error != 0 {
                throw EventError(code: Int(error))
            }
            guard let value = reply.paramDescriptor(forKeyword: code("----")) else { throw EventError(code: 0) }
            return value
        } catch let error as EventError {
            throw error
        } catch {
            throw EventError(code: (error as NSError).code)
        }
    }
}
