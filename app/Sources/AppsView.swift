// The Apps tab: what is installed, how it got there and which files belong to it.
// Scanning lives in core/ (read-only), removal in remove/ (Trash only).

import SwiftUI
import AppKit

enum AppSort: String, CaseIterable { case size = "Size", used = "Last used", name = "Name" }
enum AppFilter: String, CaseIterable {
    case all = "All", idle = "Idle 90+ days", homebrew = "Homebrew", appStore = "App Store", package = "Installer", direct = "Direct"
}

final class AppsModel: ObservableObject {
    static let shared = AppsModel()

    @Published var apps: [AppRecord] = []
    @Published var scanning = false
    @Published var progress = 0.0
    @Published var recipesAvailable = true
    @Published var query = ""
    @Published var sort: AppSort = .size
    @Published var filter: AppFilter = .all
    @Published var expanded: String?
    @Published var session: UninstallSession?
    @Published var journals: [Journal] = []
    private var loaded = false
    private var measured = Set<String>()

    var visible: [AppRecord] {
        let q = query.trimmingCharacters(in: .whitespaces).lowercased()
        let list = apps.filter { a in
            if !q.isEmpty && !a.name.lowercased().contains(q) && !a.bundleID.lowercased().contains(q) { return false }
            switch filter {
            case .all: return true
            case .idle: return a.isIdle()
            case .homebrew: return a.source == .homebrew
            case .appStore: return a.source == .appStore
            case .package: return a.source == .package
            case .direct: return a.source == .direct
            }
        }
        switch sort {
        case .size: return list.sorted { $0.totalKB > $1.totalKB }
        case .name: return list.sorted { $0.name.lowercased() < $1.name.lowercased() }
        case .used: return list.sorted { AppsModel.date($0.lastUsed) < AppsModel.date($1.lastUsed) }
        }
    }

    /// Oldest first; "unknown" goes last because it says nothing about age.
    private static func date(_ u: LastUsed) -> Date {
        switch u {
        case .used(let d), .activity(let d): return d
        case .running: return Date.distantFuture.addingTimeInterval(-1)
        case .unknown: return Date.distantFuture
        }
    }

    func load(force: Bool = false) {
        if Engine.isDemo { if apps.isEmpty { apps = AppsModel.sample() }; loaded = true; applyTestHooks(); return }
        if force { session = nil }
        guard !scanning, force || !loaded else { return }
        scanning = true; progress = 0
        let running = Set(NSWorkspace.shared.runningApplications.compactMap { $0.bundleURL?.path })
        DispatchQueue.global(qos: .userInitiated).async {
            let result = AppScanner.scan(ScanEnvironment(), running: running, progress: { done, total in
                DispatchQueue.main.async { self.progress = total > 0 ? Double(done) / Double(total) : 0 }
            })
            DispatchQueue.main.async {
                self.apps = result.apps
                self.recipesAvailable = result.recipesAvailable
                self.measured = []
                self.expanded = nil
                self.scanning = false
                self.loaded = true
                self.applyTestHooks()
            }
        }
    }

    private func applyTestHooks() {
        let env = ProcessInfo.processInfo.environment
        if expanded == nil, env["WISP_EXPAND"] != nil { expanded = visible.first?.id }
        if Engine.isDemo, session == nil, let stage = env["WISP_SHEET"], let app = visible.first {
            session = UninstallSession(app: app, demoStage: stage)
        }
    }

    func uninstall(_ app: AppRecord) { session = UninstallSession(app: app) }

    func loadJournals() {
        if Engine.isDemo {
            journals = [Journal(id: "demo", appName: "Clip Converter", date: Date().addingTimeInterval(-4 * 86_400), cask: nil,
                                entries: [JournalEntry(original: "/Applications/Clip Converter.app", trashed: "", isApp: true)])]
            return
        }
        journals = Executor.journals(env: RemovalEnvironment()).filter { !$0.restored }
    }

    func putBack(_ journal: Journal) {
        guard !Engine.isDemo, !Engine.isSnapshotRun else { return }
        let outcome = Executor.restore(journal, env: RemovalEnvironment())
        var text = outcome.problems.isEmpty ? "Put back \(journal.appName)." : (outcome.problems.first ?? "")
        if let cask = journal.cask { text += " Reinstall the app with: brew install --cask \(cask)" }
        Engine.shared.showToast(text)
        loadJournals()
        load(force: true)
    }

    /// Opening a row also measures its containers, which macOS may ask permission for.
    func toggle(_ app: AppRecord) {
        expanded = expanded == app.id ? nil : app.id
        guard expanded == app.id, !Engine.isDemo, app.hasUnmeasured, !measured.contains(app.id) else { return }
        measured.insert(app.id)
        DispatchQueue.global(qos: .userInitiated).async {
            let full = AppScanner.measureAll(app)
            DispatchQueue.main.async {
                if let i = self.apps.firstIndex(where: { $0.id == full.id }) { self.apps[i] = full }
            }
        }
    }

    /// Invented apps for screenshots, so nothing from this Mac is ever shown in them.
    static func sample() -> [AppRecord] {
        let home = NSHomeDirectory()
        let day: TimeInterval = 86_400
        func app(_ name: String, _ id: String, _ source: InstallSource, _ appKB: Double, _ used: LastUsed,
                 _ files: [(String, MatchTier, FileKind, Double, String, [String])] = []) -> AppRecord {
            var a = AppRecord(path: "/Applications/\(name).app", name: name, bundleID: id, version: "1.0")
            a.source = source; a.appKB = appKB; a.lastUsed = used
            a.matches = files.map { f in
                FileMatch(path: f.0.hasPrefix("/") ? f.0 : home + "/" + f.0, tier: f.1, kind: f.2, reason: f.4,
                          sharedWith: f.5, kb: f.3)
            }
            return a
        }
        var studio = app("Pixel Studio", "com.example.pixelstudio", .homebrew, 1_900_000, .used(Date().addingTimeInterval(-140 * day)), [
            ("Library/Application Support/com.example.pixelstudio", .certain, .data, 2_400_000, "Named after the bundle ID com.example.pixelstudio", []),
            ("Library/Caches/com.example.pixelstudio", .certain, .cache, 860_000, "Named after the bundle ID com.example.pixelstudio", []),
            ("Library/Preferences/com.example.pixelstudio.plist", .certain, .settings, 24, "Named after the bundle ID com.example.pixelstudio", []),
            ("Library/Group Containers/EXAMPLE123.com.example.shared", .strong, .data, 120_000,
             "The app is signed to use the group EXAMPLE123.com.example.shared", ["Vector Studio"]),
            ("Library/Logs/Pixel Studio", .possible, .logs, 3_100, "Has the same name as the app", [])
        ])
        studio.sourceDetail = "pixel-studio"
        var vpn = app("Tunnel VPN", "net.example.tunnel", .package, 210_000, .running)
        vpn.systemExtensions = ["net.example.tunnel.extension"]
        vpn.uninstallers = ["/Applications/Tunnel VPN.app/Contents/Resources/uninstall.sh"]
        return [
            studio,
            app("Code Forge", "dev.example.codeforge", .direct, 2_600_000, .running),
            app("Vector Studio", "com.example.vectorstudio", .appStore, 940_000, .used(Date().addingTimeInterval(-3 * day))),
            app("Meeting Room", "com.example.meetingroom", .package, 610_000, .activity(Date().addingTimeInterval(-47 * day))),
            vpn,
            app("Clip Converter", "org.example.clipconverter", .direct, 180_000, .used(Date().addingTimeInterval(-210 * day))),
            app("Quick Notes", "app.example.quicknotes", .appStore, 42_000, .unknown)
        ]
    }
}

struct SourceStyle {
    static func color(_ s: InstallSource) -> Color {
        switch s {
        case .homebrew: return Theme.warn
        case .appStore: return Theme.accentA
        case .package: return Theme.accentB
        case .system: return Theme.faint
        default: return Theme.dim
        }
    }
}

struct AppsView: View {
    @ObservedObject var m = AppsModel.shared

    var body: some View {
        Group {
            if let session = m.session { UninstallView(m: m, s: session) } else { list }
        }
        .onAppear { m.load() }
    }

    private var list: some View {
        VStack(spacing: 12) {
            HStack(alignment: .top) {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Apps").font(.system(size: 22, weight: .semibold, design: .rounded)).foregroundColor(.white)
                    Text(summary).font(.system(size: 12, design: .rounded)).foregroundColor(Theme.dim)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer()
                Button("Rescan") { m.load(force: true) }.buttonStyle(SoftButtonStyle()).disabled(m.scanning)
            }
            .padding(.horizontal, 30).padding(.top, 14)

            if !m.scanning {
                HStack(spacing: 10) {
                    HStack(spacing: 7) {
                        Image(systemName: "magnifyingglass").font(.system(size: 11)).foregroundColor(Theme.faint)
                        TextField("Search apps", text: $m.query).textFieldStyle(PlainTextFieldStyle())
                            .font(.system(size: 12, design: .rounded))
                    }
                    .padding(.horizontal, 11).padding(.vertical, 7)
                    .background(Capsule().fill(Color.white.opacity(0.07)))
                    Picker("Show", selection: $m.filter) {
                        ForEach(AppFilter.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                    }.frame(width: 175)
                    Picker("Sort", selection: $m.sort) {
                        ForEach(AppSort.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                    }.frame(width: 140)
                }
                .font(.system(size: 12, design: .rounded))
                .padding(.horizontal, 30)
            }

            ScrollView {
                LazyVStack(spacing: 8) {
                    if m.scanning {
                        VStack(spacing: 12) {
                            Spinner(size: 22)
                            Text("Looking at your apps… \(Int(m.progress * 100))%")
                                .font(.system(size: 12, design: .rounded)).foregroundColor(Theme.dim)
                        }.padding(40)
                    } else if m.visible.isEmpty {
                        Card { Text("No apps match.").font(.system(size: 12, design: .rounded))
                            .foregroundColor(Theme.dim).frame(maxWidth: .infinity).padding(24) }
                    } else {
                        ForEach(m.visible) { app in AppRow(m: m, app: app) }
                    }
                }
                .padding(.horizontal, 30).padding(.bottom, 8)
            }
            .id(m.scanning)      // a finished scan starts at the top of the list

            HStack(spacing: 6) {
                Image(systemName: "lock.shield").font(.system(size: 11))
                Text("Nothing is removed until you review it. Removed files go to the Trash and can be put back.")
                    .font(.system(size: 11, design: .rounded))
            }
            .foregroundColor(Theme.faint)
            .padding(.bottom, 14)
        }
    }

    private var summary: String {
        if m.scanning || m.apps.isEmpty { return "What is installed, how it got there, and which files belong to it." }
        let total = m.apps.reduce(0) { $0 + $1.totalKB }
        var text = "\(m.apps.count) apps using \(Fmt.size(total)). Open one to see every file and why it matched."
        if !m.recipesAvailable { text += " Homebrew recipes were not found, so fewer files may be matched." }
        return text
    }
}

struct AppRow: View {
    @ObservedObject var m: AppsModel
    let app: AppRecord
    private var open: Bool { m.expanded == app.id }

    /// Removal will need a step from the user, so say so before they start.
    private var needsStep: Bool {
        guard !Engine.isDemo else { return false }
        switch Planner.route(for: app) {
        case .finder, .terminal: return true
        default: return false
        }
    }

    private static let day: DateFormatter = {
        let f = DateFormatter(); f.dateStyle = .medium; f.timeStyle = .none; return f
    }()

    private var usedText: String {
        switch app.lastUsed {
        case .running: return "Running now"
        case .used(let d): return "Last used \(AppRow.day.string(from: d))"
        case .activity(let d): return "Files changed \(AppRow.day.string(from: d))"
        case .unknown: return "Last use unknown"
        }
    }

    var body: some View {
        Card {
            VStack(alignment: .leading, spacing: 0) {
                Button(action: { withAnimation(.easeInOut(duration: 0.18)) { m.toggle(app) } }) {
                    HStack(spacing: 12) {
                        icon.frame(width: 32, height: 32)
                        VStack(alignment: .leading, spacing: 3) {
                            HStack(spacing: 6) {
                                Text(app.name).font(.system(size: 13, weight: .semibold, design: .rounded))
                                    .foregroundColor(.white).lineLimit(1)
                                Badge(text: app.source.label, color: SourceStyle.color(app.source))
                                if app.isIdle() { Badge(text: "Idle", color: Theme.warn) }
                                if !app.uninstallers.isEmpty { Badge(text: "Own uninstaller", color: Theme.accentA) }
                                if !app.systemExtensions.isEmpty { Badge(text: "System extension", color: Theme.bad) }
                                else if needsStep { Badge(text: "Needs your help", color: Theme.warn) }
                            }
                            Text(usedText).font(.system(size: 10, design: .rounded)).foregroundColor(Theme.faint)
                        }
                        Spacer(minLength: 8)
                        Text(Fmt.size(app.totalKB)).font(.system(size: 13, weight: .semibold, design: .rounded))
                            .foregroundColor(.white.opacity(0.9))
                        Image(systemName: "chevron.right").font(.system(size: 11, weight: .semibold)).foregroundColor(Theme.faint)
                            .rotationEffect(.degrees(open ? 90 : 0))
                    }
                    .padding(12)
                    .contentShape(Rectangle())
                }
                .buttonStyle(PlainButtonStyle())

                if open { detail }
            }
        }
    }

    private var icon: some View {
        Group {
            if !Engine.isDemo, FileManager.default.fileExists(atPath: app.path) {
                Image(nsImage: NSWorkspace.shared.icon(forFile: app.path)).resizable()
            } else {
                Image(systemName: "app.fill").font(.system(size: 26)).foregroundColor(Theme.accentB)
            }
        }
    }

    private var detail: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .center, spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                Text(app.removalAdvice).font(.system(size: 11, weight: .medium, design: .rounded))
                    .foregroundColor(.white.opacity(0.8)).fixedSize(horizontal: false, vertical: true)
                Text("\(app.bundleID)  ·  app \(Fmt.size(app.appKB))  ·  other files \(Fmt.size(app.filesKB))\(app.hasUnmeasured ? " (still measuring or not readable)" : "")")
                    .font(.system(size: 10, design: .rounded)).foregroundColor(Theme.faint)
                    .fixedSize(horizontal: false, vertical: true)
            }
                Spacer(minLength: 0)
                if app.source != .system && app.bundleID != Planner.ownBundleID {
                    Button("Uninstall…") { m.uninstall(app) }.buttonStyle(SoftButtonStyle())
                }
            }
            .padding(.horizontal, 16).padding(.bottom, 8)

            if app.matches.isEmpty && app.source != .system {
                Text("No files outside the app were found.").font(.system(size: 11, design: .rounded))
                    .foregroundColor(Theme.dim).padding(.horizontal, 16).padding(.bottom, 10)
            }
            ForEach(app.matches) { match in MatchRow(match: match) }
        }
        .padding(.bottom, 6)
    }
}

struct MatchRow: View {
    let match: FileMatch

    private var tierColor: Color {
        switch match.tier {
        case .certain: return Theme.good
        case .strong: return Theme.accentA
        case .possible: return Theme.warn
        }
    }

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Badge(text: match.tier.label, color: tierColor).frame(width: 66, alignment: .leading)
            VStack(alignment: .leading, spacing: 2) {
                Text(Fmt.pretty(match.path)).font(.system(size: 11, weight: .medium, design: .rounded))
                    .foregroundColor(.white.opacity(0.9)).lineLimit(1).truncationMode(.middle)
                Text("\(match.kind.label). \(match.reason).").font(.system(size: 10, design: .rounded))
                    .foregroundColor(Theme.faint).fixedSize(horizontal: false, vertical: true)
                if !match.sharedWith.isEmpty {
                    Text("Also used by \(match.sharedWith.joined(separator: ", "))")
                        .font(.system(size: 10, weight: .semibold, design: .rounded)).foregroundColor(Theme.warn)
                }
            }
            Spacer(minLength: 8)
            if let kb = match.kb {
                Text(Fmt.size(kb)).font(.system(size: 11, weight: .medium, design: .rounded)).foregroundColor(Theme.dim)
            }
            Button(action: { Engine.shared.reveal(match.path) }) { Image(systemName: "magnifyingglass") }
                .buttonStyle(PlainButtonStyle()).foregroundColor(Theme.dim).help("Show in Finder")
        }
        .padding(.horizontal, 16).padding(.vertical, 6)
    }
}
