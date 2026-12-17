import XCTest
@testable import OmniCore

/// Fake provider: returns "echo:<prompt>" after `delay`, honouring Task cancellation.
private struct FakeProvider: AIProvider {
    let id = "fake"
    let displayName = "Fake"
    var delay: TimeInterval
    var failure: ProviderError?

    func run(_ request: AIRequest, config: AppConfig, environment: ShellEnvironment) async throws -> String {
        do {
            try await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
        } catch {
            throw ProviderError.cancelled
        }
        if let failure { throw failure }
        return "echo:" + request.prompt
    }
}

private final class MemoryLogger: RequestLogging, @unchecked Sendable {
    private let lock = NSLock()
    private var _entries: [LogEntry] = []
    var entries: [LogEntry] { lock.lock(); defer { lock.unlock() }; return _entries }
    func log(_ entry: LogEntry) { lock.lock(); _entries.append(entry); lock.unlock() }
    var logsDirectory: URL { URL(fileURLWithPath: "/tmp") }
}

@MainActor
final class ProvidersRunnerTests: XCTestCase {
    private let env = ShellEnvironment(path: [], variables: [:])

    private func makeRunner(_ provider: AIProvider, timeout: Int = 60) -> (RequestRunner, MemoryLogger) {
        var config = AppConfig.default
        config.timeoutSeconds = timeout
        let logger = MemoryLogger()
        return (RequestRunner(provider: provider, config: config, environment: env, logger: logger), logger)
    }

    func testSuccessLogsAndCompletes() async {
        let (runner, logger) = makeRunner(FakeProvider(delay: 0.05))
        var states: [Bool] = []
        runner.onRunningChange = { states.append($0) }
        let done = expectation(description: "done")
        let img = URL(fileURLWithPath: "/tmp/x.png")
        runner.submit(AIRequest(prompt: "hi", imageURL: img, outputMode: .clipboard)) { result in
            XCTAssertEqual(result, .success("echo:hi"))
            done.fulfill()
        }
        XCTAssertTrue(runner.isRunning)
        await fulfillment(of: [done], timeout: 2)
        XCTAssertFalse(runner.isRunning)
        XCTAssertEqual(states, [true, false])
        XCTAssertEqual(logger.entries.count, 1)
        let e = logger.entries[0]
        XCTAssertEqual(e.provider, "fake")
        XCTAssertEqual(e.prompt, "hi")
        XCTAssertTrue(e.hadImage)
        XCTAssertEqual(e.exitCode, 0)
        XCTAssertEqual(e.output, "echo:hi")
        XCTAssertNil(e.error)
    }

    func testNewSubmitCancelsPendingWithoutCallingItsCompletion() async throws {
        let (runner, logger) = makeRunner(FakeProvider(delay: 0.5))
        var states: [Bool] = []
        runner.onRunningChange = { states.append($0) }
        runner.submit(AIRequest(prompt: "first", outputMode: .dialog)) { _ in
            XCTFail("cancelled request's completion must not be called")
        }
        try await Task.sleep(nanoseconds: 100_000_000)
        let done = expectation(description: "second")
        runner.submit(AIRequest(prompt: "second", outputMode: .dialog)) { result in
            XCTAssertEqual(result, .success("echo:second"))
            done.fulfill()
        }
        await fulfillment(of: [done], timeout: 3)
        try await Task.sleep(nanoseconds: 100_000_000)
        XCTAssertEqual(states, [true, false], "no flicker while replacing")
        let byPrompt = Dictionary(uniqueKeysWithValues: logger.entries.map { ($0.prompt, $0) })
        XCTAssertEqual(byPrompt["first"]?.error, ProviderError.cancelled.userMessage)
        XCTAssertEqual(byPrompt["second"]?.output, "echo:second")
    }

    func testTimeout() async {
        let (runner, logger) = makeRunner(FakeProvider(delay: 30), timeout: 1)
        let done = expectation(description: "timeout")
        let start = Date()
        runner.submit(AIRequest(prompt: "slow", outputMode: .dialog)) { result in
            XCTAssertEqual(result, .failure(.timeout(seconds: 1)))
            done.fulfill()
        }
        await fulfillment(of: [done], timeout: 4)
        XCTAssertLessThan(Date().timeIntervalSince(start), 3)
        XCTAssertFalse(runner.isRunning)
        XCTAssertEqual(logger.entries.first?.error, ProviderError.timeout(seconds: 1).userMessage)
    }

    func testCancelCurrent() async throws {
        let (runner, logger) = makeRunner(FakeProvider(delay: 30))
        runner.submit(AIRequest(prompt: "x", outputMode: .dialog)) { _ in XCTFail("must not be called") }
        XCTAssertTrue(runner.isRunning)
        runner.cancelCurrent()
        XCTAssertFalse(runner.isRunning)
        try await Task.sleep(nanoseconds: 300_000_000)
        XCTAssertEqual(logger.entries.count, 1)
        XCTAssertEqual(logger.entries.first?.error, ProviderError.cancelled.userMessage)
    }

    func testProviderErrorIsReportedAndLoggedWithExitCode() async {
        let (runner, logger) = makeRunner(FakeProvider(delay: 0, failure: .nonZeroExit(code: 7, stderr: "bad")))
        let done = expectation(description: "err")
        runner.submit(AIRequest(prompt: "x", outputMode: .dialog)) { result in
            XCTAssertEqual(result, .failure(.nonZeroExit(code: 7, stderr: "bad")))
            done.fulfill()
        }
        await fulfillment(of: [done], timeout: 2)
        XCTAssertEqual(logger.entries.first?.exitCode, 7)
    }
}
