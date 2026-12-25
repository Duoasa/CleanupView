import Darwin
import Foundation
import Testing
@testable import CleanupKit

@Suite struct DeltaPerformanceTests {
    // Compare every generation with the same directories enumerated from
    // scratch. Do not set a wall-clock threshold on a shared test machine.
    @Test func wideParentsKeepCorrectSumsWhenContributionsCancel() async throws {
        let files = FileManager.default
        let temp = try #require(realpath(files.temporaryDirectory.path, nil))
        defer { free(temp) }
        let base = URL(fileURLWithPath: String(cString: temp), isDirectory: true)
            .appendingPathComponent("CV-Rollup-\(UUID())", isDirectory: true)
        let root = base.appendingPathComponent("Disk", isDirectory: true)
        let home = root.appendingPathComponent("Users/Tester", isDirectory: true)
        let cache = base.appendingPathComponent("Cache", isDirectory: true)
        try files.createDirectory(at: cache, withIntermediateDirectories: true,
                                  attributes: [.posixPermissions: 0o700])
        defer { try? files.removeItem(at: base) }
        let path = ProcessInfo.processInfo.environment["CLEANUPVIEW_TEST_ENGINE"]
            ?? URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
                .deletingLastPathComponent().appendingPathComponent("Engine/target/release/cleanup-scan").path
        let engine = ScanEngine(tool: URL(fileURLWithPath: path), cacheRoot: cache)
        let plan = StartupDisk(root: root, home: home).plan()

        func read(full: Bool = false) async throws -> (ScanPulse, [String: Int64]) {
            for try await event in engine.scan(plan, forceFull: full) {
                guard case .ready(let pulse, let index) = event else { continue }
                #expect(pulse.persisted == true && pulse.incremental == !full)
                var query = InventoryQuery()
                query.folder = try await index.root()
                query.mode = .files
                let rows = try await index.page(query).items
                let sizes = Dictionary(uniqueKeysWithValues: rows.map { ($0.url.path, $0.logical) })
                #expect(sizes.count == pulse.totals.files)
                #expect(sizes.values.reduce(0, +) == pulse.totals.logical)
                return (pulse, sizes)
            }
            throw InventoryError.invalid
        }

        let folders = (0..<64).map { home.appendingPathComponent("Documents/Branch-\($0)", isDirectory: true) }
        for (n, folder) in folders.enumerated() {
            try files.createDirectory(at: folder, withIntermediateDirectories: true)
            try Data(repeating: 4, count: n + 1).write(to: folder.appendingPathComponent("item"))
        }
        let (initial, _) = try await read(full: true)
        // Same total for their parent, different contributions in each child.
        for i in [0, 63] {
            try Data(repeating: 2, count: 64 - i).write(to: folders[i].appendingPathComponent("item"))
        }
        let (swapped, snapshot) = try await read()
        #expect(swapped.refreshed == 2 && swapped.totals == initial.totals)
        #expect(snapshot[folders[0].appendingPathComponent("item").path] == 64)

        let moved = folders[1].appendingPathComponent("Nested", isDirectory: true)
        try files.moveItem(at: folders[0], to: moved)
        try files.removeItem(at: folders[63].appendingPathComponent("item"))
        let (empty, _) = try await read()
        #expect(empty.totals.files == 63)
        try Data(repeating: 3, count: 32768).write(to: folders[63].appendingPathComponent("restored"))
        try files.removeItem(at: folders[1])
        let (edited, incremental) = try await read()
        let (rebuilt, fresh) = try await read(full: true)
        #expect(edited.totals == rebuilt.totals)
        #expect(edited.directories == rebuilt.directories)
        #expect(incremental == fresh && fresh.count == 62)
    }
}
