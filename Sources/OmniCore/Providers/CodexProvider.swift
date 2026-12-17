import Foundation

/// OpenAI Codex CLI adapter (`codex exec`).
///
/// Read-only like the Claude adapter: `--sandbox read-only` lets Codex read files and run
/// read-only commands, but it cannot write anywhere and has no network inside the sandbox.
/// - The prompt goes to **stdin** (positional `-`), so it never passes through a shell.
/// - Codex has no "append system prompt" flag, so the system prompt is prepended to the prompt.
/// - The final answer is taken from `--output-last-message <file>`, because stdout also carries
///   progress output.
/// - Screenshots are attached with `--image=<path>` (the `=` form so the variadic option can't
///   swallow the following arguments).
///
/// NOTE: written against the documented `codex exec` interface; not verified live on this
/// machine (codex was not installed when this was written).
public struct CodexProvider: AIProvider {
    public let id = "codex"
    public let displayName = "Codex"

    public var homeDirectory: URL
    public var killGrace: TimeInterval

    public init(homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser, killGrace: TimeInterval = 2) {
        self.homeDirectory = homeDirectory
        self.killGrace = killGrace
    }

    // MARK: - Pure helpers (unit-tested)

    public static func arguments(for request: AIRequest, config: AppConfig, homeDirectory: URL, lastMessageFile: URL) -> [String] {
        var args = ["exec"]
        args += ["--sandbox", "read-only"]
        args += ["--skip-git-repo-check"]
        args += ["--color", "never"]
        args += ["--cd", homeDirectory.path]
        args += ["--output-last-message", lastMessageFile.path]
        if !config.model.isEmpty { args += ["--model", config.model] }
        if let image = request.imageURL { args += ["--image=" + image.standardizedFileURL.path] }
        args += ["-"] // read the prompt from stdin
        return args
    }

    /// System prompt + (plain-text note) + the user's prompt, sent on stdin.
    public static func prompt(for request: AIRequest, config: AppConfig) -> String {
        var system = config.systemPrompt
        if request.outputMode.wantsPlainText { system += "\n" + AppConfig.clipboardSuffix }
        var s = "<instructions>\n\(system)\n</instructions>\n\n\(request.prompt)"
        if request.imageURL != nil { s += "\n\n(A screenshot is attached.)" }
        return s
    }

    public static func classifyFailure(exitCode: Int32, stdout: String, stderr: String) -> ProviderError {
        let combined = (stdout + "\n" + stderr).lowercased()
        let authMarkers = ["not logged in", "codex login", "unauthorized", "401", "invalid api key", "authentication"]
        if authMarkers.contains(where: combined.contains) { return .notLoggedIn }
        let detail = stderr.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? stdout : stderr
        return .nonZeroExit(code: exitCode, stderr: String(detail.trimmingCharacters(in: .whitespacesAndNewlines).suffix(600)))
    }

    // MARK: - AIProvider

    public func run(_ request: AIRequest, config: AppConfig, environment: ShellEnvironment) async throws -> String {
        guard let executable = environment.executableURL(named: id) else { throw ProviderError.cliNotFound(id) }
        var env = environment.variables
        env["PATH"] = environment.path.joined(separator: ":")

        let lastMessage = FileManager.default.temporaryDirectory
            .appendingPathComponent("omnipresence-codex-\(UUID().uuidString).txt")
        defer { try? FileManager.default.removeItem(at: lastMessage) }

        let output = try await ProviderProcess.run(
            executable: executable,
            arguments: Self.arguments(for: request, config: config, homeDirectory: homeDirectory, lastMessageFile: lastMessage),
            environment: env, currentDirectory: homeDirectory,
            stdin: Self.prompt(for: request, config: config), killGrace: killGrace
        )
        guard output.exitCode == 0 else {
            throw Self.classifyFailure(exitCode: output.exitCode, stdout: output.stdoutString, stderr: output.stderrString)
        }
        let answer = (try? String(contentsOf: lastMessage, encoding: .utf8)) ?? output.stdoutString
        return answer.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

/// Shared process plumbing for adapters: maps ProcessRunner errors to ProviderError.
enum ProviderProcess {
    static func run(executable: URL, arguments: [String], environment: [String: String],
                    currentDirectory: URL, stdin: String?, killGrace: TimeInterval) async throws -> ProcessOutput {
        let output: ProcessOutput
        do {
            output = try await ProcessRunner.run(
                executableURL: executable, arguments: arguments, environment: environment,
                currentDirectoryURL: currentDirectory, stdin: stdin.map { Data($0.utf8) }, killGrace: killGrace
            )
        } catch ProcessRunnerError.cancelled {
            throw ProviderError.cancelled
        } catch ProcessRunnerError.launchFailed(let why) {
            throw ProviderError.launchFailed(why)
        }
        if Task.isCancelled { throw ProviderError.cancelled }
        return output
    }
}
