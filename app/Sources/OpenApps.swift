// Works out which open apps are keeping caches from being cleaned, so Wisp can offer to quit them.

import AppKit

/// One cache that was skipped because something has it open.
struct HeldCache {
    let category: String
    let title: String
    let risk: Risk
    let kb: Double
    let path: String
    let holders: [String]        // app bundle paths; empty when no app could be found
}

struct OpenApp: Identifiable {
    let path: String
    let name: String
    let kb: Double               // everything this app has a hand in keeping
    var ticked: Bool
    let note: String?
    var id: String { path }
}

enum OpenApps {
    private static let terminals: Set<String> = ["com.apple.Terminal", "com.googlecode.iterm2", "dev.warp.Warp-Stable",
                                                 "com.mitchellh.ghostty", "net.kovidgoyal.kitty", "org.alacritty",
                                                 "com.github.wez.wezterm"]

    /// "/Applications/A.app/Contents/Helpers/B.app" → "/Applications/A.app"
    private static func outermost(_ path: String) -> String? {
        guard let r = path.range(of: ".app/") else { return path.hasSuffix(".app") ? path : nil }
        return String(path[..<r.lowerBound]) + ".app"
    }

    private static func parent(of pid: pid_t) -> pid_t {
        var info = kinfo_proc()
        var size = MemoryLayout<kinfo_proc>.stride
        var query: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_PID, pid]
        guard sysctl(&query, 4, &info, &size, nil, 0) == 0, size > 0 else { return 0 }
        return info.kp_eproc.e_ppid
    }

    /// Follows a process up to the app that started it: a script run by an editor belongs to the editor.
    static func app(of pid: pid_t) -> String? {
        var current = pid
        for _ in 0..<12 where current > 1 {
            if let url = NSRunningApplication(processIdentifier: current)?.bundleURL, let top = outermost(url.path) { return top }
            current = parent(of: current)
        }
        return nil
    }

    private static func canQuit(_ path: String) -> Bool {
        path != Bundle.main.bundlePath && !path.hasPrefix("/System/")
    }

    /// `ident` is a bundle identifier, an app name or a cache folder name; `pids` are the processes with files open.
    static func holders(ident: String, pids: [pid_t]) -> [String] {
        let running = NSWorkspace.shared.runningApplications
        var found: [String] = []
        if !ident.isEmpty {
            let key = ident.lowercased()
            let match = running.first { $0.bundleIdentifier?.lowercased() == key }
                ?? running.first { $0.localizedName?.lowercased() == key }
                ?? running.first { r in r.bundleIdentifier.map { key.hasPrefix($0.lowercased() + ".") } ?? false }
            if let path = match?.bundleURL?.path, let top = outermost(path) { found.append(top) }
        }
        var unknown = false
        for pid in pids {
            if let path = app(of: pid) { if !found.contains(path) { found.append(path) } }
            else if kill(pid, 0) == 0 { unknown = true }
        }
        // Something that is not an app has it open too, so quitting apps would not free it.
        if unknown || found.contains(where: { !canQuit($0) }) { return [] }
        return found
    }

    static func list(_ held: [HeldCache]) -> [OpenApp] {
        var sizes: [String: Double] = [:]
        for h in held { for p in h.holders { sizes[p, default: 0] += h.kb } }
        return sizes.map { path, kb in
            let id = Bundle(path: path)?.bundleIdentifier ?? ""
            let isTerminal = terminals.contains(id)
            return OpenApp(path: path, name: name(path), kb: kb, ticked: !isTerminal,
                           note: isTerminal ? "Commands running in it would stop" : nil)
        }.sorted { $0.kb > $1.kb }
    }

    /// What becomes free once the ticked apps are closed: only caches whose every holder is ticked.
    static func gain(_ held: [HeldCache], quitting: Set<String>) -> [HeldCache] {
        held.filter { !$0.holders.isEmpty && Set($0.holders).isSubset(of: quitting) }
    }

    static func name(_ path: String) -> String { ((path as NSString).lastPathComponent as NSString).deletingPathExtension }

    /// Opens apps again in the background, without stealing the screen.
    static func reopen(_ paths: [String]) {
        for path in paths where FileManager.default.fileExists(atPath: path) {
            let how = NSWorkspace.OpenConfiguration()
            how.activates = false
            NSWorkspace.shared.openApplication(at: URL(fileURLWithPath: path), configuration: how, completionHandler: nil)
        }
    }
}

enum Access {
    static var hasFullDisk: Bool {
        if Engine.isDemo { return ProcessInfo.processInfo.environment["WISP_NO_ACCESS"] == nil }
        return RemovalEnvironment.hasFullAccess
    }
    static func openSettings() { open("Privacy_AllFiles") }
    static func openAutomation() { open("Privacy_Automation") }
    private static func open(_ page: String) {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?" + page) { NSWorkspace.shared.open(url) }
    }
}
