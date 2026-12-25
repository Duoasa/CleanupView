@testable import CleanupKit
import Foundation
import SQLite3
import Testing

/// A compact, independent reader fixture. These rows are never used to move files.
@Suite struct SplitIndexTests {
    private func write(_ url: URL, _ sql: String) throws {
        var db: OpaquePointer?
        defer { sqlite3_close(db) }
        let flags = SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE | SQLITE_OPEN_NOFOLLOW
        try #require(sqlite3_open_v2(url.path, &db, flags, nil) == SQLITE_OK)
        try #require(sqlite3_exec(db, sql, nil, nil, nil) == SQLITE_OK)
    }

    private func pair(_ scratch: ScanScratch) throws {
        for (kind, table) in ["nodes", "folders"].enumerated() {
            let file = kind == 0 ? scratch.database : scratch.directory.appendingPathComponent("space.sqlite")
            try write(file, """
                PRAGMA user_version=3;
                CREATE TABLE stamp(token TEXT);
                INSERT INTO stamp VALUES ('fixture');
                CREATE TABLE \(table)(id INTEGER PRIMARY KEY,parent,name,folder,last,allocated,logical,files,
                    modified,accessed,dev,inode,changed,nanos,category,policy,reason,partial,picked);
                CREATE INDEX children ON \(table)(parent,allocated DESC);
                WITH RECURSIVE items(i) AS (
                    VALUES(2) UNION ALL SELECT i+1 FROM items WHERE i<244
                )
                INSERT INTO \(table) SELECT i,1,printf('Item-%03d',i),\(kind),i,100,100,1,
                    i,i,42,i,100,0,'files',\(kind == 0 ? 2 : 0),'manual',0,1
                FROM items WHERE i % 2 = \(kind);
                """)
        }
        try write(scratch.directory.appendingPathComponent("space.sqlite"), """
            INSERT INTO folders VALUES(1,0,'/Test',1,244,24300,24300,243,
                0,0,42,1,0,0,'files',0,'protected',0,0);
            CREATE TABLE dirs(id INTEGER PRIMARY KEY,path);
            CREATE TABLE regions(ancestor,lo,hi,PRIMARY KEY(ancestor,lo));
            INSERT INTO dirs SELECT id,CASE WHEN id=1 THEN name ELSE '/Test/'||name END FROM folders;
            CREATE TABLE summary(category,allocated,available,files,eligible);
            INSERT INTO summary VALUES ('files',24300,12200,243,122);
            CREATE TABLE issues(path,code);
            """)
    }

    @Test func mergedPageBoundarySortSearchAndSelection() async throws {
        let base = FileManager.default.temporaryDirectory.appendingPathComponent("CV-?#% ' \(UUID())", isDirectory: true)
        try FileManager.default.createDirectory(at: base, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: base) }
        let scratch = try ScanScratch(temporaryDirectory: base)
        try pair(scratch)
        let index = try FileIndex(scratch, expectedGeneration: "fixture")
        let root = try #require(try await index.root())
        #expect(try await index.folderSnapshot()?.items.count == 243)
        #expect(try await index.selection() == .empty)
        let expected = Array(Int64(2)...244)
        var q = InventoryQuery()
        q.folder = root
        for order in InventoryQuery.Ordering.allCases {
            q.sort = order
            var ids: [Int64] = []
            for page in 0...2 {
                q.page = page
                let rows = try await index.page(q)
                #expect(rows.hasNext == (page < 2))
                ids += rows.items.map(\.id)
            }
            #expect(ids == (order == .recent ? Array(expected.reversed()) : expected))
        }
        q.page = 0
        q.search = "item-24"
        q.category = "files"
        q.sort = .name
        #expect(try await index.page(q).items.map(\.id) == [240,241,242,243,244])
        q.filter = .locked
        #expect(try await index.page(q).items.map(\.id) == [241,243])
        #expect(try await index.set([241,242], selected: true).count == 1)
        #expect(try await index.groups().first?.selectedFiles == 1)
        #expect(try await index.candidates(after: 0).first?.1.url.path == "/Test/Item-242")
        q.mode = .selected
        #expect(try await index.page(q).items.map(\.id) == [242])
        #expect(try await FileIndex(scratch).selection() == .empty)
    }

    @Test func incompleteOrMismatchedSnapshotsCannotBeOpened() throws {
        let old = try ScanScratch()
        try pair(old)
        do {
            _ = try FileIndex(old, expectedGeneration: "newer")
            Issue.record("Accepted an outdated generation")
        } catch InventoryError.damaged {}
        for change in ["UPDATE stamp SET token='different'", "DELETE FROM stamp",
                       "INSERT INTO stamp VALUES ('fixture')", "PRAGMA user_version=2", "DROP TABLE regions"] {
            let scratch = try ScanScratch()
            try pair(scratch)
            try write(scratch.directory.appendingPathComponent("space.sqlite"), change)
            do {
                _ = try FileIndex(scratch)
                Issue.record("Accepted a mismatched pair")
            } catch InventoryError.damaged {}
        }
    }

    @Test func attachmentRequiresAnIndependentRegularFile() throws {
        let manager = FileManager.default
        let scratch = try ScanScratch()
        try pair(scratch)
        let space = scratch.directory.appendingPathComponent("space.sqlite")
        let alternate = scratch.directory.appendingPathComponent("alternate.sqlite")
        try manager.moveItem(at: space, to: alternate)
        defer { try? manager.removeItem(at: alternate) }
        for link in ["missing", "symbolic", "hard"] {
            if link == "symbolic" { try manager.createSymbolicLink(at: space, withDestinationURL: alternate) }
            if link == "hard" { try manager.linkItem(at: alternate, to: space) }
            do {
                _ = try FileIndex(scratch)
                Issue.record("Accepted \(link) space snapshot")
            } catch InventoryError.damaged {}
            if link != "missing" { try manager.removeItem(at: space) }
        }
    }
}
