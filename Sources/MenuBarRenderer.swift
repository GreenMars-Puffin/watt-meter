import AppKit

enum MenuBarStyle: String, CaseIterable {
    case stacked = "stacked"
    case inline = "inline"

    var title: String {
        switch self {
        case .stacked: return "Compact Stacked (IN / OUT)"
        case .inline: return "Inline (in · out)"
        }
    }
}

enum MenuBarRenderer {
    static func formatWattsCompact(_ w: Double) -> String {
        let clamped = max(0.0, w)
        if clamped < 0.05 {
            return "0W"
        } else if clamped < 10.0 {
            return String(format: "%.1fW", clamped)
        } else {
            return String(format: "%.0fW", round(clamped))
        }
    }

    static func makeStatusImage(
        snapshot: PowerSnapshot,
        style: MenuBarStyle,
        showPercent: Bool,
        appearance: NSAppearance?
    ) -> NSImage {
        let height: CGFloat = 22
        let graphicWidth: CGFloat = 33
        let percentWidth: CGFloat = showPercent ? 31 : 0

        let textWidth: CGFloat
        switch style {
        case .stacked:
            textWidth = 48
        case .inline:
            textWidth = 86
        }

        let totalWidth = ceil(2 + graphicWidth + percentWidth + 4 + textWidth + 2)
        let size = NSSize(width: totalWidth, height: height)

        let image = NSImage(size: size, flipped: false) { rect in
            let drawBlock = {
                drawContent(
                    in: rect,
                    snapshot: snapshot,
                    style: style,
                    showPercent: showPercent,
                    graphicWidth: graphicWidth,
                    percentWidth: percentWidth
                )
            }

            if let appearance {
                appearance.performAsCurrentDrawingAppearance {
                    drawBlock()
                }
            } else {
                drawBlock()
            }
            return true
        }
        image.isTemplate = false
        return image
    }

    private static func drawContent(
        in rect: NSRect,
        snapshot: PowerSnapshot,
        style: MenuBarStyle,
        showPercent: Bool,
        graphicWidth: CGFloat,
        percentWidth: CGFloat
    ) {
        let isDark = NSAppearance.currentDrawing().bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        let primaryText = isDark ? NSColor.white : NSColor.black
        let secondaryText = isDark ? NSColor.white.withAlphaComponent(0.62) : NSColor.black.withAlphaComponent(0.55)
        let strokeColor = isDark ? NSColor.white.withAlphaComponent(0.82) : NSColor.black.withAlphaComponent(0.75)

        let greenColor = isDark
            ? NSColor(calibratedRed: 0.24, green: 0.87, blue: 0.44, alpha: 1.0)
            : NSColor(calibratedRed: 0.08, green: 0.65, blue: 0.26, alpha: 1.0)
        let orangeColor = isDark
            ? NSColor(calibratedRed: 1.0, green: 0.64, blue: 0.18, alpha: 1.0)
            : NSColor(calibratedRed: 0.88, green: 0.45, blue: 0.02, alpha: 1.0)
        let redColor = isDark
            ? NSColor(calibratedRed: 1.0, green: 0.34, blue: 0.32, alpha: 1.0)
            : NSColor(calibratedRed: 0.85, green: 0.16, blue: 0.14, alpha: 1.0)
        let tealColor = isDark
            ? NSColor(calibratedRed: 0.34, green: 0.82, blue: 0.94, alpha: 1.0)
            : NSColor(calibratedRed: 0.05, green: 0.52, blue: 0.68, alpha: 1.0)

        let state = snapshot.flowState

        let fillColor: NSColor
        let arrowColor: NSColor
        switch state {
        case .charging:
            fillColor = greenColor
            arrowColor = greenColor
        case .drainingOnBattery:
            let low = snapshot.batteryPercent <= 20
            fillColor = low ? redColor : orangeColor
            arrowColor = low ? redColor : orangeColor
        case .drainingOnAC:
            fillColor = redColor
            arrowColor = redColor
        case .holdingOnAC:
            fillColor = tealColor
            arrowColor = tealColor
        }

        // 1. Adaptive Battery + Flow Arrow Graphic
        let bx: CGFloat = 2
        let by: CGFloat = 5
        let bw: CGFloat = 21
        let bh: CGFloat = 12

        // Battery body outline
        let bodyRect = NSRect(x: bx, y: by, width: bw, height: bh)
        let bodyPath = NSBezierPath(roundedRect: bodyRect, xRadius: 2.8, yRadius: 2.8)
        bodyPath.lineWidth = 1.15
        strokeColor.setStroke()
        bodyPath.stroke()

        // Positive terminal nub
        let nubRect = NSRect(x: bx + bw + 0.8, y: by + 3.6, width: 1.8, height: 4.8)
        let nubPath = NSBezierPath(roundedRect: nubRect, xRadius: 0.8, yRadius: 0.8)
        strokeColor.setFill()
        nubPath.fill()

        // Battery level fill
        let inset: CGFloat = 2.0
        let maxFillW = bw - inset * 2
        let ratio = CGFloat(max(4, min(100, snapshot.batteryPercent))) / 100.0
        let fillW = max(2.0, maxFillW * ratio)
        let fillRect = NSRect(x: bx + inset, y: by + inset, width: fillW, height: bh - inset * 2)
        let fillPath = NSBezierPath(roundedRect: fillRect, xRadius: 1.3, yRadius: 1.3)
        fillColor.setFill()
        fillPath.fill()

        // Subtle bolt inside battery when plugged in
        if snapshot.externalConnected {
            let bolt = NSBezierPath()
            let cx = bx + bw * 0.5
            let cy = by + bh * 0.5
            bolt.move(to: NSPoint(x: cx + 0.8, y: cy + 4.3))
            bolt.line(to: NSPoint(x: cx - 2.4, y: cy - 0.3))
            bolt.line(to: NSPoint(x: cx + 0.1, y: cy - 0.3))
            bolt.line(to: NSPoint(x: cx - 0.8, y: cy - 4.3))
            bolt.line(to: NSPoint(x: cx + 2.4, y: cy + 0.3))
            bolt.line(to: NSPoint(x: cx - 0.1, y: cy + 0.3))
            bolt.close()

            // Subtle outline for legibility over green/empty background
            (isDark ? NSColor.black.withAlphaComponent(0.55) : NSColor.white.withAlphaComponent(0.8)).setStroke()
            bolt.lineWidth = 1.2
            bolt.stroke()

            (isDark ? NSColor.white : NSColor.black).setFill()
            bolt.fill()
        }

        // Directional adaptive flow indicator right beside the battery nub
        let ax = bx + bw + 6.8
        let ay = by + bh * 0.5
        switch state {
        case .charging:
            drawFlowArrow(center: NSPoint(x: ax, y: ay), pointingUp: true, color: arrowColor)
        case .drainingOnBattery, .drainingOnAC:
            drawFlowArrow(center: NSPoint(x: ax, y: ay), pointingUp: false, color: arrowColor)
        case .holdingOnAC:
            // Calm horizontal equilibrium bar (steady on AC)
            let bar = NSBezierPath(roundedRect: NSRect(x: ax - 2.8, y: ay - 1.1, width: 5.6, height: 2.2), xRadius: 1.0, yRadius: 1.0)
            arrowColor.setFill()
            bar.fill()
        }

        // 2. Optional Battery Percentage
        var cursorX = 2 + graphicWidth + 3
        if showPercent {
            let pctStr = "\(snapshot.batteryPercent)%"
            let pctFont = NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .medium)
            let pctAttrs: [NSAttributedString.Key: Any] = [
                .font: pctFont,
                .foregroundColor: primaryText
            ]
            let pctSize = pctStr.size(withAttributes: pctAttrs)
            let pctY = (rect.height - pctSize.height) * 0.5
            pctStr.draw(at: NSPoint(x: cursorX, y: pctY), withAttributes: pctAttrs)
            cursorX += percentWidth
        } else {
            cursorX += 1
        }

        // 3. Watt In & Watt Out Readout
        let inStr = formatWattsCompact(snapshot.wattsIn)
        let outStr = formatWattsCompact(snapshot.wattsOut)

        let inValueColor: NSColor = snapshot.wattsIn >= 0.5 ? greenColor : secondaryText
        let outValueColor: NSColor = state.isDraining ? (snapshot.batteryPercent <= 20 && !snapshot.externalConnected ? redColor : orangeColor) : primaryText

        switch style {
        case .stacked:
            let tagFont = NSFont.systemFont(ofSize: 7.0, weight: .bold)
            let valFont = NSFont.monospacedDigitSystemFont(ofSize: 9.5, weight: .semibold)

            let tagAttrs: [NSAttributedString.Key: Any] = [
                .font: tagFont,
                .foregroundColor: secondaryText
            ]
            let inValAttrs: [NSAttributedString.Key: Any] = [
                .font: valFont,
                .foregroundColor: inValueColor
            ]
            let outValAttrs: [NSAttributedString.Key: Any] = [
                .font: valFont,
                .foregroundColor: outValueColor
            ]

            // Top row: IN  32W
            let topBaselineY: CGFloat = 11.2
            let botBaselineY: CGFloat = 1.2

            "IN".draw(at: NSPoint(x: cursorX, y: topBaselineY + 1.2), withAttributes: tagAttrs)
            let inSize = inStr.size(withAttributes: inValAttrs)
            inStr.draw(at: NSPoint(x: cursorX + 47 - inSize.width, y: topBaselineY), withAttributes: inValAttrs)

            // Bottom row: OUT 11W
            "OUT".draw(at: NSPoint(x: cursorX, y: botBaselineY + 1.2), withAttributes: tagAttrs)
            let outSize = outStr.size(withAttributes: outValAttrs)
            outStr.draw(at: NSPoint(x: cursorX + 47 - outSize.width, y: botBaselineY), withAttributes: outValAttrs)

        case .inline:
            let valFont = NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .medium)
            let lblFont = NSFont.systemFont(ofSize: 9.5, weight: .regular)

            let attr = NSMutableAttributedString()
            attr.append(NSAttributedString(string: inStr, attributes: [.font: valFont, .foregroundColor: inValueColor]))
            attr.append(NSAttributedString(string: " in · ", attributes: [.font: lblFont, .foregroundColor: secondaryText]))
            attr.append(NSAttributedString(string: outStr, attributes: [.font: valFont, .foregroundColor: outValueColor]))
            attr.append(NSAttributedString(string: " out", attributes: [.font: lblFont, .foregroundColor: secondaryText]))

            let sz = attr.size()
            attr.draw(at: NSPoint(x: cursorX, y: (rect.height - sz.height) * 0.5))
        }
    }

    private static func drawFlowArrow(center: NSPoint, pointingUp: Bool, color: NSColor) {
        let dir: CGFloat = pointingUp ? 1.0 : -1.0
        let path = NSBezierPath()

        // Crisp arrow shaft + chevron head
        let halfH: CGFloat = 4.6
        let tipY = center.y + halfH * dir
        let tailY = center.y - halfH * dir
        let wingY = tipY - 3.3 * dir
        let wingX: CGFloat = 3.1

        // Shaft
        path.move(to: NSPoint(x: center.x, y: tailY))
        path.line(to: NSPoint(x: center.x, y: tipY - 0.6 * dir))

        // Chevron head
        path.move(to: NSPoint(x: center.x - wingX, y: wingY))
        path.line(to: NSPoint(x: center.x, y: tipY))
        path.line(to: NSPoint(x: center.x + wingX, y: wingY))

        path.lineWidth = 1.65
        path.lineCapStyle = .round
        path.lineJoinStyle = .round
        color.setStroke()
        path.stroke()
    }
}
