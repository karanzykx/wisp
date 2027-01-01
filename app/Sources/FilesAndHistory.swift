// The Large Files and History pages.

import SwiftUI
import AppKit

struct LargeFilesView: View {
    @ObservedObject var e: Engine
    @ObservedObject var space = SpaceWatch.shared

    var body: some View {
        ScrollView {
            Page {
                VStack(spacing: 8) {
                    PageTitle("Large files", "Your biggest files, over 250 MB each. Keep what you need. Anything you remove goes to the Trash.") {
                        Button("Look again") { e.loadInsights(force: true) }.buttonStyle(SoftButtonStyle()).disabled(e.insightsLoading)
                    }
                    if let story = space.story { SpaceCard(story: story).padding(.bottom, 8) }
                    if e.insightsLoading {
                        HStack(spacing: 10) { Spinner(); Text("Looking for big files…").font(ui(13)).foregroundColor(Theme.dim) }.padding(40)
                    } else if e.bigFiles.isEmpty {
                        Card { Text("No files over 250 MB.").font(ui(13)).foregroundColor(Theme.dim).frame(maxWidth: .infinity).padding(28) }
                    }
                    ForEach(e.bigFiles) { file in row(file) }
                    if !e.hints.isEmpty {
                        Text("Big folders from developer tools").font(ui(13, .semibold)).foregroundColor(Theme.dim)
                            .frame(maxWidth: .infinity, alignment: .leading).padding(.top, 18)
                        ForEach(e.hints) { h in
                            Card {
                                HStack(spacing: 12) {
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(Fmt.pretty(h.path)).font(ui(13, .medium)).foregroundColor(.white).lineLimit(1).truncationMode(.middle)
                                        Text(h.advice).font(ui(12)).foregroundColor(Theme.dim).fixedSize(horizontal: false, vertical: true)
                                    }
                                    Spacer(minLength: 8)
                                    size(h.kb)
                                    show(h.path)
                                }.padding(12)
                            }
                        }
                    }
                }.padding(.bottom, 24)
            }
        }
        .onAppear { e.loadInsights() }
    }

    private func size(_ kb: Double) -> some View { Text(Fmt.size(kb)).font(ui(13, .semibold)).foregroundColor(.white.opacity(0.9)) }
    private func show(_ path: String) -> some View {
        Button(action: { e.reveal(path) }) { Image(systemName: "magnifyingglass") }
            .buttonStyle(PlainButtonStyle()).foregroundColor(Theme.dim).help("Show in Finder")
    }

    private func row(_ file: BigFile) -> some View {
        Card {
            HStack(spacing: 12) {
                Image(nsImage: Engine.isDemo ? NSWorkspace.shared.icon(forFileType: (file.path as NSString).pathExtension)
                      : NSWorkspace.shared.icon(forFile: file.path)).resizable().frame(width: 34, height: 34)
                VStack(alignment: .leading, spacing: 2) {
                    Text(file.name).font(ui(14, .medium)).foregroundColor(.white).lineLimit(1).truncationMode(.middle)
                    Text(file.canTrash ? Fmt.pretty((file.path as NSString).deletingLastPathComponent) : "Belongs to an app, so it stays")
                        .font(ui(12)).foregroundColor(Theme.faint).lineLimit(1).truncationMode(.middle)
                }
                Spacer(minLength: 8)
                size(file.kb)
                show(file.path)
                if file.canTrash { Button("Remove") { ask(file) }.buttonStyle(SoftButtonStyle()) }
            }.padding(12)
        }
    }

    private func ask(_ file: BigFile) {
        Consent.shared.ask("Remove \(file.name)", [.init(symbol: "trash", text: "Move it to the Trash. It takes up \(Fmt.size(file.kb)), and you can put it back from there.")],
                           button: "Move to Trash", always: true) { e.trash(file) }
    }
}

/// What changed since a couple of days ago, and which apps grew.
struct SpaceCard: View {
    let story: SpaceWatch.Story
    var body: some View {
        Card {
            HStack(alignment: .top, spacing: 14) {
                Image(systemName: story.change < -300_000_000 ? "chart.line.downtrend.xyaxis" : "chart.line.uptrend.xyaxis")
                    .font(.system(size: 20, weight: .medium)).foregroundColor(Theme.accentA).frame(width: 28)
                VStack(alignment: .leading, spacing: 8) {
                    Text(SpaceWatch.headline(story)).font(ui(15, .semibold)).foregroundColor(.white)
                    if story.grew.isEmpty {
                        Text("No app grew much, so it is your own files or macOS.").font(ui(13)).foregroundColor(Theme.dim)
                    }
                    ForEach(story.grew) { g in
                        HStack { Text(g.name).font(ui(13)).foregroundColor(.white.opacity(0.85)); Spacer(); Text("grew \(Fmt.size(g.kb))").font(ui(13)).foregroundColor(Theme.dim) }
                    }
                }
            }.padding(16)
        }
    }
}

/// Everything Wisp did, newest first. Each entry opens to show exactly what was involved.
struct HistoryView: View {
    @ObservedObject var e: Engine
    @ObservedObject var m = AppsModel.shared
    @State private var open: Set<String> = ProcessInfo.processInfo.environment["WISP_EXPAND"] == nil ? [] : ["demo"]
    private static let day: DateFormatter = { let f = DateFormatter(); f.dateStyle = .medium; f.timeStyle = .short; f.doesRelativeDateFormatting = true; return f }()

    private enum Event: Identifiable {
        case clean(RunRecord), removal(Journal)
        var id: String { switch self { case .clean(let r): return r.id.uuidString; case .removal(let j): return j.id } }
        var date: Date { switch self { case .clean(let r): return r.date; case .removal(let j): return j.date } }
    }
    private var events: [Event] { (e.history.map(Event.clean) + m.journals.map(Event.removal)).sorted { $0.date > $1.date } }

    var body: some View {
        ScrollView {
            Page {
                VStack(spacing: 8) {
                    PageTitle("History", events.isEmpty ? "Everything Wisp cleans and removes will be listed here."
                              : "\(Fmt.size(e.lifetimeKB)) cleaned in \(e.history.count) run\(e.history.count == 1 ? "" : "s"). Open an entry to see exactly what went where.") { EmptyView() }
                    ForEach(m.unfinished) { LeftCard(m: m, journal: $0) }
                    ForEach(events) { event in
                        switch event {
                        case .clean(let r): cleanRow(r)
                        case .removal(let j): removalRow(j)
                        }
                    }
                    if !e.history.isEmpty { Button("Forget the cleaning history") { e.clearHistory() }.buttonStyle(LinkButtonStyle()).padding(.top, 10) }
                }.padding(.bottom, 24)
            }
        }
        .onAppear { m.loadJournals() }
    }

    private func row<Detail: View, Side: View>(_ id: String, _ symbol: String, _ color: Color, _ title: String, _ date: Date,
                                               @ViewBuilder side: () -> Side, @ViewBuilder detail: () -> Detail) -> some View {
        Card {
            VStack(alignment: .leading, spacing: 0) {
                HStack(spacing: 12) {
                    Button(action: { withAnimation(.easeInOut(duration: 0.16)) { if open.contains(id) { open.remove(id) } else { open.insert(id) } } }) {
                        HStack(spacing: 12) {
                            Image(systemName: symbol).font(.system(size: 15)).foregroundColor(color).frame(width: 24)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(title).font(ui(14, .medium)).foregroundColor(.white).lineLimit(1)
                                Text(HistoryView.day.string(from: date)).font(ui(12)).foregroundColor(Theme.dim)
                            }
                            Image(systemName: "chevron.right").font(.system(size: 10, weight: .bold)).foregroundColor(Theme.faint)
                                .rotationEffect(.degrees(open.contains(id) ? 90 : 0))
                            Spacer(minLength: 8)
                        }.contentShape(Rectangle())
                    }.buttonStyle(PlainButtonStyle())
                    side()
                }.padding(12)
                if open.contains(id) {
                    Rectangle().fill(Theme.stroke).frame(height: 1)
                    VStack(alignment: .leading, spacing: 7) { detail() }.padding(.leading, 48).padding(.trailing, 14).padding(.vertical, 11)
                }
            }
        }
    }

    private func cleanRow(_ r: RunRecord) -> some View {
        row(r.id.uuidString, "sparkles", Theme.good, "Cleaned \(Fmt.size(r.freedKB))", r.date, side: { EmptyView() }) {
            ForEach(r.parts ?? r.categories.map { RunRecord.Part(title: $0, kb: -1) }, id: \.self) { p in
                HStack { Text(p.title).font(ui(13)).foregroundColor(.white.opacity(0.85)); Spacer(); if p.kb >= 0 { Text(Fmt.size(p.kb)).font(ui(12)).foregroundColor(Theme.dim) } }
            }
            ForEach(r.problems ?? [], id: \.self) { Remark(symbol: "exclamationmark.triangle.fill", text: $0, color: Theme.warn) }
            Button("Open the detailed log") { e.openLogs() }.buttonStyle(LinkButtonStyle())
        }
    }

    private func removalRow(_ j: Journal) -> some View {
        row(j.id, "trash", Theme.accentA, j.restored ? "\(j.appName), put back" : j.entries.isEmpty && j.movedKB == nil ? "\(j.appName): nothing was moved" : "Removed \(j.appName)", j.date, side: {
            if !j.restored && !j.entries.isEmpty { Button("Put back") { m.putBack([j]) }.buttonStyle(SoftButtonStyle()).disabled(m.isWorking) }
        }) {
            if let kb = j.movedKB, kb > 0 { Text("\(Fmt.size(kb)) moved to the Trash").font(ui(12)).foregroundColor(Theme.dim) }
            ForEach(j.entries.indices, id: \.self) { i in
                let entry = j.entries[i]
                HStack(spacing: 8) {
                    Text(Fmt.pretty(entry.original)).font(ui(12)).foregroundColor(.white.opacity(0.85)).lineLimit(1).truncationMode(.middle)
                    Spacer(minLength: 6)
                    Text(place(j, entry)).font(ui(12)).foregroundColor(Theme.dim)
                }
            }
        }
    }

    private func place(_ j: Journal, _ entry: JournalEntry) -> String {
        if j.restored { return "Back in place" }
        if Engine.isDemo || FileManager.default.fileExists(atPath: entry.trashed) { return "In the Trash" }
        return Access.hasFullDisk ? "Trash was emptied" : "Moved to the Trash"
    }
}
