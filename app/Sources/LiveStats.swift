import AppKit
import IOKit.ps
import Observation

/// Live numbers for the island, read in this process (sysctl, host_statistics, statfs): a few
/// microseconds per sample, against ~100 ms of CPU for a `snapshot.py fast`. Values are rounded
/// before they are published and only published when they change, so an idle Mac redraws nothing.
@MainActor @Observable
final class LiveStats {
    static let shared = LiveStats()

    private(set) var memUsedGB = 0.0            // Activity Monitor's "Memory Used"
    private(set) var memPressure = 1            // 1 normal, 2 warning, 4 critical (the kernel's own)
    private(set) var cpuPct: Int?               // real use since the previous sample; nil on the first
    private(set) var swapGB = 0.0
    private(set) var diskFreeGiB = 0.0          // thresholds are in GiB; shown with fmtDisk
    private(set) var diskTotalGiB = 0.0
    private(set) var diskMinutesLeft: Int?      // at the current rate, only while it falls fast
    private(set) var netDown = 0                // KB/s
    private(set) var netUp = 0
    private(set) var battery: (pct: Int, charging: Bool)?

    @ObservationIgnored let memTotalGB = Double(ProcessInfo.processInfo.physicalMemory) / 1_073_741_824
    /// From the engine's config (Store sets them from health.thresholds).
    @ObservationIgnored var diskWarnGiB = 25.0
    @ObservationIgnored var diskCritGiB = 10.0

    /// After every sample (the island may have to appear).
    @ObservationIgnored var onSample: () -> Void = {}

#if TESTING
    /// What is wrong with the Mac, as a test says: the real figures change while it runs.
    @ObservationIgnored var given: (() -> (wing: IslandWing, level: Level)?)?
#endif
#if SHOTS
    /// Made-up readings, for the pictures of the README.
    func demo() { (memUsedGB, cpuPct, diskFreeGiB, diskTotalGiB) = (memTotalGB * 0.58, 21, 212, 460) }
#endif

    var memLevel: Level { memPressure >= 4 ? .danger : (memPressure >= 2 ? .busy : .ok) }
    var diskLevel: Level {
        if diskTotalGiB == 0 { return .ok }
        if diskFreeGiB < diskCritGiB || (diskMinutesLeft ?? .max) <= 15 { return .danger }
        return diskFreeGiB < diskWarnGiB ? .busy : .ok
    }
    var cpuLevel: Level { (cpuPct ?? 0) >= 90 ? .busy : .ok }
    /// At the top for 10 s: a compilation that starts is not a problem.
    private(set) var cpuBusy = false
    @ObservationIgnored private var cpuHighSince: Double?
    /// Short of memory for a minute: on a Mac that works hard the kernel says it, and takes it back, many times a day.
    private(set) var memStrained = false
    @ObservationIgnored private var memHighSince: Double?
    var worst: Level { max(memLevel, diskLevel) }

    // MARK: sampling

    @ObservationIgnored private var timer: Timer?
    @ObservationIgnored private var ticks: (busy: Double, total: Double)?
    @ObservationIgnored private var net: (inB: UInt64, outB: UInt64, at: TimeInterval)?
    @ObservationIgnored private var disk = DiskTrend()
    @ObservationIgnored private var slowAt = 0.0
    @ObservationIgnored private var asleep = false
    @ObservationIgnored private var interval = 0.0
    @ObservationIgnored private var observers: [NSObjectProtocol] = []

    /// 5 s while the island is closed, 1 s while it is open; 0 stops. Paused while the screen sleeps.
    func run(every seconds: Double) {
        guard seconds != interval else { return }
        interval = seconds
        if observers.isEmpty { watchSleep() }
        restart()
    }

    private func restart() {
        timer?.invalidate(); timer = nil
        guard interval > 0, !asleep else { return }
        sample()
        let t = Timer(timeInterval: interval, repeats: true) { _ in MainActor.assumeIsolated { LiveStats.shared.sample() } }
        t.tolerance = interval * 0.2
        RunLoop.main.add(t, forMode: .common)
        timer = t
    }

    private func watchSleep() {
        let ws = NSWorkspace.shared.notificationCenter
        let pairs: [(Notification.Name, Bool)] = [
            (NSWorkspace.screensDidSleepNotification, true), (NSWorkspace.screensDidWakeNotification, false),
            (NSWorkspace.sessionDidResignActiveNotification, true), (NSWorkspace.sessionDidBecomeActiveNotification, false)]
        for (name, sleeps) in pairs {
            observers.append(ws.addObserver(forName: name, object: nil, queue: .main) { _ in
                MainActor.assumeIsolated {
                    let s = LiveStats.shared
                    s.asleep = sleeps
                    s.ticks = nil; s.net = nil; s.disk = DiskTrend()   // rates across a sleep mean nothing
                    s.restart()
                }
            })
        }
    }

    private func set<T: Equatable>(_ key: ReferenceWritableKeyPath<LiveStats, T>, _ v: T) {
        if self[keyPath: key] != v { self[keyPath: key] = v }
    }

    func sample() {
        let now = ProcessInfo.processInfo.systemUptime
        set(\.memPressure, SystemReads.int("kern.memorystatus_vm_pressure_level") ?? 1)
        if memLevel == .ok { memHighSince = nil } else if memHighSince == nil { memHighSince = now }
        set(\.memStrained, memHighSince.map { now - $0 >= 60 } ?? false)
        if let used = SystemReads.memoryUsedBytes() { set(\.memUsedGB, (used / 1_073_741_824 * 10).rounded() / 10) }
        set(\.swapGB, (SystemReads.swapUsedBytes() / 1_073_741_824 * 10).rounded() / 10)

        if let t = SystemReads.cpuTicks() {
            if let old = ticks, t.total > old.total { set(\.cpuPct, Int(((t.busy - old.busy) / (t.total - old.total) * 100).rounded())) }
            if cpuLevel == .ok { cpuHighSince = nil } else if cpuHighSince == nil { cpuHighSince = now }
            set(\.cpuBusy, cpuHighSince.map { now - $0 >= 10 } ?? false)
            ticks = t
        }
        if let d = SystemReads.disk() {
            set(\.diskTotalGiB, d.total)
            set(\.diskFreeGiB, (d.free * 10).rounded() / 10)
            set(\.diskMinutesLeft, disk.add(free: d.free, at: now))
        }
        if let n = SystemReads.network() {
            if let old = net, now - old.at > 0.5, n.inB >= old.inB, n.outB >= old.outB {
                set(\.netDown, Int(Double(n.inB - old.inB) / 1024 / (now - old.at)))
                set(\.netUp, Int(Double(n.outB - old.outB) / 1024 / (now - old.at)))
            }
            net = (n.inB, n.outB, now)
        }
        if now - slowAt > 15 || slowAt == 0 {
            slowAt = now
            let b = SystemReads.battery()
            if b?.pct != battery?.pct || b?.charging != battery?.charging { battery = b }
        }
        onSample()
    }
}

/// How long until the disk fills at the rate of the last few minutes. Only speaks up for a real
/// fall (≥ 1.5 GiB inside the window); normal use goes up and down all the time.
struct DiskTrend {
    static let window = 300.0, minFall = 1.5
    private var points: [(free: Double, at: TimeInterval)] = []

    mutating func add(free: Double, at: TimeInterval) -> Int? {
        points.append((free, at))
        points.removeAll { at - $0.at > Self.window }
        guard let first = points.first, at - first.at >= 60 else { return nil }
        let fall = first.free - free
        guard fall >= Self.minFall else { return nil }
        let minutes = free / (fall / (at - first.at)) / 60
        return minutes <= 60 ? max(0, Int(minutes.rounded())) : nil
    }
}

/// The raw system calls. No processes, no permissions.
enum SystemReads {
    static func int(_ name: String) -> Int? {
        var v: Int32 = 0, size = MemoryLayout<Int32>.size
        return sysctlbyname(name, &v, &size, nil, 0) == 0 ? Int(v) : nil
    }

    static func swapUsedBytes() -> Double {
        var s = xsw_usage(), size = MemoryLayout<xsw_usage>.size
        return sysctlbyname("vm.swapusage", &s, &size, nil, 0) == 0 ? Double(s.xsu_used) : 0
    }

    /// App memory (anonymous − purgeable) + wired + compressed: Activity Monitor's formula.
    static func memoryUsedBytes() -> Double? {
        var s = vm_statistics64()
        var count = mach_msg_type_number_t(MemoryLayout<vm_statistics64>.size / MemoryLayout<integer_t>.size)
        let host = mach_host_self()
        defer { mach_port_deallocate(mach_task_self_, host) }
        let rc = withUnsafeMutablePointer(to: &s) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { host_statistics64(host, HOST_VM_INFO64, $0, &count) }
        }
        guard rc == KERN_SUCCESS else { return nil }
        let pages = Double(s.internal_page_count) - Double(s.purgeable_count) + Double(s.wire_count) + Double(s.compressor_page_count)
        return pages * Double(getpagesize())
    }

    static func cpuTicks() -> (busy: Double, total: Double)? {
        var i = host_cpu_load_info()
        var count = mach_msg_type_number_t(MemoryLayout<host_cpu_load_info>.size / MemoryLayout<integer_t>.size)
        let host = mach_host_self()
        defer { mach_port_deallocate(mach_task_self_, host) }
        let rc = withUnsafeMutablePointer(to: &i) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { host_statistics(host, HOST_CPU_LOAD_INFO, $0, &count) }
        }
        guard rc == KERN_SUCCESS else { return nil }
        let t = i.cpu_ticks   // user, system, idle, nice
        let busy = Double(t.0) + Double(t.1) + Double(t.3)
        return (busy, busy + Double(t.2))
    }

    /// Same figure as the watchman (f_bavail of the data volume), in GiB.
    static func disk() -> (free: Double, total: Double)? {
        var s = statfs()
        guard statfs("/System/Volumes/Data", &s) == 0 || statfs("/", &s) == 0 else { return nil }
        let unit = Double(s.f_bsize) / 1_073_741_824
        return (Double(s.f_bavail) * unit, Double(s.f_blocks) * unit)
    }

    /// Bytes through the physical interfaces (en*): VPN and loopback traffic would count twice.
    @MainActor static func network() -> (inB: UInt64, outB: UInt64)? {
        var mib: [Int32] = [CTL_NET, PF_ROUTE, 0, 0, NET_RT_IFLIST2, 0]
        var len = 0
        guard sysctl(&mib, 6, nil, &len, nil, 0) == 0, len > 0 else { return nil }
        var buf = [UInt8](repeating: 0, count: len)
        guard sysctl(&mib, 6, &buf, &len, nil, 0) == 0 else { return nil }
        var down: UInt64 = 0, up: UInt64 = 0
        buf.withUnsafeBytes { raw in
            var off = 0
            while off + MemoryLayout<if_msghdr>.size <= len {
                let h = raw.loadUnaligned(fromByteOffset: off, as: if_msghdr.self)
                guard h.ifm_msglen > 0 else { break }
                if Int32(h.ifm_type) == RTM_IFINFO2, off + MemoryLayout<if_msghdr2>.size <= len {
                    let m = raw.loadUnaligned(fromByteOffset: off, as: if_msghdr2.self)
                    if isPhysical(m.ifm_index) {
                        down += m.ifm_data.ifi_ibytes
                        up += m.ifm_data.ifi_obytes
                    }
                }
                off += Int(h.ifm_msglen)
            }
        }
        return (down, up)
    }

    /// The name lookup costs more than everything else here together: remembered per index.
    @MainActor private static var physical: [UInt16: Bool] = [:]
    @MainActor private static func isPhysical(_ index: UInt16) -> Bool {
        if let known = physical[index] { return known }
        var name = [CChar](repeating: 0, count: Int(IF_NAMESIZE))
        let en = if_indextoname(UInt32(index), &name) != nil && name[0] == 101 && name[1] == 110   // "en"
        physical[index] = en
        return en
    }

    static func battery() -> (pct: Int, charging: Bool)? {
        guard let info = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
              let list = IOPSCopyPowerSourcesList(info)?.takeRetainedValue() as? [CFTypeRef] else { return nil }
        for ps in list {
            guard let d = IOPSGetPowerSourceDescription(info, ps)?.takeUnretainedValue() as? [String: Any],
                  d[kIOPSTypeKey] as? String == kIOPSInternalBatteryType,
                  let cur = d[kIOPSCurrentCapacityKey] as? Int, let top = d[kIOPSMaxCapacityKey] as? Int, top > 0 else { continue }
            return (cur * 100 / top, d[kIOPSPowerSourceStateKey] as? String == kIOPSACPowerValue)
        }
        return nil
    }
}

/// A measure as a face: its level says if something is wrong, its load how much it is used.
struct Mood: Equatable {
    static let faces = ["😌", "🙂", "😅", "😟", "🥵"]        // the user can choose others
    static let words = [L("poco usado"), L("bien"), L("muy usado"), L("preocupa"), L("al límite")]
    let face: String, words: String

    init(_ level: Level, load: Double, faces: [String] = Mood.faces) {
        let i = level == .danger ? 4 : (level == .busy ? 3 : (load < 0.6 ? 0 : (load < 0.85 ? 1 : 2)))
        face = faces[i]
        words = Self.words[i]
    }
}
