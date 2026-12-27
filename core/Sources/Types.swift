// Shared types for the Apps scanner. Everything in core/ is read-only: it looks
// at applications and their files and never changes anything (tests/apps.sh checks this).

import Foundation

/// Where to look. Tests point `home` and `root` at throwaway folders.
public struct ScanEnvironment {
    public var home: String
    public var root: String            // "" for the real system
    public var recipeFiles: [String]   // Homebrew cask data already on this Mac
    public var pkgutil: String
    public var useSpotlight: Bool

    public init(home: String = NSHomeDirectory(), root: String = "", recipeFiles: [String]? = nil,
                pkgutil: String = "/usr/sbin/pkgutil", useSpotlight: Bool = true) {
        self.home = home
        self.root = root
        self.pkgutil = pkgutil
        self.useSpotlight = useSpotlight
        self.recipeFiles = recipeFiles ?? ScanEnvironment.homebrewRecipeFiles(home: home)
    }

    /// A system-wide path such as "/Library", moved under `root` for tests.
    public func system(_ path: String) -> String { root + path }

    static func homebrewRecipeFiles(home: String) -> [String] {
        let api = home + "/Library/Caches/Homebrew/api"
        var found: [String] = []
        let internalDir = api + "/internal"
        for name in (try? FileManager.default.contentsOfDirectory(atPath: internalDir)) ?? []
        where name.hasPrefix("packages.") && name.hasSuffix(".jws.json.payload") {
            found.append(internalDir + "/" + name)
        }
        found.append(api + "/cask.jws.json")
        return found.filter { FileManager.default.fileExists(atPath: $0) }
    }
}

public enum InstallSource: String, CaseIterable {
    case system, appStore, homebrew, package, setapp, steam, direct

    public var label: String {
        switch self {
        case .system: return "macOS"
        case .appStore: return "App Store"
        case .homebrew: return "Homebrew"
        case .package: return "Installer"
        case .setapp: return "Setapp"
        case .steam: return "Steam"
        case .direct: return "Direct"
        }
    }
}

/// How sure we are that a file belongs to an app.
public enum MatchTier: Int, Comparable {
    case possible = 1, strong = 2, certain = 3
    public static func < (a: MatchTier, b: MatchTier) -> Bool { a.rawValue < b.rawValue }
    public var label: String {
        switch self {
        case .certain: return "Certain"
        case .strong: return "Strong"
        case .possible: return "Possible"
        }
    }
}

public enum FileKind: String {
    case cache, logs, settings, data, background, support
    public var label: String {
        switch self {
        case .cache: return "Cache"
        case .logs: return "Logs"
        case .settings: return "Settings"
        case .data: return "Your data"
        case .background: return "Background item"
        case .support: return "Support files"
        }
    }
}

public struct FileMatch: Identifiable {
    public let path: String
    public var tier: MatchTier
    public var kind: FileKind
    public var reason: String
    public var sharedWith: [String] = []
    public var kb: Double? = nil        // nil: not measured
    public var id: String { path }

    /// What "remove the app, keep my data" takes: unshared files that are rebuilt or only serve the app.
    public var removedByDefault: Bool {
        guard sharedWith.isEmpty else { return false }
        switch kind {
        case .cache, .logs, .background: return tier >= .strong
        case .support: return tier == .certain
        case .data, .settings: return false
        }
    }
}

public enum LastUsed: Equatable {
    case running
    case used(Date)
    case activity(Date)   // no usage record, but its files changed: a hint, not proof
    case unknown
}

public struct AppRecord: Identifiable {
    public var path: String
    public var name: String
    public var bundleID: String
    public var version: String
    public var teamID: String? = nil
    public var source: InstallSource = .direct
    public var sourceDetail: String = ""
    public var appKB: Double = 0
    public var lastUsed: LastUsed = .unknown
    public var useCount: Int? = nil
    public var recipe: String? = nil            // Homebrew cask token whose recipe was used
    public var uninstallers: [String] = []
    public var systemExtensions: [String] = []
    public var matches: [FileMatch] = []
    public var handlesWebLinks = false          // a web browser
    public var webApps: [String] = []           // web apps made with it, which stop working without it
    public var id: String { path }

    // Collected during discovery, used for matching.
    var nestedIDs: [String] = []
    var appGroups: [String] = []
    public var receipts: [String] = []

    /// Measured size of the matched files; nested entries are counted once.
    public var filesKB: Double {
        let paths = matches.map { $0.path }
        return matches.filter { m in !paths.contains { m.path.hasPrefix($0 + "/") } }
            .reduce(0) { $0 + ($1.kb ?? 0) }
    }
    public var totalKB: Double { appKB + filesKB }
    public var hasUnmeasured: Bool { matches.contains { $0.kb == nil } }

    /// Idle when it was last opened long ago. Without a usage record, its own files must have been
    /// untouched for twice as long, because that is only a hint.
    public func isIdle(days: Int = 90, now: Date = Date()) -> Bool {
        guard source != .system else { return false }
        switch lastUsed {
        case .used(let d): return now.timeIntervalSince(d) > Double(days) * 86400
        case .activity(let d): return now.timeIntervalSince(d) > Double(days) * 2 * 86400
        case .running, .unknown: return false
        }
    }

    /// What is special about removing this app, in one line.
    public var removalAdvice: String {
        switch source {
        case .system: return "Part of macOS, so it cannot be removed."
        case .setapp: return "Managed by Setapp: remove it in Setapp."
        case .steam: return "Managed by Steam: uninstall it in Steam."
        default:
            return systemExtensions.isEmpty ? "Wisp can remove it, and put it back until you empty the Trash."
                : "Finder removes it, so macOS can switch off its system extension."
        }
    }
}
