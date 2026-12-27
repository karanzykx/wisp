// Only one copy of Wisp should run: two would show two icons and overwrite each other's history.
// The copy that was opened last stays. An older one is asked to quit, after any clean it is busy with.

import AppKit

enum OtherCopies {
    /// The parent of a process and when it was started.
    static func facts(_ pid: pid_t) -> (parent: pid_t, started: Double)? {
        var info = proc_bsdinfo()
        let size = Int32(MemoryLayout<proc_bsdinfo>.size)
        guard proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, size) == size else { return nil }
        return (pid_t(info.pbi_ppid), Double(info.pbi_start_tvsec) + Double(info.pbi_start_tvusec) / 1_000_000)
    }

    /// Copies that were opened before this one. Never a newer one, so two copies cannot close each other.
    static func older() -> [NSRunningApplication] {
        let me = ProcessInfo.processInfo.processIdentifier
        guard let id = Bundle.main.bundleIdentifier, let mine = facts(me)?.started else { return [] }
        return NSRunningApplication.runningApplications(withBundleIdentifier: id).filter {
            guard $0.processIdentifier != me, !$0.isTerminated, let theirs = facts($0.processIdentifier) else { return false }
            return theirs.started < mine
        }
    }

    /// The engine writes its process number down while it runs.
    static func engine() -> pid_t? {
        let folder = ProcessInfo.processInfo.environment["TMPDIR"] ?? "/tmp"
        guard let text = try? String(contentsOfFile: (folder as NSString).appendingPathComponent("wisp.lock/pid"), encoding: .utf8),
              let pid = pid_t(text.trimmingCharacters(in: .whitespacesAndNewlines)), kill(pid, 0) == 0 else { return nil }
        return pid
    }

    /// Whether this copy is cleaning. A scan does not count: it changes nothing and can stop at any time.
    static func isCleaning(_ app: pid_t) -> Bool {
        guard let engine = engine(), facts(engine)?.parent == app else { return false }
        let ps = Process(), pipe = Pipe()
        ps.executableURL = URL(fileURLWithPath: "/bin/ps")
        ps.arguments = ["-ww", "-o", "command=", "-p", "\(engine)"]
        ps.standardOutput = pipe
        guard (try? ps.run()) != nil else { return true }
        let command = String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        ps.waitUntilExit()
        return !command.contains("--dry-run")
    }

    // MARK: Being the only one

    private static var alone = false
    private static var waiting: [() -> Void] = []

    /// Runs `go` once no older copy is in the way. The first scan waits for this, because only one can run at a time.
    static func whenAlone(_ go: @escaping () -> Void) { if alone { go() } else { waiting.append(go) } }
    private static func done() { alone = true; waiting.forEach { $0() }; waiting = [] }

    /// Called once, when Wisp opens.
    static func close() {
        let copies = Engine.isDemo || Engine.isSnapshotRun ? [] : older()
        guard !copies.isEmpty else { done(); return }
        Engine.shared.status = "Waiting for the other copy of Wisp to finish…"
        DispatchQueue.global(qos: .userInitiated).async {
            var stayed = false
            for copy in copies {
                let pid = copy.processIdentifier
                while kill(pid, 0) == 0 && isCleaning(pid) { Thread.sleep(forTimeInterval: 0.5) }
                let version = copy.bundleURL.flatMap { Bundle(url: $0)?.infoDictionary?["CFBundleShortVersionString"] as? String }
                _ = copy.terminate()
                // It may be finishing an uninstall, so it gets time. It is never forced.
                let end = Date().addingTimeInterval(120)
                while kill(pid, 0) == 0 && Date() < end { Thread.sleep(forTimeInterval: 0.2) }
                if kill(pid, 0) == 0 { stayed = true }
                else { ActivityLog.note(.closed, "Closed another open copy of Wisp\(version.map { " (\($0))" } ?? "")") }
            }
            // Its scan may need a moment to stop.
            let end = Date().addingTimeInterval(30)
            while !stayed && engine() != nil && Date() < end { Thread.sleep(forTimeInterval: 0.2) }
            DispatchQueue.main.async {
                Engine.shared.loadHistory()
                Engine.shared.showToast(stayed ? "Another copy of Wisp is still open. Quit it from its menu bar icon." : "Closed the other copy of Wisp.")
                done()
            }
        }
    }
}
