import Foundation

public extension Account {
    var title: String { alias ?? email }

    /// Title for a list, adding the workspace when another account shares it.
    func title(among accounts: [Account]) -> String {
        guard accounts.filter({ $0.title == title }).count > 1 else { return title }
        return "\(title) (\(accountName ?? planName ?? "Personal"))"
    }

    func subtitle(skydive: SkydiveUsage? = nil, now: Date = Date()) -> String {
        let windows = [usage?.primary, usage?.secondary].compactMap { $0?.text(now: now) }
        let skydiveText = [skydive].compactMap { $0?.text(now: now) }
        let failure = usage?.refresh?.failed == true ? ["update failed"] : []
        return ([planName].compactMap { $0 } + windows + skydiveText + failure).joined(separator: " · ")
    }

    private var planName: String? {
        plan?.replacingOccurrences(of: "_", with: " ").capitalized
    }
}

/// The percentages below 10% in a subtitle, which are the single-digit ones.
public func lowPercentages(in subtitle: String) -> [NSRange] {
    let pattern = try! NSRegularExpression(pattern: #"\b[0-9]%"#)
    return pattern.matches(in: subtitle, range: NSRange(subtitle.startIndex..., in: subtitle)).map(\.range)
}

extension UsageWindow {
    /// Remaining quota. A window whose reset time has passed is stale, so its
    /// percentage is not shown as if it were current.
    func text(now: Date) -> String {
        if let resetsAt, resetsAt <= now.timeIntervalSince1970 { return "\(label) –" }
        let left = Int(min(100, max(0, 100 - usedPercent)).rounded())
        let text = "\(label) \(left)% left"
        guard windowMinutes == Self.weekly, let resetsAt else { return text }
        return text + " (resets in \(countdown(resetsAt - now.timeIntervalSince1970)))"
    }

    private static let weekly = 10080

    private var label: String {
        switch windowMinutes {
        case Self.weekly: return "Weekly"
        case let minutes? where minutes >= 1440: return "\(minutes / 1440)d"
        case let minutes? where minutes >= 60: return "\(minutes / 60)h"
        case let minutes?: return "\(minutes)m"
        case nil: return "Limit"
        }
    }
}

/// The two largest units, such as "3d 4h", "4h 10m" or "10m".
func countdown(_ seconds: Double) -> String {
    // Rounded up, so the last minute never reads "0m".
    let minutes = Int((seconds / 60).rounded(.up))
    let (days, hours) = (minutes / 1440, minutes % 1440 / 60)
    if days > 0 { return hours > 0 ? "\(days)d \(hours)h" : "\(days)d" }
    if hours > 0 { return minutes % 60 > 0 ? "\(hours)h \(minutes % 60)m" : "\(hours)h" }
    return "\(minutes)m"
}
