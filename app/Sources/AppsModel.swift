// State of the Apps page. Scanning is core/, removing is remove/; nothing here touches a file itself.

import SwiftUI
import AppKit

enum AppSort: String, CaseIterable { case size = "Largest first", used = "Least used first", name = "By name" }
enum AppFilter: String, CaseIterable { case all = "All apps", idle = "Unused", leftovers = "Leftovers" }

/// What happened to one app.
struct Outcome: Identifiable {
    let name: String
    let path: String
    let report: UninstallReport?
    let problem: String?
    var id: String { path }
    /// An app that is reported on is gone. Leftovers can all have stayed.
    var worked: Bool { report.map { path != "leftovers" || $0.didMove } ?? false }
}

final class AppsModel: ObservableObject {
    static let shared = AppsModel()

    enum Stage { case idle, working(String), done([Outcome]) }

    @Published var apps: [AppRecord] = []
    @Published var scanning = false
    @Published var progress = 0.0
    @Published var query = ""
    @Published var sort: AppSort = .size
    @Published var filter: AppFilter = .all
    @Published var selected: String?                 // the app shown on the right
    @Published var checked: Set<String> = []         // apps ticked for removal together
    @Published var plan: UninstallPlan?
    @Published var measuring = false
    @Published var running: Set<String> = []
    @Published var stage: Stage = .idle
    @Published var message: String?                  // why the last attempt did nothing
    @Published var unfinished: [Journal] = []        // uninstalls with something still on the disk
    @Published var leftovers: [Leftover] = []
    @Published var checkedLeftovers: Set<String> = []
    @Published var journals: [Journal] = []
    private var keepData: [String: Bool] = [:]       // the user's own choice, per app
    private var flipped: Set<String> = []            // files the user ticked or unticked
    private var measured: Set<String> = []
    private var pendingPath: String?
    private var loaded = false
    private var timer: Timer?

    var isWorking: Bool { if case .working = stage { return true }; return false }
    var current: AppRecord? { apps.first { $0.id == selected } }
    var checkedApps: [AppRecord] { apps.filter { checked.contains($0.id) } }
    var idleApps: [AppRecord] { apps.filter { $0.isIdle() } }

    var visible: [AppRecord] {
        let q = query.trimmingCharacters(in: .whitespaces).lowercased()
        let list = apps.filter { a in
            (q.isEmpty || a.name.lowercased().contains(q) || a.bundleID.lowercased().contains(q)) && (filter != .idle || a.isIdle())
        }
        switch sort {
        case .size: return list.sorted { $0.totalKB > $1.totalKB }
        case .name: return list.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
        case .used: return list.sorted { AppsModel.date($0.lastUsed) < AppsModel.date($1.lastUsed) }
        }
    }

    /// Oldest first; "unknown" goes last because it says nothing about age.
    private static func date(_ u: LastUsed) -> Date {
        switch u {
        case .used(let d), .activity(let d): return d
        case .running: return Date.distantFuture.addingTimeInterval(-1)
        case .unknown: return Date.distantFuture
        }
    }

    // MARK: Loading

    func load(force: Bool = false) {
        if Engine.isDemo { loadSample(); return }
        guard !scanning, !isWorking, force || !loaded else { return }
        scanning = true; progress = 0
        refreshRunning()
        let open = running
        DispatchQueue.global(qos: .userInitiated).async {
            let result = AppScanner.scan(ScanEnvironment(), running: open, progress: { done, total in
                DispatchQueue.main.async { self.progress = total > 0 ? Double(done) / Double(total) : 0 }
            })
            DispatchQueue.main.async {
                // System apps cannot be removed, so listing them would only be noise.
                self.apps = result.apps.filter { $0.source != .system }
                self.scanning = false; self.loaded = true; self.measured = []
                self.checked.formIntersection(self.apps.map { $0.id })
                if self.current == nil { self.selected = nil; self.plan = nil }
                self.findLeftovers(result.apps)
                SpaceWatch.shared.learn(result.apps)
                if let p = self.pendingPath { self.pendingPath = nil; self.show(path: p) } else if let a = self.current { self.select(a) }
            }
        }
        if timer == nil {
            timer = Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] _ in self?.refreshRunning() }
        }
    }

    private func findLeftovers(_ all: [AppRecord]) {
        DispatchQueue.global(qos: .utility).async {
            let gone = Executor.removedApps(env: RemovalEnvironment())
            let found = LeftoverScanner.scan(ScanEnvironment(), apps: all, removed: gone, openPrivate: Access.hasFullDisk,
                                             isInstalled: Quitter.isInstalled)
            DispatchQueue.main.async { self.leftovers = found; self.checkedLeftovers = Set(found.map { $0.id }) }
        }
    }

    private func refreshRunning() {
        if Engine.isDemo { return }
        let now = Set(NSWorkspace.shared.runningApplications.compactMap { $0.bundleURL?.path })
        if now != running { running = now }
    }
    func isOpen(_ app: AppRecord) -> Bool { Planner.isOpen(app, running: running) }

    // MARK: Choosing

    func select(_ app: AppRecord) {
        guard !isWorking else { return }
        if selected != app.id { flipped = []; message = nil }
        stage = .idle
        selected = app.id
        rebuildPlan()
        // Private folders stay closed unless the user said yes or gave Full Disk Access.
        if Access.hasFullDisk || !Consent.shared.asks { lookInside(app) }
    }

    /// Opens the app's private folders to measure them.
    func lookInside(_ app: AppRecord) {
        guard !Engine.isDemo, app.hasUnmeasured, !measured.contains(app.id) else { return }
        measured.insert(app.id)
        ActivityLog.note(.looked, "Looked inside the private folder of \(app.name)")
        measuring = true
        DispatchQueue.global(qos: .userInitiated).async {
            let full = AppScanner.measureAll(app)
            DispatchQueue.main.async {
                self.measuring = false
                if let i = self.apps.firstIndex(where: { $0.id == full.id }) { self.apps[i] = full }
                if self.selected == full.id { self.rebuildPlan() }
            }
        }
    }

    func makePlan(_ app: AppRecord) -> UninstallPlan {
        Engine.isDemo ? Planner.plan(for: app, keepData: keepData[app.id], env: ScanEnvironment(), movable: { _ in true })
                      : Planner.plan(for: app, keepData: keepData[app.id], env: ScanEnvironment())
    }

    private func rebuildPlan() {
        guard let app = current else { plan = nil; return }
        var fresh = makePlan(app)
        flipped.forEach { fresh.toggle($0) }
        plan = fresh
    }

    func setKeepData(_ keep: Bool) {
        guard let id = selected else { return }
        keepData[id] = keep; flipped = []
        rebuildPlan()
    }

    func toggleFile(_ path: String) {
        if flipped.contains(path) { flipped.remove(path) } else { flipped.insert(path) }
        plan?.toggle(path)
    }

    func toggleChecked(_ app: AppRecord) {
        guard !isWorking, Planner.route(for: app).isPossible else { return }
        stage = .idle; message = nil
        if checked.contains(app.id) { checked.remove(app.id) } else { checked.insert(app.id) }
    }

    /// An app dropped on the window or the Dock icon.
    func show(path: String) {
        Navigation.shared.tab = .apps
        guard path.hasSuffix(".app") else { Engine.shared.showToast("Drop an app to uninstall it."); return }
        filter = .all; query = ""; checked = []
        if let app = apps.first(where: { $0.path == path }) { select(app); return }
        if !loaded || scanning { pendingPath = path; load() }
        else { Engine.shared.showToast("Wisp can remove apps in your Applications folder.") }
    }

    // MARK: Removing

    private var environment: RemovalEnvironment { var e = RemovalEnvironment(); e.fullAccess = Access.hasFullDisk; return e }
    private func planFor(_ app: AppRecord) -> UninstallPlan {
        app.id == selected && plan != nil && checked.isEmpty ? plan! : makePlan(app)
    }

    /// One press. Says what it is about to do first, unless the user chose not to be asked.
    func uninstall(_ list: [AppRecord]) {
        guard !isWorking, !list.isEmpty else { return }
        if Engine.shared.phase == .cleaning { Engine.shared.showToast("Wait for the clean to finish first."); return }
        refreshRunning()
        let plans = list.map(planFor), one = list.count == 1
        let who = one ? list[0].name : "\(list.count) apps"
        let open = list.filter(isOpen).map { $0.name }
        let folders = plans.flatMap { $0.going }.filter { Executor.isPrivateFolder($0.id) }.count
        let stay = Access.hasFullDisk ? 0 : folders
        let files = plans.reduce(0) { $0 + $1.going.count } - stay
        var steps: [Consent.Step] = []
        if !open.isEmpty { steps.append(.init(symbol: "power", text: "Close \(open.joined(separator: ", "))")) }
        steps.append(.init(symbol: "trash", text: "Move \(who)\(files > 0 ? " and \(files) of \(one ? "its" : "their") files" : "") to the Trash"))
        if folders > 0 && stay == 0 {
            steps.append(.init(symbol: "folder", text: "Include \(folders == 1 ? "the private folder" : "\(folders) private folders") that only \(one ? "this app" : "these apps") could open"))
        }
        if plans.contains(where: { $0.needsPassword }) {
            steps.append(.init(symbol: "lock", text: "Ask Finder to move the protected parts. Finder may want your password."))
        } else if plans.contains(where: { $0.needsFinder }) {
            steps.append(.init(symbol: "macwindow", text: "Let Finder move what macOS protects"))
        }
        Consent.shared.ask("Uninstall \(who)", steps, button: "Uninstall",
                           note: stay == 0 ? nil : "\(stay == 1 ? "Its private folder stays" : "\(stay) private folders stay"). macOS only lets Wisp move \(stay == 1 ? "it" : "them") with Full Disk Access.") {
            self.reallyUninstall(list, plans)
        }
    }

    /// Quits the apps if needed, moves everything to the Trash and checks the result.
    private func reallyUninstall(_ list: [AppRecord], _ plans: [UninstallPlan]) {
        guard !isWorking, !Engine.isDemo, !Engine.isSnapshotRun else { return }
        message = nil
        refreshRunning()
        let open = list.filter(isOpen).map { $0.path }, env = environment
        stage = .working(open.isEmpty ? "Moving to the Trash…" : "Closing \(open.count == 1 ? OpenApps.name(open[0]) : "\(open.count) apps")…")

        DispatchQueue.global(qos: .userInitiated).async {
            var stillOpen = Quitter.quit(open)
            if !stillOpen.isEmpty {
                let force = DispatchQueue.main.sync { Engine.askToForce(stillOpen.map(OpenApps.name), verb: "uninstall it") }
                stillOpen = Quitter.quit(stillOpen, timeout: force ? 5 : 20, force: force)
            }
            for path in open where !stillOpen.contains(path) { ActivityLog.note(.closed, "Closed \(OpenApps.name(path))") }
            DispatchQueue.main.async { self.stage = .working("Moving to the Trash…") }
            let results = Executor.perform(plans, env: env, isRunning: { stillOpen.contains($0.path) })
            DispatchQueue.main.async { self.finish(plans, results) }
        }
    }

    private func finish(_ plans: [UninstallPlan], _ results: [Result<UninstallReport, UninstallError>]) {
        var outcomes: [Outcome] = []
        var cancelled = false
        for (plan, result) in zip(plans, results) {
            switch result {
            case .success(let report):
                outcomes.append(Outcome(name: plan.app.name, path: plan.app.path, report: report, problem: nil))
                note(report)
            case .failure(.cancelled): cancelled = true
            case .failure(let error):
                outcomes.append(Outcome(name: plan.app.name, path: plan.app.path, report: nil, problem: error.message))
                ActivityLog.note(.removed, "Could not remove \(plan.app.name): \(error.message)")
            }
        }
        let gone = Set(outcomes.filter { $0.report != nil }.map { $0.path })
        withAnimation(.easeInOut(duration: 0.35)) {
            apps.removeAll { gone.contains($0.path) }
            checked.subtract(gone)
            if outcomes.isEmpty {
                stage = .idle
                message = cancelled ? "Cancelled. Nothing was changed." : nil
            } else {
                stage = .done(outcomes)
                if gone.contains(selected ?? "") { selected = nil; plan = nil }
            }
        }
        loadJournals()
        Engine.shared.refreshDisk()
    }

    private func note(_ report: UninstallReport) {
        let more = report.moved.count - 1, left = report.left.count
        let stayed = "\(left) file\(left == 1 ? "" : "s") could not be moved"
        if !report.didMove { ActivityLog.note(.removed, "\(report.appName): \(stayed)"); return }
        ActivityLog.note(.removed, "Moved \(report.appName)\(more > 0 && report.moved[0].isApp ? " and \(more) of its files" : "") to the Trash"
                         + (left == 0 ? "" : ". \(stayed)"))
    }

    func removeLeftovers() {
        let groups = leftovers.filter { checkedLeftovers.contains($0.id) }
        guard !groups.isEmpty, !isWorking else { return }
        let all = groups.flatMap { $0.files }
        let stay = Access.hasFullDisk ? 0 : all.filter { Executor.isPrivateFolder($0.path) }.count
        // Nothing Wisp could move: say what helps instead of trying.
        if stay == all.count { Consent.shared.showAccess(for: "These leftovers"); return }
        let count = all.count - stay
        Consent.shared.ask("Remove leftovers", [.init(symbol: "trash", text: "Move \(count) file\(count == 1 ? "" : "s") of removed apps to the Trash")], button: "Remove",
                           note: stay == 0 ? nil : "\(stay) private folder\(stay == 1 ? " stays" : "s stay"). macOS only lets Wisp move \(stay == 1 ? "it" : "them") with Full Disk Access.") {
            self.reallyRemoveLeftovers(groups)
        }
    }

    private func reallyRemoveLeftovers(_ groups: [Leftover]) {
        guard !isWorking, !Engine.isDemo, !Engine.isSnapshotRun else { return }
        stage = .working("Moving to the Trash…")
        let env = environment
        DispatchQueue.global(qos: .userInitiated).async {
            let report = Executor.removeLeftovers(groups, env: env)
            DispatchQueue.main.async {
                let kept = Set(report.left.map { $0.path })
                withAnimation { self.leftovers.removeAll { g in groups.contains { $0.id == g.id } && !g.files.contains { kept.contains($0.path) } } }
                self.checkedLeftovers = []
                self.stage = .done([Outcome(name: "Leftovers", path: "leftovers", report: report, problem: nil)])
                self.note(report)
                self.loadJournals()
            }
        }
    }

    // MARK: What stayed behind

    /// Unfinished uninstalls whose files are not in the leftovers list already, so nothing is listed twice.
    var unlisted: [Journal] {
        let listed = Set(leftovers.flatMap { $0.files.map { $0.path } })
        return unfinished.filter { !($0.left ?? []).allSatisfy { listed.contains($0.path) } }
    }

    /// What only waited for Full Disk Access, now that Wisp has it.
    var ready: [Journal] {
        if Engine.isDemo && ProcessInfo.processInfo.environment["WISP_SHEET"] != "ready" { return [] }
        return Access.hasFullDisk ? unfinished.filter(Executor.waitsForAccess) : []
    }

    /// Tries again to move what an uninstall could not.
    func retry(_ journal: Journal) {
        guard !isWorking else { return }
        if !Access.hasFullDisk && Executor.waitsForAccess(journal) { Consent.shared.showAccess(for: journal.appName); return }
        let count = journal.left?.count ?? 0
        Consent.shared.ask("Finish removing \(journal.appName)",
                           [.init(symbol: "trash", text: "Move the last \(count) file\(count == 1 ? "" : "s") to the Trash. If macOS protects one, Finder may want your password.")],
                           button: "Try again") {
            guard !Engine.isDemo, !Engine.isSnapshotRun else { return }
            self.stage = .working("Trying again…")
            let env = self.environment
            DispatchQueue.global(qos: .userInitiated).async {
                let after = Executor.retry(journal, env: env)
                DispatchQueue.main.async {
                    self.stage = .idle
                    let left = after.left?.count ?? 0
                    ActivityLog.note(.removed, left == 0 ? "Finished removing \(journal.appName)" : "\(left) file\(left == 1 ? "" : "s") of \(journal.appName) still could not be moved")
                    Engine.shared.showToast(left == 0 ? "\(journal.appName) is completely gone now." : "Still there: \(after.left![0].reason)")
                    self.loadJournals()
                    self.load(force: true)
                }
            }
        }
    }

    /// Stops listing what stayed behind. The files are not touched.
    func leaveBehind(_ journal: Journal) {
        guard !Engine.isDemo else { return }
        Executor.leave(journal, env: environment)
        loadJournals()
    }

    func leave() { stage = .idle; message = nil }

    // MARK: Undo

    func loadJournals() {
        if Engine.isDemo {
            let app = JournalEntry(original: "/Applications/Clip Converter.app", trashed: "", isApp: true)
            let home = NSHomeDirectory()
            journals = [Journal(id: "demo", appName: "Clip Converter", date: Date().addingTimeInterval(-240), entries: [app,
                            JournalEntry(original: home + "/Library/Preferences/org.example.clipconverter.plist", trashed: "", isApp: false)],
                            left: [LeftFile(path: home + "/Library/Containers/org.example.clipconverter", reason: Executor.needsAccess)], movedKB: 188_000),
                        Journal(id: "demo2", appName: "Old Player", date: Date().addingTimeInterval(-6 * 86_400), entries: [app], movedKB: 310_000)]
            unfinished = [journals[0]]
            return
        }
        journals = Executor.journals(env: RemovalEnvironment())
        unfinished = Executor.unfinished(env: RemovalEnvironment())
    }

    func putBack(_ list: [Journal]) {
        guard !Engine.isDemo, !Engine.isSnapshotRun, !isWorking else { return }
        stage = .working("Putting it back…")
        let env = environment
        DispatchQueue.global(qos: .userInitiated).async {
            let outcomes = list.map { Executor.restore($0, env: env) }
            DispatchQueue.main.async {
                self.stage = .idle
                let problem = outcomes.flatMap { $0.problems }.first
                let note = outcomes.flatMap { $0.notes }.first
                let name = list.count == 1 ? list[0].appName : "\(list.count) apps"
                ActivityLog.note(.restored, problem == nil ? "Put back \(name)" : "Put back part of \(name). \(problem!.replacingOccurrences(of: NSHomeDirectory(), with: "~"))")
                Engine.shared.showToast(problem ?? "\(name) is back. \(note ?? "")")
                self.loadJournals()
                self.load(force: true)
            }
        }
    }

    // MARK: Sample apps for screenshots, so nothing from this Mac is ever shown in them

    private func loadSample() {
        guard apps.isEmpty else { return }
        loadJournals()
        let home = NSHomeDirectory(), day: TimeInterval = 86_400
        func app(_ name: String, _ id: String, _ kb: Double, _ used: LastUsed, _ source: InstallSource = .direct,
                 _ files: [(String, MatchTier, FileKind, Double, String, [String])] = []) -> AppRecord {
            var a = AppRecord(path: "/Applications/\(name).app", name: name, bundleID: id, version: "4.2")
            a.source = source; a.appKB = kb; a.lastUsed = used
            a.matches = files.map { FileMatch(path: home + "/" + $0.0, tier: $0.1, kind: $0.2, reason: $0.4, sharedWith: $0.5, kb: $0.3) }
            return a
        }
        func ago(_ d: Double) -> LastUsed { .used(Date().addingTimeInterval(-d * day)) }
        let why = "Named after the bundle ID com.example.pixelstudio"
        apps = [
            app("Pixel Studio", "com.example.pixelstudio", 1_900_000, ago(140), .homebrew, [
                ("Library/Application Support/com.example.pixelstudio", .certain, .data, 2_400_000, why, []),
                ("Library/Caches/com.example.pixelstudio", .certain, .cache, 860_000, why, []),
                ("Library/Preferences/com.example.pixelstudio.plist", .certain, .settings, 24, why, []),
                ("Library/Group Containers/EXAMPLE.com.example.shared", .strong, .data, 120_000, "The app is signed to use this group", ["Vector Studio"]),
                ("Library/Logs/Pixel Studio", .possible, .logs, 3_100, "Has the same name as the app", [])]),
            app("Code Forge", "dev.example.codeforge", 2_600_000, .running, .direct, [
                ("Library/Containers/dev.example.codeforge", .certain, .data, 310_000, "Named after the bundle ID dev.example.codeforge", []),
                ("Library/Caches/dev.example.codeforge", .certain, .cache, 90_000, "Named after the bundle ID dev.example.codeforge", [])]),
            app("Vector Studio", "com.example.vectorstudio", 940_000, ago(3), .appStore),
            app("Meeting Room", "com.example.meetingroom", 610_000, ago(47), .package),
            app("Browser", "com.example.browser", 540_000, .running),
            app("Tunnel", "net.example.tunnel", 210_000, ago(1), .package),
            app("Clip Converter", "org.example.clipconverter", 180_000, ago(210)),
            app("Sketchpad", "com.example.sketchpad", 150_000, ago(12), .appStore),
            app("Quick Notes", "app.example.quicknotes", 42_000, .unknown, .appStore)]
        running = ["/Applications/Code Forge.app", "/Applications/Browser.app"]
        leftovers = [
            Leftover(id: "com.example.oldplayer", name: "Old Player", files: [LeftoverFile(path: home + "/Library/Application Support/com.example.oldplayer", kb: 310_000), LeftoverFile(path: home + "/Library/Preferences/com.example.oldplayer.plist", kb: 8)]),
            Leftover(id: "org.example.torrents", name: "Torrents", files: [LeftoverFile(path: home + "/Library/Containers/org.example.torrents", kb: 74_000)])]
        checkedLeftovers = Set(leftovers.map { $0.id })
        let env = ProcessInfo.processInfo.environment
        switch env["WISP_SHEET"] {
        case "app": select(apps[0])
        case "many": checked = [apps[0].id, apps[6].id]
        case "leftovers": filter = .leftovers
        case "access": Consent.shared.needsAccess = "Clip Converter"
        case "consent": select(apps[1]); Consent.shared.choice = true; DispatchQueue.main.async { self.uninstall([self.apps[1]]) }
        case "done":
            var r = UninstallReport(appName: "Pixel Studio"); r.movedKB = 5_160_000; r.journalID = "demo"
            stage = .done([Outcome(name: "Pixel Studio", path: "/Applications/Pixel Studio.app", report: r, problem: nil)])
        default: break
        }
    }
}

extension AppRoute {
    var isPossible: Bool { if case .blocked = self { return false }; return true }
}
