import AppKit
import Combine
import SwiftUI

final class PreferencesStore: ObservableObject {
    private let styleKey = "WattMeter.menuBarStyle"
    private let showPercentKey = "WattMeter.showPercent"
    private let launchAgentLabel = "com.greenmars.wattmeter"

    @Published var style: MenuBarStyle {
        didSet {
            UserDefaults.standard.set(style.rawValue, forKey: styleKey)
            onChange?()
        }
    }

    @Published var showPercent: Bool {
        didSet {
            UserDefaults.standard.set(showPercent, forKey: showPercentKey)
            onChange?()
        }
    }

    @Published var alertsEnabled: Bool {
        didSet {
            UserDefaults.standard.set(alertsEnabled, forKey: InsightsEngine.alertsEnabledKey)
        }
    }

    @Published var lowBatteryWarning: Bool {
        didSet {
            UserDefaults.standard.set(lowBatteryWarning, forKey: LowBatteryWarning.enabledKey)
        }
    }

    @Published var autoUpdate: Bool {
        didSet {
            UserDefaults.standard.set(autoUpdate, forKey: Updater.autoUpdateKey)
        }
    }

    @Published var launchAtLogin: Bool {
        didSet {
            setLaunchAtLogin(launchAtLogin)
        }
    }

    var onChange: (() -> Void)?

    private var launchAgentURL: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/LaunchAgents/\(launchAgentLabel).plist")
    }

    init() {
        let raw = UserDefaults.standard.string(forKey: styleKey) ?? MenuBarStyle.stacked.rawValue
        self.style = MenuBarStyle(rawValue: raw) ?? .stacked
        self.showPercent = UserDefaults.standard.bool(forKey: showPercentKey)
        self.alertsEnabled = UserDefaults.standard.object(forKey: InsightsEngine.alertsEnabledKey) as? Bool ?? true
        self.lowBatteryWarning = UserDefaults.standard.object(forKey: LowBatteryWarning.enabledKey) as? Bool ?? true
        self.autoUpdate = UserDefaults.standard.object(forKey: Updater.autoUpdateKey) as? Bool ?? true
        let url = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/LaunchAgents/\(launchAgentLabel).plist")
        self.launchAtLogin = FileManager.default.fileExists(atPath: url.path)
    }

    private func setLaunchAtLogin(_ enabled: Bool) {
        let fm = FileManager.default
        if enabled {
            let execPath = Bundle.main.executablePath ?? "/Users/\(NSUserName())/Applications/WattMeter.app/Contents/MacOS/WattMeter"
            let plist: [String: Any] = [
                "Label": launchAgentLabel,
                "ProgramArguments": [execPath],
                "RunAtLoad": true,
                "KeepAlive": false
            ]
            do {
                try fm.createDirectory(at: launchAgentURL.deletingLastPathComponent(), withIntermediateDirectories: true)
                let data = try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0)
                try data.write(to: launchAgentURL, options: .atomic)
            } catch {
                NSLog("WattMeter: failed to write LaunchAgent: \(error)")
            }
        } else {
            try? fm.removeItem(at: launchAgentURL)
        }
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    private var statusItem: NSStatusItem!
    private var popover: NSPopover!
    private let monitor = PowerMonitor()
    private let prefs = PreferencesStore()
    private let store = EnergyStore()
    private lazy var detail = DetailWindow(monitor: monitor, store: store, insights: monitor.insights)
    private let updater = Updater()
    private var appearanceObservation: NSKeyValueObservation?
    private var lastMenuBarIsDark: Bool?
    private var lastMenuBarSignature = ""
    private let selfMonitor = SelfMonitor()
    private let lowBattery = LowBatteryWarning()
    private var eventMonitor: Any?

    func applicationDidFinishLaunching(_ notification: Notification) {
        if let bundleID = Bundle.main.bundleIdentifier {
            let running = NSRunningApplication.runningApplications(withBundleIdentifier: bundleID)
            if running.count > 1 {
                NSApp.terminate(nil)
                return
            }
        }

        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        if let button = statusItem.button {
            button.target = self
            button.action = #selector(togglePopover(_:))
            button.sendAction(on: [.leftMouseUp, .rightMouseUp])
            button.imagePosition = .imageOnly

            // Redraw when the menu bar switches between light and dark. The
            // observer can fire without a real change (and setting the image can
            // trigger it again), so only a different light/dark result redraws.
            appearanceObservation = button.observe(\.effectiveAppearance, options: [.new]) { [weak self] button, _ in
                let isDark = button.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
                DispatchQueue.main.async {
                    guard let self, self.lastMenuBarIsDark != isDark else { return }
                    self.updateStatusButton(with: self.monitor.snapshot)
                }
            }
        }

        popover = NSPopover()
        popover.behavior = .transient
        popover.animates = true
        let hosting = NSHostingController(
            rootView: PopoverView(
                monitor: monitor,
                prefs: prefs,
                insights: monitor.insights,
                store: store,
                updater: updater,
                onOpenApp: { [weak self] name in
                    self?.closePopover()
                    self?.detail.show(.usage, selecting: name)
                },
                onExport: { [weak self] in self?.exportCSV() },
                onOpenBattery: { [weak self] in
                    self?.closePopover()
                    self?.detail.show(.battery)
                },
                onOpenSection: { [weak self] section in
                    self?.closePopover()
                    self?.detail.show(section)
                },
                onQuit: { NSApp.terminate(nil) }
            )
        )
        hosting.sizingOptions = [.preferredContentSize]
        popover.contentViewController = hosting

        Notifier.shared.start()
        updater.canRestartQuietly = { [weak self] in
            guard let self else { return true }
            return !self.popover.isShown && !self.detail.isVisible && !self.lowBattery.isShowing
        }
        updater.willRestart = { [weak self] in
            self?.monitor.insights.flush()
            self?.store.stop()
        }
        updater.start()
        selfMonitor.start()
        store.snapshotProvider = { [weak self] in self?.monitor.snapshot ?? .empty }

        prefs.onChange = { [weak self] in
            guard let self else { return }
            self.updateStatusButton(with: self.monitor.snapshot)
        }

        lowBattery.onWillShow = { [weak self] in self?.closePopover() }
        monitor.onUpdate = { [weak self] snap in
            guard let self else { return }
            self.updateStatusButton(with: snap)
            let estimate = self.monitor.insights.estimate
            let minutesLeft = estimate.flatMap { $0.toFull ? nil : $0.minutes } ?? (snap.isCharging ? nil : snap.timeRemainingMinutes)
            self.lowBattery.update(with: snap, minutesLeft: minutesLeft)
        }
        monitor.start()
        if let preview = ProcessInfo.processInfo.environment["WATTMETER_PREVIEW_LOW_BATTERY"].flatMap({ Int($0) }) {
            lowBattery.preview(percent: preview)
        }
        store.onLoaded = { [weak self] in
            guard let self else { return }
            self.monitor.insights.backfillLevels(self.store.levelChangePoints())
        }
        store.start()

        NSWorkspace.shared.notificationCenter.addObserver(
            self,
            selector: #selector(handleWake),
            name: NSWorkspace.didWakeNotification,
            object: nil
        )
        NSWorkspace.shared.notificationCenter.addObserver(
            self,
            selector: #selector(handleWillSleep),
            name: NSWorkspace.willSleepNotification,
            object: nil
        )
        monitor.insights.refreshLidFromLog()
    }

    func applicationWillTerminate(_ notification: Notification) {
        monitor.stop()
        monitor.insights.flush()
        store.stop()
        if let eventMonitor {
            NSEvent.removeMonitor(eventMonitor)
        }
    }

    private func updateStatusButton(with snapshot: PowerSnapshot) {
        guard let button = statusItem?.button else { return }
        let isDark = button.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        lastMenuBarIsDark = isDark

        // Only redraw when something visible has changed.
        let signature = [
            prefs.style.rawValue,
            prefs.showPercent ? "1" : "0",
            isDark ? "d" : "l",
            "\(snapshot.batteryPercent)",
            "\(snapshot.flowState)",
            snapshot.externalConnected ? "ac" : "batt",
            MenuBarRenderer.formatWattsCompact(snapshot.wattsIn),
            MenuBarRenderer.formatWattsCompact(snapshot.wattsOut)
        ].joined(separator: "|")
        guard signature != lastMenuBarSignature else { return }
        lastMenuBarSignature = signature

        let img = MenuBarRenderer.makeStatusImage(
            snapshot: snapshot,
            style: prefs.style,
            showPercent: prefs.showPercent,
            appearance: button.effectiveAppearance
        )
        button.image = img
        button.toolTip = String(
            format: "WattMeter — %d%% (%@) | In: %.1fW · Out: %.1fW · Net: %+.1fW",
            snapshot.batteryPercent,
            snapshot.flowState.label,
            snapshot.wattsIn,
            snapshot.wattsOut,
            snapshot.batteryWatts
        )
    }

    @objc private func togglePopover(_ sender: AnyObject?) {
        guard let button = statusItem.button else { return }

        if popover.isShown {
            closePopover()
        } else {
            monitor.refresh()
            popover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
            NSApp.activate(ignoringOtherApps: true)

            eventMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] _ in
                self?.closePopover()
            }
        }
    }

    private func closePopover() {
        popover.performClose(nil)
        if let eventMonitor {
            NSEvent.removeMonitor(eventMonitor)
            self.eventMonitor = nil
        }
    }

    private func exportCSV() {
        closePopover()
        let panel = NSSavePanel()
        let stamp = DateFormatter()
        stamp.dateFormat = "yyyy-MM-dd HHmm"
        panel.nameFieldStringValue = "WattMeter power log \(stamp.string(from: Date())).csv"
        panel.canCreateDirectories = true
        NSApp.activate(ignoringOtherApps: true)
        if panel.runModal() == .OK, let url = panel.url {
            do {
                try store.systemCSV().write(to: url, atomically: true, encoding: .utf8)
            } catch {
                NSLog("WattMeter: export failed: \(error)")
            }
        }
    }

    @objc private func handleWake() {
        monitor.refresh()
        // The power log takes a moment to record the wake.
        DispatchQueue.main.asyncAfter(deadline: .now() + 5) { [weak self] in
            self?.monitor.insights.refreshLidFromLog()
        }
    }

    @objc private func handleWillSleep() {
        // Catch a lid close before the Mac goes to sleep.
        monitor.refresh()
    }
}

@main
enum WattMeterApp {
    static func main() {
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        let delegate = AppDelegate()
        app.delegate = delegate
        app.run()
    }
}
