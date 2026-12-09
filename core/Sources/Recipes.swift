// Reads the removal recipes (uninstall and zap stanzas) from the Homebrew cask
// data that is already on this Mac. Nothing is downloaded. Recipes are hints:
// every path they name is still filtered by PathRules.

import Foundation

struct Recipe {
    var token: String
    var apps: [String] = []
    var paths: [String] = []        // may contain "~" and "*"
    var identifiers: [String] = []  // quit and launchctl ids
    var packages: [String] = []     // pkgutil ids, which Homebrew treats as patterns
    var uninstallPaths: [String] = []   // what a plain `brew uninstall` deletes, beyond the app
    var needsAdmin = false              // `brew uninstall` would ask for a password

    /// True when the recipe names this bundle identifier, so it is about this app and not a namesake.
    func mentions(_ bundleID: String) -> Bool {
        let id = bundleID.lowercased()
        if (identifiers + packages).contains(where: { $0.lowercased() == id }) { return true }
        return paths.contains { path in
            path.lowercased().components(separatedBy: "/").contains { part in
                part == id || part == id + ".plist" || part == id + ".savedstate"
            }
        }
    }

    func claimsPackage(_ pkg: String) -> Bool {
        packages.contains { pattern in
            pkg == pattern || pkg.range(of: "^(?:" + pattern + ")$", options: .regularExpression) != nil
        }
    }
}

struct RecipeBook {
    var recipes: [String: Recipe] = [:]
    private var byApp: [String: [String]] = [:]

    var isEmpty: Bool { recipes.isEmpty }

    init(files: [String]) {
        for file in files {
            guard let data = FileManager.default.contents(atPath: file) else { continue }
            for recipe in RecipeBook.parse(data) { recipes[recipe.token] = recipe }
            if !recipes.isEmpty { break }
        }
        for recipe in recipes.values {
            for app in Set(recipe.apps) { byApp[app, default: []].append(recipe.token) }
        }
    }

    func forApp(fileName: String) -> [Recipe] {
        (byApp[fileName] ?? []).sorted { ($0.count, $0) < ($1.count, $1) }.compactMap { recipes[$0] }
    }

    /// Accepts Homebrew's local package file (one JSON document per line), the
    /// signed cask list, or the plain array served by formulae.brew.sh.
    static func parse(_ data: Data) -> [Recipe] {
        func decode(_ d: Data) -> Any? { try? JSONSerialization.jsonObject(with: d) }
        if let whole = decode(data) {
            if let list = whole as? [[String: Any]] { return list.compactMap(fromList) }
            if let dict = whole as? [String: Any] {
                if let payload = dict["payload"] as? String { return parse(Data(payload.utf8)) }
                if let casks = dict["casks"] as? [String: Any] { return fromTable(casks) }
            }
        }
        for line in data.split(separator: UInt8(ascii: "\n")) {
            if let dict = decode(Data(line)) as? [String: Any], let casks = dict["casks"] as? [String: Any] {
                return fromTable(casks)
            }
        }
        return []
    }

    private static func strings(_ value: Any?) -> [String] {
        if let s = value as? String { return [s] }
        return (value as? [Any])?.compactMap { $0 as? String } ?? []
    }

    private static func absorb(_ stanza: [String: Any], into recipe: inout Recipe, uninstall: Bool) {
        for (rawKey, value) in stanza {
            if uninstall {
                switch rawKey.trimmingCharacters(in: CharacterSet(charactersIn: ":")) {
                case "pkgutil", "kext", "script", "early_script": recipe.needsAdmin = true
                case "delete", "trash":
                    for path in strings(value) where !path.hasSuffix(".app") {
                        recipe.uninstallPaths.append(path)
                        if path.hasPrefix("/Library/") || path.hasPrefix("/usr/") || path.hasPrefix("/private/") {
                            recipe.needsAdmin = true
                        }
                    }
                default: break
                }
            }
            switch rawKey.trimmingCharacters(in: CharacterSet(charactersIn: ":")) {
            // "rmdir" is left out on purpose: those are shared parent folders that
            // Homebrew removes only when they are empty.
            case "trash", "delete":
                for path in strings(value) {
                    // Package casks have no app entry, but often delete the app they installed.
                    if path.hasPrefix("/Applications/") && path.hasSuffix(".app") && !path.contains("*") {
                        recipe.apps.append((path as NSString).lastPathComponent)
                    }
                    recipe.paths.append(path)
                }
            case "quit", "launchctl": recipe.identifiers += strings(value)
            case "pkgutil": recipe.packages += strings(value)
            default: break
            }
        }
    }

    private static func appNames(_ arguments: [Any]) -> [String] {
        var names: [String] = []
        for argument in arguments {
            if let s = argument as? String { names.append((s as NSString).lastPathComponent) }
            if let options = argument as? [String: Any], let target = (options["target"] ?? options[":target"]) as? String {
                names.append((target as NSString).lastPathComponent)
            }
        }
        return names
    }

    // Local package file: {"token": {"raw_artifacts": [[":app", ["X.app"]], [":zap", {":trash": [...]}]]}}
    private static func fromTable(_ casks: [String: Any]) -> [Recipe] {
        casks.compactMap { token, value in
            guard let cask = value as? [String: Any], let artifacts = cask["raw_artifacts"] as? [[Any]] else { return nil }
            var recipe = Recipe(token: token)
            for artifact in artifacts {
                guard let kind = artifact.first as? String else { continue }
                if kind == ":app" {
                    var arguments: [Any] = []
                    for part in artifact.dropFirst() {
                        if let list = part as? [Any] { arguments += list } else { arguments.append(part) }
                    }
                    recipe.apps += appNames(arguments)
                } else if kind == ":pkg" {
                    recipe.needsAdmin = true
                } else if kind == ":uninstall" || kind == ":zap" {
                    for part in artifact.dropFirst() {
                        if let stanza = part as? [String: Any] { absorb(stanza, into: &recipe, uninstall: kind == ":uninstall") }
                    }
                }
            }
            return recipe
        }
    }

    // Public API: {"token": "x", "artifacts": [{"app": ["X.app"]}, {"zap": [{"trash": [...]}]}]}
    private static func fromList(_ cask: [String: Any]) -> Recipe? {
        guard let token = cask["token"] as? String, let artifacts = cask["artifacts"] as? [[String: Any]] else { return nil }
        var recipe = Recipe(token: token)
        for artifact in artifacts {
            if let app = artifact["app"] as? [Any] { recipe.apps += appNames(app) }
            for key in ["uninstall", "zap"] {
                for stanza in artifact[key] as? [[String: Any]] ?? [] {
                    absorb(stanza, into: &recipe, uninstall: key == "uninstall")
                }
            }
            if artifact["pkg"] != nil { recipe.needsAdmin = true }
        }
        return recipe
    }
}
