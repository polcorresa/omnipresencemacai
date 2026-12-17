import XCTest
@testable import OmniCore

final class ProvidersClaudeTests: XCTestCase {
    private func value(after flag: String, in args: [String]) -> [String] {
        guard let i = args.firstIndex(of: flag) else { return [] }
        return Array(args[(i + 1)...].prefix { !$0.hasPrefix("--") })
    }

    func testArgumentsDialogMode() {
        var config = AppConfig.default
        config.model = "haiku"
        let req = AIRequest(prompt: "hello", outputMode: .dialog)
        let args = ClaudeProvider.arguments(for: req, config: config)

        XCTAssertEqual(args.first, "-p")
        XCTAssertTrue(args.contains("--model=haiku"))
        XCTAssertTrue(args.contains("--no-session-persistence"))
        XCTAssertTrue(args.contains("--strict-mcp-config"))
        XCTAssertEqual(value(after: "--setting-sources", in: args), [""])
        XCTAssertEqual(value(after: "--tools", in: args), ["Read", "Glob", "Grep", "Bash", "WebSearch"])
        XCTAssertEqual(value(after: "--allowedTools", in: args),
                       ["Read", "Glob", "Grep", "WebSearch", "Bash(mdfind:*)", "Bash(textutil -convert txt -stdout:*)"])
        XCTAssertEqual(value(after: "--disallowedTools", in: args),
                       ["Edit", "Write", "NotebookEdit", "WebFetch", "Read(~/.ssh/**)", "Read(~/.aws/**)",
                        "Read(~/.gnupg/**)", "Read(~/Library/Keychains/**)"])
        XCTAssertEqual(args.last, "--append-system-prompt=" + AppConfig.defaultSystemPrompt)
        XCTAssertFalse(args.contains("hello"), "prompt goes to stdin, never argv")
    }

    func testArgumentsClipboardModeAppendsSuffix() {
        let req = AIRequest(prompt: "x", outputMode: .clipboard)
        let args = ClaudeProvider.arguments(for: req, config: .default)
        XCTAssertEqual(args.last, "--append-system-prompt=" + AppConfig.defaultSystemPrompt + "\n" + AppConfig.clipboardSuffix)
        XCTAssertTrue(args.contains("--model=sonnet"))
    }

    func testSystemPromptIncludesGlobalMemory() {
        let s = ClaudeProvider.systemPrompt(config: .default, outputMode: .dialog, globalMemory: "  Be terse.\n")
        XCTAssertTrue(s.hasPrefix(AppConfig.defaultSystemPrompt))
        XCTAssertTrue(s.hasSuffix("Be terse."))
        XCTAssertEqual(ClaudeProvider.systemPrompt(config: .default, outputMode: .dialog, globalMemory: " \n"),
                       AppConfig.defaultSystemPrompt)
    }

    func testPromptWithAndWithoutImage() {
        XCTAssertEqual(ClaudeProvider.prompt(for: AIRequest(prompt: "what?", outputMode: .dialog)), "what?")
        let img = URL(fileURLWithPath: "/tmp/a/../shot 1.png")
        XCTAssertEqual(ClaudeProvider.prompt(for: AIRequest(prompt: "what?", imageURL: img, outputMode: .dialog)),
                       "what?\n\n[Attached screenshot: /tmp/shot 1.png]")
    }

    func testClassifyFailure() {
        XCTAssertEqual(ClaudeProvider.classifyFailure(
            exitCode: 1, stdout: "Failed to authenticate. API Error: 401 Invalid bearer token", stderr: ""), .notLoggedIn)
        XCTAssertEqual(ClaudeProvider.classifyFailure(
            exitCode: 1, stdout: "", stderr: "Invalid API key · Please run /login"), .notLoggedIn)
        XCTAssertEqual(ClaudeProvider.classifyFailure(exitCode: 2, stdout: "", stderr: " boom \n"),
                       .nonZeroExit(code: 2, stderr: "boom"))
        XCTAssertEqual(ClaudeProvider.classifyFailure(exitCode: 3, stdout: "out msg", stderr: ""),
                       .nonZeroExit(code: 3, stderr: "out msg"))
    }

    func testCLINotFound() async {
        let env = ShellEnvironment(path: ["/nonexistent"], variables: [:])
        do {
            _ = try await ClaudeProvider().run(AIRequest(prompt: "x", outputMode: .dialog), config: .default, environment: env)
            XCTFail("expected error")
        } catch {
            XCTAssertEqual(error as? ProviderError, .cliNotFound("claude"))
        }
    }

    /// Uses a fake `claude` shell script to exercise the real process path.
    func testRunWithFakeCLI() async throws {
        let dir = try makeFakeCLI("""
        #!/bin/sh
        if [ "$1" != "-p" ]; then echo "bad args" >&2; exit 9; fi
        echo "  cwd=$(pwd) stdin=$(/bin/cat)  "
        """)
        let env = ShellEnvironment(path: [dir.path], variables: ["HOME": NSHomeDirectory()])
        let provider = ClaudeProvider(homeDirectory: URL(fileURLWithPath: "/tmp"), globalMemoryURL: nil)
        let out = try await provider.run(AIRequest(prompt: "-h hi", outputMode: .dialog), config: .default, environment: env)
        XCTAssertEqual(out, "cwd=/private/tmp stdin=-h hi")
    }

    func testRunMapsAuthFailure() async throws {
        let dir = try makeFakeCLI("#!/bin/sh\n/bin/cat >/dev/null\necho 'Failed to authenticate. API Error: 401'\nexit 1\n")
        let env = ShellEnvironment(path: [dir.path], variables: [:])
        do {
            _ = try await ClaudeProvider(globalMemoryURL: nil).run(AIRequest(prompt: "x", outputMode: .dialog), config: .default, environment: env)
            XCTFail("expected error")
        } catch {
            XCTAssertEqual(error as? ProviderError, .notLoggedIn)
        }
    }

    func testRunCancellationKillsProcess() async throws {
        let dir = try makeFakeCLI("#!/bin/sh\nexec /bin/sleep 30\n")
        let env = ShellEnvironment(path: [dir.path], variables: [:])
        let provider = ClaudeProvider(globalMemoryURL: nil, killGrace: 0.5)
        let task = Task { try await provider.run(AIRequest(prompt: "x", outputMode: .dialog), config: .default, environment: env) }
        try await Task.sleep(nanoseconds: 300_000_000)
        let start = Date()
        task.cancel()
        do {
            _ = try await task.value
            XCTFail("expected cancel")
        } catch {
            XCTAssertEqual(error as? ProviderError, .cancelled)
        }
        XCTAssertLessThan(Date().timeIntervalSince(start), 3)
    }

    func testProcessRunnerLargeOutputNoDeadlock() async throws {
        let out = try await ProcessRunner.run(
            executableURL: URL(fileURLWithPath: "/bin/sh"),
            arguments: ["-c", "head -c 2000000 /dev/zero | tr '\\0' a; head -c 300000 /dev/zero | tr '\\0' b >&2"])
        XCTAssertEqual(out.exitCode, 0)
        XCTAssertEqual(out.stdout.count, 2_000_000)
        XCTAssertEqual(out.stderr.count, 300_000)
    }

    func testProcessRunnerSIGKILLAfterGrace() async throws {
        let task = Task {
            try await ProcessRunner.run(executableURL: URL(fileURLWithPath: "/bin/sh"),
                                        arguments: ["-c", "trap '' TERM; sleep 30 & wait; sleep 30"], killGrace: 0.5)
        }
        try await Task.sleep(nanoseconds: 300_000_000)
        let start = Date()
        task.cancel()
        do { _ = try await task.value; XCTFail() } catch {
            XCTAssertEqual(error as? ProcessRunnerError, .cancelled)
        }
        XCTAssertLessThan(Date().timeIntervalSince(start), 4)
    }

    func testProcessRunnerLaunchFailure() async {
        do {
            _ = try await ProcessRunner.run(executableURL: URL(fileURLWithPath: "/nonexistent/bin"), arguments: [])
            XCTFail()
        } catch {
            guard case ProcessRunnerError.launchFailed = error else { return XCTFail("\(error)") }
        }
    }

    private func makeFakeCLI(_ script: String) throws -> URL {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("omni-fake-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let file = dir.appendingPathComponent("claude")
        try script.write(to: file, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: file.path)
        addTeardownBlock { try? FileManager.default.removeItem(at: dir) }
        return dir
    }
}
