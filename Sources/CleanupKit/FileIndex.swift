import Darwin
import Foundation
import SQLite3

/// A read-only snapshot plus a private temporary selection table.
/// Only the actor uses its connection. SQL text comes from enums and integer ids,
/// while all filenames, searches and categories are bound parameters.
public actor FileIndex {
    private nonisolated let queue = DispatchSerialQueue(label: "org.cleanupview.index", qos: .userInitiated)
    public nonisolated var unownedExecutor: UnownedSerialExecutor { queue.asUnownedSerialExecutor() }

    private let db: SnapshotConnection
    private let catalog: String
    private let folders: String
    private let hasLargeFileIndex: Bool
    private let hasRegions: Bool
    private let generation: String?
    private var cachedProfile: DiskProfile?
    private var cachedGroups: [IndexGroup]?
    private let columns = """
        n.id,n.name,d.path,n.folder,n.last,n.allocated,n.logical,n.files,n.modified,n.accessed,
        n.category,n.policy,n.reason,n.partial,EXISTS(SELECT 1 FROM chosen WHERE id=n.id)
        """

    init(_ scratch: ScanScratch, expectedGeneration: String? = nil) throws {
        generation = expectedGeneration
        let connection = try SnapshotConnection(scratch, expectedGeneration: expectedGeneration)
        let schema = connection.split ? "space" : "main"
        catalog = schema
        folders = connection.split ? "space.folders" : "main.nodes"
        hasLargeFileIndex = try !connection.rows(
            "SELECT 1 FROM main.sqlite_schema WHERE type='index' AND name='large_files' LIMIT 1"
        ) { $0.int(0) }.isEmpty
        hasRegions = try !connection.rows(
            "SELECT 1 FROM \(schema).sqlite_schema WHERE type='table' AND name='regions' LIMIT 1"
        ) { $0.int(0) }.isEmpty
        db = connection
        guard !connection.split || hasRegions else { throw InventoryError.damaged }
    }

    public func root() throws -> IndexedItem? {
        try db.rows("SELECT \(columns) FROM \(folders) n JOIN \(catalog).dirs d ON d.id=n.id WHERE n.parent=0 LIMIT 1") {
            Self.decode($0, root: true)
        }.first
    }

    public func diskProfile() throws -> DiskProfile {
        if let cachedProfile { return cachedProfile }
        guard db.split, let generation,
              let root = try db.rows("SELECT allocated,partial FROM space.folders WHERE id=1 AND parent=0", [],
                                     { ($0.int(0), $0.int(1) != 0) }).first else { throw InventoryError.damaged }
        var categories = [Int64: DiskProfile.Category]()
        try db.visit("SELECT id,name FROM space.folders WHERE parent=1") {
            categories[$0.int(0)] = .init(directory: $0.text(1))
        }

        // Each worker has its own ID interval. Include delegated subtrees and
        // root files once, using only the covering (parent, allocated) index.
        var sizes = DiskProfile.Histogram()
        try db.visit("""
            WITH ranges AS (
                SELECT id AS category,id AS lo,last AS hi FROM space.folders WHERE parent=1
                UNION ALL
                SELECT f.id,r.lo,r.hi FROM space.folders f JOIN space.regions r ON r.ancestor=f.id
                WHERE f.parent=1
                UNION ALL SELECT 1,1,1
            )
            SELECT r.category,n.allocated FROM ranges r CROSS JOIN main.nodes n
            WHERE n.parent BETWEEN r.lo AND r.hi AND n.allocated>0
            """) { row in
            try sizes.add(row.int(1), to: categories[row.int(0)] ?? .other)
        }
        guard sizes.bytes == root.0 else { throw InventoryError.damaged }
        let profile = DiskProfile(generation: generation, groups: sizes.groups, bytes: sizes.bytes, partial: root.1)
        cachedProfile = profile
        return profile
    }

    /// Follow actual parent links after a live scan finishes. A worker may
    /// have been in a different numbering interval than its parent.
    public func breadcrumb(to id: Int64) throws -> [IndexedItem] {
        guard id > 0 else { return [] }
        return try db.rows("""
            WITH RECURSIVE trail(key,level) AS (
                VALUES(\(id),0)
                UNION ALL SELECT n.parent,t.level+1 FROM trail t JOIN \(folders) n ON n.id=t.key
                WHERE t.level<161 AND n.folder=1 AND n.parent>0
            )
            SELECT \(columns) FROM trail t JOIN \(folders) n ON n.id=t.key JOIN \(catalog).dirs d ON d.id=n.id
            WHERE n.folder=1 ORDER BY t.level DESC
            """) { Self.decode($0, root: true) }
    }

    public func folderSnapshot() throws -> FolderSnapshot? {
        let root = try db.rows("""
            SELECT n.id,n.dev,n.inode,n.allocated,n.name,n.partial FROM \(folders) n WHERE parent=0 LIMIT 2
            """) { ($0.int(0),$0.int(1),$0.int(2),$0.int(3),$0.text(4),$0.int(5)) }
        guard root.count == 1, let top = root.first, top.5 == 0 else { return nil }
        let tables = db.split ? ["main.nodes", folders] : ["main.nodes"]
        let sources = tables.map {
            "SELECT name,dev,inode,allocated,id FROM \($0) WHERE parent=\(top.0)"
        }.joined(separator: " UNION ALL ")
        let entries = try db.rows("""
            \(sources) ORDER BY allocated DESC,id LIMIT 512
            """) { row in
            FolderSnapshot.Item(key: "\(row.int(1))/\(row.int(2))/\(row.text(0))",
                                bytes: row.int(3), name: row.text(0))
        }
        return FolderSnapshot(identity: "\(top.1)/\(top.2)/\(top.4)", items: entries, bytes: top.3, date: .now)
    }

    public func issues() throws -> [ScanIssue] {
        try db.rows("SELECT rowid,path,code FROM \(catalog).issues ORDER BY rowid LIMIT 128") {
            ScanIssue(id: $0.int(0), path: $0.text(1), code: Int32($0.int(2)))
        }
    }

    public func groups() throws -> [IndexGroup] {
        if let cachedGroups { return cachedGroups }
        let data = try db.rows("""
            SELECT g.category,g.allocated,g.available,g.files,g.eligible,
                   coalesce(selected.count,0),coalesce(selected.bytes,0)
            FROM \(catalog).summary g LEFT JOIN (
                SELECT category,count(*) AS count,sum(bytes) AS bytes FROM chosen GROUP BY category
            ) AS selected ON selected.category=g.category
            ORDER BY g.available DESC,g.allocated DESC,g.category
            """) { row in
            IndexGroup(id: row.text(0), total: row.int(1), available: row.int(2), files: Int(row.int(3)),
                       eligibleFiles: Int(row.int(4)), selectedFiles: Int(row.int(5)), selectedBytes: row.int(6))
        }
        cachedGroups = data
        return data
    }

    public func selection() throws -> SelectionTotal {
        try db.rows("SELECT count(*),coalesce(sum(bytes),0) FROM chosen") {
            SelectionTotal(count: Int($0.int(0)), bytes: $0.int(1))
        }.first ?? .empty
    }

    public func page(_ query: InventoryQuery) throws -> InventoryPage {
        try Task.checkCancellation()
        let indexedLarge = hasLargeFileIndex && query.mode == .largest && query.minimumBytes >= 10_000_000
        var ranges = ""
        var conditions: [String] = []
        var arguments: [String] = []
        let term = query.search.trimmingCharacters(in: .whitespacesAndNewlines)
        if query.mode == .selected {
            conditions.append("n.id IN (SELECT id FROM chosen)")
        } else {
            if let category = query.category {
                conditions.append("n.category=?")
                arguments.append(category)
            }
            if let folder = query.folder {
                if query.mode == .folder && term.isEmpty {
                    conditions.append("n.parent=\(folder.id)")
                } else if hasRegions && folder.id != 1 {
                    // A delegated subtree lives in a disjoint region. For the
                    // large-file index keep the size ordering and filter only
                    // matching rows. For general search perform one rowid
                    // range seek per region, never an unrelated subtree.
                    if indexedLarge {
                        conditions.append("""
                            ((n.id>\(folder.id) AND n.id<=\(folder.last)) OR
                             (n.id >> 32) IN (SELECT lo >> 32 FROM \(catalog).regions WHERE ancestor=\(folder.id)))
                            """)
                    } else {
                        ranges = """
                            (SELECT \(folder.id + 1) AS lo, \(folder.last) AS hi
                             UNION ALL SELECT lo,hi FROM \(catalog).regions WHERE ancestor=\(folder.id)) r
                            CROSS JOIN
                            """
                        conditions.append("n.id BETWEEN r.lo AND r.hi")
                    }
                } else {
                    conditions.append("n.id>\(folder.id) AND n.id<=\(folder.last)")
                }
            }
            if query.mode != .folder { conditions.append("n.folder=0") }
            switch query.mode {
            case .largest:
                // Keep the partial index predicate explicit so all larger thresholds
                // can use it without sorting millions of small files.
                if query.minimumBytes >= 10_000_000 { conditions.append("n.allocated>=10000000") }
                if query.minimumBytes != 10_000_000 {
                    conditions.append("n.allocated>=\(max(0,query.minimumBytes))")
                }
            case .old:
                let before = Int64(Date.now.timeIntervalSince1970) - Int64(min(36500,max(1,query.days))) * 86400
                conditions.append("n.modified>0 AND n.modified<\(before) AND n.accessed>0 AND n.accessed<\(before)")
            default: break
            }
            switch query.filter {
            case .all: break
            case .eligible: conditions.append("n.policy>0")
            case .suggested: conditions.append("n.policy=2")
            case .locked: conditions.append("n.policy=0")
            }
        }
        if !term.isEmpty {
            conditions.append("instr(lower(n.name),lower(?))>0")
            arguments.append(term)
        }
        let (key, order): (String, String) = switch query.sort {
        case .size: ("n.allocated", "n.allocated DESC")
        case .name: ("n.name", "n.name COLLATE NOCASE")
        case .recent: ("n.modified", "n.modified DESC")
        case .oldest: ("n.modified", "n.modified ASC")
        }
        let predicate = conditions.isEmpty ? "1" : conditions.joined(separator: " AND ")
        let limit = InventoryPage.pageSize
        let offset = max(0,min(query.page,Int.max / limit)) * limit
        // The source table identifies the row type in split mode. Selecting
        // n.folder here would turn both covering children-index seeks into
        // table reads. Fetch full records by primary key only for this page.
        let mixed = db.split && query.mode == .folder
        let tables = mixed ? ["main.nodes", folders] : ["main.nodes"]
        let index = indexedLarge ? "INDEXED BY large_files" : ""
        let keys = tables.enumerated().map { kind, table in
            "SELECT n.id,\(kind) AS source,\(key) FROM \(ranges) \(table) n \(index) WHERE \(predicate)"
        }.joined(separator: " UNION ALL ")
        let records = tables.enumerated().map { kind, table in
            """
            SELECT \(columns) FROM page
            CROSS JOIN \(table) n ON n.id=page.id
            CROSS JOIN \(catalog).dirs d ON d.id=n.parent
            \(mixed ? "WHERE page.source=\(kind)" : "")
            """
        }.joined(separator: " UNION ALL ")
        let items = try db.rows("""
            WITH page AS MATERIALIZED (
                \(keys) ORDER BY \(order),n.id LIMIT \(limit + 1) OFFSET \(offset)
            )
            \(records) ORDER BY \(order),n.id
            """, mixed ? arguments + arguments : arguments) { Self.decode($0) }
        return InventoryPage(items: Array(items.prefix(limit)), hasNext: items.count > limit)
    }

    public func set(_ ids: [Int64], selected: Bool) throws -> SelectionTotal {
        let list = Set(ids).map(String.init).joined(separator: ",")
        return try update("id IN (\(list))", [], selected)
    }

    public func setCategory(_ category: String, selected: Bool) throws -> SelectionTotal {
        try update("category=?", [category], selected)
    }

    public func resetSelection(suggested: Bool) throws -> SelectionTotal {
        cachedGroups = nil
        try db.command("DELETE FROM chosen")
        if suggested { return try update("policy=2", [], true) }
        return .empty
    }

    private func update(_ condition: String, _ arguments: [String], _ selected: Bool) throws -> SelectionTotal {
        cachedGroups = nil
        let keys = "FROM main.nodes WHERE folder=0 AND policy>0 AND \(condition)"
        let sql = selected
            ? "INSERT OR IGNORE INTO chosen SELECT id,allocated,category \(keys)"
            : "DELETE FROM chosen WHERE id IN (SELECT id \(keys))"
        try db.command(sql, arguments)
        return try selection()
    }

    /// Batches are delivered in stable id order. No array spanning all indexed files.
    public func candidates(after last: Int64, limit: Int = 512) throws -> [(Int64, MoveCandidate)] {
        try db.rows("""
            SELECT n.id,d.path,n.name,n.dev,n.inode,n.changed,n.nanos,n.allocated
            FROM chosen c CROSS JOIN main.nodes n ON n.id=c.id JOIN \(catalog).dirs d ON d.id=n.parent
            WHERE c.id>\(last) AND n.folder=0 AND n.policy>0 ORDER BY c.id LIMIT \(min(1024,max(1,limit)))
            """) { row in
            let url = URL(fileURLWithPath: row.text(1), isDirectory: true)
                .appendingPathComponent(row.text(2), isDirectory: false)
            return (row.int(0), MoveCandidate(url: url, device: UInt64(bitPattern: row.int(3)),
                inode: UInt64(bitPattern: row.int(4)), changedSeconds: row.int(5), changedNanos: row.int(6),
                allocatedBytes: row.int(7), kind: .file))
        }
    }

    private static func decode(_ row: InventoryRow, root: Bool = false) -> IndexedItem {
        let folder = row.int(3) != 0
        let directory = URL(fileURLWithPath: row.text(2), isDirectory: true)
        let url = root ? directory : directory.appendingPathComponent(row.text(1), isDirectory: folder)
        return IndexedItem(id: row.int(0), name: root ? (row.text(1).hasPrefix("/") ? url.lastPathComponent : row.text(1)) : row.text(1), url: url,
                           isFolder: folder, last: row.int(4), allocated: row.int(5), logical: row.int(6),
                           count: Int(row.int(7)), modified: Date(timeIntervalSince1970: Double(row.int(8))),
                           accessed: Date(timeIntervalSince1970: Double(row.int(9))), category: row.text(10),
                           policy: Int(row.int(11)), reason: row.text(12), partial: row.int(13) != 0,
                           picked: row.int(14) != 0)
    }
}

private struct InventoryRow {
    let statement: OpaquePointer
    func int(_ index: Int32) -> Int64 { sqlite3_column_int64(statement, index) }
    func text(_ index: Int32) -> String {
        sqlite3_column_text(statement, index).map { String(cString: $0) } ?? ""
    }
}

private final class SnapshotConnection {
    private let handle: OpaquePointer
    private let scratch: ScanScratch
    private(set) var split = false

    // Both inputs are completed, scan-private snapshots. Do not allow a
    // substituted path to turn ATTACH into an open of an unrelated file.
    private static func readOnlyURI(_ url: URL) throws -> String {
        let fd = open(url.path, O_RDONLY | O_NOFOLLOW_ANY | O_CLOEXEC | O_NONBLOCK)
        guard fd >= 0 else { throw InventoryError.damaged }
        defer { close(fd) }
        var info = stat()
        guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFREG,
              info.st_uid == geteuid(), info.st_nlink == 1 else { throw InventoryError.damaged }
        return url.absoluteString + "?mode=ro&immutable=1"
    }

    init(_ scratch: ScanScratch, expectedGeneration: String?) throws {
        self.scratch = scratch
        let uri = try Self.readOnlyURI(scratch.database)
        var db: OpaquePointer?
        let flags = SQLITE_OPEN_READONLY | SQLITE_OPEN_URI | SQLITE_OPEN_NOMUTEX | SQLITE_OPEN_NOFOLLOW
        guard sqlite3_open_v2(uri, &db, flags, nil) == SQLITE_OK, let db else {
            sqlite3_close(db)
            throw InventoryError.damaged
        }
        handle = db
        sqlite3_progress_handler(db, 4096, { _ in Task.isCancelled ? 1 : 0 }, nil)
        try command("PRAGMA trusted_schema=OFF")
        switch try rows("PRAGMA main.user_version", [], { $0.int(0) }).first {
        case 2 where expectedGeneration == nil: break
        case 3:
            let space = scratch.directory.appendingPathComponent("space.sqlite", isDirectory: false)
            try command("ATTACH DATABASE ? AS space", [try Self.readOnlyURI(space)])
            guard sqlite3_db_readonly(handle, "space") == 1,
                  try rows("PRAGMA space.user_version", [], { $0.int(0) }).first == 3 else {
                throw InventoryError.damaged
            }
            // Require a single matching, nonempty generation marker. An
            // interrupted or mixed pair must never become a selectable result.
            let check = expectedGeneration == nil ? "" : "AND m.token COLLATE BINARY=?"
            let stamps = try rows("""
                SELECT typeof(m.token)='text' AND typeof(s.token)='text'
                       AND length(m.token)>0 AND m.token COLLATE BINARY=s.token \(check)
                FROM main.stamp m CROSS JOIN space.stamp s LIMIT 2
                """, expectedGeneration.map { [$0] } ?? []) { $0.int(0) }
            guard stamps == [1] else { throw InventoryError.damaged }
            try command("PRAGMA space.cache_size=-2048")
            try command("PRAGMA space.mmap_size=0")
            split = true
        default: throw InventoryError.damaged
        }
        try command("PRAGMA cache_size=-3072")
        _ = try rows("PRAGMA mmap_size=0") { $0.int(0) }
        try command("PRAGMA temp_store=FILE")
        try command("PRAGMA temp.cache_size=-2048")
        try command("PRAGMA temp.cache_spill=512")
        try command("CREATE TEMP TABLE chosen(id INTEGER PRIMARY KEY,bytes INTEGER,category TEXT)")
        if !split {
            try command("INSERT INTO chosen SELECT id,allocated,category FROM main.nodes WHERE picked=1 AND policy=2 AND folder=0")
        }
    }
    deinit { sqlite3_close(handle) }

    func command(_ sql: String, _ arguments: [String] = []) throws {
        _ = try rows(sql, arguments) { _ in () }
    }
    func rows<T>(_ sql: String, _ arguments: [String] = [], _ transform: (InventoryRow) -> T) throws -> [T] {
        var result = [T]()
        try visit(sql, arguments) { result.append(transform($0)) }
        return result
    }
    func visit(_ sql: String, _ arguments: [String] = [], _ body: (InventoryRow) throws -> Void) throws {
        var raw: OpaquePointer?
        guard sqlite3_prepare_v2(handle, sql, -1, &raw, nil) == SQLITE_OK, let statement = raw else {
            throw InventoryError.damaged
        }
        defer { sqlite3_finalize(statement) }
        for (index, value) in arguments.enumerated() {
            let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
            guard sqlite3_bind_text(statement, Int32(index + 1), value, -1, transient) == SQLITE_OK else {
                throw InventoryError.damaged
            }
        }
        while true {
            switch sqlite3_step(statement) {
            case SQLITE_ROW: try body(InventoryRow(statement: statement))
            case SQLITE_DONE: return
            case SQLITE_INTERRUPT: throw CancellationError()
            case SQLITE_FULL: throw InventoryError.space
            default: throw InventoryError.damaged
            }
        }
    }
}
