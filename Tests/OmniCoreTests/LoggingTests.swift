import XCTest
@testable import OmniCore

private final class TestClock: @unchecked Sendable {
    private let lock = NSLock()
    private var value: Date
    init(_ d: Date) { value = d }
    var now: Date { get { lock.lock(); defer { lock.unlock() }; return value }
                    set { lock.lock(); value = newValue; lock.unlock() } }
}

final class LoggingTests: XCTestCase {
    private var dir: URL!
    private var calendar: Calendar = {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(identifier: "UTC")!
        return c
    }()

    override func setUpWithError() throws {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("omni-logs-\(UUID().uuidString)")
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: dir)
    }

    private func date(_ s: String) -> Date {
        let f = ISO8601DateFormatter()
        return f.date(from: s)!
    }

    private func entry(_ prompt: String, at d: Date) -> LogEntry {
        LogEntry(timestamp: d, provider: "claude", model: "sonnet", prompt: prompt, hadImage: true,
                 outputMode: .clipboard, durationSeconds: 1.5, exitCode: 0, output: "ok\nline2", error: nil)
    }

    private func lines(_ name: String) throws -> [String] {
        let text = try String(contentsOf: dir.appendingPathComponent(name), encoding: .utf8)
        return text.split(separator: "\n", omittingEmptySubsequences: true).map(String.init)
    }

    func testAppendsOneJSONObjectPerLine() throws {
        let clock = TestClock(date("2026-12-17T10:00:00Z"))
        let logger = JSONLLogger(directory: dir, calendar: calendar, now: { clock.now })
        logger.log(entry("first", at: clock.now))
        logger.log(entry("second", at: clock.now))
        logger.flush()

        let ls = try lines("2026-12-17.jsonl")
        XCTAssertEqual(ls.count, 2)
        XCTAssertTrue(ls[0].contains("\"timestamp\":\"2026-12-17T10:00:00Z\""), ls[0])
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let decoded = try ls.map { try decoder.decode(LogEntry.self, from: Data($0.utf8)) }
        XCTAssertEqual(decoded.map(\.prompt), ["first", "second"])
        XCTAssertEqual(decoded[0], entry("first", at: clock.now))
    }

    func testFilePerDay() throws {
        let clock = TestClock(date("2026-12-17T23:59:00Z"))
        let logger = JSONLLogger(directory: dir, calendar: calendar, now: { clock.now })
        logger.log(entry("a", at: clock.now))
        logger.flush()
        clock.now = date("2026-12-18T00:01:00Z")
        logger.log(entry("b", at: clock.now))
        logger.flush()

        XCTAssertEqual(try lines("2026-12-17.jsonl").count, 1)
        XCTAssertEqual(try lines("2026-12-18.jsonl").count, 1)
    }

    func testRotationOnInitDeletesOlderThan14Days() throws {
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let names = ["2026-12-01.jsonl", "2026-12-02.jsonl", "2026-12-03.jsonl", "2026-12-16.jsonl",
                     "notes.txt", "garbage.jsonl"]
        for n in names { try Data("x\n".utf8).write(to: dir.appendingPathComponent(n)) }

        let clock = TestClock(date("2026-12-17T12:00:00Z"))
        let logger = JSONLLogger(directory: dir, calendar: calendar, now: { clock.now })
        logger.flush()

        let remaining = Set(try FileManager.default.contentsOfDirectory(atPath: dir.path))
        XCTAssertEqual(remaining, ["2026-12-03.jsonl", "2026-12-16.jsonl", "notes.txt", "garbage.jsonl"])
    }

    func testRotationRunsAgainWhenDayChanges() throws {
        let clock = TestClock(date("2026-12-17T12:00:00Z"))
        let logger = JSONLLogger(directory: dir, calendar: calendar, now: { clock.now })
        logger.log(entry("old", at: clock.now))
        logger.flush()
        XCTAssertTrue(FileManager.default.fileExists(atPath: dir.appendingPathComponent("2026-12-17.jsonl").path))

        clock.now = date("2027-01-01T08:00:00Z") // 15 days later
        logger.log(entry("new", at: clock.now))
        logger.flush()

        let remaining = Set(try FileManager.default.contentsOfDirectory(atPath: dir.path))
        XCTAssertEqual(remaining, ["2027-01-01.jsonl"])
    }

    func testConcurrentLoggingIsSafe() throws {
        let clock = TestClock(date("2026-12-17T10:00:00Z"))
        let logger = JSONLLogger(directory: dir, calendar: calendar, now: { clock.now })
        DispatchQueue.concurrentPerform(iterations: 200) { i in
            logger.log(entry("p\(i)", at: clock.now))
        }
        logger.flush()
        XCTAssertEqual(try lines("2026-12-17.jsonl").count, 200)
    }
}
