// Permission in plain words, and a record of everything Wisp looked at or changed.

import SwiftUI
import AppKit

// MARK: - The record

/// Kept on this Mac only, one line per event, in ~/Library/Application Support/Wisp/activity.jsonl.
struct Activity: Codable, Identifiable {
    enum Kind: String, Codable { case asked, looked, closed, removed, cleaned, restored, network }
    var id = UUID()
    let date: Date
    let kind: Kind
    let text: String
    var symbol: String {
        switch kind {
        case .asked: return "hand.raised"
        case .looked: return "eye"
        case .closed: return "power"
        case .removed: return "trash"
        case .cleaned: return "sparkles"
        case .restored: return "arrow.uturn.backward"
        case .network: return "network"
        }
    }
}

final class ActivityLog: ObservableObject {
    static let shared = ActivityLog()
    @Published private(set) var items: [Activity] = []
    private let limit = 500
    static var file: URL { URL(fileURLWithPath: NSHomeDirectory() + "/Library/Application Support/Wisp/activity.jsonl") }

    private init() {
        if Engine.isDemo { items = ActivityLog.sample(); return }
        guard let text = try? String(contentsOf: ActivityLog.file, encoding: .utf8) else { return }
        items = text.split(separator: "\n").suffix(limit).compactMap { try? JSONDecoder().decode(Activity.self, from: Data($0.utf8)) }.reversed()
    }

    static func note(_ kind: Activity.Kind, _ text: String) {
        guard !Engine.isDemo, !Engine.isSnapshotRun else { return }
        let entry = Activity(date: Date(), kind: kind, text: text)
        DispatchQueue.main.async {
            shared.items.insert(entry, at: 0)
            if shared.items.count > shared.limit { shared.items.removeLast(shared.items.count - shared.limit) }
            shared.save()
        }
    }
    func clear() { items = []; save() }

    private func save() {
        let lines = items.reversed().compactMap { try? JSONEncoder().encode($0) }.map { String(decoding: $0, as: UTF8.self) }
        try? FileManager.default.createDirectory(at: ActivityLog.file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? (lines.joined(separator: "\n") + "\n").write(to: ActivityLog.file, atomically: true, encoding: .utf8)
    }

    private static func sample() -> [Activity] {
        func ago(_ m: Double, _ k: Activity.Kind, _ t: String) -> Activity { Activity(date: Date().addingTimeInterval(-m * 60), kind: k, text: t) }
        return [ago(4, .removed, "Moved Clip Converter and 6 of its files to the Trash"), ago(4, .closed, "Closed Clip Converter"),
                ago(5, .asked, "You allowed Wisp to uninstall Clip Converter"), ago(5, .looked, "Looked inside the private folder of Clip Converter"),
                ago(190, .cleaned, "Cleaned 6.10 GB: Xcode build data, Browser caches"), ago(900, .network, "Asked GitHub for the latest version of Wisp")]
    }
}

// MARK: - Asking

/// Wisp says what it is about to do and waits for a yes. With Full Disk Access given, macOS has
/// already been told that Wisp may, so it stops asking unless the user wants it to.
final class Consent: ObservableObject {
    static let shared = Consent()

    struct Step: Identifiable { let symbol: String; let text: String; var id: String { text } }
    struct Request: Identifiable {
        let id = UUID()
        let title: String
        let steps: [Step]
        let button: String
        var always = false
        var note: String?           // what will not happen, and why
        let go: () -> Void
    }
    @Published var request: Request?

    /// nil: decided by Full Disk Access.
    @Published var choice: Bool? = UserDefaults.standard.object(forKey: "askEveryTime") as? Bool {
        didSet { if !Engine.isDemo { UserDefaults.standard.set(choice, forKey: "askEveryTime") } }
    }
    var asks: Bool { choice ?? !Access.hasFullDisk }

    /// Runs `go` at once, or after the user has agreed.
    /// - Parameter always: for things that are only ever done after a question, such as removing a file of the user's own.
    func ask(_ title: String, _ steps: [Step], button: String, always: Bool = false, note: String? = nil, go: @escaping () -> Void) {
        guard asks || always else { go(); return }
        withAnimation(.easeOut(duration: 0.18)) { request = Request(title: title, steps: steps, button: button, always: always, note: note, go: go) }
    }
    /// Shown instead of trying something macOS will refuse.
    @Published var needsAccess: String?
    func showAccess(for what: String) { withAnimation(.easeOut(duration: 0.18)) { needsAccess = what } }

    func answer(_ yes: Bool, remember: Bool) {
        guard let r = request else { return }
        withAnimation(.easeOut(duration: 0.15)) { request = nil }
        ActivityLog.note(.asked, yes ? "You allowed this: \(r.title)" : "You said no: \(r.title)")
        guard yes else { return }
        if remember { choice = false }
        r.go()
    }
}

struct ConsentSheet: View {
    let request: Consent.Request
    @State private var remember = false

    var body: some View {
        ZStack {
            Color.black.opacity(0.55).onTapGesture { Consent.shared.answer(false, remember: false) }
            VStack(alignment: .leading, spacing: 0) {
                HStack(spacing: 10) {
                    Image(systemName: "hand.raised.fill").font(.system(size: 17)).foregroundColor(Theme.accentA)
                    Text(request.title).font(ui(19, .semibold)).foregroundColor(.white).fixedSize(horizontal: false, vertical: true)
                }
                Text(request.always ? "Wisp asks before it touches your own files:" : "Wisp asks before it does any of this:").font(ui(13)).foregroundColor(Theme.dim).padding(.top, 8)
                VStack(alignment: .leading, spacing: 11) {
                    ForEach(request.steps) { Remark(symbol: $0.symbol, text: $0.text, color: Theme.accentA) }
                }.padding(.top, 14)
                if let note = request.note {
                    HStack(alignment: .top, spacing: 8) {
                        Image(systemName: "lock.fill").font(.system(size: 12)).foregroundColor(Theme.warn).frame(width: 18).padding(.top, 2)
                        VStack(alignment: .leading, spacing: 5) {
                            Text(note).font(ui(13)).foregroundColor(.white.opacity(0.9)).fixedSize(horizontal: false, vertical: true)
                            Button("Turn on Full Disk Access") { Consent.shared.answer(false, remember: false); Consent.shared.showAccess(for: request.title) }.buttonStyle(LinkButtonStyle())
                        }
                    }
                    .padding(12).frame(maxWidth: .infinity, alignment: .leading)
                    .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Theme.warn.opacity(0.10))).padding(.top, 16)
                } else if !request.always && !Access.hasFullDisk {
                    HStack(alignment: .top, spacing: 6) {
                        Text("Give Wisp Full Disk Access and it stops asking.").font(ui(12)).foregroundColor(Theme.dim)
                        Button("Turn it on") { Access.openSettings() }.buttonStyle(LinkButtonStyle())
                    }.padding(.top, 18)
                }
                if !request.always {
                    Button(action: { remember.toggle() }) {
                        HStack(spacing: 8) { Check(on: remember, size: 17); Text("Do not ask me again").font(ui(13)).foregroundColor(.white.opacity(0.85)) }
                    }.buttonStyle(PlainButtonStyle()).padding(.top, 14)
                }
                HStack {
                    Button("Cancel") { Consent.shared.answer(false, remember: false) }.buttonStyle(SoftButtonStyle())
                    Spacer()
                    Button(request.button) { Consent.shared.answer(true, remember: remember) }.buttonStyle(PrimaryButtonStyle())
                }.padding(.top, 20)
            }
            .padding(24).frame(width: 470)
            .background(RoundedRectangle(cornerRadius: 16, style: .continuous).fill(Color(red: 0.10, green: 0.12, blue: 0.19)))
            .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).stroke(Theme.stroke, lineWidth: 1))
            .shadow(color: .black.opacity(0.5), radius: 30, y: 10)
        }
    }
}

/// How to give Full Disk Access, shown when it is the only thing that helps.
struct AccessSheet: View {
    let what: String
    private func close() { withAnimation { Consent.shared.needsAccess = nil } }

    var body: some View {
        ZStack {
            Color.black.opacity(0.55).onTapGesture { close() }
            VStack(alignment: .leading, spacing: 0) {
                HStack(spacing: 10) {
                    Image(systemName: "lock.fill").font(.system(size: 17)).foregroundColor(Theme.accentA)
                    Text("Wisp needs Full Disk Access").font(ui(19, .semibold)).foregroundColor(.white)
                }
                Text("\(what): macOS keeps private app folders closed to every other app. A password does not change that, only this switch does.")
                    .font(ui(13)).foregroundColor(Theme.dim).fixedSize(horizontal: false, vertical: true).padding(.top, 8)
                VStack(alignment: .leading, spacing: 13) {
                    step(1, "Press Open Settings below.")
                    step(2, "Turn on Wisp in the list. If it is not there, drag the icon into the list.")
                    step(3, "Let macOS reopen Wisp, then press Remove or Try again.")
                }.padding(.top, 16)
                HStack(spacing: 14) {
                    Image(nsImage: NSWorkspace.shared.icon(forFile: Bundle.main.bundlePath)).resizable().frame(width: 46, height: 46)
                        .onDrag { NSItemProvider(object: Bundle.main.bundleURL as NSURL) }
                    Text("Already on? Then it belongs to another version of Wisp. Select it, press the minus button, and drag this icon in.")
                        .font(ui(12)).foregroundColor(Theme.dim).fixedSize(horizontal: false, vertical: true)
                }
                .padding(12).frame(maxWidth: .infinity, alignment: .leading)
                .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Color.white.opacity(0.06))).padding(.top, 18)
                Text("Wisp uses it to see and move files you ask it to remove. You can turn it off again at any time.")
                    .font(ui(12)).foregroundColor(Theme.dim).fixedSize(horizontal: false, vertical: true).padding(.top, 14)
                HStack {
                    Button("Not now") { close() }.buttonStyle(SoftButtonStyle())
                    Spacer()
                    Button("Open Settings") { Access.openSettings() }.buttonStyle(PrimaryButtonStyle())
                }.padding(.top, 20)
            }
            .padding(24).frame(width: 470)
            .background(RoundedRectangle(cornerRadius: 16, style: .continuous).fill(Color(red: 0.10, green: 0.12, blue: 0.19)))
            .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).stroke(Theme.stroke, lineWidth: 1))
            .shadow(color: .black.opacity(0.5), radius: 30, y: 10)
        }
    }
    private func step(_ n: Int, _ text: String) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Text("\(n)").font(ui(12, .semibold)).foregroundColor(.white).frame(width: 21, height: 21).background(Circle().fill(Theme.accentB.opacity(0.6)))
            Text(text).font(ui(14)).foregroundColor(.white.opacity(0.92)).fixedSize(horizontal: false, vertical: true).padding(.top, 1)
        }
    }
}

// MARK: - The Privacy page in Preferences

struct PrivacyPane: View {
    @ObservedObject var consent = Consent.shared
    @ObservedObject var log = ActivityLog.shared
    @ObservedObject var updates = UpdateModel.shared
    private static let time: RelativeDateTimeFormatter = { let f = RelativeDateTimeFormatter(); f.unitsStyle = .short; return f }()

    var body: some View {
        Card {
            HStack(alignment: .top, spacing: 14) {
                Image(systemName: "lock.shield.fill").font(.system(size: 26)).foregroundColor(Theme.good)
                VStack(alignment: .leading, spacing: 4) {
                    Text("What Wisp sees stays on this Mac").font(ui(15, .semibold)).foregroundColor(.white)
                    Text("No account, no tracking, no ads. Wisp uses the internet for one thing: its own updates\(updates.automatic == true || Engine.isDemo ? "." : ", and checking for them is off.")")
                        .font(ui(13)).foregroundColor(Theme.dim).fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 0)
            }.padding(16)
        }
        PreferenceGroup("Your choice") {
            PreferenceRow("Ask me every time", "Before Wisp uninstalls something or looks inside a private folder.") {
                Toggle("", isOn: Binding(get: { consent.asks }, set: { consent.choice = $0 })).toggleStyle(SwitchToggleStyle(tint: Theme.accentB)).labelsHidden()
            }
            PreferenceLine()
            PreferenceRow("Full Disk Access", Access.hasFullDisk ? "On. macOS lets Wisp see the Trash and private app folders."
                : "Off. Private app folders stay behind when you uninstall, because macOS does not let Wisp move them.") {
                if Access.hasFullDisk { Image(systemName: "checkmark.circle.fill").foregroundColor(Theme.good) }
                else { Button("Turn on") { Consent.shared.showAccess(for: "Private app folders") }.buttonStyle(SoftButtonStyle()) }
            }
            PreferenceLine()
            PreferenceRow("Finder", "For protected apps. Finder asks for your password itself; Wisp never sees it.") {
                Button("Open Settings") { Access.openAutomation() }.buttonStyle(SoftButtonStyle())
            }
        }
        PreferenceGroup("What Wisp did") {
            if log.items.isEmpty {
                Text("Nothing yet. Everything Wisp looks at or changes will be listed here.").font(ui(13)).foregroundColor(Theme.dim).padding(14)
            }
            ForEach(Array(log.items.prefix(60))) { item in
                HStack(alignment: .firstTextBaseline, spacing: 10) {
                    Image(systemName: item.symbol).font(.system(size: 12)).foregroundColor(Theme.accentA).frame(width: 18)
                    Text(item.text).font(ui(13)).foregroundColor(.white.opacity(0.85)).fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 10)
                    Text(PrivacyPane.time.localizedString(for: item.date, relativeTo: Date())).font(ui(12)).foregroundColor(Theme.faint)
                }.padding(.horizontal, 14).padding(.vertical, 6)
            }
            if !log.items.isEmpty {
                PreferenceLine()
                HStack {
                    Button("Show the file") { Engine.shared.reveal(ActivityLog.file.path) }.buttonStyle(LinkButtonStyle())
                    Spacer()
                    Button("Clear") { log.clear() }.buttonStyle(LinkButtonStyle())
                }.padding(.horizontal, 14).padding(.vertical, 10)
            }
        }
    }
}
