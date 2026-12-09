// Finds installed applications and reads what each one says about itself.

import Foundation
import Security

enum Discovery {
    static func appPaths(_ env: ScanEnvironment) -> [String] {
        let fm = FileManager.default
        var found: [String] = []
        func look(in folder: String, depth: Int) {
            for name in ((try? fm.contentsOfDirectory(atPath: folder)) ?? []).sorted() where !name.hasPrefix(".") {
                let path = folder + "/" + name
                if name.hasSuffix(".app") {
                    found.append(path)
                } else if depth > 0 && isRealDirectory(path) {
                    look(in: path, depth: depth - 1)
                }
            }
        }
        look(in: env.system("/Applications"), depth: 1)
        look(in: env.home + "/Applications", depth: 1)
        return found
    }

    static func isRealDirectory(_ path: String) -> Bool {
        let type = (try? FileManager.default.attributesOfItem(atPath: path))?[.type] as? FileAttributeType
        return type == .typeDirectory
    }

    static func plist(_ path: String) -> [String: Any]? {
        guard let data = FileManager.default.contents(atPath: path) else { return nil }
        return (try? PropertyListSerialization.propertyList(from: data, options: [], format: nil)) as? [String: Any]
    }

    static func read(_ path: String, env: ScanEnvironment) -> AppRecord? {
        guard let info = plist(path + "/Contents/Info.plist"),
              let bundleID = info["CFBundleIdentifier"] as? String, isIdentifier(bundleID) else { return nil }
        let fileName = ((path as NSString).lastPathComponent as NSString).deletingPathExtension
        var app = AppRecord(path: path, name: fileName, bundleID: bundleID,
                            version: info["CFBundleShortVersionString"] as? String ?? "")
        let signed = signature(path)
        app.teamID = signed.team
        app.appGroups = signed.groups.filter(isIdentifier)
        app.nestedIDs = nestedIdentifiers(path, parent: bundleID)
        app.uninstallers = uninstallers(path)
        app.systemExtensions = list(path + "/Contents/Library/SystemExtensions")
            .filter { $0.hasSuffix(".systemextension") }.map { ($0 as NSString).deletingPathExtension }
        let schemes = (info["CFBundleURLTypes"] as? [[String: Any]] ?? []).flatMap { $0["CFBundleURLSchemes"] as? [String] ?? [] }
        app.handlesWebLinks = schemes.contains("https") || schemes.contains("http")
        if isSystemApp(path, bundleID: bundleID, env: env) { app.source = .system }
        return app
    }

    /// Identifiers become path components, so anything unusual is rejected.
    static func isIdentifier(_ s: String) -> Bool {
        !s.isEmpty && !s.hasPrefix(".") && !s.contains("..")
            && s.range(of: "^[A-Za-z0-9._ -]+$", options: .regularExpression) != nil
    }

    private static func list(_ folder: String) -> [String] {
        ((try? FileManager.default.contentsOfDirectory(atPath: folder)) ?? []).sorted()
    }

    private static func isSystemApp(_ path: String, bundleID: String, env: ScanEnvironment) -> Bool {
        guard bundleID.hasPrefix("com.apple.") else { return false }
        if bundleID == "com.apple.Safari" { return true }
        let resolved = URL(fileURLWithPath: path).resolvingSymlinksInPath().path
        if resolved.hasPrefix("/System/") { return true }
        var info = stat()
        return lstat(path, &info) == 0 && (info.st_flags & UInt32(SF_RESTRICTED)) != 0
    }

    /// Helpers inside the bundle that carry the same vendor prefix. Third-party
    /// frameworks (updaters and so on) are shared between apps, so they are ignored.
    private static func nestedIdentifiers(_ path: String, parent: String) -> [String] {
        let parts = parent.split(separator: ".")
        guard parts.count >= 3 else { return [] }
        let vendor = parts.prefix(2).joined(separator: ".") + "."
        var ids = Set<String>()
        for folder in ["PlugIns", "XPCServices", "Extensions", "Library/LoginItems", "Library/SystemExtensions",
                       "Library/LaunchServices", "Helpers"] {
            let base = path + "/Contents/" + folder
            for name in list(base) {
                guard let id = plist(base + "/" + name + "/Contents/Info.plist")?["CFBundleIdentifier"] as? String,
                      id != parent, id.hasPrefix(vendor), isIdentifier(id) else { continue }
                ids.insert(id)
            }
        }
        return ids.sorted()
    }

    private static func uninstallers(_ path: String) -> [String] {
        var found: [String] = []
        let allowed: Set<String> = ["", "app", "sh", "command", "scpt", "pkg", "tool"]
        func consider(_ folder: String) {
            for name in list(folder) {
                let lower = name.lowercased()
                guard lower.contains("uninstall"), allowed.contains((lower as NSString).pathExtension) else { continue }
                found.append(folder + "/" + name)
            }
        }
        for folder in ["MacOS", "Resources", "Resources/Scripts", "Helpers"] { consider(path + "/Contents/" + folder) }
        let name = ((path as NSString).lastPathComponent as NSString).deletingPathExtension.lowercased()
        let parent = (path as NSString).deletingLastPathComponent
        for sibling in list(parent) where sibling.hasSuffix(".app") {
            let lower = sibling.lowercased()
            if lower.contains("uninstall") && lower.contains(name) && parent + "/" + sibling != path {
                found.append(parent + "/" + sibling)
            }
        }
        return found
    }

    static func signature(_ path: String) -> (team: String?, groups: [String]) {
        var code: SecStaticCode?
        guard SecStaticCodeCreateWithPath(URL(fileURLWithPath: path) as CFURL, [], &code) == errSecSuccess,
              let staticCode = code else { return (nil, []) }
        var info: CFDictionary?
        guard SecCodeCopySigningInformation(staticCode, SecCSFlags(rawValue: kSecCSSigningInformation), &info) == errSecSuccess,
              let dict = info as? [String: Any] else { return (nil, []) }
        let entitlements = dict[kSecCodeInfoEntitlementsDict as String] as? [String: Any]
        return (dict[kSecCodeInfoTeamIdentifier as String] as? String,
                entitlements?["com.apple.security.application-groups"] as? [String] ?? [])
    }
}
