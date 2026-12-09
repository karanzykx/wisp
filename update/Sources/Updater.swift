// Finds a newer release and installs it. Rules:
//   1. Only releases of this repository, over HTTPS.
//   2. A download is installed only if it carries a valid signature made with the
//      project's update key. Without a key built in, Wisp only links to the download.
//   3. The app inside must be Wisp, be the announced version, be newer than the
//      running one and have an intact code signature.
//   4. The swap is atomic: a failed update leaves the current app as it was.

import Foundation
import CryptoKit

public struct Release: Equatable {
    public var version: String
    public var notes: String
    public var page: URL
    public var dmg: URL?
    public var signature: URL?
}

public enum UpdateError: Error, Equatable {
    case badSignature, wrongApp, notNewer, damaged, cannotReplace(String), failed(String)

    public var message: String {
        switch self {
        case .badSignature: return "The download's signature does not match, so it was not installed."
        case .wrongApp: return "The download is not the version of Wisp that was announced, so it was not installed."
        case .notNewer: return "The download is not newer than this copy."
        case .damaged: return "The downloaded app is damaged, so it was not installed."
        case .cannotReplace(let why): return "Wisp could not replace itself: \(why)"
        case .failed(let why): return why
        }
    }
}

public enum Updates {
    public static let homebrewCommand = "brew update && brew upgrade --cask karanzykx/tap/wisp"
    public static let repository = "karanzykx/wisp"
    public static let feed = URL(string: "https://api.github.com/repos/karanzykx/wisp/releases/latest")!

    /// "1.2.0" compared with "1.10.0", number by number.
    public static func isNewer(_ a: String, than b: String) -> Bool {
        func parts(_ s: String) -> [Int] { s.split(separator: ".").map { Int($0) ?? 0 } }
        let x = parts(a), y = parts(b)
        for i in 0..<max(x.count, y.count) {
            let l = i < x.count ? x[i] : 0, r = i < y.count ? y[i] : 0
            if l != r { return l > r }
        }
        return false
    }

    private static func isOurs(_ url: URL) -> Bool {
        url.scheme == "https" && url.host == "github.com" && url.path.hasPrefix("/\(repository)/")
    }

    /// Reads GitHub's "latest release" answer. Drafts, pre-releases and foreign links are ignored.
    public static func parse(_ data: Data) -> Release? {
        guard let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              json["draft"] as? Bool != true, json["prerelease"] as? Bool != true,
              let tag = json["tag_name"] as? String,
              tag.range(of: "^v[0-9]+\\.[0-9]+\\.[0-9]+$", options: .regularExpression) != nil,
              let page = (json["html_url"] as? String).flatMap(URL.init), isOurs(page) else { return nil }
        var release = Release(version: String(tag.dropFirst()), notes: json["body"] as? String ?? "", page: page)
        for asset in json["assets"] as? [[String: Any]] ?? [] {
            guard let name = asset["name"] as? String,
                  let url = (asset["browser_download_url"] as? String).flatMap(URL.init), isOurs(url) else { continue }
            if name == "Wisp.dmg" { release.dmg = url }
            if name == "Wisp.dmg.sig" { release.signature = url }
        }
        return release
    }

    /// `signature` and `publicKey` are base64, as written by scripts/update_key.swift.
    public static func isSigned(_ file: Data, signature: String, publicKey: String) -> Bool {
        let blank = CharacterSet.whitespacesAndNewlines
        guard let sig = Data(base64Encoded: signature.trimmingCharacters(in: blank)),
              let raw = Data(base64Encoded: publicKey.trimmingCharacters(in: blank)),
              let key = try? Curve25519.Signing.PublicKey(rawRepresentation: raw) else { return false }
        return key.isValidSignature(sig, for: file)
    }

    private static func run(_ tool: String, _ arguments: [String], extra: [String: String] = [:]) -> (status: Int32, output: String) {
        let task = Process()
        task.executableURL = URL(fileURLWithPath: tool)
        task.arguments = arguments
        var environment = ProcessInfo.processInfo.environment
        for (key, value) in extra { environment[key] = value }
        task.environment = environment
        let out = Pipe()
        task.standardOutput = out
        task.standardError = out
        task.standardInput = FileHandle.nullDevice
        do { try task.run() } catch { return (127, error.localizedDescription) }
        let data = out.fileHandleForReading.readDataToEndOfFile()
        task.waitUntilExit()
        return (task.terminationStatus, String(decoding: data, as: UTF8.self))
    }

    private static func info(_ app: String) -> (id: String, version: String)? {
        guard let data = FileManager.default.contents(atPath: app + "/Contents/Info.plist"),
              let plist = (try? PropertyListSerialization.propertyList(from: data, options: [], format: nil)) as? [String: Any],
              let id = plist["CFBundleIdentifier"] as? String,
              let version = plist["CFBundleShortVersionString"] as? String else { return nil }
        return (id, version)
    }

    public static func version(of app: String) -> String? { info(app)?.version }

    /// Why the running copy cannot be replaced in place, or nil when it can.
    public static func obstacle(for app: String) -> String? {
        if app.contains("/AppTranslocation/") || app.hasPrefix("/Volumes/") {
            return "Move Wisp to your Applications folder first, then check again."
        }
        let parent = (app as NSString).deletingLastPathComponent
        if access(parent, W_OK) != 0 || access(app, W_OK) != 0 {
            return "This copy is protected. Download the new version and drag it over this one."
        }
        return nil
    }

    /// Installs the app inside `dmg` over `current`.
    public static func install(dmg: String, signature: String, publicKey: String, version: String,
                               over current: String) throws {
        guard let data = FileManager.default.contents(atPath: dmg),
              isSigned(data, signature: signature, publicKey: publicKey) else { throw UpdateError.badSignature }
        guard let old = info(current) else { throw UpdateError.cannotReplace("this copy could not be read") }
        guard isNewer(version, than: old.version) else { throw UpdateError.notNewer }

        let fm = FileManager.default
        let mount = NSTemporaryDirectory() + "wisp-update-" + UUID().uuidString
        try fm.createDirectory(atPath: mount, withIntermediateDirectories: true)
        let attached = run("/usr/bin/hdiutil", ["attach", dmg, "-nobrowse", "-readonly", "-mountpoint", mount])
        guard attached.status == 0 else { throw UpdateError.failed("The download could not be opened.") }
        defer {
            _ = run("/usr/bin/hdiutil", ["detach", mount, "-force"])
            try? fm.removeItem(atPath: mount)      // only the now empty mount point
        }

        let fresh = mount + "/Wisp.app"
        guard let new = info(fresh), new.id == old.id, new.version == version else { throw UpdateError.wrongApp }

        // Prepare the new copy on the same disk as the old one, so the swap is a rename.
        let currentURL = URL(fileURLWithPath: current)
        let staging: URL
        do {
            staging = try fm.url(for: .itemReplacementDirectory, in: .userDomainMask, appropriateFor: currentURL, create: true)
        } catch { throw UpdateError.cannotReplace(error.localizedDescription) }
        defer { try? fm.removeItem(at: staging) }
        let staged = staging.appendingPathComponent("Wisp.app")
        guard run("/usr/bin/ditto", [fresh, staged.path]).status == 0,
              run("/usr/bin/codesign", ["--verify", "--deep", "--strict", staged.path]).status == 0 else {
            throw UpdateError.damaged
        }
        do {
            _ = try fm.replaceItemAt(currentURL, withItemAt: staged)
        } catch { throw UpdateError.cannotReplace(error.localizedDescription) }
    }

    // MARK: Copies installed with Homebrew (they update through Homebrew, so its records stay right)

    public static func homebrew(for app: String) -> String? {
        guard app == "/Applications/Wisp.app" else { return nil }
        for prefix in ["/opt/homebrew", "/usr/local"]
        where FileManager.default.fileExists(atPath: prefix + "/Caskroom/wisp")
            && FileManager.default.isExecutableFile(atPath: prefix + "/bin/brew") {
            return prefix + "/bin/brew"
        }
        return nil
    }
}
