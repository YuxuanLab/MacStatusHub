import AgentSpeedCore
import Foundation

struct RankValue {
    var name: String
    var footprint: UInt64 = 0
    var percent: Double = 0
}
struct Computer {
    #if CHECKS && !PERSONAL
        static let hardware = "Apple Silicon   ·   24 GB"
    #else
        static let hardware: String = {
            var name = [CChar](repeating: 0, count: 160)
            var size = name.count
            let ok = sysctlbyname("machdep.cpu.brand_string", &name, &size, nil, 0) == 0
            let chip =
                ok
                ? String(
                    decoding: name.prefix(while: { $0 != 0 }).map { UInt8(bitPattern: $0) }, as: UTF8.self)
                : "Mac"
            return chip + "   ·   " + String(ProcessInfo.processInfo.physicalMemory / 1_073_741_824) + " GB"
        }()
    #endif
    var busy: Int?
    var memory: MemoryUsage?
    var levels = MemoryDetails(compressed: .max, swapped: .max, swapOut: .max, pressure: -1)
    var cooling = FansAndThermals(cpuC: .nan, probes: 0, fanCount: -1, rpm: .nan)
    var thermal = ProcessInfo.ThermalState.nominal
    var down: Double?
    var up: Double?
    var swapDelta: UInt64?
    var swapAge = 0
    var ranks: [RankValue] = []
    var rankReady = false
    var report = ProcessWatch.Report()
    var pressureAlert = PressureAlert()
    var trend: [(Date, Int, Int)] = []
    var pressure: String {
        switch levels.pressure {
        case 1: return "正常"
        case 2: return "偏高"
        case 4: return "较高"
        default: return "未知"
        }
    }
    var thermalText: String {
        switch thermal {
        case .nominal: return "正常"
        case .fair: return "略热"
        case .serious: return "较热"
        case .critical: return "过热"
        @unknown default: return "未知"
        }
    }
    var temperature: String {
        cooling.cpuC.isFinite ? String(format: "%.1f°C", cooling.cpuC) : "热状态" + thermalText
    }
    var fan: String {
        cooling.rpm.isFinite ? "\(Int(cooling.rpm.rounded())) RPM" : cooling.fanCount == 0 ? "无风扇" : "暂无读数"
    }
    // Both display values come from this one Mach sample, before formatting.
    var ramPercent: String { memory.map { String($0.percent) + "%" } ?? "—" }
    var ramAmount: String { memory.map { Format.gib($0.usedBytes) + " GB" } ?? "—" }
}
enum Format {
    static func gib(_ v: UInt64) -> String {
        v == .max ? "—" : String(format: "%.1f", Double(v) / 1_073_741_824)
    }
    static func size(_ v: UInt64) -> String {
        if v == .max { return "—" }
        if v >= 1_073_741_824 { return gib(v) + " GB" }
        if v > 0 && v < 1_048_576 { return "<1 MB" }
        return "\(Int((Double(v)/1_048_576).rounded())) MB"
    }
    static func rate(_ v: Double?, mini: Bool = false) -> String {
        guard var n = v, n.isFinite, n >= 0 else { return "—" }
        let units = mini ? ["B", "K", "M", "G"] : [" B/s", " KB/s", " MB/s", " GB/s"]
        var i = 0
        while n >= 999.5 && i < 3 {
            n /= 1024
            i += 1
        }
        return String(format: n < 10 && i > 0 ? "%.1f" : "%.0f", n) + units[i]
    }
    static func speed(_ x: Double) -> String {
        if x >= 1000 { return String(format: "%.1fk", x / 1000) }
        return String(format: x < 10 ? "%.1f" : "%.0f", x)
    }
    static func count(_ n: Int) -> String { n.formatted(.number.locale(Locale(identifier: "en_US"))) }
    static func time(_ date: Date, day: Bool = false) -> String {
        let cal = Calendar.current
        let hm = String(
            format: "%02d:%02d", cal.component(.hour, from: date), cal.component(.minute, from: date))
        return day ? "\(cal.component(.month,from:date)) 月 \(cal.component(.day,from:date)) 日 " + hm : hm
    }
}

struct Links {
    private var last: [UInt32: LinkBytes] = [:]
    private var lastTime: Double?
    mutating func diff(_ now: Double, _ sample: [LinkBytes]) -> (Double?, Double?) {
        let map = Dictionary(sample.map { ($0.idx, $0) }, uniquingKeysWith: { _, r in r })
        defer {
            lastTime = now
            last = map
        }
        guard let then = lastTime, now - then > 0.12, now - then < 15 else { return (nil, nil) }
        var d = 0.0
        var u = 0.0
        var valid = false
        for (index, curr) in map {
            guard let prev = last[index], curr.rx >= prev.rx, curr.tx >= prev.tx else { continue }
            d += Double(curr.rx - prev.rx)
            u += Double(curr.tx - prev.tx)
            valid = true
        }
        return valid ? (d / (now - then), u / (now - then)) : (nil, nil)
    }
    mutating func measure(_ t: Double) -> (Double?, Double?) {
        var data = Array(repeating: LinkBytes(), count: 32)
        let count = readLinks(&data, 32)
        if count < 0 { return (nil, nil) }
        return diff(t, Array(data.prefix(Int(count))))
    }
}
private struct TaskInfo {
    var parent: Int32, birth: UInt64, footprint: UInt64, ticks: UInt64, app: String?, leaf: String
}
private final class ProcessSet {
    var tasks = [Int32: TaskInfo]()
    func load() {
        userProcesses(Unmanaged.passUnretained(self).toOpaque()) {
            ptr, pid, ppid, birth, footprint, ticks, raw in
            guard let ptr, let raw else { return }
            let batch = Unmanaged<ProcessSet>.fromOpaque(ptr).takeUnretainedValue()
            let path = String(cString: raw)
            let app = path.range(of: ".app/").map {
                String(path[..<$0.lowerBound].split(separator: "/").last ?? "")
            }
            let leaf = String(path.split(separator: "/").last ?? "匿名进程")
            batch.tasks[pid] = TaskInfo(
                parent: ppid, birth: birth, footprint: footprint, ticks: ticks, app: app, leaf: leaf)
        }
    }
    func group(_ row: TaskInfo) -> String {
        var node = row
        for _ in 0..<12 {
            if let app = node.app, !app.isEmpty { return app }
            guard let parent = tasks[node.parent], parent.birth <= node.birth else { break }
            node = parent
        }
        return row.leaf
    }
}
private struct Ranking {
    var last: ProcessSet?
    var stamp = 0.0
    mutating func read(_ now: Double) -> ([RankValue], Bool) {
        let batch = ProcessSet()
        batch.load()
        var grouped = [String: RankValue]()
        let dt = now - stamp
        for (pid, p) in batch.tasks {
            let name = batch.group(p)
            var entry = grouped[name] ?? RankValue(name: name)
            entry.footprint += p.footprint
            if let old = last?.tasks[pid], old.birth == p.birth, dt > 0, p.ticks >= old.ticks {
                entry.percent += Double(p.ticks - old.ticks) / 1e9 / dt * 100
            }
            grouped[name] = entry
        }
        let ready = last != nil
        last = batch
        stamp = now
        return (Array(grouped.values), ready)
    }
}

// All system reads use one utility queue. UI reads immutable snapshots.
final class Sampler: @unchecked Sendable {
    private let queue = DispatchQueue(label: "app.macstatushub.sampling", qos: .utility)
    private var timer: DispatchSourceTimer?
    private let system = MachSystemUsageReader()
    private var prev: CPUTicks?
    private var data = Computer()
    private var links = Links()
    private var ranking = Ranking()
    private var processWatch = ProcessWatch()
    private var lastTemp = -100.0, lastMem = -100.0, lastTick = -100.0
    private var swapSeries = [(Double, UInt64)]()
    private var open = false, details = false, liveAI = false
    private let receive: @MainActor (Computer) -> Void
    init(receive: @escaping @MainActor (Computer) -> Void) { self.receive = receive }
    func start() {
        queue.async { [self] in
            guard timer == nil else { return }
            let timer = DispatchSource.makeTimerSource(queue: queue)
            timer.setEventHandler { [weak self] in self?.tick() }
            timer.schedule(deadline: .now(), repeating: .seconds(1), leeway: .milliseconds(120))
            self.timer = timer
            timer.resume()
        }
    }
    func stop() {
        queue.async { [self] in
            timer?.cancel()
            timer = nil
            prev = nil
            links = Links()
            ranking = Ranking()
            liveAI = false
            open = false
            details = false
            processWatch = ProcessWatch()
            data = Computer()
            swapSeries = []
            lastTemp = -100
            lastMem = -100
            lastTick = -100
            closeCooling()
        }
    }
    func setLiveAI(_ value: Bool) {
        queue.async { [self] in liveAI = value }
    }
    func mode(open: Bool, details: Bool) {
        queue.async { [self] in
            guard self.open != open || self.details != details else { return }
            self.open = open
            self.details = details
            if !details {
                ranking = Ranking()
                data.ranks = []
                data.rankReady = false
                processWatch = ProcessWatch()
                data.report = .init()
            }
            if timer != nil && (details || open) { tick(force: true) }
        }
    }
    private func tick(force: Bool = false) {
        let t = ProcessInfo.processInfo.systemUptime
        // Preserve a one-second detail view and two-second cadence while generating.
        // After AI is idle the narrow menu needs one system sample per three seconds.
        let minimum = open ? 0.78 : (liveAI ? 1.75 : 2.72)
        if !force && t - lastTick < minimum { return }
        if t - lastTick > 0.18 {
            if let curr = system.cpuTicks() {
                data.busy = prev.flatMap { SystemUsageMath.cpuPercent(previous: $0, current: curr) }
                prev = curr
            }
            (data.down, data.up) = links.measure(t)
            lastTick = t
        }
        if t - lastMem >= (open ? 0.85 : 3.5) {
            data.memory = system.memory()
            data.levels = readMemoryDetails()
            lastMem = t
            data.pressureAlert.update(data.levels.pressure, at: t)
            let bytes = data.levels.swapOut
            if bytes != .max {
                if let last = swapSeries.last, bytes < last.1 { swapSeries = [] }
                swapSeries.append((t, bytes))
                swapSeries.removeAll { t - $0.0 > 60.25 }
                if let start = swapSeries.first {
                    data.swapDelta = bytes - start.1
                    data.swapAge = Int((t - start.0).rounded())
                }
            } else {
                data.swapDelta = nil
            }
        }
        if t - lastTemp >= (open ? 1.75 : 5.0) {
            data.cooling = readCooling()
            data.thermal = ProcessInfo.processInfo.thermalState
            lastTemp = t
        }
        if details && (ranking.last == nil || t - ranking.stamp >= (data.rankReady ? 2.6 : 0.65)) {
            (data.ranks, data.rankReady) = ranking.read(t)
            data.report = processWatch.sample(data.ranks, at: t, hasCPU: data.rankReady)
        }
        let now = Date()
        if let cpu = data.busy, let memory = data.memory,
            now.timeIntervalSince(data.trend.last?.0 ?? .distantPast) > 0.5
        {
            data.trend.append((now, cpu, memory.percent))
            data.trend.removeAll { now.timeIntervalSince($0.0) > 60 }
        }
        let sample = data
        DispatchQueue.main.async { [receive] in receive(sample) }
    }
}
