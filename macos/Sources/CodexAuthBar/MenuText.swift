import AppKit
import CodexAuthBarCore

struct AccountRow {
    let title: String
    let detail: String
    let warning: Bool
    let enabled: Bool
    let cells: [UsageCell]
    /// Shown in a last column without a bar.
    let billing: BillingDate?
}

/// Lays accounts out in columns inside ordinary menu items. Tab stops and
/// attachments are used rather than custom views, so the system still handles
/// highlighting, clicks, the keyboard and checkmarks.
struct AccountTable {
    private static let titleFont = NSFont.menuFont(ofSize: 0)
    private static let numberFont = NSFont.monospacedDigitSystemFont(
        ofSize: titleFont.pointSize, weight: .regular)
    private static let detailFont = NSFont.menuFont(ofSize: NSFont.smallSystemFontSize)
    private static let barSize = NSSize(width: 68, height: 4)
    private static let columnWidth: CGFloat = 92
    private static let maxNameWidth: CGFloat = 280

    private let headings: [String]
    private let firstColumn: CGFloat

    init(headings: [String], rows: [AccountRow]) {
        self.headings = headings
        let widths = rows.flatMap {
            [Self.name($0).size().width, Self.text($0.detail, Self.detailFont, .labelColor).size().width]
        }
        firstColumn = min(widths.max() ?? 0, Self.maxNameWidth).rounded(.up) + 24
    }

    func header() -> NSAttributedString {
        let line = NSMutableAttributedString()
        for heading in ["Account"] + headings {
            if line.length > 0 { line.append(Self.text("\t", Self.detailFont, .secondaryLabelColor)) }
            line.append(Self.text(heading, Self.detailFont, .secondaryLabelColor))
        }
        return styled(line)
    }

    func title(_ row: AccountRow) -> NSAttributedString {
        let primary: NSColor = row.enabled ? .labelColor : .disabledControlTextColor
        let secondary: NSColor = row.enabled ? .secondaryLabelColor : .disabledControlTextColor
        let low: NSColor = row.enabled ? .systemRed : .disabledControlTextColor

        let top = NSMutableAttributedString(attributedString: fit(Self.name(row)))
        let bars = NSMutableAttributedString()
        let bottom = NSMutableAttributedString(
            attributedString: fit(Self.text(row.detail, Self.detailFont, secondary)))
        for cell in row.cells {
            top.append(Self.text("\t" + cell.percentText, Self.numberFont, cell.isLow ? low : primary))
            bars.append(Self.text("\t", Self.detailFont, primary))
            bars.append(Self.bar(cell, color: cell.isLow ? low : secondary))
            bottom.append(Self.text("\t" + cell.detail, Self.detailFont, secondary))
        }
        if let billing = row.billing {
            top.append(Self.text("\t" + billing.day(), Self.numberFont, primary))
            bottom.append(Self.text("\t" + billing.countdown, Self.detailFont, secondary))
        }
        top.append(Self.text("\n", Self.titleFont, primary))
        bars.append(Self.text("\n", Self.detailFont, primary))

        let result = NSMutableAttributedString(attributedString: styled(top))
        result.append(styled(bars, lineHeight: 7))
        result.append(styled(bottom))
        return result
    }

    private func styled(_ line: NSAttributedString, lineHeight: CGFloat? = nil) -> NSAttributedString {
        let style = NSMutableParagraphStyle()
        style.tabStops = headings.indices.map {
            NSTextTab(textAlignment: .left, location: firstColumn + CGFloat($0) * Self.columnWidth)
        }
        if let lineHeight {
            style.minimumLineHeight = lineHeight
            style.maximumLineHeight = lineHeight
        }
        let result = NSMutableAttributedString(attributedString: line)
        result.addAttribute(.paragraphStyle, value: style, range: NSRange(location: 0, length: result.length))
        return result
    }

    /// Shortens text that would run into the first column.
    private func fit(_ text: NSAttributedString) -> NSAttributedString {
        let result = NSMutableAttributedString(attributedString: text)
        guard result.size().width > Self.maxNameWidth else { return result }
        while result.length > 1, result.size().width > Self.maxNameWidth - 12 {
            let last = (result.string as NSString).rangeOfComposedCharacterSequence(at: result.length - 1)
            result.deleteCharacters(in: last)
        }
        result.append(NSAttributedString(string: "…", attributes: result.attributes(at: 0, effectiveRange: nil)))
        return result
    }

    private static func name(_ row: AccountRow) -> NSAttributedString {
        let color: NSColor = row.enabled ? .labelColor : .disabledControlTextColor
        let result = NSMutableAttributedString()
        if row.warning,
            let symbol = NSImage(
                systemSymbolName: "exclamationmark.triangle.fill",
                accessibilityDescription: "Usage could not be updated")?
                .withSymbolConfiguration(
                    .init(pointSize: 10, weight: .regular).applying(.init(paletteColors: [.white, .systemOrange])))
        {
            result.append(attachment(symbol, y: -1))
            result.append(text(" ", titleFont, color))
        }
        result.append(text(row.title, titleFont, color))
        return result
    }

    private static func bar(_ cell: UsageCell, color: NSColor) -> NSAttributedString {
        // Drawn on demand, so the colors follow light and dark mode.
        let image = NSImage(size: barSize, flipped: false) { rect in
            NSColor.quaternaryLabelColor.setFill()
            NSBezierPath(roundedRect: rect, xRadius: 2, yRadius: 2).fill()
            if let percent = cell.percentLeft {
                var filled = rect
                // An empty limit keeps a small red mark rather than vanishing.
                filled.size.width = max(rect.height, rect.width * CGFloat(percent) / 100)
                color.setFill()
                NSBezierPath(roundedRect: filled, xRadius: 2, yRadius: 2).fill()
            }
            return true
        }
        return attachment(image, y: 0)
    }

    private static func attachment(_ image: NSImage, y: CGFloat) -> NSAttributedString {
        let attachment = NSTextAttachment()
        attachment.image = image
        attachment.bounds = NSRect(origin: NSPoint(x: 0, y: y), size: image.size)
        return NSAttributedString(attachment: attachment)
    }

    private static func text(_ string: String, _ font: NSFont, _ color: NSColor) -> NSAttributedString {
        NSAttributedString(string: string, attributes: [.font: font, .foregroundColor: color])
    }
}
