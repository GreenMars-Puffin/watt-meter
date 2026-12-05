import Foundation

// Apple's IOReport interface is not publicly documented. It is what exposes the
// chip's per-component energy counters without admin rights. If any of it is
// missing on a future macOS, sample() returns nil and the app falls back to a
// single "other" row.
@_silgen_name("IOReportCopyChannelsInGroup")
private func IOReportCopyChannelsInGroup(_ group: CFString?, _ subgroup: CFString?, _ a: UInt64, _ b: UInt64, _ c: UInt64) -> Unmanaged<CFMutableDictionary>?
@_silgen_name("IOReportCreateSubscription")
private func IOReportCreateSubscription(_ allocator: UnsafeRawPointer?, _ channels: CFMutableDictionary, _ subscribed: UnsafeMutablePointer<Unmanaged<CFMutableDictionary>?>, _ id: UInt64, _ options: CFTypeRef?) -> Unmanaged<AnyObject>?
@_silgen_name("IOReportCreateSamples")
private func IOReportCreateSamples(_ subscription: AnyObject, _ channels: CFMutableDictionary?, _ options: CFTypeRef?) -> Unmanaged<CFDictionary>?
@_silgen_name("IOReportCreateSamplesDelta")
private func IOReportCreateSamplesDelta(_ previous: CFDictionary, _ current: CFDictionary, _ options: CFTypeRef?) -> Unmanaged<CFDictionary>?
@_silgen_name("IOReportChannelGetChannelName")
private func IOReportChannelGetChannelName(_ channel: CFDictionary) -> Unmanaged<CFString>?
@_silgen_name("IOReportChannelGetUnitLabel")
private func IOReportChannelGetUnitLabel(_ channel: CFDictionary) -> Unmanaged<CFString>?
@_silgen_name("IOReportSimpleGetIntegerValue")
private func IOReportSimpleGetIntegerValue(_ channel: CFDictionary, _ index: Int32) -> Int64

enum PowerComponent: String, CaseIterable {
    case backlight = "Screen backlight"
    case storage = "Storage (SSD)"
    case systemProcesses = "System processes"
    case memory = "Memory"
    case graphics = "Graphics"
    case displayEngine = "Display engine"
    case externalDisplay = "External display output"
    case neuralEngine = "Neural engine"
    case camera = "Camera"
    case video = "Video encode & decode"

    var symbol: String {
        switch self {
        case .backlight: return "sun.max"
        case .storage: return "internaldrive"
        case .systemProcesses: return "gearshape.2"
        case .memory: return "memorychip"
        case .graphics: return "cube.transparent"
        case .displayEngine: return "display"
        case .externalDisplay: return "display.2"
        case .neuralEngine: return "brain"
        case .camera: return "camera"
        case .video: return "film"
        }
    }

    var explanation: String {
        switch self {
        case .backlight: return "Power to the built-in screen's backlight, from the Mac's power sensors"
        case .storage: return "Power to the internal SSD, from the Mac's power sensors"
        case .systemProcesses: return "Processor energy not used by your own apps: WindowServer, the kernel and background services"
        case .memory: return "RAM and the memory controller, from the chip's energy counters"
        case .graphics: return "Graphics processor, from the chip's energy counters"
        case .displayEngine: return "The chip's display driver, not the screen backlight"
        case .externalDisplay: return "The chip's output to external displays"
        case .neuralEngine: return "Neural engine, from the chip's energy counters"
        case .camera: return "Camera image processor, from the chip's energy counters"
        case .video: return "Hardware video encoder and decoder, from the chip's energy counters"
        }
    }
}

/// Reads the chip's energy counters and reports watts per component since the last call.
final class ComponentEnergySampler {
    struct Result {
        let cpuWatts: Double
        let watts: [PowerComponent: Double]
    }

    private var subscription: AnyObject?
    private var channels: CFMutableDictionary?
    private var previous: CFDictionary?
    private var lastUptime: TimeInterval?

    init() {
        guard let wanted = IOReportCopyChannelsInGroup("Energy Model" as CFString, nil, 0, 0, 0)?.takeRetainedValue() else { return }
        var subscribed: Unmanaged<CFMutableDictionary>?
        guard let sub = IOReportCreateSubscription(nil, wanted, &subscribed, 0, nil)?.takeRetainedValue() else { return }
        subscription = sub
        channels = subscribed?.takeRetainedValue()
    }

    func sample() -> Result? {
        guard let subscription, let channels,
              let current = IOReportCreateSamples(subscription, channels, nil)?.takeRetainedValue() else { return nil }
        let uptime = ProcessInfo.processInfo.systemUptime
        defer {
            previous = current
            lastUptime = uptime
        }
        guard let previous, let lastUptime, uptime - lastUptime > 0.2,
              let delta = IOReportCreateSamplesDelta(previous, current, nil)?.takeRetainedValue() as? [String: Any],
              let items = delta["IOReportChannels"] as? [CFDictionary] else { return nil }
        let seconds = uptime - lastUptime

        var joules: [String: Double] = [:]
        for item in items {
            guard let name = IOReportChannelGetChannelName(item)?.takeUnretainedValue() as String? else { continue }
            let key = name.trimmingCharacters(in: .whitespaces)
            guard Self.wanted.contains(key) else { continue }
            let unit = (IOReportChannelGetUnitLabel(item)?.takeUnretainedValue() as String? ?? "").trimmingCharacters(in: .whitespaces)
            let scale: Double
            switch unit {
            case "mJ": scale = 1e-3
            case "uJ", "µJ": scale = 1e-6
            case "nJ": scale = 1e-9
            default: continue
            }
            let value = IOReportSimpleGetIntegerValue(item, 0)
            guard value >= 0 else { continue }
            joules[key, default: 0] += Double(value) * scale
        }
        guard let cpu = joules["CPU Energy"] else { return nil }

        func watts(_ names: String...) -> Double {
            names.reduce(0) { $0 + (joules[$1] ?? 0) } / seconds
        }
        // "GPU Energy" (nJ) and "GPU" (mJ) are the same counter at two precisions.
        let gpu = joules["GPU Energy"] != nil ? watts("GPU Energy") : watts("GPU")
        return Result(
            cpuWatts: cpu / seconds,
            watts: [
                .memory: watts("DRAM", "AMCC", "DCS"),
                .graphics: gpu,
                .displayEngine: watts("DISP"),
                .externalDisplay: watts("DISPEXT"),
                .neuralEngine: watts("ANE"),
                .camera: watts("ISP"),
                .video: watts("AVE", "VDEC")
            ]
        )
    }

    private static let wanted: Set<String> = [
        "CPU Energy", "GPU Energy", "GPU", "DRAM", "AMCC", "DCS", "DISP", "DISPEXT", "ANE", "ISP", "AVE", "VDEC"
    ]
}
