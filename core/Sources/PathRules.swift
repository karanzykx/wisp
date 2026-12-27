// Which paths may ever be shown as "belonging to an app". The same rules will
// gate removal later, so they refuse by default.

import Foundation

struct PathRules {
    let env: ScanEnvironment
    private let keep: [String]

    init(env: ScanEnvironment) {
        self.env = env
        let text = (try? String(contentsOfFile: env.home + "/.config/wisp/keep.txt", encoding: .utf8)) ?? ""
        keep = text.components(separatedBy: "\n").compactMap { line in
            var entry = (line.components(separatedBy: "#").first ?? "").trimmingCharacters(in: .whitespaces)
            guard !entry.isEmpty else { return nil }
            if entry.hasPrefix("~") { entry = env.home + entry.dropFirst() }
            while entry.count > 1 && entry.hasSuffix("/") { entry.removeLast() }
            return entry
        }
    }

    /// Folders inside a Library that are shared by everything: only their contents can belong to one app.
    private static let sharedFolders: Set<String> = [
        "Application Support", "Application Scripts", "Caches", "Containers", "Group Containers", "Preferences",
        "Logs", "LaunchAgents", "LaunchDaemons", "PrivilegedHelperTools", "HTTPStorages", "WebKit", "Cookies",
        "Saved Application State", "Frameworks", "Extensions", "PreferencePanes", "Services", "QuickLook",
        "Spotlight", "Internet Plug-Ins", "Input Methods", "Screen Savers", "Fonts", "Audio", "ColorPickers",
        "Developer", "Apple", "StartupItems", "SystemExtensions", "Security",
    ]
    private static let neverInside = ["Keychains", "Mobile Documents", "CloudStorage", "Passwords", "Accounts",
                                      "Mail", "Messages", "Photos", "Safari"]
    private static let privateDotFolders: Set<String> = [
        ".ssh", ".gnupg", ".config", ".local", ".cache", ".Trash", ".aws", ".kube", ".docker-config", ".netrc",
    ]

    /// On the user's never-touch list, or containing something that is.
    func isKept(_ path: String) -> Bool {
        keep.contains { entry in
            entry.hasPrefix("/") ? path == entry || path.hasPrefix(entry + "/") || entry.hasPrefix(path + "/")
                                 : path.hasSuffix("/" + entry) || path.contains("/" + entry + "/")
        }
    }

    static func isNormal(_ path: String) -> Bool {
        path.hasPrefix("/") && !path.contains("/../") && !path.hasSuffix("/..") && !path.contains("//")
            && !path.contains("/./") && !path.contains("\n")
    }

    /// - Parameter place: where the item is right now, when that is not `path` (it is in the Trash).
    func allows(_ path: String, at place: String? = nil) -> Bool {
        guard PathRules.isNormal(path), !isKept(path) else { return false }
        let userLibrary = env.home + "/Library/"
        let systemLibrary = env.system("/Library/")
        for library in [userLibrary, systemLibrary] where path.hasPrefix(library) {
            let parts = String(path.dropFirst(library.count)).split(separator: "/").map(String.init)
            guard let first = parts.first else { return false }
            if parts.contains(where: { PathRules.neverInside.contains($0) }) { return false }
            if first == "Preferences" && parts.count == 2 && parts[1] == "ByHost" { return false }
            if PathRules.sharedFolders.contains(first) { return parts.count >= 2 }
            return true
        }
        if path.hasPrefix(env.home + "/") {
            // Hidden folders such as ~/.vscode, never personal folders.
            let parts = String(path.dropFirst(env.home.count + 1)).split(separator: "/").map(String.init)
            guard let first = parts.first, first.hasPrefix("."), first.count > 1 else { return false }
            // A lone dot entry must be a folder: ~/.zshrc, ~/.gitconfig and ~/.npmrc are yours, not an app's.
            if parts.count == 1 && !Discovery.isRealDirectory(place ?? path) { return false }
            if PathRules.privateDotFolders.contains(first) { return first == ".config" && parts.count >= 2 }
            return true
        }
        for prefix in ["/usr/local/bin/", "/usr/local/share/", "/usr/local/lib/", "/private/etc/paths.d/", "/etc/paths.d/"]
        where path.hasPrefix(env.system(prefix)) {
            return path.count > env.system(prefix).count
        }
        return false
    }
}
