// The menu bar icon and Quick Clean.

import AppKit

final class StatusBar: NSObject, NSMenuDelegate {
    private let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
    private weak var app: AppDelegate?

    init(app: AppDelegate) {
        self.app = app
        super.init()
        let image = NSImage(systemSymbolName: "sparkles", accessibilityDescription: "Wisp")
        image?.isTemplate = true
        item.button?.image = image
        item.button?.toolTip = "Wisp"
        let menu = NSMenu()
        menu.delegate = self
        menu.autoenablesItems = false
        item.menu = menu
    }

    func remove() { NSStatusBar.system.removeStatusItem(item) }

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        func add(_ title: String, _ action: Selector? = nil, target: AnyObject? = nil, enabled: Bool = true) {
            let i = NSMenuItem(title: title, action: action, keyEquivalent: "")
            i.target = target
            i.isEnabled = enabled && action != nil
            menu.addItem(i)
        }
        Engine.shared.refreshDisk()
        let disk = Engine.shared.disk
        if disk.total > 0 { add("\(Fmt.gb(disk.free)) free of \(Fmt.gb(disk.total))") }
        menu.addItem(.separator())
        add(QuickClean.shared.busy ? "Quick Clean is working…" : "Quick Clean…",
            #selector(quickClean), target: self, enabled: !QuickClean.shared.busy)
        if let last = QuickClean.shared.lastResult { add(last) }
        menu.addItem(.separator())
        add("Open Wisp", #selector(openWisp), target: self)
        add("Uninstall an App…", #selector(openApps), target: self)
        add("Preferences…", #selector(AppDelegate.openPreferences), target: app)
        if case .available(let release) = UpdateModel.shared.state {
            add("Update to Wisp \(release.version)…", #selector(AppDelegate.checkForUpdates), target: app)
        } else {
            add("Check for Updates…", #selector(AppDelegate.checkForUpdates), target: app)
        }
        menu.addItem(.separator())
        add("Quit Wisp", #selector(NSApplication.terminate(_:)), target: NSApp)
    }

    @objc private func quickClean() { QuickClean.shared.start() }
    @objc private func openWisp() { app?.showWindow(tab: .clean) }
    @objc private func openApps() { app?.showWindow(tab: .apps) }
}

/// Safe categories only, previewed first and run only after you agree.
final class QuickClean {
    static let shared = QuickClean()
    private(set) var busy = false
    private(set) var lastResult: String?

    private func alert(_ title: String, _ text: String, buttons: [String]) -> Bool {
        NSApp.activate(ignoringOtherApps: true)
        let a = NSAlert()
        a.messageText = title
        a.informativeText = text
        buttons.forEach { a.addButton(withTitle: $0) }
        return a.runModal() == .alertFirstButtonReturn
    }

    func start() {
        guard !busy, !Engine.isDemo else { return }
        busy = true
        let started = Engine.shared.quickPreview { [weak self] found, ok in
            guard let self = self else { return }
            defer { self.busy = false }
            guard ok else { _ = self.alert("Wisp is busy", "Another clean is running. Try again in a moment.", buttons: ["OK"]); return }
            guard !found.isEmpty else { _ = self.alert("Nothing to clean", "The quick categories are already empty.", buttons: ["OK"]); return }
            let total = found.reduce(0) { $0 + max($1.kb, 0) }
            let lines = found.map { "• \($0.title)  \(Fmt.size($0.kb))" }.joined(separator: "\n")
            let agreed = self.alert("Free about \(Fmt.size(total))?",
                                    lines + "\n\nCaches and old logs only. Open apps are skipped, and logins are never touched.",
                                    buttons: ["Clean", "Cancel"])
            if agreed { self.run(found) }
        }
        if !started { busy = false }
    }

    private func run(_ found: [(id: String, title: String, kb: Double)]) {
        busy = true
        let started = Engine.shared.quickRun(found) { [weak self] freed in
            guard let self = self else { return }
            self.busy = false
            if let kb = freed {
                let time = DateFormatter.localizedString(from: Date(), dateStyle: .none, timeStyle: .short)
                self.lastResult = "Freed \(Fmt.size(kb)) at \(time)"
                _ = self.alert("Freed \(Fmt.size(kb))", "The details are in History.", buttons: ["OK"])
            } else {
                _ = self.alert("Quick Clean did not finish", "Open Wisp and look at the log folder in Preferences.", buttons: ["OK"])
            }
        }
        if !started { busy = false }
    }
}
