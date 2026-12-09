// Puts the pieces together into one list of applications.

import Foundation

public struct ScanResult {
    public var apps: [AppRecord]
    public var recipesAvailable: Bool
}

public enum AppScanner {
    /// - Parameters:
    ///   - running: bundle paths of the apps that are open now
    ///   - measureContainers: reading inside other apps' containers can make macOS ask for permission
    ///   - progress: called with (done, total)
    public static func scan(_ env: ScanEnvironment, running: Set<String> = [], measureContainers: Bool = false,
                            progress: ((Int, Int) -> Void)? = nil) -> ScanResult {
        let book = RecipeBook(files: env.recipeFiles)
        let packages = Packages(env: env)
        let allPackages = packages.all()
        let casks = installedCasks(env)

        var apps = Discovery.appPaths(env).compactMap { Discovery.read($0, env: env) }
        var chosen: [String: (Recipe, Bool)] = [:]

        for i in apps.indices {
            var app = apps[i]
            let fileName = (app.path as NSString).lastPathComponent
            var candidates = book.forApp(fileName: fileName)
            let owned = app.source == .system ? [] : packages.owners(of: app.path)
            if candidates.isEmpty && !owned.isEmpty {
                candidates = book.recipes.values.filter { recipe in owned.contains { recipe.claimsPackage($0) } }
                    .sorted { ($0.token.count, $0.token) < ($1.token.count, $1.token) }
            }
            // An installed cask that claims one of the app's receipts installed it.
            let byReceipt = casks.keys.sorted().compactMap { book.recipes[$0] }
                .first { recipe in owned.contains { recipe.claimsPackage($0) } }
            // Package casks name no app. An installed one is this app's only if it quits this
            // bundle ID and is named after the app, since recipes also quit shared helpers.
            let appName = plain(app.name)
            candidates += casks.keys.sorted().compactMap { book.recipes[$0] }.filter {
                $0.apps.isEmpty && $0.mentions(app.bundleID) && plain($0.token).contains(appName)
            }
            let verified = candidates.filter { $0.mentions(app.bundleID) }
            let installed = byReceipt ?? (verified + candidates).first { casks.keys.contains($0.token) }
            let recipe = installed ?? verified.first ?? candidates.first
            let trusted = recipe.map { r in r.mentions(app.bundleID) || owned.contains { r.claimsPackage($0) } } ?? false
            if let recipe = recipe {
                chosen[app.path] = (recipe, trusted)
                app.recipe = recipe.token
            }

            if app.source != .system {
                var receipts = Set(owned)
                if let recipe = recipe, trusted {
                    receipts.formUnion(allPackages.filter { recipe.claimsPackage($0) })
                }
                receipts.formUnion(allPackages.filter { $0 == app.bundleID })
                app.receipts = receipts.sorted()

                let linked = casks.first { $0.value.contains(fileName) }?.key
                if FileManager.default.fileExists(atPath: app.path + "/Contents/_MASReceipt/receipt") {
                    app.source = .appStore
                } else if let token = linked ?? installed?.token {
                    app.source = .homebrew; app.sourceDetail = token
                    app.caskNeedsAdmin = book.recipes[token]?.needsAdmin ?? true   // unknown recipe: assume it does
                    app.caskDeletes = book.recipes[token]?.uninstallPaths ?? []
                } else if app.path.hasPrefix(env.system("/Applications/Setapp/")) {
                    app.source = .setapp
                } else if app.path.contains("/Steam/") {
                    app.source = .steam
                } else if let first = app.receipts.first {
                    app.source = .package; app.sourceDetail = first
                }
            }
            apps[i] = app
        }

        // Browsers give the web apps they create identifiers such as com.google.Chrome.app.<id>.
        for i in apps.indices {
            let prefix = apps[i].bundleID + ".app."
            apps[i].webApps = apps.filter { $0.bundleID.hasPrefix(prefix) }.map { $0.name }.sorted()
        }

        let matcher = Matcher(env: env, apps: apps)
        for i in apps.indices {
            let recipe = chosen[apps[i].path]
            apps[i].matches = matcher.matches(for: apps[i], recipe: recipe?.0, recipeVerified: recipe?.1 ?? false,
                                              packages: packages)
        }

        // Sizing is the slow part, so apps are measured side by side.
        let lock = NSLock()
        var finished = 0
        let found = apps
        DispatchQueue.concurrentPerform(iterations: found.count) { i in
            var app = found[i]
            for j in app.matches.indices {
                let path = app.matches[j].path
                let protected = path.contains("/Library/Containers/") || path.contains("/Library/Group Containers/")
                if measureContainers || !protected { app.matches[j].kb = Measure.kilobytes(path) }
            }
            app.appKB = Measure.kilobytes(app.path) ?? 0

            let usage = env.useSpotlight ? Measure.spotlight(app.path) : (lastUsed: nil, uses: nil)
            app.useCount = usage.uses
            if running.contains(app.path) {
                app.lastUsed = .running
            } else {
                // Only files that are certainly this app's count as a sign of activity.
                let activity = app.matches.filter { $0.tier == .certain && $0.sharedWith.isEmpty }
                    .compactMap { Measure.modified($0.path) }.max()
                if let used = usage.lastUsed {
                    if let activity = activity, activity.timeIntervalSince(used) > 30 * 86400 {
                        app.lastUsed = .activity(activity)
                    } else {
                        app.lastUsed = .used(used)
                    }
                } else if let activity = activity {
                    app.lastUsed = .activity(activity)
                }
            }
            lock.lock()
            apps[i] = app
            finished += 1
            progress?(finished, found.count)
            lock.unlock()
        }
        return ScanResult(apps: apps, recipesAvailable: !book.isEmpty)
    }

    private static func plain(_ s: String) -> String { s.lowercased().filter { $0.isLetter || $0.isNumber } }

    /// Installed casks and the app names linked inside each one.
    private static func installedCasks(_ env: ScanEnvironment) -> [String: Set<String>] {
        let fm = FileManager.default
        var result: [String: Set<String>] = [:]
        for prefix in ["/opt/homebrew/Caskroom", "/usr/local/Caskroom"] {
            let room = env.system(prefix)
            for token in (try? fm.contentsOfDirectory(atPath: room)) ?? [] where !token.hasPrefix(".") {
                var names = Set<String>()
                for version in (try? fm.contentsOfDirectory(atPath: room + "/" + token)) ?? [] where !version.hasPrefix(".") {
                    for name in (try? fm.contentsOfDirectory(atPath: room + "/" + token + "/" + version)) ?? []
                    where name.hasSuffix(".app") { names.insert(name) }
                }
                result[token] = names
            }
        }
        return result
    }

    /// Measures every matched file of one app, containers included.
    public static func measureAll(_ app: AppRecord) -> AppRecord {
        var copy = app
        for i in copy.matches.indices where copy.matches[i].kb == nil {
            copy.matches[i].kb = Measure.kilobytes(copy.matches[i].path)
        }
        return copy
    }
}
