import Foundation

/// One stretch on the charger, from plug-in to unplug.
struct ChargeSession: Codable, Identifiable, Equatable {
    var start: Date
    var end: Date
    var startPercent: Int
    var endPercent: Int
    var peakPercent: Int
    var startMAh: Double?
    var endMAh: Double?
    var reachedFull: Bool
    /// Charge actually in the pack when it reported full (mAh). A falling
    /// figure over months is the battery ageing.
    var fullMAh: Double?
    var whAdded: Double
    var peakWatts: Double
    var charger: String
    var cycleCount: Int?
    /// Rebuilt from the macOS power log rather than measured by this app.
    var imported: Bool = false

    var id: Double { start.timeIntervalSince1970 }
    var gainedPercent: Int { peakPercent - startPercent }
    var isWorthKeeping: Bool { gainedPercent >= 1 || whAdded >= 0.5 }
}

struct ChargeLog: Codable {
    var sessions: [ChargeSession] = []
    /// The charge in progress when the app last saved, so a relaunch can resume it.
    var open: ChargeSession?
}

enum ChargeHistoryImporter {
    /// Rebuilds past charges from `pmset -g log`, which records the battery
    /// level and power source at every sleep, wake and assertion summary.
    static func importFromPowerLog(completion: @escaping ([ChargeSession]) -> Void) {
        DispatchQueue.global(qos: .utility).async {
            let sessions = parse(powerLog: runPowerLog())
            DispatchQueue.main.async { completion(sessions) }
        }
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

    static func parse(powerLog: String) -> [ChargeSession] {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd HH:mm:ss Z"
        guard let regex = try? NSRegularExpression(pattern: #"Using (AC|Batt|BATT) ?\(Charge: ?(\d+)%?\)"#) else { return [] }

        var sessions: [ChargeSession] = []
        var open: ChargeSession?
        var lastBatteryPercent: Int?

        func close() {
            if let s = open, s.isWorthKeeping { sessions.append(s) }
            open = nil
        }

        powerLog.enumerateLines { line, _ in
            guard line.count > 26, line.contains("Using ") else { return }
            let range = NSRange(line.startIndex..., in: line)
            guard let match = regex.firstMatch(in: line, range: range),
                  let sourceRange = Range(match.range(at: 1), in: line),
                  let percentRange = Range(match.range(at: 2), in: line),
                  let percent = Int(line[percentRange]),
                  let date = formatter.date(from: String(line.prefix(25))) else { return }
            let onAC = line[sourceRange] == "AC"

            if onAC {
                if var s = open {
                    s.end = date
                    s.endPercent = percent
                    s.peakPercent = max(s.peakPercent, percent)
                    if percent >= 100 { s.reachedFull = true }
                    open = s
                } else {
                    let startPercent = min(lastBatteryPercent ?? percent, percent)
                    open = ChargeSession(
                        start: date,
                        end: date,
                        startPercent: startPercent,
                        endPercent: percent,
                        peakPercent: percent,
                        startMAh: nil,
                        endMAh: nil,
                        reachedFull: percent >= 100,
                        fullMAh: nil,
                        whAdded: 0,
                        peakWatts: 0,
                        charger: "",
                        cycleCount: nil,
                        imported: true
                    )
                }
            } else {
                close()
                lastBatteryPercent = percent
            }
        }
        close()
        return sessions
    }
}
