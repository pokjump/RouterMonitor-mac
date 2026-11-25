import Foundation
import SQLite3
import RouterMonitorCore

private let SQLITE_TRANSIENT = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

/// SQLite-backed storage holding only the KnownDevices table (MACs ever seen).
actor HistoryDatabase {
    private let databasePath: String
    private let logger: RouterLogger

    init(databaseURL: URL, logger: RouterLogger) {
        self.databasePath = databaseURL.path
        self.logger = logger
        try? FileManager.default.createDirectory(at: databaseURL.deletingLastPathComponent(), withIntermediateDirectories: true)
    }

    func initialize() throws {
        var db: OpaquePointer?
        guard sqlite3_open(databasePath, &db) == SQLITE_OK, let db else {
            let msg = db.map { String(cString: sqlite3_errmsg($0)) } ?? "unknown error"
            sqlite3_close(db)
            throw RouterError("Nie udało się otworzyć bazy SQLite: \(msg)")
        }
        defer { sqlite3_close(db) }

        let sql = """
        DROP TABLE IF EXISTS RouterSamples;
        DROP TABLE IF EXISTS DeviceSightings;
        CREATE TABLE IF NOT EXISTS KnownDevices (
            Mac TEXT PRIMARY KEY,
            Name TEXT,
            FirstSeen TEXT NOT NULL,
            LastSeen TEXT NOT NULL
        );
        """
        var errMsg: UnsafeMutablePointer<CChar>?
        if sqlite3_exec(db, sql, nil, nil, &errMsg) != SQLITE_OK {
            let msg = errMsg.map { String(cString: $0) } ?? "SQLite error"
            sqlite3_free(errMsg)
            throw RouterError("Błąd inicjalizacji bazy SQLite: \(msg)")
        }
    }

    func registerKnownDevices(timestamp: Date, devices: [NetworkDevice]) throws -> [String] {
        var db: OpaquePointer?
        guard sqlite3_open(databasePath, &db) == SQLITE_OK, let db else {
            let msg = db.map { String(cString: sqlite3_errmsg($0)) } ?? "unknown error"
            sqlite3_close(db)
            throw RouterError("Nie udało się otworzyć bazy SQLite: \(msg)")
        }
        defer { sqlite3_close(db) }

        sqlite3_exec(db, "BEGIN TRANSACTION;", nil, nil, nil)

        let iso = ISO8601DateFormatter()
        iso.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        let tsString = iso.string(from: timestamp)

        var checkStmt: OpaquePointer?
        var upsertStmt: OpaquePointer?
        defer {
            sqlite3_finalize(checkStmt)
            sqlite3_finalize(upsertStmt)
        }

        guard sqlite3_prepare_v2(db, "SELECT COUNT(1) FROM KnownDevices WHERE Mac = ?;", -1, &checkStmt, nil) == SQLITE_OK,
              sqlite3_prepare_v2(db, """
              INSERT INTO KnownDevices (Mac, Name, FirstSeen, LastSeen) VALUES (?, ?, ?, ?)
              ON CONFLICT(Mac) DO UPDATE SET Name = excluded.Name, LastSeen = excluded.LastSeen;
              """, -1, &upsertStmt, nil) == SQLITE_OK
        else {
            sqlite3_exec(db, "ROLLBACK;", nil, nil, nil)
            throw RouterError("Błąd przygotowania zapytań SQLite: \(String(cString: sqlite3_errmsg(db)))")
        }

        var newMacs: [String] = []
        for device in devices {
            guard let mac = device.macAddress?.trimmingCharacters(in: .whitespacesAndNewlines), !mac.isEmpty else {
                logger.warning("HistoryDatabase", "Pominięto urządzenie '\(device.name)' bez adresu MAC - nie da się rozpoznać, czy jest nowe.")
                continue
            }

            sqlite3_reset(checkStmt)
            sqlite3_clear_bindings(checkStmt)
            sqlite3_bind_text(checkStmt, 1, mac, -1, SQLITE_TRANSIENT)
            var alreadyKnown = false
            if sqlite3_step(checkStmt) == SQLITE_ROW {
                alreadyKnown = sqlite3_column_int64(checkStmt, 0) > 0
            }
            if !alreadyKnown {
                newMacs.append(mac)
            }

            sqlite3_reset(upsertStmt)
            sqlite3_clear_bindings(upsertStmt)
            sqlite3_bind_text(upsertStmt, 1, mac, -1, SQLITE_TRANSIENT)
            sqlite3_bind_text(upsertStmt, 2, device.name, -1, SQLITE_TRANSIENT)
            sqlite3_bind_text(upsertStmt, 3, tsString, -1, SQLITE_TRANSIENT)
            sqlite3_bind_text(upsertStmt, 4, tsString, -1, SQLITE_TRANSIENT)
            sqlite3_step(upsertStmt)
        }

        sqlite3_exec(db, "COMMIT;", nil, nil, nil)
        return newMacs
    }
}
