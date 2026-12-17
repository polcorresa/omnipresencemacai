import XCTest
@testable import OmniCore

final class ConfigStoreTests: XCTestCase {
    private var dir: URL!
    private var file: URL { dir.appendingPathComponent("nested/config.json") }

    override func setUpWithError() throws {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("omni-config-\(UUID().uuidString)")
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: dir)
    }

    private func write(_ json: String) throws {
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(json.utf8).write(to: file)
    }

    func testMissingFileWritesDefault() throws {
        let store = JSONConfigStore(fileURL: file)
        XCTAssertEqual(store.config, .default)
        XCTAssertNil(store.lastError)
        let data = try Data(contentsOf: file)
        XCTAssertEqual(try JSONDecoder().decode(AppConfig.self, from: data), .default)
        let text = String(decoding: data, as: UTF8.self)
        XCTAssertTrue(text.contains("\n  \""), "pretty-printed")
        let c = try XCTUnwrap(text.range(of: "\"completionSound\"")), p = try XCTUnwrap(text.range(of: "\"provider\""))
        XCTAssertLessThan(c.lowerBound, p.lowerBound, "sorted keys")
    }

    func testPartialJSONMergesDefaults() throws {
        try write(#"{"model": "opus", "defaultOutput": "dialog", "unknownKey": 42, "completionSound": "nope"}"#)
        let store = JSONConfigStore(fileURL: file)
        var expected = AppConfig.default
        expected.model = "opus"
        expected.defaultOutput = .dialog
        XCTAssertEqual(store.config, expected)
        XCTAssertNil(store.lastError)
    }

    func testInvalidJSONKeepsPreviousAndSetsError() throws {
        try write(#"{"model": "opus"}"#)
        let store = JSONConfigStore(fileURL: file)
        XCTAssertEqual(store.config.model, "opus")

        let broken = #"{"model": "haiku",,,"#
        try write(broken)
        XCTAssertFalse(store.reload())
        XCTAssertEqual(store.config.model, "opus")
        XCTAssertNotNil(store.lastError)
        XCTAssertEqual(String(decoding: try Data(contentsOf: file), as: UTF8.self), broken, "user's file untouched")

        try write(#"{"model": "haiku"}"#)
        XCTAssertTrue(store.reload())
        XCTAssertEqual(store.config.model, "haiku")
        XCTAssertNil(store.lastError)
    }

    func testInvalidJSONOnInitKeepsDefaultsAndFile() throws {
        try write("not json")
        let store = JSONConfigStore(fileURL: file)
        XCTAssertEqual(store.config, .default)
        XCTAssertNotNil(store.lastError)
        XCTAssertEqual(String(decoding: try Data(contentsOf: file), as: UTF8.self), "not json")
    }

    func testClampsTimeout() throws {
        try write(#"{"timeoutSeconds": 1}"#)
        XCTAssertEqual(JSONConfigStore(fileURL: file).config.timeoutSeconds, 10)
        try write(#"{"timeoutSeconds": 999999}"#)
        let store = JSONConfigStore(fileURL: file)
        XCTAssertEqual(store.config.timeoutSeconds, 3600)
        try store.update { $0.timeoutSeconds = -5 }
        XCTAssertEqual(store.config.timeoutSeconds, 10)
    }

    func testUpdatePersistsAndNotifies() throws {
        let store = JSONConfigStore(fileURL: file)
        let exp = expectation(description: "observe")
        store.observe { cfg in
            XCTAssertTrue(Thread.isMainThread)
            XCTAssertEqual(cfg.model, "opus")
            exp.fulfill()
        }
        try store.update { $0.model = "opus"; $0.launchAtLogin = false }
        wait(for: [exp], timeout: 2)

        let reread = JSONConfigStore(fileURL: file)
        XCTAssertEqual(reread.config.model, "opus")
        XCTAssertFalse(reread.config.launchAtLogin)
    }

    func testOwnWritesAreNotEchoed() throws {
        let store = JSONConfigStore(fileURL: file, debounceInterval: 0.05)
        var calls = 0
        store.observe { _ in calls += 1 }
        try store.update { $0.model = "opus" }
        // Give the watcher time to see the write and debounce.
        RunLoop.main.run(until: Date().addingTimeInterval(0.6))
        XCTAssertEqual(calls, 1)
    }

    func testExternalEditTriggersObserve() throws {
        let store = JSONConfigStore(fileURL: file, debounceInterval: 0.05)
        let exp = expectation(description: "external edit")
        store.observe { cfg in
            if cfg.model == "external" { exp.fulfill() }
        }
        // Simulate an editor: write a temp file and rename it over the original.
        var cfg = AppConfig.default
        cfg.model = "external"
        let tmp = file.deletingLastPathComponent().appendingPathComponent(".config.json.swp")
        try JSONEncoder().encode(cfg).write(to: tmp)
        _ = try FileManager.default.replaceItemAt(file, withItemAt: tmp)
        wait(for: [exp], timeout: 3)
        XCTAssertEqual(store.config.model, "external")

        // A second edit (in place) after the inode change is still seen.
        let exp2 = expectation(description: "second edit")
        store.observe { cfg in if cfg.model == "second" { exp2.fulfill() } }
        try write(#"{"model": "second"}"#)
        wait(for: [exp2], timeout: 3)
    }

    func testUnchangedExternalWriteDoesNotNotify() throws {
        let store = JSONConfigStore(fileURL: file, debounceInterval: 0.05)
        var calls = 0
        store.observe { _ in calls += 1 }
        // Same values, different formatting.
        try write(#"{"provider":"claude"}"#)
        RunLoop.main.run(until: Date().addingTimeInterval(0.6))
        XCTAssertEqual(calls, 0)
    }
}
