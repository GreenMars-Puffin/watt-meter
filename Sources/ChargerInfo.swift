import Foundation
import IOKit

/// One voltage step a charger offers.
struct PowerOption: Identifiable, Equatable {
    var id: String { "\(Int(voltageV * 1000))-\(Int(maxCurrentA * 1000))" }
    let voltageV: Double
    let maxCurrentA: Double
    let maxPowerW: Double
    let isSelected: Bool
}

enum NegotiationKind: String {
    case powerDelivery   // USB Power Delivery contract (9-20 V and up)
    case basicTypeC      // 5 V only, current advertised by resistor
    case legacyUSB       // 5 V only, legacy USB charger detection
    case unknown
    case none            // nothing plugged in
}

/// What the chip inside the cable plug (the e-marker) reports.
struct CableInfo: Equatable {
    let hasEMarker: Bool
    let typeDescription: String
    let vendorID: Int
    let productID: Int
    let maxCurrentA: Double
    let maxVoltageV: Int
    let eprCapable: Bool
    let dataSpeed: String
    let lengthHint: String?
    let fingerprint: String

    var maxPowerW: Int { Int((Double(maxVoltageV) * maxCurrentA).rounded()) }

    var vendorName: String? { ChargerReader.vendorName(for: vendorID) }

    static let unmarked = CableInfo(
        hasEMarker: false,
        typeDescription: "Unmarked cable",
        vendorID: 0,
        productID: 0,
        maxCurrentA: 3.0,
        maxVoltageV: 20,
        eprCapable: false,
        dataSpeed: "Unknown",
        lengthHint: nil,
        fingerprint: "unmarked"
    )
}

struct ChargerInfo: Equatable {
    let connected: Bool
    let negotiation: NegotiationKind
    let sourceName: String
    let portNumber: Int?
    let portType: String
    let plugOrientation: Int?
    let options: [PowerOption]
    let ratedWatts: Int
    let vendorID: Int?
    let productID: Int?
    let cable: CableInfo?
    let fingerprint: String

    var selected: PowerOption? { options.first(where: \.isSelected) }

    var vendorName: String? { vendorID.flatMap { ChargerReader.vendorName(for: $0) } }

    var negotiationLabel: String {
        switch negotiation {
        case .powerDelivery:
            if let v = selected?.voltageV { return String(format: "Power Delivery · %.0f V", v) }
            return "Power Delivery"
        case .basicTypeC: return "Basic USB-C · 5 V only"
        case .legacyUSB: return "Legacy USB charging · 5 V only"
        case .unknown: return "Connected"
        case .none: return "Not connected"
        }
    }

    var isFallback: Bool { connected && (negotiation == .basicTypeC || negotiation == .legacyUSB) }

    /// Physical location is an assumption for 14"/16" MacBook Pro port numbering.
    var portLabel: String {
        guard connected else { return "—" }
        if portType.lowercased().contains("magsafe") { return "MagSafe" }
        guard let n = portNumber else { return portType }
        let place: String
        switch n {
        case 1: place = " (left rear)"
        case 2: place = " (left front)"
        case 3, 4: place = " (right)"
        default: place = ""
        }
        return "\(portType) \(n)\(place)"
    }

    var orientationLabel: String? {
        switch plugOrientation {
        case 1: return "normal"
        case 2: return "flipped"
        default: return nil
        }
    }

    static let none = ChargerInfo(
        connected: false,
        negotiation: .none,
        sourceName: "",
        portNumber: nil,
        portType: "",
        plugOrientation: nil,
        options: [],
        ratedWatts: 0,
        vendorID: nil,
        productID: nil,
        cable: nil,
        fingerprint: ""
    )
}

enum ChargerReader {
    static func vendorName(for vid: Int) -> String? {
        switch vid {
        case 0x05AC: return "Apple"
        case 0x291A: return "Anker"
        case 0x050D: return "Belkin"
        case 0x2B89: return "UGREEN"
        case 0x04E8: return "Samsung"
        case 0x18D1: return "Google"
        case 0x413C: return "Dell"
        case 0x17EF: return "Lenovo"
        case 0x03F0: return "HP"
        case 0x045E: return "Microsoft"
        case 0x0451: return "Texas Instruments"
        case 0x29CF: return "Richtek"
        case 0x2109: return "VIA Labs"
        case 0x04B4: return "Cypress / Infineon"
        case 0x1D5C: return "Fresco Logic"
        case 0x20C2: return "Sumitomo"
        case 0x2E99: return "Hynetek"
        case 0x315C: return "Chengdu Convenientpower"
        case 0x2095: return "CE Link"
        case 0x1DA0: return "Parade"
        case 0x8087: return "Intel"
        case 0x1FC9: return "NXP"
        case 0x0483: return "STMicroelectronics"
        case 0x2CA3: return "DJI"
        case 0x32AC: return "Framework"
        default: return nil
        }
    }

    // MARK: - IORegistry helpers

    private static func services(ofClass cls: String) -> [io_service_t] {
        var iter: io_iterator_t = 0
        guard IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching(cls), &iter) == KERN_SUCCESS else {
            return []
        }
        defer { IOObjectRelease(iter) }
        var out: [io_service_t] = []
        while true {
            let s = IOIteratorNext(iter)
            if s == 0 { break }
            out.append(s)
        }
        return out
    }

    private static func allProps(_ entry: io_registry_entry_t) -> [String: Any] {
        var ref: Unmanaged<CFMutableDictionary>?
        guard IORegistryEntryCreateCFProperties(entry, &ref, kCFAllocatorDefault, 0) == KERN_SUCCESS,
              let dict = ref?.takeRetainedValue() as? [String: Any] else { return [:] }
        return dict
    }

    private static func prop(_ entry: io_registry_entry_t, _ key: String) -> Any? {
        IORegistryEntryCreateCFProperty(entry, key as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue()
    }

    private static func parent(of entry: io_registry_entry_t) -> io_registry_entry_t? {
        var p: io_registry_entry_t = 0
        guard IORegistryEntryGetParentEntry(entry, kIOServicePlane, &p) == KERN_SUCCESS, p != 0 else { return nil }
        return p
    }

    private static func children(of entry: io_registry_entry_t) -> [io_registry_entry_t] {
        var iter: io_iterator_t = 0
        guard IORegistryEntryGetChildIterator(entry, kIOServicePlane, &iter) == KERN_SUCCESS else { return [] }
        defer { IOObjectRelease(iter) }
        var out: [io_registry_entry_t] = []
        while true {
            let s = IOIteratorNext(iter)
            if s == 0 { break }
            out.append(s)
        }
        return out
    }

    private static func intValue(_ any: Any?) -> Int? {
        (any as? NSNumber)?.intValue
    }

    // MARK: - Reading

    static func read(adapterDetails: [String: Any], externalConnected: Bool) -> ChargerInfo {
        guard externalConnected else { return .none }

        let ratedWatts = intValue(adapterDetails["Watts"]) ?? 0

        var options: [PowerOption] = []
        var sourceName = ""
        var portNumber: Int?
        var portType = ""
        var orientation: Int?
        var vendorID: Int?
        var productID: Int?
        var cable: CableInfo?
        var foundPort = false

        // Preferred source: the port power-source nodes. Only the winning source
        // carries WinningPowerSourceOption.
        let sources = services(ofClass: "IOPortFeaturePowerSource")
        defer { sources.forEach { IOObjectRelease($0) } }

        for source in sources {
            let p = allProps(source)
            guard let winning = p["WinningPowerSourceOption"] as? [String: Any] else { continue }
            sourceName = (p["PowerSourceName"] as? String) ?? ""
            portNumber = intValue(p["ParentPortNumber"])
            portType = (p["ParentPortTypeDescription"] as? String) ?? ""

            let winV = intValue(winning["Voltage (mV)"]) ?? -1
            let winI = intValue(winning["Max Current (mA)"]) ?? -1
            let raw = (p["PowerSourceOptions"] as? [[String: Any]]) ?? []
            for opt in raw {
                guard let mv = intValue(opt["Voltage (mV)"]), mv > 0 else { continue }
                let ma = intValue(opt["Max Current (mA)"]) ?? 0
                let mw = intValue(opt["Max Power (mW)"]) ?? (mv * ma / 1000)
                options.append(PowerOption(
                    voltageV: Double(mv) / 1000.0,
                    maxCurrentA: Double(ma) / 1000.0,
                    maxPowerW: Double(mw) / 1000.0,
                    isSelected: mv == winV && ma == winI
                ))
            }

            // Walk up to the physical port node for orientation, then down for
            // the charger (SOP) and cable (SOP') identity.
            var node = source
            var hops = 0
            var owned: [io_registry_entry_t] = []
            while hops < 5, let up = parent(of: node) {
                owned.append(up)
                node = up
                hops += 1
                if prop(up, "PlugOrientation") != nil {
                    foundPort = true
                    orientation = intValue(prop(up, "PlugOrientation"))
                    if portNumber == nil { portNumber = intValue(prop(up, "PortNumber")) }
                    if portType.isEmpty { portType = (prop(up, "PortTypeDescription") as? String) ?? "" }
                    (vendorID, productID, cable) = readComponents(under: up)
                    break
                }
            }
            owned.forEach { IOObjectRelease($0) }
            break
        }

        // Fallback: the adapter menu the battery driver publishes.
        if options.isEmpty {
            let menu = (adapterDetails["UsbHvcMenu"] as? [[String: Any]]) ?? []
            let selectedIndex = intValue(adapterDetails["UsbHvcHvcIndex"]) ?? -1
            for entry in menu {
                guard let mv = intValue(entry["MaxVoltage"]), mv > 0 else { continue }
                let ma = intValue(entry["MaxCurrent"]) ?? 0
                options.append(PowerOption(
                    voltageV: Double(mv) / 1000.0,
                    maxCurrentA: Double(ma) / 1000.0,
                    maxPowerW: Double(mv * ma) / 1_000_000.0,
                    isSelected: intValue(entry["Index"]) == selectedIndex
                ))
            }
            if options.isEmpty {
                let mv = intValue(adapterDetails["AdapterVoltage"]) ?? 0
                let ma = intValue(adapterDetails["Current"]) ?? 0
                if mv > 0 {
                    options.append(PowerOption(
                        voltageV: Double(mv) / 1000.0,
                        maxCurrentA: Double(ma) / 1000.0,
                        maxPowerW: Double(mv * ma) / 1_000_000.0,
                        isSelected: true
                    ))
                }
            }
        }
        options.sort { $0.voltageV < $1.voltageV }

        let negotiation: NegotiationKind
        let lowered = sourceName.lowercased()
        let maxOfferedV = options.map(\.voltageV).max() ?? 0
        if lowered.contains("pd") {
            negotiation = .powerDelivery
        } else if lowered.contains("typec") || lowered.contains("type-c") {
            negotiation = .basicTypeC
        } else if lowered.contains("brick") {
            negotiation = .legacyUSB
        } else if maxOfferedV > 5.5 {
            negotiation = .powerDelivery
        } else if maxOfferedV > 0 {
            negotiation = .basicTypeC
        } else {
            negotiation = .unknown
        }

        // A cable only reports itself when the port node was found; with no chip
        // answering it is an unmarked cable (3 A maximum).
        if foundPort, cable == nil, !portType.lowercased().contains("magsafe") {
            cable = .unmarked
        }

        let menu = options.map { "\(Int($0.voltageV * 1000))x\(Int($0.maxCurrentA * 1000))" }.joined(separator: ",")
        var fingerprint: String
        if negotiation == .powerDelivery {
            fingerprint = "pd|\(menu)"
            if let v = vendorID, let pid = productID { fingerprint += String(format: "|%04x:%04x", v, pid) }
        } else {
            fingerprint = "basic|\(sourceName.isEmpty ? "usb" : sourceName)|\(ratedWatts)"
        }

        return ChargerInfo(
            connected: true,
            negotiation: negotiation,
            sourceName: sourceName,
            portNumber: portNumber,
            portType: portType.isEmpty ? "USB-C" : portType,
            plugOrientation: orientation,
            options: options,
            ratedWatts: ratedWatts,
            vendorID: vendorID,
            productID: productID,
            cable: cable,
            fingerprint: fingerprint
        )
    }

    /// Finds the SOP (charger) and SOP' (cable plug) nodes below a port.
    private static func readComponents(under port: io_registry_entry_t) -> (Int?, Int?, CableInfo?) {
        var vendorID: Int?
        var productID: Int?
        var cable: CableInfo?

        func visit(_ entry: io_registry_entry_t, depth: Int) {
            let kids = children(of: entry)
            defer { kids.forEach { IOObjectRelease($0) } }
            for kid in kids {
                if let name = prop(kid, "ComponentName") as? String {
                    let meta = (prop(kid, "Metadata") as? [String: Any]) ?? [:]
                    if name == "SOP" {
                        let vid = intValue(meta["Vendor ID"]) ?? intValue(prop(kid, "Vendor ID")) ?? 0
                        let pid = intValue(meta["Product ID"]) ?? intValue(prop(kid, "Product ID")) ?? 0
                        if vid != 0, vid != 0xFFFF {
                            vendorID = vid
                            productID = pid
                        }
                    } else if name == "SOP'" {
                        cable = parseCable(meta: meta)
                    }
                } else if depth < 3 {
                    visit(kid, depth: depth + 1)
                }
            }
        }
        visit(port, depth: 0)
        return (vendorID, productID, cable)
    }

    private static func le32(_ any: Any) -> UInt32? {
        guard let data = any as? Data, data.count >= 4 else { return nil }
        let b = [UInt8](data.prefix(4))
        return UInt32(b[0]) | (UInt32(b[1]) << 8) | (UInt32(b[2]) << 16) | (UInt32(b[3]) << 24)
    }

    /// Decodes the cable's Discover Identity reply (USB PD 3.x passive/active cable VDO).
    static func parseCable(meta: [String: Any]) -> CableInfo? {
        let vdos = ((meta["VDOs"] as? [Any]) ?? []).compactMap { le32($0) }
        guard vdos.count >= 4 else { return nil }

        let idHeader = vdos[0]
        let cableVDO = vdos[3]
        let productType = Int((idHeader >> 27) & 0x7)
        let vid = intValue(meta["Vendor ID"]) ?? Int(idHeader & 0xFFFF)
        let pid = intValue(meta["Product ID"]) ?? Int((vdos[2] >> 16) & 0xFFFF)

        let typeText: String
        switch productType {
        case 3: typeText = "Passive cable"
        case 4: typeText = "Active cable"
        default: typeText = (meta["Product Type Description"] as? String) ?? "Cable"
        }

        let epr = (cableVDO >> 17) & 0x1 == 1
        let latency = Int((cableVDO >> 13) & 0xF)
        let voltageCode = Int((cableVDO >> 9) & 0x3)
        let currentCode = Int((cableVDO >> 5) & 0x3)
        let speedCode = Int(cableVDO & 0x7)

        let current: Double = currentCode == 2 ? 5.0 : 3.0
        let ratedVoltage = [20, 30, 40, 50][voltageCode]
        // Standard cables carry at most 20 V; only EPR cables go to 48 V.
        let usableVoltage = epr ? 48 : min(ratedVoltage, 20)

        let speed: String
        switch speedCode {
        case 0: speed = "USB 2.0 (480 Mb/s)"
        case 1: speed = "USB 3.2 Gen 1 (5 Gb/s)"
        case 2: speed = "USB 3.2 / USB4 Gen 2 (10–20 Gb/s)"
        case 3: speed = "USB4 Gen 3 (40 Gb/s)"
        case 4: speed = "USB4 Gen 4 (80 Gb/s)"
        default: speed = "Unknown"
        }

        let length: String?
        switch latency {
        case 1: length = "about 1 m"
        case 2: length = "about 2 m"
        case 3: length = "about 3 m"
        case 4: length = "about 4 m"
        case 5: length = "about 5 m"
        case 6: length = "about 6 m"
        case 7: length = "about 7 m"
        case 8: length = "over 7 m"
        default: length = nil
        }

        let hex = vdos.map { String(format: "%08x", $0) }.joined(separator: "-")

        return CableInfo(
            hasEMarker: true,
            typeDescription: typeText,
            vendorID: vid,
            productID: pid,
            maxCurrentA: current,
            maxVoltageV: usableVoltage,
            eprCapable: epr,
            dataSpeed: speed,
            lengthHint: length,
            fingerprint: "emarker|\(hex)"
        )
    }
}
