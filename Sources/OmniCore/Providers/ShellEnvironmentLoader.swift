import Foundation

/// Builds a `ShellEnvironment` from the user's login shell, because GUI apps launched by
/// launchd don't inherit the PATH set up in ~/.zprofile / ~/.zshrc.
///
/// Runs `$SHELL -l -i -c '<cmd>'` (fallback `/bin/zsh`) where `<cmd>` prints `env -0` between
/// two markers, so noise printed by interactive rc files is ignored. If the shell fails or
/// takes longer than `timeout`, falls back to this process's environment.
/// In both cases the common user bin dirs (`commonDirectories`) are appended to PATH when
/// missing, so a CLI installed in one of them is still found.
public enum ShellEnvironmentLoader {
    static let beginMarker = "__OMNI_ENV_BEGIN__"
    static let endMarker = "__OMNI_ENV_END__"

    /// Directories appended to PATH if not already present.
    public static func commonDirectories(home: String) -> [String] {
        [
            "/opt/homebrew/bin",
            "/usr/local/bin",
            home + "/.local/bin",
            home + "/.bun/bin",
            home + "/.npm-global/bin",
        ]
    }

    /// Loads the login-shell environment. Never throws: on any failure it returns `fallback()`.
    public static func load(timeout: TimeInterval = 5) async -> ShellEnvironment {
        let base = ProcessInfo.processInfo.environment
        let home = base["HOME"] ?? NSHomeDirectory()
        let shellPath = base["SHELL"].flatMap { FileManager.default.isExecutableFile(atPath: $0) ? $0 : nil } ?? "/bin/zsh"
        let command = "printf '%s' '\(beginMarker)'; /usr/bin/env -0; printf '%s' '\(endMarker)'"

        let output: ProcessOutput? = await withTaskGroup(of: ProcessOutput?.self) { group in
            group.addTask {
                try? await ProcessRunner.run(
                    executableURL: URL(fileURLWithPath: shellPath),
                    arguments: ["-l", "-i", "-c", command],
                    environment: base,
                    currentDirectoryURL: URL(fileURLWithPath: home),
                    killGrace: 1
                )
            }
            group.addTask {
                try? await Task.sleep(nanoseconds: UInt64(timeout * 1_000_000_000))
                return nil
            }
            let first = await group.next() ?? nil
            group.cancelAll()
            return first
        }

        if let output, let vars = parse(output.stdout), vars["PATH"] != nil {
            return makeEnvironment(variables: vars, home: home)
        }
        return fallback(base: base, home: home)
    }

    /// Environment from `base` (normally ProcessInfo) plus the common dirs.
    public static func fallback(
        base: [String: String] = ProcessInfo.processInfo.environment,
        home: String = NSHomeDirectory()
    ) -> ShellEnvironment {
        var vars = base
        if vars["PATH"] == nil { vars["PATH"] = "/usr/bin:/bin:/usr/sbin:/sbin" }
        return makeEnvironment(variables: vars, home: home)
    }

    /// Splits PATH, appends missing common dirs, and keeps `variables["PATH"]` in sync.
    static func makeEnvironment(variables: [String: String], home: String) -> ShellEnvironment {
        var vars = variables
        var path = (vars["PATH"] ?? "").split(separator: ":").map(String.init).filter { !$0.isEmpty }
        for dir in commonDirectories(home: home) where !path.contains(dir) {
            path.append(dir)
        }
        vars["PATH"] = path.joined(separator: ":")
        if vars["HOME"] == nil { vars["HOME"] = home }
        return ShellEnvironment(path: path, variables: vars)
    }

    /// Parses NUL-separated `KEY=value` records found between the markers. Returns nil when the
    /// markers are missing.
    static func parse(_ data: Data) -> [String: String]? {
        let begin = Data(beginMarker.utf8)
        let end = Data(endMarker.utf8)
        guard let b = data.range(of: begin),
              let e = data.range(of: end, options: [], in: b.upperBound..<data.endIndex)
        else { return nil }
        let body = data[b.upperBound..<e.lowerBound]
        var result: [String: String] = [:]
        for record in body.split(separator: 0, omittingEmptySubsequences: true) {
            let s = String(decoding: record, as: UTF8.self)
            guard let eq = s.firstIndex(of: "="), eq != s.startIndex else { continue }
            let key = String(s[..<eq])
            let value = String(s[s.index(after: eq)...])
            result[key] = value
        }
        // Shell-internal noise that shouldn't leak into child processes.
        result.removeValue(forKey: "_")
        return result
    }
}
