import Foundation

/// Runs one AI request at a time (SPEC §3 "Silence rules").
///
/// `@MainActor` class: every property and callback is touched from the main thread, which is
/// where the menu bar and panels live. The provider itself runs off the main actor.
///
/// Semantics:
/// - `submit` cancels the pending request (its process is killed) and starts the new one.
///   **A request cancelled by `submit` or `cancelCurrent()` never gets its completion called**,
///   so nothing flashes on screen.
/// - `config.timeoutSeconds` (> 0) is enforced: the process is killed and the completion gets
///   `.timeout(seconds:)`.
/// - `isRunning` stays `true` across a replace (no flicker) and `onRunningChange` fires only
///   on real changes.
/// - Every request that ends (success, error, timeout or cancel) is logged; the image itself is
///   never logged, only `hadImage`. The runner never deletes the capture file.
@MainActor
public final class RequestRunner {
    public var provider: any AIProvider
    public var config: AppConfig
    public var environment: ShellEnvironment
    public let logger: RequestLogging

    public private(set) var isRunning = false {
        didSet { if oldValue != isRunning { onRunningChange?(isRunning) } }
    }
    /// Called on the main actor when `isRunning` changes (the menu bar icon dims while running).
    public var onRunningChange: ((Bool) -> Void)?

    private var currentID: UUID?
    private var currentTask: Task<Void, Never>?

    public init(provider: any AIProvider, config: AppConfig, environment: ShellEnvironment, logger: RequestLogging) {
        self.provider = provider
        self.config = config
        self.environment = environment
        self.logger = logger
    }

    public func submit(_ request: AIRequest, completion: @escaping @MainActor (Result<String, ProviderError>) -> Void) {
        currentTask?.cancel()

        let id = UUID()
        currentID = id
        isRunning = true

        let provider = self.provider
        let config = self.config
        let environment = self.environment
        let start = Date()

        currentTask = Task { [weak self] in
            let result = await Self.execute(provider: provider, request: request, config: config, environment: environment)
            self?.finish(id: id, request: request, provider: provider, config: config, start: start,
                         result: result, completion: completion)
        }
    }

    /// Kills the running request, if any (menu "Stop current request"). Its completion is not called.
    public func cancelCurrent() {
        currentTask?.cancel()
        currentTask = nil
        currentID = nil
        isRunning = false
    }

    private func finish(
        id: UUID, request: AIRequest, provider: any AIProvider, config: AppConfig, start: Date,
        result: Result<String, ProviderError>, completion: @MainActor (Result<String, ProviderError>) -> Void
    ) {
        let superseded = currentID != id
        let finalResult: Result<String, ProviderError> = superseded ? .failure(.cancelled) : result

        var exitCode: Int32?
        var output: String?
        var errorText: String?
        switch finalResult {
        case .success(let text):
            exitCode = 0
            output = text
        case .failure(let error):
            if case .nonZeroExit(let code, _) = error { exitCode = code }
            errorText = error.userMessage
        }
        logger.log(LogEntry(
            timestamp: start, provider: provider.id, model: config.model, prompt: request.prompt,
            hadImage: request.imageURL != nil, outputMode: request.outputMode,
            durationSeconds: Date().timeIntervalSince(start), exitCode: exitCode,
            output: output, error: errorText
        ))

        guard !superseded else { return }
        currentID = nil
        currentTask = nil
        isRunning = false
        completion(finalResult)
    }

    /// Runs the provider with the configured timeout. Returns `.cancelled` if the enclosing task
    /// is cancelled.
    nonisolated static func execute(
        provider: any AIProvider, request: AIRequest, config: AppConfig, environment: ShellEnvironment
    ) async -> Result<String, ProviderError> {
        let timeout = config.timeoutSeconds
        return await withTaskGroup(of: Result<String, ProviderError>?.self) { group in
            group.addTask {
                do {
                    return .success(try await provider.run(request, config: config, environment: environment))
                } catch let error as ProviderError {
                    return .failure(error)
                } catch is CancellationError {
                    return .failure(.cancelled)
                } catch {
                    return .failure(.launchFailed(error.localizedDescription))
                }
            }
            if timeout > 0 {
                group.addTask {
                    do {
                        try await Task.sleep(nanoseconds: UInt64(timeout) * 1_000_000_000)
                        return .failure(.timeout(seconds: timeout))
                    } catch {
                        return nil // cancelled: let the provider task report
                    }
                }
            }
            var result: Result<String, ProviderError> = .failure(.cancelled)
            while let next = await group.next() {
                if let next {
                    result = next
                    break
                }
            }
            group.cancelAll() // kills the process on timeout; waits for it on exit
            if Task.isCancelled { return .failure(.cancelled) }
            return result
        }
    }
}
