import XCTest
@testable import UsageInfoCore

final class PercentDisplayModeTests: XCTestCase {
    func testUsedModeShowsConsumedPercent() {
        let mode = PercentDisplayMode.used
        XCTAssertEqual(mode.displayValue(forUsed: 20), 20)
        XCTAssertEqual(mode.format(used: 20), "20%")
        XCTAssertEqual(mode.formatWithSuffix(used: 20), "20% used")
    }

    func testRemainingModeInvertsAndClamps() {
        let mode = PercentDisplayMode.remaining
        XCTAssertEqual(mode.displayValue(forUsed: 30), 70)
        XCTAssertEqual(mode.formatWithSuffix(used: 30), "70% left")
        XCTAssertEqual(mode.displayValue(forUsed: 120), 0)
        XCTAssertEqual(mode.displayValue(forUsed: -5), 100)
        XCTAssertEqual(mode.format(used: 9.6), "90%")
    }

    func testSettingsDefaultToUsedAndDecodeLegacyJSON() throws {
        XCTAssertEqual(UsageInfoSettings().percentDisplayMode, .used)
        let legacy = Data(#"{"showMenuBarPercent": true}"#.utf8)
        let decoded = try JSONDecoder().decode(UsageInfoSettings.self, from: legacy)
        XCTAssertEqual(decoded.percentDisplayMode, .used)
    }

    func testSettingsRoundTripRemainingMode() throws {
        var settings = UsageInfoSettings()
        settings.percentDisplayMode = .remaining
        let data = try JSONEncoder().encode(settings)
        let decoded = try JSONDecoder().decode(UsageInfoSettings.self, from: data)
        XCTAssertEqual(decoded.percentDisplayMode, .remaining)
    }

    func testWidgetPayloadWithoutModeDecodes() throws {
        let json = Data(#"{"generatedAt":"2026-12-01T00:00:00Z","providers":[]}"#.utf8)
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let payload = try decoder.decode(WidgetSnapshotPayload.self, from: json)
        XCTAssertNil(payload.percentDisplayMode)
    }
}
