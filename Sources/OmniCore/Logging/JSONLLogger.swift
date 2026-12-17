import Foundation

/// Appends one JSON object per request to `<dir>/YYYY-MM-DD.jsonl` (local date of the entry's write time).
/// All file work happens on a private serial queue. Files older than `retentionDays` (by the date in the
/// filename) are deleted on init and once per day after that.
public final class JSONLLogger: RequestLogging, @unchecked Sendable {
    public static var defaultDirectory: URL {
        FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Logs/OmniPresence")
    }

    public let logsDirectory: URL
    public let retentionDays: Int

    private let now: @Sendable () -> Date
    private let calendar: Calendar
    private let queue = DispatchQueue(label: "omnipresence.logger", qos: .utility)
    private let encoder: JSONEncoder
    private let dayFormatter: DateFormatter
    // Only touched on `queue`.
    private var lastCleanupDay: String?

    public init(directory: URL = JSONLLogger.defaultDirectory,
                retentionDays: Int = 14,
                calendar: Calendar = .current,
                now: @escaping @Sendable () -> Date = { Date() }) {
        self.logsDirectory = directory
        self.retentionDays = retentionDays
        self.calendar = calendar
        self.now = now

        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        self.encoder = encoder

        let f = DateFormatter()
        f.calendar = Calendar(identifier: .gregorian)
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = calendar.timeZone
        f.dateFormat = "yyyy-MM-dd"
        self.dayFormatter = f

        queue.async { [self] in
            try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            cleanupIfNeeded(today: now())
        }
    }

    public func log(_ entry: LogEntry) {
        queue.async { [self] in
            let date = now()
            cleanupIfNeeded(today: date)
            guard var line = try? encoder.encode(entry) else { return }
            line.append(0x0A)
            append(line, to: fileURL(for: date))
        }
    }

    /// Blocks until all queued writes have finished. Mainly for tests and app termination.
    public func flush() {
        queue.sync {}
    }

    /// The log file for the day containing `date`.
    public func fileURL(for date: Date) -> URL {
        logsDirectory.appendingPathComponent(dayFormatter.string(from: date) + ".jsonl")
    }

    // MARK: - Private (queue only)

    private func append(_ data: Data, to url: URL) {
        let fm = FileManager.default
        if !fm.fileExists(atPath: url.path) {
            try? fm.createDirectory(at: logsDirectory, withIntermediateDirectories: true)
            if fm.createFile(atPath: url.path, contents: data) { return }
        }
        guard let handle = try? FileHandle(forWritingTo: url) else { return }
        defer { try? handle.close() }
        do {
            try handle.seekToEnd()
            try handle.write(contentsOf: data)
        } catch {
            // Logging must never take the app down; drop the line.
        }
    }

    private func cleanupIfNeeded(today: Date) {
        let key = dayFormatter.string(from: today)
        guard key != lastCleanupDay else { return }
        lastCleanupDay = key
        deleteExpired(today: today)
    }

    private func deleteExpired(today: Date) {
        let startOfToday = calendar.startOfDay(for: today)
        guard let cutoff = calendar.date(byAdding: .day, value: -retentionDays, to: startOfToday) else { return }
        let fm = FileManager.default
        guard let names = try? fm.contentsOfDirectory(atPath: logsDirectory.path) else { return }
        for name in names where name.hasSuffix(".jsonl") {
            let stem = String(name.dropLast(".jsonl".count))
            guard let fileDay = dayFormatter.date(from: stem) else { continue }
            if fileDay < cutoff {
                try? fm.removeItem(at: logsDirectory.appendingPathComponent(name))
            }
        }
    }
}
