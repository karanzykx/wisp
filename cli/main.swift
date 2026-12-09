// `wisp apps`: lists installed applications and their files, and uninstalls them through remove/.

import Foundation
import AppKit

let usage = """
wisp apps: what is installed, how it got there, which files belong to it, and clean removal.

Usage
  wisp apps                       list apps, largest first (read-only)
  wisp apps info <name|bundle id> every matched file, with the reason it matched (read-only)
  wisp apps uninstall <name>      show warnings and the plan, then ask before moving anything to the Trash
  wisp apps history               past uninstalls
  wisp apps restore <id>          put one uninstall back from the Trash
Uninstall options
  --data                  also remove settings and data (kept unless you ask)
  --dry-run               show the plan and stop
Options
  --sort size|used|name   order of the list (default size)
  --source SOURCE         only: system, appStore, homebrew, package, setapp, steam, direct
  --json                  machine-readable output
"""

func fail(_ message: String) -> Never {
    fputs(message + "\n", stderr)
    exit(2)
}

var home = NSHomeDirectory(), root = "", pkgutil = "/usr/sbin/pkgutil"
var recipeFile: String? = nil
var spotlight = true, json = false, includeData = false, dryRun = false
var trash: String? = nil, brew: String? = nil
var sort = "size", sourceFilter: InstallSource? = nil
var words: [String] = []

var arguments = Array(CommandLine.arguments.dropFirst())
func value(_ flag: String) -> String {
    guard !arguments.isEmpty else { fail("\(flag) needs a value") }
    return arguments.removeFirst()
}
while !arguments.isEmpty {
    let argument = arguments.removeFirst()
    switch argument {
    case "-h", "--help": print(usage); exit(0)
    case "--json": json = true
    case "--sort": sort = value(argument); if !["size", "used", "name"].contains(sort) { fail("--sort takes size, used or name") }
    case "--source":
        guard let s = InstallSource(rawValue: value(argument)) else { fail("Unknown source (try --help)") }
        sourceFilter = s
    // Test hooks: point the scan at a throwaway system.
    case "--home": home = value(argument)
    case "--root": root = value(argument)
    case "--recipes": recipeFile = value(argument)
    case "--pkgutil": pkgutil = value(argument)
    case "--no-spotlight": spotlight = false
    case "--trash": trash = value(argument)
    case "--brew": brew = value(argument)
    case "--data": includeData = true
    case "--dry-run": dryRun = true
    default:
        if argument.hasPrefix("-") { fail("Unknown option: \(argument) (try --help)") }
        words.append(argument)
    }
}

// The test hooks travel together, so a test can never reach the real Trash or Homebrew.
if (!root.isEmpty) != (trash != nil) { fail("--root and --trash are test hooks and are used together") }
if !root.isEmpty && brew == nil { brew = "/usr/bin/false" }

let command = words.first ?? "list"
var query: String? = nil
if command == "info" || command == "uninstall" {
    query = words.dropFirst().joined(separator: " ")
    if query!.isEmpty { fail("Which app? wisp apps \(command) <name>") }
} else if !["list", "history", "restore"].contains(command) {
    fail("Unknown command: \(words[0]) (try --help)")
}

let env = ScanEnvironment(home: home, root: root, recipeFiles: recipeFile.map { [$0] },
                          pkgutil: pkgutil, useSpotlight: spotlight)
var removal = RemovalEnvironment(scan: env, trashDirectory: trash, brew: brew)
if !root.isEmpty { removal.launchctl = "/usr/bin/true"; removal.extensionsctl = "/usr/bin/true" }

func runningApps() -> Set<String> {
    if !root.isEmpty {   // tests list "open" apps in a file
        let text = (try? String(contentsOfFile: root + "/running.txt", encoding: .utf8)) ?? ""
        return Set(text.split(separator: "\n").map { root + $0 })
    }
    RunLoop.current.run(until: Date().addingTimeInterval(0.05))   // lets the list refresh
    return Set(NSWorkspace.shared.runningApplications.compactMap { $0.bundleURL?.path })
}

if command == "history" {
    let list = Executor.journals(env: removal)
    if list.isEmpty { print("Nothing has been uninstalled yet.") }
    for j in list { print("\(j.id)  \(j.appName)  \(j.entries.count) item(s)\(j.restored ? "  put back" : "")") }
    exit(0)
}
if command == "restore" {
    let id = words.dropFirst().joined(separator: " ")
    guard let journal = Executor.journals(env: removal).first(where: { $0.id == id }) else {
        fail("No uninstall with that id. See: wisp apps history")
    }
    let outcome = Executor.restore(journal, env: removal)
    print("Put back \(outcome.restored) of \(journal.entries.count).")
    for p in outcome.problems { print("  \(p)") }
    if let cask = journal.cask { print("The app was removed by Homebrew. Reinstall it with: brew install --cask \(cask)") }
    exit(outcome.problems.isEmpty ? 0 : 1)
}

let running = runningApps()
let result = AppScanner.scan(env, running: running)
var apps = result.apps

if let q = query {
    let needle = q.lowercased()
    var hits = apps.filter { $0.name.lowercased() == needle || $0.bundleID.lowercased() == needle }
    // Removal needs an exact name; only looking things up may guess.
    if hits.isEmpty && command == "info" { hits = apps.filter { $0.name.lowercased().contains(needle) } }
    if hits.isEmpty {
        let near = apps.filter { $0.name.lowercased().contains(needle) }.map { $0.name }
        fail("No installed app is called \"\(q)\"" + (near.isEmpty ? "" : ". Did you mean: \(near.joined(separator: ", "))?"))
    }
    if command == "uninstall" && hits.count > 1 {
        fail("Several apps match. Use the bundle id, or the app screen: \(hits.map { $0.path }.joined(separator: ", "))")
    }
    apps = hits.map(AppScanner.measureAll)
}
if let s = sourceFilter { apps = apps.filter { $0.source == s } }

func usedDate(_ u: LastUsed) -> Date {
    switch u {
    case .running: return Date.distantFuture
    case .used(let d), .activity(let d): return d
    case .unknown: return Date.distantPast
    }
}
switch sort {
case "name": apps.sort { $0.name.lowercased() < $1.name.lowercased() }
case "used": apps.sort { usedDate($0.lastUsed) < usedDate($1.lastUsed) }
default: apps.sort { $0.totalKB > $1.totalKB }
}

let day: DateFormatter = { let f = DateFormatter(); f.dateFormat = "yyyy-MM-dd"; f.locale = Locale(identifier: "en_US_POSIX"); return f }()
func usedText(_ u: LastUsed) -> String {
    switch u {
    case .running: return "running now"
    case .used(let d): return day.string(from: d)
    case .activity(let d): return "files changed " + day.string(from: d)
    case .unknown: return "unknown"
    }
}
func size(_ kb: Double?) -> String {
    guard let kb = kb else { return "not measured" }
    if kb >= 1_048_576 { return String(format: "%.2f GB", kb / 1_048_576) }
    if kb >= 1024 { return String(format: "%.0f MB", kb / 1024) }
    return String(format: "%.0f KB", kb)
}
func tilde(_ p: String) -> String { p.hasPrefix(home + "/") ? "~" + p.dropFirst(home.count) : p }

/// nil when input has ended, so no loop can wait on a closed pipe.
func ask(_ prompt: String) -> String? {
    print(prompt, terminator: " ")
    fflush(stdout)
    return readLine()
}

func uninstall(_ app: AppRecord) -> Never {
    let isOpen = { Planner.isOpen(app, running: runningApps()) }
    var plan = Planner.plan(for: app, includeData: includeData, running: isOpen(), env: env)
    print("\nUninstall \(app.name) \(app.version)  (\(app.source.label))\n")
    for w in plan.warnings {
        let mark = w.severity == .stop ? "STOP   " : w.severity == .careful ? "CAREFUL" : "NOTE   "
        print("\(mark)  \(w.title). \(w.detail)")
    }
    for u in app.uninstallers { print("         \(tilde(u))") }
    func section(_ title: String, _ items: [PlanItem]) {
        guard !items.isEmpty else { return }
        print("\n\(title)")
        for item in items {
            var extra = ""
            if case .kept(let why) = item.placement { extra = "  (\(why))" }
            print("  \(tilde(item.match.path))  \(size(item.match.kb))\(extra)")
        }
    }
    if case .blocked = plan.route { print("\nNothing was changed."); exit(1) }
    print("\nThe app\n  \(tilde(app.path))  \(size(app.appKB))")
    section("Goes to the Trash", plan.selected)
    section("Left in place, only the name or a recipe points to these", plan.items.filter { $0.placement == .optional })
    section("Stays", plan.items.filter { if case .kept = $0.placement { return true }; return false })
    section("Needs your password, commands follow", plan.items.filter { $0.placement == .admin })
    if !includeData { print("\nSettings and data are kept. Add --data to remove them too.") }
    if dryRun { print("\nDry run. Nothing was changed."); exit(0) }
    if plan.running { print("\n\(app.name) is open. Quit it first. Nothing was changed."); exit(1) }

    if ask("\nType the app name to uninstall it:")?.trimmingCharacters(in: .whitespaces) != app.name {
        print("Not confirmed. Nothing was changed."); exit(1)
    }
    while true {
        switch Executor.perform(plan, env: removal, isRunning: isOpen) {
        case .success(let report):
            print("\nMoved \(report.moved.count) item(s) to the Trash, \(size(report.movedKB)) in total.")
            for f in report.failed { print("Could not move \(tilde(f.path)): \(f.reason)") }
            if !report.manual.isEmpty { print("\nLeft for you:") }
            for step in report.manual {
                print("  \(step.title)")
                if let c = step.command { print("    \(c)") }
            }
            for note in report.notes { print(note) }
            if let id = report.journalID { print("Undo with: wisp apps restore \(id)") }
            exit(report.failed.isEmpty ? 0 : 1)
        case .failure(.userStep(let route)):
            plan.route = route
            if case .finder(let why) = route { print("\n\(why)\nDrag \(tilde(app.path)) to the Trash in Finder.") }
            if case .terminal(let command, let why) = route { print("\n\(why)\nRun this in another window:\n  \(command)") }
            if ask("Press Return when done, or type stop:") != "" { print("Stopped. Wisp changed nothing."); exit(1) }
        case .failure(.appRunning):
            print("\(app.name) is open. Nothing was changed."); exit(1)
        case .failure(.blocked(let why)), .failure(.appStepFailed(let why)):
            print("\(why)\nThe app's files were left alone."); exit(1)
        }
    }
}

if command == "uninstall" { uninstall(apps[0]) }

if json {
    let list: [[String: Any]] = apps.map { a in
        ["name": a.name, "path": a.path, "bundleID": a.bundleID, "version": a.version, "teamID": (a.teamID ?? "") as String,
         "source": a.source.rawValue, "sourceDetail": a.sourceDetail, "appKB": a.appKB, "totalKB": a.totalKB,
         "lastUsed": usedText(a.lastUsed), "recipe": (a.recipe ?? "") as String, "uninstallers": a.uninstallers,
         "systemExtensions": a.systemExtensions, "advice": a.removalAdvice,
         "files": a.matches.map { m -> [String: Any] in
             ["path": m.path, "tier": m.tier.label.lowercased(), "kind": m.kind.rawValue, "reason": m.reason,
              "sharedWith": m.sharedWith, "kb": m.kb ?? -1, "removedByDefault": m.removedByDefault]
         }]
    }
    let data = try JSONSerialization.data(withJSONObject: ["recipesAvailable": result.recipesAvailable, "apps": list],
                                          options: [.prettyPrinted, .sortedKeys])
    print(String(data: data, encoding: .utf8)!)
} else if query != nil {
    for a in apps {
        print("\n\(a.name) \(a.version)  [\(a.source.label)\(a.sourceDetail.isEmpty ? "" : ": " + a.sourceDetail)]")
        print("  \(a.bundleID)")
        print("  App \(size(a.appKB)), files \(size(a.filesKB))\(a.hasUnmeasured ? " (some not measured)" : "")")
        print("  Last used: \(usedText(a.lastUsed))")
        print("  Removal: \(a.removalAdvice)")
        for u in a.uninstallers { print("  Uninstaller: \(tilde(u))") }
        if a.matches.isEmpty && a.source != .system { print("  No files outside the app were found.") }
        for m in a.matches {
            print("\n  \(m.tier.label)  \(m.kind.label)  \(size(m.kb))")
            print("    \(tilde(m.path))")
            print("    \(m.reason)")
            if !m.sharedWith.isEmpty { print("    Shared with: \(m.sharedWith.joined(separator: ", "))") }
        }
    }
    print("\nNothing was changed.")
} else {
    func pad(_ s: String, _ n: Int) -> String {
        s.count >= n ? String(s.prefix(n - 1)) + " " : s + String(repeating: " ", count: n - s.count)
    }
    print(pad("APP", 30) + pad("SOURCE", 12) + pad("SIZE", 12) + pad("FILES", 7) + "LAST USED")
    for a in apps {
        print(pad(a.name, 30) + pad(a.source.label, 12) + pad(size(a.totalKB), 12) + pad(String(a.matches.count), 7) + usedText(a.lastUsed))
    }
    print("\n\(apps.count) apps. Sizes leave out sandbox containers; `wisp apps info <name>` measures them.")
    if !result.recipesAvailable { print("Homebrew recipes were not found, so fewer files may be matched.") }
    print("Nothing was changed.")
}
