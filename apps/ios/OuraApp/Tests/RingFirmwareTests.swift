import SQLite3
import XCTest
@testable import OuraApp

final class RingFirmwareTests: XCTestCase {
    private let heading = #"<h2 id="ring4"><strong>Oura Ring 4 Firmware Versions</strong></h2>"#
    private let release = "<p><strong>2.14.0</strong> (December 18, 2026)</p>"

    private func parse(_ html: String) throws -> RingFirmware {
        let response = try XCTUnwrap(HTTPURLResponse(url: RingFirmwareChecker.page, statusCode: 200,
            httpVersion: nil, headerFields: ["Content-Type": "text/html; charset=utf-8"]))
        return try RingFirmwareChecker.version(data: Data(html.utf8), response: response)
    }

    func testComparesAllThreeNumbers() throws {
        let latest = try XCTUnwrap(RingFirmware("2.14.0"))
        for earlier in ["1.99.0", "2.6.7", "2.9.2", "2.13.3"] {
            XCTAssertLessThan(try XCTUnwrap(RingFirmware(earlier)), latest)
        }
        XCTAssertEqual(latest, RingFirmware("2.14.0"))
        XCTAssertGreaterThan(try XCTUnwrap(RingFirmware("2.14.1")), latest)
        for invalid in ["", "2.14", "2.14.0-beta", "2..0", "2.014.0", "+2.14.0", "2.14.256", "2.14.0.1"] {
            XCTAssertNil(RingFirmware(invalid))
        }
    }

    func testRestrictsCheckToKnownRing4Hardware() {
        for hardware in ["ORE_07", "KTH_02", "JAD_01"] {
            XCTAssertTrue(RingFirmware.isRing4(hardware))
        }
        for hardware in ["", "ORE_", "ORE_07X", "COR_05", "BLB_03", "XXX_07"] {
            XCTAssertFalse(RingFirmware.isRing4(hardware))
        }
    }

    func testSelectsFirstRing4ReleaseOnly() throws {
        let other = "<h2>Oura Ring 5 Firmware Versions</h2><p><strong>9.9.9</strong></p>"
        let html = other + heading + "\n " + release + "<p><strong>2.13.3</strong></p>" + other
        XCTAssertEqual(try parse(html).description, "2.14.0")
    }

    func testRejectsMissingOrChangedReleaseWithoutSkippingToOlderEntries() {
        for html in [release, heading, heading + "<h2>Other</h2>" + release,
                     heading + "<p><strong>Unknown</strong></p>" + release,
                     heading + "<p><strong>2.15</strong></p>" + release] {
            XCTAssertThrowsError(try parse(html))
        }
    }

    func testRejectsUnexpectedServerResponses() throws {
        let other = try XCTUnwrap(URL(string: "https://example.org/"))
        let page = RingFirmwareChecker.page
        let body = Data((heading + release).utf8)
        for (url, status, type) in [(page, 403, "text/html"), (other, 200, "text/html"), (page, 200, "text/plain")] {
            let response = try XCTUnwrap(HTTPURLResponse(url: url, statusCode: status,
                httpVersion: nil, headerFields: ["Content-Type": type]))
            XCTAssertThrowsError(try RingFirmwareChecker.version(data: body, response: response))
        }
    }

    func testBackupRequiresHistoryAndSyncForTheSameRingAndFirmware() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: directory) }
        let source = directory.appendingPathComponent("source.db")
        let copy = directory.appendingPathComponent("copy.db")
        var db: OpaquePointer?
        XCTAssertEqual(sqlite3_open(source.path, &db), SQLITE_OK)
        defer { sqlite3_close(db) }
        let schema = """
            CREATE TABLE device(serial TEXT PRIMARY KEY, firmware TEXT);
            CREATE TABLE sync_state(serial TEXT PRIMARY KEY, last_sync_unix INTEGER);
            CREATE TABLE events(serial TEXT);
            INSERT INTO device VALUES ('S1','2.6.7'), ('S2','2.6.7');
            INSERT INTO sync_state VALUES ('S1',100);
            INSERT INTO events VALUES ('S2');
            """
        XCTAssertEqual(sqlite3_exec(db, schema, nil, nil, nil), SQLITE_OK)
        let current = try XCTUnwrap(RingFirmware("2.6.7"))
        let other = try XCTUnwrap(RingFirmware("2.14.0"))
        XCTAssertThrowsError(try RingFirmwareBackup.verify(file: source, serial: "S1", firmware: current))
        XCTAssertThrowsError(try RingFirmwareBackup.verify(file: source, serial: "S2", firmware: current))
        XCTAssertEqual(sqlite3_exec(db, "INSERT INTO events VALUES ('S1')", nil, nil, nil), SQLITE_OK)
        try exportDatabase(dbPath: source.path, outPath: copy.path)
        try RingFirmwareBackup.verify(file: copy, serial: "S1", firmware: current)
        XCTAssertThrowsError(try RingFirmwareBackup.verify(file: copy, serial: "S1", firmware: other))
        XCTAssertThrowsError(try RingFirmwareBackup.verify(file: copy, serial: "S3", firmware: current))
        try Data("invalid".utf8).write(to: copy)
        XCTAssertThrowsError(try RingFirmwareBackup.verify(file: copy, serial: "S1", firmware: current))
    }
}
