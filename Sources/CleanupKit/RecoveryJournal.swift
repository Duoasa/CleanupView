import Darwin
import Foundation
import SQLite3

/// The journal stores only explicitly requested moves. Both batch queries and
/// receipt replay use fixed-size pages, regardless of the number of past files.
final class RecoveryJournal {
    private let connection: OpaquePointer
    private let lock: Int32

    init(folder: URL) throws {
        let fd = try Self.lockDirectory(folder)
        do {
            let path = folder.appendingPathComponent("moves-v1.sqlite").path
            let file = openat(fd, "moves-v1.sqlite", O_NOFOLLOW_ANY | O_RDWR | O_CREAT | O_NONBLOCK | O_CLOEXEC, 0o600)
            guard file >= 0 else { throw RecoveryIssue.journal }
            defer { close(file) }
            var attributes = stat()
            guard fstat(file, &attributes) == 0, attributes.st_mode & S_IFMT == S_IFREG,
                  attributes.st_mode & 0o077 == 0, attributes.st_uid == getuid(), attributes.st_nlink == 1
            else { throw RecoveryIssue.journal }

            var db: OpaquePointer?
            let flags = SQLITE_OPEN_READWRITE | SQLITE_OPEN_NOFOLLOW | SQLITE_OPEN_NOMUTEX
            guard sqlite3_open_v2(path, &db, flags, nil) == SQLITE_OK, let db else {
                sqlite3_close(db)
                throw RecoveryIssue.journal
            }
            connection = db
            lock = fd
        } catch {
            flock(fd, LOCK_UN)
            close(fd)
            throw error
        }
        try exec("""
            PRAGMA trusted_schema=OFF;
            PRAGMA cache_size=-1024;
            PRAGMA synchronous=FULL;
            CREATE TABLE IF NOT EXISTS batches(id TEXT PRIMARY KEY, title TEXT, started REAL);
            CREATE INDEX IF NOT EXISTS by_date ON batches(started DESC);
            CREATE TABLE IF NOT EXISTS entries(
              id INTEGER PRIMARY KEY, batch TEXT NOT NULL, path TEXT NOT NULL, bytes INTEGER NOT NULL,
              status INTEGER NOT NULL, note TEXT NOT NULL, receipt BLOB
            );
            CREATE INDEX IF NOT EXISTS by_batch ON entries(batch,id);
            CREATE INDEX IF NOT EXISTS by_state ON entries(batch,status,id);
            """)
    }

    deinit {
        sqlite3_close(connection)
        // A concurrent process spawn or descriptor inspection can keep
        // the file description alive briefly after close. End the lock
        // explicitly once the last journal operation is complete.
        flock(lock, LOCK_UN)
        close(lock)
    }

    private static func lockDirectory(_ folder: URL) throws -> Int32 {
        guard folder.isFileURL, folder.path.hasPrefix("/"), !folder.path.contains("\0"),
              !folder.pathComponents.contains(".."), folder.pathComponents.count >= 3
        else { throw RecoveryIssue.journal }
        let flags = O_NOFOLLOW_ANY | O_DIRECTORY | O_CLOEXEC | O_RDONLY
        var current = open("/", flags)
        guard current >= 0 else { throw RecoveryIssue.journal }
        do {
            for part in folder.pathComponents.dropFirst() {
                var next = openat(current, part, flags)
                if next < 0 && errno == ENOENT {
                    guard mkdirat(current, part, 0o700) == 0 || errno == EEXIST else { throw RecoveryIssue.journal }
                    next = openat(current, part, flags)
                }
                guard next >= 0 else { throw RecoveryIssue.journal }
                close(current)
                current = next
            }
            var info = stat()
            guard fstat(current, &info) == 0, info.st_uid == getuid(), info.st_mode & 0o077 == 0
            else { throw RecoveryIssue.journal }
            guard flock(current, LOCK_EX | LOCK_NB) == 0 else { throw RecoveryIssue.inUse }
            return current
        } catch {
            close(current)
            throw error
        }
    }

    func plan(_ block: ArraySlice<MoveCandidate>, batch: UUID, title: String) throws -> [Int64] {
        var ids: [Int64] = []
        try transaction {
            if block.startIndex == 0 {
                try statement("INSERT INTO batches(id,title,started) VALUES(?,?,?) ON CONFLICT(id) DO NOTHING") { sql in
                    try sql.bind(batch.uuidString, 1)
                    try sql.bind(title, 2)
                    try check(sqlite3_bind_double(sql, 3, Date().timeIntervalSince1970))
                    try sql.finishRow()
                }
            }
            try statement("INSERT INTO entries(batch,path,bytes,status,note) VALUES(?,?,?,0,?)") { sql in
                try sql.bind(batch.uuidString, 1)
                try sql.bind("未记录完成状态，请在访达中核对。", 4)
                for item in block {
                    try sql.bind(item.url.path.replacingOccurrences(of: "\0", with: "�"), 2)
                    try sql.bind(max(0, item.allocatedBytes), 3)
                    try sql.finishRow()
                    ids.append(sqlite3_last_insert_rowid(connection))
                }
            }
        }
        return ids
    }

    func finish(_ results: [RecoveryResult]) throws {
        try transaction {
            let encoder = JSONEncoder()
            try statement("UPDATE entries SET status=?,note=?,receipt=? WHERE id=?") { sql in
                for result in results {
                    try sql.bind(Int64(result.status.rawValue), 1)
                    try sql.bind(result.note, 2)
                    if let receipt = result.receipt {
                        let data = try encoder.encode(receipt)
                        try data.withUnsafeBytes { raw in
                            try check(sqlite3_bind_blob(sql, 3, raw.baseAddress, Int32(raw.count), copyBytes))
                        }
                    } else {
                        try check(sqlite3_bind_null(sql, 3))
                    }
                    try sql.bind(result.id, 4)
                    try sql.finishRow()
                    guard sqlite3_changes(connection) == 1 else { throw RecoveryIssue.journal }
                }
            }
        }
    }

    func batches(offset: Int, limit: Int) throws -> [RecoveryBatch] {
        // The covering index answers each count directly. Grouping a joined
        // page instead creates a temporary B-tree for every file in the page.
        try statement("""
            SELECT b.id,title,started,
                (SELECT count(*) FROM entries WHERE batch=b.id AND status=1),
                (SELECT count(*) FROM entries WHERE batch=b.id AND status=2),
                (SELECT count(*) FROM entries WHERE batch=b.id AND status=3),
                (SELECT count(*) FROM entries WHERE batch=b.id AND status=0)
            FROM batches b ORDER BY started DESC LIMIT ? OFFSET ?
            """) { sql in
            try sql.page(offset: offset, limit: limit)
            return try sql.rows {
                guard let id = UUID(uuidString: sql.text(0)) else { throw RecoveryIssue.journal }
                let moved = sql.number(3), skipped = sql.number(4), restored = sql.number(5), uncertain = sql.number(6)
                return RecoveryBatch(id: id, title: sql.text(1), date: Date(timeIntervalSince1970: sqlite3_column_double(sql, 2)),
                                     total: moved + skipped + restored + uncertain, moved: moved, skipped: skipped,
                                     restored: restored, uncertain: uncertain)
            }
        }
    }

    func entries(_ batch: UUID, offset: Int, limit: Int) throws -> [RecoveryEntry] {
        try statement("SELECT id,path,bytes,status,note FROM entries WHERE batch=?3 ORDER BY id LIMIT ?1 OFFSET ?2") { sql in
            try sql.page(offset: offset, limit: limit)
            try sql.bind(batch.uuidString, 3)
            return try sql.rows { try sql.entry() }
        }
    }

    func pending(_ batch: UUID, itemID: Int64?, after: Int64, limit: Int) throws -> [(RecoveryEntry, RecoveryReceipt)] {
        let query = """
            SELECT id,path,bytes,status,note,receipt FROM entries
            WHERE batch=? AND status=1 AND id\(itemID == nil ? ">" : "=")? ORDER BY id LIMIT ?
            """
        return try statement(query) { sql in
            try sql.bind(batch.uuidString, 1)
            try sql.bind(itemID ?? after, 2)
            try sql.bind(Int64(limit), 3)
            let decoder = JSONDecoder()
            return try sql.rows {
                let size = Int(sqlite3_column_bytes(sql, 5))
                guard size > 0, size < 64 * 1024, let raw = sqlite3_column_blob(sql, 5),
                      let ticket = try? decoder.decode(RecoveryReceipt.self, from: Data(bytes: raw, count: size))
                else { throw RecoveryIssue.journal }
                return (try sql.entry(), ticket)
            }
        }
    }

    private func exec(_ sql: String) throws {
        try check(sqlite3_exec(connection, sql, nil, nil, nil))
    }

    private func transaction(_ write: () throws -> Void) throws {
        try exec("BEGIN IMMEDIATE")
        do {
            try write()
            try exec("COMMIT")
        } catch {
            try? exec("ROLLBACK")
            throw error
        }
    }

    private func statement<T>(_ query: String, perform: (OpaquePointer) throws -> T) throws -> T {
        var sql: OpaquePointer?
        try check(sqlite3_prepare_v2(connection, query, -1, &sql, nil))
        guard let sql else { throw RecoveryIssue.journal }
        defer { sqlite3_finalize(sql) }
        return try perform(sql)
    }
}

private var copyBytes: sqlite3_destructor_type { unsafeBitCast(-1, to: sqlite3_destructor_type.self) }

private func check(_ code: Int32) throws {
    guard code == SQLITE_OK else { throw RecoveryIssue.journal }
}

private extension OpaquePointer {
    func finishRow() throws {
        guard sqlite3_step(self) == SQLITE_DONE else { throw RecoveryIssue.journal }
        try check(sqlite3_reset(self))
    }

    func bind(_ value: String, _ index: Int32) throws {
        try check(sqlite3_bind_text(self, index, value, -1, copyBytes))
    }

    func bind(_ value: Int64, _ index: Int32) throws {
        try check(sqlite3_bind_int64(self, index, value))
    }

    func page(offset: Int, limit: Int) throws {
        try bind(Int64(max(1, min(limit, 200))), 1)
        try bind(Int64(max(0, offset)), 2)
    }

    func number(_ index: Int32) -> Int { Int(sqlite3_column_int64(self, index)) }

    func text(_ index: Int32) -> String {
        sqlite3_column_text(self, index).map { String(cString: $0) } ?? ""
    }

    func rows<T>(_ row: () throws -> T) throws -> [T] {
        var result: [T] = []
        while true {
            switch sqlite3_step(self) {
            case SQLITE_ROW: result.append(try row())
            case SQLITE_DONE: return result
            default: throw RecoveryIssue.journal
            }
        }
    }

    func entry() throws -> RecoveryEntry {
        guard let status = RecoveryEntry.Status(rawValue: number(3)) else { throw RecoveryIssue.journal }
        let path = text(1)
        guard path.hasPrefix("/") else { throw RecoveryIssue.journal }
        return RecoveryEntry(id: sqlite3_column_int64(self, 0), original: URL(fileURLWithPath: path, isDirectory: false),
                             bytes: sqlite3_column_int64(self, 2), status: status, note: text(4))
    }
}
