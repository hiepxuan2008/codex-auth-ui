import AppKit
import CodexAuthBarCore

/// A two-line menu item title with low percentages in red. NSMenuItem.subtitle
/// only takes plain text, so the second line is drawn as part of the title.
func menuText(title: String, subtitle: String, enabled: Bool) -> NSAttributedString {
    let text = NSMutableAttributedString(
        string: title,
        attributes: [
            .font: NSFont.menuFont(ofSize: 0),
            .foregroundColor: enabled ? NSColor.labelColor : .disabledControlTextColor,
        ])
    let detail = NSMutableAttributedString(
        string: "\n" + subtitle,
        attributes: [
            .font: NSFont.menuFont(ofSize: NSFont.smallSystemFontSize),
            .foregroundColor: enabled ? NSColor.secondaryLabelColor : .disabledControlTextColor,
        ])
    if enabled {
        for range in lowPercentages(in: detail.string) {
            detail.addAttribute(.foregroundColor, value: NSColor.systemRed, range: range)
        }
    }
    text.append(detail)
    return text
}
