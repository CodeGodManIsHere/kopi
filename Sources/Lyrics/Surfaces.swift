import AppKit
import SwiftUI
import Combine
import CoreGraphics
import LyricsCore

enum DisplayMode: String, CaseIterable {
    case wallpaper = "On wallpaper"
    case overlay = "Over the desktop"
    case window = "In a window"
}

/// Where the message thread sits on the screen.
enum OverlaySide: String, CaseIterable {
    case playful = "Full screen, playful"
    case spread = "Spread to the edges"
    case left = "Left column", center = "Center column", right = "Right column"
}

enum BubbleSize: Double, CaseIterable {
    case small = 20, medium = 24, large = 30
    var name: String { self == .small ? "Small" : self == .medium ? "Medium" : "Large" }
}

extension NSPanel {
    /// A borderless, see-through panel that never takes over from the app in use.
    static func seeThrough(_ content: NSHostingView<some View>, frame: NSRect = .zero) -> NSPanel {
        let panel = NSPanel(contentRect: frame, styleMask: [.borderless, .nonactivatingPanel],
                            backing: .buffered, defer: false)
        panel.isReleasedWhenClosed = false
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        // The content must follow the panel's size, never set it.
        content.sizingOptions = []
        content.frame = NSRect(origin: .zero, size: frame.size)
        content.autoresizingMask = [.width, .height]
        panel.contentView = content
        return panel
    }
}

/// Detects per-display native fullscreen Spaces (SkyLight `type == 4`) and borderless fullscreen windows,
/// so wallpaper/lyrics pause cleanly during fullscreen and appear instantly when returning to the desktop.
@MainActor
private final class FullscreenMonitor {
    private typealias MainConn = @convention(c) () -> Int32
    private typealias CopySpaces = @convention(c) (Int32) -> CFArray?

    private let model: AppModel
    private let connection: Int32
    private let copySpaces: CopySpaces?
    private var observers: [NSObjectProtocol] = []
    private var timer: Timer?
    private let ignoredOwners: Set<String> = [
        "Finder", "Dock", "Window Server", "Control Center", "Notification Center", "Spotlight", "kopi bar", "kopi"
    ]

    init(model: AppModel) {
        self.model = model
        if let lib = dlopen("/System/Library/PrivateFrameworks/SkyLight.framework/Versions/A/SkyLight", RTLD_NOW),
           let mainConn = dlsym(lib, "SLSMainConnectionID"),
           let copy = dlsym(lib, "CGSCopyManagedDisplaySpaces") {
            connection = unsafeBitCast(mainConn, to: MainConn.self)()
            copySpaces = unsafeBitCast(copy, to: CopySpaces.self)
        } else {
            connection = 0
            copySpaces = nil
        }
    }

    func start() {
        let ws = NSWorkspace.shared.notificationCenter
        for name in [NSWorkspace.activeSpaceDidChangeNotification,
                     NSWorkspace.didActivateApplicationNotification,
                     NSWorkspace.didDeactivateApplicationNotification] {
            observers.append(ws.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.check() }
            })
        }
        observers.append(NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.check() }
            })
        // Fast check catches borderless fullscreen windows (games/browsers) that don't switch Spaces.
        let timer = Timer(timeInterval: 0.35, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, self.model.isPlaying, !self.model.isAsleep, !self.model.isLocked else { return }
                self.check()
            }
        }
        timer.tolerance = 0.1
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
        check()
    }

    func stop() {
        timer?.invalidate()
        timer = nil
        let ws = NSWorkspace.shared.notificationCenter
        observers.forEach {
            ws.removeObserver($0)
            NotificationCenter.default.removeObserver($0)
        }
        observers = []
    }

    func check() {
        let screens = NSScreen.screens
        var nativeSpaces = Set<CGDirectDisplayID>()
        var displaysByUUID: [String: CGDirectDisplayID] = [:]
        for screen in screens {
            guard let id = Self.displayID(of: screen) else { continue }
            if let uuid = CGDisplayCreateUUIDFromDisplayID(id)?.takeRetainedValue() {
                displaysByUUID[CFUUIDCreateString(nil, uuid) as String] = id
            }
        }

        // 1. Native macOS fullscreen Spaces (`type == 4`).
        if let copySpaces, let entries = copySpaces(connection) as? [[String: Any]] {
            for entry in entries {
                guard let identifier = entry["Display Identifier"] as? String,
                      let current = entry["Current Space"] as? [String: Any],
                      let spaceType = current["type"] as? Int else { continue }
                if spaceType == 4 {
                    if let matched = displaysByUUID[identifier] {
                        nativeSpaces.insert(matched)
                    } else if identifier == "Main", let main = NSScreen.screens.first.flatMap(Self.displayID(of:)) {
                        nativeSpaces.insert(main)
                    }
                }
            }
        }

        // 2. Borderless fullscreen windows sitting on a desktop Space.
        var allFullscreen = nativeSpaces
        if let windows = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements],
                                                    kCGNullWindowID) as? [[String: Any]] {
            let myPID = ProcessInfo.processInfo.processIdentifier
            let mainHeight = NSScreen.screens.first?.frame.height ?? 0
            for win in windows {
                guard (win[kCGWindowLayer as String] as? Int) == 0,
                      let pid = win[kCGWindowOwnerPID as String] as? Int32, pid != myPID,
                      let alpha = win[kCGWindowAlpha as String] as? Double, alpha > 0.9,
                      let owner = win[kCGWindowOwnerName as String] as? String,
                      !ignoredOwners.contains(owner),
                      let dict = win[kCGWindowBounds as String] as? NSDictionary,
                      let quartzRect = CGRect(dictionaryRepresentation: dict) else { continue }
                for screen in screens {
                    guard let id = Self.displayID(of: screen), !allFullscreen.contains(id) else { continue }
                    // Convert AppKit bottom-left frame to Quartz top-left coordinates.
                    let qScreen = CGRect(x: screen.frame.minX,
                                         y: mainHeight - screen.frame.maxY,
                                         width: screen.frame.width,
                                         height: screen.frame.height)
                    let overlap = quartzRect.intersection(qScreen)
                    if overlap.width >= qScreen.width - 2 && overlap.height >= qScreen.height - 2 {
                        allFullscreen.insert(id)
                    }
                }
            }
        }

        if model.fullscreenSpaceDisplays != nativeSpaces {
            model.fullscreenSpaceDisplays = nativeSpaces
        }
        if model.fullscreenDisplays != allFullscreen {
            model.fullscreenDisplays = allFullscreen
            SyncLog.write("fullscreen displays: \(allFullscreen.map(String.init).joined(separator: ",")) (native: \(nativeSpaces.count))")
        }
    }

    static func displayID(of screen: NSScreen?) -> CGDirectDisplayID? {
        (screen?.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)
            .map { CGDirectDisplayID($0.uint32Value) }
    }
}

/// Owns whichever surface is showing the lyrics and wallpaper.
@MainActor
final class Surfaces {
    private let model: AppModel
    private let fullscreen: FullscreenMonitor
    private var window: NSWindow?
    private var overlay: NSPanel?
    private var light: NSPanel?
    /// One per display, just above the Mac's own wallpaper and under its desktop icons.
    private var wallpapers: [(panel: NSPanel, displayID: CGDirectDisplayID?)] = []
    private var screenObserver: NSObjectProtocol?
    private var themeWatch: AnyCancellable?
    private let defaults = UserDefaults.standard

    var mode: DisplayMode {
        DisplayMode(rawValue: defaults.string(forKey: "mode") ?? "") ?? .wallpaper
    }
    var side: OverlaySide { OverlaySide(rawValue: defaults.string(forKey: "layout") ?? "") ?? .playful }
    var isHidden: Bool { defaults.bool(forKey: "hidden") }
    var showsWallpaper: Bool { defaults.object(forKey: "coverWallpaper") as? Bool ?? true }
    var showsLight: Bool { defaults.object(forKey: "edgeLight") as? Bool ?? true }

    /// The display chosen for the lyrics and edge light.
    var screen: NSScreen? {
        let wanted = defaults.string(forKey: "screen") ?? ""
        return NSScreen.screens.first(where: { $0.localizedName == wanted }) ?? NSScreen.screens.first
    }
    /// Called when the lyrics may have moved to another display.
    var moved: () -> Void = {}

    init(model: AppModel) {
        self.model = model
        self.fullscreen = FullscreenMonitor(model: model)
        screenObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated {
                    self?.refreshWallpaper()
                    self?.placeOverlay()
                    self?.moved()
                }
            }
        themeWatch = model.$theme.receive(on: RunLoop.main).sink { [weak self] _ in
            MainActor.assumeIsolated { self?.placeOverlay() }
        }
        fullscreen.start()
    }

    func stop() {
        fullscreen.stop()
        if let screenObserver { NotificationCenter.default.removeObserver(screenObserver) }
        screenObserver = nil
    }

    /// Shows the chosen surface and closes the other one.
    func refresh() {
        let usesDesktopSurface = mode == .wallpaper || mode == .overlay
        if isHidden || !usesDesktopSurface { overlay?.close(); overlay = nil }
        if isHidden || mode != .window { window?.orderOut(nil) }
        // The edge light and wallpaper have their own switches, so they work with lyrics hidden too.
        refreshLight()
        refreshWallpaper()
        moved()
        fullscreen.check()
        guard !isHidden else { return }
        if usesDesktopSurface { showOverlay() } else { showWindow() }
    }

    func setOnTop(_ on: Bool) {
        defaults.set(on, forKey: "onTop")
        window?.level = on ? .floating : .normal
    }

    /// A see-through, click-through panel.
    private func floatingPanel(_ content: some View, frame: NSRect = .zero) -> NSPanel {
        let panel = NSPanel.seeThrough(NSHostingView(rootView: content), frame: frame)
        panel.level = .floating
        panel.hidesOnDeactivate = false
        panel.ignoresMouseEvents = true
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient, .ignoresCycle]
        return panel
    }

    private func desktopPanel(_ content: some View, level: NSWindow.Level, frame: NSRect = .zero) -> NSPanel {
        let panel = NSPanel.seeThrough(NSHostingView(rootView: content), frame: frame)
        panel.level = level
        panel.hidesOnDeactivate = false
        panel.ignoresMouseEvents = true
        // Stationary + canJoinAllSpaces WITHOUT fullScreenAuxiliary keeps the panel strictly on desktop
        // Spaces (never over fullscreen apps) and already rendered for instant reveal when swiping back.
        panel.collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle]
        return panel
    }

    private func refreshWallpaper() {
        let wanted = showsWallpaper ? NSScreen.screens : []
        if wallpapers.map(\.panel.frame) == wanted.map(\.frame) { return }
        wallpapers.forEach { $0.panel.close() }
        let level = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.desktopWindow)) + 1)
        wallpapers = wanted.map { screen in
            let id = FullscreenMonitor.displayID(of: screen)
            let panel = desktopPanel(LiveWallpaper(model: model, displayID: id), level: level, frame: screen.frame)
            panel.setFrame(screen.frame, display: true)
            panel.orderFrontRegardless()
            return (panel, id)
        }
    }

    private func refreshLight() {
        guard showsLight else { light?.close(); light = nil; return }
        let frame = screen?.frame ?? .zero
        let id = FullscreenMonitor.displayID(of: screen)
        if light != nil { light?.close(); light = nil }
        if mode == .wallpaper {
            let level = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.desktopIconWindow)) + 2)
            light = desktopPanel(LiveEdgeLight(model: model, displayID: id), level: level, frame: frame)
        } else {
            let panel = floatingPanel(LiveEdgeLight(model: model, displayID: id), frame: frame)
            panel.level = NSWindow.Level(rawValue: NSWindow.Level.floating.rawValue + 1)
            light = panel
        }
        placeOverlay()
        light?.orderFrontRegardless()
    }

    private func showOverlay() {
        let frame = screen?.frame ?? .zero
        let id = FullscreenMonitor.displayID(of: screen)
        overlay?.close()
        overlay = nil
        if mode == .wallpaper {
            // Above desktop icons, behind all regular app windows, absent from fullscreen Spaces.
            let level = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.desktopIconWindow)) + 1)
            overlay = desktopPanel(LiveStage(model: model, overlay: true, displayID: id), level: level, frame: frame)
        } else {
            overlay = floatingPanel(LiveStage(model: model, overlay: true, displayID: id), frame: frame)
        }
        placeOverlay()
        overlay?.orderFrontRegardless()
    }

    /// Messages use a full-height column; other themes use the whole screen.
    private func placeOverlay() {
        for entry in wallpapers {
            if let match = NSScreen.screens.first(where: { FullscreenMonitor.displayID(of: $0) == entry.displayID }),
               entry.panel.frame != match.frame {
                entry.panel.setFrame(match.frame, display: true)
            }
        }
        guard let screen else { return }
        light?.setFrame(screen.frame, display: true)
        guard let overlay else { return }
        let area = screen.visibleFrame
        overlay.level = mode == .wallpaper
            ? NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.desktopIconWindow)) + 1)
            : .floating
        guard model.theme == .messages else {
            overlay.setFrame(screen.frame, display: true)
            return
        }
        guard side != .spread, side != .playful else {
            overlay.setFrame(area, display: true)
            return
        }
        let width = min(760, area.width)
        let x: CGFloat
        switch side {
        case .left: x = area.minX
        case .center: x = area.midX - width / 2
        case .right, .spread, .playful: x = area.maxX - width
        }
        overlay.setFrame(NSRect(x: x, y: area.minY, width: width, height: area.height), display: true)
    }

    /// Puts the lyrics window in front, when asked.
    func bringWindowForward() {
        window?.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    private func showWindow() {
        if window == nil {
            let window = NSWindow(
                contentRect: NSRect(x: 0, y: 0, width: 460, height: 680),
                styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
                backing: .buffered, defer: false)
            window.title = "kopi bar"
            window.titleVisibility = .hidden
            window.titlebarAppearsTransparent = true
            window.isMovableByWindowBackground = true
            window.isReleasedWhenClosed = false
            window.contentMinSize = NSSize(width: 320, height: 420)
            window.collectionBehavior = [.fullScreenPrimary]
            let host = NSHostingView(rootView: WindowStage(model: model))
            host.sizingOptions = []
            window.contentView = host
            window.backgroundColor = .black
            window.appearance = NSAppearance(named: .darkAqua)
            if let area = NSScreen.main?.visibleFrame {
                window.setFrameOrigin(NSPoint(x: area.maxX - 480, y: area.midY - 360))
                window.setContentSize(NSSize(width: 460, height: 680))
            }
            window.setFrameAutosaveName("lyricsWindow")
            self.window = window
            setOnTop(defaults.bool(forKey: "onTop"))
        }
        if let working = NSApp.keyWindow, working !== window {
            window?.order(.below, relativeTo: working.windowNumber)
        } else {
            window?.makeKeyAndOrderFront(nil)
            NSApp.activate(ignoringOtherApps: true)
        }
    }
}
