import SQLite3
import XCTest
@testable import OuraApp

final class RingFirmwareTests: XCTestCase {
    private let heading = #"<h2 id="ring4"><strong>Oura Ring 4 Firmware Versions</strong></h2>"#
    private let release = "<p><strong>2.14.0</strong> (December 18, 2026)</p>"

    private func parse(_ html: String) throws -> [RingFirmware] {
        let response = try XCTUnwrap(HTTPURLResponse(url: RingFirmwareChecker.page, statusCode: 200,
            httpVersion: nil, headerFields: ["Content-Type": "text/html; charset=utf-8"]))
        return try RingFirmwareChecker.versions(data: Data(html.utf8), response: response)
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

    func testSelectsAllRing4ReleasesOnly() throws {
        let other = "<h2>Oura Ring 5 Firmware Versions</h2><p><strong>9.9.9</strong></p>"
        let older = "<p><strong>2.9.2\u{a0}</strong></p><p><strong>2.12.15 </strong></p>"
        let html = other + heading + "\n " + release + older + release + other
        XCTAssertEqual(try parse(html).map(\.description), ["2.14.0", "2.12.15", "2.9.2"])
        XCTAssertEqual(try parse(heading + release + "<hr/>" + older).map(\.description), ["2.14.0"])
    }

    func testRejectsMissingOrChangedReleaseWithoutSkippingToOlderEntries() {
        for html in [release, heading, heading + "<h2>Other</h2>" + release,
                     heading + "<p><strong>Unknown</strong></p>" + release,
                     heading + "<p><strong>2.15</strong></p>" + release,
                     heading + release + "<p><strong>2.6.7-beta</strong></p>"] {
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
            XCTAssertThrowsError(try RingFirmwareChecker.versions(data: body, response: response))
        }
    }

    func testRemembersTargetsAcrossVersionChangesForOnlyTheSameRing() throws {
        let name = "FirmwareTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        let original = try XCTUnwrap(RingFirmware("2.6.7"))
        let update = try XCTUnwrap(RingFirmware("2.14.0"))
        let intermediate = try XCTUnwrap(RingFirmware("2.9.2"))
        var catalog = RingFirmwareCatalog(serial: "S1", hardware: "ORE_07", current: original, defaults: defaults)
        catalog.record([])
        catalog.published = [update, intermediate]
        XCTAssertEqual(catalog.choices, [update, intermediate, original])
        XCTAssertEqual(catalog.target?.change(from: original), .same)
        catalog.select(intermediate)
        XCTAssertEqual(catalog.target?.change(from: original), .upgrade)

        var after = RingFirmwareCatalog(serial: "S1", hardware: "ORE_07", current: update, defaults: defaults)
        after.record([update])
        XCTAssertEqual(after.target, intermediate)
        XCTAssertEqual(after.previous, [original, update])
        XCTAssertFalse(after.published.contains(original))
        XCTAssertEqual(after.source(for: original), "Recorded for this ring")
        after.select(original)
        XCTAssertEqual(after.target?.change(from: update), .rollback)
        let reopened = RingFirmwareCatalog(serial: "S1", hardware: "ORE_07", current: update, defaults: defaults)
        XCTAssertEqual(reopened.target, original)
        for (serial, hardware) in [("S2", "ORE_07"), ("S1", "ORE_06")] {
            var other = RingFirmwareCatalog(serial: serial, hardware: hardware, current: update, defaults: defaults)
            XCTAssertEqual(other.target, update)
            XCTAssertTrue(other.previous.isEmpty)
            XCTAssertEqual(other.source(for: original), "Reported on ORE_07")
            other.backup = original
            XCTAssertEqual(other.source(for: original), "From the selected backup")
            XCTAssertEqual(other.choices.filter { $0 == original }.count, 1)
        }
    }

    func testTargetFloorAppliesToAllSourcesAndPreservesLegacyDeviceMetadata() throws {
        let name = "FirmwareTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        let old = try XCTUnwrap(RingFirmware("2.6.6"))
        let first = try XCTUnwrap(RingFirmware("2.6.7"))
        let newer = try XCTUnwrap(RingFirmware("2.6.10"))
        let list = heading + [newer, first, old].map { "<p><strong>\($0)</strong></p>" }.joined()
        XCTAssertEqual(try parse(list), [newer, first])
        let key = "ring.firmware.ORE_07.S1.target"
        defaults.set("2.6.2", forKey: key)
        var choices = RingFirmwareCatalog(serial: "S1", hardware: "ORE_07", current: old, defaults: defaults)
        choices.record([old, newer])
        choices.backup = try XCTUnwrap(RingFirmware("2.5.5"))
        choices.published = [old, first, newer]
        XCTAssertEqual(choices.current, old)
        XCTAssertNil(choices.target)
        XCTAssertNil(defaults.string(forKey: key))
        XCTAssertEqual(choices.choices, [newer, first])
        choices.select(first)
        choices.select(old)
        XCTAssertEqual(choices.target, first)
        XCTAssertEqual(defaults.string(forKey: key), "2.6.7")
        choices.clearTarget()
        XCTAssertNil(choices.target)
        defaults.set(old.description, forKey: key)
        let reopened = RingFirmwareCatalog(serial: "S1", hardware: "ORE_07", current: newer, defaults: defaults)
        XCTAssertEqual(reopened.target, newer)
        XCTAssertEqual(reopened.choices, [newer, first])
    }

    private func deviceSync(_ serial: String, _ hardware: String?, _ firmware: String?) -> DeviceSyncReport {
        let report = SyncReport(serial: serial, eventsSynced: 0, inserted: 0, nextCursor: 42)
        return DeviceSyncReport(report: report, hardwareId: hardware, firmware: firmware)
    }

    func testDeviceChangesRefreshTheSummaryWithoutNewEvents() {
        let current = Device(serial: "S1", firmware: "2.6.7", hardware_id: "ORE_07")
        XCTAssertTrue(deviceSync("S1", "ORE_07", "2.14.0").needsSummaryRefresh(current))
        XCTAssertTrue(deviceSync("S1", "ORE_06", nil).needsSummaryRefresh(current))
        XCTAssertTrue(deviceSync("S2", "ORE_07", "2.6.7").needsSummaryRefresh(current))
        XCTAssertFalse(deviceSync("S1", "ORE_07", "2.6.7").needsSummaryRefresh(current))
        XCTAssertFalse(deviceSync("S1", nil, nil).needsSummaryRefresh(current))
        XCTAssertFalse(deviceSync("unknown", nil, nil).needsSummaryRefresh(current))
        var result = deviceSync("S1", nil, nil)
        result.report.inserted = 1
        XCTAssertTrue(result.needsSummaryRefresh(current))
    }

    func testDirectReadingsKeepOnlyTheLastChangeAcrossSyncs() throws {
        let name = "FirmwareTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        func read() -> RingFirmwareReadings {
            RingFirmwareReadings(serial: "S1", hardware: "ORE_07", defaults: defaults)
        }
        let original = try XCTUnwrap(RingFirmware("2.6.7"))
        let latest = try XCTUnwrap(RingFirmware("2.14.0"))
        let start = Date(timeIntervalSince1970: 1_798_600_000.123456)
        XCTAssertFalse(read().confirmed(original, at: start))
        for (index, version) in [original, original, latest, latest].enumerated() {
            let date = start.addingTimeInterval(Double(index))
            let result = deviceSync("S1", "ORE_07", version.description)
            let decoded = try FfiConverterTypeDeviceSyncReport_lift(FfiConverterTypeDeviceSyncReport_lower(result))
            XCTAssertEqual(decoded, result)
            RingFirmwareReadings.record(decoded, at: date, defaults: defaults)
            XCTAssertTrue(read().confirmed(version, at: date))
        }
        let changed = read()
        XCTAssertEqual(changed.previous?.version, original)
        XCTAssertEqual(changed.previous?.last, start.addingTimeInterval(1))
        XCTAssertEqual(changed.latest?.first, start.addingTimeInterval(2))
        XCTAssertEqual(changed.latest?.last, start.addingTimeInterval(3))
        XCTAssertFalse(changed.confirmed(original, at: changed.latest?.last))
        let after = start.addingTimeInterval(4)
        RingFirmwareReadings.record(deviceSync("S1", "ORE_07", "2.6.7"), at: after, defaults: defaults)
        XCTAssertEqual(read().previous?.version, latest)
        XCTAssertEqual(read().latest?.first, after)
        RingFirmwareReadings.clear(defaults: defaults)
        XCTAssertNil(read().latest)
        XCTAssertNil(read().previous)
    }

    func testMissingMetadataCannotConfirmCachedVersionOrJoinTwoRings() throws {
        let name = "FirmwareTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        let version = try XCTUnwrap(RingFirmware("2.6.7"))
        let first = Date(timeIntervalSince1970: 1_798_600_000)
        let later = first.addingTimeInterval(60)
        RingFirmwareReadings.record(deviceSync("S1", "ORE_07", "2.6.7"), at: first, defaults: defaults)
        for result in [
            deviceSync("S1", nil, "2.14.0"), deviceSync("S1", "ORE_07", nil),
            deviceSync("S1", "ORE_07", "invalid"), deviceSync("unknown", "ORE_07", "2.14.0"),
            deviceSync("S1", "ORE_06", "2.14.0"), deviceSync("S2", "ORE_07", "2.14.0"),
            deviceSync("S1", "COR_05", "2.14.0")
        ] {
            RingFirmwareReadings.record(result, at: later, defaults: defaults)
        }
        let readings = RingFirmwareReadings(serial: "S1", hardware: "ORE_07", defaults: defaults)
        XCTAssertFalse(readings.confirmed(version, at: later))
        XCTAssertFalse(readings.confirmed(version, at: nil))
        XCTAssertEqual(readings.latest?.last, first)
        XCTAssertNil(readings.previous)
        XCTAssertNil(RingFirmwareReadings(serial: "unknown", hardware: "ORE_07", defaults: defaults).latest)
        XCTAssertNil(RingFirmwareReadings(serial: "S1", hardware: "COR_05", defaults: defaults).latest)
        XCTAssertEqual(RingFirmwareReadings(serial: "S2", hardware: "ORE_07", defaults: defaults).latest?.last, later)
    }

    func testReadsOnlyThisRingsValidBootVersions() throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: file) }
        XCTAssertThrowsError(try RingFirmwareBackup.recordedVersions(file: file, serial: "S1"))
        XCTAssertFalse(FileManager.default.fileExists(atPath: file.path))
        var db: OpaquePointer?
        XCTAssertEqual(sqlite3_open(file.path, &db), SQLITE_OK)
        defer { sqlite3_close(db) }
        let sql = """
            CREATE TABLE events(serial TEXT, tag INTEGER, decoded_json TEXT);
            INSERT INTO events VALUES
              ('S1',65,'{"firmware_version":"2.6.7"}'), ('S1',65,'{"firmware_version":"2.6.7"}'),
              ('S1',65,'{"firmware_version":"2.12.3"}'), ('S1',65,'{"firmware_version":"invalid"}'),
              ('S1',65,NULL), ('S1',65,'broken'), ('S1',65,'{}'),
              ('S1',66,'{"firmware_version":"2.0.0"}'), ('S2',65,'{"firmware_version":"2.13.3"}');
            """
        XCTAssertEqual(sqlite3_exec(db, sql, nil, nil, nil), SQLITE_OK)
        let versions = try RingFirmwareBackup.recordedVersions(file: file, serial: "S1")
        XCTAssertEqual(versions.sorted().map(\.description), ["2.6.7", "2.12.3"])
        XCTAssertTrue(try RingFirmwareBackup.recordedVersions(file: file, serial: "S3").isEmpty)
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

    func testComparesSavedEventsAcrossFirmwareVersionsWithoutChangingEitherFile() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: directory) }
        let phone = directory.appendingPathComponent("phone's history.db")
        let backup = directory.appendingPathComponent("before.db")
        var db: OpaquePointer?
        XCTAssertEqual(sqlite3_open(phone.path, &db), SQLITE_OK)
        defer { sqlite3_close(db) }
        let schema = """
            CREATE TABLE device(serial TEXT PRIMARY KEY, hardware_id TEXT, firmware TEXT);
            CREATE TABLE sync_state(serial TEXT PRIMARY KEY, last_sync_unix INTEGER);
            CREATE TABLE events(serial TEXT, tag INTEGER, ring_timestamp INTEGER, body BLOB,
                decoded_json TEXT, UNIQUE(serial, tag, ring_timestamp, body));
            INSERT INTO device VALUES ('S1','ORE_07','2.6.7'), ('S2','ORE_06','2.6.7');
            INSERT INTO sync_state VALUES ('S1',100), ('S2',101);
            INSERT INTO events VALUES ('S1',1,10,X'01','{}'), ('S1',1,10,X'02','{}'), ('S2',1,10,X'02','{}');
            """
        XCTAssertEqual(sqlite3_exec(db, schema, nil, nil, nil), SQLITE_OK)
        try exportDatabase(dbPath: phone.path, outPath: backup.path)
        let savedData = try Data(contentsOf: backup)
        let version = try XCTUnwrap(RingFirmware("2.14.0"))
        func compare() throws -> RingFirmwareBackup.Comparison {
            try RingFirmwareBackup.compare(file: backup, current: phone, serial: "S1", firmware: version)
        }
        XCTAssertThrowsError(try compare()) { error in
            XCTAssertEqual(error as? RingFirmwareBackup.Failure, .staleVersion)
        }
        let upgrade = """
            UPDATE device SET firmware = '2.14.0' WHERE serial = 'S1';
            UPDATE events SET decoded_json = NULL;
            INSERT INTO events VALUES ('S1',2,10,X'02',NULL), ('S1',1,11,X'02',NULL);
            """
        XCTAssertEqual(sqlite3_exec(db, upgrade, nil, nil, nil), SQLITE_OK)
        let phoneData = try Data(contentsOf: phone)
        let intact = try compare()
        XCTAssertEqual(intact.backupVersion.description, "2.6.7")
        XCTAssertEqual(intact.saved, 2)
        XCTAssertEqual(intact.missing, 0)
        XCTAssertEqual(try Data(contentsOf: phone), phoneData)

        let remove = "DELETE FROM events WHERE serial='S1' AND tag=1 AND ring_timestamp=10 AND body=X'02'"
        XCTAssertEqual(sqlite3_exec(db, remove, nil, nil, nil), SQLITE_OK)
        XCTAssertEqual(try compare().missing, 1)
        XCTAssertEqual(sqlite3_exec(db, "UPDATE device SET hardware_id='ORE_06'", nil, nil, nil), SQLITE_OK)
        XCTAssertThrowsError(try compare()) { error in
            XCTAssertEqual(error as? RingFirmwareBackup.Failure, .differentDevice)
        }
        XCTAssertThrowsError(try RingFirmwareBackup.compare(file: backup, current: phone, serial: "S3", firmware: version))
        XCTAssertEqual(try Data(contentsOf: backup), savedData)
    }
}
