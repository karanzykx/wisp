// Quits open apps the way the Dock does, so unsaved work gets its own prompt.

import AppKit

public enum Quitter {
    /// Whether macOS knows an app with this identifier. A copy in the Trash does not count.
    public static func isInstalled(_ id: String) -> Bool {
        guard let path = NSWorkspace.shared.urlForApplication(withBundleIdentifier: id)?.path else { return false }
        return !path.contains("/.Trash/") && !path.hasPrefix("/private/var/") && FileManager.default.fileExists(atPath: path)
    }

    /// Running programs that live inside an app bundle: the app itself and its helpers.
    static func programs(in path: String) -> [NSRunningApplication] {
        NSWorkspace.shared.runningApplications.filter { r in
            guard let p = r.bundleURL?.path, p == path || p.hasPrefix(path + "/") else { return false }
            // The list above can lag behind, so ask the system whether the process is still there.
            return !r.isTerminated && kill(r.processIdentifier, 0) == 0
        }
    }

    /// Asks every app to quit and waits. Returns the apps that are still open.
    /// Must not be called on the main thread, which has to stay free for the apps' own dialogs.
    public static func quit(_ paths: [String], timeout: TimeInterval = 12, force: Bool = false) -> [String] {
        for path in paths {
            for r in programs(in: path) { _ = force ? r.forceTerminate() : r.terminate() }
        }
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            let open = stillOpen(paths)
            if open.isEmpty { return [] }
            for path in open {
                // Once the app itself has gone, its windowless helpers have nothing to save.
                let left = programs(in: path)
                if !left.contains(where: { $0.bundleURL?.path == path }) { left.forEach { _ = $0.forceTerminate() } }
            }
            Thread.sleep(forTimeInterval: 0.25)
        }
        return stillOpen(paths)
    }

    private static func stillOpen(_ paths: [String]) -> [String] {
        paths.filter { !programs(in: $0).isEmpty }
    }
}
