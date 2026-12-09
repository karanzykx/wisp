// Works out, before anything happens, how an app would be removed, what goes,
// what stays and what could go wrong. This file only reads.

import Foundation

public enum AppRoute: Equatable {
    case trash                       // Wisp moves the app to the Trash
    case homebrew(String)            // Wisp runs `brew uninstall --cask`
    case finder(String)              // the user deletes it in Finder, with the reason
    case terminal(String, String)    // the user runs a command, with the reason
    case blocked(String)             // cannot be removed from here
}

public enum Severity: Int, Comparable {
    case note = 0, careful = 1, stop = 2
    public static func < (a: Severity, b: Severity) -> Bool { a.rawValue < b.rawValue }
}

public struct Warning: Identifiable {
    public let severity: Severity
    public let title: String
    public let detail: String
    public var id: String { title }
}

public enum Placement: Equatable {
    case remove          // ticked
    case optional        // can be ticked
    case kept(String)    // stays, and why
    case admin           // needs a password: the user does it
}

public struct PlanItem: Identifiable {
    public let match: FileMatch
    public var placement: Placement
    public var id: String { match.path }
}

public struct UninstallPlan {
    public let app: AppRecord
    public let includeData: Bool
    public var route: AppRoute
    public var items: [PlanItem]
    public var warnings: [Warning]

    public var running: Bool
    /// Nothing may start while this is true.
    public var isBlocked: Bool { running || warnings.contains { $0.severity == .stop } }
    public var needsAcknowledgement: Bool { warnings.contains { $0.severity == .careful } }
    public var selected: [PlanItem] { items.filter { $0.placement == .remove } }
    public var selectedKB: Double {
        let paths = selected.map { $0.id }
        let files = selected.filter { item in !paths.contains { item.id.hasPrefix($0 + "/") } }
            .reduce(0) { $0 + ($1.match.kb ?? 0) }
        if case .blocked = route { return files }
        return files + app.appKB
    }

    /// Ticks or unticks an item. Kept and password-protected items cannot be ticked.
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
        if app.source == .system { return .blocked("It is part of macOS.") }
        if app.bundleID == ownBundleID {
            return .blocked("Wisp cannot remove itself while it is running. Use brew uninstall --zap --cask wisp, or drag it to the Trash.")
        }
        if app.source == .setapp { return .blocked("Setapp manages this app. Remove it from Setapp.") }
        if app.source == .steam { return .blocked("Steam manages this app. Uninstall it from Steam.") }
        if !app.systemExtensions.isEmpty {
            return .finder("It has a system extension. Only deleting it in Finder lets macOS switch the extension off.")
        }
        if app.source == .homebrew && !app.sourceDetail.isEmpty {
            if app.caskNeedsAdmin {
                return .terminal("brew uninstall --cask \(app.sourceDetail)", "Homebrew needs your password to remove it.")
            }
            return .homebrew(app.sourceDetail)
        }
        if !movable(app.path) {
            return .finder(app.source == .appStore ? "App Store apps are protected. Finder will ask for your password."
                                                   : "It is protected. Finder will ask for your password.")
        }
        return .trash
    }

    public static func plan(for app: AppRecord, includeData: Bool, running: Bool, env: ScanEnvironment,
                            movable: (String) -> Bool = Planner.canMove) -> UninstallPlan {
        let route = PathRules(env: env).isKept(app.path)
            ? .blocked("It is on your never-touch list (keep.txt).") : Planner.route(for: app, movable: movable)
        let items: [PlanItem] = app.matches.map { match in
            let placement: Placement
            if !match.sharedWith.isEmpty {
                placement = .kept("Also used by \(match.sharedWith.joined(separator: ", "))")
            } else if (match.kind == .data || match.kind == .settings) && !includeData {
                placement = .kept("Your data")
            } else if !movable(match.path) {
                placement = match.tier >= .strong ? .admin : .kept("Only the name matches, and it is protected")
            } else if match.removedByDefault || (includeData && match.tier >= .strong) {
                placement = .remove
            } else {
                placement = .optional
            }
            return PlanItem(match: match, placement: placement)
        }
        let warnings = warnings(for: app, route: route, items: items, includeData: includeData)
        return UninstallPlan(app: app, includeData: includeData, route: route, items: items,
                             warnings: warnings.sorted { $0.severity > $1.severity }, running: running)
    }

    private static let holdsDatabases = ["docker", "orbstack", "postgres", "mysql", "mariadb", "mongodb", "redis", "mamp",
                                         "dbngin", "utmapp", "virtualbox", "parallels", "vmware"]
    private static let holdsPasswords = ["1password", "agilebits", "bitwarden", "keepass", "dashlane", "lastpass",
                                         "enpass", "proton.pass", "authy"]

    private static func warnings(for app: AppRecord, route: AppRoute, items: [PlanItem], includeData: Bool) -> [Warning] {
        var list: [Warning] = []
        func add(_ severity: Severity, _ title: String, _ detail: String) {
            list.append(Warning(severity: severity, title: title, detail: detail))
        }
        if case .blocked(let why) = route { add(.stop, "This app cannot be removed here", why); return list }

        let id = app.bundleID.lowercased()
        if !app.webApps.isEmpty {
            add(.careful, "Web apps made with it will stop working", app.webApps.joined(separator: ", ") + ".")
        }
        if !app.uninstallers.isEmpty {
            add(.careful, "It has its own uninstaller",
                "Run that first. It knows about parts that cannot be found from outside.")
        }
        if !app.systemExtensions.isEmpty {
            add(.careful, "It installed a system extension",
                "macOS sometimes keeps an extension after the app is gone. Wisp checks and tells you.")
        }
        if includeData && app.handlesWebLinks {
            add(.careful, "This removes your browser profile",
                "Bookmarks, saved passwords, passkeys, history and sign-ins for this browser go with it. Sync or export them first.")
        }
        if includeData && holdsDatabases.contains(where: id.contains) {
            add(.careful, "Its data may include databases or virtual machines",
                "Back up anything you need. Containers, volumes and databases can live in these folders.")
        }
        if includeData && holdsPasswords.contains(where: id.contains) {
            add(.careful, "Its data may include your passwords or sign-in codes",
                "Make sure you can reach your vault from somewhere else before removing it.")
        }
        if includeData && items.contains(where: { $0.placement == .remove && $0.match.kind == .data }) {
            add(.careful, "Your data is included", "Check the list. Anything you created in this app may be in these folders.")
        }
        switch route {
        case .homebrew(let token):
            var detail = "Homebrew deletes the app itself rather than moving it to the Trash. Get it back with brew install --cask \(token)."
            if !app.caskDeletes.isEmpty { detail += " It also deletes: \(app.caskDeletes.joined(separator: ", "))." }
            add(app.caskDeletes.isEmpty ? .note : .careful, "Homebrew removes this app", detail)
        case .terminal(_, let why): add(.careful, "One step is yours: Terminal", why)
        case .finder(let why): add(.careful, "One step is yours: Finder", why)
        default: break
        }
        if app.source == .package {
            add(.careful, "It was set up by an installer", "Some parts may need your password. They are listed separately.")
        }
        if case .used(let date) = app.lastUsed, Date().timeIntervalSince(date) < 7 * 86400 {
            add(.careful, "You used it this week", "Make sure this is the app you meant.")
        }
        let admin = items.filter { $0.placement == .admin }.count
        if admin > 0 {
            add(.careful, "\(admin) item\(admin == 1 ? " needs" : "s need") your password",
                "Wisp never asks for it. You get the commands to run afterwards.")
        }
        if items.contains(where: { !$0.match.sharedWith.isEmpty }) {
            add(.note, "Shared files stay", "Other software uses them.")
        }
        return list
    }
}
