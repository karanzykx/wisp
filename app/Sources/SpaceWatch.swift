// "Where did my space go?" Wisp writes down free space every hour and the size of apps and caches
// about once a day, and compares. It answers a question macOS does not: what grew since last time.

import Foundation
import AppKit

final class SpaceWatch: ObservableObject {
    static let shared = SpaceWatch()

    struct Look: Codable { let date: Date; let free: Double; var sizes: [String: Double]? }     // bytes; name → KB
    struct Growth: Identifiable { let name: String; let kb: Double; var id: String { name } }
    struct Story {
        let since: Date
        let change: Double              // bytes of free space gained (+) or lost (-)
        let grew: [Growth]
    }

    @Published private(set) var story: Story?
    @Published private(set) var looks: [Look] = []
    private var timer: Timer?
    private var measuring = false
    private static var file: URL { URL(fileURLWithPath: NSHomeDirectory() + "/Library/Application Support/Wisp/space.json") }

    private init() {
        if Engine.isDemo {
            story = Story(since: Date().addingTimeInterval(-2 * 86_400), change: -4_300_000_000,
                          grew: [Growth(name: "Code Forge", kb: 2_650_000), Growth(name: "Browser", kb: 940_000)])
            return
        }
        if let data = try? Data(contentsOf: SpaceWatch.file), let list = try? JSONDecoder().decode([Look].self, from: data) { looks = list }
        story = SpaceWatch.tell(looks, now: Date())
    }

    func start() {
        guard timer == nil, !Engine.isDemo, !Engine.isSnapshotRun else { return }
        glance()
        timer = Timer.scheduledTimer(withTimeInterval: 1800, repeats: true) { [weak self] _ in self?.glance(); self?.measureIfDue() }
        // The first measurement waits, so it never competes with what the user opened Wisp for.
        DispatchQueue.main.asyncAfter(deadline: .now() + 300) { [weak self] in self?.measureIfDue() }
    }

    /// Free space only: instant.
    private func glance() {
        Engine.shared.refreshDisk()
        let free = Engine.shared.disk.free
        guard free > 0, Date().timeIntervalSince(looks.last?.date ?? .distantPast) > 3000 else { return }
        add(Look(date: Date(), free: free, sizes: nil))
    }

    /// Called after any scan of the Apps page, whose sizes are already there for the taking.
    func learn(_ apps: [AppRecord]) {
        guard !Engine.isDemo, !Engine.isSnapshotRun, !apps.isEmpty else { return }
        guard Date().timeIntervalSince(looks.last { $0.sizes != nil }?.date ?? .distantPast) > 6 * 3600 else { return }
        var sizes: [String: Double] = [:]
        for a in apps { sizes[a.name, default: 0] += a.totalKB }
        Engine.shared.refreshDisk()
        add(Look(date: Date(), free: Engine.shared.disk.free, sizes: sizes))
    }

    /// About once a day, quietly and at low priority. Private folders are never opened for this.
    private func measureIfDue() {
        guard !measuring, !AppsModel.shared.scanning, Engine.shared.phase != .scanning, Engine.shared.phase != .cleaning,
              Date().timeIntervalSince(looks.last { $0.sizes != nil }?.date ?? .distantPast) > 20 * 3600 else { return }
        measuring = true
        DispatchQueue.global(qos: .background).async {
            let result = AppScanner.scan(ScanEnvironment())
            DispatchQueue.main.async { self.measuring = false; self.learn(result.apps) }
        }
    }

    private func add(_ look: Look) {
        looks.append(look)
        looks = SpaceWatch.thin(looks, now: Date())
        story = SpaceWatch.tell(looks, now: Date())
        try? FileManager.default.createDirectory(at: SpaceWatch.file.deletingLastPathComponent(), withIntermediateDirectories: true)
        if let data = try? JSONEncoder().encode(looks) { try? data.write(to: SpaceWatch.file, options: .atomic) }
    }

    /// Keeps hourly looks for two days, then only measured ones, for a month.
    static func thin(_ looks: [Look], now: Date) -> [Look] {
        looks.filter { l in
            let age = now.timeIntervalSince(l.date) / 86_400
            return age < 2 || (l.sizes != nil && age < 31)
        }
    }

    /// Compares the newest look with one from about two days ago, or the oldest there is.
    static func tell(_ looks: [Look], now: Date) -> Story? {
        guard let latest = looks.last else { return nil }
        let older = looks.filter { latest.date.timeIntervalSince($0.date) > 6 * 3600 && now.timeIntervalSince($0.date) < 7.5 * 86_400 }
        let target = latest.date.addingTimeInterval(-2 * 86_400)
        guard let from = older.min(by: { abs($0.date.timeIntervalSince(target)) < abs($1.date.timeIntervalSince(target)) }) else { return nil }
        var grew: [Growth] = []
        if let new = looks.last(where: { $0.sizes != nil }), let old = older.first(where: { $0.sizes != nil && $0.date >= from.date.addingTimeInterval(-86_400) && $0.date < new.date }),
           let a = old.sizes, let b = new.sizes {
            // Only things measured both times: a new app is not "growth", it is new.
            grew = b.compactMap { name, kb in a[name].map { Growth(name: name, kb: kb - $0) } }.filter { $0.kb > 102_400 }
                .sorted { $0.kb > $1.kb }
        }
        return Story(since: from.date, change: latest.free - from.free, grew: Array(grew.prefix(3)))
    }

    static let relative: RelativeDateTimeFormatter = { let f = RelativeDateTimeFormatter(); f.unitsStyle = .full; return f }()

    /// One line for people: "4.0 GB less free than 2 days ago".
    static func headline(_ s: Story, now: Date = Date()) -> String {
        let when = relative.localizedString(for: s.since, relativeTo: now).replacingOccurrences(of: " ago", with: "")
        let size = Fmt.size(abs(s.change) / 1024)
        if abs(s.change) < 300_000_000 { return "Your free space is steady" }
        return s.change < 0 ? "\(size) less free than \(when) ago" : "\(size) more free than \(when) ago"
    }
}
