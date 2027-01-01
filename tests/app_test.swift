// Checks the parts of the app that decide things: what it remembers, what it says about disk space,
// when it asks, and whether the live readings make sense. Run by tests/app.sh in a throwaway home.

import Foundation
import AppKit

var passed = 0, failed = 0
func expect(_ what: String, _ ok: Bool) {
    if ok { passed += 1 } else { failed += 1 }
    print("  \(ok ? "✓" : "✗") \(what)")
}
func settle(_ seconds: Double = 0.2) { RunLoop.main.run(until: Date().addingTimeInterval(seconds)) }

@main enum AppTest {
    static func main() {
        let now = Date(), hour = 3600.0, day = 86_400.0, gb = 1_073_741_824.0
        typealias Look = SpaceWatch.Look

        print("\nWhere the space went")
        expect("one look says nothing yet", SpaceWatch.tell([Look(date: now, free: 50 * gb, sizes: nil)], now: now) == nil)
        expect("a look from an hour ago is too recent to compare",
               SpaceWatch.tell([Look(date: now - hour, free: 60 * gb, sizes: nil), Look(date: now, free: 50 * gb, sizes: nil)], now: now) == nil)
        let looks = [Look(date: now - 5 * day, free: 90 * gb, sizes: ["Editor": 1_000_000]),
                     Look(date: now - 2 * day, free: 60 * gb, sizes: ["Editor": 1_000_000, "Browser": 5_000_000, "Gone": 9_000_000]),
                     Look(date: now, free: 56 * gb, sizes: ["Editor": 3_000_000, "Browser": 5_050_000, "New": 8_000_000])]
        let story = SpaceWatch.tell(looks, now: now)
        expect("compares with about two days ago", story.map { abs($0.since.timeIntervalSince(now - 2 * day)) < 1 } == true)
        expect("free space change is right", story.map { abs($0.change + 4 * gb) < 1 } == true)
        expect("names what grew, skips small changes and new apps", story?.grew.map { $0.name } == ["Editor"])
        expect("says it in plain words", story.map { SpaceWatch.headline($0, now: now) } == "4.00 GB less free than 2 days ago")
        expect("a month away compares nothing", SpaceWatch.tell([looks[0], Look(date: now + 30 * day, free: gb, sizes: nil)], now: now + 30 * day) == nil)
        let many = (0..<2000).map { Look(date: now - Double($0) * hour, free: gb, sizes: $0 % 24 == 0 ? [:] : nil) }
        expect("the record stays small", SpaceWatch.thin(many, now: now).count < 90)

        print("\nLive readings")
        let a = SystemStats.cpuTicks(); Thread.sleep(forTimeInterval: 0.3); let b = SystemStats.cpuTicks()
        expect("processor time moves forward", a != nil && b != nil && b!.total > a!.total && b!.busy >= a!.busy)
        expect("memory is a share between 5% and 100%", (0.05...1).contains(SystemStats.memoryShare()))
        expect("memory pressure has a known level", [1, 2, 4].contains(SystemStats.pressure()))
        let n1 = SystemStats.networkBytes(), n2 = SystemStats.networkBytes()
        expect("network counters never go back", n2.down >= n1.down && n2.up >= n1.up)
        SystemStats.shared.start(); settle(2); SystemStats.shared.stop()
        let trail = SystemStats.shared.trail; settle(2)
        expect("stops measuring when the panel closes", SystemStats.shared.trail == trail)

        print("\nAsking")
        let c = Consent.shared
        var ran = 0
        c.choice = true
        c.ask("Test", [], button: "Go") { ran += 1 }
        expect("asks first when told to", ran == 0 && c.request != nil)
        c.answer(false, remember: true)
        expect("no means no, and is not remembered as yes", ran == 0 && c.request == nil && c.choice == true)
        c.ask("Test", [], button: "Go") { ran += 1 }; c.answer(true, remember: false)
        expect("yes runs it once and asks again next time", ran == 1 && c.asks)
        c.ask("Test", [], button: "Go") { ran += 1 }; c.answer(true, remember: true)
        c.ask("Test", [], button: "Go") { ran += 1 }
        expect("do not ask again is respected", ran == 3 && c.request == nil)
        c.ask("Test", [], button: "Go", always: true) { ran += 1 }
        expect("your own files are always asked about", ran == 3 && c.request != nil)
        c.answer(false, remember: false)
        settle()

        print("\nThe record")
        expect("answers are written down", ActivityLog.shared.items.first?.text == "You said no: Test")
        let saved = (try? String(contentsOf: ActivityLog.file, encoding: .utf8)) ?? ""
        expect("one line per event on this Mac", saved.split(separator: "\n").count == ActivityLog.shared.items.count)
        ActivityLog.shared.clear()
        expect("clearing it empties the file", ((try? String(contentsOf: ActivityLog.file, encoding: .utf8)) ?? "x").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)

        print("\nOlder records still open")
        let old = Data(#"[{"id":"6F9619FF-8B86-D011-B42D-00CF4FC964FF","date":700000000,"freedKB":1024,"categories":["Old logs"]}]"#.utf8)
        expect("history from 0.2.0", (try? JSONDecoder().decode([RunRecord].self, from: old))?.first?.categories == ["Old logs"])

        print("\nOne copy at a time")
        let mine = OtherCopies.facts(ProcessInfo.processInfo.processIdentifier)
        expect("knows when a process started and who started it", mine != nil && mine!.parent == getppid() && mine!.started < Date().timeIntervalSince1970)
        expect("a process that is gone has no facts", OtherCopies.facts(999_999) == nil)
        var scans = 0
        OtherCopies.whenAlone { scans += 1 }
        expect("the first scan waits", scans == 0)
        OtherCopies.close()
        expect("and starts at once when there is no other copy", scans == 1)
        let app = AppDelegate()
        expect("quits at once when idle", app.applicationShouldTerminate(NSApplication.shared) == .terminateNow)
        AppsModel.shared.stage = .working("Test")
        expect("quitting waits for an uninstall", app.applicationShouldTerminate(NSApplication.shared) == .terminateLater)
        AppsModel.shared.stage = .idle

        print("\nThe window and the menu bar share one engine")
        // tests/app.sh puts a stand-in next to this program: it takes the same lock as wisp.sh and removes nothing.
        let e = Engine.shared
        func wait(_ seconds: Double, until done: () -> Bool) { let end = Date() + seconds; while !done() && Date() < end { settle(0.05) } }
        _ = e.quickPreview { _, _ in }
        settle(0.3)
        e.scan()
        wait(8) { e.phase == .ready || e.phase == .failed }
        expect("opening the window while the panel is looking still scans", e.phase == .ready && e.categories.count == 2)
        var looked = false
        _ = e.quickPreview { _, _ in looked = true }
        settle(0.3)
        e.clean()
        wait(8) { e.phase == .done || e.phase == .failed }
        expect("Clean works while the panel is looking", e.phase == .done && looked)
        expect("the history names what was cleaned", e.history.first?.parts?.map { $0.title } == ["Old logs"])
        e.emptyTrash()
        wait(8) { e.phase == .done || e.phase == .failed }
        expect("emptying the Trash afterwards is its own entry", e.history.count == 2 && e.history.first?.parts?.map { $0.title } == ["Empty the Trash"])

        print("\nSaying what happened")
        let file = LeftFile(path: "/x/Library/Containers/a.b.c", reason: "r")
        var none = UninstallReport(appName: "Leftovers of 2 apps"); none.left = [file]
        expect("leftovers that all stayed are not called removed", !Outcome(name: "Leftovers", path: "leftovers", report: none, problem: nil).worked)
        var some = none; some.movedKB = 8
        expect("leftovers that went are", Outcome(name: "Leftovers", path: "leftovers", report: some, problem: nil).worked)

        print("\nThe icon")
        for full in [0.0, 0.5, 1.0] { expect("draws at \(Int(full * 100))%", StatusBar.icon(full: full, angle: nil, dot: full > 0.5).tiffRepresentation != nil) }
        print("\n\(passed) passed, \(failed) failed")
        exit(failed == 0 ? 0 : 1)
    }
}
