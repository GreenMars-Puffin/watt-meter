import Foundation
import UserNotifications

enum Storage {
    static let directory: URL = {
        // Tests point this somewhere else so they never touch real history.
        if let override = ProcessInfo.processInfo.environment["WATTMETER_DATA_DIR"], !override.isEmpty {
            let dir = URL(fileURLWithPath: override, isDirectory: true)
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            return dir
        }
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support")
        let dir = base.appendingPathComponent("WattMeter", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }()

    static func load<T: Decodable>(_ type: T.Type, from name: String) -> T? {
        let url = directory.appendingPathComponent(name)
        guard let data = try? Data(contentsOf: url) else { return nil }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .secondsSince1970
        return try? decoder.decode(type, from: data)
    }

    static func save<T: Encodable>(_ value: T, to name: String) {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .secondsSince1970
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        guard let data = try? encoder.encode(value) else { return }
        try? data.write(to: directory.appendingPathComponent(name), options: .atomic)
    }
}

/// Totals since the charger was plugged in (or unplugged).
struct SessionStats {
    var onAC: Bool
    var start: Date
    var startPercent: Int
    var sinceLaunch: Bool
    var hardResetsAtStart: Int
    var activeSeconds: Double = 0
    var whIn: Double = 0
    var whToBattery: Double = 0
    var whFromBattery: Double = 0
    var whUsed: Double = 0
    var peakIn: Double = 0
    var peakUse: Double = 0
    var drainOnACSeconds: Double = 0
    var countedKeys: Set<String> = []
    var baselineLow: [String: Double] = [:]
    var notified: Set<String> = []

    var avgIn: Double { activeSeconds > 0 ? whIn * 3600.0 / activeSeconds : 0 }
    var avgUse: Double { activeSeconds > 0 ? whUsed * 3600.0 / activeSeconds : 0 }
}

/// What the app remembers about one charger and cable combination.
struct ChargerRecord: Codable, Equatable {
    var key: String
    var nickname: String
    var summary: String
    var firstSeen: Date
    var lastSeen: Date
    var sessions: Int
    var bestWatts: Double
    var bestWattsLowSOC: Double
    var recentPeaks: [Double]
    // Added later; optional so earlier files still load.
    var ratedWatts: Int?
    var offers: [String]?
    var cable: String?
    var negotiation: String?

    /// The name to show: the user's own, or a description of the charger.
    var displayName: String {
        if !nickname.isEmpty { return nickname }
        if let rated = ratedWatts, rated > 0 { return "\(rated) W charger" }
        return summary.isEmpty ? "Charger" : summary
    }

    /// Recent output as a share of the best this charger has delivered.
    var healthRatio: Double? {
        guard bestWatts > 5, let typical = typicalWatts else { return nil }
        return min(1, typical / bestWatts)
    }

    var healthLabel: String {
        guard let ratio = healthRatio else { return "Not enough data" }
        if ratio >= 0.9 { return "Good" }
        if ratio >= 0.7 { return "Fair" }
        return "Weak"
    }

    var typicalWatts: Double? {
        guard !recentPeaks.isEmpty else { return nil }
        let sorted = recentPeaks.sorted()
        return sorted[sorted.count / 2]
    }
}

struct HealthPoint: Codable, Identifiable, Equatable {
    var day: String
    var maxMAh: Double
    var designMAh: Double
    var cycles: Int
    var maxTempC: Double
    var id: String { day }

    var healthPercent: Double { designMAh > 0 ? maxMAh * 100.0 / designMAh : 0 }
}

struct PowerAlert: Identifiable, Equatable {
    enum Severity: Int { case info, warning, critical }
    let id: String
    let title: String
    let detail: String
    let severity: Severity
    let notify: Bool
}

struct TimeEstimate: Equatable {
    let minutes: Int
    let toFull: Bool
}

final class Notifier: NSObject, UNUserNotificationCenterDelegate {
    static let shared = Notifier()
    private var available = false

    func start() {
        guard Bundle.main.bundleIdentifier != nil else { return }
        let center = UNUserNotificationCenter.current()
        center.delegate = self
        center.requestAuthorization(options: [.alert, .sound]) { [weak self] granted, error in
            self?.available = granted
            if let error { NSLog("WattMeter: notification permission: \(error.localizedDescription)") }
        }
    }

    func send(id: String, title: String, body: String) {
        guard available else { return }
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        let request = UNNotificationRequest(identifier: "wattmeter.\(id)", content: content, trigger: nil)
        UNUserNotificationCenter.current().add(request) { error in
            if let error { NSLog("WattMeter: notification failed: \(error.localizedDescription)") }
        }
    }

    func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        willPresent notification: UNNotification,
        withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void
    ) {
        completionHandler([.banner, .list])
    }
}

/// Turns raw snapshots into session totals, estimates, alerts, charger memory and health history.
final class InsightsEngine: ObservableObject {
    static let alertsEnabledKey = "WattMeter.alertsEnabled"

    @Published private(set) var session: SessionStats?
    @Published private(set) var alerts: [PowerAlert] = []
    @Published private(set) var estimate: TimeEstimate?
    @Published private(set) var record: ChargerRecord?
    @Published private(set) var healthLog: [HealthPoint] = []
    /// Finished charge and drain sessions, oldest first.
    @Published private(set) var charges: [ChargeSession] = []
    /// The session happening now: a charge if plugged in, a drain if on battery.
    @Published private(set) var currentCharge: ChargeSession?
    /// Times the lid was shut, oldest first. The last one has no end while it is still shut.
    @Published private(set) var lidClosed: [LidInterval] = []
    /// The battery level over time. Not published itself (it changes often); views watch levelRevision.
    private(set) var levels = LevelHistory()
    @Published private(set) var levelRevision = 0
    private var levelsDirty = false
    private var lastLevelSave = Date.distantPast
    private var needsLevelBackfill = false

    private var records: [String: ChargerRecord] = [:]
    private var recordsDirty = false
    private var lastRecordSave = Date.distantPast
    private var lastHealthUpdate = Date.distantPast
    private var lastTimestamp: Date?
    private var prevResetTotal = 0
    private var recentIn: [Double] = []
    private var recentCurrent: [Double] = []
    private var currentKey: String?
    /// Bumped when charger names or assignments change, so views refresh.
    @Published private(set) var chargerRevision = 0
    private var pendingOpenCharge: ChargeSession?
    private var lastChargeSave = Date.distantPast
    private var importingCharges = false

    private static let dayFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd"
        return f
    }()

    init() {
        records = Storage.load([String: ChargerRecord].self, from: "chargers.json") ?? [:]
        healthLog = Storage.load([HealthPoint].self, from: "health.json") ?? []
        if let stored = Storage.load(LevelHistory.self, from: "level-history.json") {
            levels = stored
        } else {
            // First run: seed the level curve from the macOS power log.
            needsLevelBackfill = true
            ChargeHistoryImporter.importLevels { [weak self] imported in
                guard let self else { return }
                self.levels = self.levels.merged(with: imported)
                self.levelRevision += 1
                self.saveLevels()
            }
        }
        if let log = Storage.load(BatteryLog.self, from: "battery-history.json") {
            charges = log.sessions
            pendingOpenCharge = log.open
            lidClosed = log.lidClosed ?? []
        } else {
            // First run: seed the history from the macOS power log. Nothing is
            // saved until it finishes, so an early quit retries the import.
            importingCharges = true
            ChargeHistoryImporter.importFromPowerLog { [weak self] imported in
                guard let self else { return }
                self.importingCharges = false
                var imported = imported
                // Anything the log shows from before this app started measuring is history.
                let firstMeasured = (self.charges.first?.start ?? self.currentCharge?.start ?? Date()).addingTimeInterval(-60)
                // The log's last session is the one still under way: use its real
                // starting point for the session being measured now.
                if let last = imported.last {
                    if var current = self.currentCharge, last.kind == current.kind {
                        current.start = last.start
                        current.startPercent = last.startPercent
                        if current.isCharge ? last.extremePercent > current.extremePercent : last.extremePercent < current.extremePercent {
                            current.extremePercent = last.extremePercent
                            current.extremeAt = last.extremeAt
                        }
                        self.currentCharge = current
                        imported.removeLast()
                    } else if !last.isWorthKeeping {
                        imported.removeLast()
                    }
                }
                self.charges = imported.filter { $0.end < firstMeasured } + self.charges
                self.saveCharges()
            }
        }
    }

    var alertsEnabled: Bool {
        UserDefaults.standard.object(forKey: Self.alertsEnabledKey) as? Bool ?? true
    }

    func flush() {
        saveCharges()
        if levelsDirty { saveLevels() }
        finishSession()
        if recordsDirty {
            Storage.save(records, to: "chargers.json")
            recordsDirty = false
        }
    }

    func setNickname(_ name: String) {
        guard let key = currentKey else { return }
        rename(chargerKey: key, to: name)
    }

    /// Every remembered charger, most recently used first.
    var allChargers: [ChargerRecord] {
        records.values.sorted { $0.lastSeen > $1.lastSeen }
    }

    var currentChargerKey: String? { currentKey }

    func charger(forKey key: String) -> ChargerRecord? { records[key] }

    /// Renames a charger and relabels the charges recorded against it.
    func rename(chargerKey key: String, to name: String) {
        guard var r = records[key] else { return }
        r.nickname = name.trimmingCharacters(in: .whitespacesAndNewlines)
        records[key] = r
        if currentKey == key { record = r }
        for i in charges.indices where charges[i].chargerKey == key {
            charges[i].charger = r.displayName
        }
        if var current = currentCharge, current.chargerKey == key {
            current.charger = r.displayName
            currentCharge = current
        }
        Storage.save(records, to: "chargers.json")
        saveCharges()
        chargerRevision += 1
    }

    /// Removes a charger's record. Its charges stay in the history, unassigned.
    func forget(chargerKey key: String) {
        guard key != currentKey else { return }
        records[key] = nil
        for i in charges.indices where charges[i].chargerKey == key {
            charges[i].chargerKey = nil
        }
        Storage.save(records, to: "chargers.json")
        saveCharges()
        chargerRevision += 1
    }

    /// Records which charger a past charge used, or clears it with nil.
    func assign(sessionID: Double, toChargerKey key: String?) {
        let name = key.flatMap { records[$0]?.displayName } ?? ""
        if let i = charges.firstIndex(where: { $0.id == sessionID }) {
            charges[i].chargerKey = key
            charges[i].charger = name
        } else if var current = currentCharge, current.id == sessionID {
            current.chargerKey = key
            current.charger = name
            currentCharge = current
        }
        saveCharges()
        chargerRevision += 1
    }

    /// Charges recorded against one charger, newest first.
    func charges(forChargerKey key: String) -> [ChargeSession] {
        let all = charges + (currentCharge.map { [$0] } ?? [])
        return all.filter { $0.isCharge && $0.chargerKey == key }.reversed()
    }

    /// Charges with no charger recorded, newest first.
    var unassignedCharges: [ChargeSession] {
        charges.filter { $0.isCharge && $0.chargerKey == nil }.reversed()
    }

    // MARK: - Ingest

    func ingest(_ snap: PowerSnapshot) {
        let now = snap.timestamp
        var dt = lastTimestamp.map { now.timeIntervalSince($0) } ?? 0
        if dt < 0 || dt > 10 { dt = 0 } // skip sleep gaps
        lastTimestamp = now

        if session == nil || session?.onAC != snap.externalConnected {
            let first = session == nil
            finishSession()
            closeCharge()
            openCharge(snap: snap, now: now)
            session = SessionStats(
                onAC: snap.externalConnected,
                start: now,
                startPercent: snap.batteryPercent,
                sinceLaunch: first,
                hardResetsAtStart: first ? snap.hardResetTotal : prevResetTotal
            )
            recentIn.removeAll()
            recentCurrent.removeAll()
            currentKey = nil
            record = nil
        }
        prevResetTotal = snap.hardResetTotal
        trackLid(closed: snap.lidClosed, now: now)
        trackLevel(snap: snap, now: now)

        guard var s = session, !snap.settling else { return }
        let hours = dt / 3600.0
        s.activeSeconds += dt
        s.whIn += snap.wattsIn * hours
        s.whUsed += snap.wattsOut * hours
        if snap.batteryWatts > 0 { s.whToBattery += snap.batteryWatts * hours }
        if snap.batteryWatts < 0 { s.whFromBattery += -snap.batteryWatts * hours }
        s.peakUse = max(s.peakUse, snap.wattsOut)
        if snap.flowState == .drainingOnAC { s.drainOnACSeconds += dt } else { s.drainOnACSeconds = 0 }

        recentIn.append(snap.wattsIn)
        if recentIn.count > 5 { recentIn.removeFirst() }
        let sustainedIn = recentIn.reduce(0, +) / Double(max(1, recentIn.count))
        if recentIn.count >= 3 { s.peakIn = max(s.peakIn, sustainedIn) }

        recentCurrent.append(snap.batteryCurrentA)
        if recentCurrent.count > 150 { recentCurrent.removeFirst() }

        let age = now.timeIntervalSince(s.start)

        // Charger memory: wait for negotiation to settle before binding a record.
        if snap.externalConnected, age >= 8, !snap.charger.fingerprint.isEmpty {
            let key = snap.charger.fingerprint + "||" + (snap.charger.cable?.fingerprint ?? "none")
            var r = records[key] ?? ChargerRecord(
                key: key,
                nickname: "",
                summary: "",
                firstSeen: now,
                lastSeen: now,
                sessions: 0,
                bestWatts: 0,
                bestWattsLowSOC: 0,
                recentPeaks: []
            )
            if !s.countedKeys.contains(key) {
                s.countedKeys.insert(key)
                s.baselineLow[key] = r.bestWattsLowSOC
                // Relaunching the app while plugged in is not a new plug-in.
                if !(s.sinceLaunch && r.sessions > 0) { r.sessions += 1 }
                recordsDirty = true
            }
            r.summary = "\(snap.charger.ratedWatts) W · \(snap.charger.negotiationLabel)"
            r.ratedWatts = snap.charger.ratedWatts
            r.negotiation = snap.charger.negotiationLabel
            r.offers = snap.charger.options.map { String(format: "%.0f V · %.2f A · %.0f W", $0.voltageV, $0.maxCurrentA, $0.maxPowerW) }
            if let cable = snap.charger.cable {
                r.cable = cable.hasEMarker
                    ? String(format: "%@, %.0f A, up to %d W", cable.typeDescription, cable.maxCurrentA, cable.maxPowerW)
                    : "No identification chip (3 A, up to 60 W)"
            }
            r.lastSeen = now
            if recentIn.count >= 3 {
                if sustainedIn > r.bestWatts + 0.2 { r.bestWatts = sustainedIn; recordsDirty = true }
                if snap.batteryPercent < 70, snap.batteryWatts > 1, sustainedIn > r.bestWattsLowSOC + 0.2 {
                    r.bestWattsLowSOC = sustainedIn
                    recordsDirty = true
                }
            }
            records[key] = r
            currentKey = key
            if record != r { record = r }
        }

        estimate = Self.makeEstimate(snap: snap, currents: recentCurrent)

        let newAlerts = buildAlerts(snap: snap, session: s, age: age)
        for alert in newAlerts where alert.notify && !s.notified.contains(alert.id) {
            s.notified.insert(alert.id)
            if alertsEnabled { Notifier.shared.send(id: alert.id, title: alert.title, body: alert.detail) }
        }
        if newAlerts != alerts { alerts = newAlerts }

        session = s
        updateCharge(snap: snap, now: now, seconds: dt)

        if recordsDirty, now.timeIntervalSince(lastRecordSave) > 60 {
            Storage.save(records, to: "chargers.json")
            recordsDirty = false
            lastRecordSave = now
        }

        if now.timeIntervalSince(lastHealthUpdate) > 300 {
            lastHealthUpdate = now
            updateHealth(snap: snap, now: now)
        }
    }

    // MARK: - Level history

    private func trackLevel(snap: PowerSnapshot, now: Date) {
        guard snap.rawMaxMAh > 0 || snap.batteryPercent > 0 else { return }
        let time = now.timeIntervalSince1970
        if let lastT = levels.t.last, let lastP = levels.p.last, let lastA = levels.a.last {
            let changed = lastP != snap.batteryPercent || lastA != snap.externalConnected
            guard changed || time - lastT >= 600 else { return }
            guard time > lastT else { return }
        }
        levels.append(time: time, percent: snap.batteryPercent, onAC: snap.externalConnected)
        levelsDirty = true
        levelRevision += 1
        if now.timeIntervalSince(lastLevelSave) > 300 {
            saveLevels()
        }
    }

    /// Adds the fine-grained readings the app already holds for the last day.
    /// Only needed once, when the level history is first created.
    func backfillLevels(_ recent: LevelHistory) {
        guard needsLevelBackfill, recent.count > 0 else { return }
        needsLevelBackfill = false
        levels = levels.merged(with: recent)
        levelRevision += 1
        saveLevels()
    }

    private func saveLevels() {
        lastLevelSave = Date()
        levelsDirty = false
        // Keep two years.
        let cutoff = Date().timeIntervalSince1970 - 2 * 365 * 86_400
        let drop = levels.lowerBound(cutoff)
        if drop > 0 {
            levels.t.removeFirst(drop)
            levels.p.removeFirst(drop)
            levels.a.removeFirst(drop)
        }
        Storage.save(levels, to: "level-history.json")
    }

    // MARK: - Lid history

    private var lidRefreshRunning = false

    private func trackLid(closed: Bool, now: Date) {
        let openIndex = lidClosed.lastIndex { $0.end == nil }
        if closed, openIndex == nil {
            lidClosed.append(LidInterval(start: now, end: nil))
        } else if !closed, let index = openIndex {
            lidClosed[index].end = now
            lidClosed = LidInterval.merged(lidClosed, now: now)
        }
    }

    /// Fills in lid closes and opens that happened while the Mac was asleep,
    /// from the macOS power log. Called at launch and after each wake.
    func refreshLidFromLog() {
        guard !lidRefreshRunning else { return }
        lidRefreshRunning = true
        let closedNow = PowerMonitor.readLidClosed()
        ChargeHistoryImporter.importLidIntervals(lidClosedNow: closedNow) { [weak self] imported in
            guard let self else { return }
            self.lidRefreshRunning = false
            let merged = LidInterval.merged(self.lidClosed + imported)
            if merged != self.lidClosed {
                self.lidClosed = merged
                self.saveCharges()
            }
        }
    }

    // MARK: - Charge and drain history

    private func openCharge(snap: PowerSnapshot, now: Date) {
        let kind: ChargeSession.Kind = snap.externalConnected ? .charge : .drain
        // Relaunching the app mid-session should continue the same session.
        if let pending = pendingOpenCharge {
            pendingOpenCharge = nil
            let recent = now.timeIntervalSince(pending.end) < 600
            let consistent = abs(snap.batteryPercent - pending.endPercent) <= 3
            if pending.kind == kind && recent && consistent {
                currentCharge = pending
                return
            }
            if pending.isWorthKeeping { charges.append(pending) }
        }
        currentCharge = ChargeSession(
            kind: kind,
            start: now,
            end: now,
            startPercent: snap.batteryPercent,
            endPercent: snap.batteryPercent,
            extremePercent: snap.batteryPercent,
            extremeAt: now,
            startMAh: snap.rawCurrentMAh > 0 ? snap.rawCurrentMAh : nil,
            endMAh: snap.rawCurrentMAh > 0 ? snap.rawCurrentMAh : nil,
            reachedFull: false,
            fullMAh: nil,
            wattHours: 0,
            peakWatts: 0,
            awakeSeconds: 0,
            charger: "",
            cycleCount: snap.cycleCount,
            imported: false
        )
    }

    private func updateCharge(snap: PowerSnapshot, now: Date, seconds: Double) {
        guard var c = currentCharge, c.isCharge == snap.externalConnected else { return }
        c.end = now
        c.endPercent = snap.batteryPercent
        c.awakeSeconds += seconds
        if snap.rawCurrentMAh > 0 { c.endMAh = snap.rawCurrentMAh }
        c.cycleCount = snap.cycleCount

        if c.isCharge {
            if snap.batteryPercent > c.extremePercent {
                c.extremePercent = snap.batteryPercent
                c.extremeAt = now
            }
            if snap.batteryWatts > 0 { c.wattHours += snap.batteryWatts * seconds / 3600.0 }
            c.peakWatts = max(c.peakWatts, session?.peakIn ?? 0)
            if let key = currentKey, let r = records[key] {
                c.chargerKey = key
                c.charger = r.displayName
            } else if snap.charger.ratedWatts > 0, c.chargerKey == nil {
                c.charger = "\(snap.charger.ratedWatts) W"
            }
            if snap.fullyCharged || snap.batteryPercent >= 100 {
                c.reachedFull = true
                if snap.rawCurrentMAh > 0 { c.fullMAh = max(c.fullMAh ?? 0, snap.rawCurrentMAh) }
            }
        } else {
            if snap.batteryPercent < c.extremePercent {
                c.extremePercent = snap.batteryPercent
                c.extremeAt = now
            }
            if snap.batteryWatts < 0 { c.wattHours += -snap.batteryWatts * seconds / 3600.0 }
            c.peakWatts = max(c.peakWatts, snap.wattsOut)
        }
        currentCharge = c
        if now.timeIntervalSince(lastChargeSave) > 60 {
            saveCharges()
        }
    }

    private func closeCharge() {
        guard let c = currentCharge else { return }
        currentCharge = nil
        if c.isWorthKeeping {
            charges.append(c)
            if charges.count > 3000 { charges.removeFirst(charges.count - 3000) }
        }
        saveCharges()
    }

    private func saveCharges() {
        lastChargeSave = Date()
        guard !importingCharges else { return }
        Storage.save(BatteryLog(sessions: charges, open: currentCharge, lidClosed: lidClosed), to: "battery-history.json")
    }

    private func finishSession() {
        guard let s = session, s.onAC, let key = currentKey, var r = records[key] else { return }
        if s.peakIn > 1, s.activeSeconds > 60 {
            r.recentPeaks.append(s.peakIn)
            if r.recentPeaks.count > 20 { r.recentPeaks.removeFirst(r.recentPeaks.count - 20) }
            records[key] = r
            recordsDirty = true
        }
    }

    // MARK: - Estimates

    /// Time to full from the measured charge rate, allowing for the slow-down past 80%.
    static func makeEstimate(snap: PowerSnapshot, currents: [Double]) -> TimeEstimate? {
        guard snap.rawMaxMAh > 0, snap.rawCurrentMAh > 0, !currents.isEmpty else { return nil }

        if snap.batteryWatts > 0.4 {
            let recent = currents.suffix(30)
            let currentMA = recent.reduce(0, +) / Double(recent.count) * 1000.0
            guard currentMA > 20 else { return nil }
            let full = snap.rawMaxMAh
            let now = min(snap.rawCurrentMAh, full)
            let knee = 0.8 * full
            let endMA = 0.05 * full
            var hours = 0.0

            func taper(charge: Double, from startMA: Double) -> Double {
                guard charge > 0 else { return 0 }
                if startMA > endMA * 1.05 {
                    return charge / (startMA - endMA) * log(startMA / endMA)
                }
                return charge / max(startMA, 1)
            }

            if now < knee {
                hours += (knee - now) / currentMA
                hours += taper(charge: full - knee, from: currentMA)
            } else {
                hours += taper(charge: full - now, from: currentMA)
            }
            let minutes = Int((hours * 60).rounded())
            guard minutes > 0, minutes < 24 * 60 else { return nil }
            return TimeEstimate(minutes: minutes, toFull: true)
        }

        if snap.batteryWatts < -0.4 {
            let currentMA = -(currents.reduce(0, +) / Double(currents.count)) * 1000.0
            guard currentMA > 20 else { return nil }
            let minutes = Int((snap.rawCurrentMAh / currentMA * 60).rounded())
            guard minutes > 0, minutes < 72 * 60 else { return nil }
            return TimeEstimate(minutes: minutes, toFull: false)
        }
        return nil
    }

    // MARK: - Alerts

    private func buildAlerts(snap: PowerSnapshot, session s: SessionStats, age: TimeInterval) -> [PowerAlert] {
        var out: [PowerAlert] = []
        let resets = max(0, snap.hardResetTotal - s.hardResetsAtStart)

        if s.onAC, age >= 10, snap.charger.isFallback {
            let detail: String
            if resets > 0 {
                detail = "Power Delivery negotiation failed (\(resets) reset\(resets == 1 ? "" : "s")). Limited to \(snap.charger.ratedWatts) W. Reseat the cable or unplug the charger from the wall for 30 seconds."
            } else {
                detail = "No Power Delivery contract, so this source is limited to \(snap.charger.ratedWatts) W. If it is a laptop charger, reseat the cable or power-cycle the charger."
            }
            out.append(PowerAlert(id: "fallback", title: "Charging at 5 V only", detail: detail, severity: .critical, notify: true))
        } else if s.onAC, resets >= 3 {
            out.append(PowerAlert(
                id: "resets",
                title: "Negotiation retried \(resets) times",
                detail: "The charger connected, but only after \(resets) resets. The cable or plug contact may be marginal.",
                severity: .info,
                notify: false
            ))
        }

        if s.drainOnACSeconds >= 60 {
            out.append(PowerAlert(
                id: "drain-on-ac",
                title: "Plugged in but still draining",
                detail: String(format: "The Mac is using %.0f W and the charger is supplying %.0f W.", snap.wattsOut, snap.wattsIn),
                severity: .warning,
                notify: true
            ))
        }

        if let key = currentKey, let baseline = s.baselineLow[key], baseline > 10, age >= 90,
           snap.batteryPercent < 70, snap.isCharging || snap.flowState == .drainingOnAC,
           s.peakIn < 0.6 * baseline {
            out.append(PowerAlert(
                id: "underperforming",
                title: "Charger is below its usual output",
                detail: String(format: "This charger and cable have delivered %.0f W before; the best this session is %.0f W.", baseline, s.peakIn),
                severity: .warning,
                notify: true
            ))
        }

        if let temp = snap.temperatureC, snap.batteryWatts > 1 {
            if temp >= 41 {
                out.append(PowerAlert(
                    id: "hot",
                    title: "Battery is hot while charging",
                    detail: String(format: "Battery temperature is %.1f °C. Heat while charging is what ages a battery fastest; move the Mac somewhere cooler or off soft surfaces.", temp),
                    severity: .warning,
                    notify: true
                ))
            } else if temp >= 38 {
                out.append(PowerAlert(
                    id: "warm",
                    title: "Battery is warm while charging",
                    detail: String(format: "Battery temperature is %.1f °C.", temp),
                    severity: .info,
                    notify: false
                ))
            }
        }
        return out
    }

    // MARK: - Health history

    private func updateHealth(snap: PowerSnapshot, now: Date) {
        guard snap.rawMaxMAh > 0 else { return }
        let day = Self.dayFormatter.string(from: now)
        let temp = snap.temperatureC ?? 0
        var log = healthLog
        if let last = log.last, last.day == day {
            var p = last
            p.maxMAh = snap.rawMaxMAh
            p.designMAh = snap.designMAh
            p.cycles = snap.cycleCount
            p.maxTempC = max(p.maxTempC, temp)
            log[log.count - 1] = p
        } else {
            log.append(HealthPoint(day: day, maxMAh: snap.rawMaxMAh, designMAh: snap.designMAh, cycles: snap.cycleCount, maxTempC: temp))
        }
        if log.count > 1500 { log.removeFirst(log.count - 1500) }
        if log != healthLog {
            healthLog = log
            Storage.save(log, to: "health.json")
        }
    }
}
