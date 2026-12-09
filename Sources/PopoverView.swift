import SwiftUI

struct PopoverView: View {
    @ObservedObject var monitor: PowerMonitor
    @ObservedObject var prefs: PreferencesStore
    @ObservedObject var insights: InsightsEngine
    @ObservedObject var store: EnergyStore
    @ObservedObject var updater: Updater
    let onOpenApp: (String?) -> Void
    let onExport: () -> Void
    let onOpenBattery: () -> Void
    var onOpenSection: (DetailSection) -> Void = { _ in }
    let onQuit: () -> Void
    @AppStorage("WattMeter.popoverTab") private var tabRaw = PopoverTab.live.rawValue

    private var tab: PopoverTab { PopoverTab(rawValue: tabRaw) ?? .live }

    private var snap: PowerSnapshot { monitor.snapshot }

    private var accentColor: Color {
        switch snap.flowState {
        case .charging: return .green
        case .drainingOnBattery: return snap.batteryPercent <= 20 ? .red : .orange
        case .drainingOnAC: return .yellow
        case .holdingOnAC: return .cyan
        }
    }

    var body: some View {
        VStack(spacing: 12) {
            headerSection
            if !insights.alerts.isEmpty {
                AlertBanners(alerts: insights.alerts)
            }
            powerFlowGraphic

            Picker("", selection: $tabRaw) {
                ForEach(PopoverTab.allCases) { Text($0.title).tag($0.rawValue) }
            }
            .pickerStyle(.segmented)
            .labelsHidden()

            switch tab {
            case .live:
                metricsRow
                historyChart
                Button("Open live view…") { onOpenSection(.live) }
                    .buttonStyle(.link)
                    .font(.system(size: 11))
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.leading, 4)
                SessionCardView(session: insights.session, snap: snap)
                detailsFooter
            case .charger:
                ChargerTabView(snap: snap, insights: insights, onOpenDetail: { onOpenSection(.charger) })
            case .apps:
                AppsTabView(store: store, onOpen: onOpenApp)
            case .battery:
                BatteryTabView(snap: snap, insights: insights, onOpenHistory: onOpenBattery)
            }

            Divider().opacity(0.4)
            controlsRow
        }
        .padding(14)
        .frame(width: 372)
    }

    // MARK: - Header

    private var headerSection: some View {
        HStack(alignment: .center) {
            HStack(spacing: 8) {
                Text("\(snap.batteryPercent)%")
                    .font(.system(size: 24, weight: .bold, design: .rounded))
                    .monospacedDigit()

                HStack(spacing: 4) {
                    Image(systemName: stateSymbol)
                        .font(.system(size: 10, weight: .bold))
                    Text(snap.settling ? "Measuring…" : snap.flowState.label)
                        .font(.system(size: 11, weight: .semibold))
                }
                .foregroundStyle(accentColor)
                .padding(.horizontal, 8)
                .padding(.vertical, 3)
                .background(accentColor.opacity(0.14), in: Capsule())
            }

            Spacer()

            if let estimate = insights.estimate {
                Text(formatTime(estimate.minutes, isCharging: estimate.toFull))
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
                    .help("Estimated from the measured charge rate")
            } else if let mins = snap.timeRemainingMinutes {
                Text(formatTime(mins, isCharging: snap.isCharging))
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
            } else if snap.fullyCharged {
                Text("Full")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(.secondary)
            }
        }
    }

    private var stateSymbol: String {
        switch snap.flowState {
        case .charging: return "arrow.up.circle.fill"
        case .drainingOnBattery: return "arrow.down.circle.fill"
        case .drainingOnAC: return "exclamationmark.triangle.fill"
        case .holdingOnAC: return "powerplug.fill"
        }
    }

    // MARK: - Adaptive Power Flow Graphic

    private var powerFlowGraphic: some View {
        HStack(spacing: 0) {
            // Left Node: Adapter
            VStack(spacing: 4) {
                ZStack {
                    RoundedRectangle(cornerRadius: 8)
                        .fill(snap.externalConnected ? Color.green.opacity(0.14) : Color.secondary.opacity(0.1))
                        .frame(width: 44, height: 36)
                    Image(systemName: snap.externalConnected ? "powerplug.fill" : "powerplug")
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundStyle(snap.externalConnected ? .green : .secondary)
                }
                Text(snap.externalConnected ? "\(snap.adapterRatedWatts)W \(snap.charger.negotiation == .powerDelivery ? "PD" : "5V")" : "No AC")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(snap.externalConnected ? .primary : .secondary)
            }
            .frame(width: 62)

            // Arrow: Adapter -> Mac
            FlowArrowView(
                watts: snap.wattsIn,
                direction: snap.wattsIn >= 0.4 ? .right : .none,
                color: .green
            )

            // Center Node: Mac
            VStack(spacing: 4) {
                ZStack {
                    RoundedRectangle(cornerRadius: 8)
                        .fill(Color.primary.opacity(0.08))
                        .frame(width: 48, height: 36)
                    Image(systemName: "laptopcomputer")
                        .font(.system(size: 17, weight: .medium))
                        .foregroundStyle(.primary)
                }
                Text(String(format: "%.1fW use", snap.wattsOut))
                    .font(.system(size: 10, weight: .semibold))
                    .monospacedDigit()
            }
            .frame(width: 64)

            // Arrow: Mac <-> Battery
            FlowArrowView(
                watts: abs(snap.batteryWatts),
                direction: batteryArrowDirection,
                color: accentColor
            )

            // Right Node: Battery
            VStack(spacing: 4) {
                ZStack {
                    RoundedRectangle(cornerRadius: 8)
                        .fill(accentColor.opacity(0.14))
                        .frame(width: 44, height: 36)
                    BatteryMiniGauge(percent: snap.batteryPercent, color: accentColor)
                }
                Text("\(snap.batteryPercent)%")
                    .font(.system(size: 10, weight: .semibold))
                    .monospacedDigit()
                    .foregroundStyle(accentColor)
            }
            .frame(width: 62)
        }
        .padding(.vertical, 10)
        .padding(.horizontal, 6)
        .background(Color.primary.opacity(0.045), in: RoundedRectangle(cornerRadius: 10))
    }

    private var batteryArrowDirection: FlowDirection {
        if snap.batteryWatts > 0.4 {
            return .right // Into battery (charging)
        } else if snap.batteryWatts < -0.4 {
            return .left  // Out of battery into Mac (draining)
        } else {
            return .none
        }
    }

    // MARK: - Metrics Row

    private var metricsRow: some View {
        HStack(spacing: 8) {
            MetricCard(
                title: "WATT IN",
                value: formatWatts(snap.wattsIn),
                subtitle: snap.externalConnected && snap.adapterVoltageV > 0
                    ? String(format: "%.1fV · %.2fA", snap.adapterVoltageV, snap.adapterCurrentA)
                    : "Unplugged",
                color: snap.wattsIn >= 0.4 ? .green : .secondary
            )

            MetricCard(
                title: "WATT OUT",
                value: formatWatts(snap.wattsOut),
                subtitle: "System load",
                color: snap.flowState.isDraining ? accentColor : .primary
            )

            MetricCard(
                title: "BATTERY",
                value: formatSignedWatts(snap.batteryWatts),
                subtitle: snap.flowState == .charging ? "Filling" : (snap.flowState.isDraining ? "Draining" : "Steady"),
                color: accentColor
            )
        }
    }

    // MARK: - Live Sparkline Chart

    private var historyChart: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack {
                Text("LIVE POWER")
                    .font(.system(size: 9.5, weight: .bold))
                    .foregroundStyle(.secondary)
                Spacer()
                HStack(spacing: 10) {
                    LegendDot(color: .green, label: "In")
                    LegendDot(color: .orange, label: "Out")
                }
            }

            PowerSparkline(samples: monitor.history)
                .frame(height: 52)
        }
        .padding(10)
        .background(Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 10))
    }

    // MARK: - Details Footer

    private var detailsFooter: some View {
        VStack(spacing: 4) {
            HStack {
                Text("Adapter")
                    .foregroundStyle(.secondary)
                Spacer()
                if snap.externalConnected {
                    HStack(spacing: 5) {
                        Text("\(snap.adapterRatedWatts)W · \(snap.charger.negotiationLabel)")
                            .fontWeight(.medium)
                        if snap.isSlowChargerOnMBP {
                            Text("Slow")
                                .font(.system(size: 9.5, weight: .bold))
                                .foregroundStyle(.orange)
                                .padding(.horizontal, 5)
                                .padding(.vertical, 1)
                                .background(Color.orange.opacity(0.15), in: Capsule())
                        }
                    }
                } else {
                    Text("Battery Power")
                        .foregroundStyle(.secondary)
                }
            }
            .font(.system(size: 11))

            HStack {
                Text("Battery Health")
                    .foregroundStyle(.secondary)
                Spacer()
                let tempStr = snap.temperatureC.map { String(format: " · %.1f°C", $0) } ?? ""
                Text("\(snap.healthPercent)% · \(snap.cycleCount) cycles\(tempStr)")
                    .fontWeight(.medium)
                    .monospacedDigit()
            }
            .font(.system(size: 11))
        }
        .padding(.horizontal, 2)
    }

    // MARK: - Controls

    private var controlsRow: some View {
        VStack(spacing: 8) {
            HStack {
                Text("Menu Bar")
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                Spacer()
                Picker("", selection: $prefs.style) {
                    Text("Stacked").tag(MenuBarStyle.stacked)
                    Text("Inline").tag(MenuBarStyle.inline)
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .frame(width: 140)
            }

            HStack(spacing: 12) {
                Toggle("Show %", isOn: $prefs.showPercent)
                    .toggleStyle(.checkbox)
                    .font(.system(size: 11))

                Toggle("Start at Login", isOn: $prefs.launchAtLogin)
                    .toggleStyle(.checkbox)
                    .font(.system(size: 11))

                Toggle("Alerts", isOn: $prefs.alertsEnabled)
                    .toggleStyle(.checkbox)
                    .font(.system(size: 11))
                    .help("Notify when charging falls back to 5 V, the battery drains while plugged in, the charger underperforms or the battery runs hot")

                Spacer()
            }

            HStack {
                Toggle("Full-screen low battery warning", isOn: $prefs.lowBatteryWarning)
                    .toggleStyle(.checkbox)
                    .font(.system(size: 11))
                    .help("Cover the screen in red when the battery falls to 20%, 10% and 5%. It goes when you hold it for 5 seconds or plug in the charger.")
                Spacer()
            }

            HStack(spacing: 8) {
                Toggle("Update automatically", isOn: $prefs.autoUpdate)
                    .toggleStyle(.checkbox)
                    .font(.system(size: 11))
                    .help("Install new releases from GitHub as they appear. Each download is checked for GreenMars's signature and Apple's notarisation first.")
                Spacer()
                updateStatus
            }

            HStack(spacing: 12) {
                Button("Export CSV…") {
                    onExport()
                }
                .buttonStyle(.borderless)
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(.secondary)
                .help("Save the last 24 hours of power readings as CSV")

                Spacer()

                Button("Quit") {
                    onQuit()
                }
                .buttonStyle(.borderless)
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(.secondary)
            }
        }
    }

    @ViewBuilder
    private var updateStatus: some View {
        switch updater.state {
        case .available(let version):
            Button(updater.isReleaseBuild ? "Install \(version)" : "Version \(version) available") { updater.installPending() }
                .buttonStyle(.link)
                .font(.system(size: 11, weight: .medium))
                .help(updater.isReleaseBuild ? "Download, check and install the update, then relaunch" : "This copy was built locally. Opens the releases page.")
        case .failed(let message):
            Button(message) { updater.check(userInitiated: true) }
                .buttonStyle(.link)
                .font(.system(size: 10.5))
                .foregroundStyle(.orange)
                .lineLimit(1)
                .help("Try again")
        case .checking, .downloading, .restarting:
            Text(updater.statusText)
                .font(.system(size: 10.5))
                .foregroundStyle(.secondary)
        case .idle, .upToDate:
            Button(updater.state == .upToDate ? "Version \(updater.currentVersion) · up to date" : "Version \(updater.currentVersion)") {
                updater.check(userInitiated: true)
            }
            .buttonStyle(.plain)
            .font(.system(size: 10.5))
            .foregroundStyle(.secondary)
            .help("Check for updates now")
        }
    }

    // MARK: - Helpers

    private func formatWatts(_ w: Double) -> String {
        if w < 0.05 { return "0.0 W" }
        return String(format: "%.1f W", w)
    }

    private func formatSignedWatts(_ w: Double) -> String {
        if abs(w) < 0.05 { return "0.0 W" }
        let sign = w > 0 ? "+" : "-"
        return String(format: "%@%.1f W", sign, abs(w))
    }

    private func formatTime(_ mins: Int, isCharging: Bool) -> String {
        let h = mins / 60
        let m = mins % 60
        let duration = h > 0 ? "\(h)h \(m)m" : "\(m)m"
        return isCharging ? "\(duration) to full" : "\(duration) left"
    }
}

// MARK: - Subviews

private enum FlowDirection {
    case left
    case right
    case none
}

private struct FlowArrowView: View {
    let watts: Double
    let direction: FlowDirection
    let color: Color

    var body: some View {
        VStack(spacing: 2) {
            Text(watts >= 0.1 ? String(format: "%.1fW", watts) : "0W")
                .font(.system(size: 9.5, weight: .bold, design: .rounded))
                .monospacedDigit()
                .foregroundStyle(direction == .none ? .secondary : color)

            ZStack {
                if direction == .none {
                    Rectangle()
                        .fill(Color.secondary.opacity(0.25))
                        .frame(height: 1.5)
                        .padding(.horizontal, 4)
                } else {
                    HStack(spacing: 0) {
                        if direction == .left {
                            Image(systemName: "arrowtriangle.left.fill")
                                .font(.system(size: 7))
                                .foregroundStyle(color)
                        }
                        RoundedRectangle(cornerRadius: 1)
                            .fill(color.opacity(0.85))
                            .frame(height: 2.2)
                        if direction == .right {
                            Image(systemName: "arrowtriangle.right.fill")
                                .font(.system(size: 7))
                                .foregroundStyle(color)
                        }
                    }
                    .padding(.horizontal, 2)
                }
            }
            .frame(height: 10)
        }
        .frame(maxWidth: .infinity)
    }
}

private struct BatteryMiniGauge: View {
    let percent: Int
    let color: Color

    var body: some View {
        HStack(spacing: 1.5) {
            ZStack(alignment: .leading) {
                RoundedRectangle(cornerRadius: 3)
                    .stroke(color.opacity(0.85), lineWidth: 1.3)
                    .frame(width: 24, height: 13)
                RoundedRectangle(cornerRadius: 1.5)
                    .fill(color)
                    .frame(width: max(2, 19.0 * CGFloat(min(100, max(0, percent))) / 100.0), height: 8.5)
                    .padding(.leading, 2.5)
            }
            RoundedRectangle(cornerRadius: 1)
                .fill(color.opacity(0.85))
                .frame(width: 2, height: 5)
        }
    }
}

private struct MetricCard: View {
    let title: String
    let value: String
    let subtitle: String
    let color: Color

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(title)
                .font(.system(size: 9, weight: .bold))
                .foregroundStyle(.secondary)
            Text(value)
                .font(.system(size: 14, weight: .bold, design: .rounded))
                .monospacedDigit()
                .foregroundStyle(color)
                .lineLimit(1)
                .minimumScaleFactor(0.85)
            Text(subtitle)
                .font(.system(size: 9.5))
                .foregroundStyle(.secondary)
                .lineLimit(1)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(8)
        .background(Color.primary.opacity(0.045), in: RoundedRectangle(cornerRadius: 8))
    }
}

private struct LegendDot: View {
    let color: Color
    let label: String

    var body: some View {
        HStack(spacing: 4) {
            Circle()
                .fill(color)
                .frame(width: 6, height: 6)
            Text(label)
                .font(.system(size: 9.5, weight: .medium))
                .foregroundStyle(.secondary)
        }
    }
}

private struct PowerSparkline: View {
    let samples: [PowerSample]

    var body: some View {
        GeometryReader { geo in
            let w = geo.size.width
            let h = geo.size.height
            let maxVal = max(15.0, samples.map { max($0.wattsIn, $0.wattsOut) }.max() ?? 15.0)
            let ceiling = ceil(maxVal / 10.0) * 10.0

            ZStack(alignment: .topTrailing) {
                // Subtle horizontal reference lines
                Path { path in
                    for frac in [0.0, 0.5, 1.0] {
                        let y = h * frac
                        path.move(to: CGPoint(x: 0, y: y))
                        path.addLine(to: CGPoint(x: w, y: y))
                    }
                }
                .stroke(Color.secondary.opacity(0.15), style: StrokeStyle(lineWidth: 0.6, dash: [2, 2]))

                if samples.count >= 2 {
                    // Watt In area + line
                    sparkArea(values: samples.map(\.wattsIn), ceiling: ceiling, width: w, height: h)
                        .fill(LinearGradient(colors: [.green.opacity(0.22), .green.opacity(0.0)], startPoint: .top, endPoint: .bottom))
                    sparkLine(values: samples.map(\.wattsIn), ceiling: ceiling, width: w, height: h)
                        .stroke(Color.green, style: StrokeStyle(lineWidth: 1.6, lineCap: .round, lineJoin: .round))

                    // Watt Out line
                    sparkLine(values: samples.map(\.wattsOut), ceiling: ceiling, width: w, height: h)
                        .stroke(Color.orange, style: StrokeStyle(lineWidth: 1.6, lineCap: .round, lineJoin: .round))
                } else {
                    Text("Collecting samples…")
                        .font(.system(size: 10))
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                }

                Text("\(Int(ceiling))W")
                    .font(.system(size: 8.5, weight: .medium))
                    .foregroundStyle(.secondary.opacity(0.75))
                    .monospacedDigit()
                    .padding(.top, 1)
            }
        }
    }

    private func sparkLine(values: [Double], ceiling: Double, width: CGFloat, height: CGFloat) -> Path {
        Path { path in
            let step = width / CGFloat(max(1, values.count - 1))
            for (idx, val) in values.enumerated() {
                let x = CGFloat(idx) * step
                let y = height - CGFloat(min(1.0, max(0.0, val / ceiling))) * (height - 4) - 2
                if idx == 0 {
                    path.move(to: CGPoint(x: x, y: y))
                } else {
                    path.addLine(to: CGPoint(x: x, y: y))
                }
            }
        }
    }

    private func sparkArea(values: [Double], ceiling: Double, width: CGFloat, height: CGFloat) -> Path {
        var path = sparkLine(values: values, ceiling: ceiling, width: width, height: height)
        path.addLine(to: CGPoint(x: width, y: height))
        path.addLine(to: CGPoint(x: 0, y: height))
        path.closeSubpath()
        return path
    }
}
