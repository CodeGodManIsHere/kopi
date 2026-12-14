import AppKit
import SwiftUI

/// Lyrics and cover art over the lock screen.
///
/// Uses a private SkyLight space positioned above the lock screen. The window ignores all clicks
/// and keys, and moving or clicking the mouse never closes the effect. No buttons are shown on the
/// lock screen. Typing a key temporarily steps the overlay aside so the password field can be read.
@MainActor
final class LockScreen {
    private let model: AppModel
    private var panels: [NSPanel] = []
    /// Each lyrics window and the display it has to fill.
    private var covers: [(panel: NSPanel, display: NSNumber?)] = []
    private var resizes = 0
    /// Whether the windows have already been made again during this lock.
    private var remade = false
    private var watch: Timer?
    private var lockedAt = Date.distantPast
    /// After a key is pressed, the overlay comes back following this many quiet seconds.
    private static let quiet = 3.0
    /// Keys pressed this soon after locking belong to the act of locking itself.
    private static let settling = 1.0
    private var activity: NSObjectProtocol?
    private var observers: [NSObjectProtocol] = []
    private var space: SkyLightSpace?
    private(set) var isLocked = false

    init(model: AppModel) {
        self.model = model
        for (name, locked) in [("com.apple.screenIsLocked", true), ("com.apple.screenIsUnlocked", false)] {
            observers.append(DistributedNotificationCenter.default().addObserver(
                forName: Notification.Name(name), object: nil, queue: .main) { [weak self] _ in
                    MainActor.assumeIsolated { self?.changed(locked) }
                })
        }
        // A display plugged in or removed while locked moves the lyrics to match.
        observers.append(NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated {
                    guard let self, self.isLocked, Self.isEnabled else { return }
                    self.hide()
                    self.show()
                }
            })
    }

    static var isEnabled: Bool {
        UserDefaults.standard.object(forKey: "lockScreen") as? Bool ?? true
    }

    /// Whether the lyrics go on this display. Until chosen otherwise, only the main one.
    static func shows(on display: String) -> Bool {
        let chosen = UserDefaults.standard.dictionary(forKey: "lockDisplays") as? [String: Bool]
        return chosen?[display] ?? (display == NSScreen.screens.first?.localizedName)
    }

    static func set(_ on: Bool, display: String) {
        var chosen = UserDefaults.standard.dictionary(forKey: "lockDisplays") as? [String: Bool] ?? [:]
        chosen[display] = on
        UserDefaults.standard.set(chosen, forKey: "lockDisplays")
    }

    private func changed(_ locked: Bool) {
        isLocked = locked
        model.isLocked = locked
        remade = false
        SyncLog.write("lock screen: \(locked ? "locked" : "unlocked") enabled=\(Self.isEnabled)")
        if locked, Self.isEnabled { show() } else { hide() }
    }

    private func show() {
        let screens = NSScreen.screens.filter { Self.shows(on: $0.localizedName) }
        guard panels.isEmpty, !screens.isEmpty else { return }
        if space == nil { space = SkyLightSpace() }
        guard let space else { return SyncLog.write("lock screen: not available on this macOS") }

        for screen in screens {
            let full = screen.frame
            let panel = Self.makePanel(model: model, frame: full)
            panel.setFrame(full, display: true)
            covers.append((panel, Self.number(of: screen)))
            SyncLog.write("lock screen: screen \(full) scale \(screen.backingScaleFactor)")
            panel.orderFrontRegardless()
            SyncLog.write("lock screen: window placed, result \(space.add(panel)), playing=\(model.isPlaying)")
            panels.append(panel)
            Self.measure(panel, "placed")

            // Check once macOS has settled the window; remake once if sized wrong.
            Task { [weak self] in
                try? await Task.sleep(for: .seconds(0.7))
                guard let self, self.covers.contains(where: { $0.panel === panel }),
                      let shown = Self.measure(panel, "settled"), shown != panel.frame.size, !self.remade else { return }
                self.remade = true
                SyncLog.write("lock screen: shown at the wrong size, making the windows again")
                self.hide()
                self.show()
            }
        }
        lockedAt = Date()
        LockCover.shared.covering = true
        watch = Timer.scheduledTimer(withTimeInterval: 0.1, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.watchKeyboard() }
        }
        // Keeps the app from being put to sleep while the screen is locked.
        activity = ProcessInfo.processInfo.beginActivity(options: .userInitiatedAllowingIdleSystemSleep,
                                                         reason: "Showing lyrics on the lock screen")
    }

    private func hide() {
        watch?.invalidate()
        watch = nil
        LockCover.shared.covering = false
        for panel in panels { panel.close() }
        panels = []
        covers = []
        resizes = 0
        // The space must not outlive the lock: left behind above everything, it disturbs
        // Mission Control after unlocking.
        space?.remove()
        space = nil
        if let activity { ProcessInfo.processInfo.endActivity(activity) }
        activity = nil
    }

    /// Seconds since a key was pressed. Mouse movement, clicks, drags and scrolling are intentionally
    /// ignored so clicking or moving the mouse on the lock screen never closes the effect.
    private func secondsSinceKeyDown() -> Double {
        CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: .keyDown)
    }

    private static func number(of screen: NSScreen) -> NSNumber? {
        screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber
    }

    @discardableResult
    private static func measure(_ panel: NSPanel, _ moment: String) -> CGSize? {
        let listed = CGWindowListCopyWindowInfo(.optionIncludingWindow, CGWindowID(panel.windowNumber)) as? [[String: Any]]
        let bounds = (listed?.first?[kCGWindowBounds as String] as? NSDictionary)
            .flatMap { CGRect(dictionaryRepresentation: $0) }
        SyncLog.write("lock screen: \(moment), window \(panel.frame.size), content \(panel.contentView?.frame.size ?? .zero), "
                      + "shown \(bounds.map { "\($0.size)" } ?? "unknown")")
        return bounds?.size
    }

    private func fill() {
        for cover in covers {
            guard resizes < 20,
                  let screen = NSScreen.screens.first(where: { Self.number(of: $0) == cover.display }),
                  cover.panel.frame != screen.frame else { continue }
            resizes += 1
            SyncLog.write("lock screen: window was \(cover.panel.frame), screen is \(screen.frame), resizing")
            cover.panel.setFrame(screen.frame, display: true)
        }
    }

    private func watchKeyboard() {
        fill()
        let sinceKey = secondsSinceKeyDown()
        let untouched = Date().addingTimeInterval(-sinceKey) < lockedAt.addingTimeInterval(Self.settling)
        let covering = untouched || sinceKey > Self.quiet
        if covering != LockCover.shared.covering {
            LockCover.shared.covering = covering
            SyncLog.write("lock screen: lyrics \(covering ? "covering" : "stepped aside for typing") after \(Int(sinceKey)) s quiet, playing=\(model.isPlaying)")
        }
    }

    private static func makePanel(model: AppModel, frame: NSRect) -> NSPanel {
        let panel = NSPanel.seeThrough(NSHostingView(rootView: LockStage(model: model)), frame: frame)
        panel.level = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.screenSaverWindow)))
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        panel.ignoresMouseEvents = true
        panel.canBecomeVisibleWithoutLogin = true
        panel.animationBehavior = .none
        return panel
    }
}

/// Whether the lyrics currently have the whole locked screen.
@MainActor
final class LockCover: ObservableObject {
    static let shared = LockCover()
    @Published var covering = false
}

/// The lyrics as drawn on the lock screen: the whole screen, with a clock at the top and no buttons.
struct LockStage: View {
    @ObservedObject var model: AppModel
    @ObservedObject private var cover = LockCover.shared
    @AppStorage("coverWallpaper") private var coverWallpaper = true
    /// Draws as if the Mac had been left alone, for checking the picture.
    var forceCover = false

    /// Styles that paint every part of the screen themselves.
    private var paintsAll: Bool { model.theme == .walk || model.theme == .river }

    var body: some View {
        let active = cover.covering || forceCover
        let visible = model.isPlaying && active
        GeometryReader { space in
            ZStack {
                // Solid underneath everything, so the wallpaper never shows in patches.
                Color.black
                if !paintsAll { background(resting: !visible) }
                // Lyrics stay in the middle band between the clock and the real password/Touch ID cutout;
                // full-canvas styles (Lotus river, Map walk) fill the screen behind the cutout.
                LiveStage(model: model, overlay: true, onLockScreen: true, resting: !visible)
                    .environment(\.underLockClock, true)
                    .frame(width: space.size.width, height: space.size.height * (paintsAll ? 1 : 0.56))
                    .mask(LinearGradient(stops: [.init(color: paintsAll ? .black : .clear, location: 0),
                                                 .init(color: .black, location: 0.14),
                                                 .init(color: .black, location: paintsAll ? 1 : 0.84),
                                                 .init(color: paintsAll ? .black : .clear, location: 1)],
                                         startPoint: .top, endPoint: .bottom))
                    .position(x: space.size.width / 2, y: space.size.height * (paintsAll ? 0.5 : 0.50))
                // Shade at both ends keeps the clock readable over any picture.
                LinearGradient(stops: [.init(color: .black.opacity(0.7), location: 0),
                                       .init(color: .clear, location: 0.3),
                                       .init(color: .clear, location: 0.78),
                                       .init(color: .black.opacity(0.45), location: 1)],
                               startPoint: .top, endPoint: .bottom)
                LockClock(size: space.size.height * 0.13)
                    .position(x: space.size.width / 2, y: space.size.height * 0.135)
            }
            .frame(width: space.size.width, height: space.size.height)
            // Punch a clean, feathered transparent opening over macOS's real avatar, Enter Password
            // bar, ? button, and "Touch ID or Enter Password" caption so they stay visible & clickable.
            .mask {
                let cutoutW = min(max(290, space.size.width * 0.21), 360)
                let cutoutH = max(148, space.size.height * 0.165)
                let cutoutY = space.size.height * 0.882
                ZStack {
                    Rectangle().fill(.white)
                    RoundedRectangle(cornerRadius: 36, style: .continuous)
                        .fill(.black)
                        .frame(width: cutoutW, height: cutoutH)
                        .blur(radius: 16)
                        .position(x: space.size.width / 2, y: cutoutY)
                        .blendMode(.destinationOut)
                    RoundedRectangle(cornerRadius: 30, style: .continuous)
                        .fill(.black)
                        .frame(width: cutoutW - 18, height: cutoutH - 18)
                        .position(x: space.size.width / 2, y: cutoutY)
                        .blendMode(.destinationOut)
                }
                .compositingGroup()
            }
        }
        // Hide immediately when music pauses; smooth transition when stepping aside for keyboard typing.
        .opacity(visible ? 1 : 0)
        .animation(!model.isPlaying ? nil : (active ? .easeInOut(duration: 0.5) : .easeOut(duration: 0.18)),
                   value: visible)
        .ignoresSafeArea()
    }

    /// The album cover when that is enabled (default), otherwise the style's own colors.
    @ViewBuilder
    private func background(resting: Bool) -> some View {
        if coverWallpaper, model.artwork != nil {
            LiveWallpaper(model: model, onLockScreen: true, resting: resting)
        } else {
            let colors = (StyleInfo.all.first { $0.theme == model.theme } ?? StyleInfo.all[0]).colors
            ZStack {
                colors[0]
                RadialGradient(colors: [(model.artwork?.accent ?? colors[1]).opacity(0.6), .clear],
                               center: UnitPoint(x: 0.75, y: 0.25), startRadius: 0, endRadius: 900)
                RadialGradient(colors: [colors[1].opacity(0.45), .clear],
                               center: UnitPoint(x: 0.15, y: 0.8), startRadius: 0, endRadius: 760)
                Grain().opacity(0.14)
            }
        }
    }
}

private struct LockClock: View {
    var size: Double

    var body: some View {
        TimelineView(.periodic(from: .now, by: 1)) { context in
            VStack(spacing: 2) {
                Text(context.date.formatted(.dateTime.weekday(.wide).month(.wide).day()))
                    .font(.system(size: size * 0.21, weight: .semibold, design: .rounded))
                    .foregroundStyle(.white.opacity(0.8))
                Text(context.date.formatted(.dateTime.hour(.defaultDigits(amPM: .omitted)).minute()))
                    .font(.system(size: size, weight: .bold, design: .rounded))
                    .tracking(-size * 0.02)
                    .monospacedDigit()
                    .foregroundStyle(LinearGradient(
                        colors: [.white, .white.opacity(0.85)],
                        startPoint: .top, endPoint: .bottom))
            }
            .shadow(color: .black.opacity(0.28), radius: 10, y: 2)
        }
    }
}

/// A window-server space above the lock screen.
@MainActor
private struct SkyLightSpace {
    private typealias MainConnection = @convention(c) () -> Int32
    private typealias Create = @convention(c) (Int32, Int32, Int32) -> Int32
    private typealias SetLevel = @convention(c) (Int32, Int32, Int32) -> Int32
    private typealias Show = @convention(c) (Int32, CFArray) -> Int32
    private typealias Add = @convention(c) (Int32, Int32, CFArray, Int32) -> Int32
    private typealias Destroy = @convention(c) (Int32, Int32) -> Int32

    /// The level of notifications on a locked screen.
    private static let aboveLockScreen: Int32 = 400

    private let connection: Int32
    let id: Int32
    private let addWindows: Add
    private let hideSpace: Show?
    private let destroySpace: Destroy?

    init?() {
        guard let library = dlopen("/System/Library/PrivateFrameworks/SkyLight.framework/Versions/A/SkyLight", RTLD_NOW),
              let mainConnection = dlsym(library, "SLSMainConnectionID"),
              let create = dlsym(library, "SLSSpaceCreate"),
              let setLevel = dlsym(library, "SLSSpaceSetAbsoluteLevel"),
              let show = dlsym(library, "SLSShowSpaces"),
              let add = dlsym(library, "SLSSpaceAddWindowsAndRemoveFromSpaces") else { return nil }
        connection = unsafeBitCast(mainConnection, to: MainConnection.self)()
        id = unsafeBitCast(create, to: Create.self)(connection, 1, 0)
        guard id != 0 else { return nil }
        _ = unsafeBitCast(setLevel, to: SetLevel.self)(connection, id, Self.aboveLockScreen)
        _ = unsafeBitCast(show, to: Show.self)(connection, [id] as CFArray)
        addWindows = unsafeBitCast(add, to: Add.self)
        hideSpace = dlsym(library, "SLSHideSpaces").map { unsafeBitCast($0, to: Show.self) }
        destroySpace = dlsym(library, "SLSSpaceDestroy").map { unsafeBitCast($0, to: Destroy.self) }
    }

    /// Takes the space off the screen and deletes it. False if macOS lacks the calls.
    @discardableResult
    func remove() -> Bool {
        guard let hideSpace, let destroySpace else { return false }
        _ = hideSpace(connection, [id] as CFArray)
        _ = destroySpace(connection, id)
        return true
    }

    /// Moves a window into this space. Zero means success.
    func add(_ window: NSWindow) -> Int32 {
        addWindows(connection, id, [window.windowNumber] as CFArray, 7)
    }
}
