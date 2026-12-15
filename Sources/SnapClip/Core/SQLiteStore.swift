import Foundation
import SQLite3

private let SQLITE_TRANSIENT_DESTRUCTOR = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

final class SQLiteStore {
    static let shared = SQLiteStore()

    let appSupportDirectory: URL
    let imagesDirectory: URL
    let recordingsDirectory: URL
    let databaseURL: URL

    private var db: OpaquePointer?
    private let queue = DispatchQueue(label: "local.adime.SnapClip.sqlite", qos: .userInitiated)

    private init() {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSHomeDirectory() + "/Library/Application Support")
        self.appSupportDirectory = base.appendingPathComponent("SnapClip", isDirectory: true)
        self.imagesDirectory = appSupportDirectory.appendingPathComponent("ClipboardImages", isDirectory: true)
        self.recordingsDirectory = appSupportDirectory.appendingPathComponent("RecordingHistory", isDirectory: true)
        self.databaseURL = appSupportDirectory.appendingPathComponent("snapclip.sqlite")

        try? FileManager.default.createDirectory(at: appSupportDirectory, withIntermediateDirectories: true)
        try? FileManager.default.createDirectory(at: imagesDirectory, withIntermediateDirectories: true)
        try? FileManager.default.createDirectory(at: recordingsDirectory, withIntermediateDirectories: true)

        openAndMigrate()
    }

    init(customDirectory: URL) {
        self.appSupportDirectory = customDirectory
        self.imagesDirectory = customDirectory.appendingPathComponent("ClipboardImages", isDirectory: true)
        self.recordingsDirectory = customDirectory.appendingPathComponent("RecordingHistory", isDirectory: true)
        self.databaseURL = customDirectory.appendingPathComponent("snapclip.sqlite")

        try? FileManager.default.createDirectory(at: appSupportDirectory, withIntermediateDirectories: true)
        try? FileManager.default.createDirectory(at: imagesDirectory, withIntermediateDirectories: true)
        try? FileManager.default.createDirectory(at: recordingsDirectory, withIntermediateDirectories: true)

        openAndMigrate()
    }

    deinit {
        if let db { sqlite3_close(db) }
    }

    private func openAndMigrate() {
        queue.sync {
            if sqlite3_open_v2(databaseURL.path, &db, SQLITE_OPEN_CREATE | SQLITE_OPEN_READWRITE | SQLITE_OPEN_FULLMUTEX, nil) != SQLITE_OK {
                NSLog("[SnapClip] Failed to open SQLite DB: %@", String(cString: sqlite3_errmsg(db)))
                return
            }
            execLocked("PRAGMA journal_mode = WAL;")
            execLocked("PRAGMA synchronous = NORMAL;")
            execLocked("PRAGMA foreign_keys = ON;")

            execLocked("""
            CREATE TABLE IF NOT EXISTS clipboard_items (
                id TEXT PRIMARY KEY,
                kind TEXT NOT NULL,
                text_content TEXT NOT NULL DEFAULT '',
                image_filename TEXT,
                image_width INTEGER NOT NULL DEFAULT 0,
                image_height INTEGER NOT NULL DEFAULT 0,
                file_paths_json TEXT,
                source_app_name TEXT NOT NULL DEFAULT '',
                source_bundle_id TEXT NOT NULL DEFAULT '',
                content_hash TEXT NOT NULL,
                is_pinned INTEGER NOT NULL DEFAULT 0,
                created_at REAL NOT NULL,
                updated_at REAL NOT NULL
            );
            CREATE INDEX IF NOT EXISTS idx_clipboard_updated ON clipboard_items(is_pinned DESC, updated_at DESC);
            CREATE INDEX IF NOT EXISTS idx_clipboard_hash ON clipboard_items(content_hash);
            """)

            execLocked("""
            CREATE TABLE IF NOT EXISTS phrase_groups (
                id TEXT PRIMARY KEY,
                name TEXT NOT NULL,
                color_hex TEXT NOT NULL DEFAULT '#3B82F6',
                sort_order INTEGER NOT NULL DEFAULT 0,
                created_at REAL NOT NULL
            );
            CREATE TABLE IF NOT EXISTS phrase_items (
                id TEXT PRIMARY KEY,
                group_id TEXT NOT NULL,
                title TEXT NOT NULL DEFAULT '',
                content TEXT NOT NULL,
                sort_order INTEGER NOT NULL DEFAULT 0,
                created_at REAL NOT NULL,
                updated_at REAL NOT NULL,
                shortcut_json TEXT,
                FOREIGN KEY(group_id) REFERENCES phrase_groups(id) ON DELETE CASCADE
            );
            CREATE INDEX IF NOT EXISTS idx_phrase_group_sort ON phrase_items(group_id, sort_order ASC, created_at ASC);
            """)

            // 无损增量迁移：旧数据库补加 shortcut_json 列，0 数据丢失
            ensureColumnExistsLocked(table: "phrase_items", column: "shortcut_json", definition: "TEXT")

            execLocked("""
            CREATE TABLE IF NOT EXISTS recording_items (
                id TEXT PRIMARY KEY,
                filename TEXT NOT NULL,
                file_path TEXT NOT NULL,
                title TEXT NOT NULL DEFAULT '',
                pixel_width INTEGER NOT NULL DEFAULT 0,
                pixel_height INTEGER NOT NULL DEFAULT 0,
                fps INTEGER NOT NULL DEFAULT 30,
                quality TEXT NOT NULL DEFAULT 'balanced',
                duration_seconds REAL NOT NULL DEFAULT 0,
                file_size_bytes INTEGER NOT NULL DEFAULT 0,
                is_pinned INTEGER NOT NULL DEFAULT 0,
                created_at REAL NOT NULL
            );
            CREATE INDEX IF NOT EXISTS idx_recording_created ON recording_items(is_pinned DESC, created_at DESC);
            """)
        }
    }

    private func ensureColumnExistsLocked(table: String, column: String, definition: String) {
        guard let db else { return }
        var stmt: OpaquePointer?
        var exists = false
        if sqlite3_prepare_v2(db, "PRAGMA table_info(\(table));", -1, &stmt, nil) == SQLITE_OK {
            while sqlite3_step(stmt) == SQLITE_ROW {
                if Self.columnText(stmt, index: 1) == column {
                    exists = true
                    break
                }
            }
        }
        sqlite3_finalize(stmt)
        if !exists {
            _ = execLocked("ALTER TABLE \(table) ADD COLUMN \(column) \(definition);")
        }
    }

    func sync<T>(_ block: (OpaquePointer) -> T) -> T? {
        queue.sync {
            guard let db else { return nil }
            return block(db)
        }
    }

    @discardableResult
    func exec(_ sql: String) -> Bool {
        queue.sync { execLocked(sql) }
    }

    @discardableResult
    private func execLocked(_ sql: String) -> Bool {
        guard let db else { return false }
        var errMsg: UnsafeMutablePointer<CChar>?
        let rc = sqlite3_exec(db, sql, nil, nil, &errMsg)
        if rc != SQLITE_OK {
            if let errMsg {
                NSLog("[SnapClip] SQLite exec error: %@", String(cString: errMsg))
                sqlite3_free(errMsg)
            }
            return false
        }
        return true
    }

    static func bindText(_ stmt: OpaquePointer?, index: Int32, value: String?) {
        if let value {
            sqlite3_bind_text(stmt, index, value, -1, SQLITE_TRANSIENT_DESTRUCTOR)
        } else {
            sqlite3_bind_null(stmt, index)
        }
    }

    static func columnText(_ stmt: OpaquePointer?, index: Int32) -> String {
        guard let cStr = sqlite3_column_text(stmt, index) else { return "" }
        return String(cString: cStr)
    }

    static func columnOptionalText(_ stmt: OpaquePointer?, index: Int32) -> String? {
        guard sqlite3_column_type(stmt, index) != SQLITE_NULL,
              let cStr = sqlite3_column_text(stmt, index) else { return nil }
        return String(cString: cStr)
    }
}
