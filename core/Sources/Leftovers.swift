// Finds what earlier apps left behind. Read-only, and strict on purpose: a folder counts only when it
// is named after an app identifier, no app from that developer is installed, nothing in it changed for
// a month, and there is a second sign that it came from an app.

import Foundation

public struct LeftoverFile: Identifiable {
    public let path: String
    public var kb: Double?
    public var id: String { path }
}

public struct Leftover: Identifiable {
    public let id: String            // the identifier of the app that is gone
    public var name: String
    public var files: [LeftoverFile]
    public var kb: Double { files.reduce(0) { $0 + ($1.kb ?? 0) } }
}

public enum LeftoverScanner {
    private static let places: [(folder: String, suffix: String)] = [
        ("Application Support", ""), ("Caches", ""), ("Containers", ""), ("Application Scripts", ""), ("Logs", ""),
        ("WebKit", ""), ("HTTPStorages", ""), ("HTTPStorages", ".binarycookies"), ("Cookies", ".binarycookies"),
        ("Preferences", ".plist"), ("Saved Application State", ".savedState"), ("LaunchAgents", ".plist"),
    ]
    /// Identifiers that belong to macOS, to developer tools or to updaters that several apps share.
    private static let ignored = ["com.apple.", "org.sparkle-project.", "com.github.homebrew", "org.swift.", "com.google.keystone",
                                  "com.microsoft.autoupdate", "com.plausiblelabs.", "com.crashlytics", "io.sentry", "com.bugsnag",
                                  "org.cups.", "org.webkit.", "org.python.", "com.oracle.java", "net.java.", "io.github.karanzykx."]

    /// A name a person would recognise: the last part of the identifier that is not a technical word.
    static func readable(_ path: String, id: String) -> String {
        let written = (path as NSString).lastPathComponent        // keeps the capitals of the folder name
        let source = written.lowercased().hasPrefix(id) ? String(written.prefix(id.count)) : id
        let parts = source.split(separator: ".").dropFirst().map(String.init)
        let technical = "(?i)^(desktop|app|mac|macos|macsys|osx|mas|client|ipn|agent|main|prod|release|browser|.*(extension|widgets?|helper|launcher|provider|sync))$"
        let word = parts.last { $0.range(of: technical, options: .regularExpression) == nil } ?? parts.first ?? id
        let name = word.prefix(1).uppercased() + word.dropFirst()
        // "Home" or "Player" alone says little, so the maker goes in front: "Jio Home".
        let vague = ["home", "player", "studio", "editor", "viewer", "notes", "mail", "music", "video", "photos", "chat", "launcher", "setup"]
        guard vague.contains(name.lowercased()), let maker = parts.first, maker.lowercased() != name.lowercased() else { return name }
        return maker.prefix(1).uppercased() + maker.dropFirst() + " " + name
    }

    static func vendor(_ id: String) -> String { id.lowercased().split(separator: ".").prefix(2).joined(separator: ".") }

    public static func isAppID(_ s: String) -> Bool {
        s.range(of: "^(com|org|net|io|dev|app|co|me|ai|us|uk|de|fr|eu|in|it|nl|jp|cn|ch|se|tv|xyz|sh|so|info|pro|studio|tech)(\\.[A-Za-z0-9_-]+){2,5}$",
                options: .regularExpression) != nil
            && !ignored.contains { s.lowercased().hasPrefix($0) }
    }

    /// - Parameters:
    ///   - removed: identifiers (lowercase) and names of apps Wisp uninstalled itself. For those there is nothing to guess.
    ///   - isInstalled: asks macOS whether it knows an app with this identifier, wherever it is.
    ///   - openPrivate: whether private app folders may be opened to measure them; macOS may ask otherwise.
    public static func scan(_ env: ScanEnvironment, apps: [AppRecord], removed: [String: String] = [:], openPrivate: Bool = true, quietDays: Double = 30,
                            isInstalled: (String) -> Bool) -> [Leftover] {
        let rules = PathRules(env: env)
        let book = RecipeBook(files: env.recipeFiles)
        var known = Set(apps.flatMap { [$0.bundleID] + $0.nestedIDs + $0.appGroups }.map(vendor))
        let present = Set(apps.flatMap { [$0.bundleID] + $0.nestedIDs }.map { $0.lowercased() })
        // Homebrew recipes name the identifiers of apps that call themselves something else.
        var names: [String: String] = [:]
        for recipe in book.recipes.values {
            guard let app = recipe.apps.first else { continue }
            for id in recipe.identifiers { names[id.lowercased()] = (app as NSString).deletingPathExtension }
        }
        for app in apps { if let r = app.recipe, let recipe = book.recipes[r] { known.formUnion(recipe.identifiers.map(vendor)) } }

        // An app that is installed again is not gone, and neither are the parts of a relative such as com.acme.app.beta.
        let removed = removed.filter { !present.contains($0.key) && !isInstalled($0.key) }
        func removal(of id: String) -> String? {
            removed.keys.filter { id == $0 || id.hasPrefix($0 + ".") }.max { $0.count < $1.count }.flatMap { key in
                present.contains { $0.count > key.count && (id == $0 || id.hasPrefix($0 + ".")) } ? nil : key
            }
        }

        var found: [String: [(path: String, folder: String)]] = [:]
        for place in places {
            let base = env.home + "/Library/" + place.folder
            for name in (try? FileManager.default.contentsOfDirectory(atPath: base)) ?? [] {
                guard place.suffix.isEmpty ? !name.hasSuffix(".plist") && !name.hasSuffix(".binarycookies") : name.hasSuffix(place.suffix)
                else { continue }
                let id = String(name.dropLast(place.suffix.count))
                let path = base + "/" + name
                guard isAppID(id), removal(of: id.lowercased()) != nil || !known.contains(vendor(id)), rules.allows(path) else { continue }
                found[id.lowercased(), default: []].append((path, place.folder))
            }
        }

        // Helpers (com.acme.app.helper) join the app they belong to.
        var groups: [String: [(path: String, folder: String)]] = [:]
        for id in found.keys.sorted(by: { $0.count < $1.count }) {
            let root = groups.keys.first { id.hasPrefix($0 + ".") } ?? id
            groups[root, default: []] += found[id]!
        }

        let limit = Date().addingTimeInterval(-quietDays * 86_400)
        let all = groups.compactMap { id, files -> Leftover? in
            let folders = Set(files.map { $0.folder })
            let sign = names[id] != nil || folders.contains("Containers")
                || (folders.count >= 2 && !folders.isDisjoint(with: ["Preferences", "Saved Application State"]))
            let known = removal(of: id), surelyGone = known != nil
            guard sign || surelyGone, !isInstalled(id) else { return nil }
            guard surelyGone || !files.contains(where: { (Measure.modified($0.path) ?? .distantPast) > limit }) else { return nil }
            return Leftover(id: id, name: known.flatMap { removed[$0] } ?? names[id] ?? readable(files[0].path, id: id),
                            files: files.map { LeftoverFile(path: $0.path, kb: openPrivate || $0.folder != "Containers" ? Measure.kilobytes($0.path) : nil) }.sorted { $0.path < $1.path })
        }
        // Parts of one app can have identifiers that do not start alike (com.acme.app.sync, com.acme.store.app.sync).
        return Dictionary(grouping: all) { vendor($0.id) + " " + $0.name.lowercased() }.values.map { parts in
            let first = parts.min { ($0.id.count, $0.id) < ($1.id.count, $1.id) }!
            return Leftover(id: first.id, name: first.name, files: parts.flatMap { $0.files }.sorted { $0.path < $1.path })
        }.sorted { ($1.kb, $0.id) < ($0.kb, $1.id) }
    }
}
