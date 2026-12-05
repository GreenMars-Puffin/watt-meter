import AppKit
import SwiftUI

enum HistoryRange: String, CaseIterable, Identifiable {
    case day, threeDays, week, month, quarter, all

    var id: String { rawValue }

    var title: String {
        switch self {
        case .day: return "24 hours"
        case .threeDays: return "3 days"
        case .week: return "7 days"
        case .month: return "30 days"
        case .quarter: return "90 days"
        case .all: return "All"
        }
    }

    var seconds: Double? {
        switch self {
        case .day: return 86_400
        case .threeDays: return 3 * 86_400
        case .week: return 7 * 86_400
        case .month: return 30 * 86_400
        case .quarter: return 90 * 86_400
        case .all: return nil
        }
    }
}

/// Window showing every recorded charge and drain on a time axis, with ranges
/// from a day to the whole history and details for each session.
struct BatteryHistoryView: View {
    @ObservedObject var insights: InsightsEngine
    @ObservedObject var store: EnergyStore
    @State private var range: HistoryRange = .week
    @State private var offset: Double = 0
    @State private var selectedID: Double?
    @AppStorage(BatteryLayerKeys.full) private var showFull = true
    @AppStorage(BatteryLayerKeys.partial) private var showPartial = true
    @AppStorage(BatteryLayerKeys.drain) private var showDrain = true
    @AppStorage(BatteryLayerKeys.capacity) private var showCapacity = true
    @AppStorage(BatteryLayerKeys.lid) private var showLid = true

    private static let rowFormat: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "EEE MMM d, HH:mm"
        return f
    }()

    private func visible(_ s: ChargeSession) -> Bool {
        if !s.isCharge { return showDrain }
        return s.reachedFull ? showFull : showPartial
    }

    var body: some View {
        let current = insights.currentCharge
        let all = insights.charges + (current.map { $0.isWorthKeeping ? [$0] : [] } ?? [])
        let now = Date().timeIntervalSince1970
        let earliest = all.first?.start.timeIntervalSince1970 ?? now - 86_400
        let span = range.seconds ?? max(3600, now - earliest + 600)
        let maxOffset = max(0, now - earliest - span)
        let clampedOffset = min(offset, maxOffset)
        let end = now - clampedOffset
        let start = end - span
        let inRange = all.filter { $0.end.timeIntervalSince1970 >= start && $0.start.timeIntervalSince1970 <= end }
        let shown = inRange.filter(visible)
        let selected = all.first { $0.id == selectedID }

        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 10) {
                Image(systemName: "battery.75percent")
                    .font(.system(size: 22))
                    .foregroundStyle(.secondary)
                VStack(alignment: .leading, spacing: 1) {
                    Text("Battery History")
                        .font(.system(size: 17, weight: .semibold))
                    Text(historyNote(all))
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Button("Export CSV…") { exportCSV(all) }
                    .controlSize(.small)
            }

            HStack(spacing: 8) {
                Picker("", selection: $range) {
                    ForEach(HistoryRange.allCases) { Text($0.title).tag($0) }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .frame(maxWidth: 430)
                Spacer()
                LayerToggle(title: "Full charges", color: BatteryPalette.full, isOn: $showFull)
                LayerToggle(title: "Partial charges", color: BatteryPalette.partial, isOn: $showPartial)
                LayerToggle(title: "Drains", color: BatteryPalette.drain, isOn: $showDrain)
                LayerToggle(title: "Capacity at full", color: BatteryPalette.capacity, isOn: $showCapacity)
                LayerToggle(title: "Lid closed", color: BatteryPalette.lid, isOn: $showLid)
            }

            tiles(inRange, start: start, end: min(end, now))

            BatteryTimelineChart(
                store: store,
                sessions: shown,
                allSessions: all,
                levels: insights.levels,
                showFull: showFull,
                showPartial: showPartial,
                showDrain: showDrain,
                start: start,
                end: end,
                currentID: current?.id,
                selectedID: $selectedID,
                showCapacity: showCapacity,
                lidClosed: showLid ? insights.lidClosed : [],
                offset: $offset,
                maxOffset: maxOffset
            )
            .frame(minHeight: 220, maxHeight: .infinity)

            if maxOffset > 0 {
                HStack(spacing: 8) {
                    Text("Scroll or drag the chart to move through time")
                        .font(.system(size: 10))
                        .foregroundStyle(.secondary)
                    Text("Earlier").font(.system(size: 10)).foregroundStyle(.secondary)
                    Slider(
                        value: Binding(
                            get: { maxOffset - clampedOffset },
                            set: { offset = max(0, maxOffset - $0) }
                        ),
                        in: 0...maxOffset
                    )
                    Text("Now").font(.system(size: 10)).foregroundStyle(.secondary)
                    if clampedOffset > 0 {
                        Button("Jump to now") { offset = 0 }
                            .controlSize(.small)
                    }
                }
            }

            if let selected {
                detail(selected, isCurrent: selected.id == current?.id)
            }

            sessionTable(shown.reversed(), currentID: current?.id)
                .frame(minHeight: 130, idealHeight: 190, maxHeight: 230)
        }
        .padding(16)
        .frame(minWidth: 860, minHeight: 640)
    }

    private func historyNote(_ all: [ChargeSession]) -> String {
        guard let first = all.first else { return "Nothing recorded yet" }
        let f = DateFormatter()
        f.dateFormat = "MMM d, yyyy"
        let imported = all.filter(\.imported).count
        let note = imported > 0 ? " · \(imported) rebuilt from the macOS power log (levels and times only)" : ""
        return "\(all.count) sessions since \(f.string(from: first.start))\(note)"
    }

    // MARK: - Summary tiles

    private func tiles(_ sessions: [ChargeSession], start: Double, end: Double) -> some View {
        let windowStart = Date(timeIntervalSince1970: max(start, insights.charges.first?.start.timeIntervalSince1970 ?? start))
        let windowEnd = Date(timeIntervalSince1970: end)
        let windowSeconds = max(1, windowEnd.timeIntervalSince(windowStart))
        let closedSeconds = LidInterval.closedSeconds(insights.lidClosed, from: windowStart, to: windowEnd)
        // Drain rate on battery with the lid shut and with it open, from the level history.
        let levels = insights.levels
        var shutDrop = 0.0, shutHours = 0.0, openDrop = 0.0, openHours = 0.0
        let lo = max(1, levels.lowerBound(windowStart.timeIntervalSince1970))
        let hi = min(levels.count, levels.lowerBound(windowEnd.timeIntervalSince1970))
        if lo < hi {
            for i in lo..<hi where !levels.a[i] && !levels.a[i - 1] {
                let dt = levels.t[i] - levels.t[i - 1]
                guard dt > 0, dt <= 6 * 3600 else { continue }
                let drop = Double(max(0, levels.p[i - 1] - levels.p[i]))
                let middle = Date(timeIntervalSince1970: (levels.t[i] + levels.t[i - 1]) / 2)
                if LidInterval.isClosed(insights.lidClosed, at: middle) {
                    shutDrop += drop
                    shutHours += dt / 3600.0
                } else {
                    openDrop += drop
                    openHours += dt / 3600.0
                }
            }
        }
        let lidNote: String
        if shutHours > 0.5, openHours > 0.5 {
            lidNote = String(format: "drain %.1f %%/h shut · %.1f open", shutDrop / shutHours, openDrop / openHours)
        } else {
            lidNote = String(format: "%.0f%% of the period", closedSeconds / windowSeconds * 100)
        }
        let chargeSessions = sessions.filter(\.isCharge)
        let drains = sessions.filter { !$0.isCharge }
        let full = chargeSessions.filter(\.reachedFull).count
        let added = chargeSessions.reduce(0) { $0 + $1.wattHours }
        let used = drains.reduce(0) { $0 + $1.wattHours }
        let drainHours = drains.reduce(0) { $0 + $1.duration } / 3600.0
        let dropped = drains.reduce(0) { $0 + $1.changePercent }
        let lowest = drains.map(\.extremePercent).min()
        let plugLevels = chargeSessions.map(\.startPercent)
        let typicalPlug = plugLevels.isEmpty ? nil : plugLevels.reduce(0, +) / plugLevels.count

        return HStack(spacing: 8) {
            HistoryTile(title: "CHARGES", value: "\(chargeSessions.count)", note: "\(full) full · \(chargeSessions.count - full) partial")
            HistoryTile(title: "TIMES ON BATTERY", value: "\(drains.count)", note: drainHours > 0 ? String(format: "%.0f h in total", drainHours) : "—")
            HistoryTile(title: "DRAIN RATE", value: drainHours > 0.2 ? String(format: "%.1f %%/h", Double(dropped) / drainHours) : "—", note: "average, asleep and awake")
            HistoryTile(title: "LOWEST LEVEL", value: lowest.map { "\($0)%" } ?? "—", note: typicalPlug.map { "usually plugged in at \($0)%" } ?? "—")
            HistoryTile(title: "ENERGY ADDED", value: added >= 0.5 ? formatEnergy(added) : "—", note: "measured charges only")
            HistoryTile(title: "ENERGY USED", value: used >= 0.5 ? formatEnergy(used) : "—", note: "measured drains only")
            HistoryTile(title: "LID CLOSED", value: closedSeconds >= 60 ? formatDuration(minutes: Int(closedSeconds / 60)) : "—", note: lidNote)
        }
    }

    // MARK: - Selected session

    private func detail(_ s: ChargeSession, isCurrent: Bool) -> some View {
        var facts: [(String, String)] = [
            ("Started", Self.rowFormat.string(from: s.start)),
            ("Ended", isCurrent ? "in progress" : Self.rowFormat.string(from: s.end)),
            ("Level", "\(s.startPercent)% → \(s.extremePercent)%" + (s.endPercent != s.extremePercent ? " (ended \(s.endPercent)%)" : "")),
            ("Duration", formatDuration(minutes: Int(s.duration / 60)))
        ]
        if s.isCharge {
            facts.append(("Reached full", s.reachedFull ? "yes" : "no"))
            if let mAh = s.fullMAh { facts.append(("Charge at full", String(format: "%.0f mAh", mAh))) }
            if s.reachedFull, s.extremeAt > s.start {
                facts.append(("Time to full", formatDuration(minutes: Int(s.extremeAt.timeIntervalSince(s.start) / 60))))
            }
            if s.wattHours >= 0.5 { facts.append(("Energy added", formatEnergy(s.wattHours))) }
            if s.peakWatts > 1 { facts.append(("Peak charger output", String(format: "%.1f W", s.peakWatts))) }
            if !s.charger.isEmpty { facts.append(("Charger", s.charger)) }
        } else {
            if s.wattHours >= 0.5 { facts.append(("Energy used", formatEnergy(s.wattHours))) }
            if let watts = s.averageWatts { facts.append(("Average while awake", String(format: "%.1f W", watts))) }
            if s.peakWatts > 1 { facts.append(("Peak draw", String(format: "%.1f W", s.peakWatts))) }
            if let rate = s.percentPerHour { facts.append(("Drain rate", String(format: "%.1f %%/h", rate))) }
            if s.awakeSeconds > 60 { facts.append(("Awake", formatDuration(minutes: Int(s.awakeSeconds / 60)))) }
        }
        if let mAh0 = s.startMAh, let mAh1 = s.endMAh { facts.append(("Charge", String(format: "%.0f → %.0f mAh", mAh0, mAh1))) }
        if let cycles = s.cycleCount { facts.append(("Cycle count", "\(cycles)")) }
        let lidSeconds = LidInterval.closedSeconds(insights.lidClosed, from: s.start, to: s.end)
        if lidSeconds >= 60 {
            let share = s.duration > 0 ? Int((lidSeconds / s.duration * 100).rounded()) : 0
            facts.append(("Lid closed", "\(formatDuration(minutes: Int(lidSeconds / 60))) (\(share)%)"))
        }
        if s.imported { facts.append(("Source", "macOS power log")) }

        let color = BatteryPalette.color(for: s)
        return VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Image(systemName: s.isCharge ? "arrow.up.circle.fill" : "arrow.down.circle.fill")
                    .foregroundStyle(color)
                Text(s.isCharge ? (s.reachedFull ? "Full charge" : "Partial charge") : "On battery")
                    .font(.system(size: 12, weight: .semibold))
                Spacer()
                Button("Clear") { selectedID = nil }
                    .buttonStyle(.link)
                    .font(.system(size: 11))
            }
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), alignment: .leading), count: 4), alignment: .leading, spacing: 5) {
                ForEach(facts, id: \.0) { fact in
                    VStack(alignment: .leading, spacing: 1) {
                        Text(fact.0.uppercased())
                            .font(.system(size: 8.5, weight: .bold))
                            .foregroundStyle(.secondary)
                        Text(fact.1)
                            .font(.system(size: 11.5, weight: .medium))
                            .monospacedDigit()
                            .lineLimit(1)
                    }
                }
            }
        }
        .padding(10)
        .background(color.opacity(0.10), in: RoundedRectangle(cornerRadius: 8))
    }

    // MARK: - Table

    private func sessionTable(_ sessions: [ChargeSession], currentID: Double?) -> some View {
        VStack(spacing: 0) {
            HStack(spacing: 0) {
                Text("").frame(width: 22)
                Text("STARTED").frame(width: 150, alignment: .leading)
                Text("LEVEL").frame(width: 110, alignment: .leading)
                Text("DURATION").frame(width: 80, alignment: .trailing)
                Text("ENERGY").frame(width: 80, alignment: .trailing)
                Text("RATE").frame(width: 90, alignment: .trailing)
                Text("DETAIL").frame(maxWidth: .infinity, alignment: .leading).padding(.leading, 16)
            }
            .font(.system(size: 9, weight: .bold))
            .foregroundStyle(.secondary)
            .padding(.horizontal, 8)
            .padding(.bottom, 4)
            Divider()
            ScrollView {
                LazyVStack(spacing: 1) {
                    if sessions.isEmpty {
                        Text("No sessions in this period with the layers that are switched on.")
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                            .padding(12)
                    }
                    ForEach(sessions) { s in
                        let isSelected = s.id == selectedID
                        Button {
                            selectedID = isSelected ? nil : s.id
                        } label: {
                            HStack(spacing: 0) {
                                Image(systemName: s.isCharge ? "arrow.up" : "arrow.down")
                                    .font(.system(size: 9, weight: .bold))
                                    .foregroundStyle(BatteryPalette.color(for: s))
                                    .frame(width: 22)
                                Text(Self.rowFormat.string(from: s.start))
                                    .frame(width: 150, alignment: .leading)
                                Text("\(s.startPercent) → \(s.extremePercent)%")
                                    .fontWeight(.medium)
                                    .frame(width: 110, alignment: .leading)
                                Text(formatDuration(minutes: Int(s.duration / 60)))
                                    .frame(width: 80, alignment: .trailing)
                                Text(s.wattHours >= 0.5 ? formatEnergy(s.wattHours) : "—")
                                    .frame(width: 80, alignment: .trailing)
                                Text(rate(s))
                                    .frame(width: 90, alignment: .trailing)
                                Text(rowDetail(s, isCurrent: s.id == currentID))
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .padding(.leading, 16)
                            }
                            .font(.system(size: 11))
                            .monospacedDigit()
                            .padding(.horizontal, 8)
                            .padding(.vertical, 4)
                            .background(isSelected ? Color.accentColor.opacity(0.2) : Color.clear, in: RoundedRectangle(cornerRadius: 5))
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.vertical, 4)
            }
        }
        .padding(8)
        .background(Color.primary.opacity(0.035), in: RoundedRectangle(cornerRadius: 10))
    }

    private func rate(_ s: ChargeSession) -> String {
        if !s.isCharge, let watts = s.averageWatts { return String(format: "%.1f W", watts) }
        if let rate = s.percentPerHour { return String(format: "%.1f %%/h", rate) }
        return "—"
    }

    private func rowDetail(_ s: ChargeSession, isCurrent: Bool) -> String {
        var parts: [String] = []
        if isCurrent { parts.append(s.isCharge ? "charging now" : "on battery now") }
        if s.isCharge {
            if s.reachedFull { parts.append(s.fullMAh.map { String(format: "full at %.0f mAh", $0) } ?? "reached full") }
            if !s.charger.isEmpty { parts.append(s.charger) }
        }
        if s.imported { parts.append("from power log") }
        return parts.joined(separator: " · ")
    }

    private func exportCSV(_ sessions: [ChargeSession]) {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = "WattMeter battery history.csv"
        panel.canCreateDirectories = true
        NSApp.activate(ignoringOtherApps: true)
        guard panel.runModal() == .OK, let url = panel.url else { return }
        let f = ISO8601DateFormatter()
        f.timeZone = .current
        var out = "kind,start,end,start_percent,extreme_percent,end_percent,reached_full,full_mah,watt_hours,peak_watts,awake_seconds,charger,source\n"
        for s in sessions {
            let fullMAh = s.fullMAh.map { String(format: "%.0f", $0) } ?? ""
            let fields: [String] = [
                s.kind.rawValue,
                f.string(from: s.start),
                f.string(from: s.end),
                "\(s.startPercent)",
                "\(s.extremePercent)",
                "\(s.endPercent)",
                s.reachedFull ? "yes" : "no",
                fullMAh,
                String(format: "%.2f", s.wattHours),
                String(format: "%.1f", s.peakWatts),
                String(format: "%.0f", s.awakeSeconds),
                s.charger.replacingOccurrences(of: ",", with: " "),
                s.imported ? "power log" : "measured"
            ]
            out += fields.joined(separator: ",") + "\n"
        }
        try? out.write(to: url, atomically: true, encoding: .utf8)
    }
}

private struct HistoryTile: View {
    let title: String
    let value: String
    let note: String

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title)
                .font(.system(size: 8.5, weight: .bold))
                .foregroundStyle(.secondary)
            Text(value)
                .font(.system(size: 15, weight: .bold, design: .rounded))
                .monospacedDigit()
                .lineLimit(1)
                .minimumScaleFactor(0.8)
            Text(note)
                .font(.system(size: 9.5))
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .minimumScaleFactor(0.8)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(8)
        .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 8))
    }
}

/// Battery level against time, drawn from the recorded level history and
/// coloured by what was happening (full charge, partial charge, drain).
/// Sessions with no recorded readings are shown as a dashed outline.
private struct BatteryTimelineChart: View {
    @ObservedObject var store: EnergyStore
    let sessions: [ChargeSession]
    let allSessions: [ChargeSession]
    let levels: LevelHistory
    let showFull: Bool
    let showPartial: Bool
    let showDrain: Bool
    let start: Double
    let end: Double
    let currentID: Double?
    @Binding var selectedID: Double?
    let showCapacity: Bool
    let lidClosed: [LidInterval]
    /// Seconds the view's right edge sits before now; scrolling and dragging change it.
    @Binding var offset: Double
    let maxOffset: Double
    @State private var hover: CGPoint?
    @State private var dragStartOffset: Double?
    @StateObject private var scroll = ScrollWheelMonitor()

    private let left: CGFloat = 40
    private let right: CGFloat = 46
    private let top: CGFloat = 20
    private let bottom: CGFloat = 20

    private static let clock: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "HH:mm"
        return f
    }()

    private static let dayClock: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "MMM d HH:mm"
        return f
    }()

    private static let day: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "MMM d"
        return f
    }()

    private func session(atX x: CGFloat, plotW: CGFloat) -> ChargeSession? {
        guard x >= left, x <= left + plotW else { return nil }
        let t = start + Double((x - left) / plotW) * (end - start)
        if let hit = sessions.last(where: { $0.start.timeIntervalSince1970 <= t && $0.end.timeIntervalSince1970 >= t }) {
            return hit
        }
        // Otherwise the nearest session within a small distance.
        let tolerance = (end - start) * 0.01
        return sessions.min(by: { distance($0, t) < distance($1, t) }).flatMap { distance($0, t) <= tolerance ? $0 : nil }
    }

    private func distance(_ s: ChargeSession, _ t: Double) -> Double {
        min(abs(s.start.timeIntervalSince1970 - t), abs(s.end.timeIntervalSince1970 - t))
    }

    var body: some View {
        GeometryReader { geo in
            let plotW = max(10, geo.size.width - left - right)
            let plotH = max(10, geo.size.height - top - bottom)
            let span = end - start
            let xFor: (Double) -> CGFloat = { left + CGFloat(($0 - start) / span) * plotW }
            let yFor: (Double) -> CGFloat = { top + plotH - CGFloat(min(100, max(0, $0)) / 100.0) * plotH }
            let hovered = hover.flatMap { session(atX: $0.x, plotW: plotW) }
            let secondsPerPoint = span / Double(plotW)
            let pan: (Double) -> Void = { points in
                offset = min(maxOffset, max(0, min(offset, maxOffset) + points * secondsPerPoint))
            }

            ZStack(alignment: .topLeading) {
                Canvas { ctx, _ in
                    ctx.clip(to: Path(CGRect(x: 0, y: 0, width: geo.size.width, height: geo.size.height)))

                    for level in [0.0, 20.0, 50.0, 80.0, 100.0] {
                        var line = Path()
                        line.move(to: CGPoint(x: left, y: yFor(level)))
                        line.addLine(to: CGPoint(x: left + plotW, y: yFor(level)))
                        let dashed = level == 20 || level == 80
                        ctx.stroke(line, with: .color(.secondary.opacity(dashed ? 0.28 : 0.18)), style: StrokeStyle(lineWidth: 0.6, dash: dashed ? [3, 3] : []))
                        ctx.draw(Text("\(Int(level))%").font(.system(size: 9)).foregroundColor(.secondary), at: CGPoint(x: left - 5, y: yFor(level)), anchor: .trailing)
                    }
                    let formatter = span <= 86_400 * 1.1 ? Self.clock : (span <= 4 * 86_400 ? Self.dayClock : Self.day)
                    for step in 0...5 {
                        let t = start + span * Double(step) / 5.0
                        let anchor: UnitPoint = step == 0 ? .topLeading : (step == 5 ? .topTrailing : .top)
                        ctx.draw(
                            Text(formatter.string(from: Date(timeIntervalSince1970: t))).font(.system(size: 9)).foregroundColor(.secondary),
                            at: CGPoint(x: xFor(t), y: top + plotH + 5),
                            anchor: anchor
                        )
                    }

                    var plot = ctx
                    plot.clip(to: Path(CGRect(x: left, y: 0, width: plotW, height: top + plotH + 1)))
                    let baseline = yFor(0)

                    // Lid-closed periods: a solid strip in the margin above the 100% line,
                    // so it never covers a full charge.
                    let nowTime = Date().timeIntervalSince1970
                    for interval in lidClosed {
                        let a = max(start, interval.start.timeIntervalSince1970)
                        let b = min(end, (interval.end?.timeIntervalSince1970 ?? nowTime))
                        guard b > a else { continue }
                        let x0 = xFor(a)
                        let width = max(1, xFor(b) - x0)
                        plot.fill(Path(CGRect(x: x0, y: top - 11, width: width, height: 5)), with: .color(BatteryPalette.lid.opacity(0.85)))
                    }

                    // Highlight the hovered and selected sessions as bands.
                    for s in sessions where s.id == selectedID || s.id == hovered?.id {
                        let x0 = xFor(s.start.timeIntervalSince1970)
                        let x1 = xFor(s.end.timeIntervalSince1970)
                        let band = CGRect(x: x0, y: top, width: max(2, x1 - x0), height: plotH)
                        plot.fill(Path(band), with: .color(BatteryPalette.color(for: s).opacity(s.id == selectedID ? 0.16 : 0.09)))
                    }

                    // The recorded level. Each stretch takes the colour of what was
                    // happening: full charge, partial charge or drain.
                    let lo = max(0, levels.lowerBound(start) - 1)
                    let hi = min(levels.count, levels.lowerBound(end) + 1)
                    if hi - lo >= 2 {
                        var sessionIndex = 0
                        func colour(at time: Double, onAC: Bool) -> Color? {
                            while sessionIndex < allSessions.count, allSessions[sessionIndex].end.timeIntervalSince1970 < time {
                                sessionIndex += 1
                            }
                            if sessionIndex < allSessions.count {
                                let s = allSessions[sessionIndex]
                                if s.start.timeIntervalSince1970 <= time {
                                    let on = s.isCharge ? (s.reachedFull ? showFull : showPartial) : showDrain
                                    return on ? BatteryPalette.color(for: s) : nil
                                }
                            }
                            if onAC { return (showFull || showPartial) ? BatteryPalette.partial : nil }
                            return showDrain ? BatteryPalette.drain : nil
                        }

                        // Thin out points that land on the same pixel when zoomed far out.
                        var kept: [Int] = []
                        var lastX: CGFloat = -10
                        var lastP = -100
                        for i in lo..<hi {
                            let x = xFor(levels.t[i])
                            if i == lo || i == hi - 1 || x - lastX >= 1 || abs(levels.p[i] - lastP) >= 2 || levels.a[i] != levels.a[max(lo, i - 1)] {
                                kept.append(i)
                                lastX = x
                                lastP = levels.p[i]
                            }
                        }

                        var runColor: Color?
                        var line = Path()
                        var area = Path()
                        var runStartX: CGFloat = 0
                        var runLastX: CGFloat = 0
                        var runOpen = false
                        func flush() {
                            guard runOpen, let c = runColor else { runOpen = false; return }
                            area.addLine(to: CGPoint(x: runLastX, y: baseline))
                            area.addLine(to: CGPoint(x: runStartX, y: baseline))
                            area.closeSubpath()
                            plot.fill(area, with: .color(c.opacity(0.16)))
                            plot.stroke(line, with: .color(c), style: StrokeStyle(lineWidth: 1.8, lineCap: .round, lineJoin: .round))
                            runOpen = false
                        }
                        for n in 1..<kept.count {
                            let i0 = kept[n - 1]
                            let i1 = kept[n]
                            // A gap of hours with no reading (Mac off or log pruned) is left blank.
                            let gap = levels.t[i1] - levels.t[i0]
                            let p0 = CGPoint(x: xFor(levels.t[i0]), y: yFor(Double(levels.p[i0])))
                            let p1 = CGPoint(x: xFor(levels.t[i1]), y: yFor(Double(levels.p[i1])))
                            let c = gap > 6 * 3600 ? nil : colour(at: (levels.t[i0] + levels.t[i1]) / 2, onAC: levels.a[i1])
                            if c != runColor || !runOpen {
                                flush()
                                runColor = c
                                if c != nil {
                                    line = Path()
                                    area = Path()
                                    line.move(to: p0)
                                    area.move(to: p0)
                                    runStartX = p0.x
                                    runOpen = true
                                }
                            }
                            if runOpen {
                                line.addLine(to: p1)
                                area.addLine(to: p1)
                                runLastX = p1.x
                            }
                        }
                        flush()
                    }

                    // Sessions with no recorded readings fall back to a dashed outline.
                    for s in sessions {
                        let t0 = s.start.timeIntervalSince1970
                        let t2 = max(t0, s.end.timeIntervalSince1970)
                        let hasReadings = levels.lowerBound(t2 + 1) - levels.lowerBound(t0 - 1) >= 2
                        guard !hasReadings else { continue }
                        let t1 = max(t0, min(s.extremeAt.timeIntervalSince1970, t2))
                        var outline = Path()
                        outline.move(to: CGPoint(x: xFor(t0), y: yFor(Double(s.startPercent))))
                        outline.addLine(to: CGPoint(x: xFor(t1), y: yFor(Double(s.extremePercent))))
                        outline.addLine(to: CGPoint(x: xFor(t2), y: yFor(Double(s.endPercent))))
                        plot.stroke(outline, with: .color(BatteryPalette.color(for: s)), style: StrokeStyle(lineWidth: 1.5, lineCap: .round, lineJoin: .round, dash: [4, 3]))
                    }

                    // Capacity each time the pack reported full, on its own scale at the right.
                    let points = sessions.compactMap { s -> (Double, Double)? in
                        guard s.isCharge, s.reachedFull, let mAh = s.fullMAh, mAh > 0 else { return nil }
                        return (s.extremeAt.timeIntervalSince1970, mAh)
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
                        plot.stroke(line, with: .color(BatteryPalette.capacity.opacity(0.8)), style: StrokeStyle(lineWidth: 1.2, lineJoin: .round))
                        for point in points {
                            let p = CGPoint(x: xFor(point.0), y: cy(point.1))
                            plot.fill(Path(ellipseIn: CGRect(x: p.x - 3, y: p.y - 3, width: 6, height: 6)), with: .color(BatteryPalette.capacity))
                        }
                        ctx.draw(Text(String(format: "%.0f", hi)).font(.system(size: 9)).foregroundColor(BatteryPalette.capacity), at: CGPoint(x: left + plotW + 5, y: top), anchor: .leading)
                        ctx.draw(Text(String(format: "%.0f", lo)).font(.system(size: 9)).foregroundColor(BatteryPalette.capacity), at: CGPoint(x: left + plotW + 5, y: top + plotH), anchor: .leading)
                        ctx.draw(Text("mAh").font(.system(size: 9)).foregroundColor(BatteryPalette.capacity), at: CGPoint(x: left + plotW + 5, y: top + plotH / 2), anchor: .leading)
                    }

                    if sessions.isEmpty {
                        ctx.draw(Text("No sessions in this period").font(.system(size: 11)).foregroundColor(.secondary), at: CGPoint(x: left + plotW / 2, y: top + plotH / 2))
                    }
                }

                if let hover, hover.x >= left, hover.x <= left + plotW, hovered != nil || !lidClosed.isEmpty {
                    let hoverDate = Date(timeIntervalSince1970: start + Double((hover.x - left) / plotW) * span)
                    let lidText = lidClosed.isEmpty ? "" : (LidInterval.isClosed(lidClosed, at: hoverDate) ? "lid closed" : "lid open")
                    let sessionText = hovered.map { s in
                        (s.isCharge ? (s.reachedFull ? "Full charge" : "Partial charge") : "On battery")
                            + "  ·  " + Self.dayClock.string(from: s.start)
                            + "  ·  \(s.startPercent) → \(s.extremePercent)%"
                            + "  ·  " + formatDuration(minutes: Int(s.duration / 60))
                    } ?? Self.dayClock.string(from: hoverDate)
                    let label = lidText.isEmpty ? sessionText : sessionText + "  ·  " + lidText
                    Text(label)
                        .font(.system(size: 10.5, weight: .medium))
                        .monospacedDigit()
                        .padding(.horizontal, 7)
                        .padding(.vertical, 3)
                        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 5))
                        .fixedSize()
                        .position(x: min(max(hover.x, left + 170), geo.size.width - 170), y: top + 14)
                }
            }
            .contentShape(Rectangle())
            .onContinuousHover { phase in
                switch phase {
                case .active(let point): hover = point
                case .ended: hover = nil
                }
            }
            .gesture(
                SpatialTapGesture().onEnded { value in
                    selectedID = session(atX: value.location.x, plotW: plotW)?.id
                }
            )
            .simultaneousGesture(
                DragGesture(minimumDistance: 6)
                    .onChanged { value in
                        let base = dragStartOffset ?? min(offset, maxOffset)
                        dragStartOffset = base
                        offset = min(maxOffset, max(0, base + Double(value.translation.width) * secondsPerPoint))
                    }
                    .onEnded { _ in dragStartOffset = nil }
            )
            .onAppear { scroll.start() }
            .onDisappear { scroll.stop() }
            .onChange(of: hover != nil, initial: true) { _, inside in scroll.isOverChart = inside }
            .onChange(of: secondsPerPoint, initial: true) { _, _ in scroll.onScroll = pan }
            .onChange(of: maxOffset, initial: false) { _, _ in scroll.onScroll = pan }
        }
        .padding(8)
        .background(Color.primary.opacity(0.035), in: RoundedRectangle(cornerRadius: 10))
    }
}

/// Lets a time chart be moved through its history by scrolling (trackpad or
/// mouse wheel) while the pointer is over it, or by dragging it.
struct TimelinePanning: ViewModifier {
    /// Seconds the chart's right edge sits before now.
    @Binding var offset: Double
    let maxOffset: Double
    let secondsPerPoint: Double
    let isHovering: Bool
    @State private var dragStartOffset: Double?
    @StateObject private var scroll = ScrollWheelMonitor()

    private func install() {
        let maxOffset = maxOffset
        let secondsPerPoint = secondsPerPoint
        let binding = $offset
        scroll.onScroll = { points in
            let current = min(binding.wrappedValue, maxOffset)
            binding.wrappedValue = min(maxOffset, max(0, current + points * secondsPerPoint))
        }
    }

    func body(content: Content) -> some View {
        content
            .simultaneousGesture(
                DragGesture(minimumDistance: 6)
                    .onChanged { value in
                        let base = dragStartOffset ?? min(offset, maxOffset)
                        dragStartOffset = base
                        offset = min(maxOffset, max(0, base + Double(value.translation.width) * secondsPerPoint))
                    }
                    .onEnded { _ in dragStartOffset = nil }
            )
            .onAppear {
                install()
                scroll.start()
            }
            .onDisappear { scroll.stop() }
            .onChange(of: isHovering, initial: true) { _, inside in scroll.isOverChart = inside }
            .onChange(of: secondsPerPoint) { _, _ in install() }
            .onChange(of: maxOffset) { _, _ in install() }
    }
}

/// Passes trackpad and mouse-wheel scrolling over the chart to a handler.
/// SwiftUI has no scroll-wheel gesture, so this watches the app's own events.
final class ScrollWheelMonitor: ObservableObject {
    var isOverChart = false
    var onScroll: ((Double) -> Void)?
    private var monitor: Any?

    func start() {
        guard monitor == nil else { return }
        monitor = NSEvent.addLocalMonitorForEvents(matching: .scrollWheel) { [weak self] event in
            guard let self, self.isOverChart, let onScroll = self.onScroll else { return event }
            // Sideways swipes pan directly; a plain mouse wheel pans too.
            let dx = event.scrollingDeltaX
            let dy = event.scrollingDeltaY
            let delta = abs(dx) >= abs(dy) ? dx : dy
            guard delta != 0 else { return event }
            let points = event.hasPreciseScrollingDeltas ? delta : delta * 12
            onScroll(Double(points))
            return nil
        }
    }

    func stop() {
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
    }

    deinit { stop() }
}
