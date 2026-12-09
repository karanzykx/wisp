// The uninstall screen: warnings first, then exactly what goes and what stays,
// then a report. It only calls remove/ after you confirm.

import SwiftUI
import AppKit

final class UninstallSession: ObservableObject, Identifiable {
    enum Stage {
        case preparing, review, working
        case waiting(AppRoute)            // a step only the user can do
        case done(UninstallReport)
        case failed(String)
    }

    @Published var app: AppRecord
    @Published var plan: UninstallPlan?
    @Published var stage: Stage = .preparing
    @Published var includeData = false
    @Published var acknowledged = false
    @Published var armed = false          // the button wakes up a moment after the list appears
    @Published var showKept = false
    @Published var stillThere = false
    private var routeOverride: AppRoute?
    private var timer: Timer?
    let demo: Bool

    init(app: AppRecord, demoStage: String? = nil) {
        self.app = app
        self.demo = Engine.isDemo
        if demo {
            rebuild()
            stage = .review
            armed = true
            if demoStage == "done" { stage = .done(UninstallSession.sampleReport(app)) }
            return
        }
        DispatchQueue.global(qos: .userInitiated).async {
            let full = AppScanner.measureAll(app)
            DispatchQueue.main.async {
                self.app = full
                self.rebuild()
                self.stage = .review
                DispatchQueue.main.asyncAfter(deadline: .now() + 1) { self.armed = true }
            }
        }
        timer = Timer.scheduledTimer(withTimeInterval: 1.5, repeats: true) { [weak self] _ in self?.refreshRunning() }
    }

    deinit { timer?.invalidate() }

    private var runningPaths: Set<String> {
        demo ? [] : Set(NSWorkspace.shared.runningApplications.compactMap { $0.bundleURL?.path })
    }

    /// Builds the plan again; ticks the user changed are reset because the choice changed.
    func rebuild() {
        let running = Planner.isOpen(app, running: runningPaths)
        var fresh = demo
            ? Planner.plan(for: app, includeData: includeData, running: false, env: ScanEnvironment(), movable: { _ in true })
            : Planner.plan(for: app, includeData: includeData, running: running, env: ScanEnvironment())
        if let route = routeOverride { fresh.route = route }
        plan = fresh
        acknowledged = false
    }

    private func refreshRunning() {
        guard case .review = stage, var current = plan else { return }
        let running = Planner.isOpen(app, running: runningPaths)
        if running != current.running { current.running = running; plan = current }
    }

    func toggle(_ path: String) { plan?.toggle(path) }

    /// Asks the app to quit, as the Dock would. Never forces it, so unsaved work is safe.
    func quitApp() {
        for r in NSWorkspace.shared.runningApplications {
            guard let path = r.bundleURL?.path, path == app.path || path.hasPrefix(app.path + "/") else { continue }
            r.terminate()
        }
    }

    func start() {
        guard let plan = plan, !demo, !Engine.isSnapshotRun else { return }
        let fromWaiting: Bool
        if case .waiting = stage { fromWaiting = true } else { fromWaiting = false }
        let open = Planner.isOpen(app, running: runningPaths)
        stage = .working
        stillThere = false
        DispatchQueue.global(qos: .userInitiated).async {
            let result = Executor.perform(plan, env: RemovalEnvironment(), isRunning: { open })
            DispatchQueue.main.async {
                switch result {
                case .success(let report):
                    self.stage = .done(report)
                case .failure(.userStep(let route)):
                    self.routeOverride = route
                    self.plan?.route = route
                    self.stillThere = fromWaiting
                    self.stage = .waiting(route)
                case .failure(.appRunning):
                    self.stage = .review
                    self.rebuild()
                case .failure(.blocked(let why)):
                    self.stage = .failed(why)
                case .failure(.appStepFailed(let why)):
                    self.stage = .failed(why)
                }
            }
        }
    }

    static func sampleReport(_ app: AppRecord) -> UninstallReport {
        var report = UninstallReport(appName: app.name)
        report.moved = app.matches.prefix(2).map { JournalEntry(original: $0.path, trashed: "", isApp: false) }
        report.movedKB = app.appKB + 860_000
        report.kept = app.matches.filter { $0.kind == .data || $0.kind == .settings }.map { ($0.path, "Your data") }
        report.manual = [ManualStep(title: "Forget the installer receipt com.example.pkg",
                                    command: "sudo pkgutil --forget com.example.pkg")]
        report.notes = ["Space is freed when you empty the Trash. Until then the moved items can be put back."]
        report.journalID = "demo"
        return report
    }
}

private func copyToClipboard(_ text: String) {
    NSPasteboard.general.clearContents()
    NSPasteboard.general.setString(text, forType: .string)
    Engine.shared.showToast("Copied. Paste it into Terminal.")
}

private func rounded(_ size: CGFloat, _ weight: Font.Weight = .regular) -> Font {
    .system(size: size, weight: weight, design: .rounded)
}

struct UninstallView: View {
    @ObservedObject var m: AppsModel
    @ObservedObject var s: UninstallSession

    var body: some View {
        VStack(spacing: 12) {
            header
            switch s.stage {
            case .preparing: busy("Measuring everything that belongs to \(s.app.name)…")
            case .working: busy("Moving to the Trash…")
            case .review: if let plan = s.plan { review(plan) }
            case .waiting(let route): waiting(route)
            case .done(let report): done(report)
            case .failed(let why): failed(why)
            }
        }
    }

    private var header: some View {
        HStack(spacing: 12) {
            Group {
                if !s.demo, FileManager.default.fileExists(atPath: s.app.path) {
                    Image(nsImage: NSWorkspace.shared.icon(forFile: s.app.path)).resizable()
                } else {
                    Image(systemName: "app.fill").font(.system(size: 34)).foregroundColor(Theme.accentB)
                }
            }
            .frame(width: 44, height: 44)
            VStack(alignment: .leading, spacing: 3) {
                Text("Uninstall \(s.app.name)").font(rounded(20, .semibold)).foregroundColor(.white).lineLimit(1)
                Text("\(s.app.source.label)  ·  \(s.app.version.isEmpty ? s.app.bundleID : "version " + s.app.version)")
                    .font(rounded(11)).foregroundColor(Theme.dim)
            }
            Spacer()
            Button("Back to apps") { close() }.buttonStyle(SoftButtonStyle()).disabled(isWorking)
        }
        .padding(.horizontal, 30).padding(.top, 14)
    }

    private var isWorking: Bool { if case .working = s.stage { return true }; return false }

    private func close() {
        var changed = false
        if case .done = s.stage { changed = true }
        m.session = nil
        if changed && !s.demo { m.load(force: true) }
    }

    private func busy(_ text: String) -> some View {
        VStack(spacing: 12) {
            Spacer()
            Spinner(size: 24)
            Text(text).font(rounded(12)).foregroundColor(Theme.dim)
            Spacer()
        }
    }

    // MARK: Review

    private func review(_ plan: UninstallPlan) -> some View {
        let blocked = plan.warnings.contains { $0.severity == .stop }
        let optional = plan.items.filter { $0.placement == .optional }
        let admin = plan.items.filter { $0.placement == .admin }
        let kept = plan.items.filter { if case .kept = $0.placement { return true }; return false }
        return VStack(spacing: 10) {
            if !blocked {
                Picker("", selection: Binding(get: { s.includeData }, set: { s.includeData = $0; s.rebuild() })) {
                    Text("Keep my data").tag(false)
                    Text("Remove everything").tag(true)
                }
                .pickerStyle(SegmentedPickerStyle()).labelsHidden().frame(width: 300)
                Text(s.includeData ? "The app, its caches, settings and data."
                                   : "The app and its caches. Settings and data stay, so reinstalling picks up where you left off.")
                    .font(rounded(11)).foregroundColor(Theme.dim)
            }
            ScrollView {
                VStack(spacing: 8) {
                    ForEach(plan.warnings) { WarningCard(warning: $0) }
                    ForEach(s.app.uninstallers, id: \.self) { path in
                        Button(action: { Engine.shared.reveal(path) }) {
                            Text("Show its uninstaller: \((path as NSString).lastPathComponent)")
                        }.buttonStyle(SoftButtonStyle())
                    }
                    if !blocked {
                        section("Will be removed", note: "\(plan.selected.count + 1) items") {
                            appLine(plan)
                            ForEach(plan.selected) { FileLine(item: $0, toggle: s.toggle) }
                        }
                        if !optional.isEmpty {
                            section("Your call", note: "Not ticked: the evidence is weaker") {
                                ForEach(optional) { FileLine(item: $0, toggle: s.toggle) }
                            }
                        }
                        if !admin.isEmpty {
                            section("Needs your password", note: "You get the commands afterwards") {
                                ForEach(admin) { FileLine(item: $0, toggle: s.toggle) }
                            }
                        }
                        if !kept.isEmpty {
                            section("Stays", note: "\(kept.count) item\(kept.count == 1 ? "" : "s")") {
                                Button(s.showKept ? "Hide" : "Show what stays and why") { s.showKept.toggle() }
                                    .buttonStyle(PlainButtonStyle()).font(rounded(11, .medium)).foregroundColor(Theme.accentA)
                                    .padding(.horizontal, 14).padding(.vertical, 6)
                                if s.showKept { ForEach(kept) { FileLine(item: $0, toggle: s.toggle) } }
                            }
                        }
                    }
                }
                .padding(.horizontal, 30)
            }
            if !blocked { footer(plan) }
        }
    }

    private func footer(_ plan: UninstallPlan) -> some View {
        VStack(spacing: 8) {
            if plan.running {
                HStack(spacing: 10) {
                    Image(systemName: "pause.circle.fill").foregroundColor(Theme.warn)
                    Text("\(s.app.name) is open. Quit it to continue.").font(rounded(12, .medium)).foregroundColor(.white)
                    Button("Quit \(s.app.name)") { s.quitApp() }.buttonStyle(SoftButtonStyle())
                }
            }
            if plan.needsAcknowledgement {
                Button(action: { s.acknowledged.toggle() }) {
                    HStack(spacing: 8) {
                        Check(on: s.acknowledged)
                        Text("I have read the warnings above").font(rounded(12)).foregroundColor(.white.opacity(0.85))
                    }
                }.buttonStyle(PlainButtonStyle())
            }
            Button(action: { s.start() }) { Text(buttonTitle(plan)) }
                .buttonStyle(PrimaryButtonStyle())
                .disabled(plan.running || !s.armed || (plan.needsAcknowledgement && !s.acknowledged))
        }
        .padding(.bottom, 14)
    }

    private func buttonTitle(_ plan: UninstallPlan) -> String {
        switch plan.route {
        case .finder, .terminal: return "Continue to step 1"
        default: return "Uninstall (\(Fmt.size(plan.selectedKB)))"
        }
    }

    private func section<C: View>(_ title: String, note: String, @ViewBuilder content: () -> C) -> some View {
        Card {
            VStack(alignment: .leading, spacing: 0) {
                HStack {
                    Text(title).font(rounded(12, .semibold)).foregroundColor(.white)
                    Spacer()
                    Text(note).font(rounded(10)).foregroundColor(Theme.faint)
                }
                .padding(.horizontal, 14).padding(.top, 10).padding(.bottom, 4)
                content()
            }
            .padding(.bottom, 6)
        }
    }

    private func appLine(_ plan: UninstallPlan) -> some View {
        let how: String
        switch plan.route {
        case .homebrew: how = "Removed by Homebrew"
        case .finder: how = "You delete it in Finder"
        case .terminal: how = "You run one command"
        default: how = "Moved to the Trash"
        }
        return HStack(spacing: 10) {
            Check(on: true).scaleEffect(0.75).opacity(0.5)
            VStack(alignment: .leading, spacing: 2) {
                Text(Fmt.pretty(s.app.path)).font(rounded(11, .semibold)).foregroundColor(.white).lineLimit(1).truncationMode(.middle)
                Text("The app. \(how).").font(rounded(10)).foregroundColor(Theme.faint)
            }
            Spacer(minLength: 8)
            Text(Fmt.size(s.app.appKB)).font(rounded(11, .medium)).foregroundColor(Theme.dim)
        }
        .padding(.horizontal, 14).padding(.vertical, 5)
    }

    // MARK: A step only the user can do

    private func waiting(_ route: AppRoute) -> some View {
        var why = ""
        var command: String? = nil
        if case .finder(let reason) = route { why = reason }
        if case .terminal(let c, let reason) = route { why = reason; command = c }
        return VStack(spacing: 14) {
            Spacer()
            Image(systemName: command == nil ? "folder" : "terminal").font(.system(size: 34, weight: .light)).foregroundColor(Theme.accentA)
            Text("Step 1 of 2: your turn").font(rounded(18, .semibold)).foregroundColor(.white)
            Text(why).font(rounded(12)).foregroundColor(Theme.dim).multilineTextAlignment(.center)
            if let command = command {
                Card { Text(command).font(.system(size: 12, design: .monospaced)).foregroundColor(.white).padding(12) }
                Button("Copy command") { copyToClipboard(command) }.buttonStyle(SoftButtonStyle())
            } else {
                Text("Drag \(s.app.name) to the Trash, then come back here.").font(rounded(12)).foregroundColor(.white)
                Button("Show it in Finder") { Engine.shared.reveal(s.app.path) }.buttonStyle(SoftButtonStyle())
            }
            if s.stillThere {
                Text("\(s.app.name) is still there, so its files have not been touched.")
                    .font(rounded(11, .semibold)).foregroundColor(Theme.warn)
            }
            Button("I've done it, continue") { s.start() }.buttonStyle(PrimaryButtonStyle())
            Text("Step 2 moves the files you ticked to the Trash.").font(rounded(11)).foregroundColor(Theme.faint)
            Spacer()
        }
        .padding(.horizontal, 40)
    }

    // MARK: Result

    private func done(_ report: UninstallReport) -> some View {
        VStack(spacing: 10) {
            VStack(spacing: 6) {
                Image(systemName: report.isComplete ? "checkmark.circle.fill" : "exclamationmark.circle.fill")
                    .font(.system(size: 36)).foregroundColor(report.isComplete ? Theme.good : Theme.warn)
                Text(report.isComplete ? "\(report.appName) is uninstalled" : "\(report.appName) is removed, with something left")
                    .font(rounded(18, .semibold)).foregroundColor(.white)
                Text("\(Fmt.size(report.movedKB)) removed. Checked afterwards.").font(rounded(12)).foregroundColor(Theme.dim)
            }
            ScrollView {
                VStack(spacing: 8) {
                    if !report.manual.isEmpty {
                        section("Left for you", note: "\(report.manual.count) step\(report.manual.count == 1 ? "" : "s")") {
                            ForEach(report.manual) { step in
                                HStack(alignment: .top, spacing: 8) {
                                    VStack(alignment: .leading, spacing: 3) {
                                        Text(step.title).font(rounded(11, .medium)).foregroundColor(.white)
                                            .fixedSize(horizontal: false, vertical: true)
                                        if let c = step.command {
                                            Text(c).font(.system(size: 10, design: .monospaced)).foregroundColor(Theme.dim)
                                                .fixedSize(horizontal: false, vertical: true)
                                        }
                                    }
                                    Spacer(minLength: 8)
                                    if let c = step.command { Button("Copy") { copyToClipboard(c) }.buttonStyle(SoftButtonStyle()) }
                                }
                                .padding(.horizontal, 14).padding(.vertical, 5)
                            }
                        }
                    }
                    if !report.failed.isEmpty {
                        section("Could not be moved", note: "\(report.failed.count)") {
                            ForEach(report.failed.indices, id: \.self) { i in
                                pathLine(report.failed[i].path, report.failed[i].reason, color: Theme.bad)
                            }
                        }
                    }
                    if !report.kept.isEmpty {
                        section("Kept", note: "\(report.kept.count) item\(report.kept.count == 1 ? "" : "s")") {
                            ForEach(report.kept.indices, id: \.self) { i in
                                pathLine(report.kept[i].path, report.kept[i].reason, color: Theme.faint)
                            }
                        }
                    }
                    ForEach(report.notes, id: \.self) { note in
                        Text(note).font(rounded(11)).foregroundColor(Theme.dim).fixedSize(horizontal: false, vertical: true)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
                .padding(.horizontal, 30)
            }
            HStack(spacing: 12) {
                if let id = report.journalID {
                    Button(report.moved.contains { $0.isApp } ? "Put everything back" : "Put the files back") {
                        if let j = Executor.journals(env: RemovalEnvironment()).first(where: { $0.id == id }) {
                            m.session = nil
                            m.putBack(j)
                        }
                    }
                    .buttonStyle(SoftButtonStyle()).disabled(s.demo)
                }
                Button("Done") { close() }.buttonStyle(PrimaryButtonStyle())
            }
            .padding(.bottom, 14)
        }
    }

    private func pathLine(_ path: String, _ reason: String, color: Color) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(Fmt.pretty(path)).font(rounded(11, .medium)).foregroundColor(.white.opacity(0.9)).lineLimit(1).truncationMode(.middle)
            Text(reason).font(rounded(10)).foregroundColor(color)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 14).padding(.vertical, 4)
    }

    private func failed(_ why: String) -> some View {
        VStack(spacing: 12) {
            Spacer()
            Image(systemName: "xmark.octagon").font(.system(size: 32, weight: .light)).foregroundColor(Theme.bad)
            Text("The app was not removed").font(rounded(17, .semibold)).foregroundColor(.white)
            Text(why).font(.system(size: 11, design: .monospaced)).foregroundColor(Theme.dim).multilineTextAlignment(.center)
            Text("Its files were left alone.").font(rounded(12)).foregroundColor(Theme.dim)
            Button("Back to apps") { close() }.buttonStyle(SoftButtonStyle())
            Spacer()
        }
        .padding(.horizontal, 40)
    }
}

struct WarningCard: View {
    let warning: Warning
    private var color: Color {
        switch warning.severity {
        case .stop: return Theme.bad
        case .careful: return Theme.warn
        case .note: return Theme.accentA
        }
    }
    private var symbol: String {
        switch warning.severity {
        case .stop: return "xmark.octagon.fill"
        case .careful: return "exclamationmark.triangle.fill"
        case .note: return "info.circle.fill"
        }
    }

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: symbol).font(.system(size: 13)).foregroundColor(color)
            VStack(alignment: .leading, spacing: 2) {
                Text(warning.title).font(rounded(12, .semibold)).foregroundColor(.white)
                Text(warning.detail).font(rounded(11)).foregroundColor(Theme.dim).fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 14).padding(.vertical, 9)
        .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(color.opacity(0.10)))
        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).stroke(color.opacity(0.25), lineWidth: 1))
    }
}

struct FileLine: View {
    let item: PlanItem
    let toggle: (String) -> Void

    private var reason: String {
        if case .kept(let why) = item.placement { return why }
        return "\(item.match.kind.label). \(item.match.reason)."
    }
    private var tickable: Bool { item.placement == .remove || item.placement == .optional }

    var body: some View {
        HStack(spacing: 10) {
            if tickable {
                Button(action: { toggle(item.id) }) { Check(on: item.placement == .remove).scaleEffect(0.75) }
                    .buttonStyle(PlainButtonStyle())
            } else {
                Image(systemName: item.placement == .admin ? "lock.fill" : "checkmark.shield")
                    .font(.system(size: 12)).foregroundColor(Theme.faint).frame(width: 22, height: 22)
            }
            VStack(alignment: .leading, spacing: 2) {
                Text(Fmt.pretty(item.match.path)).font(rounded(11, .medium)).foregroundColor(.white.opacity(0.9))
                    .lineLimit(1).truncationMode(.middle)
                Text(reason).font(rounded(10)).foregroundColor(Theme.faint).lineLimit(2)
            }
            Spacer(minLength: 8)
            if let kb = item.match.kb { Text(Fmt.size(kb)).font(rounded(11, .medium)).foregroundColor(Theme.dim) }
            Button(action: { Engine.shared.reveal(item.match.path) }) { Image(systemName: "magnifyingglass") }
                .buttonStyle(PlainButtonStyle()).foregroundColor(Theme.dim).help("Show in Finder")
        }
        .padding(.horizontal, 14).padding(.vertical, 5)
    }
}

/// Past uninstalls on the History tab, with undo.
struct UninstallHistory: View {
    @ObservedObject var m = AppsModel.shared

    private static let day: DateFormatter = {
        let f = DateFormatter(); f.dateStyle = .medium; f.timeStyle = .short; return f
    }()

    var body: some View {
        VStack(spacing: 8) {
            ForEach(m.journals) { j in
                Card {
                    HStack(spacing: 12) {
                        Image(systemName: "trash.circle.fill").font(.system(size: 18)).foregroundColor(Theme.accentA)
                        VStack(alignment: .leading, spacing: 3) {
                            Text("Uninstalled \(j.appName)").font(rounded(13, .semibold)).foregroundColor(.white)
                            Text("\(UninstallHistory.day.string(from: j.date))  ·  \(j.entries.count) item\(j.entries.count == 1 ? "" : "s") moved to the Trash")
                                .font(rounded(11)).foregroundColor(Theme.dim)
                        }
                        Spacer(minLength: 8)
                        Button("Put back") { m.putBack(j) }.buttonStyle(SoftButtonStyle())
                    }
                    .padding(12)
                }
            }
        }
        .onAppear { m.loadJournals() }
    }
}
