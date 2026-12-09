import AppKit
import SwiftUI

/// Decides when the low-battery warning is due. It has no AppKit in it so it
/// can be checked on its own.
struct LowBatteryPolicy {
    /// Battery levels (percent) that each bring the warning up once, highest first.
    static let levels = [20, 10, 5]

    /// Levels already warned about since the Mac was last on mains power.
    private(set) var warned: Set<Int> = []

    /// The level to warn about for this reading, or nil if nothing is due.
    /// Starting below several levels at once warns for the lowest only.
    /// Plugging in arms every level again.
    mutating func levelDue(percent: Int, onBattery: Bool) -> Int? {
        guard onBattery else {
            warned.removeAll()
            return nil
        }
        let crossed = Self.levels.filter { percent <= $0 }
        guard let lowest = crossed.last, !warned.contains(lowest) else { return nil }
        warned.formUnion(crossed)
        return lowest
    }
}

// MARK: - Warning

/// Covers every screen in red when the battery runs low on battery power.
///
/// It is meant to be impossible to miss or to wave away by reflex: it goes only
/// when the pointer (or the space bar) is held down for five seconds, or when
/// the charger is plugged in.
///
/// To see it without running the battery down, launch the app with
/// `WATTMETER_PREVIEW_LOW_BATTERY` set to a percentage, for example 15.
final class LowBatteryWarning: ObservableObject {
    static let enabledKey = "WattMeter.lowBatteryWarning"
    static let holdSeconds = 5.0

    @Published fileprivate(set) var level = LowBatteryPolicy.levels[0]
    @Published fileprivate(set) var percent = 0
    @Published fileprivate(set) var minutesLeft: Int?
    /// How far through the hold the user is, 0 to 1.
    @Published fileprivate(set) var holdProgress = 0.0

    /// Called just before the warning appears, so the app can close its popover.
    var onWillShow: () -> Void = {}

    private(set) var isShowing = false
    private var isPreview = false
    private var policy = LowBatteryPolicy()
    private var windows: [NSWindow] = []
    private var holdStart: Date?
    private var holdTimer: Timer?
    private var previousApp: NSRunningApplication?
    private var screenObserver: NSObjectProtocol?

    var isEnabled: Bool {
        UserDefaults.standard.object(forKey: Self.enabledKey) as? Bool ?? true
    }

    init() {
        screenObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            guard let self, self.isShowing else { return }
            self.rebuildWindows()
        }
    }

    deinit {
        if let screenObserver { NotificationCenter.default.removeObserver(screenObserver) }
    }

    /// Feed every reading through here.
    func update(with snap: PowerSnapshot, minutesLeft: Int?) {
        // A reading with no battery voltage is not a real battery level.
        guard snap.batteryVoltageV > 0, !isPreview else { return }
        let onBattery = !snap.externalConnected
        // Levels are marked as warned even while the setting is off, so turning
        // it on at 15% does not bring the warning up at once.
        let due = policy.levelDue(percent: snap.batteryPercent, onBattery: onBattery)

        if isShowing {
            if !onBattery {
                dismiss(reason: "charger plugged in")
                return
            }
            if let due, level != due { level = due }
            if percent != snap.batteryPercent { percent = snap.batteryPercent }
            if self.minutesLeft != minutesLeft { self.minutesLeft = minutesLeft }
        } else if let due, isEnabled {
            show(level: due, percent: snap.batteryPercent, minutesLeft: minutesLeft)
        }
    }

    /// Shows the warning as it would look at this level, whatever the battery is doing.
    func preview(percent: Int) {
        let percent = max(0, min(100, percent))
        isPreview = true
        show(level: LowBatteryPolicy.levels.last { percent <= $0 } ?? LowBatteryPolicy.levels[0], percent: percent, minutesLeft: nil)
    }

    private func show(level: Int, percent: Int, minutesLeft: Int?) {
        self.level = level
        self.percent = percent
        self.minutesLeft = minutesLeft
        holdProgress = 0
        onWillShow()
        let front = NSWorkspace.shared.frontmostApplication
        previousApp = front?.processIdentifier == ProcessInfo.processInfo.processIdentifier ? nil : front
        isShowing = true
        NSLog("WattMeter: low battery warning shown at %d%% (level %d)", percent, level)
        rebuildWindows()
    }

    private func dismiss(reason: String) {
        guard isShowing else { return }
        isShowing = false
        isPreview = false
        endHold()
        windows.forEach { $0.orderOut(nil) }
        windows.removeAll()
        NSLog("WattMeter: low battery warning dismissed (%@)", reason)
        // Hand the keyboard back to whatever the user was in.
        previousApp?.activate()
        previousApp = nil
    }

    /// One window per screen. Called again when screens come and go.
    private func rebuildWindows() {
        windows.forEach { $0.orderOut(nil) }
        windows = NSScreen.screens.map { screen in
            let window = WarningWindow(contentRect: screen.frame, styleMask: .borderless, backing: .buffered, defer: false)
            window.setFrame(screen.frame, display: false)
            // Above the menu bar, the Dock and full-screen apps; below the lock screen.
            window.level = .screenSaver
            window.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
            window.isOpaque = true
            window.backgroundColor = .black
            window.hasShadow = false
            window.isMovable = false
            window.isReleasedWhenClosed = false
            window.animationBehavior = .none

            let catcher = HoldCatcherView(frame: NSRect(origin: .zero, size: screen.frame.size))
            catcher.onPress = { [weak self] in self?.beginHold() }
            catcher.onRelease = { [weak self] in self?.endHold() }
            let hosting = NSHostingView(rootView: LowBatteryView(warning: self))
            hosting.frame = catcher.bounds
            hosting.autoresizingMask = [.width, .height]
            catcher.addSubview(hosting)
            window.contentView = catcher
            window.initialFirstResponder = catcher
            return window
        }
        guard !windows.isEmpty else { return }
        // Take the keyboard, so typing does not carry on unseen in the app underneath.
        NSApp.activate(ignoringOtherApps: true)
        windows.forEach { $0.orderFrontRegardless() }
        let main = windows.first { $0.frame == NSScreen.main?.frame } ?? windows[0]
        main.makeKeyAndOrderFront(nil)
    }

    // MARK: Holding

    private func beginHold() {
        guard isShowing, holdStart == nil else { return }
        holdStart = Date()
        let timer = Timer(timeInterval: 1.0 / 30.0, repeats: true) { [weak self] _ in self?.holdTick() }
        RunLoop.main.add(timer, forMode: .common)
        holdTimer = timer
    }

    private func holdTick() {
        guard let holdStart else { return }
        let progress = Date().timeIntervalSince(holdStart) / Self.holdSeconds
        if progress >= 1 {
            dismiss(reason: "held for \(Int(Self.holdSeconds)) seconds")
        } else {
            holdProgress = progress
        }
    }

    private func endHold() {
        holdTimer?.invalidate()
        holdTimer = nil
        holdStart = nil
        if holdProgress != 0 { holdProgress = 0 }
    }
}

/// A borderless window cannot normally take the keyboard; this one must, for the space bar.
private final class WarningWindow: NSWindow {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { true }
}

/// Sits over the whole screen and reports a press and its release, from the
/// pointer anywhere on the screen or from the space bar.
private final class HoldCatcherView: NSView {
    var onPress: () -> Void = {}
    var onRelease: () -> Void = {}
    private static let spaceKey: UInt16 = 49

    override var acceptsFirstResponder: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    // Every click lands here, not on the picture drawn on top.
    override func hitTest(_ point: NSPoint) -> NSView? { frame.contains(point) ? self : nil }

    override func mouseDown(with event: NSEvent) { onPress() }
    override func mouseUp(with event: NSEvent) { onRelease() }

    override func keyDown(with event: NSEvent) {
        // Swallow every key (no beep); only a fresh press of space counts.
        if event.keyCode == Self.spaceKey, !event.isARepeat { onPress() }
    }

    override func keyUp(with event: NSEvent) {
        if event.keyCode == Self.spaceKey { onRelease() }
    }
}

// MARK: - Picture

private struct LowBatteryView: View {
    @ObservedObject var warning: LowBatteryWarning

    private var title: String {
        switch warning.level {
        case ...5: return "Battery almost empty"
        case ...10: return "Battery very low"
        default: return "Battery low"
        }
    }

    private var advice: String {
        let plugIn = warning.level <= 5 ? "Plug in the charger now, or the Mac will go to sleep." : "Plug in the charger."
        guard let minutes = warning.minutesLeft else { return plugIn }
        let hours = minutes / 60
        let time = hours > 0 ? "\(hours) h \(minutes % 60) min" : "\(minutes) min"
        return "About \(time) left. \(plugIn)"
    }

    private var holding: Bool { warning.holdProgress > 0 }

    private var secondsToGo: Int {
        max(1, Int((LowBatteryWarning.holdSeconds * (1 - warning.holdProgress)).rounded(.up)))
    }

    var body: some View {
        GeometryReader { geo in
            // Everything is sized from the screen, so it is as big on a laptop as on a wall display.
            let unit = min(geo.size.width, geo.size.height) / 100
            ZStack {
                LinearGradient(
                    colors: [Color(red: 0.88, green: 0.06, blue: 0.08), Color(red: 0.60, green: 0.01, blue: 0.04)],
                    startPoint: .top,
                    endPoint: .bottom
                )
                VStack(spacing: unit * 2.2) {
                    Image(systemName: warning.level <= 10 ? "battery.0percent" : "battery.25percent")
                        .font(.system(size: unit * 11, weight: .bold))
                    Text(title.uppercased())
                        .font(.system(size: unit * 8.5, weight: .black))
                        .lineLimit(1)
                        .minimumScaleFactor(0.3)
                    Text("\(warning.percent)%")
                        .font(.system(size: unit * 20, weight: .black, design: .rounded))
                        .monospacedDigit()
                        .lineLimit(1)
                        .minimumScaleFactor(0.3)
                    Text(advice)
                        .font(.system(size: unit * 3, weight: .semibold))
                        .minimumScaleFactor(0.5)

                    ZStack {
                        Circle()
                            .stroke(.white.opacity(0.28), lineWidth: unit * 1.2)
                        Circle()
                            .trim(from: 0, to: warning.holdProgress)
                            .stroke(.white, style: StrokeStyle(lineWidth: unit * 1.2, lineCap: .round))
                            .rotationEffect(.degrees(-90))
                        Text(holding ? "\(secondsToGo)" : "HOLD")
                            .font(.system(size: unit * (holding ? 6 : 3), weight: .heavy, design: .rounded))
                            .monospacedDigit()
                    }
                    .frame(width: unit * 14, height: unit * 14)
                    .padding(.top, unit * 1.5)

                    Text(holding
                         ? "Keep holding…"
                         : "Press and hold anywhere for \(Int(LowBatteryWarning.holdSeconds)) seconds to dismiss. The space bar works too.")
                        .font(.system(size: unit * 2.1, weight: .medium))
                        .opacity(0.9)
                        .minimumScaleFactor(0.5)
                }
                .foregroundStyle(.white)
                .multilineTextAlignment(.center)
                .padding(unit * 4)
            }
        }
        .ignoresSafeArea()
    }
}
