import Foundation

/// A ChatGPT desktop task whose last turn ended because the quota ran out.
public struct QuotaStop: Equatable, Sendable {
    public let threadID: String
    public let stoppedAt: Date
    public let file: URL

    /// Reads a Codex session log. Returns nil when the task is not currently
    /// stopped by the quota, or was not started by a person in the desktop app.
    public static func read(_ file: URL) -> QuotaStop? {
        // rollout-<timestamp>-<thread id>.jsonl
        let name = file.deletingPathExtension().lastPathComponent
        guard file.pathExtension == "jsonl", name.hasPrefix("rollout-"),
            UUID(uuidString: String(name.suffix(36))) != nil,
            let handle = try? FileHandle(forReadingFrom: file)
        else { return nil }
        defer { try? handle.close() }
        guard let head = try? handle.read(upToCount: 1 << 20),
            let size = try? handle.seekToEnd()
        else { return nil }
        try? handle.seek(toOffset: size > 1 << 19 ? size - 1 << 19 : 0)
        guard let tail = try? handle.readToEnd(), let stoppedAt = stopDate(head: head, tail: tail) else {
            return nil
        }
        return QuotaStop(threadID: String(name.suffix(36)).lowercased(), stoppedAt: stoppedAt, file: file)
    }

    static func stopDate(head: Data, tail: Data) -> Date? {
        struct Meta: Decodable {
            struct Payload: Decodable {
                let originator: String?
                let thread_source: String?
            }
            let payload: Payload
        }
        struct Event: Decodable {
            struct Payload: Decodable {
                struct Failure: Decodable { let codex_error_info: String? }
                let type: String?
                let error: Failure?
            }
            let timestamp: String
            let type: String
            let payload: Payload
        }
        let decoder = JSONDecoder()
        guard let first = head.split(separator: UInt8(ascii: "\n"), maxSplits: 1).first,
            let meta = try? decoder.decode(Meta.self, from: first).payload,
            meta.originator == "Codex Desktop", meta.thread_source ?? "user" == "user"
        else { return nil }

        for line in tail.split(separator: UInt8(ascii: "\n")).reversed() {
            guard let event = try? decoder.decode(Event.self, from: line), event.type == "event_msg" else {
                continue
            }
            switch event.payload.type {
            case "task_started", "turn_aborted": return nil
            case "task_complete":
                guard event.payload.error?.codex_error_info == "usage_limit_exceeded" else { return nil }
                return try? Date(event.timestamp, strategy: .iso8601.year().month().day()
                    .time(includingFractionalSeconds: true))
            default: continue
            }
        }
        return nil
    }
}

public extension Account {
    /// Whether both limits are known, current and not nearly used up.
    func hasRoom(now: Date = Date()) -> Bool { room(now: now) != nil }

    private func room(now: Date) -> Int? {
        guard !usageUpdateFailed,
            let short = limit(minutes: 300, now: now).percentLeft,
            let weekly = limit(minutes: 10080, now: now).percentLeft,
            min(short, weekly) >= 10
        else { return nil }
        return min(short, weekly)
    }

    /// The other account with the most left in its tighter limit.
    static func best(in accounts: [Account], now: Date = Date()) -> Account? {
        accounts.filter { !$0.active && $0.hasRoom(now: now) }
            .max { ($0.room(now: now) ?? 0) < ($1.room(now: now) ?? 0) }
    }
}

/// Reports files that change below a directory.
public final class DirectoryWatcher {
    private var stream: FSEventStreamRef?
    private let onChange: ([URL]) -> Void

    public init?(_ directory: URL, onChange: @escaping ([URL]) -> Void) {
        self.onChange = onChange
        var context = FSEventStreamContext()
        context.info = Unmanaged.passUnretained(self).toOpaque()
        let callback: FSEventStreamCallback = { _, info, _, paths, _, _ in
            let watcher = Unmanaged<DirectoryWatcher>.fromOpaque(info!).takeUnretainedValue()
            let paths = unsafeBitCast(paths, to: NSArray.self) as? [String] ?? []
            watcher.onChange(Set(paths).map { URL(fileURLWithPath: $0) })
        }
        guard let stream = FSEventStreamCreate(
            nil, callback, &context, [directory.path] as CFArray,
            FSEventStreamEventId(kFSEventStreamEventIdSinceNow), 2,
            FSEventStreamCreateFlags(kFSEventStreamCreateFlagFileEvents | kFSEventStreamCreateFlagUseCFTypes))
        else { return nil }
        self.stream = stream
        FSEventStreamSetDispatchQueue(stream, .main)
        FSEventStreamStart(stream)
    }

    deinit {
        guard let stream else { return }
        FSEventStreamStop(stream)
        FSEventStreamInvalidate(stream)
        FSEventStreamRelease(stream)
    }
}
