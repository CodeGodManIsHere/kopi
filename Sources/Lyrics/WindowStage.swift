import SwiftUI
import LyricsCore

/// The lyrics in their own window: the chosen style fills it, lit in its colors or the album's,
/// with the song and playback in a pill that appears when the pointer is over the window.
struct WindowStage: View {
    @ObservedObject var model: AppModel
    /// Holds the pill up, for checking how it looks.
    var showsControls = false

    @AppStorage("coverWallpaper") private var coverWallpaper = false
    @AppStorage("textSize") private var textSize = BubbleSize.medium.rawValue
    @State private var over = false
    @Environment(\.accessibilityReduceMotion) private var still

    private var colors: [Color] {
        (StyleInfo.all.first { $0.theme == model.theme } ?? StyleInfo.all[0]).colors
    }

    var body: some View {
        GeometryReader { space in
            ZStack {
                backdrop
                if case .ready = model.phase {
                    // Smaller windows get smaller bubbles.
                    LiveStage(model: model, overlay: true, windowTextSize:
                                textSize * min(1.4, max(0.7, min(space.size.width, space.size.height) / 560)))
                } else {
                    waiting
                }
                VStack {
                    Spacer()
                    nowPlaying
                        .opacity(over || showsControls || !model.isPlaying ? 1 : 0)
                        .allowsHitTesting(over || showsControls || !model.isPlaying)
                        .offset(y: over || showsControls || !model.isPlaying || still ? 0 : 8)
                }
                .padding(14)
            }
            .frame(width: space.size.width, height: space.size.height)
            .clipped()
        }
        .background(Color.black)
        .ignoresSafeArea()
        .preferredColorScheme(.dark)
        .onHover { inside in withAnimation(.easeOut(duration: 0.2)) { over = inside } }
    }

    @ViewBuilder
    private var backdrop: some View {
        if coverWallpaper, model.artwork != nil {
            LiveWallpaper(model: model)
        } else {
            ZStack {
                colors[0]
                RadialGradient(colors: [(model.artwork?.accent ?? colors[1]).opacity(0.55), .clear],
                               center: UnitPoint(x: 0.75, y: 0.2), startRadius: 0, endRadius: 560)
                RadialGradient(colors: [colors[1].opacity(0.4), .clear],
                               center: UnitPoint(x: 0.1, y: 0.95), startRadius: 0, endRadius: 480)
                Grain().opacity(0.14)
            }
        }
    }

    private var waiting: some View {
        VStack(spacing: 10) {
            Image(systemName: model.phase == .loading ? "waveform" : "music.note")
                .font(.system(size: 34, weight: .semibold)).foregroundStyle(.white.opacity(0.85))
            Text(message).font(.system(size: 15, weight: .semibold)).multilineTextAlignment(.center)
            if case .denied = model.phase {
                Button("Open Automation settings") { AppDelegate.openAutomationSettings() }
                    .buttonStyle(KopiButton(strong: true))
            }
        }
        .padding(32)
    }

    private var message: String {
        switch model.phase {
        case .idle: "Play a song in Sonora, Spotify, Music or another compatible player"
        case .loading: "Looking for lyrics"
        case .message(let text): text
        case .denied(let player): "kopi bar needs permission to read \(player)"
        case .ready: ""
        }
    }

    private var nowPlaying: some View {
        HStack(spacing: 10) {
            CoverThumb(image: model.artwork?.image)
            VStack(alignment: .leading, spacing: 1) {
                Text(model.track?.title ?? "Nothing playing").font(.system(size: 12, weight: .semibold)).lineLimit(1)
                Text(model.track?.artist ?? "kopi").font(.system(size: 11))
                    .foregroundStyle(.white.opacity(0.7)).lineLimit(1)
            }
            Spacer(minLength: 4)
            PlayerControls(model: model, spacing: 10, spaceBar: true)
        }
        .padding(.leading, 6).padding(.trailing, 8).frame(height: 46).frame(maxWidth: 420)
        .background(Capsule().fill(Color.black.opacity(0.35)))
        .glass(Capsule())
    }
}
