import XCTest
@testable import OmniCore

final class ProvidersMultiTests: XCTestCase {
    private let home = URL(fileURLWithPath: "/Users/test")
    private let image = URL(fileURLWithPath: "/tmp/shot.png")

    // MARK: Config

    func testPerProviderModels() {
        var config = AppConfig.default
        XCTAssertEqual(config.model, "sonnet")
        config.provider = "codex"
        XCTAssertEqual(config.model, "", "no model set for codex → CLI default")
        config.model = "gpt-5"
        config.provider = "claude"
        XCTAssertEqual(config.model, "sonnet")
        XCTAssertEqual(config.models["codex"], "gpt-5")
    }

    func testLegacyModelKeyMigratesAndReplaceDefaultFallsBack() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let file = dir.appendingPathComponent("config.json")
        try #"{"provider":"claude","model":"opus","defaultOutput":"replace"}"#.write(to: file, atomically: true, encoding: .utf8)

        let store = JSONConfigStore(fileURL: file)
        XCTAssertEqual(store.config.model, "opus")
        XCTAssertEqual(store.config.defaultOutput, .clipboard)
        XCTAssertEqual(store.config.selectionOutput, .replace)
        XCTAssertEqual(store.config.customCommand, "")
    }

    func testPlainTextForEveryModeButDialog() {
        XCTAssertTrue(OutputMode.clipboard.wantsPlainText)
        XCTAssertTrue(OutputMode.replace.wantsPlainText)
        XCTAssertFalse(OutputMode.dialog.wantsPlainText)
        XCTAssertTrue(ClaudeProvider.systemPrompt(config: .default, outputMode: .replace).contains(AppConfig.clipboardSuffix))
    }

    func testClaudeOmitsEmptyModel() {
        var config = AppConfig.default
        config.model = ""
        let args = ClaudeProvider.arguments(for: AIRequest(prompt: "hi", outputMode: .dialog), config: config)
        XCTAssertFalse(args.contains { $0.hasPrefix("--model") })
    }

    // MARK: Codex

    func testCodexArguments() {
        var config = AppConfig(provider: "codex")
        config.model = "gpt-5"
        let out = URL(fileURLWithPath: "/tmp/last.txt")
        let args = CodexProvider.arguments(for: AIRequest(prompt: "hi", imageURL: image, outputMode: .clipboard),
                                           config: config, homeDirectory: home, lastMessageFile: out)
        XCTAssertEqual(args.first, "exec")
        XCTAssertEqual(args.last, "-", "prompt is read from stdin")
        XCTAssertTrue(args.contains("read-only"))
        XCTAssertTrue(args.contains("--image=/tmp/shot.png"))
        XCTAssertEqual(args[args.firstIndex(of: "--model")! + 1], "gpt-5")
        XCTAssertEqual(args[args.firstIndex(of: "--output-last-message")! + 1], "/tmp/last.txt")

        config.model = ""
        let noModel = CodexProvider.arguments(for: AIRequest(prompt: "hi", outputMode: .dialog),
                                              config: config, homeDirectory: home, lastMessageFile: out)
        XCTAssertFalse(noModel.contains("--model"))
        XCTAssertFalse(noModel.contains { $0.hasPrefix("--image") })
    }

    func testCodexPromptCarriesSystemPrompt() {
        let prompt = CodexProvider.prompt(for: AIRequest(prompt: "question", outputMode: .clipboard), config: .default)
        XCTAssertTrue(prompt.contains(AppConfig.defaultSystemPrompt))
        XCTAssertTrue(prompt.contains(AppConfig.clipboardSuffix))
        XCTAssertTrue(prompt.hasSuffix("question"))
    }

    // MARK: Custom command

    func testSplitHandlesQuotesAndEscapes() throws {
        XCTAssertEqual(try CustomCommandProvider.split(#"llm -m "gpt 4" --opt 'a b' c\ d"#),
                       ["llm", "-m", "gpt 4", "--opt", "a b", "c d"])
        XCTAssertEqual(try CustomCommandProvider.split(#"x "" y"#), ["x", "", "y"])
        XCTAssertThrowsError(try CustomCommandProvider.split(#"x "open"#))
        XCTAssertThrowsError(try CustomCommandProvider.split("   "))
    }

    func testInvocationWithPromptSlot() throws {
        var config = AppConfig(provider: "custom")
        config.model = "llama3"
        let inv = try CustomCommandProvider.invocation(
            template: "llm -m {model} --system {system} {prompt}",
            request: AIRequest(prompt: "hello $(rm -rf ~)", outputMode: .dialog), config: config)
        XCTAssertEqual(inv.executable, "llm")
        XCTAssertEqual(inv.arguments[1], "llama3")
        XCTAssertEqual(inv.arguments[3], AppConfig.defaultSystemPrompt)
        XCTAssertEqual(inv.arguments.last, "hello $(rm -rf ~)", "passed verbatim, never through a shell")
        XCTAssertNil(inv.stdin)
    }

    func testInvocationWithoutPromptSlotUsesStdinAndPrependsSystem() throws {
        let inv = try CustomCommandProvider.invocation(
            template: "mycli --json", request: AIRequest(prompt: "hi", outputMode: .clipboard), config: .default)
        XCTAssertEqual(inv.arguments, ["--json"])
        XCTAssertTrue(inv.stdin!.contains(AppConfig.defaultSystemPrompt))
        XCTAssertTrue(inv.stdin!.hasSuffix("hi"))
    }

    func testImageSlotDroppedWithItsFlagWhenNoImage() throws {
        let template = "mycli --image {image} {prompt}"
        let without = try CustomCommandProvider.invocation(
            template: template, request: AIRequest(prompt: "p", outputMode: .dialog), config: .default)
        XCTAssertFalse(without.arguments.contains("--image"))
        let with = try CustomCommandProvider.invocation(
            template: template, request: AIRequest(prompt: "p", imageURL: image, outputMode: .dialog), config: .default)
        XCTAssertEqual(Array(with.arguments.prefix(2)), ["--image", "/tmp/shot.png"])
    }

    func testImagePathGoesInPromptWhenNoImageSlot() throws {
        let inv = try CustomCommandProvider.invocation(
            template: "mycli {prompt}", request: AIRequest(prompt: "p", imageURL: image, outputMode: .dialog), config: .default)
        XCTAssertTrue(inv.arguments.last!.contains("[Attached screenshot: /tmp/shot.png]"))
    }

    func testSubstitutionIsSinglePass() {
        XCTAssertEqual(CustomCommandProvider.substitute("{prompt}", ["{prompt}": "say {model}", "{model}": "X"]), "say {model}")
        XCTAssertEqual(CustomCommandProvider.substitute("a{b}c", ["{prompt}": "x"]), "a{b}c")
    }

    // MARK: Registry

    func testCustomDetectedOnlyWhenCommandResolves() {
        let env = ShellEnvironment(path: ["/bin", "/usr/bin"], variables: [:])
        let registry = ProviderRegistry.default
        XCTAssertFalse(registry.detect(in: env, config: .default).contains { $0.id == "custom" })
        var config = AppConfig.default
        config.customCommand = "cat"
        XCTAssertTrue(registry.detect(in: env, config: config).contains { $0.id == "custom" })
        config.customCommand = "/definitely/missing/tool {prompt}"
        XCTAssertFalse(registry.detect(in: env, config: config).contains { $0.id == "custom" })
    }

    func testCustomProviderRunsRealProcess() async throws {
        let env = ShellEnvironment(path: ["/bin", "/usr/bin"], variables: ["HOME": NSHomeDirectory()])
        var config = AppConfig(provider: "custom")
        config.customCommand = "/bin/echo {prompt}"
        config.systemPrompt = "SYS"
        let answer = try await CustomCommandProvider().run(AIRequest(prompt: "hello", outputMode: .dialog),
                                                           config: config, environment: env)
        XCTAssertTrue(answer.hasSuffix("hello"))
        XCTAssertTrue(answer.contains("SYS"))
    }
}
