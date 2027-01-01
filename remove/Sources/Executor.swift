// The only code in Wisp that removes applications and their files.
//
// Rules it enforces itself, whatever the screen says:
//   1. Files go to the Trash and are written down, so they can be put back. There is
//      no permanent delete anywhere in this folder (tests/apps.sh checks).
//   2. Nothing belonging to an app is touched while the app is still there.
//   3. Every path is checked again at the moment it is moved.
//   4. Wisp never runs anything as administrator and never sees a password. What macOS
//      protects is handed to Finder, which asks for permission itself.
//   5. Whatever could not be moved is written down too, with the reason, until it is gone.

import Foundation

public struct RemovalEnvironment {
    public var scan: ScanEnvironment
    public var trashDirectory: String?          // tests only; nil means the real Trash
    public var finderTool: String?              // tests only: stands in for Finder
    public var fullAccess = false               // Full Disk Access: private app folders can be moved directly
    public var launchctl = "/bin/launchctl"
    public var extensionsctl = "/usr/bin/systemextensionsctl"

    public init(scan: ScanEnvironment = ScanEnvironment(), trashDirectory: String? = nil) {
        self.scan = scan
        self.trashDirectory = trashDirectory
    }

    /// Only a program with Full Disk Access can open this file, so it tells us without asking for anything.
    public static var hasFullAccess: Bool {
        let fd = open(NSHomeDirectory() + "/Library/Application Support/com.apple.TCC/TCC.db", O_RDONLY)
        guard fd >= 0 else { return false }
        close(fd)
        return true
    }

    var journalFolder: String { scan.home + "/Library/Application Support/Wisp/Uninstalls" }
}

public struct JournalEntry: Codable {
    public let original: String
    public let trashed: String
    public let isApp: Bool
}

/// Something that should have gone and did not.
public struct LeftFile: Codable, Identifiable {
    public let path: String
    public var reason: String
    public var id: String { path }
}

public struct Journal: Codable, Identifiable {
    public var id: String
    public var appName: String
    public var date: Date
    public var cask: String?
    public var entries: [JournalEntry]
    public var restored = false
    // Later additions are optional, so records of older versions still open.
    public var bundleID: String?
    public var left: [LeftFile]?
    public var movedKB: Double?
    public var keptData: Bool?              // the user kept its settings and data, so they are not leftovers
}

public struct UninstallReport {
    public var appName: String
    public var moved: [JournalEntry] = []
    public var movedKB: Double = 0
    public var left: [LeftFile] = []
    public var kept: [(path: String, reason: String)] = []
    public var notes: [String] = []
    public var journalID: String? = nil
    /// Finder does not always say where something went, so the list alone is not enough to tell.
    public var didMove: Bool { !moved.isEmpty || movedKB > 0 }
}

public enum UninstallError: Error, Equatable {
    case blocked(String)
    case appRunning
    case cancelled              // Finder's window was dismissed; nothing was changed
    case failed(String)

    public var message: String {
        switch self {
        case .blocked(let why), .failed(let why): return why
        case .appRunning: return "It is still open."
        case .cancelled: return "Cancelled. Nothing was changed."
        }
    }
}

public enum Executor {
    // MARK: Uninstall

    public static func perform(_ plan: UninstallPlan, env: RemovalEnvironment,
                               isRunning: (AppRecord) -> Bool) -> Result<UninstallReport, UninstallError> {
        perform([plan], env: env, isRunning: isRunning)[0]
    }

    /// Removes several apps. Everything macOS protects goes to Finder in one request, so there is at most
    /// one password window. The results are in the order of the plans.
    public static func perform(_ plans: [UninstallPlan], env: RemovalEnvironment,
                               isRunning: (AppRecord) -> Bool) -> [Result<UninstallReport, UninstallError>] {
        let rules = PathRules(env: env.scan)
        var stopped: [Int: UninstallError] = [:]
        var gone: [String: String] = [:]         // original path → place in the Trash, "" when unknown

        // 1. Refuse what must not start at all.
        for (i, plan) in plans.enumerated() {
            let app = plan.app
            if let why = plan.blockedReason { stopped[i] = .blocked(why) }
            else if app.source == .system || app.bundleID == Planner.ownBundleID || rules.isKept(app.path) {
                stopped[i] = .blocked("This app is protected.")
            } else if exists(app.path) && !isAppBundle(app.path, env: env) {
                stopped[i] = .blocked("It is not in an Applications folder.")
            } else if isRunning(app) { stopped[i] = .appRunning }
        }

        // 2. Protected apps, together with their other protected parts.
        let forFinder = plans.enumerated().filter { stopped[$0.offset] == nil && $0.element.needsFinder && exists($0.element.app.path) }
        if !forFinder.isEmpty {
            // Links first: once the app has gone they point nowhere and Finder can no longer name them.
            let list = forFinder.flatMap { _, plan in
                plan.adminLinks.filter { isOwnLink($0, plan: plan, env: env) } + [plan.app.path]
                    + plan.adminItems.filter { isAllowed($0, plan: plan, rules: rules) }.map { $0.id }
            }
            let result = finderDelete(list, env: env)
            gone = result.places
            for (i, plan) in forFinder where exists(plan.app.path) { stopped[i] = result.error ?? .failed("Finder could not remove it.") }
        }

        // 3. The rest, app by app.
        return plans.enumerated().map { i, plan in
            if let error = stopped[i] { return .failure(error) }
            return finish(plan, gone: gone, rules: rules, env: env)
        }
    }

    private static func finish(_ plan: UninstallPlan, gone: [String: String], rules: PathRules,
                               env: RemovalEnvironment) -> Result<UninstallReport, UninstallError> {
        let app = plan.app
        var gone = gone
        var report = UninstallReport(appName: app.name)
        var journal = Journal(id: journalID(app.name, env: env), appName: app.name, date: Date(), entries: [], bundleID: app.bundleID)
        if plan.keepData { journal.keptData = true }
        func record(_ original: String, _ trashed: String, app isApp: Bool = false, kb: Double) {
            report.movedKB += kb
            journal.movedKB = report.movedKB
            // Finder does not always say where something went; then there is nothing to put back from.
            if !trashed.isEmpty { journal.entries.append(JournalEntry(original: original, trashed: trashed, isApp: isApp)) }
            save(journal, env: env)
        }

        // The app itself. Nothing else happens unless it is gone.
        if exists(app.path) {
            if let place = try? moveToTrash(app.path, env: env) { gone[app.path] = place } else {
                // macOS guards some apps against everything but Finder.
                let result = finderDelete([app.path], env: env)
                if let error = result.error, exists(app.path) { return .failure(error) }
                gone.merge(result.places) { $1 }
            }
        }
        if exists(app.path) { return .failure(.failed("macOS did not let Wisp remove it.")) }
        record(app.path, gone[app.path] ?? "", app: true, kb: app.appKB)

        // Its files. What only Finder may move is collected and handed over in one request.
        let uid = getuid()
        var guarded: [PlanItem] = []
        for item in plan.items {
            let path = item.match.path
            switch item.placement {
            case .kept(let why): if exists(path) { report.kept.append((path, why)) }
            case .optional: if exists(path) { report.kept.append((path, "It may not belong to this app")) }
            case .admin:
                if let place = gone[path] { record(path, place, kb: item.match.kb ?? 0) } else if exists(path) { guarded.append(item) }
            case .remove:
                guard exists(path) else { continue }
                guard isAllowed(item, plan: plan, rules: rules) else {
                    report.left.append(LeftFile(path: path, reason: "Wisp's own safety check refused it")); continue
                }
                if item.match.kind == .background && path.hasPrefix(env.scan.home + "/Library/LaunchAgents/") {
                    _ = run(env.launchctl, ["bootout", "gui/\(uid)", path])
                }
                if isPrivateFolder(path) && !env.fullAccess { report.left.append(LeftFile(path: path, reason: needsAccess)); continue }
                if let place = try? moveToTrash(path, env: env) { record(path, place, kb: item.match.kb ?? 0) } else { guarded.append(item) }
            }
        }
        let checked = guarded.filter { isAllowed($0, plan: plan, rules: rules) }
        if !checked.isEmpty {
            let result = finderDelete(checked.map { $0.id }, env: env)
            for item in checked {
                if let place = result.places[item.id] { record(item.id, place, kb: item.match.kb ?? 0) }
                else if !exists(item.id) { record(item.id, "", kb: item.match.kb ?? 0) }
                else { report.left.append(LeftFile(path: item.id, reason: reason(result.error, item.id))) }
            }
        }

        // Command line links and Homebrew's record, so nothing points at an app that is gone.
        for link in plan.links {
            if let place = gone[link] { record(link, place, kb: 0); continue }
            guard exists(link), isOwnLink(link, plan: plan, env: env) else { continue }
            if let place = try? moveToTrash(link, env: env) { record(link, place, kb: 0) }
            else { report.left.append(LeftFile(path: link, reason: "A link in a protected folder. It is harmless, but points nowhere now.")) }
        }
        if let folder = plan.caskRecord, isCaskRecord(folder, env: env) {
            if let place = try? moveToTrash(folder, env: env) { record(folder, place, kb: 0) }
            else { report.left.append(LeftFile(path: folder, reason: "Homebrew's note about the app could not be moved")) }
        }

        // Check the result: what was moved must not be back, and what is still there is written down.
        for entry in journal.entries where exists(entry.original) {
            report.left.append(LeftFile(path: entry.original, reason: "It came back, so something is still using it"))
        }
        journal.left = report.left.isEmpty ? nil : report.left
        save(journal, env: env)
        report.moved = journal.entries
        report.journalID = journal.id
        if plan.going.contains(where: { $0.id.contains("/LaunchDaemons/") }) {
            report.notes.append("Restart your Mac to stop its background service.")
        } else if !app.systemExtensions.isEmpty {
            let list = run(env.extensionsctl, ["list"]).output
            if app.systemExtensions.contains(where: { list.contains($0) }) {
                report.notes.append("Restart your Mac to finish removing its system extension.")
            }
        }
        return .success(report)
    }

    private static let leftoverSuffix = " leftovers"

    /// Moves leftovers of apps that are already gone to the Trash.
    public static func removeLeftovers(_ groups: [Leftover], env: RemovalEnvironment) -> UninstallReport {
        let name = groups.count == 1 ? groups[0].name + leftoverSuffix : "Leftovers of \(groups.count) apps"
        var report = UninstallReport(appName: name)
        var journal = Journal(id: journalID("leftovers", env: env), appName: name, date: Date(), entries: [],
                              bundleID: groups.count == 1 ? groups[0].id : nil)
        remove(groups.flatMap { $0.files }.map { ($0.path, $0.kb ?? 0) }, into: &journal, env: env)
        report.moved = journal.entries
        report.movedKB = journal.movedKB ?? 0
        report.left = journal.left ?? []
        report.journalID = journal.id
        return report
    }

    // MARK: Finishing what stayed behind

    /// Records with files that should have gone and are still there. Files that have disappeared since are dropped.
    public static func unfinished(env: RemovalEnvironment) -> [Journal] {
        journals(env: env).compactMap { j in
            guard !j.restored, let left = j.left else { return nil }
            var j = j
            j.left = left.filter { exists($0.path) }
            return j.left!.isEmpty ? nil : j
        }
    }

    /// Tries again to move everything one uninstall left behind. Returns the updated record.
    public static func retry(_ journal: Journal, env: RemovalEnvironment) -> Journal {
        var journal = journal
        let files = (journal.left ?? []).map { ($0.path, Measure.kilobytes($0.path) ?? 0) }
        journal.left = nil
        remove(files, into: &journal, env: env)
        return journal
    }

    /// Stops listing what stayed behind, because the user chose to leave it.
    public static func leave(_ journal: Journal, env: RemovalEnvironment) {
        var journal = journal
        journal.left = nil
        save(journal, env: env)
    }

    private static func remove(_ files: [(path: String, kb: Double)], into journal: inout Journal, env: RemovalEnvironment) {
        let rules = PathRules(env: env.scan)
        var left: [LeftFile] = [], guarded: [(path: String, kb: Double)] = []
        func record(_ path: String, _ place: String, _ kb: Double) {
            journal.movedKB = (journal.movedKB ?? 0) + kb
            if !place.isEmpty { journal.entries.append(JournalEntry(original: path, trashed: place, isApp: false)) }
            save(journal, env: env)
        }
        for file in files where exists(file.path) {
            let link = isLink(file.path)
            let ownPlace = link ? Planner.isLinkFolder((file.path as NSString).deletingLastPathComponent, env: env.scan) && isDangling(file.path)
                : rules.allows(file.path) || isCaskRecord(file.path, env: env)
            guard ownPlace, !hasLinkedParent(file.path) else {
                left.append(LeftFile(path: file.path, reason: "Wisp's own safety check refused it")); continue
            }
            if file.path.hasPrefix(env.scan.home + "/Library/LaunchAgents/") {
                _ = run(env.launchctl, ["bootout", "gui/\(getuid())", file.path])
            }
            if isPrivateFolder(file.path) && !env.fullAccess { left.append(LeftFile(path: file.path, reason: needsAccess)); continue }
            if let place = try? moveToTrash(file.path, env: env) { record(file.path, place, file.kb) } else { guarded.append(file) }
        }
        if !guarded.isEmpty {
            let result = finderDelete(guarded.map { $0.path }, env: env)
            for file in guarded {
                if let place = result.places[file.path] { record(file.path, place, file.kb) }
                else if !exists(file.path) { record(file.path, "", file.kb) }
                else { left.append(LeftFile(path: file.path, reason: reason(result.error, file.path))) }
            }
        }
        journal.left = left.isEmpty ? nil : left
        save(journal, env: env)
    }

    /// Why a file is still there, in words that say what to do about it.
    private static func reason(_ error: UninstallError?, _ path: String) -> String {
        if error == .cancelled { return "You cancelled Finder's question" }
        if case .failed(let why)? = error, why.contains("Automation") { return why }
        return "macOS did not allow it to be moved"
    }

    // MARK: Undo

    public static func journals(env: RemovalEnvironment) -> [Journal] {
        let folder = env.journalFolder
        let decoder = JSONDecoder()
        return ((try? FileManager.default.contentsOfDirectory(atPath: folder)) ?? []).filter { $0.hasSuffix(".json") }
            .compactMap { name in
                FileManager.default.contents(atPath: folder + "/" + name).flatMap { try? decoder.decode(Journal.self, from: $0) }
            }
            .sorted { $0.date > $1.date }
    }

    /// Identifier and name of the apps Wisp removed completely, for the leftovers. An app whose data the user
    /// kept is not in it, and neither is one that was put back.
    public static func removedApps(env: RemovalEnvironment) -> [String: String] {
        var apps: [String: String] = [:]
        for j in journals(env: env) where !j.restored && j.keptData != true {
            var id = j.bundleID
            if id == nil, j.entries.contains(where: { $0.isApp }) {      // records of 0.2.0 have no identifier, but its private folders carry it
                id = j.entries.map { $0.original as NSString }.first {
                    let folder = ($0.deletingLastPathComponent as NSString).lastPathComponent
                    return ["Containers", "Application Scripts"].contains(folder) && LeftoverScanner.isAppID($0.lastPathComponent)
                }?.lastPathComponent
            }
            let name = j.appName.hasSuffix(leftoverSuffix) ? String(j.appName.dropLast(leftoverSuffix.count)) : j.appName
            if let id = id, apps[id.lowercased()] == nil { apps[id.lowercased()] = name }
        }
        return apps
    }

    /// Puts back everything recorded for one uninstall. `problems` is what should have worked and did not;
    /// `notes` is what only comes back by installing the app again.
    public static func restore(_ journal: Journal, env: RemovalEnvironment) -> (restored: Int, problems: [String], notes: [String]) {
        // Marking this as put back would also forget what is still waiting.
        if journal.entries.isEmpty { return (0, ["Nothing was moved, so there is nothing to put back."], []) }
        var restored = 0
        var problems: [String] = [], notes: [String] = []
        let rules = PathRules(env: env.scan)
        // The app goes back first, then folders before anything that was inside them.
        func depth(_ e: JournalEntry) -> Int { e.isApp ? 0 : e.original.split(separator: "/").count }
        for entry in journal.entries.sorted(by: { depth($0) < depth($1) }) {
            // A record could have been edited by hand, so both ends are checked.
            let fromTrash = env.trashDirectory.map { entry.trashed.hasPrefix($0 + "/") } ?? entry.trashed.contains("/.Trash/")
            let parent = (entry.original as NSString).deletingLastPathComponent
            // Something that is back already is judged where it is, not where it was in the Trash.
            let place = exists(entry.trashed) ? entry.trashed : entry.original
            let target = entry.isApp ? isAppBundle(entry.original, env: env)
                : rules.allows(entry.original, at: place) || isCaskRecord(entry.original, env: env, mustExist: false)
                    || (isLink(entry.trashed) && Planner.isLinkFolder(parent, env: env.scan))
            guard fromTrash, target, PathRules.isNormal(entry.trashed), !hasLinkedParent(entry.original) else {
                problems.append("\(entry.original): refused by the safety check"); continue
            }
            if exists(entry.original) {
                // Back from an earlier attempt: the trashed copy is gone and the original is there.
                if exists(entry.trashed) { problems.append("\(entry.original): something is already there") }
                else { restored += 1 }
                continue
            }
            if isPrivateFolder(entry.original) && !env.fullAccess {
                problems.append("\(entry.original): \(needsAccess). It is still in the Trash."); continue
            }
            // System folders are never written to: a background service returns with its installer.
            if !entry.isApp, !entry.original.hasPrefix(env.scan.home + "/"), exists(parent), access(parent, W_OK) != 0 {
                notes.append("Its system parts come back when you install the app again."); continue
            }
            try? FileManager.default.createDirectory(atPath: parent, withIntermediateDirectories: true)
            if (try? FileManager.default.moveItem(atPath: entry.trashed, toPath: entry.original)) != nil
                || finderMove(entry.trashed, to: entry.original, env: env) { restored += 1 }
            else if exists(entry.trashed) { problems.append("\(entry.original): macOS did not allow it. It is still in the Trash.") }
            else { problems.append("\(entry.original): not in the Trash any more") }
        }
        if problems.isEmpty {
            var done = journal
            done.restored = true
            save(done, env: env)
        }
        return (restored, problems, Array(Set(notes)).sorted())
    }

    // MARK: Finder

    /// Asks Finder to move everything in the list to the Trash. Finder shows its own window when it needs
    /// a password or has something to ask. One item Finder refuses does not hold up the others.
    static func finderDelete(_ paths: [String], env: RemovalEnvironment) -> (places: [String: String], error: UninstallError?) {
        guard !paths.isEmpty else { return ([:], nil) }
        if env.trashDirectory != nil && env.finderTool == nil { return ([:], .failed("macOS did not let Wisp remove it.")) }
        var places: [String: String] = [:]
        func ask(_ list: [String]) -> UninstallError? {
            let result = env.finderTool.map { run($0, ["delete"] + list) } ?? run("/usr/bin/osascript", ["-e", """
                on run argv
                    set theItems to {}
                    repeat with p in argv
                        set end of theItems to (POSIX file (contents of p)) as «class furl»
                    end repeat
                    with timeout of 1800 seconds
                        tell application "Finder" to set gone to delete theItems
                    end timeout
                    if class of gone is not list then set gone to {gone}
                    set out to ""
                    repeat with g in gone
                        try
                            tell application "Finder" to set u to URL of g
                            set out to out & u & linefeed
                        end try
                    end repeat
                    return out
                end run
                """] + list)
            let found = result.output.split(whereSeparator: { $0 == "\n" || $0 == "\r" }).compactMap { place(String($0)) }
            let missing = list.filter { !exists($0) }
            // Finder answers in the order it was asked. Only trust that when the numbers match.
            for (i, path) in missing.enumerated() {
                places[path] = found.count == missing.count ? found[i]
                    : found.first { ($0 as NSString).lastPathComponent == (path as NSString).lastPathComponent } ?? ""
            }
            if missing.count == list.count { return nil }
            if result.output.contains("-128") { return .cancelled }
            if result.output.contains("-1743") {
                return .failed("macOS did not let Wisp use Finder. Allow it in System Settings > Privacy & Security > Automation.")
            }
            return .failed("Finder could not remove it.")
        }
        var error = ask(paths)
        if case .failed(let why)? = error, paths.count > 1, !why.contains("Automation") {
            error = nil
            var refused = 0             // each request can bring up a password window, so this ends early
            for path in paths where exists(path) {
                if let e = ask([path]) { error = e; refused += 1; if e == .cancelled || refused == 2 { break } }
            }
        }
        return (places, error)
    }

    /// "file:///.nofollow/Users/me/.Trash/A%20B.app/" → "/Users/me/.Trash/A B.app"
    private static func place(_ answer: String) -> String? {
        guard var path = URL(string: answer.trimmingCharacters(in: .whitespaces))?.path else { return nil }
        if path.hasPrefix("/.nofollow/") { path = String(path.dropFirst(10)) }
        while path.count > 1 && path.hasSuffix("/") { path.removeLast() }
        return exists(path) ? path : nil
    }

    /// Lets Finder carry something back out of the Trash when Wisp may not.
    private static func finderMove(_ from: String, to: String, env: RemovalEnvironment) -> Bool {
        guard exists(from), !exists(to), env.trashDirectory == nil || env.finderTool != nil else { return false }
        let folder = (to as NSString).deletingLastPathComponent, name = (to as NSString).lastPathComponent
        _ = env.finderTool.map { run($0, ["move", from, to]) } ?? run("/usr/bin/osascript", ["-e", """
            on run argv
                set f to (POSIX file (item 1 of argv)) as «class furl»
                set d to (POSIX file (item 2 of argv)) as «class furl»
                with timeout of 1800 seconds
                    tell application "Finder"
                        set r to move f to d
                        if name of r is not (item 3 of argv) then set name of r to (item 3 of argv)
                    end tell
                end timeout
            end run
            """, from, folder, name])
        return exists(to)
    }

    // MARK: Checks and helpers

    private static func isOwnLink(_ link: String, plan: UninstallPlan, env: RemovalEnvironment) -> Bool {
        Planner.pointsInto(link, app: plan.app, record: plan.caskRecord)
            && Planner.isLinkFolder((link as NSString).deletingLastPathComponent, env: env.scan) && !hasLinkedParent(link)
    }

    private static func isDangling(_ link: String) -> Bool {
        Planner.destination(of: link).map { !exists($0) } ?? false
    }

    /// macOS looks at who asks: without Full Disk Access it refuses to remove these folders even through Finder, and even
    /// after the user typed a password. So Finder is never asked, and the user is told what helps.
    public static let needsAccess = "macOS only lets Wisp move this private folder with Full Disk Access"

    /// Whether Full Disk Access is the only thing that would help with what stayed behind.
    public static func waitsForAccess(_ journal: Journal) -> Bool {
        guard let left = journal.left, !left.isEmpty else { return false }
        return left.allSatisfy { isPrivateFolder($0.path) }
    }

    /// Folders macOS keeps private to one app.
    public static func isPrivateFolder(_ path: String) -> Bool {
        path.contains("/Library/Containers/") || path.contains("/Library/Group Containers/")
    }

    private static func isAllowed(_ item: PlanItem, plan: UninstallPlan, rules: PathRules) -> Bool {
        let path = item.match.path
        guard item.match.sharedWith.isEmpty, rules.allows(path), !hasLinkedParent(path) else { return false }
        return !isLink(path) || Planner.pointsInto(path, app: plan.app, record: plan.caskRecord)
    }

    private static func isCaskRecord(_ path: String, env: RemovalEnvironment, mustExist: Bool = true) -> Bool {
        let parent = (path as NSString).deletingLastPathComponent
        guard Planner.prefixes.contains(where: { env.scan.system($0 + "/Caskroom") == parent }),
              Planner.isToken((path as NSString).lastPathComponent), !hasLinkedParent(path) else { return false }
        return mustExist ? Discovery.isRealDirectory(path) : true
    }

    private static func exists(_ path: String) -> Bool {
        (try? FileManager.default.attributesOfItem(atPath: path)) != nil
    }

    private static func isLink(_ path: String) -> Bool {
        var info = stat()
        return lstat(path, &info) == 0 && (info.st_mode & S_IFMT) == S_IFLNK
    }

    /// A link anywhere above a path could send the move somewhere else.
    private static func hasLinkedParent(_ path: String) -> Bool {
        var parent = (path as NSString).deletingLastPathComponent
        while parent.count > 1 {
            if isLink(parent) { return true }
            parent = (parent as NSString).deletingLastPathComponent
        }
        return false
    }

    private static func isAppBundle(_ path: String, env: RemovalEnvironment) -> Bool {
        guard PathRules.isNormal(path), path.hasSuffix(".app"), !isLink(path), !hasLinkedParent(path) else { return false }
        let parent = (path as NSString).deletingLastPathComponent
        for folder in [env.scan.system("/Applications"), env.scan.home + "/Applications"] {
            if parent == folder { return true }
            if (parent as NSString).deletingLastPathComponent == folder && !parent.hasSuffix(".app") { return true }
        }
        return false
    }

    private static func moveToTrash(_ path: String, env: RemovalEnvironment) throws -> String {
        let fm = FileManager.default
        if let folder = env.trashDirectory {
            try fm.createDirectory(atPath: folder, withIntermediateDirectories: true)
            let target = folder + "/" + UUID().uuidString + "-" + (path as NSString).lastPathComponent
            try fm.moveItem(atPath: path, toPath: target)
            return target
        }
        var result: NSURL?
        try fm.trashItem(at: URL(fileURLWithPath: path), resultingItemURL: &result)
        return (result as URL?)?.path ?? ""
    }

    private static func journalID(_ name: String, env: RemovalEnvironment) -> String {
        let format = DateFormatter()
        format.locale = Locale(identifier: "en_US_POSIX")
        format.dateFormat = "yyyyMMdd-HHmmss"
        let base = format.string(from: Date()) + "-" + String(name.lowercased().map { $0.isLetter || $0.isNumber ? $0 : "-" })
        // Two apps with the same name in the same second still get a record each.
        var id = base, n = 2
        while exists(env.journalFolder + "/" + id + ".json") { id = "\(base)-\(n)"; n += 1 }
        return id
    }

    private static func save(_ journal: Journal, env: RemovalEnvironment) {
        guard !journal.entries.isEmpty || journal.left != nil || journal.movedKB != nil else { return }
        try? FileManager.default.createDirectory(atPath: env.journalFolder, withIntermediateDirectories: true)
        if let data = try? JSONEncoder().encode(journal) {
            try? data.write(to: URL(fileURLWithPath: env.journalFolder + "/" + journal.id + ".json"), options: .atomic)
        }
    }

    private static func run(_ tool: String, _ arguments: [String]) -> (status: Int32, output: String) {
        let task = Process()
        task.executableURL = URL(fileURLWithPath: tool)
        task.arguments = arguments
        let out = Pipe()
        task.standardOutput = out
        task.standardError = out
        task.standardInput = FileHandle.nullDevice
        do { try task.run() } catch { return (127, error.localizedDescription) }
        let data = out.fileHandleForReading.readDataToEndOfFile()
        task.waitUntilExit()
        return (task.terminationStatus, String(decoding: data, as: UTF8.self))
    }
}
