import Foundation

/// Claude Code adapter (`claude -p`). See SPEC.md §2 "Claude Code invocation".
///
/// Differences from the literal SPEC command line (all verified against claude 2.1.x):
/// - The prompt is written to **stdin** (`claude -p` with no positional prompt reads stdin),
///   so it never goes through a shell, can't be parsed as an option, and has no ARG_MAX limit.
/// - `--setting-sources ""` is added: permission `allow` rules (and `defaultMode`) from
///   ~/.claude/settings.json and project/local settings are merged with `--allowedTools` and
///   *can* widen the Bash allowlist. Excluding all setting sources prevents that.
/// - Because `--setting-sources ""` also stops Claude Code from loading ~/.claude/CLAUDE.md,
///   its contents are read by the provider and appended to the system prompt instead
///   (SPEC: "Your global CLAUDE.md is still loaded"). `@imports` inside it are not expanded.
public struct ClaudeProvider: AIProvider {
    public let id = "claude"
    public let displayName = "Claude Code"

    /// Working directory for the CLI (SPEC: `cd ~`).
    public var homeDirectory: URL
    /// Global memory file inlined into the system prompt; nil disables it.
    public var globalMemoryURL: URL?
    /// Seconds between SIGTERM and SIGKILL on cancellation.
    public var killGrace: TimeInterval

    public init(
        homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser,
        globalMemoryURL: URL? = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".claude/CLAUDE.md"),
        killGrace: TimeInterval = 2
    ) {
        self.homeDirectory = homeDirectory
        self.globalMemoryURL = globalMemoryURL
        self.killGrace = killGrace
    }

    // MARK: - Pure helpers (unit-tested)

    public static let tools = ["Read", "Glob", "Grep", "Bash", "WebSearch"]
    public static let allowedTools = [
        "Read", "Glob", "Grep", "WebSearch",
        "Bash(mdfind:*)", "Bash(textutil -convert txt -stdout:*)",
    ]
    /// `~/` in permission rules is resolved by Claude Code to the home directory (verified:
    /// a Read under ~/Library/Keychains is denied), so no expansion is needed. Note that an
    /// absolute path would have to be written `//Users/...`; a single `/` is settings-relative.
    public static let disallowedTools = [
        "Edit", "Write", "NotebookEdit", "WebFetch",
        "Read(~/.ssh/**)", "Read(~/.aws/**)", "Read(~/.gnupg/**)", "Read(~/Library/Keychains/**)",
    ]

    /// Full argv (without the executable). The prompt is NOT included: it goes to stdin.
    public static func arguments(for request: AIRequest, config: AppConfig, globalMemory: String? = nil) -> [String] {
        var args = ["-p"]
        if !config.model.isEmpty { args += ["--model=" + config.model] }
        args += ["--no-session-persistence", "--strict-mcp-config"]
        args += ["--setting-sources", ""]
        args += ["--tools"] + tools
        args += ["--allowedTools"] + allowedTools
        args += ["--disallowedTools"] + disallowedTools
        // `=` form so a system prompt starting with "-" can't be taken for an option.
        args += ["--append-system-prompt=" + systemPrompt(config: config, outputMode: request.outputMode, globalMemory: globalMemory)]
        return args
    }

    public static func systemPrompt(config: AppConfig, outputMode: OutputMode, globalMemory: String? = nil) -> String {
        var s = config.systemPrompt
        if outputMode.wantsPlainText { s += "\n" + AppConfig.clipboardSuffix }
        if let memory = globalMemory?.trimmingCharacters(in: .whitespacesAndNewlines), !memory.isEmpty {
            s += "\n\n# User's global instructions (~/.claude/CLAUDE.md)\n\n" + memory
        }
        return s
    }

    /// The text sent on stdin.
    public static func prompt(for request: AIRequest) -> String {
        guard let image = request.imageURL else { return request.prompt }
        return request.prompt + "\n\n[Attached screenshot: \(image.standardizedFileURL.path)]"
    }

    /// Maps a non-zero exit to a ProviderError. Claude Code prints most errors (including auth
    /// failures such as "Failed to authenticate. API Error: 401 Invalid bearer token" or
    /// "Invalid API key · Please run /login") on **stdout**, so both streams are inspected.
    public static func classifyFailure(exitCode: Int32, stdout: String, stderr: String) -> ProviderError {
        let combined = (stdout + "\n" + stderr).lowercased()
        let authMarkers = [
            "failed to authenticate", "please run /login", "not logged in", "invalid api key",
            "invalid bearer token", "oauth token has expired", "oauth token revoked",
            "authentication_error", "api error: 401",
        ]
        if authMarkers.contains(where: combined.contains) { return .notLoggedIn }
        let detail = stderr.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? stdout : stderr
        return .nonZeroExit(code: exitCode, stderr: detail.trimmingCharacters(in: .whitespacesAndNewlines))
    }

    // MARK: - AIProvider

    public func run(_ request: AIRequest, config: AppConfig, environment: ShellEnvironment) async throws -> String {
        guard let executable = environment.executableURL(named: id) else {
            throw ProviderError.cliNotFound(id)
        }
        let memory = globalMemoryURL.flatMap { try? String(contentsOf: $0, encoding: .utf8) }
        var env = environment.variables
        env["PATH"] = environment.path.joined(separator: ":")

        let output: ProcessOutput
        do {
            output = try await ProcessRunner.run(
                executableURL: executable,
                arguments: Self.arguments(for: request, config: config, globalMemory: memory),
                environment: env,
                currentDirectoryURL: homeDirectory,
                stdin: Data(Self.prompt(for: request).utf8),
                killGrace: killGrace
            )
        } catch ProcessRunnerError.cancelled {
            throw ProviderError.cancelled
        } catch ProcessRunnerError.launchFailed(let why) {
            throw ProviderError.launchFailed(why)
        }
        if Task.isCancelled { throw ProviderError.cancelled }
        guard output.exitCode == 0 else {
            throw Self.classifyFailure(exitCode: output.exitCode, stdout: output.stdoutString, stderr: output.stderrString)
        }
        return output.stdoutString.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
