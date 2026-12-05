import AppKit
import SwiftUI

func formatPower(_ w: Double) -> String {
    if w < 0.0005 { return "0 W" }
    if w < 0.1 { return String(format: "%.0f mW", w * 1000) }
    if w < 10 { return String(format: "%.2f W", w) }
    return String(format: "%.1f W", w)
}

func formatEnergy(_ wh: Double) -> String {
    if wh < 0.0005 { return "0 Wh" }
    if wh < 0.1 { return String(format: "%.0f mWh", wh * 1000) }
    if wh < 10 { return String(format: "%.2f Wh", wh) }
    return String(format: "%.1f Wh", wh)
}

enum IconCache {
    private static var cache: [String: NSImage] = [:]

    static func icon(for bundlePath: String?) -> NSImage? {
        guard let bundlePath else { return nil }
        if let hit = cache[bundlePath] { return hit }
        guard FileManager.default.fileExists(atPath: bundlePath) else { return nil }
        let image = NSWorkspace.shared.icon(forFile: bundlePath)
        cache[bundlePath] = image
        return image
    }
}

struct AppIconView: View {
    let name: String
    let bundlePath: String?
    var size: CGFloat = 16

    var body: some View {
        Group {
            if let image = IconCache.icon(for: bundlePath) {
                Image(nsImage: image).resizable()
            } else {
                Image(systemName: symbol)
                    .resizable()
                    .aspectRatio(contentMode: .fit)
                    .foregroundStyle(.secondary)
                    .padding(1.5)
            }
        }
        .frame(width: size, height: size)
    }

    private var symbol: String {
        if let component = PowerComponent(rawValue: name) { return component.symbol }
        switch name {
        case EnergyStore.processorKey: return "cpu"
        case EnergyStore.totalKey: return "laptopcomputer"
        case EnergyStore.otherKey: return "wifi"
        case EnergyStore.chipOnlyOtherKey, EnergyStore.legacyOtherKey: return "clock.arrow.circlepath"
        default: return "terminal"
        }
    }
}

final class BrowserState: ObservableObject {
    @Published var selected: String = EnergyStore.totalKey
}

enum RangeChoice: Double, CaseIterable, Identifiable {
    case fiveMinutes = 300
    case fifteenMinutes = 900
    case hour = 3600
    case sixHours = 21600
    case day = 86400

    var id: Double { rawValue }

    var title: String {
        switch self {
        case .fiveMinutes: return "5 min"
        case .fifteenMinutes: return "15 min"
        case .hour: return "1 hour"
        case .sixHours: return "6 hours"
        case .day: return "24 hours"
        }
    }
}

/// Window listing every app seen in the last 24 hours with a zoomable chart of its power use.
struct EnergyBrowserView: View {
    @ObservedObject var store: EnergyStore
    @ObservedObject var state: BrowserState
    @State private var range: RangeChoice = .fifteenMinutes
    @State private var offset: Double = 0
    @State private var search = ""
    @State private var sort: SortColumn = .twoMinutes

    private enum SortColumn { case now, twoMinutes, hour, day }

    var body: some View {
        HStack(spacing: 0) {
            sidebar
                .frame(width: 440)
            Divider()
            detail
                .frame(minWidth: 480, maxWidth: .infinity, maxHeight: .infinity)
        }
        .frame(minWidth: 980, minHeight: 460)
    }

    // MARK: - Sidebar

    private func sorted(_ apps: [AppRate]) -> [AppRate] {
        apps.sorted { a, b in
            let (x, y): (Double, Double)
            switch sort {
            case .now: (x, y) = (a.watts, b.watts)
            case .twoMinutes: (x, y) = (a.twoMinuteAverage, b.twoMinuteAverage)
            case .hour: (x, y) = (a.hourAverage, b.hourAverage)
            case .day: (x, y) = (a.dayWh, b.dayWh)
            }
            // Idle apps tie at zero; fall back to 24-hour energy, then name.
            if abs(x - y) > 0.0005 { return x > y }
            if abs(a.dayWh - b.dayWh) > 0.00005 { return a.dayWh > b.dayWh }
            return a.name < b.name
        }
    }

    private func header(_ title: String, _ column: SortColumn) -> some View {
        Button {
            sort = column
        } label: {
            HStack(spacing: 2) {
                Text(title)
                if sort == column {
                    Image(systemName: "chevron.down").font(.system(size: 7, weight: .bold))
                }
            }
            .foregroundStyle(sort == column ? Color.accentColor : Color.secondary)
            .frame(width: 60, alignment: .trailing)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help("Sort by \(title.lowercased())")
    }

    private var sidebar: some View {
        let matches: (AppRate) -> Bool = { search.isEmpty || $0.name.localizedCaseInsensitiveContains(search) }
        let apps = sorted(store.allApps().filter(matches))
        let hardware = sorted(store.allHardware().filter(matches))
        return VStack(spacing: 0) {
            TextField("Filter", text: $search)
                .textFieldStyle(.roundedBorder)
                .padding(10)
            HStack(spacing: 0) {
                Text("APP").frame(maxWidth: .infinity, alignment: .leading)
                header("NOW", .now)
                header("2 MIN", .twoMinutes)
                header("1 HOUR", .hour)
                header("24 H", .day)
            }
            .font(.system(size: 9, weight: .bold))
            .foregroundStyle(.secondary)
            .padding(.horizontal, 12)
            .padding(.bottom, 4)
            Divider()
            ScrollView {
                LazyVStack(spacing: 1) {
                    groupTitle("HARDWARE")
                    ForEach(hardware) { item in
                        sidebarRow(item)
                    }
                    Rectangle()
                        .fill(Color.primary.opacity(0.55))
                        .frame(height: 1)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                    sidebarRow(store.totalRate())
                    groupTitle("APPS · WHAT IS USING THE PROCESSOR")
                    ForEach(apps) { app in
                        sidebarRow(app)
                    }
                }
                .padding(6)
            }
        }
    }

    private func groupTitle(_ title: String) -> some View {
        Text(title)
            .font(.system(size: 9, weight: .bold))
            .foregroundStyle(.secondary)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 6)
            .padding(.top, 8)
            .padding(.bottom, 2)
    }

    private func sidebarRow(_ app: AppRate) -> some View {
        let isSelected = state.selected == app.name
        return Button {
            state.selected = app.name
        } label: {
            HStack(spacing: 0) {
                AppIconView(name: app.name, bundlePath: app.bundlePath, size: 18)
                    .padding(.trailing, 7)
                Text(app.name)
                    .font(.system(size: 12, weight: isSelected ? .semibold : .regular))
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .frame(maxWidth: .infinity, alignment: .leading)
                Text(formatPower(app.watts))
                    .foregroundStyle(sort == .now ? .primary : .secondary)
                    .fontWeight(sort == .now ? .semibold : .regular)
                    .frame(width: 60, alignment: .trailing)
                Text(formatPower(app.twoMinuteAverage))
                    .foregroundStyle(sort == .twoMinutes ? .primary : .secondary)
                    .fontWeight(sort == .twoMinutes ? .semibold : .regular)
                    .frame(width: 60, alignment: .trailing)
                Text(formatPower(app.hourAverage))
                    .foregroundStyle(sort == .hour ? .primary : .secondary)
                    .fontWeight(sort == .hour ? .semibold : .regular)
                    .frame(width: 60, alignment: .trailing)
                Text(formatEnergy(app.dayWh))
                    .foregroundStyle(sort == .day ? .primary : .secondary)
                    .fontWeight(sort == .day ? .semibold : .regular)
                    .frame(width: 60, alignment: .trailing)
            }
            .font(.system(size: 11))
            .monospacedDigit()
            .padding(.horizontal, 6)
            .padding(.vertical, 5)
            .background(isSelected ? Color.accentColor.opacity(0.2) : Color.clear, in: RoundedRectangle(cornerRadius: 6))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    // MARK: - Detail

    private var detail: some View {
        let latest = store.latest ?? Date().timeIntervalSince1970
        let maxOffset = max(0, EnergyStore.window - range.rawValue)
        let clampedOffset = min(offset, maxOffset)
        let end = latest - clampedOffset + (clampedOffset == 0 ? 1 : 0)
        let start = end - range.rawValue
        let name = state.selected
        let inView = store.stats(name: name, start: start, end: end)
        let day = store.stats(name: name, start: latest - EnergyStore.window, end: latest + 1)
        let twoMinutes = store.stats(name: name, start: latest - 120, end: latest + 1)

        return VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 10) {
                AppIconView(name: name, bundlePath: store.bundlePath(for: name), size: 30)
                VStack(alignment: .leading, spacing: 1) {
                    Text(name)
                        .font(.system(size: 17, weight: .semibold))
                        .lineLimit(1)
                    Text(subtitle(for: name))
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Button("Export CSV…") { exportCSV(name: name) }
                    .controlSize(.small)
            }

            HStack(spacing: 8) {
                StatTile(title: "NOW", value: formatPower(day.latest))
                StatTile(title: "LAST 2 MIN", value: formatPower(twoMinutes.average))
                StatTile(title: "AVERAGE IN VIEW", value: formatPower(inView.average))
                StatTile(title: "PEAK IN VIEW", value: formatPower(inView.peak))
                StatTile(title: "ENERGY IN VIEW", value: formatEnergy(inView.wattHours))
                StatTile(title: "ENERGY 24 H", value: formatEnergy(day.wattHours))
            }

            HStack {
                Picker("", selection: $range) {
                    ForEach(RangeChoice.allCases) { Text($0.title).tag($0) }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .frame(maxWidth: 380)
                Spacer()
                Text(clampedOffset == 0 ? "Live" : "Ending \(Self.clock.string(from: Date(timeIntervalSince1970: end)))")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(clampedOffset == 0 ? Color.green : Color.secondary)
                if clampedOffset > 0 {
                    Button("Jump to now") { offset = 0 }
                        .controlSize(.small)
                }
            }

            EnergyChart(store: store, name: name, start: start, end: end)
                .frame(maxWidth: .infinity, maxHeight: .infinity)

            if maxOffset > 0 {
                HStack(spacing: 8) {
                    Text("Earlier")
                        .font(.system(size: 10))
                        .foregroundStyle(.secondary)
                    Slider(
                        value: Binding(
                            get: { maxOffset - clampedOffset },
                            set: { offset = max(0, maxOffset - $0) }
                        ),
                        in: 0...maxOffset
                    )
                    Text("Now")
                        .font(.system(size: 10))
                        .foregroundStyle(.secondary)
                }
            }

            Text("Sampled every \(Int(EnergyStore.sampleInterval)) seconds and kept for 24 hours. App figures are processor energy; memory, graphics and system processes come from the chip's counters; backlight and SSD from the power sensors; the remainder is “\(EnergyStore.otherKey)”.")
                .font(.system(size: 10))
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(16)
    }

    private func subtitle(for name: String) -> String {
        if let component = PowerComponent(rawValue: name) { return component.explanation }
        switch name {
        case EnergyStore.processorKey: return "All processor cores: every app below plus System processes"
        case EnergyStore.totalKey: return "Total power the Mac is using"
        case EnergyStore.otherKey: return "Whole-Mac power minus everything measured: power-conversion losses inside the Mac, Wi-Fi, Bluetooth, speakers, keyboard light and ports"
        case EnergyStore.chipOnlyOtherKey: return "Older readings from before the backlight and SSD were measured separately"
        case EnergyStore.legacyOtherKey: return "Older readings from before the component breakdown: everything except your own apps"
        default: return "Processor energy used by this app and its helpers"
        }
    }

    static let clock: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "HH:mm:ss"
        return f
    }()

    private func exportCSV(name: String) {
        let panel = NSSavePanel()
        let safe = name.replacingOccurrences(of: "/", with: "-")
        panel.nameFieldStringValue = "WattMeter \(safe).csv"
        panel.canCreateDirectories = true
        NSApp.activate(ignoringOtherApps: true)
        if panel.runModal() == .OK, let url = panel.url {
            let csv = name == EnergyStore.totalKey ? store.systemCSV() : store.appCSV(name: name)
            try? csv.write(to: url, atomically: true, encoding: .utf8)
        }
    }
}

private struct StatTile: View {
    let title: String
    let value: String

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(title)
                .font(.system(size: 8.5, weight: .bold))
                .foregroundStyle(.secondary)
            Text(value)
                .font(.system(size: 14, weight: .bold, design: .rounded))
                .monospacedDigit()
                .lineLimit(1)
                .minimumScaleFactor(0.8)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(8)
        .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 8))
    }
}

/// Line chart of one series between two times, with a hover readout.
struct EnergyChart: View {
    @ObservedObject var store: EnergyStore
    let name: String
    let start: Double
    let end: Double
    @State private var hover: CGPoint?

    private let leftInset: CGFloat = 46
    private let bottomInset: CGFloat = 18
    private let topInset: CGFloat = 6

    var body: some View {
        GeometryReader { geo in
            let plotWidth = max(10, geo.size.width - leftInset)
            let plotHeight = max(10, geo.size.height - bottomInset - topInset)
            let span = end - start
            let wanted = Int(span / EnergyStore.sampleInterval)
            let count = max(2, min(Int(plotWidth / 1.5), wanted))
            let buckets = store.buckets(name: name, start: start, end: end, count: count)
            let bucketSeconds = span / Double(count)
            let showPeak = bucketSeconds > EnergyStore.sampleInterval * 1.5
            let top = Self.niceCeiling(buckets.map { showPeak ? $0.peak : $0.average }.max() ?? 0)
            let breakAfter = max(20.0, bucketSeconds * 2.5)

            let xFor: (Double) -> CGFloat = { t in leftInset + CGFloat((t - start) / span) * plotWidth }
            let yFor: (Double) -> CGFloat = { w in topInset + plotHeight - CGFloat(min(1, max(0, w / top))) * plotHeight }

            ZStack(alignment: .topLeading) {
                Canvas { ctx, _ in
                    // Grid and axis labels
                    for step in 0...4 {
                        let value = top * Double(step) / 4.0
                        let y = yFor(value)
                        var line = Path()
                        line.move(to: CGPoint(x: leftInset, y: y))
                        line.addLine(to: CGPoint(x: leftInset + plotWidth, y: y))
                        ctx.stroke(line, with: .color(.secondary.opacity(step == 0 ? 0.45 : 0.16)), lineWidth: 0.6)
                        let label = Text(formatPower(value)).font(.system(size: 9)).foregroundColor(.secondary)
                        ctx.draw(label, at: CGPoint(x: leftInset - 5, y: y), anchor: .trailing)
                    }
                    let formatter = span <= 900 ? EnergyBrowserView.clock : Self.shortClock
                    for step in 0...4 {
                        let t = start + span * Double(step) / 4.0
                        let x = xFor(t)
                        let label = Text(formatter.string(from: Date(timeIntervalSince1970: t)))
                            .font(.system(size: 9)).foregroundColor(.secondary)
                        let anchor: UnitPoint = step == 0 ? .topLeading : (step == 4 ? .topTrailing : .top)
                        ctx.draw(label, at: CGPoint(x: x, y: topInset + plotHeight + 4), anchor: anchor)
                    }

                    // Split into runs so sleep gaps are not drawn as a line.
                    var runs: [[ChartBucket]] = []
                    var currentRun: [ChartBucket] = []
                    var lastTime: Double?
                    for b in buckets where b.count > 0 {
                        if let lt = lastTime, b.time - lt > breakAfter, !currentRun.isEmpty {
                            runs.append(currentRun)
                            currentRun = []
                        }
                        currentRun.append(b)
                        lastTime = b.time
                    }
                    if !currentRun.isEmpty { runs.append(currentRun) }

                    for run in runs {
                        let baseY = yFor(0)
                        if showPeak {
                            var peakArea = Path()
                            peakArea.move(to: CGPoint(x: xFor(run[0].time), y: baseY))
                            for b in run { peakArea.addLine(to: CGPoint(x: xFor(b.time), y: yFor(b.peak))) }
                            peakArea.addLine(to: CGPoint(x: xFor(run[run.count - 1].time), y: baseY))
                            peakArea.closeSubpath()
                            ctx.fill(peakArea, with: .color(.orange.opacity(0.16)))
                        }
                        var area = Path()
                        var line = Path()
                        area.move(to: CGPoint(x: xFor(run[0].time), y: baseY))
                        for (i, b) in run.enumerated() {
                            let p = CGPoint(x: xFor(b.time), y: yFor(b.average))
                            area.addLine(to: p)
                            if i == 0 { line.move(to: p) } else { line.addLine(to: p) }
                        }
                        area.addLine(to: CGPoint(x: xFor(run[run.count - 1].time), y: baseY))
                        area.closeSubpath()
                        ctx.fill(area, with: .color(.accentColor.opacity(0.18)))
                        if run.count == 1 {
                            let p = CGPoint(x: xFor(run[0].time), y: yFor(run[0].average))
                            ctx.fill(Path(ellipseIn: CGRect(x: p.x - 1.5, y: p.y - 1.5, width: 3, height: 3)), with: .color(.accentColor))
                        } else {
                            ctx.stroke(line, with: .color(.accentColor), style: StrokeStyle(lineWidth: 1.4, lineCap: .round, lineJoin: .round))
                        }
                    }

                    if runs.isEmpty {
                        let label = Text("No samples in this period").font(.system(size: 11)).foregroundColor(.secondary)
                        ctx.draw(label, at: CGPoint(x: leftInset + plotWidth / 2, y: topInset + plotHeight / 2))
                    }

                    // Hover crosshair
                    if let hover, hover.x >= leftInset, let b = nearest(buckets: buckets, x: hover.x, xFor: xFor) {
                        let x = xFor(b.time)
                        var rule = Path()
                        rule.move(to: CGPoint(x: x, y: topInset))
                        rule.addLine(to: CGPoint(x: x, y: topInset + plotHeight))
                        ctx.stroke(rule, with: .color(.primary.opacity(0.35)), lineWidth: 0.8)
                        let y = yFor(b.average)
                        ctx.fill(Path(ellipseIn: CGRect(x: x - 3, y: y - 3, width: 6, height: 6)), with: .color(.accentColor))
                    }
                }

                if let hover, hover.x >= leftInset, let b = nearest(buckets: buckets, x: hover.x, xFor: xFor) {
                    let x = xFor(b.time)
                    let text = showPeak
                        ? "\(EnergyBrowserView.clock.string(from: Date(timeIntervalSince1970: b.time)))  ·  avg \(formatPower(b.average))  ·  peak \(formatPower(b.peak))"
                        : "\(EnergyBrowserView.clock.string(from: Date(timeIntervalSince1970: b.time)))  ·  \(formatPower(b.average))"
                    Text(text)
                        .font(.system(size: 10.5, weight: .medium))
                        .monospacedDigit()
                        .padding(.horizontal, 7)
                        .padding(.vertical, 3)
                        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 5))
                        .fixedSize()
                        .position(x: min(max(x, leftInset + 110), geo.size.width - 110), y: topInset + 10)
                }
            }
            .contentShape(Rectangle())
            .onContinuousHover { phase in
                switch phase {
                case .active(let point): hover = point
                case .ended: hover = nil
                }
            }
        }
        .padding(8)
        .background(Color.primary.opacity(0.035), in: RoundedRectangle(cornerRadius: 10))
    }

    private func nearest(buckets: [ChartBucket], x: CGFloat, xFor: (Double) -> CGFloat) -> ChartBucket? {
        var best: ChartBucket?
        var bestDistance = CGFloat.greatestFiniteMagnitude
        for b in buckets where b.count > 0 {
            let d = abs(xFor(b.time) - x)
            if d < bestDistance {
                bestDistance = d
                best = b
            }
        }
        return bestDistance <= 40 ? best : nil
    }

    static let shortClock: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "HH:mm"
        return f
    }()

    static func niceCeiling(_ value: Double) -> Double {
        guard value > 0 else { return 1 }
        let magnitude = pow(10, floor(log10(value)))
        let normalized = value / magnitude
        let nice: Double
        if normalized <= 1 { nice = 1 } else if normalized <= 2 { nice = 2 } else if normalized <= 5 { nice = 5 } else { nice = 10 }
        return max(0.1, nice * magnitude)
    }
}

final class EnergyBrowserWindow: NSObject, NSWindowDelegate {
    private var window: NSWindow?
    private let state = BrowserState()
    private let store: EnergyStore

    init(store: EnergyStore) {
        self.store = store
    }

    func show(selecting name: String?) {
        if let name { state.selected = name }
        if window == nil {
            let w = NSWindow(
                contentRect: NSRect(x: 0, y: 0, width: 1100, height: 600),
                styleMask: [.titled, .closable, .miniaturizable, .resizable],
                backing: .buffered,
                defer: false
            )
            w.title = "WattMeter — App Power"
            w.isReleasedWhenClosed = false
            w.contentViewController = NSHostingController(rootView: EnergyBrowserView(store: store, state: state))
            w.setContentSize(NSSize(width: 1100, height: 600))
            w.center()
            w.delegate = self
            window = w
        }
        NSApp.activate(ignoringOtherApps: true)
        window?.makeKeyAndOrderFront(nil)
    }
}
