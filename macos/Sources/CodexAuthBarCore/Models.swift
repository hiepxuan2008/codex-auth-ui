import Foundation

/// The subset of the documents in docs/json-api.md that the menu needs.
/// Unknown fields are ignored, as that contract requires.
public struct Account: Decodable, Equatable, Sendable {
    public let accountKey: String
    public let email: String
    public let alias: String?
    public let accountName: String?
    public let plan: String?
    public let planExpiresAt: Double?
    public let active: Bool
    public let usage: Usage?
}

public struct Usage: Decodable, Equatable, Sendable {
    public let primary: UsageWindow?
    public let secondary: UsageWindow?
    public let refresh: UsageRefresh?
}

public struct UsageRefresh: Decodable, Equatable, Sendable {
    public let status: String

    /// Unknown statuses are not treated as failures.
    var failed: Bool { ["http_error", "missing_auth", "error"].contains(status) }
}

public struct UsageWindow: Decodable, Equatable, Sendable {
    public let usedPercent: Double
    public let windowMinutes: Int?
    public let resetsAt: Double?
}

struct ListDocument: Decodable {
    let accounts: [Account]
}

struct SwitchDocument: Decodable {
    let switchedTo: Account
    let daemon: String?
}

struct RemoveDocument: Decodable {
    let newActiveAccountKey: String?
}

struct ErrorDocument: Decodable {
    struct Body: Decodable {
        let message: String
    }
    let error: Body
}
