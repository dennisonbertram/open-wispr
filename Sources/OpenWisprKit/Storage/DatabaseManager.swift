import Foundation
import GRDB
import SQLite3

/// Owns the SQLite `WAL` database (`openwispr.sqlite`) and runs versioned
/// migrations with pre-migration backups (`openwispr.sqlite.bak-<oldSchemaVersion>`).
public final class DatabaseManager: Sendable {
    public let databaseURL: URL
    public let dbPool: DatabasePool
    public let appliedSchemaVersion: Int

    /// Default data root: `OPEN_WISPR_DATA_DIR` override or
    /// `~/Library/Application Support/OpenWispr`.
    public static func defaultDataDirectory() -> URL {
        if let override = ProcessInfo.processInfo.environment["OPEN_WISPR_DATA_DIR"],
           !override.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return URL(fileURLWithPath: override, isDirectory: true)
        }
        return standardDataDirectory()
    }

    /// Where the user's data is when nothing overrides it.
    public static func standardDataDirectory() -> URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Library/Application Support", isDirectory: true)
        return base.appendingPathComponent("OpenWispr", isDirectory: true)
    }

    /// Default database path: `<dataDir>/openwispr.sqlite`.
    public static func defaultDatabaseURL() -> URL {
        defaultDataDirectory().appendingPathComponent("openwispr.sqlite", isDirectory: false)
    }

    /// `openwispr.sqlite.bak-<oldSchemaVersion>` next to the live database.
    public static func backupURL(for databaseURL: URL, oldSchemaVersion: Int) -> URL {
        let name = "\(databaseURL.lastPathComponent).bak-\(oldSchemaVersion)"
        return databaseURL.deletingLastPathComponent().appendingPathComponent(name, isDirectory: false)
    }

    /// Opens (creating if needed) the database at `url`, running a checkpoint +
    /// backup before applying pending migrations.
    public init(
        url: URL = DatabaseManager.defaultDatabaseURL(),
        migrations: [SchemaMigration] = SchemaMigrations.all
    ) throws {
        self.databaseURL = url
        let directory = url.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)

        let sortedMigrations = migrations.sorted { $0.version < $1.version }
        let targetVersion = sortedMigrations.last?.version ?? 0

        // 1. Inspect the existing database WITHOUT opening the WAL pool, checkpoint
        //    its WAL into the main file, and snapshot it when a migration is pending.
        let existingVersion = try Self.inspectAndBackupIfNeeded(
            databaseURL: url,
            targetVersion: targetVersion
        )

        // 2. Open the WAL connection pool with the required pragmas.
        var configuration = Configuration()
        configuration.maximumReaderCount = 4
        configuration.prepareDatabase { db in
            try db.execute(sql: "PRAGMA journal_mode = WAL")
            try db.execute(sql: "PRAGMA synchronous = NORMAL")
            try db.execute(sql: "PRAGMA foreign_keys = ON")
            try db.execute(sql: "PRAGMA busy_timeout = 5000")
            // Keep the WAL files after the last connection closes: without them a reader
            // that may not write, such as the MCP server, cannot open the database.
            var keep: CInt = 1
            let code = sqlite3_file_control(db.sqliteConnection, nil, SQLITE_FCNTL_PERSIST_WAL, &keep)
            guard code == SQLITE_OK else { throw DatabaseError(resultCode: ResultCode(rawValue: code)) }
        }
        self.dbPool = try DatabasePool(path: url.path, configuration: configuration)

        // 3. Apply pending migrations transactionally.
        var version = try Self.currentUserVersion(dbPool)
        for migration in sortedMigrations where migration.version > version {
            try dbPool.write { db in
                try migration.migrate(db)
                try db.execute(sql: "PRAGMA user_version = \(migration.version)")
            }
            version = migration.version
            _ = existingVersion
        }
        self.appliedSchemaVersion = try Self.currentUserVersion(dbPool)
        PrivacyLogger(category: .storage).log(.databaseOpened, detail: "schema v\(appliedSchemaVersion)")
    }

    /// Opens an existing database for reading only: never creates, migrates, backs up or writes it.
    /// Safe while the app is writing. Check `appliedSchemaVersion` before reading anything.
    public init(readOnly url: URL) throws {
        var configuration = Configuration()
        configuration.readonly = true
        configuration.maximumReaderCount = 1
        configuration.busyMode = .timeout(5)
        self.databaseURL = url
        self.dbPool = try DatabasePool(path: url.path, configuration: configuration)
        self.appliedSchemaVersion = try Self.currentUserVersion(dbPool)
    }

    /// Closes all SQLite connections (used by tests and clean uninstall).
    public func close() throws {
        try dbPool.close()
    }

    // MARK: - Introspection / backup

    /// Reads `PRAGMA user_version`; if the database already exists at an older
    /// version and a migration is pending, runs `PRAGMA wal_checkpoint(TRUNCATE)`
    /// and copies the main database file to `.bak-<oldVersion>`.
    ///
    /// Returns the pre-migration schema version (0 for a new database).
    @discardableResult
    public static func inspectAndBackupIfNeeded(databaseURL: URL, targetVersion: Int) throws -> Int {
        let path = databaseURL.path
        guard FileManager.default.fileExists(atPath: path) else { return 0 }

        let queue = try DatabaseQueue(path: path)
        let oldVersion: Int
        do {
            oldVersion = try queue.read { db in
                try Int.fetchOne(db, sql: "PRAGMA user_version") ?? 0
            }
            // Flush WAL frames into the main file so the snapshot is self-contained.
            try queue.writeWithoutTransaction { db in
                try db.execute(sql: "PRAGMA wal_checkpoint(TRUNCATE)")
            }
            if oldVersion > 0 && oldVersion < targetVersion {
                try writeBackup(of: queue, databaseURL: databaseURL, oldVersion: oldVersion)
            }
            try queue.close()
        } catch {
            try? queue.close()
            throw error
        }
        return oldVersion
    }

    /// Uses SQLite's backup API, which includes WAL frames that a blocked checkpoint left behind.
    private static func writeBackup(of queue: DatabaseQueue, databaseURL: URL, oldVersion: Int) throws {
        let backup = backupURL(for: databaseURL, oldSchemaVersion: oldVersion)
        let temp = backup.appendingPathExtension("tmp")
        let fm = FileManager.default
        try? fm.removeItem(at: temp)
        let copy = try DatabaseQueue(path: temp.path)
        try queue.backup(to: copy)
        try copy.close()
        if fm.fileExists(atPath: backup.path) {
            _ = try fm.replaceItemAt(backup, withItemAt: temp)
        } else {
            try fm.moveItem(at: temp, to: backup)
        }
        PrivacyLogger(category: .storage).log(.migrationBackup, detail: "v\(oldVersion)")
    }

    public static func currentUserVersion(_ pool: DatabasePool) throws -> Int {
        try pool.read { db in
            try Int.fetchOne(db, sql: "PRAGMA user_version") ?? 0
        }
    }

    // MARK: - Diagnostics

    /// Reads the current journal mode (expected: `wal`).
    public func journalMode() throws -> String {
        try dbPool.read { db in
            try String.fetchOne(db, sql: "PRAGMA journal_mode") ?? ""
        }
    }

    public func foreignKeysEnabled() throws -> Bool {
        try dbPool.read { db in
            (try Int.fetchOne(db, sql: "PRAGMA foreign_keys") ?? 0) == 1
        }
    }
}
