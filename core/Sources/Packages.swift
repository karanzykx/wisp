// Installer package receipts, read through pkgutil (query options only).

import Foundation

struct Packages {
    let env: ScanEnvironment

    private func query(_ arguments: [String]) -> String {
        let task = Process()
        task.executableURL = URL(fileURLWithPath: env.pkgutil)
        task.arguments = arguments
        let out = Pipe()
        task.standardOutput = out
        task.standardError = FileHandle.nullDevice
        do { try task.run() } catch { return "" }
        let data = out.fileHandleForReading.readDataToEndOfFile()
        task.waitUntilExit()
        return String(data: data, encoding: .utf8) ?? ""
    }

    private func lines(_ text: String) -> [String] { text.components(separatedBy: "\n").filter { !$0.isEmpty } }

    func all() -> [String] { lines(query(["--pkgs"])).filter { !$0.hasPrefix("com.apple.") } }

    func owners(of path: String) -> [String] {
        lines(query(["--file-info", path])).compactMap { line in
            line.hasPrefix("pkgid: ") ? String(line.dropFirst(7)) : nil
        }.filter { !$0.hasPrefix("com.apple.") }
    }

    /// Absolute paths a package installed.
    func files(of package: String) -> [String] {
        var base = ""
        for line in lines(query(["--pkg-info", package])) where line.hasPrefix("location: ") {
            base = String(line.dropFirst(10))
        }
        base = base.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        let prefix = base.isEmpty ? "/" : "/" + base + "/"
        return lines(query(["--files", package])).map { env.system(prefix + $0) }
    }
}
