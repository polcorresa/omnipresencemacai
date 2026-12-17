import Foundation

/// Known AI CLI adapters. v1 ships only `ClaudeProvider`.
public struct ProviderRegistry: Sendable {
    public let providers: [any AIProvider]

    public init(providers: [any AIProvider] = [ClaudeProvider()]) {
        self.providers = providers
    }

    public static let `default` = ProviderRegistry()

    public func provider(id: String) -> (any AIProvider)? {
        providers.first { $0.id == id }
    }

    /// Providers whose executable is found on `environment.path`, in registry order.
    public func detect(in environment: ShellEnvironment) -> [any AIProvider] {
        providers.filter { environment.executableURL(named: $0.id) != nil }
    }

    /// Picks the provider to use:
    /// 1. the configured `id` if it is detected;
    /// 2. otherwise the first detected provider (SPEC: "if exactly one is found, that one is used");
    /// 3. if nothing is detected, the configured provider if known (its `run` then throws
    ///    `.cliNotFound`, giving the user a precise error); else nil.
    public func resolve(id: String?, in environment: ShellEnvironment) -> (any AIProvider)? {
        let detected = detect(in: environment)
        if let id, let match = detected.first(where: { $0.id == id }) { return match }
        if let first = detected.first { return first }
        return id.flatMap(provider(id:))
    }
}
