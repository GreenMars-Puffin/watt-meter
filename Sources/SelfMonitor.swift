import Foundation

/// Watches the app's own processor use. A menu bar meter should cost almost
/// nothing; if it is busy for minutes on end something is wrong, so this saves
/// a profile of what the app was doing, for whoever investigates.
///
/// Profiles go in the app's data folder under `diagnostics/`. At most one is
/// taken per day.
final class SelfMonitor {
    private var timer: Timer?
    private var lastCPUSeconds = 0.0
    private var lastCheck = Date()
    private var busyMinutes = 0
    private static let lastCaptureKey = "WattMeter.lastSelfProfile"
    private static let threshold = 0.30 // share of one core

    /// Share of one core this process used since the previous call.
    private(set) var recentLoad = 0.0

    func start() {
        lastCPUSeconds = Self.cpuSeconds()
        lastCheck = Date()
        timer = Timer.scheduledTimer(withTimeInterval: 60, repeats: true) { [weak self] _ in self?.tick() }
        timer?.tolerance = 5
    }

    private static func cpuSeconds() -> Double {
        var usage = rusage()
        getrusage(RUSAGE_SELF, &usage)
        return Double(usage.ru_utime.tv_sec) + Double(usage.ru_utime.tv_usec) / 1e6
            + Double(usage.ru_stime.tv_sec) + Double(usage.ru_stime.tv_usec) / 1e6
    }

    private func tick() {
        let now = Date()
        let cpu = Self.cpuSeconds()
        let elapsed = now.timeIntervalSince(lastCheck)
        if elapsed > 1 { recentLoad = (cpu - lastCPUSeconds) / elapsed }
        lastCPUSeconds = cpu
        lastCheck = now

        busyMinutes = recentLoad >= Self.threshold ? busyMinutes + 1 : 0
        guard busyMinutes >= 2 else { return }
        busyMinutes = 0

        let last = UserDefaults.standard.double(forKey: Self.lastCaptureKey)
        guard now.timeIntervalSince1970 - last > 86_400 else { return }
        UserDefaults.standard.set(now.timeIntervalSince1970, forKey: Self.lastCaptureKey)
        NSLog("WattMeter: using %.0f%% of a core; saving a profile", recentLoad * 100)
        captureProfile(at: now)
    }

    private func captureProfile(at date: Date) {
        let dir = Storage.directory.appendingPathComponent("diagnostics", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let stamp = DateFormatter()
        stamp.dateFormat = "yyyyMMdd-HHmmss"
        let file = dir.appendingPathComponent("busy-\(stamp.string(from: date)).txt")
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/sample")
        process.arguments = ["\(ProcessInfo.processInfo.processIdentifier)", "5", "-file", file.path]
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        try? process.run()
    }
}
