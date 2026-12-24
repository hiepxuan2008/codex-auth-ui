import Foundation

/// The weekly Skydive trial allowance, which is separate from Codex limits.
public struct SkydiveUsage: Equatable, Sendable {
    let usedPercent: Double
    let windowSeconds: Double
    let resetsAt: Double
    let willReset: Bool
    let fetchedAt: Double

    /// Nil unless the response describes a trial: on plans that include
    /// Skydive it shares the Codex limits, which are already shown.
    static func parse(_ data: Data, now: Date) -> SkydiveUsage? {
        struct Response: Decodable {
            struct Limit: Decodable { let primaryWindow: Window? }
            struct Window: Decodable {
                let usedPercent: Double
                let limitWindowSeconds: Double
                let resetAt: Double
                let isTrial: Bool?
                let willReset: Bool?
            }
            let rateLimit: Limit?
        }
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        guard let window = try? decoder.decode(Response.self, from: data).rateLimit?.primaryWindow,
            window.isTrial == true
        else { return nil }
        return SkydiveUsage(
            usedPercent: window.usedPercent, windowSeconds: window.limitWindowSeconds,
            resetsAt: window.resetAt, willReset: window.willReset ?? true,
            fetchedAt: now.timeIntervalSince1970)
    }

    public func cell(now: Date = Date()) -> UsageCell {
        let remaining = resetsAt - now.timeIntervalSince1970
        if remaining <= 0 { return .unknown }
        // The week starts on first use. Until then the server reports a full
        // window from now, which is not a real reset time.
        if usedPercent == 0, resetsAt - fetchedAt >= windowSeconds - 60 {
            return UsageCell(used: 0, detail: "not started")
        }
        guard willReset else { return UsageCell(used: usedPercent, detail: "no reset") }
        return UsageCell(
            used: usedPercent, detail: countdown(remaining), resetsAt: Date(timeIntervalSince1970: resetsAt))
    }
}

/// Reads Skydive usage, which codex-auth does not report, with the same request
/// the Skydive app makes. Read-only: it never refreshes or stores tokens.
public struct SkydiveClient: Sendable {
    public typealias Fetch = @Sendable (URLRequest) async throws -> (Data, URLResponse)

    private let accountsDirectory: URL
    private let url: URL
    private let fetch: Fetch

    public init(
        environment: [String: String] = ProcessInfo.processInfo.environment, fetch: Fetch? = nil
    ) {
        let home = environment["CODEX_HOME"].flatMap { $0.isEmpty ? nil : URL(fileURLWithPath: $0) }
            ?? URL(fileURLWithPath: environment["HOME"] ?? NSHomeDirectory()).appendingPathComponent(".codex")
        accountsDirectory = home.appendingPathComponent("accounts")
        url = Self.endpoint(environment)
        let session = URLSession(configuration: .ephemeral)
        self.fetch = fetch ?? { try await session.data(for: $0) }
    }

    /// Requests carry access tokens, so the test override exists only in debug
    /// builds and only accepts this machine.
    static func endpoint(_ environment: [String: String]) -> URL {
        #if DEBUG
            if let url = environment["CODEX_AUTH_BAR_SKYDIVE_URL"].flatMap(URL.init(string:)),
                ["127.0.0.1", "localhost"].contains(url.host)
            {
                return url
            }
        #endif
        return URL(string: "https://chatgpt.com/backend-api/wham/usage?source=skydive")!
    }

    /// Usage by account key. Accounts that fail or have no trial are absent.
    public func usage(for accounts: [Account]) async -> [String: SkydiveUsage] {
        await withTaskGroup(of: (String, SkydiveUsage?).self) { group in
            for key in accounts.map(\.accountKey) { group.addTask { (key, await usage(for: key)) } }
            var result: [String: SkydiveUsage] = [:]
            for await (key, usage) in group { result[key] = usage }
            return result
        }
    }

    private func usage(for accountKey: String) async -> SkydiveUsage? {
        guard var request = request(for: accountKey) else { return nil }
        request.timeoutInterval = 15
        guard let (data, response) = try? await fetch(request),
            (response as? HTTPURLResponse)?.statusCode == 200
        else { return nil }
        return SkydiveUsage.parse(data, now: Date())
    }

    private func request(for accountKey: String) -> URLRequest? {
        struct AuthFile: Decodable {
            struct Tokens: Decodable {
                let access_token: String
                let account_id: String
            }
            let tokens: Tokens?
        }
        // Snapshot names are unpadded base64url. API key accounts have no tokens.
        let name = Data(accountKey.utf8).base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
        guard let data = try? Data(contentsOf: accountsDirectory.appendingPathComponent("\(name).auth.json")),
            let tokens = try? JSONDecoder().decode(AuthFile.self, from: data).tokens
        else { return nil }
        var request = URLRequest(url: url)
        request.setValue("Bearer \(tokens.access_token)", forHTTPHeaderField: "Authorization")
        request.setValue(tokens.account_id, forHTTPHeaderField: "ChatGPT-Account-Id")
        request.setValue("codex-auth-bar", forHTTPHeaderField: "User-Agent")
        return request
    }
}
