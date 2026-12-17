import XCTest
@testable import OmniCore

final class ProvidersAgyTests: XCTestCase {
    private let home = URL(fileURLWithPath: "/Users/test")
    private let image = URL(fileURLWithPath: "/Users/test/Library/Caches/OmniPresence/capture-1.png")

    func testArguments() throws {
        var config = AppConfig(provider: "agy")
        config.model = "gemini-4-neon-high"
        let args = AgyProvider.arguments(for: AIRequest(prompt: "-rf hi", imageURL: image, outputMode: .clipboard),
                                         config: config, homeDirectory: home)
        XCTAssertTrue(args[0].hasPrefix("--print=<instructions>"), "prompt attached with = so it can't be read as an option")
        XCTAssertTrue(args[0].contains("-rf hi"))
        XCTAssertTrue(args[0].contains("[Attached screenshot: \(image.path)]"))
        XCTAssertTrue(args[0].contains(AppConfig.clipboardSuffix))
        XCTAssertTrue(args[0].contains(AgyProvider.noShellNote))
        XCTAssertTrue(args.contains("--sandbox"))
        XCTAssertTrue(args.contains("--disable-slash-commands"))
        XCTAssertEqual(args[args.firstIndex(of: "--output-format")! + 1], "json")
        XCTAssertEqual(args.last, "--model=gemini-4-neon-high")
        XCTAssertFalse(args.contains("--dangerously-skip-permissions"))

        config.model = ""
        let noModel = AgyProvider.arguments(for: AIRequest(prompt: "hi", outputMode: .dialog), config: config, homeDirectory: home)
        XCTAssertFalse(noModel.contains { $0.hasPrefix("--model") })
        XCTAssertFalse(noModel[0].contains("Attached screenshot"))
    }

    func testSettingsAreReadOnly() throws {
        let json = AgyProvider.settingsJSON(homeDirectory: home)
        let obj = try XCTUnwrap(try JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Any])
        XCTAssertEqual(obj["toolPermission"] as? String, "request-review")
        let perms = try XCTUnwrap(obj["permissions"] as? [String: [String]])
        XCTAssertTrue(perms["deny"]!.contains("write_file(*)"))
        XCTAssertTrue(perms["deny"]!.contains("read_file(/Users/test/.ssh)"))
        XCTAssertTrue(perms["deny"]!.contains("read_file(/Users/test/Library/Keychains)"))
        XCTAssertFalse(perms["allow"]!.contains { $0.hasPrefix("command(") }, "no shell commands")
    }

    func testParseAnswer() throws {
        let ok = #"{"conversation_id":"x","status":"SUCCESS","response":"hi\n","num_turns":1}"#
        XCTAssertEqual(try AgyProvider.parseAnswer(stdout: ok, stderr: ""), "hi")

        let denied = #"{"status":"SUCCESS","response":"","denied_actions":[{"action":"command","display_name":"Bash"}]}"#
        XCTAssertThrowsError(try AgyProvider.parseAnswer(stdout: "jetski: notice\n" + denied, stderr: "")) { error in
            guard case ProviderError.failed(let msg) = error else { return XCTFail("\(error)") }
            XCTAssertTrue(msg.contains("command"))
        }

        let failed = #"{"status":"ERROR","response":"quota exceeded"}"#
        XCTAssertThrowsError(try AgyProvider.parseAnswer(stdout: failed, stderr: ""))
    }

    func testClassifyFailure() {
        XCTAssertEqual(AgyProvider.classifyFailure(exitCode: 1, stdout: "", stderr: "Error: authentication required"), .notLoggedIn)
        XCTAssertEqual(AgyProvider.classifyFailure(exitCode: 1, stdout: "", stderr: "unknown model"),
                       .nonZeroExit(code: 1, stderr: "unknown model"))
    }
}
