// The menu bar icon, and the panel that opens from it.

import SwiftUI
import AppKit
import Combine

final class StatusBar: NSObject {
    private let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
    private weak var app: AppDelegate?
    private var panel: Panel?
    private var watchers: [Any] = []
    private var timer: Timer?                 // follows the disk, about twice a minute
    private var spin: Timer?                  // runs only while something is being cleaned
    private var changes: Set<AnyCancellable> = []
    private var angle: CGFloat = 0

    init(app: AppDelegate) {
        self.app = app
        super.init()
        item.button?.toolTip = "Wisp"
        item.button?.target = self
        item.button?.action = #selector(clicked)
        item.button?.sendAction(on: [.leftMouseUp, .rightMouseUp])
        item.button?.imagePosition = .imageLeading
        redraw()
        timer = Timer.scheduledTimer(withTimeInterval: 30, repeats: true) { [weak self] _ in Engine.shared.refreshDisk(); self?.redraw() }
        timer?.tolerance = 10
        Engine.shared.$phase.map { $0 == .cleaning }.combineLatest(QuickClean.shared.$state.map { if case .cleaning = $0 { return true }; return false })
            .map { $0 || $1 }.removeDuplicates().receive(on: DispatchQueue.main).sink { [weak self] in self?.setWorking($0) }.store(in: &changes)
        AppsModel.shared.$unfinished.map { $0.isEmpty }.removeDuplicates().receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.redraw() }.store(in: &changes)
    }

    func remove() { close(); timer?.invalidate(); spin?.invalidate(); changes = []; NSStatusBar.system.removeStatusItem(item) }

    private func setWorking(_ working: Bool) {
        spin?.invalidate(); spin = nil; angle = 0
        redraw(spinning: working)
        guard working else { return }
        spin = Timer.scheduledTimer(withTimeInterval: 0.08, repeats: true) { [weak self] _ in
            guard let self = self else { return }
            self.angle -= 0.28
            self.redraw(spinning: true)
        }
    }

    func redraw(spinning: Bool = false) {
        let disk = Engine.shared.disk
        let needsYou = !AppsModel.shared.unfinished.isEmpty
        item.button?.image = StatusBar.icon(full: disk.fraction, angle: spinning ? angle : nil, dot: needsYou)
        item.button?.title = AppSettings.showFreeSpace && disk.total > 0 ? " " + Fmt.gb(disk.free).replacingOccurrences(of: ".0 GB", with: " GB") : ""
        item.button?.font = .monospacedDigitSystemFont(ofSize: 12, weight: .medium)
    }

    /// A small ring that fills up like the disk does, around Wisp's spark.
    static func icon(full: Double, angle: CGFloat?, dot: Bool) -> NSImage {
        let image = NSImage(size: NSSize(width: 18, height: 18), flipped: false) { r in
            let c = NSPoint(x: r.midX, y: r.midY)
            func arc(_ from: CGFloat, _ to: CGFloat, _ alpha: CGFloat) {
                let p = NSBezierPath()
                p.appendArc(withCenter: c, radius: 7.4, startAngle: from, endAngle: to, clockwise: true)
                p.lineWidth = 1.7; p.lineCapStyle = .round
                NSColor.black.withAlphaComponent(alpha).setStroke(); p.stroke()
            }
            arc(90, -269.9, 0.28)
            if let a = angle { let d = a * 180 / .pi; arc(90 + d, 90 + d - 100, 1) }
            else { arc(90, 90 - 360 * CGFloat(max(min(full, 0.999), 0.02)), 1) }
            let spark = NSBezierPath()
            let big: CGFloat = 4.3, small: CGFloat = 1.05
            for i in 0..<8 {
                let t = CGFloat(i) * .pi / 4 + .pi / 2, d = i % 2 == 0 ? big : small * 1.25
                let p = NSPoint(x: c.x + cos(t) * d, y: c.y + sin(t) * d)
                i == 0 ? spark.move(to: p) : spark.line(to: p)
            }
            spark.close(); NSColor.black.setFill(); spark.fill()
            if dot { NSBezierPath(ovalIn: NSRect(x: 12.6, y: 12.6, width: 5, height: 5)).fill() }
            return true
        }
        image.isTemplate = true
        image.accessibilityDescription = "Wisp"
        return image
    }

    // MARK: Opening and closing

    @objc private func clicked() {
        if NSApp.currentEvent?.type == .rightMouseUp { showMenu(); return }
        panel?.isVisible == true ? close() : open()
    }

    private func open() {
        guard let button = item.button, let window = button.window else { return }
        SystemStats.shared.start()
        Engine.shared.refreshDisk()
        AppsModel.shared.loadJournals()
        QuickClean.shared.lookIfStale()
        let spot = window.convertToScreen(button.convert(button.bounds, to: nil))
        let screen = (window.screen ?? NSScreen.main ?? NSScreen.screens.first)?.visibleFrame ?? .zero
        let p = Panel(contentRect: .zero)
        // The panel hangs from the menu bar: when a card appears or goes, only its lower edge moves.
        let place: (CGFloat) -> Void = { [weak p] height in
            guard let p = p, height > 0 else { return }
            let width: CGFloat = 336
            // With a full or hidden menu bar the icon has no place on screen, so use the corner instead.
            let seen = NSScreen.screens.contains { $0.frame.intersects(spot) }
            let top = seen ? min(spot.minY, screen.maxY) - 6 : screen.maxY - 6, middle = seen ? spot.midX : screen.maxX
            let x = min(max(middle - width / 2, screen.minX + 8), screen.maxX - width - 8)
            p.setFrame(NSRect(x: x, y: top - height, width: width, height: height), display: true)
        }
        let host = NSHostingView(rootView: PanelView(open: { [weak self] in self?.close(); self?.app?.showWindow(tab: $0) },
                                                     updates: { [weak self] in self?.close(); self?.app?.checkForUpdates() },
                                                     resized: { h in DispatchQueue.main.async { place(h) } }))
        let box = NSView()
        box.addSubview(host)
        host.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([host.topAnchor.constraint(equalTo: box.topAnchor), host.leadingAnchor.constraint(equalTo: box.leadingAnchor)])
        p.contentView = box
        p.onEscape = { [weak self] in self?.close() }
        panel = p
        place(host.fittingSize.height)
        p.alphaValue = 0
        p.makeKeyAndOrderFront(nil)
        NSAnimationContext.runAnimationGroup { $0.duration = 0.14; p.animator().alphaValue = 1 }
        button.highlight(true)

        // Any click that is not in the panel closes it. The icon itself is left out, because it toggles.
        let clicks: NSEvent.EventTypeMask = [.leftMouseDown, .rightMouseDown]
        if let w = NSEvent.addGlobalMonitorForEvents(matching: clicks, handler: { [weak self] _ in self?.close() }) { watchers.append(w) }
        if let w = NSEvent.addLocalMonitorForEvents(matching: clicks, handler: { [weak self] event in
            if let self = self, event.window !== self.panel, event.window !== self.item.button?.window { self.close() }
            return event
        }) { watchers.append(w) }
        spaces = NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.activeSpaceDidChangeNotification, object: nil, queue: .main) { [weak self] _ in self?.close() }
    }
    private var spaces: NSObjectProtocol?

    func close() {
        SystemStats.shared.stop()
        watchers.forEach { NSEvent.removeMonitor($0) }
        watchers = []
        if let s = spaces { NSWorkspace.shared.notificationCenter.removeObserver(s); spaces = nil }
        item.button?.highlight(false)
        panel?.orderOut(nil)
        panel?.contentView = nil
        panel = nil
    }

    /// Right-click keeps a plain menu for the few things people expect there.
    private func showMenu() {
        close()
        let menu = NSMenu()
        for (title, action, target) in [("Open Wisp", #selector(openWisp), self as AnyObject), ("Preferences…", #selector(AppDelegate.openPreferences), app as AnyObject),
                                        ("Check for Updates…", #selector(AppDelegate.checkForUpdates), app as AnyObject), ("Quit Wisp", #selector(NSApplication.terminate(_:)), NSApp as AnyObject)] {
            let i = NSMenuItem(title: title, action: action, keyEquivalent: ""); i.target = target; menu.addItem(i)
        }
        item.menu = menu
        item.button?.performClick(nil)
        item.menu = nil
    }
    @objc private func openWisp() { app?.showWindow(tab: .clean) }
}

/// A borderless window, so the panel can have Wisp's own look.
private final class Panel: NSPanel {
    var onEscape: () -> Void = {}
    init(contentRect: NSRect) {
        super.init(contentRect: contentRect, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        isOpaque = false; backgroundColor = .clear; hasShadow = true
        level = .popUpMenu
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient]
        appearance = NSAppearance(named: .darkAqua)
    }
    override var canBecomeKey: Bool { true }
    override func cancelOperation(_ sender: Any?) { onEscape() }
}

// MARK: - Quick Clean

/// The safe, fast categories only. Looks by itself when the panel opens; cleans only when pressed.
final class QuickClean: ObservableObject {
    static let shared = QuickClean()
    typealias Found = (id: String, title: String, kb: Double)
    enum State { case idle, looking, found([Found]), cleaning, done(Double), failed(String) }

    @Published private(set) var state: State = .idle
    private var lookedAt = Date.distantPast

    var isCleaning: Bool { if case .cleaning = state { return true }; return false }
    var busy: Bool { switch state { case .looking, .cleaning: return true; default: return false } }

    func lookIfStale() {
        if Engine.isDemo { state = .found([("browsers", "Browser caches", 420_000), ("appcaches", "App caches", 260_000), ("logs", "Old logs", 58_000)]); return }
        if case .done = state, Date().timeIntervalSince(lookedAt) < 60 { return }
        guard !busy, Date().timeIntervalSince(lookedAt) > 600 || !hasResult else { return }
        look()
    }
    /// The main window cleaned something, so an old result would be wrong.
    func forget() { if case .found = state { state = .idle } }
    private var hasResult: Bool { if case .found = state { return true }; return false }

    private func look() {
        state = .looking
        lookedAt = Date()
        let started = Engine.shared.quickPreview { [weak self] found, ok in
            self?.state = ok ? .found(found.filter { $0.kb > 0 }) : .failed("Wisp is busy in its window")
        }
        if !started { state = .idle }
    }

    func clean() {
        guard case .found(let found) = state, !found.isEmpty, !Engine.isDemo, !Engine.isSnapshotRun else { return }
        state = .cleaning
        let started = Engine.shared.quickRun(found) { [weak self] freed in
            self?.lookedAt = Date()
            self?.state = freed.map(State.done) ?? .failed("That did not finish. The log has the details.")
        }
        if !started { state = .failed("Wisp is busy in its window") }
    }
}
