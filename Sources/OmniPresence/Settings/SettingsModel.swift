import AppKit
import OmniCore
import SwiftUI

/// View model for the settings form. Mirrors `ConfigStoring` and writes every change through it.
///
/// Feedback loops are avoided by:
/// - only writing when a value actually differs from `store.config`;
/// - keeping free-text fields (model, system prompt) as drafts that commit after a debounce
///   or on focus loss, and not overwriting a draft from the store while an edit is pending.
@MainActor
final class SettingsModel: ObservableObject {
    @Published private(set) var config: AppConfig
    @Published private(set) var providers: [String] = []

    @Published var modelDraft: String {
        didSet { if !applyingExternal, modelDraft != oldValue { scheduleCommit(.model) } }
    }
    @Published var systemPromptDraft: String {
        didSet { if !applyingExternal, systemPromptDraft != oldValue { scheduleCommit(.systemPrompt) } }
    }

    @Published private(set) var saveError: String?
    @Published private(set) var launchAtLogin: Bool
    @Published private(set) var loginItemError: String?
    @Published private(set) var loginItemNeedsApproval: Bool

    let configFileURL: URL
    /// Model suggestions for the active provider ("" = the CLI's default model).
    static func modelSuggestions(for provider: String) -> [String] {
        switch provider {
        case "claude": return ["sonnet", "opus", "haiku"]
        case "codex": return ["", "gpt-5-codex", "gpt-5"]
        case "agy": return ["", "gemini-4-neon-high", "gemini-4-carbon-medium", "claude-sonnet-5-5-medium"]
        default: return []
        }
    }
    static let timeoutRange = 10...3600

    private let store: ConfigStoring
    private let loginItems: LoginItemManager
    private let detectedProviders: () -> [String]
    private var applyingExternal = false

    private enum DraftField { case model, systemPrompt }
    private var pendingCommits: [DraftField: Task<Void, Never>] = [:]
    private static let debounce: Duration = .milliseconds(500)

    init(store: ConfigStoring, loginItems: LoginItemManager,
         detectedProviders: @escaping () -> [String], configFileURL: URL) {
        self.store = store
        self.loginItems = loginItems
        self.detectedProviders = detectedProviders
        self.configFileURL = configFileURL
        let config = store.config
        self.config = config
        self.modelDraft = config.model
        self.systemPromptDraft = config.systemPrompt
        self.launchAtLogin = loginItems.isEnabled
        self.loginItemNeedsApproval = loginItems.requiresApproval

        store.observe { [weak self] newConfig in
            // Documented to be called on the main queue.
            MainActor.assumeIsolated { self?.apply(newConfig) }
        }
    }

    // MARK: - Refresh

    /// Called each time the window is shown: re-reads PATH providers and login item state.
    func refresh() {
        refreshProviders()
        refreshLoginItemState()
        apply(store.config)
    }

    private func apply(_ newConfig: AppConfig) {
        applyingExternal = true
        defer { applyingExternal = false }
        if config != newConfig {
            let customChanged = config.customCommand != newConfig.customCommand
            config = newConfig
            // Setting a custom command can make the "custom" provider available.
            if customChanged { refreshProviders() }
        }
        if pendingCommits[.model] == nil, modelDraft != newConfig.model {
            modelDraft = newConfig.model
        }
        if pendingCommits[.systemPrompt] == nil, systemPromptDraft != newConfig.systemPrompt {
            systemPromptDraft = newConfig.systemPrompt
        }
        if !providers.isEmpty, !providers.contains(newConfig.provider) {
            providers.insert(newConfig.provider, at: 0)
        }
    }

    // MARK: - Writes

    private func write(_ change: (inout AppConfig) -> Void) {
        var proposed = store.config
        change(&proposed)
        guard proposed != store.config else { return }
        do {
            try store.update(change)
            saveError = nil
        } catch {
            saveError = "Could not save config.json: \(error.localizedDescription)"
        }
        apply(store.config)
    }

    /// Binding for a simple field that writes through immediately.
    func binding<T: Equatable>(_ keyPath: WritableKeyPath<AppConfig, T>) -> Binding<T> {
        Binding(
            get: { self.config[keyPath: keyPath] },
            set: { value in self.write { $0[keyPath: keyPath] = value } }
        )
    }

    var timeoutBinding: Binding<Int> {
        Binding(
            get: { self.config.timeoutSeconds },
            set: { value in
                let clamped = min(max(value, Self.timeoutRange.lowerBound), Self.timeoutRange.upperBound)
                self.write { $0.timeoutSeconds = clamped }
            }
        )
    }

    // MARK: - Drafts

    private func scheduleCommit(_ field: DraftField) {
        pendingCommits[field]?.cancel()
        pendingCommits[field] = Task { [weak self] in
            try? await Task.sleep(for: Self.debounce)
            guard !Task.isCancelled else { return }
            self?.commit(field)
        }
    }

    private func commit(_ field: DraftField) {
        pendingCommits[field]?.cancel()
        pendingCommits[field] = nil
        switch field {
        case .model:
            let value = modelDraft.trimmingCharacters(in: .whitespacesAndNewlines)
            // Empty = let the CLI pick its default model.
            write { $0.model = value }
        case .systemPrompt:
            write { $0.systemPrompt = systemPromptDraft }
        }
    }

    func commitModel() { if pendingCommits[.model] != nil { commit(.model) } }
    func commitSystemPrompt() { if pendingCommits[.systemPrompt] != nil { commit(.systemPrompt) } }

    /// Commit any pending text edits (e.g. when the window closes).
    func flushPendingEdits() {
        commitModel()
        commitSystemPrompt()
    }

    func chooseModel(_ name: String) {
        pendingCommits[.model]?.cancel()
        pendingCommits[.model] = nil
        write { $0.model = name }
    }

    func resetSystemPrompt() {
        pendingCommits[.systemPrompt]?.cancel()
        pendingCommits[.systemPrompt] = nil
        write { $0.systemPrompt = AppConfig.defaultSystemPrompt }
    }

    // MARK: - Launch at login

    var launchAtLoginBinding: Binding<Bool> {
        Binding(get: { self.launchAtLogin }, set: { self.setLaunchAtLogin($0) })
    }

    func setLaunchAtLogin(_ enabled: Bool) {
        do {
            try loginItems.setEnabled(enabled)
            loginItemError = nil
        } catch {
            loginItemError = "Could not \(enabled ? "enable" : "disable") launch at login: \(error.localizedDescription)"
        }
        refreshLoginItemState()
        // Store what actually happened, so config and system stay in sync.
        let actual = launchAtLogin
        write { $0.launchAtLogin = actual }
    }

    func openLoginItemsSettings() { loginItems.openSystemSettings() }

    private func refreshProviders() {
        var list = detectedProviders()
        if !list.contains(store.config.provider) { list.insert(store.config.provider, at: 0) }
        if providers != list { providers = list }
    }

    private func refreshLoginItemState() {
        launchAtLogin = loginItems.isEnabled
        loginItemNeedsApproval = loginItems.requiresApproval
    }

    // MARK: - Config file

    func openConfigFile() {
        let url = configFileURL
        if FileManager.default.fileExists(atPath: url.path) {
            let config = NSWorkspace.OpenConfiguration()
            config.activates = true
            NSWorkspace.shared.open(url, configuration: config) { _, error in
                if error != nil {
                    DispatchQueue.main.async { NSWorkspace.shared.activateFileViewerSelecting([url]) }
                }
            }
        } else {
            let dir = url.deletingLastPathComponent()
            if FileManager.default.fileExists(atPath: dir.path) {
                NSWorkspace.shared.activateFileViewerSelecting([dir])
            }
            saveError = "config.json does not exist yet at \(url.path)"
        }
    }

    func revealConfigFile() {
        NSWorkspace.shared.activateFileViewerSelecting([configFileURL])
    }
}
