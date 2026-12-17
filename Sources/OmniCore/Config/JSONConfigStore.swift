import Foundation

/// Loads, saves and live-watches `~/.config/omnipresence/config.json`.
///
/// - Missing file: the directory is created and `AppConfig.default` is written.
/// - Lenient decoding: missing or ill-typed keys fall back to defaults, unknown keys are ignored.
/// - Invalid JSON: the last good config is kept, `lastError` is set, and the file is left untouched.
/// - External edits are picked up (debounced) and reported to `observe` handlers on the main queue,
///   only when the decoded config actually changed. The echo of the store's own writes is ignored.
public final class JSONConfigStore: ConfigStoring, @unchecked Sendable {
    public static var defaultFileURL: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".config/omnipresence/config.json")
    }

    public static let timeoutRange = 10...3600

    public let fileURL: URL
    private let debounceInterval: TimeInterval

    private let lock = NSLock()
    private var _config: AppConfig = .default
    private var _lastError: String?
    private var handlers: [(AppConfig) -> Void] = []

    private let watchQueue = DispatchQueue(label: "omnipresence.config.watch")
    private var fileSource: DispatchSourceFileSystemObject?
    private var dirSource: DispatchSourceFileSystemObject?
    private var pendingReload: DispatchWorkItem?

    public var config: AppConfig {
        lock.lock(); defer { lock.unlock() }
        return _config
    }

    /// Human-readable description of the last load/save problem, or nil if the last load succeeded.
    public var lastError: String? {
        lock.lock(); defer { lock.unlock() }
        return _lastError
    }

    public init(fileURL: URL = JSONConfigStore.defaultFileURL, debounceInterval: TimeInterval = 0.2) {
        self.fileURL = fileURL
        self.debounceInterval = debounceInterval

        let fm = FileManager.default
        let dir = fileURL.deletingLastPathComponent()
        do {
            try fm.createDirectory(at: dir, withIntermediateDirectories: true)
            if !fm.fileExists(atPath: fileURL.path) {
                try Self.encode(.default).write(to: fileURL, options: .atomic)
            }
        } catch {
            _lastError = "Could not create config file: \(error.localizedDescription)"
        }

        lock.lock()
        _ = loadLocked()
        lock.unlock()

        watchQueue.sync {
            startDirectoryWatcher()
            restartFileWatcher()
        }
    }

    deinit {
        pendingReload?.cancel()
        fileSource?.cancel()
        dirSource?.cancel()
    }

    // MARK: - ConfigStoring

    public func update(_ change: (inout AppConfig) -> Void) throws {
        lock.lock()
        let old = _config
        var new = old
        change(&new)
        new = Self.clamped(new)
        do {
            try FileManager.default.createDirectory(
                at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Self.encode(new).write(to: fileURL, options: .atomic)
        } catch {
            _lastError = "Could not save config: \(error.localizedDescription)"
            lock.unlock()
            throw error
        }
        _config = new
        _lastError = nil
        lock.unlock()

        if new != old { notify(new) }
    }

    public func observe(_ handler: @escaping (AppConfig) -> Void) {
        lock.lock()
        handlers.append(handler)
        lock.unlock()
    }

    /// Re-reads the file now. Returns true if the config changed (handlers are notified).
    @discardableResult
    public func reload() -> Bool {
        lock.lock()
        let changed = loadLocked()
        let current = _config
        lock.unlock()
        if changed { notify(current) }
        return changed
    }

    // MARK: - Loading

    /// Reads and decodes the file into `_config`. Caller holds `lock`. Returns true if `_config` changed.
    private func loadLocked() -> Bool {
        let data: Data
        do {
            data = try Data(contentsOf: fileURL)
        } catch {
            _lastError = "Could not read config: \(error.localizedDescription)"
            return false
        }
        do {
            let decoded = try Self.decode(data)
            _lastError = nil
            if decoded != _config {
                _config = decoded
                return true
            }
            return false
        } catch {
            _lastError = "Invalid config.json: \(Self.describe(error))"
            return false
        }
    }

    static func decode(_ data: Data) throws -> AppConfig {
        clamped(try JSONDecoder().decode(LenientConfig.self, from: data).config)
    }

    static func encode(_ config: AppConfig) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        var data = try encoder.encode(config)
        data.append(0x0A) // trailing newline
        return data
    }

    static func clamped(_ config: AppConfig) -> AppConfig {
        var c = config
        c.timeoutSeconds = min(max(c.timeoutSeconds, timeoutRange.lowerBound), timeoutRange.upperBound)
        if c.provider.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            c.provider = AppConfig.default.provider
        }
        return c
    }

    private static func describe(_ error: Error) -> String {
        if let decoding = error as? DecodingError {
            switch decoding {
            case .dataCorrupted(let ctx): return (ctx.underlyingError as NSError?)?.localizedDescription ?? ctx.debugDescription
            case .typeMismatch(_, let ctx), .valueNotFound(_, let ctx), .keyNotFound(_, let ctx):
                return ctx.debugDescription
            @unknown default: return "\(decoding)"
            }
        }
        return error.localizedDescription
    }

    // MARK: - Notification

    private func notify(_ config: AppConfig) {
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.lock.lock()
            let hs = self.handlers
            self.lock.unlock()
            hs.forEach { $0(config) }
        }
    }

    // MARK: - Watching (all on watchQueue)

    private func startDirectoryWatcher() {
        let fd = open(fileURL.deletingLastPathComponent().path, O_EVTONLY)
        guard fd >= 0 else { return }
        let src = DispatchSource.makeFileSystemObjectSource(fileDescriptor: fd, eventMask: [.write, .rename, .delete], queue: watchQueue)
        src.setEventHandler { [weak self] in self?.scheduleReload() }
        src.setCancelHandler { close(fd) }
        src.resume()
        dirSource = src
    }

    /// (Re)opens the watcher on the current file inode. Editors and atomic writes replace the file,
    /// which leaves the old descriptor pointing at a deleted inode, so this runs after every reload.
    private func restartFileWatcher() {
        fileSource?.cancel()
        fileSource = nil
        let fd = open(fileURL.path, O_EVTONLY)
        guard fd >= 0 else { return }
        let src = DispatchSource.makeFileSystemObjectSource(
            fileDescriptor: fd, eventMask: [.write, .extend, .delete, .rename, .attrib], queue: watchQueue)
        src.setEventHandler { [weak self] in self?.scheduleReload() }
        src.setCancelHandler { close(fd) }
        src.resume()
        fileSource = src
    }

    private func scheduleReload() {
        pendingReload?.cancel()
        let item = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.restartFileWatcher()
            self.reload()
        }
        pendingReload = item
        watchQueue.asyncAfter(deadline: .now() + debounceInterval, execute: item)
    }
}

/// Decodes each key independently, falling back to `AppConfig.default` for missing or ill-typed values.
private struct LenientConfig: Decodable {
    let config: AppConfig

    private enum Keys: String, CodingKey {
        case provider, model, defaultOutput, completionSound, timeoutSeconds, systemPrompt, launchAtLogin
        case captureAutoSubmit, capturePrompt
        case models, selectionPrompt, selectionOutput, customCommand
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: Keys.self)
        let d = AppConfig.default
        func value<T: Decodable>(_ key: Keys, _ fallback: T) -> T {
            ((try? c.decodeIfPresent(T.self, forKey: key)) ?? nil) ?? fallback
        }
        let provider = value(.provider, d.provider)
        // Per-provider models; a legacy top-level "model" applies to the configured provider.
        var models = d.models
        if let stored = (try? c.decodeIfPresent([String: String].self, forKey: .models)) ?? nil {
            models = stored
        } else if let legacy = (try? c.decodeIfPresent(String.self, forKey: .model)) ?? nil {
            models = [provider: legacy]
        }
        // "replace" only makes sense for selected text: the bar's default falls back to clipboard.
        var defaultOutput = value(.defaultOutput, d.defaultOutput)
        if defaultOutput == .replace { defaultOutput = .clipboard }
        config = AppConfig(
            provider: provider,
            defaultOutput: defaultOutput,
            completionSound: value(.completionSound, d.completionSound),
            timeoutSeconds: value(.timeoutSeconds, d.timeoutSeconds),
            systemPrompt: value(.systemPrompt, d.systemPrompt),
            launchAtLogin: value(.launchAtLogin, d.launchAtLogin),
            captureAutoSubmit: value(.captureAutoSubmit, d.captureAutoSubmit),
            capturePrompt: value(.capturePrompt, d.capturePrompt),
            selectionPrompt: value(.selectionPrompt, d.selectionPrompt),
            selectionOutput: value(.selectionOutput, d.selectionOutput),
            customCommand: value(.customCommand, d.customCommand),
            models: models
        )
    }
}
