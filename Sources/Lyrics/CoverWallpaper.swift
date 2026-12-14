import SwiftUI
import AppKit
import LyricsCore

/// The playing song's album cover as a wallpaper: its colors drift across the whole screen with the
/// cover itself resting in the middle. An option that sits under whichever style is showing.
struct CoverWallpaper: View {
    var cover: NSImage
    var time: Double
    /// 0 to 1 on beats.
    var beat = 0.0

    var body: some View {
        GeometryReader { space in
            let w = space.size.width, h = space.size.height
            let side = min(w, h) * 0.46
            let shape = RoundedRectangle(cornerRadius: side * 0.045, style: .continuous)
            ZStack {
                wash(width: w, height: h)
                Image(nsImage: cover).resizable().scaledToFill()
                    .frame(width: side, height: side)
                    .clipShape(shape)
                    .overlay(shape.strokeBorder(Color.white.opacity(0.18), lineWidth: 1))
                    .shadow(color: .black.opacity(0.55), radius: side * 0.09, y: side * 0.06)
                    .scaleEffect(1 + 0.02 * beat)
                    // Dimmed a little, so lyrics over it stay readable.
                    .brightness(-0.12)
            }
            .frame(width: w, height: h)
            .clipped()
        }
    }

    /// The cover shrunk to a few points and stretched across the screen, which blurs it for free.
    /// Two copies turn slowly against each other.
    private func wash(width: Double, height: Double) -> some View {
        let reach = max(width, height) * 1.6
        let soft: CGImage? = SoftCover.of(cover)
        func layer(_ speed: Double, _ scale: Double, _ opacity: Double) -> some View {
            Group {
                if let soft { Image(decorative: soft, scale: 1).resizable().interpolation(.high) }
            }
            .frame(width: reach, height: reach)
            // Faded to nothing before its edges, so no corner of it ever shows.
            .mask(RadialGradient(colors: [.black, .black.opacity(0.8), .clear], center: .center,
                                 startRadius: reach * 0.14, endRadius: reach * 0.5))
            .rotationEffect(.radians(time * speed))
            .scaleEffect(scale)
            .opacity(opacity)
        }
        return ZStack {
            Color.black
            layer(0.04, 1, 0.95)
            layer(-0.065, 0.75, 0.5)
                .offset(x: width * 0.18 * sin(time * 0.09), y: height * 0.14 * cos(time * 0.11))
            Color.black.opacity(0.32)
        }
        .frame(width: width, height: height)
    }
}

/// The wallpaper as it follows the player:
/// - Stops and hides immediately the instant music pauses.
/// - Keeps showing the previous cover during track transitions/skips until the new cover loads,
///   so the screen never flashes back to the Mac's default wallpaper between songs.
/// - Pauses animation (0 CPU/GPU) whenever its display is in fullscreen while staying ready on the
///   desktop Space for instant display as soon as the user transitions back to the desktop.
struct LiveWallpaper: View {
    @ObservedObject var model: AppModel
    var onLockScreen = false
    var resting = false
    var displayID: CGDirectDisplayID?
    @AppStorage("hideInFullscreen") private var hideInFullscreen = true
    @Environment(\.accessibilityReduceMotion) private var still

    private var isDisplayFullscreen: Bool {
        guard !onLockScreen, hideInFullscreen, let displayID else { return false }
        return model.fullscreenDisplays.contains(displayID)
    }

    private var unseen: Bool {
        model.isAsleep || isDisplayFullscreen || (onLockScreen ? resting : model.isLocked)
    }

    var body: some View {
        let cover = model.artwork?.image
        let visible = model.isPlaying && cover != nil
        TimelineView(.animation(minimumInterval: 1 / 15, paused: !visible || still || unseen)) { context in
            ZStack {
                if let cover {
                    CoverWallpaper(cover: cover,
                                   time: still ? 0 : model.position(at: context.date),
                                   beat: still ? 0 : (model.listener.pulse(at: context.date) ?? 0) * model.punch)
                        .id(ObjectIdentifier(cover))
                        .transition(.opacity)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .animation(model.isPlaying ? .easeInOut(duration: 0.45) : nil, value: cover.map(ObjectIdentifier.init))
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        // Hide immediately on pause; never linger into the old wallpaper or fade to default on skip.
        .opacity(visible ? 1 : 0)
        .ignoresSafeArea()
    }
}

/// Tiny copies of covers, made once each.
private enum SoftCover {
    nonisolated(unsafe) private static var made: [ObjectIdentifier: CGImage] = [:]

    static func of(_ image: NSImage) -> CGImage? {
        let key = ObjectIdentifier(image)
        if let known = made[key] { return known }
        let side = 6
        var whole = CGRect(origin: .zero, size: image.size)
        guard let source = image.cgImage(forProposedRect: &whole, context: nil, hints: nil),
              let space = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(data: nil, width: side, height: side, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        else { return nil }
        context.interpolationQuality = .high
        context.draw(source, in: CGRect(x: 0, y: 0, width: side, height: side))
        guard let small = context.makeImage() else { return nil }
        if made.count > 8 { made.removeAll() }
        made[key] = small
        return small
    }
}
