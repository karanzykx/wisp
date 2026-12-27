// Live readings for the menu bar panel: processor, memory, network and the busiest app.
// Sampled only while the panel is open, so it costs nothing the rest of the time.

import Foundation
import AppKit

final class SystemStats: ObservableObject {
    static let shared = SystemStats()

    struct Busy: Equatable { let path: String; let name: String; let memory: Double; let cpu: Double }   // bytes, share of one core

    @Published private(set) var cpu = 0.0            // 0…1 of the whole machine
    @Published private(set) var memory = 0.0         // 0…1
    @Published private(set) var strained = false     // macOS itself says memory is short
    @Published private(set) var down = 0.0           // bytes per second
    @Published private(set) var up = 0.0
    @Published private(set) var trail: [Double] = Array(repeating: 0, count: 40)     // recent down + up
    @Published private(set) var busiest: Busy?

    private var timer: Timer?
    private var lastTicks: (busy: Double, total: Double)?
    private var lastBytes: (down: UInt64, up: UInt64, at: Date)?
    private var lastTimes: [pid_t: UInt64] = [:]
    private var lastProcessLook = Date.distantPast
    private let queue = DispatchQueue(label: "wisp.stats", qos: .utility)

    func start() {
        guard timer == nil else { return }
        if Engine.isDemo { sample(); return }
        lastTicks = nil; lastBytes = nil; lastTimes = [:]; lastProcessLook = .distantPast
        tick()
        timer = Timer.scheduledTimer(withTimeInterval: 1.5, repeats: true) { [weak self] _ in self?.tick() }
    }
    func stop() { timer?.invalidate(); timer = nil }

    private func tick() {
        queue.async {
            let ticks = SystemStats.cpuTicks(), mem = SystemStats.memoryShare(), bytes = SystemStats.networkBytes(), now = Date()
            var share: Double?
            if let t = ticks, let l = self.lastTicks, t.total > l.total { share = (t.busy - l.busy) / (t.total - l.total) }
            self.lastTicks = ticks
            var rate: (Double, Double)?
            if let l = self.lastBytes, bytes.down >= l.down, bytes.up >= l.up {
                let s = max(now.timeIntervalSince(l.at), 0.1)
                rate = (Double(bytes.down - l.down) / s, Double(bytes.up - l.up) / s)
            }
            self.lastBytes = (bytes.down, bytes.up, now)
            var busy: Busy??
            let since = now.timeIntervalSince(self.lastProcessLook)
            if since > 3 { busy = .some(self.findBusiest(since)); self.lastProcessLook = now }
            let strained = SystemStats.pressure() >= 2
            DispatchQueue.main.async {
                if let share = share { self.cpu = min(max(share, 0), 1) }
                self.memory = mem
                self.strained = strained
                if let (d, u) = rate { self.down = d; self.up = u; self.trail = Array(self.trail.dropFirst()) + [d + u] }
                if let b = busy { self.busiest = b }
            }
        }
    }

    // MARK: Readings

    static func cpuTicks() -> (busy: Double, total: Double)? {
        var info = host_cpu_load_info()
        var count = mach_msg_type_number_t(MemoryLayout<host_cpu_load_info>.stride / MemoryLayout<integer_t>.stride)
        let ok = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { host_statistics(mach_host_self(), HOST_CPU_LOAD_INFO, $0, &count) }
        }
        guard ok == KERN_SUCCESS else { return nil }
        let user = Double(info.cpu_ticks.0), system = Double(info.cpu_ticks.1), idle = Double(info.cpu_ticks.2), nice = Double(info.cpu_ticks.3)
        return (user + system + nice, user + system + idle + nice)
    }

    /// The share Activity Monitor calls "Memory Used": app memory, wired and compressed.
    static func memoryShare() -> Double {
        var info = vm_statistics64()
        var count = mach_msg_type_number_t(MemoryLayout<vm_statistics64>.stride / MemoryLayout<integer_t>.stride)
        let ok = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { host_statistics64(mach_host_self(), HOST_VM_INFO64, $0, &count) }
        }
        guard ok == KERN_SUCCESS else { return 0 }
        let app = Double(info.internal_page_count) - Double(info.purgeable_count)
        let pages = max(app, 0) + Double(info.wire_count) + Double(info.compressor_page_count)
        return min(pages * Double(vm_kernel_page_size) / Double(ProcessInfo.processInfo.physicalMemory), 1)
    }

    /// 1 normal, 2 short, 4 critical.
    static func pressure() -> Int32 {
        var level: Int32 = 1
        var size = MemoryLayout<Int32>.size
        sysctlbyname("kern.memorystatus_vm_pressure_level", &level, &size, nil, 0)
        return level
    }

    /// Bytes through the real network ports (Wi-Fi, Ethernet), as 64-bit counters that do not wrap.
    static func networkBytes() -> (down: UInt64, up: UInt64) {
        var query: [Int32] = [CTL_NET, PF_ROUTE, 0, 0, NET_RT_IFLIST2, 0]
        var size = 0
        guard sysctl(&query, 6, nil, &size, nil, 0) == 0, size > 0 else { return (0, 0) }
        var buffer = [UInt8](repeating: 0, count: size)
        guard sysctl(&query, 6, &buffer, &size, nil, 0) == 0 else { return (0, 0) }
        var down: UInt64 = 0, up: UInt64 = 0
        buffer.withUnsafeBytes { raw in
            var at = 0
            while at + MemoryLayout<if_msghdr>.size <= size {
                let head = raw.loadUnaligned(fromByteOffset: at, as: if_msghdr.self)
                guard head.ifm_msglen > 0 else { break }
                if Int32(head.ifm_type) == RTM_IFINFO2, at + MemoryLayout<if_msghdr2>.size <= size {
                    let m = raw.loadUnaligned(fromByteOffset: at, as: if_msghdr2.self)
                    var name = [CChar](repeating: 0, count: Int(IF_NAMESIZE))
                    if if_indextoname(UInt32(m.ifm_index), &name) != nil, String(cString: name).hasPrefix("en") {
                        down += m.ifm_data.ifi_ibytes; up += m.ifm_data.ifi_obytes
                    }
                }
                at += Int(head.ifm_msglen)
            }
        }
        return (down, up)
    }

    /// The open app using the most memory, helpers included.
    private func findBusiest(_ seconds: TimeInterval) -> Busy? {
        var pids = [pid_t](repeating: 0, count: 4096)
        let n = Int(proc_listallpids(&pids, Int32(pids.count * MemoryLayout<pid_t>.size)))
        guard n > 0 else { return nil }
        var base = mach_timebase_info_data_t()
        mach_timebase_info(&base)
        var memory: [String: Double] = [:], cpu: [String: Double] = [:], times: [pid_t: UInt64] = [:]
        for pid in pids.prefix(n) where pid > 1 {
            var use = rusage_info_v2()
            let ok = withUnsafeMutablePointer(to: &use) {
                $0.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) { proc_pid_rusage(pid, RUSAGE_INFO_V2, $0) }
            }
            guard ok == 0, use.ri_phys_footprint > 8_000_000, let path = OpenApps.app(of: pid) else { continue }
            let time = use.ri_user_time + use.ri_system_time
            times[pid] = time
            memory[path, default: 0] += Double(use.ri_phys_footprint)
            if let before = lastTimes[pid], time > before, seconds < 60 {
                cpu[path, default: 0] += Double(time - before) * Double(base.numer) / Double(base.denom) / 1e9 / seconds
            }
        }
        lastTimes = times
        guard let top = memory.filter({ !$0.key.hasPrefix("/System/") }).max(by: { $0.value < $1.value }) else { return nil }
        return Busy(path: top.key, name: OpenApps.name(top.key), memory: top.value, cpu: cpu[top.key] ?? 0)
    }

    private func sample() {
        cpu = 0.23; memory = 0.64; down = 2_400_000; up = 310_000
        trail = (0..<40).map { (i: Int) -> Double in
            let slow: Double = sin(Double(i) / 3.1) * 900_000, quick: Double = sin(Double(i) / 1.3) * 250_000
            return 1_200_000 + slow + quick
        }
        busiest = Busy(path: "/Applications/Browser.app", name: "Browser", memory: 3_400_000_000, cpu: 0.31)
    }
}

extension Fmt {
    static func rate(_ bytes: Double) -> String {
        if bytes >= 1_000_000 { return String(format: "%.1f MB/s", bytes / 1_000_000) }
        return String(format: "%.0f KB/s", bytes / 1000)
    }
}
