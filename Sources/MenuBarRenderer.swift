import AppKit

enum MenuBarStyle: String, CaseIterable {
    case stacked = "stacked"
    case inline = "inline"

    var title: String {
        switch self {
        case .stacked: return "Stacked (in over out)"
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
        let graphicWidth: CGFloat = 25
        let percentWidth: CGFloat = showPercent ? 35 : 0

        let textWidth: CGFloat
        switch style {
        case .stacked:
            textWidth = 29
        case .inline:
            textWidth = 80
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
            ? NSColor(calibratedRed: 1.0, green: 0.55, blue: 0.16, alpha: 1.0)
            : NSColor(calibratedRed: 0.88, green: 0.40, blue: 0.02, alpha: 1.0)
        let amberColor = isDark
            ? NSColor(calibratedRed: 1.0, green: 0.82, blue: 0.22, alpha: 1.0)
            : NSColor(calibratedRed: 0.72, green: 0.52, blue: 0.0, alpha: 1.0)
        let redColor = isDark
            ? NSColor(calibratedRed: 1.0, green: 0.34, blue: 0.32, alpha: 1.0)
            : NSColor(calibratedRed: 0.85, green: 0.16, blue: 0.14, alpha: 1.0)
        let tealColor = isDark
            ? NSColor(calibratedRed: 0.34, green: 0.82, blue: 0.94, alpha: 1.0)
            : NSColor(calibratedRed: 0.05, green: 0.52, blue: 0.68, alpha: 1.0)

        let state = snapshot.flowState

        // The battery's colour is the state: green charging, orange running on
        // battery (red when low), amber draining while plugged in, teal holding.
        let fillColor: NSColor
        switch state {
        case .charging:
            fillColor = greenColor
        case .drainingOnBattery:
            fillColor = snapshot.batteryPercent <= 20 ? redColor : orangeColor
        case .drainingOnAC:
            fillColor = amberColor
        case .holdingOnAC:
            fillColor = tealColor
        }

        // 1. Battery graphic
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

        // 3. Watt in and watt out. No labels: power in is always green, power out
        // always orange, and a zero reading is dimmed.
        let inStr = formatWattsCompact(snapshot.wattsIn)
        let outStr = formatWattsCompact(snapshot.wattsOut)
        let inValueColor: NSColor = snapshot.wattsIn >= 0.5 ? greenColor : secondaryText
        let outValueColor: NSColor = snapshot.wattsOut >= 0.05 ? orangeColor : secondaryText

        switch style {
        case .stacked:
            let valFont = NSFont.monospacedDigitSystemFont(ofSize: 9.5, weight: .semibold)
            let inAttrs: [NSAttributedString.Key: Any] = [.font: valFont, .foregroundColor: inValueColor]
            let outAttrs: [NSAttributedString.Key: Any] = [.font: valFont, .foregroundColor: outValueColor]
            let width: CGFloat = 28
            let inSize = inStr.size(withAttributes: inAttrs)
            inStr.draw(at: NSPoint(x: cursorX + width - inSize.width, y: 11.2), withAttributes: inAttrs)
            let outSize = outStr.size(withAttributes: outAttrs)
            outStr.draw(at: NSPoint(x: cursorX + width - outSize.width, y: 1.2), withAttributes: outAttrs)

        case .inline:
            let valFont = NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .medium)
            let attr = NSMutableAttributedString()
            attr.append(NSAttributedString(string: inStr, attributes: [.font: valFont, .foregroundColor: inValueColor]))
            attr.append(NSAttributedString(string: " · ", attributes: [.font: valFont, .foregroundColor: secondaryText]))
            attr.append(NSAttributedString(string: outStr, attributes: [.font: valFont, .foregroundColor: outValueColor]))
            let sz = attr.size()
            attr.draw(at: NSPoint(x: cursorX, y: (rect.height - sz.height) * 0.5))
        }
    }
}
