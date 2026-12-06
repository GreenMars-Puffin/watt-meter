import AppKit
import SwiftUI

enum DetailSection: String, CaseIterable, Identifiable {
    // Same order as the tabs in the menu bar popover.
    case live
    case charger
    case usage
    case battery

    var id: String { rawValue }

    var title: String {
        switch self {
        case .live: return "Live"
        case .usage: return "Power Usage"
        case .charger: return "Charger"
        case .battery: return "Battery History"
        }
    }

    var symbol: String {
        switch self {
        case .live: return "waveform.path.ecg"
        case .usage: return "bolt.fill"
        case .charger: return "powerplug.fill"
        case .battery: return "battery.75percent"
        }
    }

    var shortcut: KeyEquivalent {
        switch self {
        case .live: return "1"
        case .charger: return "2"
        case .usage: return "3"
        case .battery: return "4"
        }
    }
}

final class DetailState: ObservableObject {
    @Published var section: DetailSection = .usage
}

/// The one detail window: a switcher across the top, with the power-usage
/// browser and the battery history beneath it.
struct DetailRootView: View {
    @ObservedObject var state: DetailState
    @ObservedObject var monitor: PowerMonitor
    @ObservedObject var store: EnergyStore
    @ObservedObject var insights: InsightsEngine
    @ObservedObject var browserState: BrowserState

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 12) {
                Spacer()
                Picker("", selection: $state.section) {
                    ForEach(DetailSection.allCases) { section in
                        Label(section.title, systemImage: section.symbol).tag(section)
                    }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .frame(width: 560)
                .help("Switch view (⌘1 to ⌘4)")

                Spacer()

                // Invisible buttons that carry the keyboard shortcuts.
                ForEach(DetailSection.allCases) { section in
                    Button("") { state.section = section }
                        .keyboardShortcut(section.shortcut, modifiers: .command)
                        .opacity(0)
                        .frame(width: 0, height: 0)
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 10)

            Divider()

            switch state.section {
            case .live:
                LiveDetailView(monitor: monitor, store: store, insights: insights) { name in
                    browserState.selected = name
                    state.section = .usage
                }
            case .usage:
                EnergyBrowserView(store: store, state: browserState)
            case .charger:
                ChargerDetailView(monitor: monitor, insights: insights)
            case .battery:
                BatteryHistoryView(insights: insights, store: store)
            }
        }
        .frame(minWidth: 980, minHeight: 700)
        .onChange(of: state.section) { _, section in
            if section == .battery { insights.refreshLidFromLog() }
        }
    }
}

final class DetailWindow: NSObject {
    private var window: NSWindow?
    private let state = DetailState()
    private let browserState = BrowserState()
    private let monitor: PowerMonitor
    private let store: EnergyStore
    private let insights: InsightsEngine

    init(monitor: PowerMonitor, store: EnergyStore, insights: InsightsEngine) {
        self.monitor = monitor
        self.store = store
        self.insights = insights
    }

    var isVisible: Bool { window?.isVisible ?? false }

    /// Opens the window on a section; for power usage, optionally with one row selected.
    func show(_ section: DetailSection, selecting name: String? = nil) {
        if let name { browserState.selected = name }
        state.section = section
        if section == .battery { insights.refreshLidFromLog() }

        if window == nil {
            let w = NSWindow(
                contentRect: NSRect(x: 0, y: 0, width: 1100, height: 800),
                styleMask: [.titled, .closable, .miniaturizable, .resizable],
                backing: .buffered,
                defer: false
            )
            w.title = "WattMeter"
            w.isReleasedWhenClosed = false
            w.contentViewController = NSHostingController(
                rootView: DetailRootView(state: state, monitor: monitor, store: store, insights: insights, browserState: browserState)
            )
            w.setContentSize(NSSize(width: 1100, height: 800))
            w.center()
            w.setFrameAutosaveName("WattMeterDetailWindow")
            window = w
        }
        NSApp.activate(ignoringOtherApps: true)
        window?.makeKeyAndOrderFront(nil)
    }
}
