import Darwin
import Foundation

/// Reads each process's cumulative CPU energy counter and turns the change
/// between two readings into watts, grouped by app.
final class ProcessEnergySampler {
    private struct Identity {
        let start: UInt64
        let name: String
        let bundlePath: String?
    }

    private var previous: [pid_t: (energy: UInt64, start: UInt64)] = [:]
    private var identities: [pid_t: Identity] = [:]
    private var lastUptime: TimeInterval?
    private var lastAbsolute: UInt64 = 0
    private var pidBuffer = [pid_t](repeating: 0, count: 16384)

    struct Result {
        let seconds: Double
        let watts: [String: Double]
        let bundles: [String: String]
    }

    func sample() -> Result? {
        let uptime = ProcessInfo.processInfo.systemUptime
        let absolute = mach_absolute_time()
        let count = Int(proc_listallpids(&pidBuffer, Int32(MemoryLayout<pid_t>.size * pidBuffer.count)))
        guard count > 0 else { return nil }

        let firstRun = lastUptime == nil
        var current: [pid_t: (energy: UInt64, start: UInt64)] = [:]
        current.reserveCapacity(count)
        var joules: [String: Double] = [:]
        var bundles: [String: String] = [:]

        for i in 0..<min(count, pidBuffer.count) {
            let pid = pidBuffer[i]
            guard pid > 0 else { continue }
            var info = rusage_info_v6()
            let status = withUnsafeMutablePointer(to: &info) { ptr in
                ptr.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) {
                    proc_pid_rusage(pid, RUSAGE_INFO_V6, $0)
                }
            }
            // Fails for processes owned by other users (root, WindowServer).
            guard status == 0 else { continue }

            let energy = info.ri_energy_nj
            let start = info.ri_proc_start_abstime
            current[pid] = (energy, start)

            var delta: UInt64 = 0
            if let prev = previous[pid], prev.start == start {
                delta = energy >= prev.energy ? energy - prev.energy : 0
            } else if !firstRun, start > lastAbsolute {
                delta = energy // started since the last reading
            }
            guard delta > 0 else { continue }

            let identity: Identity
            if let cached = identities[pid], cached.start == start {
                identity = cached
            } else {
                let resolved = Self.resolve(pid: pid)
                identity = Identity(start: start, name: resolved.name, bundlePath: resolved.bundlePath)
                identities[pid] = identity
            }
            joules[identity.name, default: 0] += Double(delta) / 1_000_000_000.0
            if let path = identity.bundlePath, bundles[identity.name] == nil {
                bundles[identity.name] = path
            }
        }

        if identities.count > current.count + 500 {
            identities = identities.filter { current[$0.key] != nil }
        }
        previous = current
        let seconds = lastUptime.map { uptime - $0 } ?? 0
        lastUptime = uptime
        lastAbsolute = absolute

        guard !firstRun, seconds > 0.2 else { return nil }
        var watts: [String: Double] = [:]
        watts.reserveCapacity(joules.count)
        for (name, j) in joules { watts[name] = j / seconds }
        return Result(seconds: seconds, watts: watts, bundles: bundles)
    }

    private static func resolve(pid: pid_t) -> (name: String, bundlePath: String?) {
        var buffer = [CChar](repeating: 0, count: 4096)
        let length = proc_pidpath(pid, &buffer, UInt32(buffer.count))
        if length > 0 {
            return identity(forPath: String(cString: buffer))
        }
        var nameBuffer = [CChar](repeating: 0, count: 256)
        proc_name(pid, &nameBuffer, UInt32(nameBuffer.count))
        let name = String(cString: nameBuffer)
        return (name.isEmpty ? "pid \(pid)" : clean(name), nil)
    }

    private static func clean(_ name: String) -> String {
        var out = name
        for ch in ["\t", "\n", ";", "="] { out = out.replacingOccurrences(of: ch, with: " ") }
        return out
    }

    /// Groups helpers under the outermost .app bundle; other processes go by executable name.
    static func identity(forPath path: String) -> (name: String, bundlePath: String?) {
        let parts = path.split(separator: "/").map(String.init)
        for (index, part) in parts.enumerated() {
            if part.hasSuffix(".app") {
                let name = String(part.dropLast(4))
                let bundle = "/" + parts[0...index].joined(separator: "/")
                return (clean(name), bundle)
            }
            if let range = part.range(of: ".app.") {
                return (clean(String(part[part.startIndex..<range.lowerBound])), nil)
            }
        }
        guard var name = parts.last else { return ("unknown", nil) }
        if name.hasPrefix("com.apple.WebKit.") { return ("WebKit web views", nil) }
        let versionLike = !name.isEmpty && name.allSatisfy { $0.isNumber || $0 == "." }
        if versionLike, parts.count >= 2 {
            let parent = parts[parts.count - 2]
            if parent == "versions", parts.count >= 3 {
                name = parts[parts.count - 3]
            } else {
                name = parent
            }
        }
        return (clean(name), nil)
    }
}

struct AppRate: Identifiable {
    let name: String
    let bundlePath: String?
    let watts: Double
    var twoMinuteAverage: Double = 0
    let hourAverage: Double
    let dayWh: Double
    var id: String { name }
}

struct ChartBucket {
    var sum: Double = 0
    var peak: Double = 0
    var count: Int = 0
    var time: Double = 0
    var average: Double { count > 0 ? sum / Double(count) : 0 }
}

struct SeriesStats {
    let average: Double
    let peak: Double
    let wattHours: Double
    let latest: Double
}

/// Rolling 24 hours of whole-Mac and per-app power at a fixed sampling interval.
/// All access is on the main thread; sampling and file writes happen on a background queue.
final class EnergyStore: ObservableObject {
    static let sampleInterval: TimeInterval = 5
    static let window: TimeInterval = 24 * 3600
    static let totalKey = "Whole Mac"
    static let otherKey = "Wi-Fi, losses & other"
    /// Names the remainder row had before more of it was measured separately.
    static let chipOnlyOtherKey = "Backlight, radios & other"
    static let legacyOtherKey = "System, display & other"
    static let remainderKeys: Set<String> = [otherKey, chipOnlyOtherKey, legacyOtherKey]
    /// All processor cores: every app row plus "System processes".
    static let processorKey = "Processor (CPU)"

    /// Rows that describe a physical part of the Mac. Together they add up to the whole-Mac figure.
    static let hardwareKeys: Set<String> = {
        var keys = remainderKeys
        keys.insert(processorKey)
        for component in PowerComponent.allCases where component != .systemProcesses {
            keys.insert(component.rawValue)
        }
        return keys
    }()

    static func isHardware(_ name: String) -> Bool { hardwareKeys.contains(name) }
    private static let minWatts: Float = 0.02

    @Published private(set) var revision = 0

    private struct Series {
        var indices: [Int32] = []
        var values: [Float] = []
        var joules: Double = 0
        var bundlePath: String?
    }

    private var times: [Double] = []
    private var gaps: [Float] = []
    private var sysIn: [Float] = []
    private var sysOut: [Float] = []
    private var battery: [Float] = []
    private var percent: [UInt8] = []
    private var base = 0
    private var series: [String: Series] = [:]

    private let sampler = ProcessEnergySampler()
    private let componentSampler = ComponentEnergySampler()
    private let queue = DispatchQueue(label: "com.greenmars.wattmeter.energy", qos: .utility)
    private var timer: DispatchSourceTimer?
    private var pendingLines: [String] = []
    private var lastFlush = Date()
    private var lastTrim = Date()
    var snapshotProvider: (() -> PowerSnapshot)?
    /// Called once on the main thread after stored history has been read.
    var onLoaded: (() -> Void)?

    private var samplesDirectory: URL {
        let dir = Storage.directory.appendingPathComponent("samples", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private static let fileFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "yyyyMMdd-HH"
        f.timeZone = TimeZone(identifier: "UTC")
        return f
    }()

    // MARK: - Lifecycle

    func start() {
        let dir = samplesDirectory
        queue.async { [weak self] in
            let loaded = Self.loadFiles(in: dir, since: Date().timeIntervalSince1970 - Self.window)
            DispatchQueue.main.async {
                guard let self else { return }
                for row in loaded {
                    var apps = row.apps
                    // Readings from before the processor total was stored: rebuild it
                    // from the app rows, which is how it is defined.
                    if apps[Self.processorKey] == nil, apps[PowerComponent.systemProcesses.rawValue] != nil {
                        apps[Self.processorKey] = apps.reduce(Float(0)) { Self.isHardware($1.key) ? $0 : $0 + $1.value }
                    }
                    self.append(time: row.time, wattsIn: row.wattsIn, wattsOut: row.wattsOut, battery: row.battery, percent: row.percent, apps: apps, bundles: [:], persist: false)
                }
                self.revision += 1
                self.onLoaded?()
                self.startTimer()
            }
        }
    }

    private func startTimer() {
        let t = DispatchSource.makeTimerSource(queue: queue)
        t.schedule(deadline: .now(), repeating: Self.sampleInterval, leeway: .milliseconds(300))
        t.setEventHandler { [weak self] in
            guard let self else { return }
            let components = self.componentSampler.sample()
            guard let result = self.sampler.sample() else { return }
            DispatchQueue.main.async { self.ingest(result, components: components) }
        }
        t.resume()
        timer = t
    }

    func stop() {
        timer?.cancel()
        timer = nil
        flush(sync: true)
    }

    // MARK: - Ingest

    private func ingest(_ result: ProcessEnergySampler.Result, components: ComponentEnergySampler.Result?) {
        guard let snap = snapshotProvider?(), !snap.settling else { return }
        var apps: [String: Float] = [:]
        var attributed = 0.0
        for (name, w) in result.watts {
            attributed += w
            if Float(w) >= Self.minWatts { apps[name] = Float(w) }
        }
        // Split what the apps do not account for into the components the chip
        // measures; whatever is left is the backlight, radios, storage and losses.
        var measured = attributed
        if let components {
            let system = max(0, components.cpuWatts - attributed)
            measured = max(attributed, components.cpuWatts)
            if Float(measured) >= Self.minWatts { apps[Self.processorKey] = Float(measured) }
            if Float(system) >= Self.minWatts { apps[PowerComponent.systemProcesses.rawValue] = Float(system) }
            for (component, w) in components.watts {
                measured += w
                if Float(w) >= Self.minWatts { apps[component.rawValue] = Float(w) }
            }
        }
        var sensorRows = false
        if let backlight = snap.backlightWatts {
            sensorRows = true
            measured += backlight
            if Float(backlight) >= Self.minWatts { apps[PowerComponent.backlight.rawValue] = Float(backlight) }
        }
        if let storage = snap.storageWatts {
            measured += storage
            if Float(storage) >= Self.minWatts { apps[PowerComponent.storage.rawValue] = Float(storage) }
        }
        let other = max(0, snap.wattsOut - measured)
        if Float(other) >= Self.minWatts {
            let key = components == nil ? Self.legacyOtherKey : (sensorRows ? Self.otherKey : Self.chipOnlyOtherKey)
            apps[key] = Float(other)
        }

        append(
            time: Date().timeIntervalSince1970,
            wattsIn: Float(snap.wattsIn),
            wattsOut: Float(snap.wattsOut),
            battery: Float(snap.batteryWatts),
            percent: UInt8(clamping: snap.batteryPercent),
            apps: apps,
            bundles: result.bundles,
            persist: true
        )

        let now = Date()
        if now.timeIntervalSince(lastTrim) > 600 {
            lastTrim = now
            trim()
        }
        if now.timeIntervalSince(lastFlush) > 30 {
            flush(sync: false)
        }
        revision += 1
    }

    private func append(time: Double, wattsIn: Float, wattsOut: Float, battery batt: Float, percent pct: UInt8, apps: [String: Float], bundles: [String: String], persist: Bool) {
        if let last = times.last, time <= last { return }
        let gap = Float(min(15.0, times.last.map { time - $0 } ?? Self.sampleInterval))
        let index = Int32(base + times.count)
        times.append(time)
        gaps.append(gap)
        sysIn.append(wattsIn)
        sysOut.append(wattsOut)
        battery.append(batt)
        percent.append(pct)
        for (name, w) in apps {
            var s = series[name] ?? Series()
            s.indices.append(index)
            s.values.append(w)
            s.joules += Double(w) * Double(gap)
            if s.bundlePath == nil, let path = bundles[name] { s.bundlePath = path }
            series[name] = s
        }
        for (name, path) in bundles where series[name]?.bundlePath == nil && series[name] != nil {
            series[name]?.bundlePath = path
        }

        if persist {
            var line = String(format: "%.1f\t%.2f\t%.2f\t%.2f\t%d\t", time, wattsIn, wattsOut, batt, Int(pct))
            line += apps.map { "\($0.key)=\(String(format: "%.2f", $0.value))" }.joined(separator: ";")
            pendingLines.append(line)
        }
    }

    private func trim() {
        let cutoff = Date().timeIntervalSince1970 - Self.window
        guard let firstKeep = times.firstIndex(where: { $0 >= cutoff }), firstKeep > 0 else { return }
        times.removeFirst(firstKeep)
        gaps.removeFirst(firstKeep)
        sysIn.removeFirst(firstKeep)
        sysOut.removeFirst(firstKeep)
        battery.removeFirst(firstKeep)
        percent.removeFirst(firstKeep)
        base += firstKeep
        let newBase = Int32(base)
        for (name, var s) in series {
            let drop = Self.lowerBound(s.indices, newBase)
            if drop > 0 {
                s.indices.removeFirst(drop)
                s.values.removeFirst(drop)
            }
            if s.indices.isEmpty {
                series[name] = nil
                continue
            }
            var j = 0.0
            for (k, idx) in s.indices.enumerated() {
                j += Double(s.values[k]) * Double(gaps[Int(idx) - base])
            }
            s.joules = j
            series[name] = s
        }

        // Remove sample files that are entirely older than the window.
        let dir = samplesDirectory
        let keepFrom = Self.fileFormatter.string(from: Date(timeIntervalSince1970: cutoff - 3600))
        queue.async {
            let files = (try? FileManager.default.contentsOfDirectory(atPath: dir.path)) ?? []
            for file in files where file.hasSuffix(".tsv") && String(file.dropLast(4)) < keepFrom {
                try? FileManager.default.removeItem(at: dir.appendingPathComponent(file))
            }
        }
    }

    // MARK: - Persistence

    private func flush(sync: Bool) {
        lastFlush = Date()
        guard !pendingLines.isEmpty else { return }
        let lines = pendingLines
        pendingLines.removeAll()
        let dir = samplesDirectory
        let work = {
            var grouped: [String: [String]] = [:]
            for line in lines {
                let t = Double(line.prefix(while: { $0 != "\t" })) ?? 0
                let file = Self.fileFormatter.string(from: Date(timeIntervalSince1970: t)) + ".tsv"
                grouped[file, default: []].append(line)
            }
            for (file, rows) in grouped {
                let url = dir.appendingPathComponent(file)
                let data = Data((rows.joined(separator: "\n") + "\n").utf8)
                if let handle = try? FileHandle(forWritingTo: url) {
                    defer { try? handle.close() }
                    _ = try? handle.seekToEnd()
                    try? handle.write(contentsOf: data)
                } else {
                    try? data.write(to: url)
                }
            }
        }
        if sync { queue.sync(execute: work) } else { queue.async(execute: work) }
    }

    private struct LoadedRow {
        let time: Double
        let wattsIn: Float
        let wattsOut: Float
        let battery: Float
        let percent: UInt8
        let apps: [String: Float]
    }

    private static func loadFiles(in dir: URL, since cutoff: Double) -> [LoadedRow] {
        let files = ((try? FileManager.default.contentsOfDirectory(atPath: dir.path)) ?? [])
            .filter { $0.hasSuffix(".tsv") }
            .sorted()
        var rows: [LoadedRow] = []
        for file in files {
            guard let text = try? String(contentsOf: dir.appendingPathComponent(file), encoding: .utf8) else { continue }
            for line in text.split(separator: "\n") {
                let cols = line.split(separator: "\t", omittingEmptySubsequences: false)
                guard cols.count >= 5, let t = Double(cols[0]), t >= cutoff else { continue }
                var apps: [String: Float] = [:]
                if cols.count >= 6 {
                    for pair in cols[5].split(separator: ";") {
                        guard let eq = pair.lastIndex(of: "=") else { continue }
                        if let v = Float(pair[pair.index(after: eq)...]) {
                            apps[String(pair[pair.startIndex..<eq])] = v
                        }
                    }
                }
                rows.append(LoadedRow(
                    time: t,
                    wattsIn: Float(cols[1]) ?? 0,
                    wattsOut: Float(cols[2]) ?? 0,
                    battery: Float(cols[3]) ?? 0,
                    percent: UInt8(cols[4]) ?? 0,
                    apps: apps
                ))
            }
        }
        rows.sort { $0.time < $1.time }
        return rows
    }

    // MARK: - Queries

    private static func lowerBound<T: Comparable>(_ array: [T], _ value: T) -> Int {
        var lo = 0
        var hi = array.count
        while lo < hi {
            let mid = (lo + hi) / 2
            if array[mid] < value { lo = mid + 1 } else { hi = mid }
        }
        return lo
    }

    var sampleCount: Int { times.count }
    var earliest: Double? { times.first }
    var latest: Double? { times.last }

    func bundlePath(for name: String) -> String? { series[name]?.bundlePath }

    /// Watts for one app at every stored sample in a local index range (zero where it was idle).
    private func forEachSample(name: String, from lo: Int, to hi: Int, _ body: (Int, Double) -> Void) {
        guard lo < hi else { return }
        if name == Self.totalKey {
            for i in lo..<hi { body(i, Double(sysOut[i])) }
            return
        }
        guard let s = series[name] else {
            for i in lo..<hi { body(i, 0) }
            return
        }
        var k = Self.lowerBound(s.indices, Int32(base + lo))
        for i in lo..<hi {
            let global = Int32(base + i)
            if k < s.indices.count, s.indices[k] == global {
                body(i, Double(s.values[k]))
                k += 1
            } else {
                body(i, 0)
            }
        }
    }

    func buckets(name: String, start: Double, end: Double, count: Int) -> [ChartBucket] {
        guard count > 0, end > start else { return [] }
        var out = [ChartBucket](repeating: ChartBucket(), count: count)
        let width = (end - start) / Double(count)
        for b in 0..<count { out[b].time = start + (Double(b) + 0.5) * width }
        let lo = Self.lowerBound(times, start)
        let hi = Self.lowerBound(times, end)
        forEachSample(name: name, from: lo, to: hi) { i, w in
            let b = min(count - 1, max(0, Int((times[i] - start) / width)))
            out[b].sum += w
            out[b].count += 1
            if w > out[b].peak { out[b].peak = w }
        }
        return out
    }

    func stats(name: String, start: Double, end: Double) -> SeriesStats {
        let lo = Self.lowerBound(times, start)
        let hi = Self.lowerBound(times, end)
        var sum = 0.0
        var peak = 0.0
        var joules = 0.0
        var seconds = 0.0
        var last = 0.0
        forEachSample(name: name, from: lo, to: hi) { i, w in
            let g = Double(gaps[i])
            sum += w * g
            seconds += g
            joules += w * g
            if w > peak { peak = w }
            last = w
        }
        return SeriesStats(
            average: seconds > 0 ? sum / seconds : 0,
            peak: peak,
            wattHours: joules / 3600.0,
            latest: last
        )
    }

    /// Now (about 15 s), 2-minute and 1-hour averages for every series in the store.
    private func allRates() -> [AppRate] {
        guard let end = times.last else { return [] }
        let hi = times.count
        let recentLo = Self.lowerBound(times, end - 14)
        let twoLo = Self.lowerBound(times, end - 120)
        let hourLo = Self.lowerBound(times, end - 3600)
        let recentBase = Int32(base + recentLo)
        let twoBase = Int32(base + twoLo)
        let hourBase = Int32(base + hourLo)
        let recentSpan = Double(max(1, hi - recentLo))
        let twoSpan = Double(max(1, hi - twoLo))
        let hourSpan = Double(max(1, hi - hourLo))
        var rows: [AppRate] = []
        rows.reserveCapacity(series.count)
        for (name, s) in series {
            var hourSum = 0.0
            var twoSum = 0.0
            var recentSum = 0.0
            let k = Self.lowerBound(s.indices, hourBase)
            if k < s.values.count {
                for j in k..<s.values.count {
                    let v = Double(s.values[j])
                    let idx = s.indices[j]
                    hourSum += v
                    if idx >= twoBase { twoSum += v }
                    if idx >= recentBase { recentSum += v }
                }
            }
            rows.append(AppRate(
                name: name,
                bundlePath: s.bundlePath,
                watts: recentSum / recentSpan,
                twoMinuteAverage: twoSum / twoSpan,
                hourAverage: hourSum / hourSpan,
                dayWh: s.joules / 3600.0
            ))
        }
        return rows
    }

    /// Apps (and "System processes") ranked by their average over the last two minutes.
    func currentRates(limit: Int) -> [AppRate] {
        Array(allRates()
            .filter { !Self.isHardware($0.name) && $0.twoMinuteAverage >= 0.01 }
            .sorted { $0.twoMinuteAverage > $1.twoMinuteAverage }
            .prefix(limit))
    }

    /// Hardware rows active in the last two minutes, largest first.
    func currentHardware() -> [AppRate] {
        allRates()
            .filter { Self.isHardware($0.name) && $0.twoMinuteAverage >= 0.01 }
            .sorted { $0.twoMinuteAverage > $1.twoMinuteAverage }
    }

    /// Every app seen in the last 24 hours.
    func allApps() -> [AppRate] {
        allRates().filter { !Self.isHardware($0.name) }
    }

    /// Every hardware row seen in the last 24 hours.
    func allHardware() -> [AppRate] {
        allRates().filter { Self.isHardware($0.name) }
    }

    /// The whole-Mac row, in the same shape as an app row.
    func totalRate() -> AppRate {
        let end = times.last ?? 0
        let recent = stats(name: Self.totalKey, start: end - 14, end: end + 1)
        let two = stats(name: Self.totalKey, start: end - 120, end: end + 1)
        let hour = stats(name: Self.totalKey, start: end - 3600, end: end + 1)
        let day = stats(name: Self.totalKey, start: end - Self.window, end: end + 1)
        return AppRate(name: Self.totalKey, bundlePath: nil, watts: recent.average, twoMinuteAverage: two.average, hourAverage: hour.average, dayWh: day.wattHours)
    }

    struct PowerBucket {
        var time: Double = 0
        var wattsIn: Double = 0
        var wattsOut: Double = 0
        var battery: Double = 0
        var count: Int = 0
    }

    /// Average power in, power out and battery flow per bucket, for the live chart.
    func powerBuckets(start: Double, end: Double, count: Int) -> [PowerBucket] {
        guard count > 0, end > start else { return [] }
        var out = [PowerBucket](repeating: PowerBucket(), count: count)
        let width = (end - start) / Double(count)
        for b in 0..<count { out[b].time = start + (Double(b) + 0.5) * width }
        let lo = Self.lowerBound(times, start)
        let hi = Self.lowerBound(times, end)
        guard lo < hi else { return out }
        for i in lo..<hi {
            let b = min(count - 1, max(0, Int((times[i] - start) / width)))
            out[b].wattsIn += Double(sysIn[i])
            out[b].wattsOut += Double(sysOut[i])
            out[b].battery += Double(battery[i])
            out[b].count += 1
        }
        for b in 0..<count where out[b].count > 0 {
            let n = Double(out[b].count)
            out[b].wattsIn /= n
            out[b].wattsOut /= n
            out[b].battery /= n
        }
        return out
    }

    /// The battery level at each change within the stored day of samples.
    func levelChangePoints() -> LevelHistory {
        var out = LevelHistory()
        for i in 0..<times.count {
            let pct = Int(percent[i])
            let onAC = sysIn[i] > 0.5
            if let lastP = out.p.last, let lastA = out.a.last, let lastT = out.t.last,
               lastP == pct, lastA == onAC, times[i] - lastT < 600 { continue }
            out.append(time: times[i], percent: pct, onAC: onAC)
        }
        return out
    }

    // MARK: - Export

    func systemCSV() -> String {
        let f = ISO8601DateFormatter()
        f.timeZone = .current
        var out = "time,watts_in,watts_out,battery_watts,battery_percent\n"
        out.reserveCapacity(times.count * 48)
        for i in 0..<times.count {
            out += "\(f.string(from: Date(timeIntervalSince1970: times[i]))),"
            out += String(format: "%.2f,%.2f,%.2f,%d\n", sysIn[i], sysOut[i], battery[i], Int(percent[i]))
        }
        return out
    }

    func appCSV(name: String) -> String {
        let f = ISO8601DateFormatter()
        f.timeZone = .current
        var out = "time,app,watts\n"
        let safe = name.replacingOccurrences(of: ",", with: " ")
        forEachSample(name: name, from: 0, to: times.count) { i, w in
            out += "\(f.string(from: Date(timeIntervalSince1970: times[i]))),\(safe),"
            out += String(format: "%.3f\n", w)
        }
        return out
    }
}
