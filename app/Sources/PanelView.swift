// What opens from the menu bar: the state of this Mac at a glance, one clean, and what changed.

import SwiftUI
import AppKit

struct PanelView: View {
    let open: (Tab) -> Void
    let updates: () -> Void
    var resized: (CGFloat) -> Void = { _ in }
    @ObservedObject var e = Engine.shared
    @ObservedObject var s = SystemStats.shared
    @ObservedObject var q = QuickClean.shared
    @ObservedObject var w = SpaceWatch.shared
    @ObservedObject var m = AppsModel.shared
    @ObservedObject var u = UpdateModel.shared

    static let storage = Theme.accentA, ram = Color(red: 0.66, green: 0.52, blue: 1.0), chip = Color(red: 1.0, green: 0.62, blue: 0.42)

    var body: some View {
        VStack(spacing: 10) {
            header
            HStack(spacing: 18) {
                Orb(storage: e.disk.fraction, memory: s.memory, cpu: s.cpu, free: e.disk.free, cleaning: q.isCleaning).frame(width: 148, height: 148)
                VStack(alignment: .leading, spacing: 13) {
                    legend(Self.storage, "Storage", e.disk.total > 0 ? "\(Int(e.disk.fraction * 100))% full" : "…", warn: e.disk.fraction > 0.92)
                    legend(Self.ram, "Memory", s.strained ? "Running short" : "\(Int(s.memory * 100))% in use", warn: s.strained)
                    legend(Self.chip, "Processor", s.cpu < 0.005 ? "Resting" : "\(Int((s.cpu * 100).rounded()))% busy", warn: s.cpu > 0.9)
                }
                Spacer(minLength: 0)
            }.padding(.horizontal, 4).padding(.bottom, 2)
            cleanCard
            networkCard
            if let story = w.story { spaceCard(story) }
            if let b = s.busiest { busiestCard(b) }
            if let j = m.ready.first ?? m.unfinished.first { unfinishedCard(j) }
            footer
        }
        .padding(16).frame(width: 336).fixedSize(horizontal: false, vertical: true)
        .background(GeometryReader { g in Color.clear.onAppear { resized(g.size.height) }.onChange(of: g.size.height) { resized($0) } })
        .background(PanelGlow())
        .clipShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 20, style: .continuous).stroke(Color.white.opacity(0.13), lineWidth: 1))
        .preferredColorScheme(.dark)
    }

    private var header: some View {
        HStack(spacing: 8) {
            Text("Wisp").font(ui(15, .semibold)).foregroundColor(.white)
            if case .available(let r) = u.state {
                Button(action: updates) { Badge(text: "\(r.version) is ready", color: Theme.good) }.buttonStyle(PlainButtonStyle())
            }
            Spacer()
            icon("gearshape", "Preferences") { open(.preferences) }
            icon("arrow.up.forward.app", "Open Wisp") { open(.clean) }
        }
    }
    private func icon(_ symbol: String, _ help: String, _ go: @escaping () -> Void) -> some View {
        Button(action: go) {
            Image(systemName: symbol).font(.system(size: 13, weight: .medium)).foregroundColor(.white.opacity(0.75)).frame(width: 26, height: 26)
                .background(Circle().fill(Color.white.opacity(0.08))).contentShape(Circle())
        }.buttonStyle(PlainButtonStyle()).help(help)
    }

    private func legend(_ color: Color, _ name: String, _ value: String, warn: Bool) -> some View {
        HStack(alignment: .top, spacing: 8) {
            Capsule().fill(color).frame(width: 4, height: 30)
            VStack(alignment: .leading, spacing: 0) {
                Text(name).font(ui(12)).foregroundColor(Theme.dim)
                Text(value).font(ui(14, .semibold)).foregroundColor(warn ? Theme.warn : .white).lineLimit(1)
            }
        }
    }

    // MARK: Cards

    private func card<C: View>(@ViewBuilder _ content: () -> C) -> some View {
        content().padding(12).frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 13, style: .continuous).fill(Color.white.opacity(0.07)))
    }
    private func pill(_ title: String, _ strong: Bool = false, _ go: @escaping () -> Void) -> some View {
        Button(action: go) {
            Text(title).font(ui(13, .semibold)).foregroundColor(.white).padding(.horizontal, 14).padding(.vertical, 7)
                .background(Group { if strong { Capsule().fill(Theme.accent) } else { Capsule().fill(Color.white.opacity(0.13)) } })
                .contentShape(Capsule())
        }.buttonStyle(PlainButtonStyle())
    }
    private func words(_ title: String, _ text: String) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(title).font(ui(14, .semibold)).foregroundColor(.white).lineLimit(1)
            Text(text).font(ui(12)).foregroundColor(Theme.dim).lineLimit(2).fixedSize(horizontal: false, vertical: true)
        }
    }

    private var lastClean: String {
        guard let r = e.history.first else { return "Nothing cleaned yet" }
        return "Last clean \(SpaceWatch.relative.localizedString(for: r.date, relativeTo: Date())), \(Fmt.size(r.freedKB))"
    }

    private var cleanCard: some View {
        card {
            HStack(spacing: 10) {
                switch q.state {
                case .idle: words("Quick clean", lastClean)
                case .looking: words("Looking for junk…", lastClean)
                case .found(let f):
                    if f.isEmpty { words("Nothing to clean", lastClean) }
                    else { words("\(Fmt.size(f.reduce(0) { $0 + $1.kb })) of junk", f.map { $0.title }.joined(separator: ", ")) }
                case .cleaning: words("Cleaning…", "Open apps are left alone")
                case .done(let kb): words("\(Fmt.size(kb)) freed", "Browser, app and log files that come back by themselves")
                case .failed(let why): words("Not now", why)
                }
                Spacer(minLength: 0)
                switch q.state {
                case .looking, .cleaning: Spinner(size: 18)
                case .found(let f) where !f.isEmpty: pill("Clean", true) { q.clean() }
                case .done: Image(systemName: "checkmark.circle.fill").font(.system(size: 22)).foregroundColor(Theme.good)
                default: pill("Open") { open(.clean) }
                }
            }
        }
    }

    private var networkCard: some View {
        card {
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 4) {
                    flow("arrow.down", s.down); flow("arrow.up", s.up)
                }.frame(width: 104, alignment: .leading)
                Trail(values: s.trail).frame(height: 34)
            }
        }
    }
    private func flow(_ symbol: String, _ rate: Double) -> some View {
        HStack(spacing: 6) {
            Image(systemName: symbol).font(.system(size: 10, weight: .bold)).foregroundColor(Theme.accentA)
            Text(Fmt.rate(rate)).font(.system(size: 13, weight: .medium).monospacedDigit()).foregroundColor(.white)
        }
    }

    private func spaceCard(_ story: SpaceWatch.Story) -> some View {
        card {
            VStack(alignment: .leading, spacing: 7) {
                HStack(spacing: 8) {
                    Image(systemName: story.change < -300_000_000 ? "chart.line.downtrend.xyaxis" : "chart.line.uptrend.xyaxis")
                        .font(.system(size: 13, weight: .medium)).foregroundColor(Theme.accentA)
                    Text(SpaceWatch.headline(story)).font(ui(13, .semibold)).foregroundColor(.white).lineLimit(1)
                }
                ForEach(story.grew.prefix(2)) { g in
                    HStack { Text(g.name).font(ui(12)).foregroundColor(.white.opacity(0.85)).lineLimit(1); Spacer(); Text("grew \(Fmt.size(g.kb))").font(ui(12)).foregroundColor(Theme.dim) }
                }
            }
        }
    }

    private func busiestCard(_ b: SystemStats.Busy) -> some View {
        card {
            HStack(spacing: 10) {
                AppIcon(path: b.path, size: 30)
                words(b.name, "Uses the most memory: \(Fmt.gb(b.memory).replacingOccurrences(of: " ", with: "\u{00A0}"))")
                Spacer(minLength: 0)
                if b.path != Bundle.main.bundlePath { pill("Close") { closeApp(b) } }
            }
        }
    }
    /// Asks the app to quit like the Dock would. It can still ask to save.
    private func closeApp(_ b: SystemStats.Busy) {
        guard !Engine.isDemo else { return }
        ActivityLog.note(.closed, "Asked \(b.name) to close, from the menu bar")
        DispatchQueue.global(qos: .userInitiated).async { _ = Quitter.quit([b.path], timeout: 4) }
    }

    private func unfinishedCard(_ j: Journal) -> some View {
        let count = "\(j.left?.count ?? 0) file\(j.left?.count == 1 ? "" : "s")", ready = m.ready.contains { $0.id == j.id }
        return card {
            HStack(spacing: 10) {
                Image(systemName: ready ? "lock.open.fill" : "exclamationmark.triangle.fill").foregroundColor(ready ? Theme.accentA : Theme.warn)
                words(j.appName, ready ? "\(count) can be removed now" : "\(count) could not be removed")
                Spacer(minLength: 0)
                pill("Finish") { open(.history) }
            }
        }
    }

    private var footer: some View {
        HStack {
            Button("Uninstall an app") { open(.apps) }.buttonStyle(LinkButtonStyle())
            Spacer()
            Button("Quit Wisp") { NSApp.terminate(nil) }.buttonStyle(PlainButtonStyle()).font(ui(13)).foregroundColor(Theme.dim)
        }.padding(.horizontal, 4).padding(.top, 2)
    }
}

/// One circle in three parts: storage, memory and processor. A small light circles it, faster when the Mac works harder.
struct Orb: View {
    let storage: Double, memory: Double, cpu: Double, free: Double
    let cleaning: Bool
    @State private var turn = 0.0
    private let beat = Timer.publish(every: 1.0 / 30, on: .main, in: .common).autoconnect()

    var body: some View {
        ZStack {
            Circle().fill(RadialGradient(gradient: Gradient(colors: [Theme.accentB.opacity(0.42), Theme.accentA.opacity(0.10), .clear]), center: .center, startRadius: 4, endRadius: 74))
                .scaleEffect(1 + 0.035 * CGFloat(sin(turn / 26)))
            part(0, storage, PanelView.storage)
            part(1, memory, PanelView.ram)
            part(2, cpu, PanelView.chip)
            Circle().fill(Color.white).frame(width: 5, height: 5).shadow(color: Theme.accentA, radius: 5)
                .offset(y: -54).rotationEffect(.degrees(turn))
            VStack(spacing: -1) {
                Text(free > 0 ? number : "…").font(figure(31)).foregroundColor(.white)
                Text("GB free").font(ui(12, .medium)).foregroundColor(Theme.dim)
            }
        }
        .onReceive(beat) { _ in turn += cleaning ? 9 : 0.7 + cpu * 5 }
    }
    private var number: String { let gb = free / 1_073_741_824; return gb >= 100 ? String(format: "%.0f", gb) : String(format: "%.1f", gb) }

    /// Each part spans 108 of its 120 degrees.
    private func part(_ i: Int, _ value: Double, _ color: Color) -> some View {
        let start = Double(i) / 3 + 6.0 / 360, length = 108.0 / 360
        let filled = max(min(value, 1), 0.015) * length
        return ZStack {
            Circle().trim(from: CGFloat(start), to: CGFloat(start + length)).stroke(Color.white.opacity(0.11), style: StrokeStyle(lineWidth: 9, lineCap: .round))
            Circle().trim(from: CGFloat(start), to: CGFloat(start + filled)).stroke(color, style: StrokeStyle(lineWidth: 9, lineCap: .round))
                .shadow(color: color.opacity(0.55), radius: 5).animation(.easeInOut(duration: 0.8), value: value)
        }
        .rotationEffect(.degrees(-90)).padding(7)
    }
}

/// The last minute of network traffic.
struct Trail: View {
    let values: [Double]
    var body: some View {
        GeometryReader { g in
            let top = max(values.max() ?? 0, 60_000)
            let points = values.enumerated().map { i, v in
                CGPoint(x: g.size.width * CGFloat(i) / CGFloat(max(values.count - 1, 1)), y: g.size.height * (1 - CGFloat(v / top) * 0.92) - 1)
            }
            let line = Path { p in
                guard let first = points.first else { return }
                p.move(to: first)
                for (a, b) in zip(points, points.dropFirst()) {
                    let mid = (a.x + b.x) / 2
                    p.addCurve(to: b, control1: CGPoint(x: mid, y: a.y), control2: CGPoint(x: mid, y: b.y))
                }
            }
            ZStack {
                Path { p in p.addPath(line); p.addLine(to: CGPoint(x: g.size.width, y: g.size.height)); p.addLine(to: CGPoint(x: 0, y: g.size.height)); p.closeSubpath() }
                    .fill(LinearGradient(gradient: Gradient(colors: [Theme.accentA.opacity(0.35), Theme.accentA.opacity(0)]), startPoint: .top, endPoint: .bottom))
                line.stroke(Theme.accentA, style: StrokeStyle(lineWidth: 1.6, lineCap: .round, lineJoin: .round))
            }
        }
    }
}

private struct PanelGlow: View {
    var body: some View {
        ZStack {
            LinearGradient(gradient: Gradient(colors: [Color(red: 0.09, green: 0.11, blue: 0.21), Color(red: 0.045, green: 0.055, blue: 0.11)]), startPoint: .top, endPoint: .bottom)
            RadialGradient(gradient: Gradient(colors: [Theme.accentB.opacity(0.38), Theme.accentB.opacity(0)]), center: UnitPoint(x: 0.22, y: 0.16), startRadius: 0, endRadius: 230)
            RadialGradient(gradient: Gradient(colors: [Theme.accentA.opacity(0.17), Theme.accentA.opacity(0)]), center: UnitPoint(x: 1, y: 0.02), startRadius: 0, endRadius: 210)
        }
    }
}
