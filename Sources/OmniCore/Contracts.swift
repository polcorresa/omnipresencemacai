// Shared contracts for OmniPresence. See SPEC.md.
// Owned by the integrator: parallel tasks code against these and must NOT change them.
// If a task truly needs a change, it reports it instead of editing this file.

import Foundation

// MARK: - Output

public enum OutputMode: String, Codable, Sendable, CaseIterable {
    case clipboard
    case dialog
    /// Paste the answer over the text that was selected (selected-text requests only).
    case replace

    /// The mode used by the per-request override (⌘Enter).
    public var other: OutputMode { self == .clipboard ? .dialog : .clipboard }

    /// Plain-text answers (no Markdown) for every mode except the dialog.
    public var wantsPlainText: Bool { self != .dialog }
}

// MARK: - Config (persisted at ~/.config/omnipresence/config.json)

public struct AppConfig: Codable, Equatable, Sendable {
    public var provider: String
    /// Model per provider id ("" or missing = the CLI's own default).
    public var models: [String: String]
    /// Model of the active provider.
    public var model: String {
        get { models[provider] ?? "" }
        set { models[provider] = newValue }
    }
    public var defaultOutput: OutputMode
    public var completionSound: Bool
    public var timeoutSeconds: Int
    public var systemPrompt: String
    public var launchAtLogin: Bool
    /// ⌥⇧Space sends the screenshot straight away (with `capturePrompt`) instead of opening the bar.
    public var captureAutoSubmit: Bool
    /// The question sent with a screenshot when `captureAutoSubmit` is on.
    public var capturePrompt: String
    /// Instruction sent with the selected text (⌥⇧T).
    public var selectionPrompt: String
    /// Where the answer to a selected-text request goes (default: replace the selection).
    public var selectionOutput: OutputMode
    /// Template for the "custom" provider, e.g. `mycli --model {model} --image {image} {prompt}`.
    /// Placeholders: {prompt} {image} {model} {system}. Without {prompt}, the prompt goes to stdin.
    public var customCommand: String

    public init(
        provider: String = "claude",
        model: String = "sonnet",
        defaultOutput: OutputMode = .clipboard,
        completionSound: Bool = true,
        timeoutSeconds: Int = 180,
        systemPrompt: String = AppConfig.defaultSystemPrompt,
        launchAtLogin: Bool = true,
        captureAutoSubmit: Bool = true,
        capturePrompt: String = AppConfig.defaultCapturePrompt,
        selectionPrompt: String = AppConfig.defaultSelectionPrompt,
        selectionOutput: OutputMode = .replace,
        customCommand: String = "",
        models: [String: String]? = nil
    ) {
        self.provider = provider
        self.models = models ?? [provider: model]
        self.selectionPrompt = selectionPrompt
        self.selectionOutput = selectionOutput
        self.customCommand = customCommand
        self.defaultOutput = defaultOutput
        self.completionSound = completionSound
        self.timeoutSeconds = timeoutSeconds
        self.systemPrompt = systemPrompt
        self.launchAtLogin = launchAtLogin
        self.captureAutoSubmit = captureAutoSubmit
        self.capturePrompt = capturePrompt
    }

    public static let `default` = AppConfig()

    public static let defaultSystemPrompt = """
    You are a desktop assistant. Reply with only the answer: no preamble, no closing remarks. \
    Match the user's language. You may read files on this Mac to answer; you cannot modify anything.
    """

    public static let defaultCapturePrompt = """
    Look at this screenshot and give the most useful answer: if it asks or shows a question, answer it; \
    if it shows an error, explain the cause and the fix; if it's text in another language, translate it; \
    otherwise summarize it briefly.
    """

    public static let defaultSelectionPrompt = """
    Process the selected text below. If it contains an instruction for you (for example \
    "translate to English: …" or "make this more formal: …"), follow it. If it is a question, answer it. \
    Otherwise, fix its grammar and spelling, keeping its language, tone and formatting. \
    Return only the resulting text, ready to replace the selection.
    """

    /// Appended to the system prompt when the answer goes to the clipboard.
    public static let clipboardSuffix = "Output plain text, no Markdown."
}

/// Loads, saves and watches the JSON config. Implemented by `JSONConfigStore`.
public protocol ConfigStoring: AnyObject {
    var config: AppConfig { get }
    func update(_ change: (inout AppConfig) -> Void) throws
    /// Called on the main queue whenever the config changes (in-app or edited on disk).
    func observe(_ handler: @escaping (AppConfig) -> Void)
}

// MARK: - Requests and providers

public struct AIRequest: Sendable, Equatable {
    public var prompt: String
    /// Temp PNG to attach (from a capture), or nil for text-only.
    public var imageURL: URL?
    public var outputMode: OutputMode

    public init(prompt: String, imageURL: URL? = nil, outputMode: OutputMode) {
        self.prompt = prompt
        self.imageURL = imageURL
        self.outputMode = outputMode
    }
}

public enum ProviderError: Error, Equatable, Sendable {
    case cliNotFound(String)
    case notLoggedIn
    case timeout(seconds: Int)
    case cancelled
    case nonZeroExit(code: Int32, stderr: String)
    case launchFailed(String)
    /// The CLI finished but produced no usable answer; the message is shown as is.
    case failed(String)

    /// Short, human-readable message for the error panel.
    public var userMessage: String {
        switch self {
        case .cliNotFound(let name): return "\(name): command not found on PATH"
        case .notLoggedIn: return "Not logged in. Run the CLI in a terminal to log in."
        case .timeout(let s): return "Timed out after \(s) s"
        case .cancelled: return "Cancelled"
        case .nonZeroExit(let code, let stderr):
            let detail = stderr.trimmingCharacters(in: .whitespacesAndNewlines)
            return detail.isEmpty ? "Exited with code \(code)" : "Exited with code \(code): \(detail.prefix(300))"
        case .launchFailed(let why): return "Could not start: \(why)"
        case .failed(let why): return why
        }
    }
}

/// One adapter per AI CLI. Cancellation is via Swift Task cancellation:
/// when the calling Task is cancelled, the adapter must kill its process and throw `.cancelled`.
public protocol AIProvider: Sendable {
    /// Executable name looked up on PATH, e.g. "claude".
    var id: String { get }
    var displayName: String { get }
    func run(_ request: AIRequest, config: AppConfig, environment: ShellEnvironment) async throws -> String
}

/// The user's real login-shell environment (GUI apps don't inherit PATH).
public struct ShellEnvironment: Sendable, Equatable {
    public var path: [String]
    public var variables: [String: String]

    public init(path: [String], variables: [String: String]) {
        self.path = path
        self.variables = variables
    }

    /// First executable named `name` on `path`, or nil.
    public func executableURL(named name: String) -> URL? {
        for dir in path {
            let url = URL(fileURLWithPath: dir).appendingPathComponent(name)
            if FileManager.default.isExecutableFile(atPath: url.path) { return url }
        }
        return nil
    }
}

// MARK: - Logging (~/Library/Logs/OmniPresence/YYYY-MM-DD.jsonl)

public struct LogEntry: Codable, Equatable, Sendable {
    public var timestamp: Date
    public var provider: String
    public var model: String
    public var prompt: String
    public var hadImage: Bool
    public var outputMode: OutputMode
    public var durationSeconds: Double
    public var exitCode: Int32?
    public var output: String?
    public var error: String?

    public init(timestamp: Date, provider: String, model: String, prompt: String, hadImage: Bool,
                outputMode: OutputMode, durationSeconds: Double, exitCode: Int32?, output: String?, error: String?) {
        self.timestamp = timestamp
        self.provider = provider
        self.model = model
        self.prompt = prompt
        self.hadImage = hadImage
        self.outputMode = outputMode
        self.durationSeconds = durationSeconds
        self.exitCode = exitCode
        self.output = output
        self.error = error
    }
}

public protocol RequestLogging: Sendable {
    func log(_ entry: LogEntry)
    /// Directory containing the .jsonl files (for "Open logs").
    var logsDirectory: URL { get }
}
