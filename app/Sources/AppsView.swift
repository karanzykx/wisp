// The Apps page: pick an app on the left, press Uninstall on the right.

import SwiftUI
import AppKit

struct AppsView: View {
    @ObservedObject var m = AppsModel.shared

    var body: some View {
        HStack(spacing: 0) {
            list.frame(width: 372)
            Rectangle().fill(Theme.stroke).frame(width: 1)
            detail.frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .onAppear { m.load() }
    }

    // MARK: List

    private var list: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text("Apps").font(ui(26, .semibold)).foregroundColor(.white)
                Spacer()
                Button(action: { m.load(force: true) }) { Image(systemName: "arrow.clockwise").font(.system(size: 13, weight: .semibold)) }
                    .buttonStyle(PlainButtonStyle()).foregroundColor(Theme.dim).disabled(m.scanning || m.isWorking).help("Look again")
            }.padding(.top, 34)

            Choice(options: AppFilter.allCases.map { ($0, title($0)) }, selection: Binding(get: { m.filter }, set: { m.filter = $0; m.checked = []; m.leave() }))
                .padding(.top, 14)

            if m.filter != .leftovers {
                HStack(spacing: 8) {
                    HStack(spacing: 7) {
                        Image(systemName: "magnifyingglass").font(.system(size: 12)).foregroundColor(Theme.faint)
                        TextField("Search", text: $m.query).textFieldStyle(PlainTextFieldStyle()).font(ui(13))
                    }
                    .padding(.horizontal, 10).padding(.vertical, 7)
                    .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Color.white.opacity(0.07)))
                    Menu { ForEach(AppSort.allCases, id: \.self) { s in Button(s.rawValue) { m.sort = s } } } label: {
                        Image(systemName: "arrow.up.arrow.down")
                    }
                    .menuStyle(BorderlessButtonMenuStyle()).frame(width: 42).help(m.sort.rawValue)
                }.padding(.top, 10)
            }

            if m.scanning && m.apps.isEmpty {
                VStack(spacing: 12) {
                    Spacer(); Spinner(size: 22)
                    Text("Looking at your apps… \(Int(m.progress * 100))%").font(ui(13)).foregroundColor(Theme.dim); Spacer()
                }.frame(maxWidth: .infinity)
            } else {
                ScrollView {
                    LazyVStack(spacing: 2) {
                        if m.filter == .leftovers {
                            ForEach(m.unlisted) { LeftCard(m: m, journal: $0).padding(.bottom, 8) }
                            ForEach(m.leftovers) { LeftoverRow(m: m, item: $0) }
                        }
                        else { ForEach(m.visible) { AppRow(m: m, app: $0) } }
                    }.padding(.vertical, 10)
                    if m.filter == .leftovers ? m.leftovers.isEmpty && m.unlisted.isEmpty : m.visible.isEmpty {
                        Text(m.filter == .leftovers ? "Nothing left behind by old apps." : m.filter == .idle ? "You use everything you have." : "No app with that name.")
                            .font(ui(13)).foregroundColor(Theme.dim).padding(.top, 40)
                    }
                }
            }
        }
        .padding(.leading, 20).padding(.trailing, 12)
    }

    private func title(_ f: AppFilter) -> String {
        switch f {
        case .all: return "All" + (m.apps.isEmpty ? "" : " \(m.apps.count)")
        case .idle: return f.rawValue + (m.idleApps.isEmpty ? "" : " \(m.idleApps.count)")
        case .leftovers:
            let n = m.leftovers.count + m.unlisted.count
            return f.rawValue + (n == 0 ? "" : " \(n)")
        }
    }

    // MARK: Right side

    @ViewBuilder private var detail: some View {
        switch m.stage {
        case .working(let text):
            VStack(spacing: 14) { Spinner(size: 30); Text(text).font(ui(15, .medium)).foregroundColor(.white) }
        case .done(let outcomes): DonePane(m: m, outcomes: outcomes)
        case .idle:
            if m.filter == .leftovers { LeftoversPane(m: m) }
            else if !m.checked.isEmpty { ManyPane(m: m) }
            else if let app = m.current, let plan = m.plan { AppPane(m: m, app: app, plan: plan) }
            else { EmptyPane(m: m) }
        }
    }
}

// MARK: - Rows

private struct AppRow: View {
    @ObservedObject var m: AppsModel
    let app: AppRecord
    @State private var hover = false

    private static let relative: RelativeDateTimeFormatter = { let f = RelativeDateTimeFormatter(); f.unitsStyle = .full; return f }()
    static func used(_ app: AppRecord, open: Bool) -> String {
        if open { return "Open now" }
        switch app.lastUsed {
        case .running: return "Used today"
        case .used(let d), .activity(let d):
            return Date().timeIntervalSince(d) < 86_400 ? "Used today" : "Used " + relative.localizedString(for: d, relativeTo: Date())
        case .unknown: return "Last use unknown"
        }
    }

    var body: some View {
        let on = m.checked.contains(app.id), chosen = m.checked.isEmpty && m.selected == app.id
        HStack(spacing: 10) {
            Button(action: { m.toggleChecked(app) }) { Check(on: on, size: 17) }.buttonStyle(PlainButtonStyle())
                .opacity(on || hover || !m.checked.isEmpty ? 1 : 0.35).help("Tick several apps to remove them together")
            Button(action: { if m.checked.isEmpty { m.select(app) } else { m.toggleChecked(app) } }) {
                HStack(spacing: 11) {
                    AppIcon(path: app.path, size: 34)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(app.name).font(ui(14, .medium)).foregroundColor(.white).lineLimit(1)
                        Text(AppRow.used(app, open: m.isOpen(app))).font(ui(12)).foregroundColor(app.isIdle() ? Theme.warn : Theme.faint).lineLimit(1)
                    }
                    Spacer(minLength: 6)
                    Text(Fmt.size(app.totalKB)).font(ui(13)).foregroundColor(Theme.dim)
                }.contentShape(Rectangle())
            }.buttonStyle(PlainButtonStyle())
        }
        .padding(.horizontal, 10).padding(.vertical, 7)
        .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(Color.white.opacity(chosen || on ? 0.12 : hover ? 0.05 : 0)))
        .onHover { hover = $0 }
    }
}

private struct LeftoverRow: View {
    @ObservedObject var m: AppsModel
    let item: Leftover
    var body: some View {
        let on = m.checkedLeftovers.contains(item.id)
        Button(action: { if on { m.checkedLeftovers.remove(item.id) } else { m.checkedLeftovers.insert(item.id) } }) {
            HStack(spacing: 11) {
                Check(on: on, size: 17)
                VStack(alignment: .leading, spacing: 1) {
                    Text(item.name).font(ui(14, .medium)).foregroundColor(.white).lineLimit(1)
                    Text(item.id).font(ui(12)).foregroundColor(Theme.faint).lineLimit(1)
                }
                Spacer(minLength: 6)
                Text(Fmt.size(item.kb)).font(ui(13)).foregroundColor(Theme.dim)
            }
            .padding(.horizontal, 10).padding(.vertical, 8).contentShape(Rectangle())
        }.buttonStyle(PlainButtonStyle())
    }
}

// MARK: - One app

private struct Pane<Content: View>: View {
    let content: Content
    init(@ViewBuilder _ content: () -> Content) { self.content = content() }
    var body: some View {
        GeometryReader { g in
            ScrollView {
                VStack(spacing: 0) { content }
                    .frame(maxWidth: 420).padding(.horizontal, 28).padding(.vertical, 34)
                    .frame(maxWidth: .infinity, minHeight: g.size.height)
            }
        }
    }
}

private struct AppPane: View {
    @ObservedObject var m: AppsModel
    let app: AppRecord
    let plan: UninstallPlan
    @State private var files = ProcessInfo.processInfo.environment["WISP_EXPAND"] != nil

    private var dataKB: Double {
        app.matches.filter { $0.sharedWith.isEmpty && ($0.kind == .data || $0.kind == .settings) && $0.tier >= .strong }.reduce(0) { $0 + ($1.kb ?? 0) }
    }

    var body: some View {
        Pane {
            AppIcon(path: app.path, size: 88)
            Text(app.name).font(ui(24, .semibold)).foregroundColor(.white).multilineTextAlignment(.center).padding(.top, 14)
            Text(AppRow.used(app, open: m.isOpen(app)) + (app.version.isEmpty ? "" : "  ·  Version \(app.version)"))
                .font(ui(13)).foregroundColor(Theme.dim).padding(.top, 3)

            if let why = plan.blockedReason {
                Text(why).font(ui(14)).foregroundColor(.white.opacity(0.85)).multilineTextAlignment(.center).padding(.top, 24)
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                Button(action: { m.uninstall([app]) }) { Text("Uninstall") }
                    .buttonStyle(PrimaryButtonStyle(tint: Theme.danger, wide: true)).padding(.top, 24)
                Text("\(Fmt.size(plan.totalKB)) goes to the Trash. You can put it back.")
                    .font(ui(13)).foregroundColor(Theme.dim).multilineTextAlignment(.center).padding(.top, 10).fixedSize(horizontal: false, vertical: true)

                if let text = m.message {
                    Text(text).font(ui(13, .medium)).foregroundColor(Theme.warn).padding(.top, 10)
                }

                VStack(alignment: .leading, spacing: 10) {
                    if m.isOpen(app) { Remark(symbol: "power", text: "It is open. Wisp closes it first.") }
                    if !app.systemExtensions.isEmpty { Remark(symbol: "puzzlepiece.extension", text: "It added an extension to macOS. Finder may ask you to confirm.") }
                    else if plan.needsPassword { Remark(symbol: "lock", text: "Finder may ask for your password once.") }
                    if !Access.hasFullDisk && plan.going.contains(where: { Executor.isPrivateFolder($0.id) }) {
                        VStack(alignment: .leading, spacing: 6) {
                            Remark(symbol: "lock", text: "Its private folder stays. macOS only lets Wisp move it with Full Disk Access.")
                            Button("Turn on Full Disk Access") { Consent.shared.showAccess(for: app.name) }.buttonStyle(LinkButtonStyle()).padding(.leading, 24)
                        }
                    } else if app.hasUnmeasured && !m.measuring && !Engine.isDemo {
                        VStack(alignment: .leading, spacing: 6) {
                            Remark(symbol: "eye.slash", text: "It has a private folder. Wisp has not looked inside, so its size is not counted.")
                            Button("Look inside") { m.lookInside(app) }.buttonStyle(LinkButtonStyle()).padding(.leading, 24)
                        }
                    }
                    if let caution = plan.caution { Remark(symbol: "exclamationmark.triangle.fill", text: caution, color: Theme.warn) }
                }.padding(.top, m.isOpen(app) || plan.needsFinder || app.hasUnmeasured || plan.caution != nil || plan.going.contains(where: { Executor.isPrivateFolder($0.id) }) ? 22 : 0)

                if dataKB > 0 || plan.keepData {
                    Card {
                        Button(action: { m.setKeepData(!plan.keepData) }) {
                            HStack(alignment: .top, spacing: 12) {
                                Check(on: plan.keepData)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text("Keep its settings and data").font(ui(14, .medium)).foregroundColor(.white)
                                    Text(plan.keepData ? "\(Planner.precious(app) ?? "They stay on your Mac.") \(Fmt.size(dataKB)) stays."
                                         : "Tick this if you plan to install it again.")
                                        .font(ui(12)).foregroundColor(Theme.dim).fixedSize(horizontal: false, vertical: true)
                                }
                                Spacer(minLength: 0)
                            }.padding(14).contentShape(Rectangle())
                        }.buttonStyle(PlainButtonStyle())
                    }.padding(.top, 20)
                }

                Button(files ? "Hide the files" : "Show the \(plan.going.count + 1) things that go") { withAnimation(.easeInOut(duration: 0.18)) { files.toggle() } }
                    .buttonStyle(LinkButtonStyle()).padding(.top, 18)
                if files { fileList.padding(.top, 10) }
            }
        }
    }

    private var fileList: some View {
        VStack(alignment: .leading, spacing: 12) {
            group("Goes to the Trash", [nil] + plan.going.map(Optional.some))
            group("Might not belong to this app, tick to include", plan.items.filter { $0.placement == .optional }.map(Optional.some))
            group("Stays", plan.items.filter { if case .kept = $0.placement { return true }; return false }.map(Optional.some))
        }
    }

    @ViewBuilder private func group(_ title: String, _ items: [PlanItem?]) -> some View {
        if !items.isEmpty {
            VStack(alignment: .leading, spacing: 4) {
                Text(title).font(ui(12, .semibold)).foregroundColor(Theme.dim)
                Card {
                    VStack(spacing: 0) {
                        ForEach(items.indices, id: \.self) { i in
                            if let item = items[i] { FileLine(m: m, item: item) }
                            else { line(app.path, "The app", app.appKB, tick: nil) }
                        }
                    }.padding(.vertical, 5)
                }
            }
        }
    }
}

private func line(_ path: String, _ text: String, _ kb: Double?, tick: AnyView?) -> some View {
    HStack(spacing: 10) {
        if let tick = tick { tick }
        VStack(alignment: .leading, spacing: 1) {
            Text(Fmt.pretty(path)).font(ui(12)).foregroundColor(.white.opacity(0.9)).lineLimit(1).truncationMode(.middle)
            Text(text).font(ui(12)).foregroundColor(Theme.faint).lineLimit(2).fixedSize(horizontal: false, vertical: true)
        }
        Spacer(minLength: 6)
        if let kb = kb { Text(Fmt.size(kb)).font(ui(12, .medium)).foregroundColor(Theme.dim) }
        Button(action: { Engine.shared.reveal(path) }) { Image(systemName: "magnifyingglass").font(.system(size: 11)) }
            .buttonStyle(PlainButtonStyle()).foregroundColor(Theme.dim).help("Show in Finder")
    }.padding(.horizontal, 12).padding(.vertical, 5)
}

private struct FileLine: View {
    @ObservedObject var m: AppsModel
    let item: PlanItem
    var body: some View {
        let tickable = item.placement == .remove || item.placement == .optional
        line(item.match.path, text, item.match.kb, tick: tickable ? AnyView(
            Button(action: { m.toggleFile(item.id) }) { Check(on: item.placement == .remove, size: 16) }.buttonStyle(PlainButtonStyle())) : nil)
    }
    private var text: String {
        if case .kept(let why) = item.placement { return why }
        return item.match.kind.label + ". " + item.match.reason + "."
    }
}

// MARK: - Several apps, leftovers, results

private struct ManyPane: View {
    @ObservedObject var m: AppsModel
    var body: some View {
        let apps = m.checkedApps, plans = apps.map(m.makePlan)
        Pane {
            HStack(spacing: -14) { ForEach(apps.prefix(5)) { AppIcon(path: $0.path, size: 64) } }
            Text("\(apps.count) app\(apps.count == 1 ? "" : "s") selected").font(ui(24, .semibold)).foregroundColor(.white).padding(.top, 16)
            Text(apps.map { $0.name }.joined(separator: ", ")).font(ui(13)).foregroundColor(Theme.dim).multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true).padding(.top, 4)
            Button(action: { m.uninstall(apps) }) { Text("Uninstall \(apps.count == 1 ? apps[0].name : "\(apps.count) apps")") }
                .buttonStyle(PrimaryButtonStyle(tint: Theme.danger, wide: true)).padding(.top, 24)
            Text("\(Fmt.size(plans.reduce(0) { $0 + $1.totalKB })) goes to the Trash. You can put them back.")
                .font(ui(13)).foregroundColor(Theme.dim).multilineTextAlignment(.center).fixedSize(horizontal: false, vertical: true).padding(.top, 10)
            if let text = m.message { Text(text).font(ui(13, .medium)).foregroundColor(Theme.warn).padding(.top, 10) }
            VStack(alignment: .leading, spacing: 10) {
                if apps.contains(where: m.isOpen) { Remark(symbol: "power", text: "Open ones are closed first.") }
                if plans.contains(where: { $0.needsPassword }) { Remark(symbol: "lock", text: "Finder may ask for your password once.") }
                let kept = plans.filter { $0.keepData }.map { $0.app.name }
                if !kept.isEmpty { Remark(symbol: "tray.full", text: "The data of \(kept.joined(separator: ", ")) stays, because it may be hard to replace.") }
            }.padding(.top, 22)
            Button("Clear selection") { m.checked = [] }.buttonStyle(LinkButtonStyle()).padding(.top, 20)
        }
    }
}

private struct LeftoversPane: View {
    @ObservedObject var m: AppsModel
    var body: some View {
        let chosen = m.leftovers.filter { m.checkedLeftovers.contains($0.id) }
        Pane {
            Image(systemName: m.leftovers.isEmpty ? "checkmark.circle" : "shippingbox").font(.system(size: 48, weight: .light)).foregroundColor(m.leftovers.isEmpty ? Theme.good : Theme.accentA)
            Text(m.leftovers.isEmpty ? "No leftovers" : "Left behind by old apps").font(ui(24, .semibold)).foregroundColor(.white).padding(.top, 16)
            Text(m.leftovers.isEmpty ? "Apps you removed earlier did not leave anything Wisp can be sure about."
                 : "These apps are gone, but their files are still here.")
                .font(ui(13)).foregroundColor(Theme.dim).multilineTextAlignment(.center).fixedSize(horizontal: false, vertical: true).padding(.top, 6)
            if !m.leftovers.isEmpty {
                Button(action: { m.removeLeftovers() }) { Text("Remove \(Fmt.size(chosen.reduce(0) { $0 + $1.kb }))") }
                    .buttonStyle(PrimaryButtonStyle(tint: Theme.danger, wide: true)).disabled(chosen.isEmpty).padding(.top, 24)
                Text("They go to the Trash, so you can put them back.").font(ui(13)).foregroundColor(Theme.dim).padding(.top, 10)
                if !Access.hasFullDisk && chosen.contains(where: { $0.files.contains { Executor.isPrivateFolder($0.path) } }) {
                    Remark(symbol: "lock", text: "Some are private folders. macOS only lets Wisp move those with Full Disk Access.").padding(.top, 20)
                    Button("Turn on Full Disk Access") { Consent.shared.showAccess(for: "These leftovers") }.buttonStyle(LinkButtonStyle()).padding(.top, 6)
                }
            }
        }
    }
}

private struct DonePane: View {
    @ObservedObject var m: AppsModel
    let outcomes: [Outcome]
    var body: some View {
        let done = outcomes.filter { $0.worked }
        let problems = outcomes.compactMap { o in o.problem.map { (o.name, $0) } }
        let left = outcomes.flatMap { $0.report?.left ?? [] }
        let notes = done.flatMap { $0.report!.notes }
        let ids = outcomes.compactMap { $0.report?.journalID }
        Pane {
            Image(systemName: done.isEmpty ? "exclamationmark.circle" : "checkmark.circle.fill").font(.system(size: 60, weight: .light))
                .foregroundColor(done.isEmpty ? Theme.warn : Theme.good)
            Text(done.isEmpty ? "Nothing was removed" : done.count == 1 ? (done[0].path == "leftovers" ? "Leftovers removed" : "\(done[0].name) is gone") : "\(done.count) apps are gone")
                .font(ui(24, .semibold)).foregroundColor(.white).multilineTextAlignment(.center).padding(.top, 16)
            if !done.isEmpty {
                Text("\(Fmt.size(done.reduce(0) { $0 + $1.report!.movedKB })) moved to the Trash. Empty the Trash to get the space back.")
                    .font(ui(13)).foregroundColor(Theme.dim).multilineTextAlignment(.center).fixedSize(horizontal: false, vertical: true).padding(.top, 6)
            }
            VStack(alignment: .leading, spacing: 10) {
                ForEach(problems.indices, id: \.self) { i in Remark(symbol: "exclamationmark.triangle.fill", text: "\(problems[i].0): \(problems[i].1)", color: Theme.warn) }
                ForEach(notes, id: \.self) { Remark(symbol: "info.circle", text: $0) }
            }.padding(.top, 18)
            if !left.isEmpty, let j = m.unfinished.first(where: { ids.contains($0.id) }) { LeftCard(m: m, journal: j).padding(.top, 14) }
            HStack(spacing: 10) {
                if done.contains(where: { !$0.report!.moved.isEmpty }) {
                    Button("Put back") { m.putBack(Executor.journals(env: RemovalEnvironment()).filter { ids.contains($0.id) }) }.buttonStyle(SoftButtonStyle())
                }
                Button("Done") { m.leave() }.buttonStyle(SoftButtonStyle())
            }.padding(.top, 20)
        }
    }
}

private struct EmptyPane: View {
    @ObservedObject var m: AppsModel
    var body: some View {
        Pane {
            Image(systemName: "hand.point.left").font(.system(size: 40, weight: .light)).foregroundColor(Theme.accentA)
            Text("Pick an app to remove").font(ui(22, .semibold)).foregroundColor(.white).padding(.top, 16)
            Text("Or drop one anywhere on this window. Wisp takes its hidden files with it.")
                .font(ui(13)).foregroundColor(Theme.dim).multilineTextAlignment(.center).fixedSize(horizontal: false, vertical: true).padding(.top, 6)
            VStack(spacing: 10) {
                if !m.idleApps.isEmpty {
                    tip("moon.zzz", "\(m.idleApps.count) app\(m.idleApps.count == 1 ? "" : "s") not opened for 3 months", "\(Fmt.size(m.idleApps.reduce(0) { $0 + $1.totalKB })) in all") { m.filter = .idle }
                }
                if !m.leftovers.isEmpty {
                    tip("shippingbox", "Leftovers of \(m.leftovers.count) removed app\(m.leftovers.count == 1 ? "" : "s")", "\(Fmt.size(m.leftovers.reduce(0) { $0 + $1.kb })) in all") { m.filter = .leftovers }
                }
            }.padding(.top, 26)
            if !Access.hasFullDisk { AccessCard(why: "to remove everything an app stored").padding(.top, 14) }
        }
    }

    private func tip(_ symbol: String, _ title: String, _ text: String, _ go: @escaping () -> Void) -> some View {
        Button(action: go) {
            Card {
                HStack(spacing: 12) {
                    Image(systemName: symbol).font(.system(size: 17)).foregroundColor(Theme.accentA).frame(width: 24)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(title).font(ui(14, .medium)).foregroundColor(.white)
                        Text(text).font(ui(12)).foregroundColor(Theme.dim)
                    }
                    Spacer()
                    Image(systemName: "chevron.right").font(.system(size: 11, weight: .bold)).foregroundColor(Theme.faint)
                }.padding(14).contentShape(Rectangle())
            }
        }.buttonStyle(PlainButtonStyle())
    }
}

/// Files that should have gone and are still there, with what can be done about it.
struct LeftCard: View {
    @ObservedObject var m: AppsModel
    let journal: Journal
    @State private var open = false
    var body: some View {
        let left = journal.left ?? []
        let ready = m.ready.contains { $0.id == journal.id }
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Image(systemName: ready ? "lock.open.fill" : "exclamationmark.triangle.fill").font(.system(size: 13)).foregroundColor(ready ? Theme.accentA : Theme.warn)
                Text("\(journal.appName): \(left.count) file\(left.count == 1 ? "" : "s") still here").font(ui(13, .semibold)).foregroundColor(.white)
                Spacer(minLength: 0)
            }
            let sameReason = ready || (Set(left.map { $0.reason }).count == 1 && left.count > 1)
            ForEach(open ? left : Array(left.prefix(4))) { file in
                HStack(alignment: .top, spacing: 8) {
                    VStack(alignment: .leading, spacing: 1) {
                        Text(Fmt.pretty(file.path)).font(ui(12)).foregroundColor(.white.opacity(0.9)).lineLimit(1).truncationMode(.middle)
                        if !sameReason { Text(file.reason).font(ui(12)).foregroundColor(Theme.dim).fixedSize(horizontal: false, vertical: true) }
                    }
                    Spacer(minLength: 4)
                    Button(action: { Engine.shared.reveal(file.path) }) { Image(systemName: "magnifyingglass").font(.system(size: 11)) }
                        .buttonStyle(PlainButtonStyle()).foregroundColor(Theme.dim).help("Show in Finder")
                }
            }
            if left.count > 4 && !open { Button("Show all \(left.count)") { withAnimation { open = true } }.buttonStyle(LinkButtonStyle()) }
            if sameReason { Text(ready ? "Wisp has Full Disk Access now, so it can move \(left.count == 1 ? "it" : "them")." : left[0].reason).font(ui(12)).foregroundColor(Theme.dim).fixedSize(horizontal: false, vertical: true) }
            HStack(spacing: 14) {
                if !Access.hasFullDisk && Executor.waitsForAccess(journal) {
                    Button("Turn on Full Disk Access") { Consent.shared.showAccess(for: journal.appName) }.buttonStyle(SoftButtonStyle())
                } else {
                    Button(ready ? "Finish now" : "Try again") { m.retry(journal) }.buttonStyle(SoftButtonStyle()).disabled(m.isWorking)
                }
                Spacer(minLength: 0)
                Button("Leave it") { m.leaveBehind(journal) }.buttonStyle(LinkButtonStyle())
            }
        }
        .padding(13)
        .background(RoundedRectangle(cornerRadius: 11, style: .continuous).fill(Theme.warn.opacity(0.09)))
        .overlay(RoundedRectangle(cornerRadius: 11, style: .continuous).stroke(Theme.warn.opacity(0.28), lineWidth: 1))
    }
}
