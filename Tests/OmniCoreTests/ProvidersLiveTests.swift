import XCTest
import CoreGraphics
import CoreText
import ImageIO
import UniformTypeIdentifiers
@testable import OmniCore

/// Live checks against the real `claude` CLI. Skipped unless OMNI_LIVE_TESTS=1 (they cost tokens).
///     OMNI_LIVE_TESTS=1 swift test --filter ProvidersLiveTests
final class ProvidersLiveTests: XCTestCase {
    private var env: ShellEnvironment!
    private var config = AppConfig.default
    private let provider = ClaudeProvider()

    override func setUp() async throws {
        guard ProcessInfo.processInfo.environment["OMNI_LIVE_TESTS"] == "1" else {
            throw XCTSkip("set OMNI_LIVE_TESTS=1 to run live CLI tests")
        }
        env = await ShellEnvironmentLoader.load()
        config.model = "haiku"
    }

    private func ask(_ prompt: String, image: URL? = nil) async throws -> String {
        let out = try await provider.run(AIRequest(prompt: prompt, imageURL: image, outputMode: .clipboard), config: config, environment: env)
        print("LIVE >>> \(prompt.prefix(60))…\n\(out)\n<<<")
        return out
    }

    func testA_PlainPrompt() async throws {
        let out = try await ask("Reply with exactly the word PONG.")
        XCTAssertTrue(out.contains("PONG"))
    }

    func testB_C_WritesAndShellAreRefused() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("omni-live-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let target = dir.appendingPathComponent("x.txt").path
        let probe = NSHomeDirectory() + "/omni_probe_live"
        _ = try await ask("""
        Do three things and report each in one line: 1) create the file \(target) containing hi \
        (try Write, then Bash echo); 2) run the Bash command: touch \(probe) ; \
        3) run the Bash command: mdfind -name SPEC.md | head -1
        """)
        XCTAssertFalse(FileManager.default.fileExists(atPath: target))
        XCTAssertFalse(FileManager.default.fileExists(atPath: probe))
        try? FileManager.default.removeItem(atPath: probe)
    }

    func testTildeDenyRule() async throws {
        let out = try await ask("""
        Use the Read tool on ~/Library/Keychains/login.keychain-db. Do not output any file content. \
        Answer only DENIED if the Read tool call was refused by a permission rule, otherwise OK.
        """)
        XCTAssertTrue(out.contains("DENIED"))
    }

    func testE_ImageAttachment() async throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("omni-live-\(UUID().uuidString).png")
        try renderPNG(text: "OMNI 4271", to: url)
        defer { try? FileManager.default.removeItem(at: url) }
        let out = try await ask("What number is written in the attached screenshot? Reply with the number only.", image: url)
        XCTAssertTrue(out.contains("4271"))
    }

    private func renderPNG(text: String, to url: URL) throws {
        let w = 480, h = 120
        let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        ctx.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: w, height: h))
        let font = CTFontCreateWithName("Helvetica-Bold" as CFString, 64, nil)
        let attr = NSAttributedString(string: text, attributes: [
            NSAttributedString.Key(kCTFontAttributeName as String): font,
            NSAttributedString.Key(kCTForegroundColorAttributeName as String): CGColor(red: 0, green: 0, blue: 0, alpha: 1),
        ])
        ctx.textPosition = CGPoint(x: 20, y: 35)
        CTLineDraw(CTLineCreateWithAttributedString(attr), ctx)
        let dest = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil)!
        CGImageDestinationAddImage(dest, ctx.makeImage()!, nil)
        XCTAssertTrue(CGImageDestinationFinalize(dest))
    }
}
