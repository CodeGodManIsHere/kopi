import SwiftUI
import LyricsCore

@main
enum Main {
    @MainActor
    static func main() {
        // `Kopi --update-check` asks GitHub for the newest release, prints it and exits.
        if CommandLine.arguments.contains("--update-check") {
            Task {
                let release = try? await Release.latest()
                let mine = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "?"
                print("installed \(mine), latest \(release?.version ?? "unknown"), newer: \(release?.isNewer(than: mine) ?? false)")
                exit(0)
            }
            RunLoop.main.run()
        }
        // `Lyrics --snapshot <folder>` renders the demo thread to PNG files and exits.
        let args = CommandLine.arguments
        if let flag = args.firstIndex(of: "--snapshot"), args.count > flag + 1 {
            let folder = URL(fileURLWithPath: args[flag + 1], isDirectory: true)
            _ = NSApplication.shared
            Task { @MainActor in
                await Snapshot.write(to: folder)
                exit(0)
            }
            RunLoop.main.run()
        } else if let flag = args.firstIndex(of: "--film"), args.count > flag + 1 {
            let folder = URL(fileURLWithPath: args[flag + 1], isDirectory: true)
            _ = NSApplication.shared
            // `--lyrics <file.lrc>` records that song instead of the practice lines.
            let lyrics = args.firstIndex(of: "--lyrics").flatMap { args.count > $0 + 1 ? URL(fileURLWithPath: args[$0 + 1]) : nil }
            Task { @MainActor in
                await Film.write(to: folder, lyrics: lyrics)
                exit(0)
            }
            RunLoop.main.run()
        } else {
            LyricsApp.main()
        }
    }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSWindowDelegate {
    /// SwiftUI wraps the delegate, so pages reach it through here.
    static weak var current: AppDelegate?
    let model = AppModel()
    private(set) lazy var surfaces = Surfaces(model: model)
    private var lockScreen: LockScreen?
    let hotKeys = HotKeys()
    private(set) lazy var updater = Updater(model: model)
    private var controls: NSWindow?
    private var tapping: NSWindow?

    func showTapping() {
        if tapping == nil {
            let window = NSWindow(contentViewController: NSHostingController(
                rootView: TapView(model: model) { [weak self] in self?.tapping?.close() }))
            window.title = "Time the words"
            window.styleMask = [.titled, .closable]
            window.isReleasedWhenClosed = false
            window.level = .modalPanel
            window.delegate = self
            window.center()
            tapping = window
        }
        model.isTapping = true
        tapping?.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    /// Runs what a keyboard shortcut asks for.
    func perform(_ action: ShortcutAction) {
        let defaults = UserDefaults.standard
        func flip(_ key: String, default fallback: Bool) {
            defaults.set(!(defaults.object(forKey: key) as? Bool ?? fallback), forKey: key)
        }
        switch action {
        case .lyrics: flip("hidden", default: false)
        case .edgeLight: flip("edgeLight", default: true)
        case .lockScreen: flip("lockScreen", default: true)
        case .wordEffects: flip("wordEffects", default: true)
        case .maps:
            flip("showMaps", default: true)
            model.chooseTheme()
        case .nextStyle:
            if model.isRotateMode() {
                model.advanceRotation()
            } else {
                let all = Theme.allCases
                let now = Theme(rawValue: defaults.string(forKey: "theme") ?? "") ?? model.theme
                let next = all[((all.firstIndex(of: now) ?? 0) + 1) % all.count]
                defaults.set(next.rawValue, forKey: "theme")
                model.chooseTheme()
            }
        case .openKopi:
            // Menu-bar-only app: no standalone window to open.
            break
        }
        if action == .lyrics || action == .edgeLight { surfaces.refresh() }
        SyncLog.write("shortcut: \(action.rawValue)")
    }

    /// Opens the window on the settings page, as the Settings menu item does.
    func showSettings() {
        showControls(page: .settings)
    }

    /// Opens the gallery and settings window.
    func showControls(page: Page? = nil) {
        if controls == nil {
            let window = NSWindow(contentViewController:
                NSHostingController(rootView: GalleryView(model: model, surfaces: surfaces,
                                                           page: page ?? .styles)))
            window.title = "kopi"
            window.titleVisibility = .hidden
            window.titlebarAppearsTransparent = true
            window.styleMask = [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView]
            // An empty toolbar makes the title bar taller, so the close, minimize and zoom buttons
            // sit in from the corner and level with the controls drawn beside them.
            window.toolbar = NSToolbar()
            window.toolbarStyle = .unified
            window.isReleasedWhenClosed = false
            // An ordinary window to Mission Control and Spaces: it can be moved between desktops,
            // cycled with the keyboard and taken full screen.
            window.collectionBehavior = [.managed, .participatesInCycle, .fullScreenPrimary]
            window.setContentSize(NSSize(width: 1080, height: 720))
            window.delegate = self
            window.center()
            window.setFrameAutosaveName("gallery")
            controls = window
        }
        else if let page {
            NotificationCenter.default.post(name: .showKopiPage, object: page)
        }
        controls?.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    // The lyrics step aside while this window is being used. Its level is never changed:
    // doing so while Mission Control was bringing it forward dropped it behind other windows.
    func windowDidBecomeKey(_ notification: Notification) {
        if notification.object as? NSWindow === controls { browsing(true) }
    }
    func windowDidResignKey(_ notification: Notification) {
        if notification.object as? NSWindow === controls { browsing(false) }
    }
    func windowDidChangeScreen(_ notification: Notification) {
        if notification.object as? NSWindow === controls { placeBrowsing() }
    }

    private func browsing(_ on: Bool) {
        model.isBrowsing = on
        placeBrowsing()
    }

    /// The lyrics only make way for a window on their own display.
    private func placeBrowsing() {
        func id(_ screen: NSScreen?) -> NSNumber? {
            screen?.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber
        }
        let covers = model.isBrowsing && id(controls?.screen) == id(surfaces.screen)
        if model.coversLyrics != covers { model.coversLyrics = covers }
    }

    func windowDidChangeOcclusionState(_ notification: Notification) {
        guard let window = notification.object as? NSWindow, window === controls else { return }
        model.windowUnseen = !window.occlusionState.contains(.visible)
    }

    /// Released on close, so previews stop drawing.
    func windowWillClose(_ notification: Notification) {
        if notification.object as? NSWindow === tapping {
            model.isTapping = false
            tapping?.contentViewController = nil
            tapping = nil
            return
        }
        model.windowUnseen = false
        controls?.contentViewController = nil
        controls = nil
        browsing(false)
    }

    static func openAutomationSettings() {
        let url = "x-apple.systempreferences:com.apple.preference.security?Privacy_Automation"
        NSWorkspace.shared.open(URL(string: url)!)
    }

    static func quit(_ model: AppModel) {
        current?.surfaces.stop()
        model.stop()
        NSApp.terminate(nil)
    }

    func applicationWillTerminate(_ notification: Notification) {
        surfaces.stop()
        model.stop()
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        Self.current = self
        UserDefaults.standard.register(defaults: [
            "theme": AppModel.rotateThemeID,
            "rotateSeconds": AppModel.defaultRotateSeconds,
            "defaultOffset": LyricOffset.defaultValue,
            "coverWallpaper": true,
            "lockScreen": true,
            "mode": DisplayMode.wallpaper.rawValue,
            "hideInFullscreen": true,
            "hideWhenQuiet": true,
            "edgeLight": true,
            "wordEffects": true,
            "wordByWord": true,
            "showMaps": true,
            "cameraMotion": true,
            "listen": true,
        ])
        if CommandLine.arguments.contains("--demo") { model.setDemo(true) }
        // A fresh launch always shows the lyrics on wallpaper/lockscreen and pauses in fullscreen.
        UserDefaults.standard.set(false, forKey: "hidden")
        UserDefaults.standard.set(true, forKey: "hideInFullscreen")
        // Menu-bar-only agent: no Dock icon and no standalone app window.
        NSApp.setActivationPolicy(.accessory)
        surfaces.moved = { [weak self] in self?.placeBrowsing() }
        surfaces.refresh()
        lockScreen = LockScreen(model: model)
        hotKeys.perform = { [weak self] in self?.perform($0) }
        hotKeys.start()
        model.start()
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        false
    }
}

struct LyricsApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate

    /// The icon's shape in one color, which macOS tints for the menu bar.
    private static let glyph: NSImage = {
        let image = Bundle.main.url(forResource: "MenuBar", withExtension: "png").flatMap { NSImage(contentsOf: $0) }
            ?? NSImage(systemSymbolName: "waveform", accessibilityDescription: "kopi bar")!
        image.size = NSSize(width: 18, height: 18)
        image.isTemplate = true
        return image
    }()

    var body: some Scene {
        MenuBarExtra {
            MenuPanel(model: delegate.model, delegate: delegate)
        } label: {
            Image(nsImage: Self.glyph).accessibilityLabel("kopi bar")
        }
        // A panel rather than a plain menu, so it can show the cover, playback buttons and settings.
        .menuBarExtraStyle(.window)
    }
}
