import Foundation

/// "custom" provider: any CLI, described by `AppConfig.customCommand`, e.g.
///
///     llm -m {model} --system {system} {prompt}
///     mycli --image {image} -
///
/// Rules:
/// - The template is split into arguments like a shell would (spaces, '…', "…", backslash), but
///   it is **never run through a shell**: no pipes, globbing, `$VAR` or command substitution.
/// - Placeholders, substituted inside each argument: `{prompt}` `{image}` `{model}` `{system}`.
/// - Without `{prompt}`, the prompt is written to stdin.
/// - With no screenshot, an argument containing `{image}` is dropped, along with the option
///   right before it if that one starts with "-" (so `--image {image}` disappears cleanly).
///   Without `{image}` in the template, a screenshot path is appended to the prompt instead.
/// - The first argument is the executable, looked up on the login-shell PATH (or an absolute path).
///
/// Unlike the Claude and Codex adapters there is no permission sandbox: the command can do
/// whatever that CLI does.
public struct CustomCommandProvider: AIProvider {
    public let id = "custom"
    public let displayName = "Custom command"

    public var homeDirectory: URL
    public var killGrace: TimeInterval

    public init(homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser, killGrace: TimeInterval = 2) {
        self.homeDirectory = homeDirectory
        self.killGrace = killGrace
    }

    public enum TemplateError: Error, Equatable {
        case empty
        case unterminatedQuote
    }

    // MARK: - Pure helpers (unit-tested)

    /// Shell-like word splitting without any expansion.
    public static func split(_ template: String) throws -> [String] {
        var words: [String] = []
        var current = ""
        var inWord = false
        var quote: Character?
        var escaped = false
        for ch in template {
            if escaped { current.append(ch); escaped = false; inWord = true; continue }
            if let q = quote {
                if ch == q { quote = nil }
                else if ch == "\\" && q == "\"" { escaped = true }
                else { current.append(ch) }
                continue
            }
            switch ch {
            case "\\": escaped = true; inWord = true
            case "'", "\"": quote = ch; inWord = true
            case " ", "\t", "\n":
                if inWord { words.append(current); current = ""; inWord = false }
            default: current.append(ch); inWord = true
            }
        }
        if quote != nil { throw TemplateError.unterminatedQuote }
        if escaped { current.append("\\") }
        if inWord { words.append(current) }
        if words.isEmpty { throw TemplateError.empty }
        return words
    }

    public struct Invocation: Equatable, Sendable {
        public var executable: String
        public var arguments: [String]
        /// Sent on stdin when the template has no {prompt}.
        public var stdin: String?
    }

    public static func invocation(template: String, request: AIRequest, config: AppConfig) throws -> Invocation {
        var words = try split(template)
        let executable = words.removeFirst()

        var system = config.systemPrompt
        if request.outputMode.wantsPlainText { system += "\n" + AppConfig.clipboardSuffix }
        let imagePath = request.imageURL?.standardizedFileURL.path
        let hasPromptSlot = words.contains { $0.contains("{prompt}") }
        let hasImageSlot = words.contains { $0.contains("{image}") }

        var prompt = request.prompt
        if let imagePath, !hasImageSlot { prompt += "\n\n[Attached screenshot: \(imagePath)]" }
        // No {system} slot: keep the instructions by prepending them to the prompt.
        if !words.contains(where: { $0.contains("{system}") }) {
            prompt = "<instructions>\n\(system)\n</instructions>\n\n" + prompt
        }

        var args: [String] = []
        for word in words {
            if word.contains("{image}"), imagePath == nil {
                if let last = args.last, last.hasPrefix("-") { args.removeLast() }
                continue
            }
            args.append(substitute(word, [
                "{model}": config.model, "{system}": system,
                "{image}": imagePath ?? "", "{prompt}": prompt,
            ]))
        }
        return Invocation(executable: executable, arguments: args, stdin: hasPromptSlot ? nil : prompt)
    }

    /// Single-pass placeholder substitution, so a value containing "{model}" etc. is never re-expanded.
    static func substitute(_ word: String, _ values: [String: String]) -> String {
        var out = ""
        var rest = Substring(word)
        while let open = rest.firstIndex(of: "{") {
            out += rest[..<open]
            let tail = rest[open...]
            if let key = values.keys.first(where: { tail.hasPrefix($0) }) {
                out += values[key]!
                rest = tail.dropFirst(key.count)
            } else {
                out += "{"
                rest = tail.dropFirst()
            }
        }
        return out + rest
    }

    /// The executable a template would run, resolved on PATH (used for detection).
    public static func executableURL(template: String, in environment: ShellEnvironment) -> URL? {
        guard let first = try? split(template).first else { return nil }
        if first.hasPrefix("/") || first.hasPrefix("~") {
            let path = (first as NSString).expandingTildeInPath
            return FileManager.default.isExecutableFile(atPath: path) ? URL(fileURLWithPath: path) : nil
        }
        return environment.executableURL(named: first)
    }

    // MARK: - AIProvider

    public func run(_ request: AIRequest, config: AppConfig, environment: ShellEnvironment) async throws -> String {
        let template = config.customCommand.trimmingCharacters(in: .whitespacesAndNewlines)
        let invocation: Invocation
        do {
            invocation = try Self.invocation(template: template, request: request, config: config)
        } catch {
            throw ProviderError.launchFailed(template.isEmpty
                ? "no customCommand set in config.json"
                : "customCommand has an unterminated quote")
        }
        guard let executable = Self.executableURL(template: template, in: environment) else {
            throw ProviderError.cliNotFound(invocation.executable)
        }
        var env = environment.variables
        env["PATH"] = environment.path.joined(separator: ":")

        let output = try await ProviderProcess.run(
            executable: executable, arguments: invocation.arguments, environment: env,
            currentDirectory: homeDirectory, stdin: invocation.stdin, killGrace: killGrace
        )
        guard output.exitCode == 0 else {
            let detail = output.stderrString.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                ? output.stdoutString : output.stderrString
            throw ProviderError.nonZeroExit(code: output.exitCode,
                                            stderr: String(detail.trimmingCharacters(in: .whitespacesAndNewlines).suffix(600)))
        }
        return output.stdoutString.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
