import Foundation

/// Known AI CLI adapters: Claude Code, Codex, Antigravity, and a user-defined custom command.
public struct ProviderRegistry: Sendable {
    public let providers: [any AIProvider]

    public init(providers: [any AIProvider] = [ClaudeProvider(), CodexProvider(), AgyProvider(), CustomCommandProvider()]) {
        self.providers = providers
    }

    public static let `default` = ProviderRegistry()

    public func provider(id: String) -> (any AIProvider)? {
        providers.first { $0.id == id }
    }

    /// Providers that can run: CLIs found on `environment.path`, plus "custom" when
    /// `config.customCommand` names an executable that exists. In registry order.
    public func detect(in environment: ShellEnvironment, config: AppConfig = .default) -> [any AIProvider] {
        providers.filter { provider in
            if provider.id == "custom" {
                return CustomCommandProvider.executableURL(template: config.customCommand, in: environment) != nil
            }
            return environment.executableURL(named: provider.id) != nil
        }
    }

    /// Picks the provider to use:
    /// 1. the configured `id` if it is detected;
    /// 2. otherwise the first detected provider (SPEC: "if exactly one is found, that one is used");
    /// 3. if nothing is detected, the configured provider if known (its `run` then throws
    ///    `.cliNotFound`, giving the user a precise error); else nil.
    public func resolve(id: String?, in environment: ShellEnvironment, config: AppConfig = .default) -> (any AIProvider)? {
        let detected = detect(in: environment, config: config)
        if let id, let match = detected.first(where: { $0.id == id }) { return match }
        if let first = detected.first { return first }
        return id.flatMap(provider(id:))
    }
}
