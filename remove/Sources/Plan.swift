// Works out, before anything happens, how an app would be removed, what goes and
// what stays. This file only reads.

import Foundation

public enum AppRoute: Equatable {
    case move                // Wisp moves the app to the Trash itself
    case finder              // Finder does it, because macOS protects the app or it has a system extension
    case blocked(String)     // cannot be removed from here
}

public enum Placement: Equatable {
    case remove          // goes to the Trash
    case optional        // could belong to the app; only goes if ticked
    case kept(String)    // stays, and why
    case admin           // goes to the Trash, but macOS protects it, so Finder does it
}

public struct PlanItem: Identifiable {
    public let match: FileMatch
    public var placement: Placement
    public var id: String { match.path }
}

public struct UninstallPlan: Identifiable {
    public let app: AppRecord
    public let keepData: Bool
    public var route: AppRoute
    public var items: [PlanItem]
    public var links: [String]           // command line links that point into the app
    public var adminLinks: [String] = [] // the ones that need the password to move
    public var caskRecord: String?       // Homebrew's note that the app is installed
    public var appProtected = false
    public var caution: String?          // the one thing worth reading before you agree

    public var id: String { app.id }
    public var blockedReason: String? { if case .blocked(let why) = route { return why }; return nil }
    public var adminItems: [PlanItem] { items.filter { $0.placement == .admin } }
    /// Finder may ask for a password: the app or one of its parts belongs to the system.
    public var needsPassword: Bool { appProtected || !adminItems.isEmpty || !adminLinks.isEmpty }
    /// The app has to go through Finder, together with its other protected parts.
    public var needsFinder: Bool { route == .finder || needsPassword }
    public var going: [PlanItem] { items.filter { $0.placement == .remove || $0.placement == .admin } }
    public var totalKB: Double {
        let paths = going.map { $0.id }
        return app.appKB + going.filter { item in !paths.contains { item.id.hasPrefix($0 + "/") } }
            .reduce(0) { $0 + ($1.match.kb ?? 0) }
    }

    /// Ticks or unticks an item. Kept and password-protected items cannot be changed.
    public mutating func toggle(_ path: String) {
        guard let i = items.firstIndex(where: { $0.id == path }) else { return }
        if items[i].placement == .remove { items[i].placement = .optional }
        else if items[i].placement == .optional { items[i].placement = .remove }
    }
}

public enum Planner {
    public static let ownBundleID = "io.github.karanzykx.wisp"

    /// An app counts as open if it, or a helper inside it, is running.
    public static func isOpen(_ app: AppRecord, running: Set<String>) -> Bool {
        running.contains { $0 == app.path || $0.hasPrefix(app.path + "/") }
    }

    public static func canMove(_ path: String) -> Bool {
        let parent = (path as NSString).deletingLastPathComponent
        guard access(parent, W_OK) == 0 else { return false }
        var info = stat()
        guard lstat(path, &info) == 0 else { return false }
        // Moving a folder rewrites its ".." entry, so it must be writable itself.
        return (info.st_mode & S_IFMT) != S_IFDIR || access(path, W_OK) == 0
    }

    public static func route(for app: AppRecord, movable: (String) -> Bool = Planner.canMove) -> AppRoute {
        if app.source == .system { return .blocked("It is part of macOS and cannot be removed.") }
        if app.bundleID == ownBundleID { return .blocked("This is the app you are using. To remove it, quit it and drag it to the Trash.") }
        if app.source == .setapp { return .blocked("Setapp manages this app. Remove it in Setapp.") }
        if app.source == .steam { return .blocked("Steam manages this game. Uninstall it in Steam.") }
        return app.systemExtensions.isEmpty && movable(app.path) ? .move : .finder
    }

    private static let databases = ["docker", "orbstack", "postgres", "mysql", "mariadb", "mongodb", "redis", "mamp",
                                    "dbngin", "utmapp", "virtualbox", "parallels", "vmware"]
    private static let vaults = ["1password", "agilebits", "bitwarden", "keepass", "dashlane", "lastpass",
                                 "enpass", "proton.pass", "authy"]

    /// Data that would hurt to lose. For these apps the data stays unless the user says otherwise.
    public static func precious(_ app: AppRecord) -> String? {
        let id = app.bundleID.lowercased()
        if vaults.contains(where: id.contains) { return "It may hold your passwords or sign-in codes." }
        if databases.contains(where: id.contains) { return "It may hold databases or virtual machines." }
        if app.handlesWebLinks { return "It holds your bookmarks, saved passwords and sign-ins." }
        return nil
    }

    public static func plan(for app: AppRecord, keepData: Bool? = nil, env: ScanEnvironment,
                            movable: (String) -> Bool = Planner.canMove) -> UninstallPlan {
        let keep = keepData ?? (precious(app) != nil)
        let route = PathRules(env: env).isKept(app.path)
            ? .blocked("It is on your never-touch list, in Preferences.") : Planner.route(for: app, movable: movable)
        let items: [PlanItem] = app.matches.map { match in
            let placement: Placement
            if !match.sharedWith.isEmpty {
                placement = .kept("Also used by \(match.sharedWith.joined(separator: ", "))")
            } else if (match.kind == .data || match.kind == .settings) && keep {
                placement = .kept("Your settings and data")
            } else if !movable(match.path) {
                placement = match.tier >= .strong ? .admin : .kept("Only the name matches, and it is protected")
            } else if match.removedByDefault || (!keep && match.tier >= .strong) {
                placement = .remove
            } else {
                placement = .optional
            }
            return PlanItem(match: match, placement: placement)
        }

        var caution: String?
        if !keep, let why = precious(app) {
            caution = "\(why) That goes to the Trash too, unless you keep it."
        } else if !app.webApps.isEmpty {
            caution = "Web apps made with it will stop working: \(app.webApps.joined(separator: ", "))."
        }
        let record = caskRecord(for: app, env: env)
        let links = links(into: app, record: record, env: env)
        return UninstallPlan(app: app, keepData: keep, route: route, items: items, links: links,
                             adminLinks: links.filter { !movable($0) }, caskRecord: record,
                             appProtected: !movable(app.path), caution: caution)
    }

    // MARK: Homebrew bookkeeping

    static let prefixes = ["/opt/homebrew", "/usr/local"]
    static let linkFolders = ["bin", "sbin", "share/man/man1", "share/zsh/site-functions", "etc/bash_completion.d",
                              "share/fish/vendor_completions.d"]

    /// The Caskroom folder is how Homebrew remembers the app. Moving it with the app keeps `brew list` right.
    static func caskRecord(for app: AppRecord, env: ScanEnvironment) -> String? {
        guard app.source == .homebrew, isToken(app.sourceDetail) else { return nil }
        return prefixes.map { env.system($0 + "/Caskroom/" + app.sourceDetail) }.first(where: Discovery.isRealDirectory)
    }

    static func isToken(_ s: String) -> Bool {
        !s.hasPrefix("-") && !s.hasPrefix(".") && s.range(of: "^[A-Za-z0-9@+._-]+$", options: .regularExpression) != nil
    }

    static func isLinkFolder(_ folder: String, env: ScanEnvironment) -> Bool {
        prefixes.contains { p in linkFolders.contains { env.system(p + "/" + $0) == folder } }
    }

    /// Where a link points, or nil when it is not a link.
    static func destination(of path: String) -> String? {
        guard let target = try? FileManager.default.destinationOfSymbolicLink(atPath: path) else { return nil }
        if target.hasPrefix("/") { return target }
        return URL(fileURLWithPath: target, relativeTo: URL(fileURLWithPath: path).deletingLastPathComponent()).standardized.path
    }

    static func pointsInto(_ path: String, app: AppRecord, record: String?) -> Bool {
        guard let target = destination(of: path) else { return false }
        return target.hasPrefix(app.path + "/") || (record.map { target.hasPrefix($0 + "/") } ?? false)
    }

    private static func links(into app: AppRecord, record: String?, env: ScanEnvironment) -> [String] {
        var found: [String] = []
        for prefix in prefixes {
            for folder in linkFolders {
                let base = env.system(prefix + "/" + folder)
                for name in ((try? FileManager.default.contentsOfDirectory(atPath: base)) ?? []).sorted()
                where pointsInto(base + "/" + name, app: app, record: record) { found.append(base + "/" + name) }
            }
        }
        return found
    }
}
