import SwiftUI

/// The Charger tab at full size: the connected charger in detail on the left,
/// and on the right every charger the app has seen, with its output record
/// and the charges made with it.
struct ChargerDetailView: View {
    @ObservedObject var monitor: PowerMonitor
    @ObservedObject var insights: InsightsEngine
    @State private var selectedOptionID: String?
    @State private var selectedKey: String?
    @State private var forgetKey: String?

    private var snap: PowerSnapshot { monitor.snapshot }
    private var charger: ChargerInfo { snap.charger }

    private static let dateFormat: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "EEE MMM d, HH:mm"
        return f
    }()

    private static let dayFormat: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "MMM d, yyyy"
        return f
    }()

    var body: some View {
        HStack(alignment: .top, spacing: 0) {
            ScrollView {
                connectedColumn
                    .padding(16)
            }
            .frame(width: 350)
            Divider()
            libraryColumn
                .frame(minWidth: 0, maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                .clipped()
        }
    }

    private func card<Content: View>(_ title: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 7) {
            Text(title)
                .font(.system(size: 9.5, weight: .bold))
                .foregroundStyle(.secondary)
            content()
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(12)
        .background(Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 10))
    }

    private func fact(_ label: String, _ value: String, color: Color = .primary) -> some View {
        HStack(alignment: .firstTextBaseline) {
            Text(label).foregroundStyle(.secondary)
            Spacer(minLength: 8)
            Text(value)
                .fontWeight(.medium)
                .monospacedDigit()
                .foregroundStyle(color)
                .multilineTextAlignment(.trailing)
        }
        .font(.system(size: 12))
    }

    // MARK: - Connected charger

    private var statusColor: Color {
        switch charger.negotiation {
        case .powerDelivery: return .green
        case .basicTypeC, .legacyUSB: return .red
        default: return .secondary
        }
    }

    @ViewBuilder
    private var connectedColumn: some View {
        VStack(spacing: 10) {
            if !charger.connected {
                card("CONNECTED NOW") {
                    Text("No charger connected. Plug one in to see what it offers and what was negotiated. Chargers used before are listed on the right.")
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            } else {
                card("CONNECTED NOW") {
                    HStack(spacing: 7) {
                        Circle().fill(statusColor).frame(width: 8, height: 8)
                        Text(charger.negotiationLabel)
                            .font(.system(size: 14, weight: .semibold))
                        Spacer()
                        Text("\(charger.ratedWatts) W")
                            .font(.system(size: 14, weight: .bold, design: .rounded))
                    }
                    let rated = Double(max(1, charger.ratedWatts))
                    let fraction = min(1.0, snap.wattsIn / rated)
                    GeometryReader { geo in
                        ZStack(alignment: .leading) {
                            Capsule().fill(Color.primary.opacity(0.1))
                            Capsule().fill(statusColor.opacity(0.85)).frame(width: max(3, geo.size.width * fraction))
                        }
                    }
                    .frame(height: 7)
                    fact("Delivering", String(format: "%.1f of %d W (%.0f%%)", snap.wattsIn, charger.ratedWatts, fraction * 100))
                    fact("Port", charger.portLabel + (charger.orientationLabel.map { " · plug \($0)" } ?? ""))
                    if let drop = snap.lineDropV, let loss = snap.lineLossW {
                        fact("Voltage drop in cable", String(format: "%.2f V · %.1f W lost", max(0, drop), loss))
                    }
                    if let vid = charger.vendorID {
                        fact("Maker", (charger.vendorName ?? String(format: "Vendor 0x%04X", vid)) + String(format: " · product 0x%04X", charger.productID ?? 0))
                    } else {
                        fact("Maker", "Does not identify itself", color: .secondary)
                    }
                }

                card("WHAT THE CHARGER OFFERS") {
                    let active = selectedOptionID ?? charger.selected?.id
                    ForEach(charger.options) { option in
                        Button {
                            selectedOptionID = option.id
                        } label: {
                            HStack(spacing: 8) {
                                Image(systemName: option.isSelected ? "checkmark.circle.fill" : "circle")
                                    .foregroundStyle(option.isSelected ? Color.green : Color.secondary.opacity(0.5))
                                Text(String(format: "%.0f V", option.voltageV)).frame(width: 40, alignment: .leading)
                                Text(String(format: "%.2f A", option.maxCurrentA)).foregroundStyle(.secondary)
                                Spacer()
                                Text(String(format: "%.0f W", option.maxPowerW)).fontWeight(option.isSelected ? .bold : .regular)
                                Text("in use")
                                    .font(.system(size: 10, weight: .bold))
                                    .foregroundStyle(.green)
                                    .opacity(option.isSelected ? 1 : 0)
                            }
                            .font(.system(size: 12))
                            .monospacedDigit()
                            .padding(.horizontal, 8)
                            .padding(.vertical, 5)
                            .background(active == option.id ? Color.accentColor.opacity(0.2) : Color.clear, in: RoundedRectangle(cornerRadius: 6))
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                    if let option = charger.options.first(where: { $0.id == active }) {
                        Text(explain(option))
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                            .padding(.top, 2)
                    }
                    Text("macOS decides which profile is used. An app can show them but cannot switch between them.")
                        .font(.system(size: 10.5))
                        .foregroundStyle(.tertiary)
                        .fixedSize(horizontal: false, vertical: true)
                }

                if let cable = charger.cable {
                    card("CABLE") {
                        if cable.hasEMarker {
                            fact("Type", cable.typeDescription + (cable.lengthHint.map { " · \($0)" } ?? ""))
                            fact("Power rating", String(format: "%.0f A · up to %d W", cable.maxCurrentA, cable.maxPowerW) + (cable.eprCapable ? " (EPR)" : ""))
                            fact("Data", cable.dataSpeed)
                            fact("Maker", cable.vendorID != 0 ? (cable.vendorName ?? String(format: "Vendor 0x%04X", cable.vendorID)) : "Not stated by the cable",
                                 color: cable.vendorID != 0 ? .primary : .secondary)
                        } else {
                            fact("Type", "No identification chip")
                            fact("Power rating", "3 A · up to 60 W")
                        }
                    }
                }
            }
        }
    }

    private func explain(_ option: PowerOption) -> String {
        var text = String(format: "%.0f V at up to %.2f A is %.0f W.", option.voltageV, option.maxCurrentA, option.maxPowerW)
        if option.isSelected {
            text += " This is the profile in use."
        } else {
            let spare = option.maxPowerW - snap.wattsOut
            if spare > 1 {
                text += String(format: " The Mac is using %.0f W now, so this would leave about %.0f W to charge the battery.", snap.wattsOut, spare)
            } else {
                text += String(format: " The Mac is using %.0f W now, more than this supplies, so the battery would drain.", snap.wattsOut)
            }
        }
        if let cable = charger.cable, option.maxCurrentA > cable.maxCurrentA + 0.05 {
            text += String(format: " The cable carries only %.0f A, which would cap it at %.0f W.", cable.maxCurrentA, option.voltageV * cable.maxCurrentA)
        }
        return text
    }

    // MARK: - Charger library

    private var libraryColumn: some View {
        let chargers = insights.allChargers
        let key = selectedKey ?? insights.currentChargerKey ?? chargers.first?.key
        return HStack(alignment: .top, spacing: 0) {
            VStack(alignment: .leading, spacing: 0) {
                Text("CHARGERS SEEN · \(chargers.count)")
                    .font(.system(size: 9.5, weight: .bold))
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 12)
                    .padding(.top, 14)
                    .padding(.bottom, 6)
                ScrollView {
                    LazyVStack(spacing: 2) {
                        ForEach(chargers, id: \.key) { record in
                            libraryRow(record, isSelected: record.key == key)
                        }
                        if chargers.isEmpty {
                            Text("None yet. A charger is remembered a few seconds after it is plugged in.")
                                .font(.system(size: 11))
                                .foregroundStyle(.secondary)
                                .padding(12)
                        }
                    }
                    .padding(.horizontal, 6)
                }
            }
            .frame(width: 210)
            Divider()
            ScrollView {
                if let key, let record = insights.charger(forKey: key) {
                    recordDetail(record)
                        .padding(14)
                        .frame(maxWidth: .infinity, alignment: .leading)
                } else {
                    Text("Select a charger to see its record.")
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                        .padding(16)
                }
            }
        }
    }

    private func healthColor(_ record: ChargerRecord) -> Color {
        guard let ratio = record.healthRatio else { return .secondary }
        return ratio >= 0.9 ? .green : (ratio >= 0.7 ? .orange : .red)
    }

    private func libraryRow(_ record: ChargerRecord, isSelected: Bool) -> some View {
        Button {
            selectedKey = record.key
        } label: {
            HStack(spacing: 8) {
                Circle().fill(healthColor(record)).frame(width: 7, height: 7)
                VStack(alignment: .leading, spacing: 1) {
                    Text(record.displayName)
                        .font(.system(size: 12, weight: isSelected ? .semibold : .regular))
                        .lineLimit(1)
                    Text(record.key == insights.currentChargerKey ? "connected now" : "last used \(Self.dayFormat.string(from: record.lastSeen))")
                        .font(.system(size: 10))
                        .foregroundStyle(record.key == insights.currentChargerKey ? Color.green : Color.secondary)
                        .lineLimit(1)
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 6)
            .background(isSelected ? Color.accentColor.opacity(0.2) : Color.clear, in: RoundedRectangle(cornerRadius: 6))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private func recordDetail(_ record: ChargerRecord) -> some View {
        let used = insights.charges(forChargerKey: record.key)
        let unassigned = insights.unassignedCharges
        return VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 10) {
                Image(systemName: "powerplug.fill")
                    .font(.system(size: 20))
                    .foregroundStyle(healthColor(record))
                Text("Name")
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                NameEditor(name: record.nickname, placeholder: record.displayName, fontSize: 14) {
                    insights.rename(chargerKey: record.key, to: $0)
                }
                .id(record.key)
            }

            HStack {
                Spacer()
                Button("Forget this charger…") { forgetKey = record.key }
                    .buttonStyle(.link)
                    .font(.system(size: 11))
                    .disabled(record.key == insights.currentChargerKey)
                    .help(record.key == insights.currentChargerKey ? "Unplug it first" : "Remove this charger from the list")
            }
            .confirmationDialog(
                "Forget “\(record.displayName)”?",
                isPresented: Binding(get: { forgetKey == record.key }, set: { if !$0 { forgetKey = nil } })
            ) {
                Button("Forget", role: .destructive) {
                    insights.forget(chargerKey: record.key)
                    selectedKey = nil
                    forgetKey = nil
                }
                Button("Cancel", role: .cancel) { forgetKey = nil }
            } message: {
                Text("Its output record is removed. Charges made with it stay in the battery history without a charger. It will be remembered again if you plug it in.")
            }

            HStack(spacing: 8) {
                DetailTile(
                    title: "HEALTH",
                    value: record.healthLabel,
                    note: record.healthRatio.map { String(format: "recent output %.0f%% of its best", $0 * 100) } ?? "needs a few completed charges",
                    color: healthColor(record)
                )
                DetailTile(title: "BEST OUTPUT", value: String(format: "%.1f W", record.bestWatts), note: record.ratedWatts.map { "rated \($0) W" } ?? "")
                DetailTile(title: "USUAL OUTPUT", value: record.typicalWatts.map { String(format: "%.1f W", $0) } ?? "—", note: "middle of recent peaks")
                DetailTile(title: "TIMES USED", value: "\(record.sessions)", note: "first seen \(Self.dayFormat.string(from: record.firstSeen))")
            }

            if record.recentPeaks.count >= 2 {
                card("PEAK OUTPUT, RECENT CHARGES (OLDEST TO NEWEST)") {
                    PeakBars(peaks: record.recentPeaks, best: record.bestWatts, color: healthColor(record))
                        .frame(height: 54)
                }
            }

            card("DETAILS") {
                if let negotiation = record.negotiation { fact("Connection", negotiation) }
                if let offers = record.offers, !offers.isEmpty {
                    fact("Offers", offers.joined(separator: "\n"))
                }
                if let cable = record.cable { fact("Cable used with it", cable) }
                fact("Last used", Self.dateFormat.string(from: record.lastSeen))
            }

            card("CHARGES WITH THIS CHARGER · \(used.count)") {
                if used.isEmpty {
                    Text("None recorded yet. Charges made before the app tracked chargers are listed below and can be assigned.")
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                ForEach(used.prefix(40)) { s in
                    chargeRow(s, assignTo: nil)
                }
            }

            if !unassigned.isEmpty {
                card("CHARGES WITH NO CHARGER RECORDED · \(unassigned.count)") {
                    Text("These came from the macOS power log or predate charger tracking. Assign the ones you recognise.")
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    ForEach(unassigned.prefix(40)) { s in
                        chargeRow(s, assignTo: record)
                    }
                }
            }
        }
    }

    private func rowFigures(_ s: ChargeSession) -> String {
        var parts = [formatDuration(minutes: Int(s.duration / 60))]
        if s.wattHours >= 0.5 { parts.append(formatEnergy(s.wattHours)) }
        if s.peakWatts > 1 { parts.append(String(format: "%.0f W peak", s.peakWatts)) }
        return parts.joined(separator: " · ")
    }

    private func chargeRow(_ s: ChargeSession, assignTo record: ChargerRecord?) -> some View {
        HStack(spacing: 8) {
            Circle().fill(BatteryPalette.color(for: s)).frame(width: 6, height: 6)
            Text(Self.dateFormat.string(from: s.start)).lineLimit(1).frame(width: 122, alignment: .leading)
            Text("\(s.startPercent) → \(s.extremePercent)%").fontWeight(.medium).lineLimit(1).frame(width: 76, alignment: .leading)
            Text(rowFigures(s)).foregroundStyle(.secondary).lineLimit(1).frame(maxWidth: .infinity, alignment: .leading)
            if let record {
                Button("This charger") { insights.assign(sessionID: s.id, toChargerKey: record.key) }
                    .controlSize(.small)
            }
            Menu {
                ForEach(insights.allChargers, id: \.key) { other in
                    Button(other.displayName) { insights.assign(sessionID: s.id, toChargerKey: other.key) }
                }
                Divider()
                Button("No charger recorded") { insights.assign(sessionID: s.id, toChargerKey: nil) }
            } label: {
                Text(record == nil ? "Change" : "Other")
            }
            .menuStyle(.borderlessButton)
            .fixedSize()
            .help("Record which charger this charge used")
        }
        .font(.system(size: 11))
        .monospacedDigit()
    }
}

/// One bar per recent charge showing the peak the charger reached.
private struct PeakBars: View {
    let peaks: [Double]
    let best: Double
    let color: Color

    var body: some View {
        GeometryReader { geo in
            let top = max(best, peaks.max() ?? 1, 1)
            let slot = geo.size.width / CGFloat(max(1, peaks.count))
            HStack(alignment: .bottom, spacing: 0) {
                ForEach(Array(peaks.enumerated()), id: \.offset) { _, peak in
                    VStack(spacing: 2) {
                        Spacer(minLength: 0)
                        Text(String(format: "%.0f", peak))
                            .font(.system(size: 8.5))
                            .foregroundStyle(.secondary)
                        RoundedRectangle(cornerRadius: 2)
                            .fill(color.opacity(0.8))
                            .frame(width: min(22, slot * 0.6), height: max(2, (geo.size.height - 14) * CGFloat(peak / top)))
                    }
                    .frame(width: slot)
                }
            }
        }
    }
}
