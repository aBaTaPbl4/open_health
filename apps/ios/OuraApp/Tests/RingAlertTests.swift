import XCTest
@testable import OuraApp

final class RingAlertTests: XCTestCase {
    func testTodayAndDeviceUseTheEndOfTheGapAndExcludeFutureEvents() throws {
        let json = """
        {"ring_alerts":[
          {"kind":"battery_empty","end_unix":1800000001,"message":"Future"},
          {"kind":"recording_gap","start_unix":1799600000,"end_unix":1799740800,"message":"Gap"},
          {"kind":"battery_empty","end_unix":1798790400,"message":"Battery"},
          {"kind":"recording_gap","end_unix":1798790399,"message":"Old"}
        ]}
        """
        let summary = try JSONDecoder().decode(Summary.self, from: Data(json.utf8))
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        XCTAssertEqual(summary.ringAlerts(days: 3, now: now).map(\.message), ["Gap"])
        XCTAssertEqual(summary.ringAlerts(days: 14, now: now).map(\.message), ["Gap", "Battery"])
        let cached = try JSONEncoder().encode(summary)
        let restored = try JSONDecoder().decode(Summary.self, from: cached)
        XCTAssertEqual(restored.ring_alerts, summary.ring_alerts)
    }

    func testOlderSummaryHasNoRecordingAlerts() throws {
        let data = Data(#"{"nights":[]}"#.utf8)
        let summary = try JSONDecoder().decode(Summary.self, from: data)
        XCTAssertTrue(summary.ring_alerts.isEmpty)
    }
}
