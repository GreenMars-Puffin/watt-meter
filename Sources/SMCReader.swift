import Foundation
import IOKit

/// Read-only access to the Mac's sensor controller (SMC). It reports power
/// rails every second or so, where the battery driver only refreshes about once
/// a minute. Key meanings are not documented by Apple; the ones used here were
/// identified by experiment (see README). If a key is missing the value is nil
/// and callers fall back to the battery driver.
final class SMCReader {
    static let shared = SMCReader()

    struct Power {
        let systemWatts: Double        // PSTR: everything the Mac is using
        let adapterWatts: Double?      // PDTR: power arriving from the charger
        let backlightWatts: Double?    // PBLR: screen backlight
        let storageWatts: Double?      // PNan: internal SSD
        let batteryMilliamps: Double?  // B0AC: + charging, - discharging
        let batteryMillivolts: Double? // B0AV
    }

    private struct KeyInfo {
        let size: UInt32
        let type: UInt32
    }

    private var connection: io_connect_t = 0
    private var info: [UInt32: KeyInfo] = [:]
    private var missing: Set<UInt32> = []
    private let lock = NSLock()

    private init() {
        let service = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("AppleSMC"))
        guard service != 0 else { return }
        defer { IOObjectRelease(service) }
        if IOServiceOpen(service, mach_task_self_, 0, &connection) != KERN_SUCCESS {
            connection = 0
        }
    }

    // The kernel interface takes and returns one fixed 80-byte structure.
    private static let structSize = 80
    private static let offsetKey = 0
    private static let offsetDataSize = 28
    private static let offsetDataType = 32
    private static let offsetResult = 40
    private static let offsetCommand = 42
    private static let offsetBytes = 48
    private static let commandReadBytes: UInt8 = 5
    private static let commandReadKeyInfo: UInt8 = 9

    private static func fourCC(_ s: String) -> UInt32 {
        s.utf8.reduce(0) { ($0 << 8) | UInt32($1) }
    }

    private func call(_ input: [UInt8]) -> [UInt8]? {
        var output = [UInt8](repeating: 0, count: Self.structSize)
        var outSize = Self.structSize
        let status = input.withUnsafeBytes { inPtr in
            output.withUnsafeMutableBytes { outPtr in
                IOConnectCallStructMethod(connection, 2, inPtr.baseAddress, Self.structSize, outPtr.baseAddress, &outSize)
            }
        }
        guard status == KERN_SUCCESS, output[Self.offsetResult] == 0 else { return nil }
        return output
    }

    private func put(_ value: UInt32, into buffer: inout [UInt8], at offset: Int) {
        withUnsafeBytes(of: value) { src in
            for i in 0..<4 { buffer[offset + i] = src[i] }
        }
    }

    private func get32(_ buffer: [UInt8], at offset: Int) -> UInt32 {
        buffer[offset..<offset + 4].withUnsafeBytes { $0.loadUnaligned(as: UInt32.self) }
    }

    private func read(_ name: String) -> Double? {
        guard connection != 0 else { return nil }
        let key = Self.fourCC(name)
        if missing.contains(key) { return nil }

        let keyInfo: KeyInfo
        if let cached = info[key] {
            keyInfo = cached
        } else {
            var request = [UInt8](repeating: 0, count: Self.structSize)
            put(key, into: &request, at: Self.offsetKey)
            request[Self.offsetCommand] = Self.commandReadKeyInfo
            guard let reply = call(request) else {
                missing.insert(key)
                return nil
            }
            keyInfo = KeyInfo(size: get32(reply, at: Self.offsetDataSize), type: get32(reply, at: Self.offsetDataType))
            info[key] = keyInfo
        }

        var request = [UInt8](repeating: 0, count: Self.structSize)
        put(key, into: &request, at: Self.offsetKey)
        put(keyInfo.size, into: &request, at: Self.offsetDataSize)
        request[Self.offsetCommand] = Self.commandReadBytes
        guard let reply = call(request) else { return nil }
        let bytes = Array(reply[Self.offsetBytes..<Self.offsetBytes + 32])

        switch keyInfo.type {
        case Self.fourCC("flt "):
            let v = bytes.withUnsafeBytes { $0.loadUnaligned(as: Float32.self) }
            return v.isFinite ? Double(v) : nil
        case Self.fourCC("ui16"):
            return Double(bytes.withUnsafeBytes { $0.loadUnaligned(as: UInt16.self) })
        case Self.fourCC("si16"):
            return Double(bytes.withUnsafeBytes { $0.loadUnaligned(as: Int16.self) })
        case Self.fourCC("ui32"):
            return Double(bytes.withUnsafeBytes { $0.loadUnaligned(as: UInt32.self) })
        case Self.fourCC("ui8 "):
            return Double(bytes[0])
        default:
            return nil
        }
    }

    func readPower() -> Power? {
        lock.lock()
        defer { lock.unlock() }
        guard let system = read("PSTR"), system >= 0, system < 500 else { return nil }
        func plausible(_ v: Double?) -> Double? {
            guard let v, v >= 0, v < 500 else { return nil }
            return v
        }
        return Power(
            systemWatts: system,
            adapterWatts: plausible(read("PDTR")),
            backlightWatts: plausible(read("PBLR")),
            storageWatts: plausible(read("PNan")),
            batteryMilliamps: read("B0AC"),
            batteryMillivolts: read("B0AV")
        )
    }
}
