// Checking for updates, installing them and restarting. The rules live in update/.

import SwiftUI
import AppKit

final class UpdateModel: ObservableObject {
    static let shared = UpdateModel()

    enum State: Equatable {
        case idle, checking, upToDate
        case available(Release)
        case working(String)
        case ready(String)                  // installed; restart to use it
        case manual(Release, String)        // the user has to download it, and why
        case brew(Release)                  // Homebrew updates it; the command is on the clipboard
        case failed(String)
    }

    @Published var state: State = .idle
    @Published var automatic: Bool? = UserDefaults.standard.object(forKey: "autoUpdateCheck") as? Bool {
        didSet { if !Engine.isDemo { UserDefaults.standard.set(automatic, forKey: "autoUpdateCheck") } }
    }
    @Published var lastChecked = UserDefaults.standard.object(forKey: "lastUpdateCheck") as? Date
    private var timer: Timer?

    var version: String { Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "0.0.0" }
    private var publicKey: String? {
        (Bundle.main.infoDictionary?["WispUpdateKey"] as? String).flatMap { $0.isEmpty ? nil : $0 }
    }
    var brew: String? { Updates.homebrew(for: Bundle.main.bundlePath) }

    func startAutomaticChecks() {
        timer = Timer.scheduledTimer(withTimeInterval: 3600, repeats: true) { [weak self] _ in self?.checkIfDue() }
        checkIfDue()
    }

    private func checkIfDue() {
        guard automatic == true, Date().timeIntervalSince(lastChecked ?? .distantPast) > 86_400 else { return }
        check(userInitiated: false)
    }

    func allowAutomaticChecks(_ yes: Bool) {
        automatic = yes
        if yes { checkIfDue() }
    }

    func check(userInitiated: Bool) {
        if Engine.isDemo { return }
        switch state { case .checking, .working, .ready: return; default: break }
        if userInitiated { state = .checking }
        ActivityLog.note(.network, "Asked GitHub for the latest version of Wisp")
        var request = URLRequest(url: Updates.feed, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 20)
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        request.setValue("Wisp", forHTTPHeaderField: "User-Agent")
        URLSession.shared.dataTask(with: request) { data, response, error in
            DispatchQueue.main.async {
                let code = (response as? HTTPURLResponse)?.statusCode ?? 0
                guard error == nil, code == 200, let release = data.flatMap(Updates.parse) else {
                    if userInitiated { self.state = .failed("Could not reach GitHub. Check your connection and try again.") }
                    return
                }
                self.lastChecked = Date()
                UserDefaults.standard.set(self.lastChecked, forKey: "lastUpdateCheck")
                self.state = Updates.isNewer(release.version, than: self.version) ? .available(release) : .upToDate
            }
        }.resume()
    }

    func install(_ release: Release) {
        if Engine.isDemo || Engine.isSnapshotRun { return }
        // The cleaner lives inside the app, so never replace the app while it runs.
        if Engine.shared.phase == .cleaning || QuickClean.shared.busy {
            Engine.shared.showToast("Finish the clean first, then update.")
            return
        }
        let app = Bundle.main.bundlePath
        if brew != nil {
            // Homebrew would quit Wisp halfway through, so the user runs it from Terminal.
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(Updates.homebrewCommand, forType: .string)
            state = .brew(release)
            return
        }
        guard let key = publicKey, let dmg = release.dmg, let signature = release.signature else {
            state = .manual(release, "This release cannot be installed automatically.")
            return
        }
        if let why = Updates.obstacle(for: app) { state = .manual(release, why); return }
        state = .working("Downloading Wisp \(release.version)…")
        ActivityLog.note(.network, "Downloaded Wisp \(release.version) from GitHub")
        download(signature) { sigFile in
            guard let sigFile = sigFile, let text = try? String(contentsOf: sigFile, encoding: .utf8) else {
                self.state = .failed("The download failed. Try again."); return
            }
            self.download(dmg) { file in
                guard let file = file else { self.state = .failed("The download failed. Try again."); return }
                self.state = .working("Checking and installing…")
                self.work(release) {
                    defer { try? FileManager.default.removeItem(at: file); try? FileManager.default.removeItem(at: sigFile) }
                    try Updates.install(dmg: file.path, signature: text, publicKey: key, version: release.version, over: app)
                } done: { .ready(release.version) }
            }
        }
    }

    private func work(_ release: Release? = nil, _ body: @escaping () throws -> Void, done: @escaping () -> State) {
        DispatchQueue.global(qos: .userInitiated).async {
            var next: State
            do { try body(); next = done() }
            catch let e as UpdateError {
                if case .cannotReplace = e, let release = release {
                    next = .manual(release, "Wisp could not replace itself. Download the new version and drag it over this one.")
                } else { next = .failed(e.message) }
            }
            catch { next = .failed(error.localizedDescription) }
            DispatchQueue.main.async { self.state = next }
        }
    }

    private func download(_ url: URL, _ done: @escaping (URL?) -> Void) {
        URLSession.shared.downloadTask(with: url) { temporary, response, error in
            var kept: URL?
            if error == nil, (response as? HTTPURLResponse)?.statusCode == 200, let temporary = temporary {
                let target = URL(fileURLWithPath: NSTemporaryDirectory())
                    .appendingPathComponent(UUID().uuidString + "-" + url.lastPathComponent)
                if (try? FileManager.default.moveItem(at: temporary, to: target)) != nil { kept = target }
            }
            DispatchQueue.main.async { done(kept) }
        }.resume()
    }

    func copyBrewCommand() {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(Updates.homebrewCommand, forType: .string)
        Engine.shared.showToast("Copied. Paste it into Terminal.")
    }

    /// Waits for this copy to quit, then opens the new one.
    func restart() {
        if Engine.isDemo || Engine.isSnapshotRun { return }
        let task = Process()
        task.executableURL = URL(fileURLWithPath: "/bin/sh")
        task.arguments = ["-c", "while kill -0 \(ProcessInfo.processInfo.processIdentifier) 2>/dev/null; do sleep 0.2; done; /usr/bin/open \"$1\"",
                          "wisp-restart", Bundle.main.bundlePath]
        guard (try? task.run()) != nil else { Engine.shared.showToast("Quit and reopen Wisp to finish."); return }
        NSApp.terminate(nil)
    }

    func loadDemo(_ kind: String) {
        let page = URL(string: "https://github.com/karanzykx/wisp/releases")!
        let release = Release(version: "9.9.9", notes: "", page: page)
        automatic = kind == "ask" ? nil : true
        lastChecked = Date()
        switch kind {
        case "available": state = .available(release)
        case "ready": state = .ready(release.version)
        case "ask": state = .idle
        default: state = .upToDate
        }
    }
}

/// After Full Disk Access was given: says that an unfinished removal can be finished, until it is.
struct ReadyBanner: View {
    @ObservedObject var m = AppsModel.shared
    @ObservedObject var nav = Navigation.shared

    var body: some View {
        let count = m.ready.reduce(0) { $0 + ($1.left?.count ?? 0) }
        if count > 0 && nav.tab != .history {
            strip("lock.open.fill", "Wisp has Full Disk Access now. \(count) file\(count == 1 ? "" : "s") that had to stay can go to the Trash.") {
                Button("Show") { nav.tab = .history }.buttonStyle(SoftButtonStyle())
            }
        }
    }
}

/// A thin strip under the tabs, shown only when there is something to say.
struct UpdateBanner: View {
    @ObservedObject var u = UpdateModel.shared

    var body: some View {
        Group {
            switch u.state {
            case .available(let r):
                strip("arrow.down.circle.fill", "Wisp \(r.version) is available.") {
                    Button("What's new") { NSWorkspace.shared.open(r.page) }.buttonStyle(SoftButtonStyle())
                    Button(u.brew != nil ? "Update with Homebrew" : "Update now") { u.install(r) }.buttonStyle(SoftButtonStyle())
                }
            case .working(let text):
                strip(nil, text) { EmptyView() }
            case .ready(let v):
                strip("checkmark.circle.fill", "Wisp \(v) is installed. Restart to use it.") {
                    Button("Later") { u.state = .idle }.buttonStyle(SoftButtonStyle())
                    Button("Restart now") { u.restart() }.buttonStyle(SoftButtonStyle())
                }
            case .manual(let r, let why):
                strip("exclamationmark.circle.fill", why) {
                    Button("Download \(r.version)") { NSWorkspace.shared.open(r.page) }.buttonStyle(SoftButtonStyle())
                }
            case .failed(let why):
                strip("xmark.circle.fill", why) {
                    Button("Dismiss") { u.state = .idle }.buttonStyle(SoftButtonStyle())
                }
            case .brew(let r):
                strip("terminal", "Wisp \(r.version) is available. The Homebrew command is copied: paste it in Terminal, then reopen Wisp.") {
                    Button("Copy again") { u.copyBrewCommand() }.buttonStyle(SoftButtonStyle())
                    Button("Done") { u.state = .idle }.buttonStyle(SoftButtonStyle())
                }
            default:
                if u.automatic == nil && (!Engine.isDemo || ProcessInfo.processInfo.environment["WISP_UPDATE_DEMO"] == "ask") {
                    strip("arrow.triangle.2.circlepath", "Check for updates once a day? Nothing about you or your Mac is sent.") {
                        Button("Not now") { u.allowAutomaticChecks(false) }.buttonStyle(SoftButtonStyle())
                        Button("Yes, check") { u.allowAutomaticChecks(true) }.buttonStyle(SoftButtonStyle())
                    }
                }
            }
        }
    }
}

private func strip<C: View>(_ symbol: String?, _ text: String, @ViewBuilder _ actions: () -> C) -> some View {
    HStack(spacing: 10) {
        if let symbol = symbol { Image(systemName: symbol).foregroundColor(Theme.accentA) } else { Spinner() }
        Text(text).font(ui(12, .medium)).foregroundColor(.white.opacity(0.9))
            .fixedSize(horizontal: false, vertical: true)
        Spacer(minLength: 8)
        actions()
    }
    .padding(.horizontal, 14).padding(.vertical, 8)
    .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Theme.accentA.opacity(0.10)))
    .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).stroke(Theme.accentA.opacity(0.25), lineWidth: 1))
    .padding(.horizontal, 24).padding(.top, 34)
}
