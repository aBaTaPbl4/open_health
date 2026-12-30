import Foundation
import SQLite3

enum RingFirmwareBackup {
    static let temporaryCopy = FileManager.default.temporaryDirectory.appendingPathComponent("Open-Oura-Firmware-Backup.db")

    static func removeTemporaryCopy() {
        guard FileManager.default.fileExists(atPath: temporaryCopy.path) else { return }
        do { try FileManager.default.removeItem(at: temporaryCopy) }
        catch { dlog("firmware", "Could not remove the temporary backup. \(error)") }
    }

    enum Failure: Error {
        case invalidCopy, missingHistory, database(Int32)
    }

    static func verify(file: URL, serial: String, firmware: RingFirmware) throws {
        guard try databaseIntegrity(dbPath: file.path) == "ok" else { throw Failure.invalidCopy }
        var db: OpaquePointer?
        defer { sqlite3_close(db) }
        let opened = sqlite3_open_v2(file.path, &db, SQLITE_OPEN_READONLY, nil)
        guard opened == SQLITE_OK else { throw Failure.database(opened) }
        let query = """
            SELECT d.serial, d.firmware FROM device d
            JOIN sync_state s ON d.serial = s.serial
            WHERE s.last_sync_unix > 0 AND d.firmware IS NOT NULL
            AND EXISTS (SELECT 1 FROM events e WHERE e.serial = d.serial)
            """
        var statement: OpaquePointer?
        defer { sqlite3_finalize(statement) }
        let prepared = sqlite3_prepare_v2(db, query, -1, &statement, nil)
        guard prepared == SQLITE_OK else { throw Failure.database(prepared) }
        while true {
            switch sqlite3_step(statement) {
            case SQLITE_ROW:
                guard let id = sqlite3_column_text(statement, 0), let version = sqlite3_column_text(statement, 1) else {
                    throw Failure.invalidCopy
                }
                if String(cString: id) == serial && String(cString: version) == firmware.description { return }
            case SQLITE_DONE: throw Failure.missingHistory
            case let code: throw Failure.database(code)
            }
        }
    }
}
