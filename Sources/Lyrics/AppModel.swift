import AppKit
import CoreGraphics
import LyricsCore

@MainActor
final class AppModel: ObservableObject {
    enum Phase: Equatable {
        case idle
        case denied(String)
        case loading
        case ready(ChatTimeline)
        case message(String)
    }

    nonisolated static let rotateThemeID = "rotate"
    nonisolated static let defaultRotateSeconds = 15.0

    @Published private(set) var phase: Phase = .idle
    @Published private(set) var track: Track?
    @Published private(set) var features = SongFeatures()
    @Published private(set) var isPlaying = false
    @Published private(set) var offset = LyricOffset.defaultValue
    @Published private(set) var isDemo = false
    @Published private(set) var source: LyricSource?
    @Published private(set) var theme = Theme.messages
    @Published private(set) var artwork: Artwork?
    @Published private(set) var hearing = "Waiting for music"
    /// Active player display name (e.g. "Sonora", "Spotify", "Music").
    @Published private(set) var activePlayerName: String?
    /// 0 calm to 1 intense, judged from the song unless set for it by hand.
    @Published private(set) var punch = 0.35
    /// The hand-set level for this song; negative means automatic.
    @Published private(set) var punchChoice = -1.0
    private(set) var words = WordTrack(lines: [])
    private var lines: [LyricLine] = []
    /// True while the tapping window is open.
    @Published var isTapping = false
    /// True while the Kopi window is in front.
    @Published var isBrowsing = false
    /// True when that window is in front on the display that shows the lyrics, so they step aside.
    @Published var coversLyrics = false
    /// True when the Kopi window cannot be seen, so its previews can rest.
    @Published var windowUnseen = false
    /// True while the screen is locked: nothing on the desktop can be seen.
    @Published var isLocked = false
    /// True while the displays are asleep, when nothing at all can be seen.
    @Published private(set) var isAsleep = false
    /// Displays currently showing a fullscreen Space (native macOS fullscreen).
    @Published var fullscreenSpaceDisplays: Set<CGDirectDisplayID> = []
    /// Displays currently covered by a fullscreen app (native Space or borderless fullscreen window).
    @Published var fullscreenDisplays: Set<CGDirectDisplayID> = []
    /// Map pictures by place name, filled in as they are drawn.
    @Published private(set) var maps: [String: MapScene] = [:]

    private let bridge = PlayerBridge()
    private lazy var sonoraWatcher = SonoraWatcher { [weak self] in self?.poll() }
    let listener = AudioListener()
    private var activePlayer: Player?
    private var playerBundleID: String?
    private var checkedLine = -1
    private var awake: NSObjectProtocol?
    private var statsDate = Date()
    private let lyricsStore = LyricsStore()
    private let featureStore = FeatureStore()
    private var clock = PlaybackClock()
    private var demoStart = Date()
    private var observers: [NSObjectProtocol] = []
    private var timer: Timer?
    private var rotateTimer: Timer?
    private var lastRotatedAt = Date()
    private var rotateIndex = 0
    private var isPolling = false
    private var pollAgain = false
    private var polled = Date.distantPast
    private var logged = (key: "", at: Date.distantPast)
    private var lookups: [Task<Void, Never>] = []
    private var artworkCache: [String: Artwork] = [:]
    private var artworkCacheOrder: [String] = []
    private var idleSince: Date?

    func isRotateMode() -> Bool {
        let saved = UserDefaults.standard.string(forKey: "theme") ?? ""
        return saved == Self.rotateThemeID
    }

    var rotateInterval: Double {
        let value = UserDefaults.standard.double(forKey: "rotateSeconds")
        return value >= 5 ? value : Self.defaultRotateSeconds
    }

    func isDisplayInFullscreen(_ screen: NSScreen?) -> Bool {
        guard UserDefaults.standard.object(forKey: "hideInFullscreen") as? Bool ?? true,
              let number = screen?.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber
        else { return false }
        return fullscreenDisplays.contains(CGDirectDisplayID(number.uint32Value))
    }

    func isDisplayInNativeFullscreenSpace(_ screen: NSScreen?) -> Bool {
        guard UserDefaults.standard.object(forKey: "hideInFullscreen") as? Bool ?? true,
              let number = screen?.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber
        else { return false }
        return fullscreenSpaceDisplays.contains(CGDirectDisplayID(number.uint32Value))
    }

    func start() {
        guard timer == nil else { return }
        if UserDefaults.standard.string(forKey: "theme") == nil {
            UserDefaults.standard.set("", forKey: "theme")
        }
        // Start on a real theme immediately while in Rotate mode.
        if isRotateMode() {
            rotateIndex = Int.random(in: 0..<Theme.allCases.count)
            theme = Theme.allCases[rotateIndex]
            lastRotatedAt = Date()
        } else {
            chooseTheme()
        }

        let timer = Timer(timeInterval: 0.5, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
        // Lets macOS wake for this together with other work.
        timer.tolerance = 0.1
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer

        let rotTimer = Timer(timeInterval: 1.0, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tickRotation() }
        }
        rotTimer.tolerance = 0.2
        RunLoop.main.add(rotTimer, forMode: .common)
        self.rotateTimer = rotTimer

        let workspace = NSWorkspace.shared.notificationCenter
        for (name, asleep) in [(NSWorkspace.screensDidSleepNotification, true),
                               (NSWorkspace.screensDidWakeNotification, false)] {
            observers.append(workspace.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.isAsleep = asleep }
            })
        }
        // React immediately to compatible players' distributed notifications.
        for name in Player.notificationNames {
            observers.append(DistributedNotificationCenter.default().addObserver(
                forName: Notification.Name(name), object: nil, queue: .main) { [weak self] note in
                    MainActor.assumeIsolated {
                        guard let self else { return }
                        if name == "com.swinsian.Swinsian-Track-Playing",
                           let path = note.userInfo?["thumbnailPath"] as? String {
                            Task {
                                await self.bridge.updateSwinsianArtwork(path)
                                await MainActor.run { self.poll() }
                            }
                            return
                        }
                        self.poll()
                    }
                })
        }
        sonoraWatcher.start()
        poll()
    }

    func stop() {
        timer?.invalidate()
        timer = nil
        rotateTimer?.invalidate()
        rotateTimer = nil
        sonoraWatcher.stop()
        listener.follow(nil)
        keepScreenAwake(false)
        let ws = NSWorkspace.shared.notificationCenter
        let dist = DistributedNotificationCenter.default()
        for observer in observers {
            ws.removeObserver(observer)
            dist.removeObserver(observer)
        }
        observers = []
    }

    /// Advances the active style periodically while in Rotate mode and playing.
    /// Never writes to or leaves `"rotate"` mode on its own.
    private func tickRotation() {
        guard isRotateMode(), isPlaying, !isAsleep else { return }
        if Date().timeIntervalSince(lastRotatedAt) >= rotateInterval {
            advanceRotation()
        }
    }

    func advanceRotation() {
        guard isRotateMode() else { return }
        let all = Theme.allCases
        guard all.count > 1 else { return }
        rotateIndex = (rotateIndex + 1) % all.count
        let next = all[rotateIndex]
        lastRotatedAt = Date()
        if theme != next {
            theme = next
            SyncLog.write("rotate: \(next.rawValue)")
            if case .ready(let timeline) = phase { draw(timeline) }
        }
    }

    /// Where the song is at `date`, including the timing correction.
    func position(at date: Date) -> Double {
        if isDemo {
            return max(0, date.timeIntervalSince(demoStart)).truncatingRemainder(dividingBy: Demo.duration)
        }
        return clock.position(at: date) + offset
    }

    /// Positive values show the lyrics earlier. Saved both as the sticky default and for this song.
    func setOffset(_ value: Double) {
        let clean = LyricOffset.normalized(value)
        offset = clean
        guard !isDemo else { return }
        UserDefaults.standard.set(clean, forKey: "defaultOffset")
        if let track {
            UserDefaults.standard.set(clean, forKey: "offset.\(track.id)")
        }
        SyncLog.write(String(format: "offset set to %+.1f (default & %@)", clean, track?.id ?? "none"))
    }

    func setDemo(_ on: Bool) {
        clear(to: .idle)
        isDemo = on
        listener.follow(nil)
        checkedLine = -1
        guard on else { return poll() }
        track = Demo.track
        features = Demo.features
        offset = 0
        demoStart = Date()
        isPlaying = true
        show(Demo.lines)
    }

    func setPunch(_ value: Double) {
        guard let track else { return }
        UserDefaults.standard.set(value, forKey: "punch.\(track.id)")
        chooseIntensity()
    }

    private func chooseIntensity() {
        punchChoice = track.flatMap { UserDefaults.standard.object(forKey: "punch.\($0.id)") as? Double } ?? -1
        let next = punchChoice >= 0 ? punchChoice : Intensity.of(features: features, lines: lines)
        if punch != next {
            punch = next
            SyncLog.write(String(format: "%@ intensity=%.2f %@", track?.id ?? "", next, Intensity.name(next)))
        }
    }

    /// Applies the chosen theme, keeps rotating in Rotate mode, or picks one for this song in Automatic.
    func chooseTheme() {
        chooseIntensity()
        let saved = UserDefaults.standard.string(forKey: "theme") ?? ""
        if saved == Self.rotateThemeID {
            // Stay in Rotate mode and keep the current rotated theme (never reset to Automatic or Messages).
            if let idx = Theme.allCases.firstIndex(of: theme) {
                rotateIndex = idx
            } else {
                rotateIndex = 0
                theme = Theme.allCases[0]
            }
        } else if let chosen = Theme(rawValue: saved) {
            if theme != chosen { theme = chosen }
        } else {
            // Empty string explicitly means "Automatic" (song-reactive style).
            let next = Theme.automatic(features: features, lines: lines)
            if theme != next { theme = next }
        }
        if case .ready(let timeline) = phase { draw(timeline) }
    }

    private func show(_ found: [LyricLine]) {
        let newLines = LineTidy.prepare(found)
        lines = newLines
        words = WordTrack(lines: newLines)
        chooseTheme()
        let timeline = ChatTimeline(lines: newLines)
        phase = .ready(timeline)
        draw(timeline)
    }

    /// The map pictures being drawn, and their places.
    private var drawing: Task<Void, Never>?
    private var drawingNames: [String] = []

    /// Prepares map pictures ahead of the lines that need them.
    private func draw(_ timeline: ChatTimeline) {
        // Only Messages shows these cards.
        guard theme == .messages, UserDefaults.standard.object(forKey: "showMaps") as? Bool ?? true else { return }
        let places = timeline.bubbles.compactMap(\.place)
        // Pictures from earlier songs are let go; each is a few megabytes.
        let names = Set(places.map(\.name))
        if maps.keys.contains(where: { !names.contains($0) }) { maps = maps.filter { names.contains($0.key) } }
        let wanted = places.filter { maps[$0.name] == nil }
        guard !wanted.isEmpty, wanted.map(\.name) != drawingNames else { return }
        drawing?.cancel()
        drawingNames = wanted.map(\.name)
        drawing = Task {
            // In song order, so each is ready before its line arrives.
            for place in wanted where !Task.isCancelled && maps[place.name] == nil {
                if let scene = await MapScene.make(for: place), !Task.isCancelled { maps[place.name] = scene }
            }
            // A picture that failed may be asked for again.
            if !Task.isCancelled { drawingNames = [] }
        }
    }

    /// Every half second while music plays; every 1.9 seconds otherwise.
    /// During a short idle grace period right after playback, poll quickly to catch track hand-offs.
    private func tick() {
        let fastGrace = idleSince != nil
        if isPlaying || fastGrace || Date().timeIntervalSince(polled) >= 1.9 { poll() }
    }

    func poll() {
        guard !isDemo else { return }
        sonoraWatcher.ensureRunning()
        // One question at a time; remember that another was wanted.
        guard !isPolling else { pollAgain = true; return }
        isPolling = true
        polled = Date()
        Task {
            let state = await bridge.read()
            isPolling = false
            if !isDemo { apply(state) }
            listen()
            if pollAgain { pollAgain = false; poll() }
        }
    }

    private func apply(_ state: PlayerState) {
        switch state {
        case .unanswered:
            break
        case .idle:
            // If a player momentarily reports stopped between tracks (song end or manual skip) while still running,
            // give it a brief grace window so we don't flash back to the default wallpaper.
            if isPlaying, let activePlayer, activePlayer.isRunning {
                let since = idleSince ?? Date()
                idleSince = since
                if Date().timeIntervalSince(since) < 1.2 {
                    return
                }
            }
            idleSince = nil
            clear(to: .idle)
        case .denied(let player):
            idleSince = nil
            clear(to: .denied(player.rawValue))
        case .playing(let playback):
            idleSince = nil
            activePlayer = playback.player
            playerBundleID = playback.bundleID
            if activePlayerName != playback.player.rawValue { activePlayerName = playback.player.rawValue }

            let changed = track?.id != playback.track.id
            let drift = clock.report(position: playback.position, at: playback.measuredAt,
                                     playing: playback.isPlaying, reset: changed,
                                     coarse: playback.isCoarsePosition)
            if changed {
                load(playback.track, player: playback.player, playing: playback.isPlaying,
                     localArtworkPath: playback.localArtworkPath)
            } else if isPlaying != playback.isPlaying {
                isPlaying = playback.isPlaying
                if playback.isPlaying && isRotateMode() {
                    lastRotatedAt = Date()
                }
            }
            // Written on a change or a real jump, and otherwise every ten seconds, to spare the disk.
            let key = "\(playback.track.id) \(playback.isPlaying)"
            let jumpThreshold = playback.isCoarsePosition ? PlaybackClock.coarseSnapThreshold : 0.1
            if key != logged.key || abs(drift) > jumpThreshold || Date().timeIntervalSince(logged.at) >= 10 {
                logged = (key, Date())
                SyncLog.write(String(format: "%@ pos=%.2f drift=%+.3f roundTrip=%.3f offset=%+.1f %@",
                                     playback.track.id, playback.position, changed ? 0 : drift,
                                     playback.roundTrip, offset, playback.isPlaying ? "playing" : "paused"))
            }
        }
    }

    /// Starts, stops and reports on listening. Runs with every player reading.
    func listen() {
        keepScreenAwake(UserDefaults.standard.bool(forKey: "keepAwake") && isPlaying)
        let wanted = UserDefaults.standard.object(forKey: "listen") as? Bool ?? true
        listener.follow(wanted && isPlaying && !isDemo ? playerBundleID : nil)
        let status = !wanted ? "Off" : !isPlaying || isDemo ? "Waiting for music"
            : listener.pulse(at: Date()) != nil ? "Hearing beats" : "No beat heard, using tempo"
        if hearing != status { hearing = status }
        guard wanted, isPlaying, !isDemo else { return }
        measureLine()
        if Date().timeIntervalSince(statsDate) >= 10 {
            statsDate = Date()
            let stats = listener.takeStats()
            SyncLog.write(String(format: "audio: beats=%d peak=%.3f", stats.beats, stats.peak))
        }
    }

    private func keepScreenAwake(_ on: Bool) {
        if on, awake == nil {
            awake = ProcessInfo.processInfo.beginActivity(options: .idleDisplaySleepDisabled,
                                                          reason: "Showing lyrics while music plays")
        } else if !on, let held = awake {
            ProcessInfo.processInfo.endActivity(held)
            awake = nil
        }
    }

    /// The lines in the player's own time, with the timing correction built in, ready for tapping.
    var lyricLines: [LyricLine] { isDemo ? lines : lines.map { $0.moved(by: -offset) } }

    /// Where the player is now, without the timing nudge.
    var songPosition: Double { position(at: Date()) - (isDemo ? 0 : offset) }

    private var followedPlayer: Player? {
        if let activePlayer { return activePlayer }
        return track.flatMap { Player.from(trackID: $0.id) }
    }

    func control(_ command: PlayerCommand) {
        guard let player = followedPlayer, !isDemo else { return }
        Task {
            await bridge.send(command, to: player)
            poll()
        }
    }

    func restartSong() {
        seek(to: 0)
    }

    func seek(to seconds: Double) {
        guard let player = followedPlayer, let track, !isDemo else { return }
        let clamped = min(max(0, seconds), max(0, track.duration))
        clock.report(position: clamped, at: Date(), playing: isPlaying, reset: true, coarse: false)
        SyncLog.write(String(format: "seek -> %.1fs (%@)", clamped, player.rawValue))
        Task {
            await bridge.seek(to: clamped, on: player)
            poll()
        }
    }

    /// Keeps tapped timing for this song and shows it at once.
    func saveTiming(_ timed: [LyricLine]) {
        guard let track, !isDemo else { return }
        do {
            try TimingStore().save(timed, for: track)
        } catch {
            SyncLog.write("timing: could not save \(error.localizedDescription)")
            return
        }
        // The taps already include any correction.
        setOffset(0)
        source = .tapped
        checkedLine = -1
        show(timed)
    }

    /// Loads this song's lyrics again after the word timing setting changes.
    func reload() {
        guard let track, !isDemo, let player = followedPlayer else { return }
        load(track, player: player, playing: isPlaying, localArtworkPath: nil)
    }

    func removeTiming() {
        guard let track, let player = followedPlayer else { return }
        TimingStore().remove(for: track)
        load(track, player: player, playing: isPlaying, localArtworkPath: nil)
    }

    /// Forgets the saved answer for this song and asks the sources again.
    func lookAgain() {
        guard let track, !isDemo, let player = followedPlayer else { return }
        LyricsStore().forget(track)
        load(track, player: player, playing: isPlaying, localArtworkPath: nil)
    }

    /// Measurement only: how far the nearest heard onset is from where a lyric line should start.
    private func measureLine() {
        guard case .ready(let timeline) = phase else { return }
        let now = position(at: Date())
        // Look back once the window around the line's start has fully passed.
        guard let bubble = timeline.visible(at: now - 0.7, limit: 1).first, bubble.id != checkedLine,
              now - bubble.line.start < 1.5 else { return }
        checkedLine = bubble.id
        let expected = Date().addingTimeInterval(bubble.line.start - now)
        if let delay = listener.voiceDelay(near: expected) {
            SyncLog.write(String(format: "%@ line=%d onsetDelay=%+.2f", track?.id ?? "", bubble.id, delay))
        }
    }

    private func cacheArtwork(_ found: Artwork, for trackID: String) {
        artworkCache[trackID] = found
        artworkCacheOrder.removeAll { $0 == trackID }
        artworkCacheOrder.append(trackID)
        while artworkCacheOrder.count > 12 {
            let evicted = artworkCacheOrder.removeFirst()
            artworkCache.removeValue(forKey: evicted)
        }
    }

    private func clear(to newPhase: Phase) {
        lookups.forEach { $0.cancel() }
        lookups = []
        drawing?.cancel()
        drawingNames = []
        if track != nil { track = nil }
        if source != nil { source = nil }
        activePlayer = nil
        playerBundleID = nil
        if activePlayerName != nil { activePlayerName = nil }
        lines = []
        words = WordTrack(lines: [])
        artwork = nil
        SongStyle.albumAccent = nil
        if isPlaying { isPlaying = false }
        if phase != newPhase { phase = newPhase }
    }

    /// Loads a new track while keeping the previous cover artwork on screen until the new one is ready,
    /// and never flipping `isPlaying` off during a track change or manual skip.
    private func load(_ newTrack: Track, player: Player, playing: Bool, localArtworkPath: String?) {
        lookups.forEach { $0.cancel() }
        lookups = []
        drawing?.cancel()
        drawingNames = []
        lines = []
        words = WordTrack(lines: [])
        if source != nil { source = nil }
        track = newTrack
        checkedLine = -1
        features = SongFeatures()

        // Stick with the user's saved offset for this song or the sticky default (0.1 s earlier).
        let defaults = UserDefaults.standard
        let savedOffset = (defaults.object(forKey: "offset.\(newTrack.id)") as? Double)
            ?? (defaults.object(forKey: "defaultOffset") as? Double)
            ?? LyricOffset.defaultValue
        offset = LyricOffset.normalized(savedOffset)

        // Update playing state directly without clearing through false on transitions.
        if isPlaying != playing { isPlaying = playing }
        phase = .loading

        // Use prefetched artwork immediately if available; otherwise keep showing the previous cover
        // until the new cover finishes loading so the wallpaper never flashes back to default.
        let cachedCover = artworkCache[newTrack.id]
        if let cachedCover {
            SongStyle.albumAccent = cachedCover.accent
            artwork = cachedCover
        }

        lookups = [
            Task { [bridge] in
                if cachedCover != nil { return }
                var found: Artwork?
                if let address = newTrack.artworkURL {
                    found = await Artwork.load(address)
                } else if player == .music, let data = await bridge.musicCover() {
                    found = Artwork.make(data)
                } else if let localArtworkPath {
                    found = Artwork.loadFile(localArtworkPath)
                }
                guard !Task.isCancelled else { return }
                if let found {
                    cacheArtwork(found, for: newTrack.id)
                    SongStyle.albumAccent = found.accent
                    artwork = found
                } else if artwork == nil {
                    SongStyle.albumAccent = nil
                }
                // Note: if artwork fetch transiently failed during song transition, keep the existing
                // cover rather than flashing the default wallpaper.
            },
            Task { [weak self, bridge, lyricsStore] in
                let sonoraFallback: (@Sendable () async -> String?)? = player == .sonora
                    ? { @Sendable in await bridge.sonoraLyrics() } : nil
                while !Task.isCancelled {
                    do {
                        let result = try await lyricsStore.lyrics(
                            for: newTrack, useTapped: UserDefaults.standard.bool(forKey: "wordTiming"),
                            sonoraFallback: sonoraFallback,
                            early: { [weak self] lines, from in
                                guard let self, !Task.isCancelled else { return }
                                self.source = from
                                self.show(lines)
                                SyncLog.write("\(newTrack.id) lyrics=\(from.rawValue) lines=\(lines.count) early")
                            })
                        guard let self, !Task.isCancelled else { return }
                        switch result {
                        case .synced(let lines, let from):
                            self.source = from
                            self.show(lines)
                            SyncLog.write("\(newTrack.id) lyrics=\(from.rawValue) lines=\(lines.count)")
                        case .untimed: self.phase = .message("This song's lyrics are not timed")
                        case .instrumental: self.phase = .message("Instrumental")
                        case .notFound: self.phase = .message("No lyrics found")
                        }
                        return
                    } catch {
                        guard let self, !Task.isCancelled else { return }
                        self.phase = .message("Can't reach the lyrics service, retrying")
                        try? await Task.sleep(for: .seconds(10))
                    }
                }
            },
            Task { [bridge, lyricsStore, featureStore] in
                // Give the current song's own lookups a head start.
                try? await Task.sleep(for: .seconds(2))
                guard !Task.isCancelled, player == .music || player == .sonora,
                      let next = await bridge.upcoming(player) else { return }
                // Prefetch cover art so track ends and skips transition with zero wallpaper flash.
                if let url = next.artworkURL, artworkCache[next.id] == nil,
                   let cover = await Artwork.load(url), !Task.isCancelled {
                    cacheArtwork(cover, for: next.id)
                }
                _ = try? await lyricsStore.lyrics(for: next)
                _ = await featureStore.features(for: next)
                SyncLog.write("\(next.id) fetched early")
            },
            Task { [featureStore] in
                let found = await featureStore.features(for: newTrack)
                if !Task.isCancelled {
                    features = found
                    chooseTheme()
                }
            },
        ]
    }
}
