import SwiftUI
import LyricsCore

/// What each style is, for the gallery.
struct StyleInfo: Identifiable {
    var theme: Theme?
    var customID: String?
    var id: String { customID ?? theme?.rawValue ?? "" }
    var name: String
    var blurb: String
    var colors: [Color]

    static let all: [StyleInfo] = [
        StyleInfo(theme: nil, customID: AppModel.rotateThemeID, name: "Rotate",
                  blurb: "Cycles smoothly through all styles on both wallpaper and lock screen.",
                  colors: [Color(red: 0.03, green: 0.02, blue: 0.08), Color(red: 0.34, green: 0.16, blue: 0.62), Color(red: 0.92, green: 0.55, blue: 0.85)]),
        StyleInfo(theme: .messages, name: "Messages",
                  blurb: "The song as a conversation, with map cards for lines about places.",
                  colors: [Color(red: 0.012, green: 0.035, blue: 0.09), Color(red: 0.09, green: 0.28, blue: 0.62), Color(red: 0.55, green: 0.76, blue: 1.0)]),
        StyleInfo(theme: .river, name: "Lotus river",
                  blurb: "Words surface on lotus leaves along a painted river, with a small frog hopping after them.",
                  colors: [Color(red: 0.03, green: 0.09, blue: 0.08), Color(red: 0.25, green: 0.43, blue: 0.4), Color(red: 0.86, green: 0.8, blue: 0.6)]),
        StyleInfo(theme: .constellation, name: "Constellation",
                  blurb: "Every word becomes a star, joined as the line is sung.",
                  colors: [Color(red: 0.006, green: 0.01, blue: 0.04), Color(red: 0.13, green: 0.13, blue: 0.45), Color(red: 0.55, green: 0.5, blue: 0.95)]),
        StyleInfo(theme: .flight, name: "Fly-through",
                  blurb: "The camera flies through solid lettering while shapes tumble past.",
                  colors: [Color(red: 0.012, green: 0.01, blue: 0.045), Color(red: 0.17, green: 0.12, blue: 0.5), Color(red: 0.5, green: 0.85, blue: 1)]),
        StyleInfo(theme: .orbit, name: "Orbit",
                  blurb: "The word sits inside a turning globe while earlier words circle it.",
                  colors: [Color(red: 0.006, green: 0.028, blue: 0.04), Color(red: 0.04, green: 0.28, blue: 0.34), Color(red: 0.55, green: 0.95, blue: 0.9)]),
        StyleInfo(theme: .cut, name: "Cut sheet",
                  blurb: "Blocks of color slam in, one for every word, and each new phrase wipes the last away.",
                  colors: [Color(red: 0.07, green: 0.02, blue: 0.03), Color(red: 0.85, green: 0.2, blue: 0.16), Color(red: 0.97, green: 0.93, blue: 0.9)]),
        StyleInfo(theme: .rings, name: "Ring around",
                  blurb: "Rings of lettering turn to bring each word to the top as it is sung.",
                  colors: [Color(red: 0.025, green: 0.012, blue: 0.06), Color(red: 0.23, green: 0.12, blue: 0.46), Color(red: 1.0, green: 0.74, blue: 0.4)]),
        StyleInfo(theme: .lens, name: "Lens stack",
                  blurb: "Three words bulging through a lens, with icons beside them.",
                  colors: [Color(red: 0.02, green: 0.008, blue: 0.012), Color(red: 0.28, green: 0.07, blue: 0.14), Color(red: 0.85, green: 0.45, blue: 0.55)]),
        StyleInfo(theme: .wall, name: "Word wall",
                  blurb: "Words land one by one on a wall that drifts in 3D.",
                  colors: [Color(red: 0.012, green: 0.03, blue: 0.06), Color(red: 0.07, green: 0.25, blue: 0.4), Color(red: 0.95, green: 0.65, blue: 0.4)]),
        StyleInfo(theme: .walk, name: "Map walk",
                  blurb: "A walk north through real streets, one stride for every line.",
                  colors: [Color(red: 0.02, green: 0.035, blue: 0.065), Color(red: 0.14, green: 0.24, blue: 0.35), Color(red: 0.9, green: 0.75, blue: 0.5)]),
        StyleInfo(theme: nil, name: "Automatic",
                  blurb: "Chooses a style from each song's words, energy and pace.",
                  colors: [Color(red: 0.008, green: 0.055, blue: 0.05), Color(red: 0.05, green: 0.4, blue: 0.3), Color(red: 0.75, green: 0.92, blue: 0.5)]),
    ]
}

/// A style playing the practice song.
struct StylePreview: View {
    var theme: Theme
    var time: Double
    var maps: [String: MapScene]
    var scale = 1.0
    /// Show messages scattered, as the full-screen layout does.
    var playful = false
    /// Space under a column of messages, as a fraction of the height.
    var lift = 0.02
    /// The playing song, shown in place of the practice lines.
    var live: Live?

    struct Live {
        var track: Track?
        var timeline: ChatTimeline
        var words: WordTrack
        var tempo: Double?
        var punch: Double
    }

    @Environment(\.accessibilityReduceMotion) private var still

    // Read once: previews redraw many times a second.
    private static let practice = (timeline: ChatTimeline(lines: Demo.lines), words: WordTrack(lines: Demo.lines))

    var body: some View {
        let flag = { (key: String) in UserDefaults.standard.object(forKey: key) as? Bool ?? true }
        let accent = Style.matchSong ? SongStyle.accent(live?.track ?? Demo.track)
            : Style.custom("accentHex") ?? SongStyle.accent(live?.track ?? Demo.track)
        switch theme {
        case .messages:
            ChatThreadView(track: live?.track ?? Demo.track, features: Demo.features,
                           phase: .ready(live?.timeline ?? Self.practice.timeline), time: time, overlay: true,
                           wordByWord: flag("wordByWord"), maps: maps, showMaps: flag("showMaps") && !still,
                           textSize: 17 * scale, lift: lift, fades: false, edge: .center,
                           wordEffects: flag("wordEffects") && !still, cameraMotion: flag("cameraMotion") && !still,
                           punch: still ? 0 : live?.punch ?? 0.7, playful: playful)
                .environment(\.colorScheme, .dark)
        default:
            ThemeScene(theme: theme, words: live?.words ?? Self.practice.words,
                       timeline: live?.timeline ?? Self.practice.timeline,
                       accent: accent, tempo: live?.tempo ?? 100, time: time,
                       punch: live?.punch ?? 0.75)
        }
    }
}

/// The main window: one full stage playing the chosen style, with everything else floating on it.
/// Styles sit in a dock, the playing song under that, and Look, Settings and This song open as a
/// panel at the side, so every change is seen full size as it is made.
struct GalleryView: View {
    @ObservedObject var model: AppModel
    let surfaces: Surfaces

    @AppStorage("theme") private var selected = ""
    @AppStorage("pinned") private var pinned = ""
    @AppStorage("hidden") private var hidden = false
    /// Set once the first-run tour has been seen.
    @AppStorage("welcomed") private var welcomed = false
    @AppStorage("mode") private var mode = DisplayMode.overlay.rawValue
    @AppStorage("coverWallpaper") private var coverWallpaper = false
    @AppStorage("layout") private var layout = OverlaySide.playful.rawValue
    @AppStorage("textSize") private var textSize = BubbleSize.medium.rawValue
    // Watched so the screen redraws when the look changes.
    @AppStorage("font") private var font = ""
    @AppStorage("matchSong") private var matchSong = true
    @AppStorage("accentHex") private var accentHex = ""
    @AppStorage("sentHex") private var sentHex = ""
    @AppStorage("receivedHex") private var receivedHex = ""
    @AppStorage("wordByWord") private var wordByWord = true
    @AppStorage("wordEffects") private var wordEffects = true
    @AppStorage("showMaps") private var showMaps = true
    @AppStorage("cameraMotion") private var cameraMotion = true

    @State private var page: Page
    @State private var maps: [String: MapScene] = [:]
    @State private var opened = Date()
    /// Stands in when pages are drawn without the running app, as in snapshots.
    @State private var previewKeys: HotKeys? = AppDelegate.current == nil ? HotKeys() : nil
    @Environment(\.accessibilityReduceMotion) private var still

    init(model: AppModel, surfaces: Surfaces, page: Page = .styles) {
        self.model = model
        self.surfaces = surfaces
        _page = State(initialValue: page)
    }

    private var info: StyleInfo { StyleInfo.all.first { $0.id == selected } ?? StyleInfo.all[0] }

    /// Room the side panel takes, so the dock stays centred on what is still in view.
    private var panelRoom: CGFloat { page == .styles ? 0 : 356 }

    var body: some View {
        ZStack {
            stage
            // Just enough shade at the top and bottom for the floating controls to read.
            LinearGradient(stops: [.init(color: .black.opacity(0.45), location: 0), .init(color: .clear, location: 0.14),
                                   .init(color: .clear, location: 0.7), .init(color: .black.opacity(0.6), location: 1)],
                           startPoint: .top, endPoint: .bottom)
                .allowsHitTesting(false)
            VStack(spacing: 10) {
                topRow
                if model.coversLyrics, model.isPlaying, !model.isDemo, !hidden, mode == DisplayMode.overlay.rawValue { steppedAside }
                Spacer(minLength: 0)
                dock
                nowPlaying
            }
            .padding(.top, 10).padding(.bottom, 16).padding(.horizontal, 16)
            .padding(.trailing, panelRoom)
            if page != .styles {
                Inspector(page: page, model: model, surfaces: surfaces, keys: previewKeys) { open(.styles) }
                    .frame(maxWidth: .infinity, alignment: .trailing)
                    .padding(.top, 54).padding([.trailing, .bottom], 16)
                    // Grows out of the buttons that opened it.
                    .transition(still ? .opacity : .scale(scale: 0.96, anchor: .topTrailing).combined(with: .opacity))
            }
            if !welcomed {
                Welcome(model: model, maps: maps) {
                    withAnimation(.easeOut(duration: 0.25)) { welcomed = true }
                }
                .transition(.opacity)
            }
        }
        .background(Color.black)
        .ignoresSafeArea()
        .frame(minWidth: 940, minHeight: 640)
        .preferredColorScheme(.dark)
        // Up and down, or left and right, move through the styles at once, with no animation.
        .background {
            Group {
                Button("Previous style") { step(-1) }.keyboardShortcut(.leftArrow, modifiers: [])
                    .disabled(page != .styles)
                Button("Next style") { step(1) }.keyboardShortcut(.rightArrow, modifiers: [])
                    .disabled(page != .styles)
                // Space plays and pauses, as in a music app.
                Button("Play or pause") { model.control(.playPause) }
                    .keyboardShortcut(.space, modifiers: [])
                    .disabled(model.track == nil || model.isDemo)
            }
            .opacity(0).accessibilityHidden(true)
            .disabled(!welcomed)
        }
        .onReceive(NotificationCenter.default.publisher(for: .showKopiPage)) { note in
            if let wanted = note.object as? Page { open(wanted) }
        }
        .task {
            for place in ChatTimeline(lines: Demo.lines).bubbles.compactMap(\.place) + [Places.opening].compactMap({ $0 })
            where maps[place.name] == nil {
                maps[place.name] = await MapScene.make(for: place)
            }
        }
    }

    private func open(_ wanted: Page) {
        withAnimation(still ? .easeOut(duration: 0.15) : .spring(response: 0.28, dampingFraction: 1)) { page = wanted }
    }

    // MARK: - The stage

    private var playing: StylePreview.Live? {
        guard !model.isDemo, case .ready(let timeline) = model.phase else { return nil }
        return StylePreview.Live(track: model.track, timeline: timeline, words: model.words,
                                 tempo: model.features.tempo, punch: model.punch)
    }

    private var stage: some View {
        ZStack {
            // Lit in the style's colors, for the styles that draw on nothing. Plain gradients: a
            // blurred scene this large is slow to rebuild at every switch.
            info.colors[0]
            RadialGradient(colors: [info.colors[1].opacity(0.85), .clear],
                           center: UnitPoint(x: 0.7, y: 0.36), startRadius: 0, endRadius: 620)
            RadialGradient(colors: [info.colors[2].opacity(0.4), .clear],
                           center: UnitPoint(x: 0.9, y: 0.3), startRadius: 0, endRadius: 300)
            Grain().opacity(0.16)
            if coverWallpaper, let cover = model.artwork?.image {
                CoverWallpaper(cover: cover, time: 0)
            }
            // Rests while another window is in front, when the real lyrics are drawing.
            TimelineView(.animation(minimumInterval: 1.0 / 20, paused: model.windowUnseen || model.isAsleep
                                    || (AppDelegate.current != nil && !model.isBrowsing))) { context in
                let elapsed = context.date.timeIntervalSince(opened)
                // Automatic shows each style in turn.
                let theme = info.theme ?? Theme.allCases[Int(elapsed / 6) % Theme.allCases.count]
                let playful = layout == OverlaySide.playful.rawValue
                // The song that is playing, once its lyrics are in; the practice song otherwise.
                let live = playing
                StylePreview(theme: theme,
                             time: live == nil ? elapsed.truncatingRemainder(dividingBy: Demo.duration)
                                 : model.position(at: context.date),
                             maps: live == nil ? maps : model.maps,
                             scale: textSize / BubbleSize.medium.rawValue * (playful ? 0.8 : 1.15),
                             playful: playful, lift: 0.28, live: live)
                    .id("\(font)\(matchSong)\(accentHex)\(sentHex)\(receivedHex)\(wordByWord)\(wordEffects)\(showMaps)\(cameraMotion)\(layout)")
            }
            .padding(.trailing, panelRoom)
        }
    }

    // MARK: - Floating controls

    private var topRow: some View {
        HStack(spacing: 10) {
            HStack(spacing: 8) {
                Text(info.name).font(.system(size: 13, weight: .semibold))
                if info.theme != nil {
                    Button { togglePin(info.id) } label: {
                        Image(systemName: isPinned(info.id) ? "pin.fill" : "pin").font(.system(size: 11))
                            .frame(width: 24, height: 24)
                            .background(Circle().fill(Color.white.opacity(isPinned(info.id) ? 0.22 : 0)))
                            .contentShape(Circle())
                    }
                    .buttonStyle(PressStyle())
                    .help("Keep this style first in the menu bar")
                    .accessibilityLabel(isPinned(info.id) ? "Unpin this style" : "Pin this style")
                }
            }
            .padding(.leading, 14).padding(.trailing, 6).frame(height: 34)
            .glass(Capsule())
            .help(info.blurb)
            Spacer(minLength: 0)
            HStack(spacing: 2) {
                ForEach([Page.look, .settings, .song], id: \.self) { item in
                    let on = page == item
                    Button { open(on ? .styles : item) } label: {
                        Text(item.rawValue).font(.system(size: 12, weight: .semibold)).fixedSize()
                            .foregroundStyle(on ? Color.black : Color.white)
                            .padding(.horizontal, 12).frame(height: 28)
                            .background(Capsule().fill(Color.white.opacity(on ? 0.92 : 0)))
                            .contentShape(Capsule())
                    }
                    .buttonStyle(PressStyle())
                    .accessibilityAddTraits(on ? .isSelected : [])
                }
            }
            .padding(3)
            .glass(Capsule())
        }
        // Clear of the window's own buttons; the panel's side is kept free below this row.
        .padding(.leading, 70)
        .padding(.trailing, -panelRoom)
    }

    /// Says why nothing is on the desktop just now.
    private var steppedAside: some View {
        HStack(spacing: 10) {
            Image(systemName: "macwindow.on.rectangle")
            Text("Your lyrics are playing. Switch to another window to see them.")
                .font(.system(size: 12, weight: .semibold))
            Button("Show me") { NSApp.hide(nil) }.buttonStyle(KopiButton(strong: true))
        }
        .padding(.leading, 14).padding(.trailing, 6).frame(height: 40)
        .background(Capsule().fill(Color.black.opacity(0.45)))
        .glass(Capsule())
    }

    private var dock: some View {
        HStack(spacing: 4) {
            ForEach(StyleInfo.all) { style in
                let on = selected == style.id
                Button { choose(style) } label: {
                    Image(systemName: MenuPanel.symbol(style.theme)).font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(on ? Color.black : Color.white)
                        .frame(width: 44, height: 36)
                        .background(RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .fill(Color.white.opacity(on ? 0.94 : 0.08)))
                        .overlay(alignment: .bottom) {
                            if isPinned(style.id) {
                                Circle().fill(on ? Color.black : Color.white).frame(width: 3, height: 3).padding(.bottom, 3)
                            }
                        }
                        .contentShape(Rectangle())
                }
                .buttonStyle(PressStyle())
                .help(style.name)
                .accessibilityLabel(style.name)
                .accessibilityAddTraits(on ? .isSelected : [])
                .contextMenu {
                    if style.theme != nil {
                        Button(isPinned(style.id) ? "Unpin from menu bar" : "Pin in menu bar") { togglePin(style.id) }
                    }
                }
            }
        }
        .padding(6)
        .glass(RoundedRectangle(cornerRadius: 16, style: .continuous))
    }

    private var nowPlaying: some View {
        HStack(spacing: 10) {
            CoverThumb(image: model.artwork?.image)
            VStack(alignment: .leading, spacing: 1) {
                Text(model.track?.title ?? "Nothing playing").font(.system(size: 12, weight: .semibold)).lineLimit(1)
                Text(model.track?.artist ?? "Play a song to begin")
                    .font(.system(size: 11)).foregroundStyle(.white.opacity(0.7)).lineLimit(1)
            }
            .frame(width: 170, alignment: .leading)
            PlayerControls(model: model)
            PlayerDots(model: model)
            activeButton
        }
        .padding(.leading, 6).padding(.trailing, 6).frame(height: 46)
        .glass(Capsule())
    }

    /// Turns the lyrics on and off.
    private var activeButton: some View {
        Button { hidden.toggle(); surfaces.refresh() } label: {
            Image(systemName: "power").font(.system(size: 13, weight: .bold))
            .frame(width: 44, height: 34)
            // White when on, like the other filled controls.
            .foregroundStyle(hidden ? Color.white : Color.black)
            .background(Capsule().fill(Color.white.opacity(hidden ? 0.1 : 0.92)))
            .contentShape(Capsule())
        }
        .buttonStyle(PressStyle())
        .help(hidden ? "Click to show the lyrics" : "Click to hide the lyrics")
        .accessibilityLabel(hidden ? "Lyrics off" : "Lyrics on")
    }

    // MARK: - Choosing

    private func choose(_ style: StyleInfo) {
        selected = style.id
        opened = Date()
        model.chooseTheme()
    }

    private func step(_ by: Int) {
        let index = StyleInfo.all.firstIndex { $0.id == selected } ?? 0
        choose(StyleInfo.all[(index + by + StyleInfo.all.count) % StyleInfo.all.count])
    }

    private func isPinned(_ id: String) -> Bool { pinned.split(separator: "|").contains(Substring(id)) }

    private func togglePin(_ id: String) {
        var list = pinned.split(separator: "|").map(String.init)
        if let i = list.firstIndex(of: id) { list.remove(at: i) } else { list.append(id) }
        pinned = list.joined(separator: "|")
    }
}
