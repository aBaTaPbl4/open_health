import Foundation
import SQLite3

enum RingFirmwareBackup {
    static let temporaryCopy = FileManager.default.temporaryDirectory.appendingPathComponent("Open-Oura-Firmware-Backup.db")

    static func removeTemporaryCopy() {
        guard FileManager.default.fileExists(atPath: temporaryCopy.path) else { return }
        do { try FileManager.default.removeItem(at: temporaryCopy) }
        catch { dlog("firmware", "Could not remove the temporary backup. \(error)") }
    }

    enum Failure: Error, Equatable {
        case invalidCopy, missingHistory, differentDevice, staleVersion, database(Int32)
    }

    struct Comparison {
        let backupVersion: RingFirmware
        let saved: Int64
        let missing: Int64
    }

    static func recordedVersions(file: URL, serial: String) throws -> Set<RingFirmware> {
        struct Boot: Decodable {
            let firmware_version: String?
        }
        var db: OpaquePointer?
        defer { sqlite3_close(db) }
        let opened = sqlite3_open_v2(file.path, &db, SQLITE_OPEN_READONLY, nil)
        guard opened == SQLITE_OK, let db else { throw Failure.database(opened) }
        // The ring reports its firmware in each decoded ring_start event (tag 65).
        let query = "SELECT decoded_json FROM events WHERE serial = ?1 AND tag = 65 AND decoded_json IS NOT NULL"
        let statement = try prepare(db, query, serial)
        defer { sqlite3_finalize(statement) }
        let decoder = JSONDecoder()
        var versions = Set<RingFirmware>()
        while true {
            switch sqlite3_step(statement) {
            case SQLITE_ROW:
                guard let text = sqlite3_column_text(statement, 0) else { continue }
                let data = Data(bytes: text, count: Int(sqlite3_column_bytes(statement, 0)))
                guard let boot = try? decoder.decode(Boot.self, from: data),
                      let version = boot.firmware_version.flatMap(RingFirmware.init) else { continue }
                versions.insert(version)
            case SQLITE_DONE: return versions
            case let code: throw Failure.database(code)
            }
        }
    }

    static func verify(file: URL, serial: String, firmware: RingFirmware) throws {
        try readBackup(file: file, serial: serial) { _, version in
            guard version == firmware else { throw Failure.staleVersion }
        }
    }

    static func compare(file: URL, current: URL, serial: String, firmware: RingFirmware) throws -> Comparison {
        try readBackup(file: file, serial: serial) { db, version in
            let attach = try prepare(db, "ATTACH DATABASE ?1 AS phone", current.path)
            let attached = sqlite3_step(attach)
            sqlite3_finalize(attach)
            guard attached == SQLITE_DONE else { throw Failure.database(attached) }
            guard sqlite3_db_readonly(db, "phone") == 1 else { throw Failure.invalidCopy }

            // Use the store's unique event key. Decoders can change names and JSON between releases.
            let query = """
                SELECT p.firmware, p.hardware_id, b.hardware_id,
                       (SELECT COUNT(*) FROM main.events WHERE serial = ?1),
                       (SELECT COUNT(*) FROM main.events b WHERE b.serial = ?1 AND NOT EXISTS (
                          SELECT 1 FROM phone.events p WHERE p.serial = b.serial AND p.tag = b.tag
                          AND p.ring_timestamp = b.ring_timestamp AND p.body = b.body))
                FROM phone.device p JOIN main.device b ON p.serial = b.serial
                WHERE p.serial = ?1
                """
            let statement = try prepare(db, query, serial)
            defer { sqlite3_finalize(statement) }
            let result = sqlite3_step(statement)
            if result == SQLITE_DONE { throw Failure.differentDevice }
            guard result == SQLITE_ROW else { throw Failure.database(result) }
            guard let currentVersion = sqlite3_column_text(statement, 0),
                  String(cString: currentVersion) == firmware.description else { throw Failure.staleVersion }
            guard let hardware = sqlite3_column_text(statement, 1),
                  RingFirmware.isRing4(String(cString: hardware)) else { throw Failure.differentDevice }
            if let previous = sqlite3_column_text(statement, 2),
               String(cString: previous) != String(cString: hardware) { throw Failure.differentDevice }
            return Comparison(backupVersion: version, saved: sqlite3_column_int64(statement, 3),
                              missing: sqlite3_column_int64(statement, 4))
        }
    }

    private static func readBackup<T>(file: URL, serial: String,
                                      read: (OpaquePointer, RingFirmware) throws -> T) throws -> T {
        guard file.isFileURL, !serial.isEmpty, serial != "unknown" else { throw Failure.invalidCopy }
        let scoped = file.startAccessingSecurityScopedResource()
        defer { if scoped { file.stopAccessingSecurityScopedResource() } }
        var db: OpaquePointer?
        defer { sqlite3_close(db) }
        let opened = sqlite3_open_v2(file.path, &db, SQLITE_OPEN_READONLY, nil)
        guard opened == SQLITE_OK, let db else { throw Failure.database(opened) }
        let mode = sqlite3_exec(db, "PRAGMA trusted_schema = OFF; PRAGMA query_only = ON", nil, nil, nil)
        guard mode == SQLITE_OK else { throw Failure.database(mode) }
        guard try databaseIntegrity(dbPath: file.path) == "ok" else { throw Failure.invalidCopy }
        let query = """
            SELECT d.firmware FROM main.device d
            JOIN main.sync_state s ON d.serial = s.serial
            WHERE d.serial = ?1 AND s.last_sync_unix > 0 AND d.firmware IS NOT NULL
            AND EXISTS (SELECT 1 FROM events e WHERE e.serial = d.serial)
            """
        let statement = try prepare(db, query, serial)
        defer { sqlite3_finalize(statement) }
        let result = sqlite3_step(statement)
        if result == SQLITE_DONE { throw Failure.missingHistory }
        guard result == SQLITE_ROW else { throw Failure.database(result) }
        guard let value = sqlite3_column_text(statement, 0),
              let version = RingFirmware(String(cString: value)) else { throw Failure.invalidCopy }
        return try read(db, version)
    }

    private static func prepare(_ db: OpaquePointer, _ query: String, _ value: String) throws -> OpaquePointer {
        var statement: OpaquePointer?
        let prepared = sqlite3_prepare_v2(db, query, -1, &statement, nil)
        guard prepared == SQLITE_OK, let statement else { throw Failure.database(prepared) }
        let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
        let bound = sqlite3_bind_text(statement, 1, value, -1, transient)
        guard bound == SQLITE_OK else {
            sqlite3_finalize(statement)
            throw Failure.database(bound)
        }
        return statement
    }
}
