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
    public var caskNeedsAdmin = false
    public var caskDeletes: [String] = []       // extra files `brew uninstall` removes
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

    /// Idle only when a real usage date is old and nothing suggests recent activity.
    public func isIdle(days: Int = 90, now: Date = Date()) -> Bool {
        guard source != .system, case .used(let d) = lastUsed else { return false }
        return now.timeIntervalSince(d) > Double(days) * 86400
    }

    /// The way this app should be removed. Informational in this version.
    public var removalAdvice: String {
        if source == .system { return "Part of macOS, so it cannot be removed." }
        var steps: [String] = []
        if !uninstallers.isEmpty { steps.append("It ships its own uninstaller. Use that first.") }
        switch source {
        case .homebrew: steps.append("Installed with Homebrew: brew uninstall --cask \(sourceDetail)")
        case .appStore: steps.append("From the App Store: move it to the Trash, then review its container.")
        case .package: steps.append("Installed by a package: its receipt lists files outside the app.")
        case .setapp: steps.append("Managed by Setapp: remove it from Setapp.")
        case .steam: steps.append("Managed by Steam: uninstall it from Steam.")
        case .direct: if uninstallers.isEmpty { steps.append("Quit it, then move the app and its files to the Trash.") }
        case .system: break
        }
        if !systemExtensions.isEmpty {
            steps.append("It has a system extension: delete the app in Finder so macOS can deactivate it.")
        }
        return steps.joined(separator: " ")
    }
}
