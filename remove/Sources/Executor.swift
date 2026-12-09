// The only code in Wisp that removes applications and their files.
//
// Rules it enforces itself, whatever the screen says:
//   1. Files go to the Trash and are written down, so they can be put back. There is
//      no permanent delete anywhere in this folder (tests/apps.sh checks).
//   2. Nothing belonging to an app is touched while the app is still there.
//   3. Every path is checked again at the moment it is moved.
//   4. No password is ever asked for. Protected items are handed back to the user.

import Foundation

public struct RemovalEnvironment {
    public var scan: ScanEnvironment
    public var trashDirectory: String?          // tests only; nil means the real Trash
    public var brew: String?
    public var launchctl = "/bin/launchctl"
    public var extensionsctl = "/usr/bin/systemextensionsctl"

    public init(scan: ScanEnvironment = ScanEnvironment(), trashDirectory: String? = nil, brew: String? = nil) {
        self.scan = scan
        self.trashDirectory = trashDirectory
        self.brew = brew ?? ["/opt/homebrew/bin/brew", "/usr/local/bin/brew"]
            .first { FileManager.default.isExecutableFile(atPath: $0) }
    }

    var journalFolder: String { scan.home + "/Library/Application Support/Wisp/Uninstalls" }
}

public struct JournalEntry: Codable {
    public let original: String
    public let trashed: String
    public let isApp: Bool
}

public struct Journal: Codable, Identifiable {
    public var id: String
    public var appName: String
    public var date: Date
    public var cask: String?
    public var entries: [JournalEntry]
    public var restored = false
}

public struct ManualStep: Identifiable {
    public let title: String
    public let command: String?
    public var id: String { title + (command ?? "") }
}

public struct UninstallReport {
    public var appName: String
    public var moved: [JournalEntry] = []
    public var movedKB: Double = 0
    public var failed: [(path: String, reason: String)] = []
    public var kept: [(path: String, reason: String)] = []
    public var manual: [ManualStep] = []
    public var notes: [String] = []
    public var journalID: String? = nil
    /// Everything that was meant to go is gone, and nothing is left for the user to do.
    public var isComplete: Bool { failed.isEmpty && manual.isEmpty }
}

public enum UninstallError: Error {
    case blocked(String)
    case appRunning
    case userStep(AppRoute)          // do this, then run the same plan again
    case appStepFailed(String)
}

public enum Executor {
    // MARK: Uninstall

    public static func perform(_ plan: UninstallPlan, env: RemovalEnvironment,
                               isRunning: () -> Bool) -> Result<UninstallReport, UninstallError> {
        let app = plan.app
        let rules = PathRules(env: env.scan)
        if case .blocked(let why) = plan.route { return .failure(.blocked(why)) }
        if app.source == .system || app.bundleID == Planner.ownBundleID || rules.isKept(app.path) {
            return .failure(.blocked("This app is protected."))
        }
        if isRunning() { return .failure(.appRunning) }

        var report = UninstallReport(appName: app.name)
        var journal = Journal(id: journalID(app), appName: app.name, date: Date(), cask: nil, entries: [])

        // 1. The app itself. Nothing else happens unless it is gone.
        switch plan.route {
        case .trash:
            if exists(app.path) {
                guard isAppBundle(app.path, env: env) else { return .failure(.blocked("The app is not in an Applications folder.")) }
                do {
                    let trashed = try moveToTrash(app.path, env: env)
                    journal.entries.append(JournalEntry(original: app.path, trashed: trashed, isApp: true))
                    report.movedKB += app.appKB
                    save(journal, env: env)
                } catch {
                    return .failure(.userStep(.finder("macOS did not let Wisp move it.")))
                }
            }
        case .homebrew(let token):
            journal.cask = token
            if exists(app.path) {
                guard let brew = env.brew, isToken(token) else { return .failure(.appStepFailed("Homebrew was not found.")) }
                let result = run(brew, ["uninstall", "--cask", token],
                                 extra: ["HOMEBREW_NO_AUTO_UPDATE": "1", "HOMEBREW_NO_INSTALL_CLEANUP": "1"])
                if result.status != 0 || exists(app.path) {
                    let tail = result.output.split(separator: "\n").suffix(6).joined(separator: "\n")
                    return .failure(.appStepFailed(tail.isEmpty ? "brew uninstall did not remove the app." : tail))
                }
                report.movedKB += app.appKB
                report.notes.append("Homebrew removed the app. Reinstall it with: brew install --cask \(token)")
            }
        case .finder, .terminal:
            if exists(app.path) { return .failure(.userStep(plan.route)) }
        case .blocked:
            break
        }

        // 2. Its files.
        let uid = getuid()
        for item in plan.items {
            let path = item.match.path
            switch item.placement {
            case .kept(let why):
                if exists(path) { report.kept.append((path, why)) }
            case .optional:
                if exists(path) { report.kept.append((path, "Not ticked")) }
            case .admin:
                break
            case .remove:
                guard exists(path) else { continue }
                guard item.match.sharedWith.isEmpty, rules.allows(path), !hasLinkedParent(path), !isLink(path) else {
                    report.failed.append((path, "Refused by the safety check"))
                    continue
                }
                if item.match.kind == .background && path.hasPrefix(env.scan.home + "/Library/LaunchAgents/") {
                    _ = run(env.launchctl, ["bootout", "gui/\(uid)", path])
                }
                do {
                    let trashed = try moveToTrash(path, env: env)
                    journal.entries.append(JournalEntry(original: path, trashed: trashed, isApp: false))
                    report.movedKB += item.match.kb ?? 0
                    save(journal, env: env)
                } catch {
                    let protected = path.contains("/Library/Containers/") || path.contains("/Library/Group Containers/")
                    report.failed.append((path, protected ? "macOS protects this folder. Delete it in Finder."
                                                          : error.localizedDescription))
                }
            }
        }

        // 3. Check the result and hand over what is left.
        report.moved = journal.entries
        report.journalID = journal.entries.isEmpty ? nil : journal.id
        for entry in journal.entries where exists(entry.original) {
            report.failed.append((entry.original, "It came back, so something is still running"))
        }
        for item in plan.items where item.placement == .admin && exists(item.match.path) {
            let path = quoted(item.match.path)
            if item.match.path.contains("/LaunchDaemons/") {
                report.manual.append(ManualStep(title: "Stop the background service \((item.match.path as NSString).lastPathComponent)",
                                                command: "sudo launchctl bootout system \(path)"))
            }
            report.manual.append(ManualStep(title: "Move \(item.match.path) to the Trash",
                                            command: "sudo mv \(path) ~/.Trash/"))
        }
        for receipt in app.receipts where isToken(receipt.lowercased()) {
            report.manual.append(ManualStep(title: "Forget the installer receipt \(receipt)",
                                            command: "sudo pkgutil --forget \(receipt)"))
        }
        if case .finder = plan.route, app.source == .homebrew, isToken(app.sourceDetail) {
            report.manual.append(ManualStep(title: "Clear Homebrew's record of it",
                                            command: "brew uninstall --cask --force \(app.sourceDetail)"))
        }
        if !app.systemExtensions.isEmpty {
            let list = run(env.extensionsctl, ["list"]).output
            if app.systemExtensions.contains(where: { list.contains($0) }) {
                report.manual.append(ManualStep(
                    title: "Its system extension is still registered. Restart, then check System Settings > General > Login Items & Extensions.",
                    command: nil))
            }
        }
        if !journal.entries.isEmpty {
            report.notes.append("Space is freed when you empty the Trash. Until then the moved items can be put back.")
        }
        return .success(report)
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

    /// Puts back everything recorded for one uninstall. Returns what could not be restored.
    public static func restore(_ journal: Journal, env: RemovalEnvironment) -> (restored: Int, problems: [String]) {
        var restored = 0
        var problems: [String] = []
        let rules = PathRules(env: env.scan)
        // The app goes back first, then folders before anything that was inside them.
        func depth(_ e: JournalEntry) -> Int { e.isApp ? 0 : e.original.split(separator: "/").count }
        for entry in journal.entries.sorted(by: { depth($0) < depth($1) }) {
            // A record could have been edited by hand, so both ends are checked.
            let fromTrash = env.trashDirectory.map { entry.trashed.hasPrefix($0 + "/") }
                ?? entry.trashed.contains("/.Trash/")
            let target = entry.isApp ? isAppBundle(entry.original, env: env) : rules.allows(entry.original)
            guard fromTrash, target, PathRules.isNormal(entry.trashed), !hasLinkedParent(entry.original) else {
                problems.append("\(entry.original): refused by the safety check"); continue
            }
            if exists(entry.original) {
                // Back from an earlier attempt: the trashed copy is gone and the original is there.
                if exists(entry.trashed) { problems.append("\(entry.original): something is already there") }
                else { restored += 1 }
                continue
            }
            do {
                try FileManager.default.createDirectory(atPath: (entry.original as NSString).deletingLastPathComponent,
                                                        withIntermediateDirectories: true)
                try FileManager.default.moveItem(atPath: entry.trashed, toPath: entry.original)
                restored += 1
            } catch {
                problems.append("\(entry.original): not in the Trash any more, or macOS blocked it. Try Put Back in the Trash.")
            }
        }
        if problems.isEmpty {
            var done = journal
            done.restored = true
            save(done, env: env)
        }
        return (restored, problems)
    }

    // MARK: Helpers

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

    private static func journalID(_ app: AppRecord) -> String {
        let format = DateFormatter()
        format.locale = Locale(identifier: "en_US_POSIX")
        format.dateFormat = "yyyyMMdd-HHmmss"
        let safe = app.name.lowercased().map { $0.isLetter || $0.isNumber ? $0 : "-" }
        return format.string(from: Date()) + "-" + String(safe)
    }

    private static func save(_ journal: Journal, env: RemovalEnvironment) {
        guard !journal.entries.isEmpty else { return }
        try? FileManager.default.createDirectory(atPath: env.journalFolder, withIntermediateDirectories: true)
        if let data = try? JSONEncoder().encode(journal) {
            try? data.write(to: URL(fileURLWithPath: env.journalFolder + "/" + journal.id + ".json"), options: .atomic)
        }
    }

    private static func isToken(_ s: String) -> Bool {
        !s.hasPrefix("-") && s.range(of: "^[a-z0-9@+._-]+$", options: .regularExpression) != nil
    }

    private static func quoted(_ path: String) -> String { "'" + path.replacingOccurrences(of: "'", with: "'\\''") + "'" }

    private static func run(_ tool: String, _ arguments: [String], extra: [String: String] = [:]) -> (status: Int32, output: String) {
        let task = Process()
        task.executableURL = URL(fileURLWithPath: tool)
        task.arguments = arguments
        var environment = ProcessInfo.processInfo.environment
        for (key, value) in extra { environment[key] = value }
        task.environment = environment
        let out = Pipe()
        task.standardOutput = out
        task.standardError = out
        task.standardInput = FileHandle.nullDevice      // nothing may wait for a password
        do { try task.run() } catch { return (127, error.localizedDescription) }
        let data = out.fileHandleForReading.readDataToEndOfFile()
        task.waitUntilExit()
        return (task.terminationStatus, String(data: data, encoding: .utf8) ?? "")
    }
}
