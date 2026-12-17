import Foundation

/// Google Antigravity CLI adapter (`agy --print`).
///
/// Read-only like the Claude and Codex adapters, enforced through a per-run `--settings`
/// override (never written to the user's settings.json):
/// - `deny write_file(*)`: no file edits anywhere.
/// - `deny read_file(...)` on ~/.ssh, ~/.aws, ~/.gnupg and ~/Library/Keychains.
/// - No `command(...)` allow rules and `toolPermission: request-review`: every shell command
///   needs approval, which print mode can't get, so it is soft-denied. (Verified with agy 1.5:
///   `command(...)` allow rules did not take effect under `--sandbox`, so shell is off entirely.)
/// - `--sandbox` adds OS containment for anything that still runs a command.
///
/// Other details (verified against agy 1.5.32):
/// - The prompt is passed as `--print=<prompt>`: agy has no stdin prompt in text mode, and the
///   `=` form stops a prompt starting with "-" from being read as an option. No shell involved.
/// - agy has no system-prompt or image flag: the system prompt is prepended to the prompt and a
///   screenshot's path is appended; agy opens the image itself with its file tools.
/// - `--output-format json` gives `{"status", "response", "denied_actions", ...}`, so the
///   answer is parsed out of stdout without progress noise.
public struct AgyProvider: AIProvider {
    public let id = "agy"
    public let displayName = "Antigravity"

    public var homeDirectory: URL
    public var killGrace: TimeInterval

    public init(homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser, killGrace: TimeInterval = 2) {
        self.homeDirectory = homeDirectory
        self.killGrace = killGrace
    }

    // MARK: - Pure helpers (unit-tested)

    /// Session-only settings that make the run read-only.
    public static func settingsJSON(homeDirectory: URL) -> String {
        let home = homeDirectory.standardizedFileURL.path
        let denied = [".ssh", ".aws", ".gnupg", "Library/Keychains"].map { "read_file(\(home)/\($0))" }
        let settings: [String: Any] = [
            "toolPermission": "request-review",
            "agentMode": "",
            "permissions": [
                "allow": ["read_file(*)"],
                "deny": ["write_file(*)"] + denied,
            ],
        ]
        let data = try! JSONSerialization.data(withJSONObject: settings, options: [.sortedKeys, .withoutEscapingSlashes])
        return String(decoding: data, as: UTF8.self)
    }

    /// Full argv (without the executable).
    public static func arguments(for request: AIRequest, config: AppConfig, homeDirectory: URL) -> [String] {
        var args = ["--print=" + prompt(for: request, config: config)]
        args += ["--output-format", "json"]
        args += ["--sandbox"]
        args += ["--disable-slash-commands"]
        args += ["--settings", settingsJSON(homeDirectory: homeDirectory)]
        if !config.model.isEmpty { args += ["--model=" + config.model] }
        return args
    }

    /// agy gives up with an empty answer when a tool is soft-denied, so tell it the limits up front.
    public static let noShellNote = "You cannot run shell or terminal commands here, and you cannot create or edit files: never try. Use only your file-reading and search tools. If those aren't enough, answer from what you already know."

    /// System prompt + (no-shell note) + (plain-text note) + the user's prompt + (screenshot path).
    public static func prompt(for request: AIRequest, config: AppConfig) -> String {
        var system = config.systemPrompt + "\n" + noShellNote
        if request.outputMode.wantsPlainText { system += "\n" + AppConfig.clipboardSuffix }
        var s = "<instructions>\n\(system)\n</instructions>\n\n\(request.prompt)"
        if let image = request.imageURL {
            s += "\n\n[Attached screenshot: \(image.standardizedFileURL.path)] Open this image file to see it."
        }
        return s
    }

    /// Extracts the answer from `--output-format json` stdout.
    public static func parseAnswer(stdout: String, stderr: String) throws -> String {
        guard let start = stdout.firstIndex(of: "{"),
              let obj = try? JSONSerialization.jsonObject(with: Data(stdout[start...].utf8)) as? [String: Any]
        else {
            let text = stdout.trimmingCharacters(in: .whitespacesAndNewlines)
            if text.isEmpty { throw ProviderError.failed(stderr.isEmpty ? "agy returned an empty answer" : "agy: " + lastLines(stderr)) }
            return text
        }
        let response = ((obj["response"] as? String) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let status = (obj["status"] as? String) ?? "SUCCESS"
        if status != "SUCCESS" {
            throw ProviderError.failed("agy: " + lastLines(response.isEmpty ? stderr : response))
        }
        if response.isEmpty {
            if let denied = obj["denied_actions"] as? [[String: Any]], !denied.isEmpty {
                let actions = Set(denied.compactMap { $0["action"] as? String }).sorted().joined(separator: ", ")
                throw ProviderError.failed(
                    "agy gave no answer: it tried a blocked action (\(actions)). OmniPresence runs agy read-only, with no shell commands.")
            }
            throw ProviderError.failed(stderr.isEmpty ? "agy returned an empty answer" : "agy: " + lastLines(stderr))
        }
        return response
    }

    public static func classifyFailure(exitCode: Int32, stdout: String, stderr: String) -> ProviderError {
        let combined = (stdout + "\n" + stderr).lowercased()
        let authMarkers = ["authentication required", "not logged in", "agy login", "unauthenticated", "401"]
        if authMarkers.contains(where: combined.contains) { return .notLoggedIn }
        let detail = stderr.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? stdout : stderr
        return .nonZeroExit(code: exitCode, stderr: lastLines(detail))
    }

    private static func lastLines(_ s: String) -> String {
        String(s.trimmingCharacters(in: .whitespacesAndNewlines).suffix(600))
    }

    // MARK: - AIProvider

    public func run(_ request: AIRequest, config: AppConfig, environment: ShellEnvironment) async throws -> String {
        guard let executable = environment.executableURL(named: id) else { throw ProviderError.cliNotFound(id) }
        var env = environment.variables
        env["PATH"] = environment.path.joined(separator: ":")

        let output = try await ProviderProcess.run(
            executable: executable,
            arguments: Self.arguments(for: request, config: config, homeDirectory: homeDirectory),
            environment: env, currentDirectory: homeDirectory, stdin: nil, killGrace: killGrace
        )
        guard output.exitCode == 0 else {
            throw Self.classifyFailure(exitCode: output.exitCode, stdout: output.stdoutString, stderr: output.stderrString)
        }
        if output.stdoutString.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
           case .notLoggedIn = Self.classifyFailure(exitCode: 0, stdout: "", stderr: output.stderrString) {
            throw ProviderError.notLoggedIn
        }
        return try Self.parseAnswer(stdout: output.stdoutString, stderr: output.stderrString)
    }
}
