import Foundation

/// Where Codex keeps its data, following the same rules as codex-auth.
public enum CodexHome {
    public static func url(_ environment: [String: String] = ProcessInfo.processInfo.environment) -> URL {
        environment["CODEX_HOME"].flatMap { $0.isEmpty ? nil : URL(fileURLWithPath: $0) }
            ?? URL(fileURLWithPath: environment["HOME"] ?? NSHomeDirectory()).appendingPathComponent(".codex")
    }
}

/// Apps opened from Finder get a minimal PATH, so the user's npm or nvm
/// installation of codex-auth is only visible through their login shell.
public enum ToolEnvironment {
    /// Overrides the login shell lookup. Used for isolated testing.
    static let pathOverride = "CODEX_AUTH_BAR_PATH"

    public static func resolve(
        base: [String: String] = ProcessInfo.processInfo.environment, bundledCodex: String?
    ) async -> [String: String] {
        var environment = base
        var path = base[pathOverride] ?? ""
        if path.isEmpty {
            path = await loginShellPath(base) ?? base["PATH"] ?? "/usr/bin:/bin"
            path += ":/opt/homebrew/bin:/usr/local/bin"
        }
        // Last, so an installed codex always wins over ChatGPT's own copy.
        if let bundledCodex { path += ":" + bundledCodex }
        environment["PATH"] = path
        return environment
    }

    public static func find(_ name: String, in environment: [String: String]) -> String? {
        (environment["PATH"] ?? "").split(separator: ":")
            .map { "\($0)/\(name)" }
            .first { FileManager.default.isExecutableFile(atPath: $0) }
    }

    private static func loginShellPath(_ base: [String: String]) async -> String? {
        let shell = base["SHELL"] ?? "/bin/zsh"
        let result = try? await CommandRunner.run(
            shell, ["-ilc", "echo __PATH_BEGIN__; /usr/bin/printenv PATH; echo __PATH_END__"],
            environment: base, timeout: 10)
        return result.flatMap { parseShellPath(String(decoding: $0.stdout, as: UTF8.self)) }
    }

    /// Shell startup files may print their own text around the markers.
    static func parseShellPath(_ output: String) -> String? {
        guard let start = output.range(of: "__PATH_BEGIN__\n"),
            let end = output.range(of: "\n__PATH_END__", range: start.upperBound..<output.endIndex)
        else { return nil }
        let path = String(output[start.upperBound..<end.lowerBound])
        return path.isEmpty ? nil : path
    }
}
