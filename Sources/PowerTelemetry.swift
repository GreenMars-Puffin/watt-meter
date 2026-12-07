import Foundation
import IOKit
import IOKit.ps

enum PowerFlowState: Equatable {
    case charging            // External power > system load; battery gaining charge
    case drainingOnBattery   // Unplugged; battery powering system
    case drainingOnAC        // Plugged in, but system load > adapter power; battery still draining
    case holdingOnAC         // Plugged in; net battery flow near zero (full or charge-limited)

    var label: String {
        switch self {
        case .charging: return "Charging"
        case .drainingOnBattery: return "Draining"
        case .drainingOnAC: return "Draining on AC"
        case .holdingOnAC: return "On AC · Holding"
        }
    }

    var isDraining: Bool {
        self == .drainingOnBattery || self == .drainingOnAC
    }
}

struct PowerSample: Identifiable {
    let id = UUID()
    let timestamp: Date
    let wattsIn: Double
    let wattsOut: Double
    let batteryWatts: Double
}

struct PowerSnapshot {
    let timestamp: Date
    let batteryPercent: Int
    let externalConnected: Bool
    let isCharging: Bool
    let fullyCharged: Bool

    let wattsIn: Double          // Power coming in from adapter (W)
    let wattsOut: Double         // System load / consumption (W)
    let batteryWatts: Double     // Net battery flow (W): >0 charging, <0 draining

    let adapterRatedWatts: Int
    let adapterVoltageV: Double
    let adapterCurrentA: Double
    let adapterDescription: String

    let batteryVoltageV: Double
    let batteryCurrentA: Double
    let timeRemainingMinutes: Int? // Time to full if charging, time to empty if draining
    let cycleCount: Int
    let healthPercent: Int
    let temperatureC: Double?

    let rawCurrentMAh: Double    // Charge in the pack right now (mAh)
    let rawMaxMAh: Double        // Present full-charge capacity (mAh)
    let designMAh: Double        // Capacity when new (mAh)
    let hardResetTotal: Int      // USB-PD hard resets across all ports since boot
    let charger: ChargerInfo
    /// True just after plugging or unplugging, while macOS is still reporting
    /// figures from before the change. Power values are zeroed until it catches up.
    /// Only happens when the live sensors are unavailable.
    let settling: Bool
    /// The once-a-minute adapter voltage and current are from before a plug change.
    let telemetryStale: Bool
    /// Whole-Mac figures come from the live sensors rather than the battery driver.
    let isLive: Bool
    let backlightWatts: Double?
    let storageWatts: Double?
    let lidClosed: Bool

    /// Voltage lost between the charger's promised output and the Mac's input.
    var lineDropV: Double? {
        guard externalConnected, !telemetryStale, adapterCurrentA >= 1.0, adapterVoltageV > 0,
              let nominal = charger.selected?.voltageV else { return nil }
        return nominal - adapterVoltageV
    }

    var lineLossW: Double? {
        lineDropV.map { max(0, $0) * adapterCurrentA }
    }

    var flowState: PowerFlowState {
        if batteryWatts > 0.4 {
            return .charging
        } else if batteryWatts < -0.4 {
            return externalConnected ? .drainingOnAC : .drainingOnBattery
        } else {
            return externalConnected ? .holdingOnAC : .drainingOnBattery
        }
    }

    var isSlowChargerOnMBP: Bool {
        externalConnected && adapterRatedWatts > 0 && adapterRatedWatts < 70
    }

    static let empty = PowerSnapshot(
        timestamp: Date(),
        batteryPercent: 0,
        externalConnected: false,
        isCharging: false,
        fullyCharged: false,
        wattsIn: 0,
        wattsOut: 0,
        batteryWatts: 0,
        adapterRatedWatts: 0,
        adapterVoltageV: 0,
        adapterCurrentA: 0,
        adapterDescription: "",
        batteryVoltageV: 0,
        batteryCurrentA: 0,
        timeRemainingMinutes: nil,
        cycleCount: 0,
        healthPercent: 100,
        temperatureC: nil,
        rawCurrentMAh: 0,
        rawMaxMAh: 0,
        designMAh: 0,
        hardResetTotal: 0,
        charger: .none,
        settling: false,
        telemetryStale: false,
        isLive: false,
        backlightWatts: nil,
        storageWatts: nil,
        lidClosed: false
    )
}

final class PowerMonitor: ObservableObject {
    @Published private(set) var snapshot: PowerSnapshot = .empty
    @Published private(set) var history: [PowerSample] = []

    var onUpdate: ((PowerSnapshot) -> Void)?
    let insights = InsightsEngine()

    private var timer: Timer?
    private var powerSourceRunLoopSource: CFRunLoopSource?
    private let maxHistoryCount = 120 // ~4 minutes at 2s intervals

    func start() {
        refresh()

        timer?.invalidate()
        timer = Timer.scheduledTimer(withTimeInterval: 2.0, repeats: true) { [weak self] _ in
            self?.refresh()
        }
        if let timer {
            RunLoop.main.add(timer, forMode: .common)
        }

        // Immediate notification on plug/unplug or power source transitions
        let context = Unmanaged.passUnretained(self).toOpaque()
        if let source = IOPSNotificationCreateRunLoopSource({ ctx in
            guard let ctx else { return }
            let monitor = Unmanaged<PowerMonitor>.fromOpaque(ctx).takeUnretainedValue()
            DispatchQueue.main.async {
                monitor.refreshFromNotification()
            }
        }, context)?.takeRetainedValue() {
            CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
            powerSourceRunLoopSource = source
        }
    }

    func stop() {
        timer?.invalidate()
        timer = nil
        if let source = powerSourceRunLoopSource {
            CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes)
            powerSourceRunLoopSource = nil
        }
    }

    private var lastRefresh = Date.distantPast
    private var notificationRefreshPending = false

    /// The system can post power-source notifications in bursts (many per
    /// second on some Macs while charging). Act on at most one per second.
    func refreshFromNotification() {
        let since = Date().timeIntervalSince(lastRefresh)
        if since >= 1.0 {
            refresh()
        } else if !notificationRefreshPending {
            notificationRefreshPending = true
            DispatchQueue.main.asyncAfter(deadline: .now() + (1.0 - since)) { [weak self] in
                self?.notificationRefreshPending = false
                self?.refresh()
            }
        }
    }

    func refresh() {
        lastRefresh = Date()
        guard let next = Self.readSnapshot() else { return }
        snapshot = next
        insights.ingest(next)

        let sample = PowerSample(
            timestamp: next.timestamp,
            wattsIn: next.wattsIn,
            wattsOut: next.wattsOut,
            batteryWatts: next.batteryWatts
        )
        history.append(sample)
        if history.count > maxHistoryCount {
            history.removeFirst(history.count - maxHistoryCount)
        }

        onUpdate?(next)
    }

    private static func signedInt64(from value: Any?) -> Int64? {
        guard let num = value as? NSNumber else { return nil }
        return Int64(bitPattern: num.uint64Value)
    }

    private static func unsignedInt64(from value: Any?) -> UInt64? {
        guard let num = value as? NSNumber else { return nil }
        return num.uint64Value
    }

    /// The power-management root reports whether the lid is shut.
    static func readLidClosed() -> Bool {
        let root = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("IOPMrootDomain"))
        guard root != 0 else { return false }
        defer { IOObjectRelease(root) }
        let value = IORegistryEntryCreateCFProperty(root, "AppleClamshellState" as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue()
        return (value as? NSNumber)?.boolValue ?? false
    }

    private static var lastAdapterSignature: String?
    private static var staleUpdateTime: Int?

    static func readSnapshot() -> PowerSnapshot? {
        let matching = IOServiceMatching("AppleSmartBattery")
        let service = IOServiceGetMatchingService(kIOMainPortDefault, matching)
        guard service != 0 else { return nil }
        defer { IOObjectRelease(service) }

        var propsRef: Unmanaged<CFMutableDictionary>?
        let kr = IORegistryEntryCreateCFProperties(service, &propsRef, kCFAllocatorDefault, 0)
        guard kr == KERN_SUCCESS, let props = propsRef?.takeRetainedValue() as? [String: Any] else {
            return nil
        }

        let currentCapacity = (props["CurrentCapacity"] as? NSNumber)?.intValue ?? 0
        let maxCapacity = max(1, (props["MaxCapacity"] as? NSNumber)?.intValue ?? 100)
        let batteryPercent = min(100, max(0, Int(round(Double(currentCapacity) * 100.0 / Double(maxCapacity)))))

        let externalConnected = (props["ExternalConnected"] as? NSNumber)?.boolValue ?? false
        let isCharging = (props["IsCharging"] as? NSNumber)?.boolValue ?? false
        let fullyCharged = (props["FullyCharged"] as? NSNumber)?.boolValue ?? false

        let battVoltageMv = Double((props["Voltage"] as? NSNumber)?.intValue ?? 0)
        let instAmpMa = Double(signedInt64(from: props["InstantAmperage"]) ?? signedInt64(from: props["Amperage"]) ?? 0)
        let battVoltageV = battVoltageMv / 1000.0
        let battCurrentA = instAmpMa / 1000.0
        let vaBatteryWatts = (battVoltageMv * instAmpMa) / 1_000_000.0

        let telemetry = props["PowerTelemetryData"] as? [String: Any] ?? [:]
        let rawSysInMw = Double(unsignedInt64(from: telemetry["SystemPowerIn"]) ?? 0)
        let rawSysLoadMw = Double(unsignedInt64(from: telemetry["SystemLoad"]) ?? 0)
        let rawBattPwrMw = signedInt64(from: telemetry["BatteryPower"]).map { Double($0) }

        let sysVinMv = Double(unsignedInt64(from: telemetry["SystemVoltageIn"]) ?? 0)
        let sysIinMa = Double(unsignedInt64(from: telemetry["SystemCurrentIn"]) ?? 0)

        var wattsIn = externalConnected ? (rawSysInMw / 1000.0) : 0.0
        if wattsIn < 0.05 { wattsIn = 0.0 }

        // Net battery flow comes from the fuel gauge (volts x amps). The telemetry
        // BatteryPower field reads negative while the battery is charging on some
        // Macs, which inflated SystemLoad (= SystemPowerIn - BatteryPower).
        let hasGauge = battVoltageMv > 0
        var batteryWatts = hasGauge ? vaBatteryWatts : (rawBattPwrMw ?? 0.0) / 1000.0

        if !externalConnected {
            wattsIn = 0.0
            if batteryWatts > 0 { batteryWatts = -batteryWatts }
        }

        // System load is whatever comes in and does not go into the battery.
        var wattsOut = max(0.0, wattsIn - batteryWatts)
        if !hasGauge && rawSysLoadMw > 0 {
            wattsOut = rawSysLoadMw / 1000.0
        }

        let adapterDetails = props["AdapterDetails"] as? [String: Any] ?? [:]

        // macOS refreshes the power figures about once a minute, but reports a
        // plug or unplug at once. Until the figures catch up they describe the
        // previous state, so do not show or record them.
        let updateTime = (props["UpdateTime"] as? NSNumber)?.intValue ?? 0
        let nominalMv = Double((adapterDetails["AdapterVoltage"] as? NSNumber)?.intValue ?? 0)
        let ratedW = Double((adapterDetails["Watts"] as? NSNumber)?.intValue ?? 0)
        let signature = "\(externalConnected)|\(Int(ratedW))|\(Int(nominalMv))"
        if let last = lastAdapterSignature, last != signature {
            staleUpdateTime = updateTime
        }
        lastAdapterSignature = signature
        if let stale = staleUpdateTime, stale != updateTime {
            staleUpdateTime = nil
        }
        var settling = staleUpdateTime != nil
        if externalConnected {
            if nominalMv > 0, sysVinMv > 0, abs(sysVinMv - nominalMv) > 0.25 * nominalMv { settling = true }
            if ratedW > 0, wattsIn > ratedW * 1.15 + 1 { settling = true }
        } else if vaBatteryWatts > 0.5 {
            settling = true // unplugged, but the gauge still shows the old charge current
        }
        let telemetryStale = settling

        // Prefer the live sensors: they update every reading, so nothing is stale.
        let live = SMCReader.shared.readPower()
        var liveBatteryV: Double?
        var liveBatteryA: Double?
        if let live {
            settling = false
            wattsOut = live.systemWatts
            if externalConnected {
                if let adapter = live.adapterWatts { wattsIn = adapter < 0.05 ? 0 : adapter }
                else if telemetryStale { wattsIn = 0 }
            } else {
                wattsIn = 0
            }
            if let ma = live.batteryMilliamps, let mv = live.batteryMillivolts, mv > 0 {
                batteryWatts = ma * mv / 1_000_000.0
                liveBatteryV = mv / 1000.0
                liveBatteryA = ma / 1000.0
            } else {
                batteryWatts = wattsIn - wattsOut
            }
        } else if settling {
            wattsIn = 0
            batteryWatts = 0
            wattsOut = 0
        }
        let adapterRatedWatts = externalConnected ? ((adapterDetails["Watts"] as? NSNumber)?.intValue ?? 0) : 0
        let adapterDesc = externalConnected ? ((adapterDetails["Description"] as? String) ?? "USB-C PD") : "Unplugged"

        let adapterVoltageV: Double
        let adapterCurrentA: Double
        if sysVinMv > 0 {
            adapterVoltageV = sysVinMv / 1000.0
            adapterCurrentA = sysIinMa / 1000.0
        } else {
            adapterVoltageV = Double((adapterDetails["AdapterVoltage"] as? NSNumber)?.intValue ?? 0) / 1000.0
            adapterCurrentA = Double((adapterDetails["Current"] as? NSNumber)?.intValue ?? 0) / 1000.0
        }

        let rawTime: Int?
        if isCharging {
            rawTime = (props["AvgTimeToFull"] as? NSNumber)?.intValue ?? (props["TimeRemaining"] as? NSNumber)?.intValue
        } else if !externalConnected {
            rawTime = (props["AvgTimeToEmpty"] as? NSNumber)?.intValue ?? (props["TimeRemaining"] as? NSNumber)?.intValue
        } else {
            rawTime = nil
        }
        let validTime = rawTime.flatMap { ($0 > 0 && $0 < 6000) ? $0 : nil }

        let cycleCount = (props["CycleCount"] as? NSNumber)?.intValue ?? 0
        let nominalCap = Double((props["NominalChargeCapacity"] as? NSNumber)?.intValue ?? (props["AppleRawMaxCapacity"] as? NSNumber)?.intValue ?? 0)
        let designCap = Double((props["DesignCapacity"] as? NSNumber)?.intValue ?? 0)
        let healthPercent = designCap > 0 ? min(100, Int(round(nominalCap * 100.0 / designCap))) : 100

        let rawCurrentMAh = Double((props["AppleRawCurrentCapacity"] as? NSNumber)?.intValue ?? 0)
        let rawMaxMAh = Double((props["AppleRawMaxCapacity"] as? NSNumber)?.intValue ?? 0)
        let portInfo = (props["PortControllerInfo"] as? [[String: Any]]) ?? []
        let hardResetTotal = portInfo.reduce(0) { $0 + (($1["PortControllerHardResetCount"] as? NSNumber)?.intValue ?? 0) }
        let charger = ChargerReader.read(adapterDetails: adapterDetails, externalConnected: externalConnected)

        let tempRaw = (props["Temperature"] as? NSNumber)?.intValue
        let temperatureC = tempRaw.map { Double($0) / 100.0 }

        return PowerSnapshot(
            timestamp: Date(),
            batteryPercent: batteryPercent,
            externalConnected: externalConnected,
            isCharging: isCharging,
            fullyCharged: fullyCharged,
            wattsIn: wattsIn,
            wattsOut: wattsOut,
            batteryWatts: batteryWatts,
            adapterRatedWatts: adapterRatedWatts,
            adapterVoltageV: adapterVoltageV,
            adapterCurrentA: adapterCurrentA,
            adapterDescription: adapterDesc,
            batteryVoltageV: liveBatteryV ?? battVoltageV,
            batteryCurrentA: liveBatteryA ?? battCurrentA,
            timeRemainingMinutes: validTime,
            cycleCount: cycleCount,
            healthPercent: healthPercent,
            temperatureC: temperatureC,
            rawCurrentMAh: rawCurrentMAh,
            rawMaxMAh: rawMaxMAh,
            designMAh: designCap,
            hardResetTotal: hardResetTotal,
            charger: charger,
            settling: settling,
            telemetryStale: telemetryStale,
            isLive: live != nil,
            backlightWatts: live?.backlightWatts,
            storageWatts: live?.storageWatts,
            lidClosed: readLidClosed()
        )
    }
}
