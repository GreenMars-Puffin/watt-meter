import Foundation

/// One stretch on the charger (plug-in to unplug) or on battery (unplug to plug-in).
struct ChargeSession: Codable, Identifiable, Equatable {
    enum Kind: String, Codable {
        case charge
        case drain
    }

    var kind: Kind
    var start: Date
    var end: Date
    var startPercent: Int
    var endPercent: Int
    /// Highest level reached while charging, or lowest level reached on battery.
    var extremePercent: Int
    /// When that level was first reached.
    var extremeAt: Date
    var startMAh: Double?
    var endMAh: Double?
    var reachedFull: Bool
    /// Charge actually in the pack when it reported full (mAh). A falling
    /// figure over months is the battery ageing.
    var fullMAh: Double?
    /// Energy added to the battery (charge) or taken from it (drain).
    var wattHours: Double
    var peakWatts: Double
    /// Time the Mac was awake and being measured during the session.
    var awakeSeconds: Double
    var charger: String
    /// Which remembered charger this was, when known. Can be corrected by hand.
    var chargerKey: String?
    var cycleCount: Int?
    /// Rebuilt from the macOS power log rather than measured by this app.
    var imported: Bool

    var id: Double { start.timeIntervalSince1970 }
    var isCharge: Bool { kind == .charge }
    var changePercent: Int { abs(extremePercent - startPercent) }
    var duration: TimeInterval { end.timeIntervalSince(start) }
    var isWorthKeeping: Bool { changePercent >= 1 || wattHours >= 0.5 }

    /// Average power while awake, when the app measured the session.
    var averageWatts: Double? {
        guard !imported, awakeSeconds > 60, wattHours > 0 else { return nil }
        return wattHours * 3600.0 / awakeSeconds
    }

    /// Percentage points per hour over the whole session, asleep or awake.
    var percentPerHour: Double? {
        guard duration > 300 else { return nil }
        return Double(changePercent) / (duration / 3600.0)
    }
}

/// A stretch of time with the lid shut. `end` is nil while it is still shut.
struct LidInterval: Codable, Equatable {
    var start: Date
    var end: Date?

    /// Overlapping or touching intervals become one, oldest first.
    static func merged(_ intervals: [LidInterval], now: Date = Date()) -> [LidInterval] {
        let sorted = intervals.sorted { $0.start < $1.start }
        var out: [LidInterval] = []
        for interval in sorted {
            guard var last = out.last else {
                out.append(interval)
                continue
            }
            let lastEnd = last.end ?? now
            if interval.start <= lastEnd.addingTimeInterval(60) {
                if last.end != nil {
                    if let end = interval.end { last.end = max(lastEnd, end) } else { last.end = nil }
                }
                out[out.count - 1] = last
            } else {
                out.append(interval)
            }
        }
        return out
    }

    /// Seconds of lid-closed time inside a window.
    static func closedSeconds(_ intervals: [LidInterval], from start: Date, to end: Date, now: Date = Date()) -> TimeInterval {
        var total: TimeInterval = 0
        for interval in intervals {
            let a = max(interval.start, start)
            let b = min(interval.end ?? now, end)
            if b > a { total += b.timeIntervalSince(a) }
        }
        return total
    }

    static func isClosed(_ intervals: [LidInterval], at date: Date, now: Date = Date()) -> Bool {
        intervals.contains { $0.start <= date && ($0.end ?? now) >= date }
    }
}

/// The battery level over time: one point whenever the level or the power
/// source changes, plus a point every ten minutes. Stored as parallel arrays.
struct LevelHistory: Codable, Equatable {
    var t: [Double] = []
    var p: [Int] = []
    var a: [Bool] = []

    var count: Int { t.count }

    mutating func append(time: Double, percent: Int, onAC: Bool) {
        t.append(time)
        p.append(percent)
        a.append(onAC)
    }

    /// Index of the first point at or after a time.
    func lowerBound(_ time: Double) -> Int {
        var lo = 0
        var hi = t.count
        while lo < hi {
            let mid = (lo + hi) / 2
            if t[mid] < time { lo = mid + 1 } else { hi = mid }
        }
        return lo
    }

    /// Both histories combined in time order, without repeated readings.
    func merged(with other: LevelHistory) -> LevelHistory {
        var all: [(Double, Int, Bool)] = []
        all.reserveCapacity(count + other.count)
        for i in 0..<count { all.append((t[i], p[i], a[i])) }
        for i in 0..<other.count { all.append((other.t[i], other.p[i], other.a[i])) }
        all.sort { $0.0 < $1.0 }
        var out = LevelHistory()
        for point in all {
            if let lastT = out.t.last, let lastP = out.p.last, let lastA = out.a.last {
                if point.0 - lastT < 1 { continue }
                if point.1 == lastP, point.2 == lastA, point.0 - lastT < 600 { continue }
            }
            out.append(time: point.0, percent: point.1, onAC: point.2)
        }
        return out
    }
}

struct BatteryLog: Codable {
    var sessions: [ChargeSession] = []
    /// The session in progress when the app last saved, so a relaunch can resume it.
    var open: ChargeSession?
    /// Times the lid was shut. Optional so older history files still load.
    var lidClosed: [LidInterval]?
}

enum ChargeHistoryImporter {
    /// Rebuilds past sessions from `pmset -g log`, which records the battery
    /// level and power source at every sleep, wake and assertion summary.
    static func importFromPowerLog(completion: @escaping ([ChargeSession]) -> Void) {
        DispatchQueue.global(qos: .utility).async {
            let sessions = parse(powerLog: runPowerLog())
            DispatchQueue.main.async { completion(sessions) }
        }
    }

    /// Rebuilds lid-closed periods from the same log: a "Clamshell Sleep" entry
    /// is the lid shutting, and macOS taking its "lidopen" activity assertion
    /// is the lid opening again.
    static func importLidIntervals(lidClosedNow: Bool, completion: @escaping ([LidInterval]) -> Void) {
        DispatchQueue.global(qos: .utility).async {
            let intervals = parseLid(powerLog: runPowerLog(), lidClosedNow: lidClosedNow)
            DispatchQueue.main.async { completion(intervals) }
        }
    }

    static func parseLid(powerLog: String, lidClosedNow: Bool) -> [LidInterval] {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd HH:mm:ss Z"
        var intervals: [LidInterval] = []
        var closedAt: Date?
        var lastDate: Date?

        powerLog.enumerateLines { line, _ in
            guard line.count > 30 else { return }
            let isClose = line.contains("due to 'Clamshell Sleep'")
            let isOpen = !isClose && line.contains("Created UserIsActive \"com.apple.powermanagement.lidopen\"")
            guard isClose || isOpen, let date = formatter.date(from: String(line.prefix(25))) else { return }
            lastDate = date
            if isClose {
                if closedAt == nil { closedAt = date }
            } else if let start = closedAt {
                intervals.append(LidInterval(start: start, end: date))
                closedAt = nil
            }
        }
        if let start = closedAt {
            // Still shut at the end of the log. If the lid is open now, the
            // opening was not logged; close the interval at the last entry.
            intervals.append(LidInterval(start: start, end: lidClosedNow ? nil : (lastDate ?? start)))
        }
        return intervals
    }

    /// Every battery level reading in the log, for the level curve. The log has
    /// one at each sleep, wake, background wake and activity summary, so this is
    /// roughly every fifteen minutes while asleep and irregular while awake.
    static func importLevels(completion: @escaping (LevelHistory) -> Void) {
        DispatchQueue.global(qos: .utility).async {
            let levels = parseLevels(powerLog: runPowerLog())
            DispatchQueue.main.async { completion(levels) }
        }
    }

    static func parseLevels(powerLog: String) -> LevelHistory {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd HH:mm:ss Z"
        guard let regex = try? NSRegularExpression(pattern: #"Using (AC|Batt|BATT) ?\(Charge: ?(\d+)%?\)"#) else { return LevelHistory() }
        var raw = LevelHistory()
        powerLog.enumerateLines { line, _ in
            guard line.count > 26, line.contains("Using ") else { return }
            let range = NSRange(line.startIndex..., in: line)
            guard let match = regex.firstMatch(in: line, range: range),
                  let sourceRange = Range(match.range(at: 1), in: line),
                  let percentRange = Range(match.range(at: 2), in: line),
                  let percent = Int(line[percentRange]),
                  let date = formatter.date(from: String(line.prefix(25))) else { return }
            raw.append(time: date.timeIntervalSince1970, percent: percent, onAC: line[sourceRange] == "AC")
        }
        return LevelHistory().merged(with: raw)
    }

    private static func runPowerLog() -> String {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/pmset")
        process.arguments = ["-g", "log"]
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice
        do { try process.run() } catch { return "" }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return String(decoding: data, as: UTF8.self)
    }

    /// The final element is the session still in progress and may show no change yet.
    static func parse(powerLog: String) -> [ChargeSession] {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd HH:mm:ss Z"
        guard let regex = try? NSRegularExpression(pattern: #"Using (AC|Batt|BATT) ?\(Charge: ?(\d+)%?\)"#) else { return [] }

        var sessions: [ChargeSession] = []
        var open: ChargeSession?

        func close() {
            defer { open = nil }
            guard let s = open, s.isWorthKeeping else { return }
            // A blip of the other kind too small to keep should not split one session in two.
            if var last = sessions.last, last.kind == s.kind, s.start.timeIntervalSince(last.end) < 1800 {
                last.end = s.end
                last.endPercent = s.endPercent
                if s.kind == .charge ? s.extremePercent > last.extremePercent : s.extremePercent < last.extremePercent {
                    last.extremePercent = s.extremePercent
                    last.extremeAt = s.extremeAt
                }
                last.reachedFull = last.reachedFull || s.reachedFull
                sessions[sessions.count - 1] = last
            } else {
                sessions.append(s)
            }
        }

        powerLog.enumerateLines { line, _ in
            guard line.count > 26, line.contains("Using ") else { return }
            let range = NSRange(line.startIndex..., in: line)
            guard let match = regex.firstMatch(in: line, range: range),
                  let sourceRange = Range(match.range(at: 1), in: line),
                  let percentRange = Range(match.range(at: 2), in: line),
                  let percent = Int(line[percentRange]),
                  let date = formatter.date(from: String(line.prefix(25))) else { return }
            let kind: ChargeSession.Kind = line[sourceRange] == "AC" ? .charge : .drain

            if var s = open, s.kind == kind {
                s.end = date
                s.endPercent = percent
                if kind == .charge ? percent > s.extremePercent : percent < s.extremePercent {
                    s.extremePercent = percent
                    s.extremeAt = date
                }
                if kind == .charge, percent >= 100 { s.reachedFull = true }
                open = s
            } else {
                // The log only has readings at sleep, wake and summaries, so the
                // first reading of the next session often shows how far the
                // previous one really got.
                if var s = open {
                    if s.kind == .charge, percent > s.extremePercent {
                        s.extremePercent = percent
                        s.extremeAt = date
                        s.endPercent = percent
                        s.end = date
                        if percent >= 100 { s.reachedFull = true }
                        open = s
                    } else if s.kind == .drain, percent < s.extremePercent {
                        s.extremePercent = percent
                        s.extremeAt = date
                        s.endPercent = percent
                        s.end = date
                        open = s
                    }
                }
                close()
                // The level at the previous reading is where this session began.
                let startPercent = percent
                var s = ChargeSession(
                    kind: kind,
                    start: date,
                    end: date,
                    startPercent: startPercent,
                    endPercent: percent,
                    extremePercent: startPercent,
                    extremeAt: date,
                    startMAh: nil,
                    endMAh: nil,
                    reachedFull: kind == .charge && percent >= 100,
                    fullMAh: nil,
                    wattHours: 0,
                    peakWatts: 0,
                    awakeSeconds: 0,
                    charger: "",
                    cycleCount: nil,
                    imported: true
                )
                if kind == .charge ? percent > startPercent : percent < startPercent {
                    s.extremePercent = percent
                }
                open = s
            }
        }
        // The last session is still under way. Keep it even if nothing has
        // changed yet, so the caller can tell when the current session began.
        if let tail = open, !tail.isWorthKeeping {
            sessions.append(tail)
        } else {
            close()
        }
        return sessions
    }
}
