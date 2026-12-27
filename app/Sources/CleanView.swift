// The Clean page: one number, one button. Details are a click away for those who want them.

import SwiftUI
import AppKit

/// Categories gathered under names that need no technical knowledge.
enum JunkGroup: String, CaseIterable, Identifiable {
    case apps, system, developer, trash
    var id: String { rawValue }

    static func of(_ category: String) -> JunkGroup {
        switch category {
        case "browsers", "appcaches", "electron": return .apps
        case "logs", "syslogs": return .system
        case "trash": return .trash
        default: return .developer
        }
    }
    var title: String {
        switch self {
        case .apps: return "App junk"
        case .system: return "Old logs"
        case .developer: return "Developer junk"
        case .trash: return "Trash"
        }
    }
    var text: String {
        switch self {
        case .apps: return "Temporary files from your browsers and apps. They come back by themselves when needed. Sign-ins, history and settings stay."
        case .system: return "Records that apps wrote more than a few days ago. Recent ones stay in case you need them."
        case .developer: return "Downloads and build files from programming tools. Your code is never touched. Anything not ticked costs time to download again."
        case .trash: return "Everything in the Trash. This is the only thing here that cannot be brought back."
        }
    }
    var symbol: String {
        switch self {
        case .apps: return "square.stack.3d.up"
        case .system: return "doc.text"
        case .developer: return "hammer"
        case .trash: return "trash"
        }
    }
}

struct CleanView: View {
    @ObservedObject var e: Engine
    @State private var open: JunkGroup? = {
        (ProcessInfo.processInfo.environment["WISP_GROUP"]).flatMap(JunkGroup.init(rawValue:))     // screenshot hook
    }()

    var body: some View {
        ZStack {
            if let group = open, e.phase == .ready {
                GroupDetail(e: e, group: group, back: { open = nil }, clean: start)
            } else {
                overview
            }
            if e.askingToQuit { QuitSheet(e: e) }
        }
        .onChange(of: e.phase) { p in if p != .ready { open = nil } }
    }

    private var overview: some View {
        GeometryReader { g in
            ScrollView {
                Page {
                    VStack(spacing: 0) {
                        Spacer(minLength: 24)
                        Ring(phase: e.phase, progress: e.progress).frame(width: 210, height: 210).overlay(center)
                        Text(title).font(ui(26, .semibold)).foregroundColor(.white).padding(.top, 22)
                        Text(subtitle).font(ui(14)).foregroundColor(Theme.dim).multilineTextAlignment(.center)
                            .fixedSize(horizontal: false, vertical: true).frame(maxWidth: 460, minHeight: 38, alignment: .top).padding(.top, 6)
                        actions.padding(.top, 14)
                        below.padding(.top, 30)
                        Spacer(minLength: 24)
                    }
                    .frame(minHeight: g.size.height)
                }
            }
        }
    }

    @ViewBuilder private var center: some View {
        switch e.phase {
        case .scanning: Image(systemName: "sparkles").font(.system(size: 46, weight: .light)).foregroundColor(.white.opacity(0.85))
        case .ready:
            if e.categories.isEmpty { Image(systemName: "checkmark").font(.system(size: 52, weight: .semibold)).foregroundColor(Theme.good) }
            else { sized(e.selectedKB) }
        case .cleaning: Text("\(Int(e.progress * 100))%").font(figure(44)).foregroundColor(.white)
        case .done: sized(e.freedKB)
        case .failed: Image(systemName: "exclamationmark.triangle").font(.system(size: 46, weight: .light)).foregroundColor(Theme.warn)
        }
    }

    /// "8.25" over "GB", so the number can be large.
    private func sized(_ kb: Double) -> some View {
        let parts = Fmt.size(kb).components(separatedBy: " ")
        return VStack(spacing: -2) {
            Text(parts.first ?? "").font(figure(50)).foregroundColor(.white)
            Text(parts.count > 1 ? parts[1] : "").font(ui(17, .semibold)).foregroundColor(Theme.dim)
        }
    }

    private var title: String {
        switch e.phase {
        case .scanning: return "Looking for junk"
        case .ready: return e.categories.isEmpty ? "Your Mac is clean" : "Ready to clean"
        case .cleaning: return "Cleaning"
        case .done: return "Done. That space is yours again."
        case .failed: return "That did not work"
        }
    }
    private var subtitle: String {
        switch e.phase {
        case .scanning:
            let found = e.totalKB + e.held.reduce(0) { $0 + $1.kb }
            return found > 1024 ? "\(e.status)\n\(Fmt.size(found)) found so far" : e.status
        case .cleaning: return e.status
        case .ready:
            return e.categories.isEmpty ? "There is nothing left that is safe to remove."
                : "Only files your Mac makes again when it needs them. Your documents, photos, passwords and settings are never touched."
        case .done: return "\(Fmt.gb(e.disk.free)) is free on your Mac now."
        case .failed: return e.errorText
        }
    }

    @ViewBuilder private var actions: some View {
        switch e.phase {
        case .ready:
            if e.categories.isEmpty { Button("Scan again") { e.scan() }.buttonStyle(SoftButtonStyle()) }
            else {
                Button(action: start) { Text("Clean").frame(minWidth: 150) }
                    .buttonStyle(PrimaryButtonStyle()).disabled(e.selectedCount == 0)
            }
        case .done, .failed:
            HStack(spacing: 10) {
                Button("Scan again") { e.scan() }.buttonStyle(SoftButtonStyle())
                if e.phase == .failed { Button("Open the log") { e.openLogs() }.buttonStyle(SoftButtonStyle()) }
            }
        default: Color.clear.frame(height: 44)
        }
    }

    @ViewBuilder private var below: some View {
        switch e.phase {
        case .ready where !e.categories.isEmpty:
            VStack(spacing: 14) {
                HStack(alignment: .top, spacing: 12) {
                    ForEach(JunkGroup.allCases.filter { g in e.categories.contains { JunkGroup.of($0.id) == g } }) { g in
                        GroupTile(e: e, group: g) { open = g }
                    }
                }
                if !e.openApps.isEmpty && e.heldGainKB > 20_480 { openAppsLine }
                if !Access.hasFullDisk { AccessCard(why: "to see your whole Trash and clean up after every app") }
            }
        case .done: DoneSummary(e: e)
        default: EmptyView()
        }
    }

    private var openAppsLine: some View {
        Card {
            HStack(spacing: 12) {
                HStack(spacing: -8) { ForEach(e.openApps.prefix(4)) { AppIcon(path: $0.path, size: 28) } }
                Text("\(e.openApps.count == 1 ? e.openApps[0].name + " is open and holds" : "\(e.openApps.count) open apps hold") \(Fmt.size(e.heldGainKB)) more. Wisp will offer to close \(e.openApps.count == 1 ? "it" : "them") first.")
                    .font(ui(13)).foregroundColor(.white.opacity(0.85)).fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
            }.padding(14)
        }
    }

    private func start() {
        let costly = e.categories.filter { $0.selected && $0.risk.needsConfirm }
        if !costly.isEmpty {
            let onlyTrash = costly.count == 1 && costly[0].id == "trash"
            let alert = NSAlert()
            alert.messageText = onlyTrash ? "Empty the Trash too?" : "You added things that are not replaced automatically"
            alert.informativeText = onlyTrash ? "What is in the Trash cannot be brought back."
                : costly.map { "• \($0.title)" }.joined(separator: "\n") + "\n\nThey take time to download again, or cannot be brought back."
            alert.addButton(withTitle: "Clean")
            alert.addButton(withTitle: "Cancel")
            guard alert.runModal() == .alertFirstButtonReturn else { return }
        }
        e.cleanPressed()
    }
}

struct Ring: View {
    let phase: Engine.Phase
    let progress: Double
    @State private var spin = false

    private var colors: [Color] {
        switch phase {
        case .done: return [Theme.good, Color(red: 0.10, green: 0.75, blue: 0.75)]
        case .failed: return [Theme.warn, Theme.bad]
        default: return [Theme.accentA, Theme.accentB]
        }
    }
    var body: some View {
        let gradient = AngularGradient(gradient: Gradient(colors: colors + [colors[0]]), center: .center)
        ZStack {
            Circle().stroke(Color.white.opacity(0.08), lineWidth: 12)
            if phase == .scanning {
                Circle().trim(from: 0, to: 0.28).stroke(gradient, style: StrokeStyle(lineWidth: 12, lineCap: .round))
                    .rotationEffect(.degrees(spin ? 360 : 0))
            } else {
                Circle().trim(from: 0, to: CGFloat(phase == .cleaning ? max(progress, 0.03) : 1))
                    .stroke(gradient, style: StrokeStyle(lineWidth: 12, lineCap: .round)).rotationEffect(.degrees(-90))
            }
        }
        .padding(6)
        .onAppear { withAnimation(Animation.linear(duration: 1.3).repeatForever(autoreverses: false)) { spin = true } }
    }
}

private struct GroupTile: View {
    @ObservedObject var e: Engine
    let group: JunkGroup
    let openIt: () -> Void

    private var cats: [Category] { e.categories.filter { JunkGroup.of($0.id) == group } }
    private var on: Bool { cats.contains { $0.selected } }
    private var kb: Double { cats.filter { $0.selected || !on }.reduce(0) { $0 + max($1.kb, 0) } }

    var body: some View {
        Card {
            VStack(alignment: .leading, spacing: 0) {
                HStack {
                    Image(systemName: group.symbol).font(.system(size: 17, weight: .medium)).foregroundColor(on ? Theme.accentA : Theme.faint)
                    Spacer()
                    Button(action: { e.setGroup(group, on: !on) }) { Check(on: on) }.buttonStyle(PlainButtonStyle())
                        .help(on ? "Leave this out" : "Include this")
                }.frame(height: 22)
                Text(kb > 0 ? Fmt.size(kb) : group == .trash ? "Not empty" : "A little").font(figure(20)).foregroundColor(on ? .white : Theme.dim).padding(.top, 14)
                Text(group.title).font(ui(13)).foregroundColor(Theme.dim).padding(.top, 1)
                Button("Review") { openIt() }.buttonStyle(LinkButtonStyle()).padding(.top, 10)
            }
            .padding(14).frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

private struct GroupDetail: View {
    @ObservedObject var e: Engine
    let group: JunkGroup
    let back: () -> Void
    let clean: () -> Void

    var body: some View {
        VStack(spacing: 0) {
            Page {
                VStack(alignment: .leading, spacing: 0) {
                    Button(action: back) {
                        HStack(spacing: 5) { Image(systemName: "chevron.left").font(.system(size: 11, weight: .bold)); Text("Back") }
                    }.buttonStyle(LinkButtonStyle()).padding(.top, 34)
                    Text(group.title).font(ui(26, .semibold)).foregroundColor(.white).padding(.top, 12)
                    Text(group.text).font(ui(13)).foregroundColor(Theme.dim).fixedSize(horizontal: false, vertical: true).padding(.top, 5).padding(.bottom, 16)
                }.frame(maxWidth: .infinity, alignment: .leading)
            }
            ScrollView {
                Page { LazyVStack(spacing: 10) { ForEach(e.categories.filter { JunkGroup.of($0.id) == group }) { CategoryRow(e: e, cat: $0) } } }
                    .padding(.bottom, 16)
            }
            Rectangle().fill(Theme.stroke).frame(height: 1)
            Page {
                HStack {
                    Text("\(Fmt.size(e.selectedKB)) selected in all").font(ui(14, .medium)).foregroundColor(.white.opacity(0.85))
                    Spacer()
                    Button("Clean") { clean() }.buttonStyle(PrimaryButtonStyle()).disabled(e.selectedCount == 0)
                }.padding(.vertical, 14)
            }
        }
    }
}

struct CategoryRow: View {
    @ObservedObject var e: Engine
    let cat: Category
    @State private var expanded = ProcessInfo.processInfo.environment["WISP_EXPAND"] != nil

    var body: some View {
        Card {
            VStack(spacing: 0) {
                HStack(alignment: .top, spacing: 12) {
                    Button(action: { e.toggle(cat.id) }) { Check(on: cat.selected) }.buttonStyle(PlainButtonStyle())
                    VStack(alignment: .leading, spacing: 3) {
                        HStack(spacing: 8) {
                            Text(cat.title).font(ui(14, .semibold)).foregroundColor(.white)
                            if cat.risk.needsConfirm || cat.risk == .redownload { Badge(text: cat.risk.label, color: cat.risk.color) }
                        }
                        Text(cat.desc).font(ui(12)).foregroundColor(Theme.dim).fixedSize(horizontal: false, vertical: true)
                        if !cat.items.isEmpty {
                            Button(expanded ? "Hide" : "Show \(cat.items.count) item\(cat.items.count == 1 ? "" : "s")") {
                                withAnimation(.easeInOut(duration: 0.18)) { expanded.toggle() }
                            }.buttonStyle(LinkButtonStyle()).padding(.top, 4)
                        }
                    }
                    Spacer(minLength: 12)
                    Text(Fmt.size(cat.kb)).font(ui(14, .semibold)).foregroundColor(.white.opacity(0.9))
                }
                .padding(14)
                if expanded && !cat.items.isEmpty {
                    Rectangle().fill(Theme.stroke).frame(height: 1)
                    VStack(spacing: 0) {
                        ForEach(Array(cat.items.sorted { $0.kb > $1.kb }.prefix(40))) { ItemRow(e: e, cat: cat, item: $0) }
                        if cat.items.count > 40 {
                            Text("and \(cat.items.count - 40) smaller items").font(ui(12)).foregroundColor(Theme.faint).padding(10)
                        }
                    }.padding(.vertical, 6)
                }
            }
        }
    }
}

struct ItemRow: View {
    @ObservedObject var e: Engine
    let cat: Category
    let item: CleanItem

    var body: some View {
        HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 1) {
                Text((item.path as NSString).lastPathComponent).font(ui(13)).foregroundColor(.white.opacity(0.9)).lineLimit(1)
                Text(Fmt.pretty((item.path as NSString).deletingLastPathComponent)).font(ui(12)).foregroundColor(Theme.faint)
                    .lineLimit(1).truncationMode(.middle)
            }
            Spacer(minLength: 8)
            if item.kb > 0 { Text(Fmt.size(item.kb)).font(ui(12, .medium)).foregroundColor(Theme.dim) }
            if Engine.isDemo || FileManager.default.fileExists(atPath: item.path) {
                Button(action: { e.reveal(item.path) }) { Image(systemName: "magnifyingglass") }
                    .buttonStyle(PlainButtonStyle()).foregroundColor(Theme.dim).help("Show in Finder")
                Button(action: { e.keep(path: item.path, in: cat.id) }) { Image(systemName: "shield") }
                    .buttonStyle(PlainButtonStyle()).foregroundColor(Theme.accentA).help("Never clean this")
            }
        }
        .padding(.leading, 46).padding(.trailing, 14).padding(.vertical, 6)
    }
}

private struct DoneSummary: View {
    @ObservedObject var e: Engine
    private var trash: Category? { e.categories.first { $0.id == "trash" && $0.state == .idle && !$0.selected } }

    var body: some View {
        VStack(spacing: 12) {
            ForEach(e.notices, id: \.self) { notice in
                Card {
                    VStack(alignment: .leading, spacing: 10) {
                        Remark(symbol: "exclamationmark.triangle.fill", text: notice, color: Theme.warn)
                        if notice.contains("Automation") {
                            Button("Open the setting") {
                                if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Automation") { NSWorkspace.shared.open(url) }
                            }.buttonStyle(SoftButtonStyle())
                        }
                    }.padding(14)
                }
            }
            let cleaned = e.categories.filter { if case .done(let kb) = $0.state { return kb >= 1024 }; return false }
            if !cleaned.isEmpty {
                Card {
                    VStack(spacing: 0) {
                        ForEach(cleaned) { c in
                            HStack {
                                Image(systemName: "checkmark").font(.system(size: 11, weight: .bold)).foregroundColor(Theme.good).frame(width: 18)
                                Text(c.title).font(ui(13)).foregroundColor(.white.opacity(0.9))
                                Spacer()
                                if case .done(let kb) = c.state { Text(Fmt.size(kb)).font(ui(13, .medium)).foregroundColor(Theme.dim) }
                            }.padding(.horizontal, 14).padding(.vertical, 8)
                        }
                    }.padding(.vertical, 4)
                }
            }
            if let t = trash {
                Card {
                    HStack(spacing: 12) {
                        Image(systemName: "trash").font(.system(size: 16)).foregroundColor(Theme.accentA)
                        Text(t.kb > 0 ? "The Trash still holds \(Fmt.size(t.kb))." : "The Trash is not empty.").font(ui(13)).foregroundColor(.white.opacity(0.9))
                        Spacer()
                        Button("Empty the Trash") { ask() }.buttonStyle(SoftButtonStyle())
                    }.padding(14)
                }
            }
        }
        .frame(maxWidth: 480)
    }

    private func ask() {
        let alert = NSAlert()
        alert.messageText = "Empty the Trash?"
        alert.informativeText = "What is in it cannot be brought back, including apps you uninstalled."
        alert.addButton(withTitle: "Empty the Trash")
        alert.addButton(withTitle: "Cancel")
        if alert.runModal() == .alertFirstButtonReturn { e.emptyTrash() }
    }
}

/// "Close these apps?" Shown when Clean is pressed and open apps are holding a lot.
private struct QuitSheet: View {
    @ObservedObject var e: Engine
    @State private var reopen = true

    var body: some View {
        ZStack {
            Color.black.opacity(0.5).onTapGesture { e.askingToQuit = false }
            VStack(alignment: .leading, spacing: 0) {
                Text("Close these apps for a deeper clean?").font(ui(19, .semibold)).foregroundColor(.white)
                Text("They are using files that Wisp could clean. Each app can ask you to save your work first.")
                    .font(ui(13)).foregroundColor(Theme.dim).fixedSize(horizontal: false, vertical: true).padding(.top, 6)
                ScrollView {
                    VStack(spacing: 0) {
                        ForEach(e.openApps) { app in
                            Button(action: { e.toggleOpenApp(app.path) }) {
                                HStack(spacing: 12) {
                                    Check(on: app.ticked)
                                    AppIcon(path: app.path, size: 32)
                                    VStack(alignment: .leading, spacing: 1) {
                                        Text(app.name).font(ui(14, .medium)).foregroundColor(.white)
                                        if let note = app.note { Text(note).font(ui(12)).foregroundColor(Theme.warn) }
                                    }
                                    Spacer()
                                    Text(Fmt.size(app.kb)).font(ui(13, .medium)).foregroundColor(Theme.dim)
                                }.padding(.vertical, 8).contentShape(Rectangle())
                            }.buttonStyle(PlainButtonStyle())
                        }
                    }
                }
                .frame(height: min(CGFloat(e.openApps.count) * 50, 250)).padding(.top, 14)
                Button(action: { reopen.toggle() }) {
                    HStack(spacing: 8) { Check(on: reopen, size: 17); Text("Open them again when done").font(ui(13)).foregroundColor(.white.opacity(0.85)) }
                }.buttonStyle(PlainButtonStyle()).padding(.top, 12)
                HStack(spacing: 10) {
                    Button("Clean without closing") { e.clean() }.buttonStyle(SoftButtonStyle())
                    Spacer()
                    Button(e.heldGainKB > 0 ? "Close and clean \(Fmt.size(e.selectedKB + e.heldGainKB))" : "Clean") { e.quitAndClean(reopen: reopen) }
                        .buttonStyle(PrimaryButtonStyle())
                }.padding(.top, 20)
            }
            .padding(24).frame(width: 480)
            .background(RoundedRectangle(cornerRadius: 16, style: .continuous).fill(Color(red: 0.10, green: 0.12, blue: 0.19)))
            .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).stroke(Theme.stroke, lineWidth: 1))
            .shadow(color: .black.opacity(0.5), radius: 30, y: 10)
        }
    }
}

/// Asks for Full Disk Access once, in plain words, and disappears when it is given or dismissed.
struct AccessCard: View {
    let why: String
    @State private var hidden = UserDefaults.standard.bool(forKey: "hideAccessCard")

    var body: some View {
        if !hidden {
            Card {
                HStack(alignment: .center, spacing: 12) {
                    Image(systemName: "lock.open").font(.system(size: 17)).foregroundColor(Theme.accentA).frame(width: 24)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Give Wisp full access").font(ui(13, .semibold)).foregroundColor(.white)
                        Text("Needed \(why). Turn on Wisp under Full Disk Access, then reopen it.")
                            .font(ui(12)).foregroundColor(Theme.dim).fixedSize(horizontal: false, vertical: true)
                    }
                    Spacer(minLength: 8)
                    Button("Not now") { UserDefaults.standard.set(true, forKey: "hideAccessCard"); hidden = true }.buttonStyle(LinkButtonStyle())
                    Button("Open Settings") { Access.openSettings() }.buttonStyle(SoftButtonStyle())
                }.padding(14)
            }
        }
    }
}
