import XCTest
@testable import OmniCore

final class ContractsTests: XCTestCase {
    func testOutputModeOther() {
        XCTAssertEqual(OutputMode.clipboard.other, .dialog)
        XCTAssertEqual(OutputMode.dialog.other, .clipboard)
    }

    func testConfigRoundTrip() throws {
        let data = try JSONEncoder().encode(AppConfig.default)
        XCTAssertEqual(try JSONDecoder().decode(AppConfig.self, from: data), .default)
    }
}
