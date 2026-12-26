import Foundation

/// ChatGPT can show a window several seconds before it has an authenticated account.
public enum ChatGPTSignIn {
    public static func confirmed(logs: URL, pid: Int32, since launch: Date, now: Date = Date()) -> Bool {
        let day = DateFormatter()
        day.locale = Locale(identifier: "en_US_POSIX")
        day.dateFormat = "yyyy/MM/dd"
        // Cover midnight and desktop builds using local vs UTC log directories.
        var folders = Set<String>()
        for zone in [TimeZone.current, TimeZone.gmt] {
            day.timeZone = zone
            folders.insert(day.string(from: launch))
            folders.insert(day.string(from: now))
        }
        let timestamp = ISO8601DateFormatter()
        timestamp.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        let marker = "[chatgpt-account-lookup] completed "
        for folder in folders {
            let directory = logs.appendingPathComponent(folder)
            let files = try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
            for file in files ?? [] where file.lastPathComponent.hasPrefix("codex-desktop-")
                && file.lastPathComponent.contains("-\(pid)-t0-") && file.pathExtension == "log" {
                guard let data = try? Data(contentsOf: file, options: .mappedIfSafe) else { continue }
                for line in String(decoding: data.prefix(2_097_152), as: UTF8.self).split(separator: "\n")
                    where line.contains(marker) {
                    let fields = line.split(separator: " ")
                    if let first = fields.first, let date = timestamp.date(from: String(first)),
                       date >= launch, date <= now, fields.contains("authenticatedAccountPresent=true"),
                       fields.contains("authMethod=chatgpt"), fields.contains("result=succeeded") {
                        return true
                    }
                }
            }
        }
        return false
    }
}
