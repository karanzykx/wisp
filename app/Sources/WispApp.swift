// Wisp: a window and a menu bar icon around the wisp cleaner engine (engine/wisp.sh).
// For cleaning, the app runs the bundled script, first as a preview (--dry-run) and,
// only after you confirm, for real with the exact categories you selected. Uninstalling
// apps is done by remove/, which moves files to the Trash. Updates are handled by
// update/. Built for macOS 11+ so it runs on every Apple Silicon Mac.

import SwiftUI
import AppKit

@main
enum WispMain {
    private static let delegate = AppDelegate()
    static func main() {
        let app = NSApplication.shared
        app.delegate = delegate
        app.setActivationPolicy(.regular)
        app.run()
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate, NSWindowDelegate {
    private var window: NSWindow?
    private var statusBar: StatusBar?
    private var scanned = false
    private let env = ProcessInfo.processInfo.environment

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.appearance = NSAppearance(named: .darkAqua)
        NSWindow.allowsAutomaticWindowTabbing = false
        buildMainMenu()
        updateStatusBar()
        OtherCopies.close()
        NotificationCenter.default.addObserver(self, selector: #selector(preferencesChanged),
                                               name: AppSettings.changed, object: nil)

        // Opened by macOS at login: stay quietly in the menu bar.
        let event = NSAppleEventManager.shared().currentAppleEvent
        let atLogin = event?.eventID == kAEOpenApplication
            && event?.paramDescriptor(forKeyword: keyAEPropData)?.enumCodeValue == keyAELaunchedAsLogInItem
        if atLogin && AppSettings.staysInMenuBar {
            NSApp.setActivationPolicy(.accessory)
        } else {
            showWindow()
        }

        if let demo = env["WISP_DEMO"] {
            Engine.shared.loadDemo(demo)
            if let state = env["WISP_UPDATE_DEMO"] { UpdateModel.shared.loadDemo(state) }
        }
        if !Engine.isDemo && !Engine.isSnapshotRun {
            UpdateModel.shared.startAutomaticChecks()
            SpaceWatch.shared.start()
            AppsModel.shared.loadJournals()
        }

        // Test hook: WISP_SNAPSHOT=/path/shot.png saves the window as an image and quits.
        if let path = env["WISP_SNAPSHOT"] {
            let delay = Double(env["WISP_SNAPSHOT_DELAY"] ?? "") ?? 12
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) {
                if let view = self.window?.contentView {
                    let b = view.bounds
                    // Render at 2x so README images stay sharp on Retina screens.
                    if let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(b.width * 2), pixelsHigh: Int(b.height * 2),
                                                  bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                                  colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0) {
                        rep.size = b.size
                        view.cacheDisplay(in: b, to: rep)
                        try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: path))
                    }
                }
                NSApp.terminate(nil)
            }
        }
    }

    // MARK: Window

    func showWindow(tab: Tab? = nil) {
        if let tab = tab { Navigation.shared.tab = tab }
        NSApp.setActivationPolicy(.regular)
        if window == nil {
            var size = NSSize(width: 1080, height: 720)
            if let wh = env["WISP_SIZE"]?.components(separatedBy: "x"), wh.count == 2,
               let w = Double(wh[0]), let h = Double(wh[1]) { size = NSSize(width: w, height: h) }   // test hook
            let w = NSWindow(contentRect: NSRect(origin: .zero, size: size),
                             styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
                             backing: .buffered, defer: false)
            w.title = "Wisp"
            w.titlebarAppearsTransparent = true
            w.titleVisibility = .hidden
            w.isMovableByWindowBackground = true
            w.isReleasedWhenClosed = false
            w.backgroundColor = Theme.windowColor        // any extra window area matches the app
            w.contentView = NSHostingView(rootView: RootView())
            if env["WISP_PANEL"] != nil && Engine.isSnapshotRun {      // screenshot hook: the menu bar panel by itself
                if Engine.isDemo { AppsModel.shared.load(); QuickClean.shared.lookIfStale() }
                SystemStats.shared.start()
                let host = NSHostingView(rootView: PanelView(open: { _ in }, updates: {}))
                w.contentView = host; size = host.fittingSize
                w.styleMask = [.borderless]; w.backgroundColor = .clear; w.isOpaque = false
            }
            w.setContentSize(size)
            if env["WISP_PANEL"] == nil { w.minSize = NSSize(width: 940, height: 620) }
            w.center()
            // Remembers the size and place the user gave it, but never in screenshot runs.
            if !Engine.isSnapshotRun { w.setFrameAutosaveName("WispMain") }
            w.delegate = self
            window = w
        }
        window?.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        // The first scan waits until the window is first shown, so a login launch stays quiet.
        if !scanned && !Engine.isDemo { scanned = true; OtherCopies.whenAlone { Engine.shared.scan() } }
    }

    /// Apps dropped on the Dock icon.
    func application(_ application: NSApplication, open urls: [URL]) {
        guard let url = urls.first(where: { $0.pathExtension == "app" }) else { return }
        showWindow(tab: .apps)
        AppsModel.shared.show(path: url.path)
    }

    func windowWillClose(_ notification: Notification) {
        if AppSettings.staysInMenuBar { NSApp.setActivationPolicy(.accessory) }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { !AppSettings.staysInMenuBar }
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if !flag { showWindow() }
        return true
    }
    /// Quitting in the middle of an uninstall would leave half an app, so that is finished first.
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard AppsModel.shared.isWorking else { return .terminateNow }
        let check = Timer(timeInterval: 0.3, repeats: true) { t in
            if !AppsModel.shared.isWorking { t.invalidate(); NSApp.reply(toApplicationShouldTerminate: true) }
        }
        RunLoop.main.add(check, forMode: .common)
        return .terminateLater
    }
    func applicationWillTerminate(_ notification: Notification) { Engine.shared.stopAll() }

    @objc private func preferencesChanged() { updateStatusBar() }

    private func updateStatusBar() {
        let wanted = AppSettings.showMenuBarIcon && !Engine.isSnapshotRun
        if wanted && statusBar == nil { statusBar = StatusBar(app: self) }
        if !wanted { statusBar?.remove(); statusBar = nil }
        statusBar?.redraw()
    }

    // MARK: Menus

    @objc func openPreferences() { showWindow(tab: .preferences) }
    @objc func openAbout() { Navigation.shared.pane = .about; showWindow(tab: .preferences) }
    @objc func checkForUpdates() {
        Navigation.shared.pane = .updates
        showWindow(tab: .preferences)
        UpdateModel.shared.check(userInitiated: true)
    }
    @objc func rescan() { showWindow(tab: .clean); Engine.shared.scan() }

    private func buildMainMenu() {
        let main = NSMenu()
        func submenu(_ title: String, _ items: [NSMenuItem]) {
            let holder = NSMenuItem()
            let menu = NSMenu(title: title)
            items.forEach(menu.addItem)
            holder.submenu = menu
            main.addItem(holder)
        }
        func item(_ title: String, _ action: Selector?, _ key: String = "", own: Bool = false) -> NSMenuItem {
            let i = NSMenuItem(title: title, action: action, keyEquivalent: key)
            if own { i.target = self }
            return i
        }
        submenu("Wisp", [item("About Wisp", #selector(openAbout), own: true),
                         item("Check for Updates…", #selector(checkForUpdates), own: true), .separator(),
                         item("Preferences…", #selector(openPreferences), ",", own: true), .separator(),
                         item("Hide Wisp", #selector(NSApplication.hide(_:)), "h"), .separator(),
                         item("Quit Wisp", #selector(NSApplication.terminate(_:)), "q")])
        submenu("Edit", [item("Undo", Selector(("undo:")), "z"), item("Redo", Selector(("redo:")), "Z"), .separator(),
                         item("Cut", #selector(NSText.cut(_:)), "x"), item("Copy", #selector(NSText.copy(_:)), "c"),
                         item("Paste", #selector(NSText.paste(_:)), "v"),
                         item("Select All", #selector(NSText.selectAll(_:)), "a")])
        submenu("Clean", [item("Rescan", #selector(rescan), "r", own: true)])
        submenu("Window", [item("Minimize", #selector(NSWindow.performMiniaturize(_:)), "m"),
                           item("Close", #selector(NSWindow.performClose(_:)), "w")])
        NSApp.mainMenu = main
    }
}
