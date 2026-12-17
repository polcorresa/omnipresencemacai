import XCTest
@testable import OmniCore

private struct StubProvider: AIProvider {
    let id: String
    var displayName: String { id }
    func run(_ request: AIRequest, config: AppConfig, environment: ShellEnvironment) async throws -> String { id }
}

final class ProvidersRegistryTests: XCTestCase {
    private func env(with names: [String]) throws -> ShellEnvironment {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("omni-reg-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        for n in names {
            let f = dir.appendingPathComponent(n)
            FileManager.default.createFile(atPath: f.path, contents: Data("#!/bin/sh\n".utf8), attributes: [.posixPermissions: 0o755])
        }
        addTeardownBlock { try? FileManager.default.removeItem(at: dir) }
        return ShellEnvironment(path: ["/nonexistent", dir.path], variables: [:])
    }

    func testDefaultRegistryProviders() {
        XCTAssertEqual(ProviderRegistry.default.providers.map(\.id), ["claude", "codex", "agy", "custom"])
    }

    func testDetect() throws {
        let reg = ProviderRegistry(providers: [StubProvider(id: "a"), StubProvider(id: "b"), StubProvider(id: "c")])
        XCTAssertEqual(reg.detect(in: try env(with: ["b", "c"])).map(\.id), ["b", "c"])
    }

    func testResolve() throws {
        let reg = ProviderRegistry(providers: [StubProvider(id: "a"), StubProvider(id: "b")])
        let both = try env(with: ["a", "b"])
        XCTAssertEqual(reg.resolve(id: "b", in: both)?.id, "b")
        XCTAssertEqual(reg.resolve(id: nil, in: both)?.id, "a")
        // Configured one missing → the single detected one.
        XCTAssertEqual(reg.resolve(id: "a", in: try env(with: ["b"]))?.id, "b")
        // Nothing detected → configured known provider (its run reports cliNotFound), unknown → nil.
        let none = try env(with: [])
        XCTAssertEqual(reg.resolve(id: "a", in: none)?.id, "a")
        XCTAssertNil(reg.resolve(id: "zzz", in: none))
        XCTAssertNil(reg.resolve(id: nil, in: none))
    }

    // MARK: ShellEnvironmentLoader

    func testParseEnvBetweenMarkers() {
        var data = Data("noise from zshrc\n".utf8)
        data.append(Data(ShellEnvironmentLoader.beginMarker.utf8))
        data.append(Data("PATH=/a:/b\0FOO=x=y\0MULTI=l1\nl2\0_=/usr/bin/env\0".utf8))
        data.append(Data(ShellEnvironmentLoader.endMarker.utf8))
        data.append(Data("more noise".utf8))
        let vars = ShellEnvironmentLoader.parse(data)
        XCTAssertEqual(vars, ["PATH": "/a:/b", "FOO": "x=y", "MULTI": "l1\nl2"])
        XCTAssertNil(ShellEnvironmentLoader.parse(Data("no markers".utf8)))
    }

    func testMakeEnvironmentAppendsCommonDirs() {
        let e = ShellEnvironmentLoader.makeEnvironment(variables: ["PATH": "/usr/bin:/opt/homebrew/bin"], home: "/Users/x")
        XCTAssertEqual(e.path, ["/usr/bin", "/opt/homebrew/bin", "/usr/local/bin", "/Users/x/.local/bin",
                                "/Users/x/.bun/bin", "/Users/x/.npm-global/bin"])
        XCTAssertEqual(e.variables["PATH"], e.path.joined(separator: ":"))
        XCTAssertEqual(e.variables["HOME"], "/Users/x")
    }

    func testFallbackWithoutPath() {
        let e = ShellEnvironmentLoader.fallback(base: [:], home: "/h")
        XCTAssertEqual(Array(e.path.prefix(4)), ["/usr/bin", "/bin", "/usr/sbin", "/sbin"])
        XCTAssertTrue(e.path.contains("/h/.local/bin"))
    }

    func testLoadFromRealLoginShell() async {
        let start = Date()
        let e = await ShellEnvironmentLoader.load(timeout: 8)
        XCTAssertLessThan(Date().timeIntervalSince(start), 12)
        XCTAssertTrue(e.path.contains("/usr/bin"))
        XCTAssertNotNil(e.variables["HOME"])
    }
}
