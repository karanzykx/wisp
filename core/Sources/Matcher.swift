// Decides which files belong to an app, and records why.

import Foundation

struct Matcher {
    let env: ScanEnvironment
    let rules: PathRules
    let apps: [AppRecord]
    let launchItems: [(path: String, program: String)]

    init(env: ScanEnvironment, apps: [AppRecord]) {
        self.env = env
        self.apps = apps
        rules = PathRules(env: env)
        var items: [(String, String)] = []
        for folder in [env.home + "/Library/LaunchAgents", env.system("/Library/LaunchAgents"),
                       env.system("/Library/LaunchDaemons")] {
            for name in ((try? FileManager.default.contentsOfDirectory(atPath: folder)) ?? []).sorted()
            where name.hasSuffix(".plist") {
                guard let plist = Discovery.plist(folder + "/" + name) else { continue }
                let program = plist["Program"] as? String ?? (plist["ProgramArguments"] as? [String])?.first ?? ""
                items.append((folder + "/" + name, program))
            }
        }
        launchItems = items
    }

    private static let places: [(folder: String, suffixes: [String], kind: FileKind)] = [
        ("Application Support", [""], .data),
        ("Containers", [""], .data),
        ("WebKit", [""], .data),
        ("Caches", ["", ".ShipIt"], .cache),
        ("HTTPStorages", [""], .data),
        ("HTTPStorages", [".binarycookies"], .data),
        ("Cookies", [".binarycookies"], .data),
        ("Preferences", [".plist"], .settings),
        ("Saved Application State", [".savedState"], .cache),
        ("Logs", [""], .logs),
        ("Application Scripts", [""], .support),
        ("LaunchAgents", [".plist"], .background),
        ("LaunchDaemons", [".plist"], .background),
        ("PrivilegedHelperTools", [""], .background),
    ]

    static func kind(of path: String) -> FileKind {
        for place in places where path.contains("/Library/" + place.folder + "/") { return place.kind }
        if path.contains("/Library/Group Containers/") { return .data }
        let last = (path as NSString).lastPathComponent
        if (path as NSString).deletingLastPathComponent.hasSuffix("/.config") || last.hasPrefix(".") { return .data }
        return .support
    }

    /// Updaters and libraries that several apps install side by side.
    static func isSharedComponent(_ path: String) -> Bool {
        let lower = path.lowercased()
        return ["keystone", "googlesoftwareupdate", "google.softwareupdate", "microsoft autoupdate", "com.microsoft.autoupdate",
                "com.plausiblelabs.", "org.sparkle-project", "com.crashlytics", "io.sentry", "com.bugsnag"]
            .contains { lower.contains($0) }
    }

    private func exists(_ path: String) -> Bool {
        (try? FileManager.default.attributesOfItem(atPath: path)) != nil   // true for broken links too
    }

    /// Expands "*" within single path components only.
    func expand(_ pattern: String) -> [String] {
        var path = pattern
        if path.hasPrefix("~") { path = env.home + path.dropFirst() }
        else if path.hasPrefix("/") { path = env.system(path) }
        else { return [] }
        if !path.contains("*") { return exists(path) ? [path] : [] }
        guard !path.contains("**") else { return [] }
        var results = [""]
        for part in path.split(separator: "/").map(String.init) {
            var next: [String] = []
            for base in results {
                if part.contains("*") {
                    let regex = "^" + NSRegularExpression.escapedPattern(for: part)
                        .replacingOccurrences(of: "\\*", with: ".*") + "$"
                    for name in (try? FileManager.default.contentsOfDirectory(atPath: base.isEmpty ? "/" : base)) ?? []
                    where name.range(of: regex, options: .regularExpression) != nil {
                        next.append(base + "/" + name)
                    }
                } else {
                    next.append(base + "/" + part)
                }
            }
            results = Array(next.prefix(200))
        }
        return results.filter(exists).sorted()
    }

    func matches(for app: AppRecord, recipe: Recipe?, recipeVerified: Bool, packages: Packages) -> [FileMatch] {
        guard app.source != .system else { return [] }
        var found: [String: FileMatch] = [:]
        let others = apps.filter { $0.path != app.path }

        func add(_ path: String, _ tier: MatchTier, _ reason: String, kind: FileKind? = nil, shared: [String] = []) {
            guard rules.allows(path), exists(path), path != app.path, !path.hasPrefix(app.path + "/") else { return }
            if var current = found[path] {
                current.sharedWith = Array(Set(current.sharedWith + shared)).sorted()
                if tier > current.tier { current.tier = tier; current.reason = reason }
                found[path] = current
            } else {
                found[path] = FileMatch(path: path, tier: tier, kind: kind ?? Matcher.kind(of: path),
                                        reason: reason, sharedWith: shared.sorted())
            }
        }

        // 1. Exact bundle identifiers.
        let libraries = [env.home + "/Library", env.system("/Library")]
        for id in [app.bundleID] + app.nestedIDs {
            let owners = others.filter { $0.bundleID == id || $0.nestedIDs.contains(id) }.map { $0.name }
            let why = id == app.bundleID ? "Named after the bundle ID \(id)" : "Named after a helper inside the app, \(id)"
            for library in libraries {
                for place in Matcher.places {
                    for suffix in place.suffixes {
                        add("\(library)/\(place.folder)/\(id)\(suffix)", .certain, why, kind: place.kind, shared: owners)
                    }
                }
                // Per-machine preferences: <id>.<hardware UUID>.plist
                let byHost = library + "/Preferences/ByHost"
                for name in (try? FileManager.default.contentsOfDirectory(atPath: byHost)) ?? []
                where name.hasPrefix(id + ".") && name.hasSuffix(".plist") {
                    let middle = String(name.dropFirst(id.count + 1).dropLast(6))
                    if UUID(uuidString: middle) != nil { add(byHost + "/" + name, .certain, why, kind: .settings, shared: owners) }
                }
            }
        }

        // The system's own notes about the app: recent documents and crash records.
        let support = env.home + "/Library/Application Support"
        let recents = support + "/com.apple.sharedfilelist/com.apple.LSSharedFileList.ApplicationRecentDocuments"
        for ending in ["sfl", "sfl2", "sfl3", "sfl4"] {
            add("\(recents)/\(app.bundleID.lowercased()).\(ending)", .certain, "Its list of recent documents", kind: .cache)
        }
        for name in (try? FileManager.default.contentsOfDirectory(atPath: support + "/CrashReporter")) ?? []
        where name.hasSuffix(".plist") && UUID(uuidString: String(name.dropLast(6).suffix(36))) != nil
            && name.dropLast(6 + 36 + 1) == app.name[...] {
            add("\(support)/CrashReporter/\(name)", .certain, "The system's crash record for this app", kind: .logs)
        }

        // 2. Background items that start a program inside this app.
        for item in launchItems where item.program.hasPrefix(app.path + "/") {
            add(item.path, .certain, "Starts a program inside this app", kind: .background)
        }

        // 3. Shared containers the app is signed to use.
        for group in app.appGroups {
            let owners = others.filter { $0.appGroups.contains(group) }.map { $0.name }
            for folder in ["Group Containers", "Application Scripts"] {
                add("\(env.home)/Library/\(folder)/\(group)", .strong, "The app is signed to use the group \(group)",
                    kind: folder == "Group Containers" ? .data : .support, shared: owners)
            }
        }

        // 4. Installer receipts.
        for package in app.receipts {
            let owners = others.filter { $0.receipts.contains(package) }.map { $0.name }
            let files = packages.files(of: package).filter { rules.allows($0) && exists($0) }
            // Keep the highest installed entry that the package clearly owns: files, bundles and
            // vendor folders, not the shared folders above them.
            var kept: [String] = []
            for file in files.sorted() where !kept.contains(where: { file.hasPrefix($0 + "/") }) { kept.append(file) }
            for file in kept.prefix(100) {
                add(file, .strong, "Listed in the installer receipt \(package)", shared: owners)
            }
        }

        // 5. The Homebrew recipe.
        if let recipe = recipe {
            let tier: MatchTier = recipeVerified ? .strong : .possible
            let why = recipeVerified ? "Listed in the Homebrew recipe for \(recipe.token)"
                : "Listed in the Homebrew recipe for \(recipe.token), matched by app name only"
            for pattern in recipe.paths {
                for path in expand(pattern) {
                    let name = (path as NSString).lastPathComponent
                    var owners = others.filter { name == $0.bundleID || $0.appGroups.contains(name) }.map { $0.name }
                    if Matcher.isSharedComponent(path) { owners.append("other software") }
                    add(path, tier, why, shared: owners)
                }
            }
        }

        // 6. Folders that only share the app's name.
        let name = app.name
        if name.count >= 4 && !others.contains(where: { $0.name.caseInsensitiveCompare(name) == .orderedSame }) {
            for library in libraries {
                for folder in ["Application Support", "Caches", "Logs"] {
                    add("\(library)/\(folder)/\(name)", .possible, "Has the same name as the app")
                }
            }
        }

        return found.values.sorted { ($0.tier.rawValue, $1.path) > ($1.tier.rawValue, $0.path) }
    }
}
