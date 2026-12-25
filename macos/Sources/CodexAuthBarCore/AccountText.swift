import Foundation

public extension Account {
    var title: String { alias ?? email }

    /// The plan and, when the account has one, its workspace.
    var detail: String {
        [planName, accountName].compactMap { $0 }.joined(separator: " · ")
    }

    /// One-line name for alerts and submenus.
    func title(among accounts: [Account]) -> String {
        guard accounts.filter({ $0.title == title }).count > 1 else { return title }
        return "\(title) (\(accountName ?? planName ?? "Personal"))"
    }

    var usageUpdateFailed: Bool { usage?.refresh?.failed == true }

    /// The limit with this window length, wherever the server lists it.
    func limit(minutes: Int, now: Date = Date()) -> UsageCell {
        [usage?.primary, usage?.secondary].compactMap { $0 }
            .first { $0.windowMinutes == minutes }?.cell(now: now) ?? .unknown
    }

    private var planName: String? {
        plan?.replacingOccurrences(of: "_", with: " ").capitalized
    }
}

/// The end of the paid period. It is the next billing date only if the
/// subscription renews, which the stored account data does not say.
public struct BillingDate: Equatable, Sendable {
    let date: Date
    let remaining: Double

    /// Nil when unknown or already past, which means the stored date is old.
    public init?(_ account: Account, now: Date = Date()) {
        guard let expires = account.planExpiresAt, expires > now.timeIntervalSince1970 else { return nil }
        date = Date(timeIntervalSince1970: expires)
        remaining = expires - now.timeIntervalSince1970
    }

    public func day(locale: Locale = .current, timeZone: TimeZone = .current) -> String {
        date.formatted(Date.FormatStyle(locale: locale, timeZone: timeZone).day().month(.abbreviated))
    }

    /// Whole days, which is precise enough for a bill.
    public var countdown: String {
        let days = Int(remaining / 86400)
        return days > 0 ? "in \(days)d" : "in <1d"
    }

    public func description(locale: Locale = .current, timeZone: TimeZone = .current) -> String {
        let style = Date.FormatStyle(locale: locale, timeZone: timeZone)
            .weekday(.abbreviated).day().month(.abbreviated).year()
        return "\(date.formatted(style)) (\(countdown)), unless cancelled"
    }
}

/// What one limit shows: the share left, and when it resets.
public struct UsageCell: Equatable, Sendable {
    public let percentLeft: Int?
    public let detail: String
    public let resetsAt: Date?

    public static let unknown = UsageCell(percentLeft: nil, detail: "")

    public var isLow: Bool { percentLeft.map { $0 < 10 } ?? false }
    public var percentText: String { percentLeft.map { "\($0)%" } ?? "–" }

    init(percentLeft: Int?, detail: String, resetsAt: Date? = nil) {
        self.percentLeft = percentLeft
        self.detail = detail
        self.resetsAt = resetsAt
    }

    init(used: Double, detail: String, resetsAt: Date? = nil) {
        self.init(
            percentLeft: Int(min(100, max(0, 100 - used)).rounded()), detail: detail, resetsAt: resetsAt)
    }

    /// Full wording with the exact reset date, in the user's own date format.
    public func description(locale: Locale = .current, timeZone: TimeZone = .current) -> String {
        guard let percentLeft else { return "not available" }
        guard let resetsAt else {
            return "\(percentLeft)% left" + (detail.isEmpty ? "" : ", \(detail)")
        }
        let date = Date.FormatStyle(locale: locale, timeZone: timeZone)
            .weekday(.abbreviated).day().month(.abbreviated)
        let time = Date.FormatStyle(locale: locale, timeZone: timeZone).hour().minute()
        return "\(percentLeft)% left, resets \(resetsAt.formatted(date)) at \(resetsAt.formatted(time)) (in \(detail))"
    }
}

extension UsageWindow {
    /// A window whose reset time has passed is stale, so its percentage is not
    /// shown as if it were current.
    func cell(now: Date) -> UsageCell {
        guard let resetsAt else { return UsageCell(used: usedPercent, detail: "") }
        var remaining = resetsAt - now.timeIntervalSince1970
        // An unused window restarts from "now" on the server, whose clock may
        // be ahead, so it could otherwise read "5h 1m" for a 5-hour limit.
        if let windowMinutes { remaining = min(remaining, Double(windowMinutes) * 60) }
        return remaining > 0
            ? UsageCell(
                used: usedPercent, detail: countdown(remaining), resetsAt: Date(timeIntervalSince1970: resetsAt))
            : .unknown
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
