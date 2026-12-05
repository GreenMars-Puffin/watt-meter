import SwiftUI

enum PopoverTab: String, CaseIterable, Identifiable {
    case live, charger, apps, battery
    var id: String { rawValue }

    var title: String {
        switch self {
        case .live: return "Live"
        case .charger: return "Charger"
        case .apps: return "Usage"
        case .battery: return "Battery"
        }
    }
}

func formatDuration(minutes: Int) -> String {
    let h = minutes / 60
    let m = minutes % 60
    return h > 0 ? "\(h)h \(m)m" : "\(m)m"
}

private struct SectionCard<Content: View>: View {
    let title: String
    @ViewBuilder var content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title)
                .font(.system(size: 9.5, weight: .bold))
                .foregroundStyle(.secondary)
            content
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(10)
        .background(Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 10))
    }
}

private struct InfoRow: View {
    let label: String
    let value: String
    var valueColor: Color = .primary

    var body: some View {
        HStack(alignment: .firstTextBaseline) {
            Text(label)
                .foregroundStyle(.secondary)
            Spacer(minLength: 8)
            Text(value)
                .fontWeight(.medium)
                .monospacedDigit()
                .foregroundStyle(valueColor)
                .multilineTextAlignment(.trailing)
        }
        .font(.system(size: 11))
    }
}

// MARK: - Alerts

struct AlertBanners: View {
    let alerts: [PowerAlert]

    var body: some View {
        VStack(spacing: 6) {
            ForEach(alerts) { alert in
                let color = color(for: alert.severity)
                HStack(alignment: .top, spacing: 8) {
                    Image(systemName: alert.severity == .info ? "info.circle.fill" : "exclamationmark.triangle.fill")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(color)
                        .padding(.top, 1)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(alert.title)
                            .font(.system(size: 11, weight: .semibold))
                        Text(alert.detail)
                            .font(.system(size: 10.5))
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    Spacer(minLength: 0)
                }
                .padding(8)
                .background(color.opacity(0.12), in: RoundedRectangle(cornerRadius: 8))
            }
        }
    }

    private func color(for severity: PowerAlert.Severity) -> Color {
        switch severity {
        case .info: return .blue
        case .warning: return .orange
        case .critical: return .red
        }
    }
}

// MARK: - Session

struct SessionCardView: View {
    let session: SessionStats?
    let snap: PowerSnapshot

    var body: some View {
        if let s = session {
            let minutes = Int(snap.timestamp.timeIntervalSince(s.start) / 60)
            let prefix = s.sinceLaunch
                ? "SINCE WATTMETER STARTED"
                : (s.onAC ? "SINCE PLUGGED IN" : "SINCE UNPLUGGED")
            SectionCard(title: "\(prefix) · \(formatDuration(minutes: minutes))") {
                if s.onAC {
                    InfoRow(label: "Energy from charger", value: formatEnergy(s.whIn))
                    InfoRow(label: "Added to battery", value: formatEnergy(s.whToBattery), valueColor: .green)
                    InfoRow(label: "Charger output", value: String(format: "peak %.1f W · average %.1f W", s.peakIn, s.avgIn))
                } else {
                    InfoRow(label: "Energy used", value: formatEnergy(s.whFromBattery), valueColor: .orange)
                    InfoRow(label: "Draw", value: String(format: "peak %.1f W · average %.1f W", s.peakUse, s.avgUse))
                }
                InfoRow(label: "Battery", value: "\(s.startPercent)% → \(snap.batteryPercent)%")
            }
        }
    }
}

// MARK: - Charger

struct ChargerTabView: View {
    let snap: PowerSnapshot
    @ObservedObject var insights: InsightsEngine
    @State private var nickname = ""
    @State private var editingKey = ""

    private var charger: ChargerInfo { snap.charger }

    var body: some View {
        if !charger.connected {
            SectionCard(title: "CHARGER") {
                Text("No charger connected. Plug one in to see what it offers, what was negotiated and how the cable is rated.")
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        } else {
            VStack(spacing: 8) {
                statusCard
                profileCard
                identityCard
                cableCard
            }
        }
    }

    private var statusColor: Color {
        switch charger.negotiation {
        case .powerDelivery: return .green
        case .basicTypeC, .legacyUSB: return .red
        default: return .secondary
        }
    }

    private var statusCard: some View {
        SectionCard(title: "CONNECTION") {
            HStack(spacing: 6) {
                Circle().fill(statusColor).frame(width: 7, height: 7)
                Text(charger.negotiationLabel)
                    .font(.system(size: 12, weight: .semibold))
                Spacer()
                Text("\(charger.ratedWatts) W")
                    .font(.system(size: 12, weight: .bold, design: .rounded))
                    .monospacedDigit()
            }

            let rated = Double(max(1, charger.ratedWatts))
            let fraction = min(1.0, snap.wattsIn / rated)
            VStack(alignment: .leading, spacing: 3) {
                GeometryReader { geo in
                    ZStack(alignment: .leading) {
                        Capsule().fill(Color.primary.opacity(0.1))
                        Capsule().fill(statusColor.opacity(0.85))
                            .frame(width: max(3, geo.size.width * fraction))
                    }
                }
                .frame(height: 6)
                Text(String(format: "Delivering %.1f of %d W (%.0f%%)", snap.wattsIn, charger.ratedWatts, fraction * 100))
                    .font(.system(size: 10.5))
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
            }

            let side = charger.orientationLabel.map { " · plug \($0)" } ?? ""
            InfoRow(label: "Port", value: charger.portLabel + side)

            if let drop = snap.lineDropV, let loss = snap.lineLossW, let nominal = charger.selected?.voltageV {
                let percent = max(0, drop) / nominal * 100
                let grade = percent < 4 ? "low" : (percent < 8 ? "typical" : "high")
                InfoRow(
                    label: "Voltage drop",
                    value: String(format: "%.2f V · %.1f W lost · %@", max(0, drop), loss, grade),
                    valueColor: percent >= 8 ? .orange : .primary
                )
            }
        }
    }

    private var profileCard: some View {
        SectionCard(title: "WHAT THE CHARGER OFFERS") {
            ForEach(charger.options) { option in
                HStack(spacing: 6) {
                    Image(systemName: option.isSelected ? "checkmark.circle.fill" : "circle")
                        .font(.system(size: 10))
                        .foregroundStyle(option.isSelected ? Color.green : Color.secondary.opacity(0.5))
                    Text(String(format: "%.0f V", option.voltageV))
                        .frame(width: 34, alignment: .leading)
                    Text(String(format: "%.2f A", option.maxCurrentA))
                        .foregroundStyle(.secondary)
                    Spacer()
                    Text(String(format: "%.0f W", option.maxPowerW))
                        .fontWeight(option.isSelected ? .bold : .regular)
                    if option.isSelected {
                        Text("in use")
                            .font(.system(size: 9.5, weight: .bold))
                            .foregroundStyle(.green)
                    }
                }
                .font(.system(size: 11))
                .monospacedDigit()
            }
            if charger.isFallback {
                Text("Only the 5 V fallback is on offer. A laptop charger in this state has not negotiated Power Delivery.")
                    .font(.system(size: 10.5))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private var identityCard: some View {
        SectionCard(title: "THIS CHARGER") {
            if let vid = charger.vendorID {
                let maker = charger.vendorName ?? String(format: "Vendor 0x%04X", vid)
                InfoRow(label: "Maker", value: maker + String(format: " · product 0x%04X", charger.productID ?? 0))
            } else {
                InfoRow(label: "Maker", value: "Does not identify itself", valueColor: .secondary)
            }

            if let record = insights.record {
                HStack {
                    Text("Name")
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                    TextField("Give it a name", text: $nickname)
                        .textFieldStyle(.roundedBorder)
                        .font(.system(size: 11))
                        .onSubmit { insights.setNickname(nickname) }
                }
                .onAppear { sync(record) }
                .onChange(of: record.key) { _, _ in sync(record) }

                InfoRow(label: "Seen", value: "\(record.sessions) session\(record.sessions == 1 ? "" : "s") with this cable")
                let typical = record.typicalWatts.map { String(format: " · usually %.0f W", $0) } ?? ""
                InfoRow(label: "Best output", value: String(format: "%.1f W", record.bestWatts) + typical)
            } else {
                Text("Learning this charger…")
                    .font(.system(size: 10.5))
                    .foregroundStyle(.secondary)
            }
        }
    }

    private func sync(_ record: ChargerRecord) {
        if editingKey != record.key {
            editingKey = record.key
            nickname = record.nickname
        }
    }

    @ViewBuilder
    private var cableCard: some View {
        if let cable = charger.cable {
            SectionCard(title: "CABLE") {
                if cable.hasEMarker {
                    InfoRow(label: "Type", value: cable.typeDescription + (cable.lengthHint.map { " · \($0)" } ?? ""))
                    InfoRow(
                        label: "Power rating",
                        value: String(format: "%.0f A · up to %d W", cable.maxCurrentA, cable.maxPowerW) + (cable.eprCapable ? " (EPR)" : "")
                    )
                    InfoRow(label: "Data", value: cable.dataSpeed)
                    if cable.vendorID != 0 {
                        InfoRow(label: "Maker", value: cable.vendorName ?? String(format: "Vendor 0x%04X", cable.vendorID))
                    } else {
                        InfoRow(label: "Maker", value: "Not stated by the cable", valueColor: .secondary)
                    }
                } else {
                    InfoRow(label: "Type", value: "No identification chip")
                    InfoRow(label: "Power rating", value: "3 A · up to 60 W")
                }

                let chargerMaxA = charger.options.map(\.maxCurrentA).max() ?? 0
                if chargerMaxA > cable.maxCurrentA + 0.05 {
                    Text(String(format: "This cable limits the charger: it offers up to %.2f A but the cable carries %.0f A.", chargerMaxA, cable.maxCurrentA))
                        .font(.system(size: 10.5))
                        .foregroundStyle(.orange)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }
}

// MARK: - Apps

struct AppsTabView: View {
    @ObservedObject var store: EnergyStore
    let onOpen: (String?) -> Void

    var body: some View {
        let hardware = store.currentHardware()
        let apps = store.currentRates(limit: 7)
        VStack(spacing: 8) {
            SectionCard(title: "BY HARDWARE") {
                if hardware.isEmpty {
                    Text("Collecting the first samples…")
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                } else {
                    columnHeader
                    ForEach(hardware) { item in
                        row(item, emphasised: false, bar: nil)
                    }
                    Rectangle()
                        .fill(Color.primary.opacity(0.55))
                        .frame(height: 1)
                        .padding(.vertical, 1)
                    row(store.totalRate(), emphasised: true, bar: nil)
                }
            }

            SectionCard(title: "BY APP · WHAT IS USING THE PROCESSOR") {
                if apps.isEmpty {
                    Text("Collecting the first samples…")
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                } else {
                    columnHeader
                    let top = max(0.05, apps.map(\.twoMinuteAverage).max() ?? 0.05)
                    ForEach(apps) { item in
                        row(item, emphasised: false, bar: min(1, item.twoMinuteAverage / top))
                    }
                }
                Button("Open 24-hour history…") { onOpen(nil) }
                    .buttonStyle(.link)
                    .font(.system(size: 11))
                    .padding(.top, 2)
            }
        }
    }

    private var columnHeader: some View {
        HStack {
            Spacer()
            Text("NOW").frame(width: 54, alignment: .trailing)
            Text("2 MIN").frame(width: 54, alignment: .trailing)
            Text("1 HOUR").frame(width: 54, alignment: .trailing)
        }
        .font(.system(size: 8.5, weight: .bold))
        .foregroundStyle(.secondary)
    }

    private func row(_ item: AppRate, emphasised: Bool, bar: Double?) -> some View {
        Button {
            onOpen(item.name)
        } label: {
            HStack(spacing: 6) {
                AppIconView(name: item.name, bundlePath: item.bundlePath, size: 15)
                VStack(alignment: .leading, spacing: 2) {
                    Text(item.name)
                        .font(.system(size: 11, weight: emphasised ? .semibold : .regular))
                        .lineLimit(1)
                        .truncationMode(.tail)
                    if let bar {
                        GeometryReader { geo in
                            Capsule()
                                .fill(Color.orange.opacity(0.75))
                                .frame(width: max(2, geo.size.width * bar))
                        }
                        .frame(height: 2.5)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                Text(formatPower(item.watts))
                    .font(.system(size: 11))
                    .monospacedDigit()
                    .frame(width: 54, alignment: .trailing)
                Text(formatPower(item.twoMinuteAverage))
                    .font(.system(size: 11, weight: .semibold))
                    .monospacedDigit()
                    .frame(width: 54, alignment: .trailing)
                Text(formatPower(item.hourAverage))
                    .font(.system(size: 11))
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
                    .frame(width: 54, alignment: .trailing)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help("Open the 24-hour history for \(item.name)")
    }
}

// MARK: - Battery

struct BatteryTabView: View {
    let snap: PowerSnapshot
    @ObservedObject var insights: InsightsEngine

    var body: some View {
        VStack(spacing: 8) {
            SectionCard(title: "BATTERY") {
                if let estimate = insights.estimate {
                    let system = snap.timeRemainingMinutes.map { " (macOS says \(formatDuration(minutes: $0)))" } ?? ""
                    InfoRow(
                        label: estimate.toFull ? "Time to full" : "Time left",
                        value: formatDuration(minutes: estimate.minutes) + system
                    )
                }
                InfoRow(label: "Charge", value: String(format: "%.0f of %.0f mAh", snap.rawCurrentMAh, snap.rawMaxMAh))
                InfoRow(label: "Capacity when new", value: String(format: "%.0f mAh", snap.designMAh))
                InfoRow(label: "Health", value: "\(snap.healthPercent)% · \(snap.cycleCount) cycles")
                if let temp = snap.temperatureC {
                    InfoRow(
                        label: "Temperature",
                        value: String(format: "%.1f °C", temp),
                        valueColor: temp >= 41 ? .red : (temp >= 38 ? .orange : .primary)
                    )
                }
                InfoRow(
                    label: "Battery flow",
                    value: String(format: "%.2f V · %+.2f A", snap.batteryVoltageV, snap.batteryCurrentA)
                )
            }

            ChargeHistoryCard(charges: insights.charges, current: insights.currentCharge)
        }
    }
}

// MARK: - Charge history

private struct ChargeHistoryCard: View {
    let charges: [ChargeSession]
    let current: ChargeSession?
    @AppStorage("WattMeter.history.full") private var showFull = true
    @AppStorage("WattMeter.history.partial") private var showPartial = true
    @AppStorage("WattMeter.history.capacity") private var showCapacity = true

    private static let fullColor = Color.green
    private static let partialColor = Color.blue
    private static let capacityColor = Color.orange

    private static let dayFormat: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "MMM d"
        return f
    }()

    private static let rowFormat: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "MMM d HH:mm"
        return f
    }()

    var body: some View {
        let all = charges + (current.map { $0.isWorthKeeping ? [$0] : [] } ?? [])
        let shown = Array(all.suffix(40))
        SectionCard(title: "CHARGE HISTORY") {
            if shown.isEmpty {
                Text("No charges recorded yet. Each time the Mac is plugged in, the charge is added here.")
                    .font(.system(size: 10.5))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                HStack(spacing: 6) {
                    LayerToggle(title: "Full", color: Self.fullColor, isOn: $showFull)
                    LayerToggle(title: "Partial", color: Self.partialColor, isOn: $showPartial)
                    LayerToggle(title: "Capacity at full", color: Self.capacityColor, isOn: $showCapacity)
                    Spacer(minLength: 0)
                }

                ChargeHistoryChart(
                    sessions: shown,
                    currentID: current?.id,
                    showFull: showFull,
                    showPartial: showPartial,
                    showCapacity: showCapacity,
                    fullColor: Self.fullColor,
                    partialColor: Self.partialColor,
                    capacityColor: Self.capacityColor
                )
                .frame(height: 118)

                HStack {
                    Text(Self.dayFormat.string(from: shown[0].start))
                    Spacer()
                    Text(summary(shown))
                    Spacer()
                    Text(Self.dayFormat.string(from: shown[shown.count - 1].start))
                }
                .font(.system(size: 9.5))
                .foregroundStyle(.secondary)

                Divider().opacity(0.4)

                ForEach(Array(all.suffix(5).reversed())) { charge in
                    HStack(spacing: 6) {
                        Circle()
                            .fill(charge.reachedFull ? Self.fullColor : Self.partialColor)
                            .frame(width: 6, height: 6)
                        Text(Self.rowFormat.string(from: charge.start))
                            .foregroundStyle(.secondary)
                        Text("\(charge.startPercent) → \(charge.peakPercent)%")
                            .fontWeight(.medium)
                        Spacer(minLength: 4)
                        Text(detail(charge))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                    .font(.system(size: 10.5))
                    .monospacedDigit()
                }
            }
        }
    }

    private func summary(_ sessions: [ChargeSession]) -> String {
        let full = sessions.filter(\.reachedFull).count
        return "\(sessions.count) charges · \(full) full · \(sessions.count - full) partial"
    }

    private func detail(_ charge: ChargeSession) -> String {
        if charge.id == current?.id { return "charging now" }
        var parts: [String] = []
        if charge.reachedFull, let mAh = charge.fullMAh {
            parts.append(String(format: "full at %.0f mAh", mAh))
        } else if charge.reachedFull {
            parts.append("full")
        }
        if charge.whAdded >= 0.5 { parts.append(String(format: "%.0f Wh", charge.whAdded)) }
        let minutes = Int(charge.end.timeIntervalSince(charge.start) / 60)
        if minutes > 0 { parts.append(formatDuration(minutes: minutes)) }
        return parts.joined(separator: " · ")
    }
}

private struct LayerToggle: View {
    let title: String
    let color: Color
    @Binding var isOn: Bool

    var body: some View {
        Button {
            isOn.toggle()
        } label: {
            HStack(spacing: 4) {
                RoundedRectangle(cornerRadius: 2)
                    .fill(isOn ? color : Color.secondary.opacity(0.3))
                    .frame(width: 8, height: 8)
                Text(title)
                    .font(.system(size: 10, weight: .medium))
                    .foregroundStyle(isOn ? .primary : .secondary)
            }
            .padding(.horizontal, 6)
            .padding(.vertical, 3)
            .background(Color.primary.opacity(isOn ? 0.09 : 0.04), in: Capsule())
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help("Show or hide this layer")
    }
}

/// One bar per charge, from the level at plug-in to the highest level reached.
/// Full charges and partial charges are separate layers; a third layer plots
/// how many mAh the pack held each time it reported full.
private struct ChargeHistoryChart: View {
    let sessions: [ChargeSession]
    let currentID: Double?
    let showFull: Bool
    let showPartial: Bool
    let showCapacity: Bool
    let fullColor: Color
    let partialColor: Color
    let capacityColor: Color

    var body: some View {
        Canvas { ctx, size in
            let left: CGFloat = 26
            let right: CGFloat = 40
            let top: CGFloat = 5
            let bottom: CGFloat = 3
            let plotW = max(10, size.width - left - right)
            let plotH = max(10, size.height - top - bottom)
            let yFor: (Double) -> CGFloat = { top + plotH - CGFloat(min(100, max(0, $0)) / 100.0) * plotH }

            for level in [0.0, 50.0, 80.0, 100.0] {
                var line = Path()
                line.move(to: CGPoint(x: left, y: yFor(level)))
                line.addLine(to: CGPoint(x: left + plotW, y: yFor(level)))
                let dashed = level == 80
                ctx.stroke(line, with: .color(.secondary.opacity(dashed ? 0.3 : 0.18)), style: StrokeStyle(lineWidth: 0.6, dash: dashed ? [3, 3] : []))
                ctx.draw(Text("\(Int(level))%").font(.system(size: 8.5)).foregroundColor(.secondary), at: CGPoint(x: left - 4, y: yFor(level)), anchor: .trailing)
            }

            let slot = plotW / CGFloat(max(1, sessions.count))
            let barW = min(12, max(2, slot * 0.62))
            let xFor: (Int) -> CGFloat = { left + (CGFloat($0) + 0.5) * slot }

            for (i, s) in sessions.enumerated() {
                guard s.reachedFull ? showFull : showPartial else { continue }
                let y0 = yFor(Double(s.startPercent))
                let y1 = yFor(Double(s.peakPercent))
                let rect = CGRect(x: xFor(i) - barW / 2, y: min(y0, y1), width: barW, height: max(2, abs(y0 - y1)))
                let color = s.reachedFull ? fullColor : partialColor
                let path = Path(roundedRect: rect, cornerRadius: min(2, barW / 2))
                if s.id == currentID {
                    ctx.fill(path, with: .color(color.opacity(0.35)))
                    ctx.stroke(path, with: .color(color), lineWidth: 1)
                } else {
                    ctx.fill(path, with: .color(color.opacity(0.85)))
                }
            }

            // Capacity each time the pack reported full, on its own scale at the right.
            let points = sessions.enumerated().compactMap { i, s -> (Int, Double)? in
                guard s.reachedFull, let mAh = s.fullMAh, mAh > 0 else { return nil }
                return (i, mAh)
            }
            if showCapacity, !points.isEmpty {
                let values = points.map(\.1)
                let lo = (values.min() ?? 0) * 0.985
                let hi = max((values.max() ?? 1) * 1.015, lo + 1)
                let cy: (Double) -> CGFloat = { top + plotH - CGFloat(($0 - lo) / (hi - lo)) * plotH }
                var line = Path()
                for (n, point) in points.enumerated() {
                    let p = CGPoint(x: xFor(point.0), y: cy(point.1))
                    if n == 0 { line.move(to: p) } else { line.addLine(to: p) }
                }
                ctx.stroke(line, with: .color(capacityColor.opacity(0.8)), style: StrokeStyle(lineWidth: 1.2, lineJoin: .round))
                for point in points {
                    let p = CGPoint(x: xFor(point.0), y: cy(point.1))
                    ctx.fill(Path(ellipseIn: CGRect(x: p.x - 2.5, y: p.y - 2.5, width: 5, height: 5)), with: .color(capacityColor))
                }
                ctx.draw(Text(String(format: "%.0f", hi)).font(.system(size: 8.5)).foregroundColor(capacityColor), at: CGPoint(x: left + plotW + 4, y: top), anchor: .leading)
                ctx.draw(Text(String(format: "%.0f", lo)).font(.system(size: 8.5)).foregroundColor(capacityColor), at: CGPoint(x: left + plotW + 4, y: top + plotH), anchor: .leading)
                ctx.draw(Text("mAh").font(.system(size: 8.5)).foregroundColor(capacityColor), at: CGPoint(x: left + plotW + 4, y: top + plotH / 2), anchor: .leading)
            }
        }
    }
}
