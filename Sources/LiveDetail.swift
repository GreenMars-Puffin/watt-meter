import SwiftUI

struct DetailTile: View {
    let title: String
    let value: String
    var note: String = ""
    var color: Color = .primary

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title)
                .font(.system(size: 8.5, weight: .bold))
                .foregroundStyle(.secondary)
            Text(value)
                .font(.system(size: 16, weight: .bold, design: .rounded))
                .monospacedDigit()
                .foregroundStyle(color)
                .lineLimit(1)
                .minimumScaleFactor(0.7)
            Text(note.isEmpty ? " " : note)
                .font(.system(size: 9.5))
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .minimumScaleFactor(0.8)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(9)
        .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 8))
    }
}

enum LiveLayerKeys {
    static let powerIn = "WattMeter.live.in"
    static let powerOut = "WattMeter.live.out"
    static let battery = "WattMeter.live.battery"
}

/// The Live tab at full size: power in, power out and battery flow over time,
/// the current session's totals and what the hardware is using now.
struct LiveDetailView: View {
    @ObservedObject var monitor: PowerMonitor
    @ObservedObject var store: EnergyStore
    @ObservedObject var insights: InsightsEngine
    let onOpenRow: (String) -> Void
    @State private var range: RangeChoice = .fifteenMinutes
    @State private var offset: Double = 0
    @AppStorage(LiveLayerKeys.powerIn) private var showIn = true
    @AppStorage(LiveLayerKeys.powerOut) private var showOut = true
    @AppStorage(LiveLayerKeys.battery) private var showBattery = true

    private var snap: PowerSnapshot { monitor.snapshot }

    var body: some View {
        let latest = store.latest ?? Date().timeIntervalSince1970
        let maxOffset = max(0, EnergyStore.window - range.rawValue)
        let clampedOffset = min(offset, maxOffset)
        let end = latest - clampedOffset + (clampedOffset == 0 ? 1 : 0)
        let start = end - range.rawValue

        VStack(alignment: .leading, spacing: 12) {
            tiles

            if !insights.alerts.isEmpty {
                AlertBanners(alerts: insights.alerts)
            }

            HStack(spacing: 8) {
                Picker("", selection: $range) {
                    ForEach(RangeChoice.allCases) { Text($0.title).tag($0) }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .frame(maxWidth: 380)
                Spacer()
                LayerToggle(title: "Power in", color: .green, isOn: $showIn)
                LayerToggle(title: "Power out", color: .orange, isOn: $showOut)
                LayerToggle(title: "Battery flow", color: .cyan, isOn: $showBattery)
                Text(clampedOffset == 0 ? "Live" : "Ending \(EnergyBrowserView.clock.string(from: Date(timeIntervalSince1970: end)))")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(clampedOffset == 0 ? Color.green : Color.secondary)
                    .frame(minWidth: 40, alignment: .trailing)
            }

            LivePowerChart(store: store, start: start, end: end, showIn: showIn, showOut: showOut, showBattery: showBattery, offset: $offset, maxOffset: maxOffset)
                .frame(minHeight: 220, maxHeight: .infinity)

            if maxOffset > 0 {
                HStack(spacing: 8) {
                    Text("Scroll or drag the chart to move through time")
                        .font(.system(size: 10))
                        .foregroundStyle(.secondary)
                    Text("Earlier").font(.system(size: 10)).foregroundStyle(.secondary)
                    Slider(
                        value: Binding(get: { maxOffset - clampedOffset }, set: { offset = max(0, maxOffset - $0) }),
                        in: 0...maxOffset
                    )
                    Text("Now").font(.system(size: 10)).foregroundStyle(.secondary)
                    if clampedOffset > 0 {
                        Button("Jump to now") { offset = 0 }.controlSize(.small)
                    }
                }
            }

            HStack(alignment: .top, spacing: 12) {
                SessionCardView(session: insights.session, snap: snap)
                    .frame(maxWidth: .infinity)
                hardwareCard
                    .frame(maxWidth: .infinity)
            }
        }
        .padding(16)
    }

    private var tiles: some View {
        let stateColor: Color
        switch snap.flowState {
        case .charging: stateColor = .green
        case .drainingOnBattery: stateColor = .orange
        case .drainingOnAC: stateColor = .yellow
        case .holdingOnAC: stateColor = .cyan
        }
        let estimate = insights.estimate.map { formatDuration(minutes: $0.minutes) + ($0.toFull ? " to full" : " left") } ?? ""
        return HStack(spacing: 8) {
            DetailTile(
                title: "POWER IN",
                value: String(format: "%.1f W", snap.wattsIn),
                note: snap.externalConnected ? "\(snap.adapterRatedWatts) W · \(snap.charger.negotiationLabel)" : "Unplugged",
                color: snap.wattsIn >= 0.5 ? .green : .secondary
            )
            DetailTile(title: "POWER OUT", value: String(format: "%.1f W", snap.wattsOut), note: "what the Mac is using", color: .orange)
            DetailTile(
                title: "BATTERY FLOW",
                value: String(format: "%+.1f W", snap.batteryWatts),
                note: String(format: "%.2f V · %+.2f A", snap.batteryVoltageV, snap.batteryCurrentA),
                color: stateColor
            )
            DetailTile(title: "LEVEL", value: "\(snap.batteryPercent)%", note: estimate.isEmpty ? snap.flowState.label : estimate, color: stateColor)
            DetailTile(
                title: "TEMPERATURE",
                value: snap.temperatureC.map { String(format: "%.1f °C", $0) } ?? "—",
                note: "battery",
                color: (snap.temperatureC ?? 0) >= 41 ? .red : ((snap.temperatureC ?? 0) >= 38 ? .orange : .primary)
            )
            DetailTile(
                title: "SCREEN BACKLIGHT",
                value: snap.backlightWatts.map { String(format: "%.1f W", $0) } ?? "—",
                note: snap.lidClosed ? "lid closed" : "lid open"
            )
        }
    }

    private var hardwareCard: some View {
        let rows = store.currentHardware()
        return VStack(alignment: .leading, spacing: 5) {
            HStack {
                Text("RIGHT NOW BY HARDWARE")
                    .font(.system(size: 9.5, weight: .bold))
                    .foregroundStyle(.secondary)
                Spacer()
                Text("NOW").frame(width: 60, alignment: .trailing)
                Text("2 MIN").frame(width: 60, alignment: .trailing)
            }
            .font(.system(size: 8.5, weight: .bold))
            .foregroundStyle(.secondary)

            ForEach(rows.prefix(7)) { row in
                Button {
                    onOpenRow(row.name)
                } label: {
                    HStack(spacing: 6) {
                        AppIconView(name: row.name, bundlePath: row.bundlePath, size: 15)
                        Text(row.name)
                            .lineLimit(1)
                            .frame(maxWidth: .infinity, alignment: .leading)
                        Text(formatPower(row.watts)).frame(width: 60, alignment: .trailing)
                        Text(formatPower(row.twoMinuteAverage)).fontWeight(.semibold).frame(width: 60, alignment: .trailing)
                    }
                    .font(.system(size: 11))
                    .monospacedDigit()
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help("Open \(row.name) in Power Usage")
            }
            if rows.isEmpty {
                Text("Collecting the first samples…")
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(10)
        .background(Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 10))
    }
}

/// Power in, power out and battery flow against time, with a hover readout.
private struct LivePowerChart: View {
    @ObservedObject var store: EnergyStore
    let start: Double
    let end: Double
    let showIn: Bool
    let showOut: Bool
    let showBattery: Bool
    @Binding var offset: Double
    let maxOffset: Double
    @State private var hover: CGPoint?

    private let left: CGFloat = 46
    private let bottom: CGFloat = 18
    private let top: CGFloat = 8

    var body: some View {
        GeometryReader { geo in
            let plotW = max(10, geo.size.width - left)
            let plotH = max(10, geo.size.height - bottom - top)
            let span = end - start
            let count = max(2, min(Int(plotW / 1.5), Int(span / EnergyStore.sampleInterval)))
            let buckets = store.powerBuckets(start: start, end: end, count: count)
            let filled = buckets.filter { $0.count > 0 }
            var values: [Double] = [1]
            let _ = {
                if showIn { values += filled.map(\.wattsIn) }
                if showOut { values += filled.map(\.wattsOut) }
                if showBattery { values += filled.map(\.battery) }
            }()
            let hi = EnergyChart.niceCeiling(values.max() ?? 1)
            let lowest = showBattery ? min(0, filled.map(\.battery).min() ?? 0) : 0
            let lo = lowest < 0 ? -EnergyChart.niceCeiling(-lowest) : 0
            let breakAfter = max(20.0, span / Double(count) * 2.5)
            let xFor: (Double) -> CGFloat = { left + CGFloat(($0 - start) / span) * plotW }
            let yFor: (Double) -> CGFloat = { top + plotH - CGFloat(($0 - lo) / (hi - lo)) * plotH }

            ZStack(alignment: .topLeading) {
                Canvas { ctx, _ in
                    for step in 0...4 {
                        let value = lo + (hi - lo) * Double(step) / 4.0
                        var line = Path()
                        line.move(to: CGPoint(x: left, y: yFor(value)))
                        line.addLine(to: CGPoint(x: left + plotW, y: yFor(value)))
                        ctx.stroke(line, with: .color(.secondary.opacity(0.16)), lineWidth: 0.6)
                        ctx.draw(Text(String(format: "%.0f W", value)).font(.system(size: 9)).foregroundColor(.secondary), at: CGPoint(x: left - 5, y: yFor(value)), anchor: .trailing)
                    }
                    if lo < 0 {
                        var zero = Path()
                        zero.move(to: CGPoint(x: left, y: yFor(0)))
                        zero.addLine(to: CGPoint(x: left + plotW, y: yFor(0)))
                        ctx.stroke(zero, with: .color(.secondary.opacity(0.5)), lineWidth: 0.8)
                    }
                    let formatter = span <= 900 ? EnergyBrowserView.clock : EnergyChart.shortClock
                    for step in 0...4 {
                        let t = start + span * Double(step) / 4.0
                        let anchor: UnitPoint = step == 0 ? .topLeading : (step == 4 ? .topTrailing : .top)
                        ctx.draw(Text(formatter.string(from: Date(timeIntervalSince1970: t))).font(.system(size: 9)).foregroundColor(.secondary), at: CGPoint(x: xFor(t), y: top + plotH + 4), anchor: anchor)
                    }

                    func draw(_ value: (EnergyStore.PowerBucket) -> Double, color: Color, fill: Bool) {
                        var line = Path()
                        var area = Path()
                        var lastTime: Double?
                        var runStart: CGFloat = 0
                        var runEnd: CGFloat = 0
                        var open = false
                        func close() {
                            guard open else { return }
                            if fill {
                                area.addLine(to: CGPoint(x: runEnd, y: yFor(0)))
                                area.addLine(to: CGPoint(x: runStart, y: yFor(0)))
                                area.closeSubpath()
                            }
                            open = false
                        }
                        for b in filled {
                            let p = CGPoint(x: xFor(b.time), y: yFor(value(b)))
                            if let lt = lastTime, b.time - lt <= breakAfter, open {
                                line.addLine(to: p)
                                if fill { area.addLine(to: p) }
                            } else {
                                close()
                                line.move(to: p)
                                if fill { area.move(to: p) }
                                runStart = p.x
                                open = true
                            }
                            runEnd = p.x
                            lastTime = b.time
                        }
                        close()
                        if fill { ctx.fill(area, with: .color(color.opacity(0.13))) }
                        ctx.stroke(line, with: .color(color), style: StrokeStyle(lineWidth: 1.5, lineCap: .round, lineJoin: .round))
                    }
                    if showIn { draw({ $0.wattsIn }, color: .green, fill: true) }
                    if showBattery { draw({ $0.battery }, color: .cyan, fill: false) }
                    if showOut { draw({ $0.wattsOut }, color: .orange, fill: false) }

                    if filled.isEmpty {
                        ctx.draw(Text("No samples in this period").font(.system(size: 11)).foregroundColor(.secondary), at: CGPoint(x: left + plotW / 2, y: top + plotH / 2))
                    }
                    if let hover, hover.x >= left, let b = nearest(filled, x: hover.x, xFor: xFor) {
                        var rule = Path()
                        rule.move(to: CGPoint(x: xFor(b.time), y: top))
                        rule.addLine(to: CGPoint(x: xFor(b.time), y: top + plotH))
                        ctx.stroke(rule, with: .color(.primary.opacity(0.35)), lineWidth: 0.8)
                    }
                }

                if let hover, hover.x >= left, let b = nearest(filled, x: hover.x, xFor: xFor) {
                    let text = EnergyBrowserView.clock.string(from: Date(timeIntervalSince1970: b.time))
                        + String(format: "  ·  in %.1f W  ·  out %.1f W  ·  battery %+.1f W", b.wattsIn, b.wattsOut, b.battery)
                    Text(text)
                        .font(.system(size: 10.5, weight: .medium))
                        .monospacedDigit()
                        .padding(.horizontal, 7)
                        .padding(.vertical, 3)
                        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 5))
                        .fixedSize()
                        .position(x: min(max(xFor(b.time), left + 170), geo.size.width - 170), y: top + 10)
                }
            }
            .contentShape(Rectangle())
            .onContinuousHover { phase in
                switch phase {
                case .active(let point): hover = point
                case .ended: hover = nil
                }
            }
            .modifier(TimelinePanning(offset: $offset, maxOffset: maxOffset, secondsPerPoint: span / Double(plotW), isHovering: hover != nil))
        }
        .padding(8)
        .background(Color.primary.opacity(0.035), in: RoundedRectangle(cornerRadius: 10))
    }

    private func nearest(_ buckets: [EnergyStore.PowerBucket], x: CGFloat, xFor: (Double) -> CGFloat) -> EnergyStore.PowerBucket? {
        buckets.min(by: { abs(xFor($0.time) - x) < abs(xFor($1.time) - x) }).flatMap { abs(xFor($0.time) - x) <= 40 ? $0 : nil }
    }
}
