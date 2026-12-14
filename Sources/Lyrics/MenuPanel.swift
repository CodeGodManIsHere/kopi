import SwiftUI
import ServiceManagement
import LyricsCore

/// The panel under the menu bar icon: the entire kopi bar interface (no separate app window or Dock icon).
struct MenuPanel: View {
    @ObservedObject var model: AppModel
    let delegate: AppDelegate

    @AppStorage("hidden") private var hidden = false
    @AppStorage("theme") private var theme = AppModel.rotateThemeID
    @AppStorage("pinned") private var pinned = ""
    @AppStorage("edgeLight") private var edgeLight = true
    @AppStorage("showMaps") private var showMaps = true
    @AppStorage("wordEffects") private var wordEffects = true
    @AppStorage("wordTiming") private var wordTiming = false
    @AppStorage("lockScreen") private var lockScreen = true
    @AppStorage("keepAwake") private var keepAwake = false
    @AppStorage("coverWallpaper") private var coverWallpaper = true
    @AppStorage("mode") private var mode = DisplayMode.wallpaper.rawValue
    @AppStorage("screen") private var screen = ""
    @AppStorage("layout") private var layout = OverlaySide.playful.rawValue
    @AppStorage("textSize") private var textSize = BubbleSize.medium.rawValue
    @AppStorage("hideInFullscreen") private var hideInFullscreen = true
    @AppStorage("rotateSeconds") private var rotateSeconds = AppModel.defaultRotateSeconds
    @AppStorage("listen") private var listen = true
    @AppStorage("savePower") private var savePower = false

    @State private var atLogin = SMAppService.mainApp.status == .enabled
    @State private var loginProblem: String?
    @State private var showSettings = false
    @State private var lockDisplaysTick = 0

    var body: some View {
        ScrollView {
            VStack(spacing: 12) {
                player
                styles
                switches
                if model.track != nil, !model.isDemo { song }
                if showSettings { settingsSection }
                if let loginProblem { Text(loginProblem).font(.caption).foregroundStyle(.secondary) }
                footer
            }
            .padding(14)
        }
        .scrollIndicators(.never)
        .frame(width: 348)
        .frame(maxHeight: showSettings ? 680 : 560)
        .fixedSize(horizontal: false, vertical: true)
        .background { backdrop }
        .preferredColorScheme(.dark)
        .onChange(of: theme) { model.chooseTheme() }
        .onChange(of: edgeLight) { delegate.surfaces.refresh() }
        .onChange(of: mode) { delegate.surfaces.refresh() }
        .onChange(of: screen) { delegate.surfaces.refresh() }
        .onChange(of: layout) { delegate.surfaces.refresh() }
        .onChange(of: listen) { model.listen() }
    }

    /// The cover, blurred and darkened, so the panel takes on the color of the song.
    private var backdrop: some View {
        ZStack {
            Color(red: 0.045, green: 0.05, blue: 0.08)
            if let cover = model.artwork?.image {
                Image(nsImage: cover).resizable().scaledToFill().blur(radius: 50).opacity(0.55)
            } else {
                RadialGradient(colors: [Color(red: 0.13, green: 0.3, blue: 0.62).opacity(0.7), .clear],
                               center: .topTrailing, startRadius: 0, endRadius: 320)
            }
            LinearGradient(colors: [.black.opacity(0.2), .black.opacity(0.65)], startPoint: .top, endPoint: .bottom)
            Grain().opacity(0.14)
        }
        .clipped()
    }

    // MARK: - Song and playback

    private var player: some View {
        VStack(spacing: 10) {
            HStack(spacing: 12) {
                Group {
                    if let cover = model.artwork?.image {
                        Image(nsImage: cover).resizable().scaledToFill()
                    } else {
                        Color.white.opacity(0.08).overlay(Image(systemName: "music.note").font(.title2))
                    }
                }
                .frame(width: 68, height: 68)
                .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                .shadow(color: .black.opacity(0.5), radius: 10, y: 6)
                VStack(alignment: .leading, spacing: 3) {
                    Text(model.track?.title ?? "Nothing playing").font(.system(size: 15, weight: .semibold)).lineLimit(1)
                    HStack(spacing: 7) {
                        Text(model.track?.artist ?? "Play a song in Sonora, Spotify, Music or more")
                            .font(.system(size: 12)).foregroundStyle(.white.opacity(0.78)).lineLimit(1)
                        if let badge = model.activePlayerName ?? (status.isEmpty ? nil : status) {
                            Text(badge).font(.system(size: 11, weight: .semibold)).lineLimit(1)
                                .foregroundStyle(.black.opacity(0.85))
                                .padding(.horizontal, 8).padding(.vertical, 3)
                                .background(Capsule().fill(LinearGradient(colors: [.white, .white.opacity(0.82)],
                                                                          startPoint: .top, endPoint: .bottom)))
                                .shadow(color: .black.opacity(0.45), radius: 6, y: 3)
                                .layoutPriority(1)
                        }
                    }
                    if model.activePlayerName != nil && !status.isEmpty {
                        Text(status).font(.system(size: 10.5)).foregroundStyle(.white.opacity(0.6)).lineLimit(1)
                    }
                }
                Spacer(minLength: 0)
            }
            if let track = model.track { progress(track) }
            HStack(spacing: 34) {
                control("backward.fill", "Previous song", size: 16, .previous)
                Button { model.control(.playPause) } label: {
                    Image(systemName: model.isPlaying ? "pause.fill" : "play.fill")
                        .font(.system(size: 19)).foregroundStyle(.black)
                        .frame(width: 46, height: 46).background(Circle().fill(.white))
                }
                .buttonStyle(LiftStyle(amount: 1.1))
                .accessibilityLabel(model.isPlaying ? "Pause" : "Play")
                .keyboardShortcut(.space, modifiers: [])
                control("forward.fill", "Next song", size: 16, .next)
            }
            .disabled(model.track == nil || model.isDemo)
            .opacity(model.track == nil || model.isDemo ? 0.35 : 1)
        }
    }

    private func progress(_ track: Track) -> some View {
        TimelineView(.periodic(from: .now, by: 0.5)) { context in
            let now = max(0, min(track.duration, model.position(at: context.date)))
            VStack(spacing: 4) {
                GeometryReader { space in
                    ZStack(alignment: .leading) {
                        Capsule().fill(Color.white.opacity(0.18))
                        Capsule().fill(Color.white).frame(width: space.size.width * now / max(1, track.duration))
                    }
                }
                .frame(height: 4)
                HStack {
                    Text(clock(now))
                    Spacer()
                    Text(clock(track.duration))
                }
                .font(.system(size: 11).monospacedDigit()).foregroundStyle(.white.opacity(0.72))
            }
        }
    }

    private func clock(_ seconds: Double) -> String {
        let whole = Int(seconds)
        return whole >= 3600 ? String(format: "%d:%02d:%02d", whole / 3600, whole / 60 % 60, whole % 60)
            : String(format: "%d:%02d", whole / 60, whole % 60)
    }

    private var status: String {
        switch model.phase {
        case .ready: model.source.map { "\($0.timesWords ? "Word" : "Line") timing" } ?? "Lyrics ready"
        case .loading: "Looking for lyrics"
        case .message(let text): text
        case .denied(let player): "\(player) needs permission"
        case .idle: ""
        }
    }

    private func control(_ symbol: String, _ name: String, size: Double, _ command: PlayerCommand) -> some View {
        Button { model.control(command) } label: {
            Image(systemName: symbol).font(.system(size: size)).frame(width: 40, height: 32).contentShape(Rectangle())
        }
        .buttonStyle(LiftStyle(amount: 1.18))
        .accessibilityLabel(name)
        .help(name)
    }

    // MARK: - Styles

    private var styles: some View {
        let pins = Set(pinned.split(separator: "|").map(String.init))
        let all = StyleInfo.all
        let ordered = all.filter { $0.theme == nil }
            + all.filter { $0.theme != nil && pins.contains($0.id) }
            + all.filter { $0.theme != nil && !pins.contains($0.id) }
        return VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text("Style").font(.system(size: 11, weight: .semibold))
                Spacer()
                Text(styleStatus)
                    .font(.system(size: 11)).foregroundStyle(.white.opacity(0.6))
            }
            ScrollViewReader { proxy in
                ScrollView(.horizontal) {
                    HStack(spacing: 8) {
                        ForEach(ordered) { style in swatch(style, pinned: pins.contains(style.id)).id(style.id) }
                    }
                    .padding(.vertical, 3).padding(.horizontal, 2)
                }
                .scrollIndicators(.never)
                .onAppear { proxy.scrollTo(theme, anchor: .center) }
            }
        }
        .card()
    }

    private var styleStatus: String {
        if theme == AppModel.rotateThemeID {
            return "Rotate: \(model.theme.rawValue)"
        }
        if theme.isEmpty {
            return "Automatic: \(model.theme.rawValue)"
        }
        return theme
    }

    private func swatch(_ style: StyleInfo, pinned: Bool) -> some View {
        let on = theme == style.id
        return Button { theme = style.id } label: {
            VStack(spacing: 4) {
                Backdrop(colors: style.colors)
                    .frame(width: 74, height: 46)
                    .overlay {
                        Image(systemName: Self.symbol(style)).font(.system(size: 15, weight: .semibold))
                            .shadow(color: .black.opacity(0.6), radius: 3)
                    }
                    .overlay(alignment: .topTrailing) {
                        if pinned { Image(systemName: "pin.fill").font(.system(size: 8)).padding(4) }
                    }
                    .clipShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 9, style: .continuous)
                        .strokeBorder(Color.white.opacity(on ? 0.95 : 0.14), lineWidth: on ? 2 : 1))
                Text(style.name).font(.system(size: 11, weight: on ? .semibold : .regular))
                    .lineLimit(1).frame(width: 76)
                    .foregroundStyle(.white.opacity(on ? 1 : 0.65))
            }
        }
        .buttonStyle(LiftStyle(amount: 1.06))
        .accessibilityAddTraits(on ? .isSelected : [])
    }

    static func symbol(_ style: StyleInfo) -> String {
        if style.customID == AppModel.rotateThemeID { return "arrow.triangle.2.circlepath" }
        return symbol(style.theme)
    }

    static func symbol(_ theme: Theme?) -> String {
        guard let theme else { return "wand.and.stars" }
        return switch theme {
        case .messages: "bubble.left.and.bubble.right.fill"
        case .constellation: "sparkles"
        case .lens: "circle.dashed"
        case .wall: "square.grid.3x2.fill"
        case .walk: "map.fill"
        case .river: "leaf.fill"
        case .cut: "rectangle.split.3x1.fill"
        case .rings: "circle.circle.fill"
        case .flight: "paperplane.fill"
        case .orbit: "globe"
        }
    }

    // MARK: - Switches

    private var switches: some View {
        LazyVGrid(columns: Array(repeating: GridItem(.flexible()), count: 4), spacing: 10) {
            tile("Lyrics", "quote.bubble.fill",
                 Binding(get: { !hidden }, set: { hidden = !$0; delegate.surfaces.refresh() }))
            tile("Cover art", "photo.fill",
                 Binding(get: { coverWallpaper }, set: { coverWallpaper = $0; delegate.surfaces.refresh() }))
                .help("Uses the album cover as wallpaper while music plays")
            tile("Lock screen", "lock.fill", $lockScreen)
            tile("Light", "light.max", $edgeLight)
            tile("Effects", "sparkles", $wordEffects)
            tile("Maps", "map.fill", $showMaps)
                .onChange(of: showMaps) { model.chooseTheme() }
            tile("Keep awake", "cup.and.saucer.fill",
                 Binding(get: { keepAwake }, set: { keepAwake = $0; model.listen() }))
                .help("Keeps the screen on while music plays")
            tile("At login", "sunrise.fill", Binding(get: { atLogin }, set: setLogin))
        }
    }

    private func tile(_ name: String, _ symbol: String, _ on: Binding<Bool>) -> some View {
        Button {
            on.wrappedValue.toggle()
            SyncLog.write("menu: \(name) switched \(on.wrappedValue ? "on" : "off")")
        } label: {
            VStack(spacing: 5) {
                Image(systemName: symbol).font(.system(size: 14, weight: .semibold))
                    .frame(width: 36, height: 36)
                    .foregroundStyle(on.wrappedValue ? Color.black : Color.white)
                    .background(Circle().fill(Color.white.opacity(on.wrappedValue ? 0.95 : 0.13)))
                Text(name).font(.system(size: 11)).foregroundStyle(.white.opacity(0.8))
            }
            .frame(maxWidth: .infinity)
        }
        .buttonStyle(LiftStyle(amount: 1.08))
        .accessibilityValue(on.wrappedValue ? "On" : "Off")
    }

    // MARK: - This song

    private var song: some View {
        VStack(spacing: 10) {
            MovementPicker(choice: model.punchChoice) { model.setPunch($0) }
            HStack(spacing: 8) {
                VStack(alignment: .leading, spacing: 1) {
                    Text("Lyric timing").font(.system(size: 12, weight: .semibold))
                    Text(LyricOffset.label(for: model.offset))
                        .font(.system(size: 11).monospacedDigit()).foregroundStyle(.white.opacity(0.65))
                }
                Spacer()
                if abs(model.offset - LyricOffset.defaultValue) >= 0.05 {
                    nudge("arrow.counterclockwise", "Reset timing to 0.1 s earlier") {
                        model.setOffset(LyricOffset.defaultValue)
                    }
                }
                HStack(spacing: 0) {
                    nudge("minus", "Show lyrics later") { model.setOffset(model.offset - 0.1) }
                    Rectangle().fill(Color.white.opacity(0.18)).frame(width: 1, height: 16)
                    nudge("plus", "Show lyrics earlier") { model.setOffset(model.offset + 0.1) }
                }
                .background(Capsule().fill(Color.white.opacity(0.13)))
            }
            if wordTiming {
                Button("Time this song by tapping…") { delegate.showTapping() }
                    .buttonStyle(PanelButton())
                    .disabled(model.source == nil)
            }
        }
        .card()
    }

    // MARK: - Inline settings (lives inside the menu bar popover)

    private var settingsSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            VStack(alignment: .leading, spacing: 5) {
                Text("Display mode").font(.system(size: 11, weight: .semibold)).foregroundStyle(.white.opacity(0.75))
                KopiSegments(options: [
                    ("On wallpaper", DisplayMode.wallpaper.rawValue),
                    ("Over desktop", DisplayMode.overlay.rawValue),
                ], choice: $mode)
            }

            if theme == AppModel.rotateThemeID {
                VStack(alignment: .leading, spacing: 5) {
                    Text("Rotate every").font(.system(size: 11, weight: .semibold)).foregroundStyle(.white.opacity(0.75))
                    KopiSegments(options: [
                        ("10s", 10.0), ("15s", 15.0), ("30s", 30.0), ("60s", 60.0),
                    ], choice: $rotateSeconds)
                }
            }

            Toggle("Pause wallpaper in fullscreen apps", isOn: $hideInFullscreen)
                .toggleStyle(KopiSwitch())
                .font(.system(size: 12))

            Toggle("Listen for beats", isOn: $listen)
                .toggleStyle(KopiSwitch())
                .font(.system(size: 12))

            Toggle("Save power (20 fps)", isOn: $savePower)
                .toggleStyle(KopiSwitch())
                .font(.system(size: 12))

            VStack(alignment: .leading, spacing: 4) {
                HStack {
                    Text("Lyric size").font(.system(size: 12))
                    Spacer()
                    Text("\(Int(textSize)) pt").font(.system(size: 11).monospacedDigit()).foregroundStyle(.white.opacity(0.65))
                }
                KopiSlider(title: "Lyric size", value: $textSize, range: 14...48)
            }

            if NSScreen.screens.count > 1 {
                VStack(alignment: .leading, spacing: 6) {
                    Text("Display").font(.system(size: 11, weight: .semibold)).foregroundStyle(.white.opacity(0.75))
                    KopiMenu(title: "Display",
                             options: [("Main display", "")] + NSScreen.screens.map { ($0.localizedName, $0.localizedName) },
                             choice: $screen)
                    if lockScreen {
                        ForEach(NSScreen.screens.map(\.localizedName), id: \.self) { display in
                            Toggle("Lock screen on \(display)", isOn: Binding(
                                get: { _ = lockDisplaysTick; return LockScreen.shows(on: display) },
                                set: { LockScreen.set($0, display: display); lockDisplaysTick += 1 }))
                                .toggleStyle(KopiSwitch())
                                .font(.system(size: 12))
                        }
                    }
                }
            }

            HStack(spacing: 8) {
                if model.track != nil, !model.isDemo {
                    Button("Look again") { model.lookAgain() }
                        .buttonStyle(PanelButton())
                }
                Spacer(minLength: 0)
                let running = Player.allCases.filter(\.isRunning).map(\.rawValue)
                Text(running.isEmpty ? "No player open" : running.joined(separator: ", "))
                    .font(.system(size: 10.5)).foregroundStyle(.white.opacity(0.55)).lineLimit(1)
            }
        }
        .card()
    }

    private func nudge(_ symbol: String, _ name: String, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol).font(.system(size: 12, weight: .bold))
                .frame(width: 38, height: 28).contentShape(Rectangle())
        }
        .buttonStyle(PressStyle())
        .accessibilityLabel(name)
        .help(name)
    }

    private var footer: some View {
        HStack(spacing: 8) {
            Button { withAnimation(.easeOut(duration: 0.16)) { showSettings.toggle() } } label: {
                Label(showSettings ? "Hide settings" : "Settings",
                      systemImage: showSettings ? "chevron.up" : "slider.horizontal.3")
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(PanelButton(prominent: showSettings))
            if case .denied = model.phase {
                Button("Fix permission") { AppDelegate.openAutomationSettings() }.buttonStyle(PanelButton())
            }
            Button { AppDelegate.quit(model) } label: { Image(systemName: "power") }
                .buttonStyle(PanelButton())
                .keyboardShortcut("q")
                .accessibilityLabel("Quit kopi bar")
                .help("Quit kopi bar")
        }
    }

    private func setLogin(_ on: Bool) {
        do {
            if on { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
            loginProblem = nil
        } catch {
            loginProblem = "macOS refused. Move kopi bar to Applications, then try again."
        }
        atLogin = SMAppService.mainApp.status == .enabled
    }
}

/// How lively the words are for this song: a track with a white thumb that slides to the choice.
private struct MovementPicker: View {
    var choice: Double
    var pick: (Double) -> Void
    @Namespace private var thumb
    @Environment(\.accessibilityReduceMotion) private var still

    private static let options: [(name: String, value: Double)] = [
        ("Auto", -1), ("Calm", 0.08), ("Medium", 0.5), ("Intense", 1),
    ]

    var body: some View {
        HStack(spacing: 2) {
            ForEach(Self.options, id: \.value) { option in
                let on = choice == option.value
                Button { pick(option.value) } label: {
                    Text(option.name).font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(on ? Color.black : Color.white.opacity(0.8))
                        .frame(maxWidth: .infinity).frame(height: 28)
                        .background {
                            if on {
                                Capsule().fill(Color.white)
                                    .shadow(color: .black.opacity(0.4), radius: 5, y: 2)
                                    .matchedGeometryEffect(id: "thumb", in: thumb)
                            }
                        }
                        .contentShape(Capsule())
                }
                .buttonStyle(PressStyle())
                .accessibilityAddTraits(on ? .isSelected : [])
            }
        }
        .padding(3)
        .background(Capsule().fill(Color.black.opacity(0.35)))
        .animation(still ? nil : .spring(response: 0.3, dampingFraction: 1), value: choice)
    }
}

private extension View {
    /// A slightly lifted group.
    func card() -> some View {
        padding(10)
            .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(Color.white.opacity(0.08)))
            .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(LinearGradient(colors: [.white.opacity(0.2), .white.opacity(0.04)],
                                             startPoint: .top, endPoint: .bottom), lineWidth: 1))
    }
}

/// A capsule button on glass; the prominent one is solid white.
private struct PanelButton: ButtonStyle {
    var prominent = false
    @Environment(\.isEnabled) private var enabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 12, weight: .semibold))
            .foregroundStyle(prominent ? Color.black : Color.white)
            .padding(.horizontal, 14).padding(.vertical, 9)
            .background(Capsule().fill(Color.white.opacity(prominent ? 0.95 : 0.13)))
            .opacity(!enabled ? 0.4 : configuration.isPressed ? 0.7 : 1)
            .scaleEffect(configuration.isPressed ? 0.97 : 1)
    }
}
