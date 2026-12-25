import Foundation
import Testing
@testable import CleanupKit

private final class Sandbox {
    let root: URL
    let tool: URL
    let owner: Sandbox?
    init(parent: Sandbox? = nil) throws {
        owner = parent
        let pointer = try #require(realpath(FileManager.default.temporaryDirectory.path, nil))
        defer { free(pointer) }
        root = (parent?.root ?? URL(fileURLWithPath: String(cString: pointer), isDirectory: true))
            .appendingPathComponent("CV-\(UUID())", isDirectory: true)
        let path = ProcessInfo.processInfo.environment["CLEANUPVIEW_TEST_ENGINE"]
            ?? URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
                .deletingLastPathComponent().appendingPathComponent("Engine/target/release/cleanup-scan").path
        tool = URL(fileURLWithPath: path, isDirectory: false)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
    }

    deinit {
        try? FileManager.default.removeItem(at: root)
    }

    @discardableResult func file(_ path: String, size: Int = 4096, days: Int = 45) throws -> URL {
        let url = root.appendingPathComponent(path, isDirectory: false)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(repeating: 100, count: size).write(to: url, options: .withoutOverwriting)
        let time = time_t(Date().timeIntervalSince1970) - days * 86400
        let times = [timeval(tv_sec: time, tv_usec: 0), timeval(tv_sec: time, tv_usec: 0)]
        try #require(utimes(url.path, times) == 0)
        return url
    }

    func read(_ plan: ScanPlan? = nil) async throws -> (ScanPulse, FileIndex) {
        let engine = ScanEngine(tool: tool)
        var output: (ScanPulse,FileIndex)?
        for try await event in engine.scan(plan ?? ScanPlan(roots: [ScanRoot(root,.analysis)])) {
            switch event {
            case .progress(let pulse): #expect(!pulse.completed)
            case .ready(let pulse, let index): output = (pulse,index)
            }
        }
        return try #require(output)
    }
}

@Suite struct InventoryTests {
    @Test func pagesNavigationSearchAndReadOnlySnapshot() async throws {
        let env = try Sandbox()
        for n in 0..<204 { try env.file("Images/Photo-\(n).png", size: n * 20 + 1, days: 390) }
        try env.file("中文 空格/'100%_ ?#🧹.txt", size: 40960)
        let (pulse, index) = try await env.read()
        #expect(pulse.totals.files == 205)
        #expect(pulse.directories == 3)
        #expect(!pulse.partial)
        let root = try #require(try await index.root())
        #expect(root.url == env.root)
        #expect(root.count == 205)
        #expect(root.allocated == pulse.totals.allocated)
        var query = InventoryQuery()
        query.folder = root
        let page = try await index.page(query)
        #expect(page.items.count == 2)
        let pictures = try #require(page.items.first)
        #expect(pictures.name == "Images")
        query.folder = pictures
        let first = try await index.page(query)
        query.page = 1
        let second = try await index.page(query)
        query.page = 2
        let third = try await index.page(query)
        #expect(first.hasNext && second.hasNext && !third.hasNext)
        #expect(Set((first.items + second.items + third.items).map(\.id)).count == 204)
        #expect(try await index.set([first.items[0].id, pictures.id], selected: true).count == 1)
        query = InventoryQuery()
        query.folder = root
        query.search = "'100%_ ?#"
        let special = try #require(try await index.page(query).items.first)
        #expect(special.name == "'100%_ ?#🧹.txt")
        #expect(try await index.set([special.id], selected: true).count == 2)
        query.mode = .selected
        query.search = ""
        #expect(try await index.page(query).items.count == 2)
        let block = try await index.candidates(after: 0, limit: 1)
        #expect(block.count == 1)
        let rest = try await index.candidates(after: block[0].0)
        #expect(rest.count == 1)
        #expect(Set([block[0].1.url,rest[0].1.url]).contains(special.url))
        query.mode = .old
        #expect(try await index.page(query).items.count == 100)
        query.mode = .largest
        query.minimumBytes = 8192
        #expect(try await index.page(query).items.map(\.name) == [special.name])
        #expect(try await index.resetSelection(suggested: false) == .empty)
    }

    @Test func smartScopeAndExclusions() async throws {
        let env = try Sandbox()
        try env.file("Library/Logs/A/old.log")
        try env.file("Library/Logs/A/today.log", days: 0)
        try env.file("Library/Caches/Idle/old.cache")
        try env.file("Library/Caches/Active/old.cache")
        try env.file("Library/Caches/A/key.pem")
        try env.file("Library/Caches/A/Service Worker/CacheStorage/file")
        try env.file("Library/Caches/A/database.sqlite")
        let pin = try env.file("Library/Caches/A/ignore.cache")
        try env.file("Library/Caches/A/Approved/Work.tmp")
        try env.file("Library/Caches/A/preview.mp4")
        try env.file("Downloads/Disk.dmg")
        try env.file("Downloads/New.pkg", days: 3)
        try env.file("Desktop/Archive.zip")
        try env.file(".codex/cache/data.bin")
        try env.file(".codex/sessions/last.log")
        try env.file(".ollama/models/blob")
        try env.file("Code/.build/test.tmp")
        try env.file("Code/Main.swift")
        let plan = ScanPlan.smart(areas: [.apps,.logs,.installers,.agents,.separate],
                                  projects: [env.root.appendingPathComponent("Code")],
                                  pins: [pin.path], active: ["Active"], home: env.root)
        let (pulse,index) = try await env.read(plan)
        #expect(!pulse.partial)
        #expect(pulse.totals.files == 15)
        #expect(try await index.selection().count == 2)
        let groups = try await index.groups()
        #expect(groups.reduce(0) { $0 + $1.eligibleFiles } == 4)
        #expect(groups.first(where: { $0.id == "installers" })?.eligibleFiles == 1)
        for group in groups { _ = try await index.setCategory(group.id, selected: true) }
        let files = try await index.candidates(after: 0)
        #expect(Set(files.map { $0.1.url.lastPathComponent }) == ["old.cache","old.log","Disk.dmg","data.bin"])
        #expect(try await index.resetSelection(suggested: true).count == 2)
    }

    @Test func linksSparseFilesAndUnreadableRoots() async throws {
        let env = try Sandbox()
        let a = try env.file("Folder/alias")
        try FileManager.default.linkItem(at: a, to: env.root.appendingPathComponent("alias2"))
        try FileManager.default.createSymbolicLink(at: env.root.appendingPathComponent("loop"), withDestinationURL: env.root)
        let sparse = try env.file("Sparse")
        let fd = try FileHandle(forWritingTo: sparse)
        try fd.truncate(atOffset: 2_000_000_000)
        try fd.close()
        let (pulse,index) = try await env.read(ScanPlan(roots: [ScanRoot(env.root,.analysis),
            ScanRoot(env.root.appending(path: "Missing"),.analysis),ScanRoot(env.root,.analysis)]))
        #expect(pulse.partial)
        #expect(pulse.totals.files == 2)
        #expect(pulse.totals.logical == 2_000_004_096)
        #expect(pulse.totals.allocated < pulse.totals.logical)
        #expect(pulse.links == 1 && pulse.duplicates == 2)
        #expect(try await index.issues().count == 1)
        #expect(try await index.setCategory("files", selected: true).count == 1)
        #expect(try await index.candidates(after: 0).first?.1.url == sparse)
    }

    @Test func identityMutationAndRestore() async throws {
        let env = try Sandbox()
        let a = try env.file("Documents/mutating.txt")
        let b = try env.file("Documents/safe.txt")
        let (_,index) = try await env.read()
        _ = try await index.setCategory("files", selected: true)
        let items = try await index.candidates(after: 0).map { $0.1 }
        try Data([7,8,9]).write(to: a, options: .atomic)
        let box = env.root.appendingPathComponent("MockTrash", isDirectory: true)
        try FileManager.default.createDirectory(at: box, withIntermediateDirectories: false)
        let store = RecoveryStore(history: env.root.appendingPathComponent("History"), home: env.root,
                                  trashDirectory: box) { item in
            let result = box.appendingPathComponent(item.lastPathComponent, isDirectory: false)
            try FileManager.default.moveItem(at: item, to: result)
            return result
        }
        let result = try await store.move(items, title: "Test", protectedPaths: [])
        #expect(result.moved == 1)
        #expect(result.skipped == 1)
        #expect(try Data(contentsOf: a) == Data([7,8,9]))
        #expect(!FileManager.default.fileExists(atPath: b.path))
        let batch = try #require(try await store.history().first)
        _ = try await store.restore(batch.id)
        #expect(FileManager.default.fileExists(atPath: b.path))
    }
}

@Test func mapFitsAndDoesNotCountEmptyFiles() {
    let bytes: [Int64] = [0,90,60,40,10,5,2,1,0]
    let bounds = CGRect(x:0,y:0,width:744,height:418)
    let layout = SpaceMap.tiles(bytes: bytes, size: bounds.size)
    #expect(layout.count == 7)
    for i in layout.indices {
        let rect = layout[i].rect
        #expect(bounds.insetBy(dx: -0.01,dy: -0.01).contains(rect))
        let ratio = rect.width * rect.height / (bounds.width * bounds.height)
        #expect(abs(ratio - Double(bytes[layout[i].id]) / 208) < 0.0001)
        for j in layout.indices where j > i {
            #expect(!rect.insetBy(dx: 0.01,dy: 0.01).intersects(layout[j].rect))
        }
    }
}

extension InventoryTests {
    @Test func unselectedCacheCategoriesAreNeverAdded() async throws {
        let env = try Sandbox()
        for app in ["Other", "com.google.Chrome", "com.openai.codex", "Homebrew"] {
            try env.file("Library/Caches/\(app)/chunk.tmp")
        }
        let expected: [(SmartArea, String)] = [(.browser,"browser"), (.apps,"cache"),
                                               (.agents,"agent"), (.development,"developer")]
        for (area, category) in expected {
            let plan = ScanPlan.smart(areas: [area], projects: [], pins: [], active: [], home: env.root)
            let (pulse, database) = try await env.read(plan)
            #expect(pulse.totals.files == 1)
            #expect(try await database.groups().map(\.id) == [category])
        }
    }

    @Test func indexIsRemovedAfterDiscardAndErrorsAreNotAnEmptyScan() async throws {
        let env = try Sandbox()
        func createAndReleaseTemporaryIndex() throws -> URL {
            let location = try ScanScratch()
            let file = location.database
            for suffix in ["", "-journal", "-wal", "-shm"] {
                try Data([1]).write(to: URL(fileURLWithPath: file.path + suffix), options: .withoutOverwriting)
            }
            #expect(FileManager.default.fileExists(atPath: file.path))
            withExtendedLifetime(location) {}
            return file
        }
        let file = try createAndReleaseTemporaryIndex()
        #expect(!FileManager.default.fileExists(atPath: file.path))
        #expect(!FileManager.default.fileExists(atPath: file.deletingLastPathComponent().path))
        let absent = env.root.appendingPathComponent("Missing")
        do {
            _ = try await env.read(ScanPlan(roots: [ScanRoot(absent, .analysis)]))
            Issue.record("Nonexistent root was reported as empty")
        } catch InventoryError.unavailable {}
        let (empty, index) = try await env.read()
        #expect(empty.totals.files == 0)
        #expect(try await index.root()?.count == 0)
    }

    @Test func earlyWorkerExitDuringRequestIsRecoverable() async throws {
        let env = try Sandbox()
        // This executable deliberately exits without consuming its input.
        let worker = ScanEngine(tool: URL(fileURLWithPath: "/usr/bin/true"))
        let plan = ScanPlan(roots: [ScanRoot(env.root, .analysis)],
                            pins: Array(repeating: env.root.path, count: 8_192))
        do {
            for try await _ in worker.scan(plan) { Issue.record("Worker emitted unexpected data") }
            Issue.record("A worker with no result was accepted")
        } catch InventoryError.interrupted {
        } catch InventoryError.invalid {}
        try env.file("After.txt")
        let (result, _) = try await env.read()
        #expect(result.totals.files == 1)
    }

    @Test func cancellationCannotPublishAPartialIndex() async throws {
        let env = try Sandbox()
        for i in 0..<2048 { try env.file("d/\(i).txt", size: 0) }
        let stream = ScanEngine(tool: env.tool).scan(ScanPlan(roots: [ScanRoot(env.root,.analysis)]))
        let task = Task {
            var first = false
            for try await event in stream {
                switch event {
                case .progress:
                    first = true
                    withUnsafeCurrentTask { $0?.cancel() }
                case .ready: return false
                }
            }
            return first
        }
        do { #expect(try await task.value) } catch is CancellationError {}
    }
}

extension InventoryTests {
    @Test func compareOnlyCompleteSameFolderResults() async throws {
        let env = try Sandbox()
        try env.file("Downloads/Project/.build/Object.o")
        try env.file("Downloads/Project/Installer.pkg")
        let (_, original) = try await env.read()
        let earlier = try #require(try await original.folderSnapshot())
        try env.file("Downloads/Project/More.dat",size: 16_384)
        let (_, latest) = try await env.read()
        let current = try #require(try await latest.folderSnapshot())
        let delta = try #require(current.changes(from: earlier))
        #expect(delta.total > 0 && delta.total == delta.byName["Downloads"])
        let project = env.root.appendingPathComponent("Downloads/Project")
        let (_, other) = try await env.read(ScanPlan(roots: [ScanRoot(project,.analysis)]))
        let different = try #require(try await other.folderSnapshot())
        #expect(different.changes(from: current) == nil)
        let (summary, scan) = try await env.read(.smart(areas: [.installers], projects: [project],
                                                       pins: [], active: [], home: env.root))
        #expect(summary.totals.files == 1)
        #expect(try await scan.groups().map(\.id) == ["projects"])
        #expect(try await scan.folderSnapshot() == nil)
    }
}

@Suite struct StartupInventoryTests {
    @Test func oneLogicalDiskAndOwnerOnlyReview() async throws {
        let env = try Sandbox()
        let home = env.root.appendingPathComponent("Users/Tester", isDirectory: true)
        let disk = StartupDisk(root: env.root, home: home)
        let mine = try env.file("Users/Tester/Documents/Volumes/新 文件 #1.mov", size: 10_010_000)
        let pinned = try env.file("Users/Tester/Downloads/keep.zip")
        let shared = try env.file("Users/Tester/Documents/hard-a")
        try FileManager.default.linkItem(at: shared, to: shared.deletingLastPathComponent().appendingPathComponent("hard-b"))
        try FileManager.default.createSymbolicLink(at: home.appendingPathComponent("linked"), withDestinationURL: env.root)
        let protected = [
            "Users/Tester/Library/cache.data", "Users/Tester/.hidden/lost.data",
            "Users/Other/Documents/other.data", "Users/Shared/project.data", "private/tmp/temp.data",
            "System/Applications/Tool.app/Contents/application", "Library/shared.bin",
            "Applications/App.app/Contents/main", "opt/homebrew/bin/brew",
            "usr/local/bin/command", "System/Volumes/Data/.extra/index"
        ]
        for name in protected { try env.file(name) }
        for name in ["Volumes/External/unwanted", "System/Volumes/VM/swapfile",
                     "System/Volumes/Data/Users/Tester/documents/alias", "System/Volumes/Data/Applications/alias",
                     "System/Volumes/Data/private/alias", "net/remote/smb", "dev/special"] {
            try env.file(name)
        }
        let plan = disk.plan(pins: [pinned.path])
        #expect(plan.roots.count == 1)
        #expect(plan.roots.first?.source == .startupDisk)
        let (pulse, index) = try await env.read(plan)
        #expect(pulse.completed && pulse.current == nil && !pulse.partial)
        #expect(pulse.totals.files == protected.count + 3)
        #expect(pulse.links == 1 && pulse.duplicates == 1 && pulse.omitted == 7)
        #expect(try await index.selection() == .empty)
        let root = try #require(try await index.root())
        #expect(root.url == env.root && root.count == pulse.totals.files)
        var query = InventoryQuery()
        query.folder = root
        let top = try await index.page(query).items
        #expect(Set(top.map(\.name)) == ["Users", "Applications", "Library", "System", "private", "usr", "opt", "System/Volumes/Data"])
        #expect(top.reduce(Int64(0)) { $0 + $1.allocated } == pulse.totals.allocated)
        let extra = try #require(top.first { $0.name == "System/Volumes/Data" })
        #expect(extra.url.path == env.root.path + "/System/Volumes/Data" && extra.count == 1)
        query.mode = .files
        let files = try await index.page(query).items
        #expect(files.count == pulse.totals.files)
        #expect(files.filter(\.selectable).map(\.url) == [mine])
        #expect(files.first { $0.url == pinned }?.reason == "pinned")
        #expect(files.filter { $0.reason == "shared" }.count == 1)
        #expect(try await index.set(files.map(\.id), selected: true).count == 1)
        let candidate = try #require(try await index.candidates(after: 0).first?.1)
        var st = stat()
        try #require(lstat(mine.path, &st) == 0)
        #expect(candidate.url == mine)
        #expect(candidate.device == UInt64(UInt32(bitPattern: st.st_dev)))
        #expect(candidate.inode == st.st_ino)
        #expect(candidate.changedSeconds == Int64(st.st_ctimespec.tv_sec))
        #expect(candidate.changedNanos == Int64(st.st_ctimespec.tv_nsec))
        #expect(candidate.allocatedBytes == st.st_blocks * 512)
        query.mode = .largest
        query.minimumBytes = 10_000_000
        #expect(try await index.page(query).items.map(\.url) == [mine])
        query.minimumBytes = 50_000_000
        #expect(try await index.page(query).items.isEmpty)
        query.minimumBytes = 10_000_000
        query.folder = extra
        #expect(try await index.page(query).items.isEmpty)

        let (regular, folder) = try await env.read(ScanPlan(roots: [ScanRoot(home, .analysis)], pins: [pinned.path]))
        let subtree = try #require(top.first { $0.name == "Users" })
        query = InventoryQuery()
        query.folder = subtree
        let tester = try #require(try await index.page(query).items.first { $0.url == home })
        #expect(tester.allocated == regular.totals.allocated && tester.logical == regular.totals.logical)
        query.folder = try await folder.root()
        query.mode = .files
        let mineOnly = try await folder.page(query).items.filter(\.selectable)
        _ = try await folder.set(mineOnly.map(\.id), selected: true)
        #expect(try await folder.candidates(after: 0).first?.1 == candidate)
    }

    @Test func invalidHomesAndPinnedAncestorsNeverUnlockDiskItems() async throws {
        let env = try Sandbox()
        try env.file("Users/Shared/public.txt")
        try env.file("Users/Tester/Documents/subdir/file.txt")
        try env.file("Applications/file.txt")
        for relative in ["Users/Shared", "Users/Tester/Documents", "Applications", "Users/Tester"] {
            let disk = StartupDisk(root: env.root, home: env.root.appendingPathComponent(relative, isDirectory: true))
            let pins = relative == "Users/Tester" ? [env.root.path + "/Users"] : []
            let (pulse, index) = try await env.read(disk.plan(pins: pins))
            #expect(pulse.totals.files == 3)
            #expect(try await index.setCategory("files", selected: true) == .empty)
        }
        let mixed = ScanPlan(roots: [ScanRoot(env.root, .startupDisk), ScanRoot(env.root, .analysis)])
        await #expect(throws: InventoryError.invalid) { _ = try await env.read(mixed) }
    }

    @Test func currentMacDefaultsToFilesystemRootWithoutReadingIt() throws {
        let plan = StartupDisk.current.plan()
        #expect(plan.roots.map(\.path) == ["/"])
        #expect(plan.roots.first?.source == .startupDisk)
        #expect(plan.home == FileManager.default.homeDirectoryForCurrentUser.path)
    }
}

extension StartupInventoryTests {
    @Test func closingAnActiveIndexDoesNotFollowDirectorySubstitution() throws {
        let scratch = try ScanScratch()
        let manager = FileManager.default
        let displaced = scratch.directory.appendingPathExtension("displaced")
        try Data([1]).write(to: scratch.database, options: .withoutOverwriting)
        try manager.moveItem(at: scratch.directory, to: displaced)
        defer { try? manager.removeItem(at: displaced) }
        try manager.createDirectory(at: scratch.directory, withIntermediateDirectories: false)
        defer { try? manager.removeItem(at: scratch.directory) }
        try Data([2]).write(to: scratch.database, options: .withoutOverwriting)
        scratch.discard()
        #expect(try Data(contentsOf: scratch.database) == Data([2]))
        #expect(!manager.fileExists(atPath: displaced.appendingPathComponent("inventory.sqlite").path))
    }
}

extension StartupInventoryTests {
    @Test func deniedFolderRemainsVisibleWithoutReportingItsContentsAsEmpty() async throws {
        guard geteuid() != 0 else { return }
        let env = try Sandbox()
        let home = env.root.appendingPathComponent("Users/Tester", isDirectory: true)
        try env.file("Users/Tester/Documents/file.txt")
        let restricted = try env.file("Library/private.data").deletingLastPathComponent()
        try #require(chmod(restricted.path, 0) == 0)
        defer { _ = chmod(restricted.path, 0o700) }
        let (pulse, index) = try await env.read(StartupDisk(root: env.root, home: home).plan())
        #expect(pulse.partial && pulse.totals.files == 1)
        var query = InventoryQuery()
        query.folder = try await index.root()
        let item = try #require(try await index.page(query).items.first { $0.name == "Library" })
        #expect(item.partial && item.isFolder && !item.selectable && !item.canBrowse)
        #expect(item.reason == "denied" && query.folder?.partial == true)
        #expect(try await index.issues().first?.path == restricted.path)
    }

    @Test func siblingBatchesPreserveCoverageAndDirectoryLimits() async throws {
        let env = try Sandbox()
        let home = env.root.appendingPathComponent("Users/Tester", isDirectory: true)
        for i in 0..<207 {
            try env.file("Users/Tester/Work/sub-\(i)/name-\(i).dat", size: 64 + i)
            try env.file("Users/Tester/Work/sub-\(i)/inside/second-\(i).txt", size: 0)
        }
        try env.file("System/Volumes/Data/usr/other/remainder")
        try env.file("System/Volumes/Data/System/Extra/item")
        let (pulse, index) = try await env.read(StartupDisk(root: env.root, home: home).plan())
        #expect(!pulse.partial && pulse.totals.files == 416)
        let (single, _) = try await env.read(ScanPlan(roots: [ScanRoot(home, .analysis)]))
        var query = InventoryQuery()
        query.folder = try await index.root()
        let users = try #require(try await index.page(query).items.first { $0.name == "Users" })
        #expect(users.count == single.totals.files && users.allocated == single.totals.allocated)
        #expect(users.logical == single.totals.logical)
        query.folder = users
        query.mode = .files
        var urls = Set<URL>()
        while true {
            let page = try await index.page(query)
            for item in page.items {
                #expect(item.selectable && FileManager.default.fileExists(atPath: item.url.path))
                urls.insert(item.url)
            }
            guard page.hasNext else { break }
            query.page += 1
        }
        #expect(urls.count == 414)
    }
}

extension StartupInventoryTests {
    @Test func interleavedBranchesKeepSearchOldFilesTopAndBreadcrumbsLocal() async throws {
        let env = try Sandbox()
        let home = env.root.appendingPathComponent("Users/Tester", isDirectory: true)
        let plan = StartupDisk(root: env.root, home: home).plan()
        let first = try env.file("Users/Tester/Work/Deep/needle-a.mov", size: 10_100_000, days: 500)
        let second = try env.file("Users/Tester/Work-near/Deep/needle-b.mov", size: 10_300_000, days: 500)
        let system = try env.file("System/Volumes/Data/.extra/needle-c.mov", size: 10_500_000, days: 500)
        try env.file("Users/Tester/Work/Deep/local.txt", size: 101)
        for i in 0..<54 {
            try env.file("Users/Tester/Work/bucket-\(i)/more/nested/file-\(i).txt")
            try env.file("Users/Tester/Work-near/bucket-\(i)/more/nested/file-\(i).txt")
        }
        let (pulse, index) = try await env.read(plan)
        #expect(pulse.totals.files == 112)
        let root = try #require(try await index.root())
        func child(_ name: String, in folder: IndexedItem) async throws -> IndexedItem {
            var q = InventoryQuery()
            q.folder = folder
            return try #require(try await index.page(q).items.first { $0.name == name })
        }
        let users = try await child("Users", in: root)
        let tester = try await child("Tester", in: users)
        let work = try await child("Work", in: tester)
        let near = try await child("Work-near", in: tester)
        let deep = try await child("Deep", in: work)
        let data = try await child("System/Volumes/Data", in: root)
        #expect(try await index.breadcrumb(to: deep.id).map(\.url) == [root, users, tester, work, deep].map(\.url))
        #expect(try await index.breadcrumb(to: data.id).map(\.name) == [root.name, "System/Volumes/Data"])
        #expect(try await index.breadcrumb(to: Int64.max).isEmpty)
        for (parent, wanted) in [(work, [first]), (near, [second]), (users, [second, first]), (data, [system])] {
            var q = InventoryQuery()
            q.folder = parent
            q.mode = .largest
            q.minimumBytes = 10_000_000
            #expect(try await index.page(q).items.map(\.url) == wanted)
            q.mode = .old
            #expect(try await index.page(q).items.map(\.url) == wanted)
            q.mode = .folder
            q.search = "NEEDLE"
            #expect(try await index.page(q).items.map(\.url) == wanted)
            q.mode = .files
            q.search = ""
            q.sort = .name
            var urls: [URL] = []
            var size: Int64 = 0
            while true {
                let page = try await index.page(q)
                urls += page.items.map(\.url)
                size += page.items.reduce(0) { $0 + $1.allocated }
                guard page.hasNext else { break }
                q.page += 1
            }
            #expect(urls.count == parent.count && Set(urls).count == parent.count)
            #expect(size == parent.allocated)
            #expect(urls.allSatisfy { $0.path.hasPrefix(parent.url.path + "/") })
        }
    }

    @Test func parallelHardLinksAreCountedOnceAndRemainProtected() async throws {
        let env = try Sandbox()
        let home = env.root.appendingPathComponent("Users/Tester", isDirectory: true)
        let plan = StartupDisk(root: env.root, home: home).plan()
        let target = try env.file("Users/Tester/Documents/original.txt")
        for path in ["Library", "Users/Tester/Downloads", "Users/Tester/Library/CloudStorage", "System/Volumes/Data/.extra"] {
            let url = env.root.appendingPathComponent(path, isDirectory: true)
            try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
            try FileManager.default.linkItem(at: target, to: url.appendingPathComponent("alias.txt"))
        }
        for _ in 0..<3 {
            let (pulse, index) = try await env.read(plan)
            #expect(pulse.duplicates == 4 && pulse.totals.files == 1 && pulse.totals.logical == 4096)
            var query = InventoryQuery()
            query.folder = try await index.root()
            query.mode = .files
            let files = try await index.page(query).items
            #expect(files.count == 1 && !files[0].selectable)
            #expect(try await index.set(files.map(\.id), selected: true) == .empty)
        }
    }

    @Test func interactiveCancellationCannotPublishOrReuseAnIncompleteInventory() async throws {
        let env = try Sandbox()
        let home = env.root.appendingPathComponent("Users/Tester", isDirectory: true)
        let plan = StartupDisk(root: env.root, home: home).plan()
        for i in 0..<2500 { try env.file("Users/Tester/Docs/\(i%50)/\(i).log", size: 0) }
        let focus = ScanFocus()
        let engine = ScanEngine(tool: env.tool)
        let task = Task {
            for try await event in engine.scan(plan, focus: focus) {
                switch event {
                case .progress(let pulse):
                    guard let frame = pulse.live else { continue }
                    focus.view(frame.id)
                    withUnsafeCurrentTask { $0?.cancel() }
                case .ready: return false
                }
            }
            return Task.isCancelled
        }
        do { #expect(try await task.value) } catch is CancellationError {}
        focus.view(Int64.max)
        let (pulse, index) = try await env.read(plan)
        #expect(pulse.totals.files == 2500 && pulse.completed)
        #expect(try await index.selection() == .empty)
    }
}

/// Each read starts a fresh worker and a fresh ScanEngine. Only the private
/// on-disk checkpoint can carry results from one generation to the next.
/// A common private parent keeps other suites' intentional directory storms
/// outside this fixture's FSEvents stream.
@Suite(.serialized) struct IncrementalTests {
    @Test func diskProfileUsesOnlyTheMatchingGenerationAndCountsFileBytesOnce() async throws {
        let env = try Sandbox(parent: Sandbox()), cache = try Sandbox(parent: env.owner)
        let disk = StartupDisk(root: env.root, home: env.root.appendingPathComponent("Users/Tester"))
        let engine = ScanEngine(tool: env.tool, cacheRoot: cache.root)
        #expect(await engine.lastDiskProfile(for: disk, pins: []) == nil)
        try env.file("Users/Tester/Documents/small", size: 4096)
        try env.file("Users/Tester/Documents/large", size: 262144)
        try env.file("Applications/A.app/Contents/MacOS/A", size: 16384)
        try env.file("System/Library/example", size: 8192)
        try env.file("Library/example", size: 4096)
        try env.file("opt/example", size: 32768)
        try env.file("root-file", size: 4096)
        let (pulse, index) = try await read(env, cache)
        let live = try await index.diskProfile()
        let profile = try #require(await engine.lastDiskProfile(for: disk, pins: []))
        #expect(profile.generation == live.generation)
        #expect(profile.bytes == pulse.totals.allocated)
        #expect(profile.groups.reduce(Int64(0)) { $0 + $1.bytes } == profile.bytes)
        #expect(profile.groups.map(\.category) == [.users, .applications, .system, .library, .other])
        let users = try #require(profile.groups.first)
        #expect(users.bands.map(\.meanFileSize) == [4096, 262144])
        #expect(profile.groups.last?.bytes == 36864)
        #expect(await engine.lastDiskProfile(for: disk, pins: [disk.home.path], reusing: profile) == nil)
        try env.file("Users/Tester/new", size: 65536)
        _ = try await read(env, cache)
        let updated = try #require(await engine.lastDiskProfile(for: disk, pins: [], reusing: profile))
        #expect(updated.generation != profile.generation)
        #expect(updated.bytes == profile.bytes + 65536)
        #expect(SnapshotStore(parent: cache.root)?.clear() == true)
        #expect(await engine.lastDiskProfile(for: disk, pins: [], reusing: updated) == nil)
    }

    private func read(_ env: Sandbox, _ cache: Sandbox, force: Bool = false, pins: [String] = []) async throws -> (ScanPulse, FileIndex) {
        let disk = StartupDisk(root: env.root, home: env.root.appendingPathComponent("Users/Tester"))
        var result: (ScanPulse, FileIndex)?
        let engine = ScanEngine(tool: env.tool, cacheRoot: cache.root)
        for try await event in engine.scan(disk.plan(pins: pins), focus: ScanFocus(), forceFull: force) {
            switch event {
            case .progress(let p):
                #expect(!p.completed)
                if p.live?.historical == true { #expect(p.incremental == true && p.spaceReady != true) }
            case .ready(let p, let index):
                #expect(p.completed && p.spaceReady == true && p.persisted == true)
                #expect(p.detailUnavailable == false)
                #expect(try await index.selection() == .empty)
                result = (p, index)
            }
        }
        return try #require(result)
    }

    private func items(_ index: FileIndex, in folder: IndexedItem? = nil) async throws -> [IndexedItem] {
        var query = InventoryQuery()
        query.folder = folder
        if folder == nil { query.folder = try await index.root() }
        query.mode = .files
        return try await index.page(query).items
    }

    @Test func wideDirectoryEditsPreserveSearchAndAgreeWithFullEnumeration() async throws {
        let env = try Sandbox(parent: Sandbox()), cache = try Sandbox(parent: env.owner)
        let files = FileManager.default
        let folder = env.root.appendingPathComponent("Users/Tester/Wide")
        try files.createDirectory(at: folder, withIntermediateDirectories: true)
        for n in 0..<4100 {
            try Data().write(to: folder.appendingPathComponent("row-\(n)"))
        }
        let (start, _) = try await read(env, cache)
        #expect(start.totals.files == 4100)
        let first = folder.appendingPathComponent("row-0")
        try Data(repeating: 5, count: 9240).write(to: first)
        let (edit, _) = try await read(env, cache)
        #expect(edit.incremental == true && edit.totals.logical == 9240)
        #expect(edit.reusedFiles == 4099)
        try files.removeItem(at: first)
        let new = try env.file("Users/Tester/Wide/needle-A", size: 10240)
        let (insert, _) = try await read(env, cache)
        #expect(insert.totals.logical == 10240 && insert.totals.files == 4100)
        #expect(insert.reusedFiles == 4099)
        try files.removeItem(at: new)
        _ = try await read(env, cache)
        let next = try env.file("Users/Tester/Wide/needle-B", size: 8192)
        _ = try await read(env, cache)
        let last = folder.appendingPathComponent("needle-C")
        try files.moveItem(at: next, to: last)
        let (renamed, index) = try await read(env, cache)
        #expect(renamed.incremental == true && renamed.totals.files == 4100)
        var query = InventoryQuery()
        query.folder = try await index.root()
        for name in ["Users", "Tester", "Wide"] {
            let rows = try await index.page(query).items
            let match = rows.first { $0.name == name }
            let child: IndexedItem = try #require(match)
            query.folder = child
        }
        query.search = "needle"
        let hits = try await index.page(query).items
        #expect(hits.map(\.url) == [last])
        #expect(hits.first?.logical == 8192)
        for n in 0..<320 {
            try Data([1]).write(to: folder.appendingPathComponent("burst-\(n)"))
        }
        let (burst, _) = try await read(env, cache)
        #expect(burst.reusedFiles == 4100 && burst.totals.files == 4420)
        let (fresh, _) = try await read(env, cache, force: true)
        #expect(fresh.totals == burst.totals)
        try files.createSymbolicLink(at: first, withDestinationURL: last)
        let (link, _) = try await read(env, cache)
        #expect(link.totals == fresh.totals && link.links == 1 && link.reusedFiles == nil)
    }

    @Test func zeroChangesAndShallowEdits() async throws {
        let env = try Sandbox(parent: Sandbox()), cache = try Sandbox(parent: env.owner)
        for i in 0..<28 { try env.file("Users/Tester/Documents/Unchanged-\(i)/item.txt") }
        let changed = try env.file("Users/Tester/Documents/edited.txt")
        let (initial, old) = try await read(env, cache)
        #expect(initial.incremental == false && initial.refreshed == initial.directories)
        let first = try #require(try await items(old).first { $0.url == changed })
        #expect(try await old.set([first.id], selected: true).count == 1)
        let (idle, _) = try await read(env, cache)
        #expect(idle.incremental == true && idle.refreshed == 0)
        #expect(idle.totals == initial.totals)
        try Data(repeating: 1, count: 12_000_000).write(to: changed)
        let (edited, index) = try await read(env, cache)
        #expect(edited.incremental == true && edited.refreshed == 1)
        #expect(edited.totals.logical == initial.totals.logical - 4096 + 12_000_000)
        #expect(try await items(old).first { $0.url == changed }?.logical == 4096)
        var query = InventoryQuery()
        query.folder = try await index.root()
        query.mode = .largest
        query.minimumBytes = 10_000_000
        let large = try await index.page(query).items
        #expect(large.map(\.url) == [changed] && large.first?.logical == 12_000_000)
        let (rebuild, rebuilt) = try await read(env, cache, force: true)
        #expect(rebuild.incremental == false && rebuild.totals == edited.totals)
        #expect(try await items(rebuilt).count == 29)
        let (repin, pinned) = try await read(env, cache, pins: [changed.path])
        #expect(repin.incremental == false)
        #expect(try await items(pinned).first { $0.url == changed }?.reason == "pinned")
    }

    @Test func addedRenamedAndRemovedSubtreesStayInsideTheirParents() async throws {
        let env = try Sandbox(parent: Sandbox()), cache = try Sandbox(parent: env.owner)
        let keep = try env.file("Users/Tester/Left/unchanged.txt")
        let right = try env.file("Users/Tester/Right/sibling.txt")
        let (initial, _) = try await read(env, cache)
        let child = try env.file("Users/Tester/Right/Deep/Nested/needle.txt", size: 12000000)
        let (added, _) = try await read(env, cache)
        #expect(added.incremental == true && added.totals.files == 3)
        #expect(added.directories == initial.directories + 2)
        let moved = keep.deletingLastPathComponent().appendingPathComponent("Moved")
        try FileManager.default.moveItem(at: child.deletingLastPathComponent().deletingLastPathComponent(), to: moved)
        let (renamed, index) = try await read(env, cache)
        #expect(renamed.incremental == true && renamed.totals == added.totals)
        var query = InventoryQuery()
        query.folder = try await index.root()
        for name in ["Users", "Tester"] {
            let match = try await index.page(query).items.first { $0.name == name }
            let next: IndexedItem = try #require(match)
            query.folder = next
        }
        let branches = try await index.page(query).items
        let left = try #require(branches.first { $0.name == "Left" })
        let other = try #require(branches.first { $0.name == "Right" })
        #expect(try await items(index, in: other).map(\.url) == [right])
        #expect(try await items(index, in: left).count == 2)
        query.search = "needle"
        query.folder = other
        #expect(try await index.page(query).items.isEmpty)
        query.folder = left
        #expect(try await index.page(query).items.first?.url == moved.appendingPathComponent("Nested/needle.txt"))
        try FileManager.default.removeItem(at: moved)
        let (removed, after) = try await read(env, cache)
        #expect(removed.incremental == true && removed.totals == initial.totals)
        #expect(removed.directories == initial.directories)
        #expect(try await items(after).count == 2)
        let (fresh, _) = try await read(env, cache, force: true)
        #expect(fresh.totals == removed.totals && fresh.directories == removed.directories)
    }

    @Test func ambiguousHardlinkFallsBackAndClearForgetsPair() async throws {
        let env = try Sandbox(parent: Sandbox()), cache = try Sandbox(parent: env.owner)
        let one = try env.file("Users/Tester/Documents/sample")
        let second = env.root.appendingPathComponent("Users/Tester/duplicate")
        try FileManager.default.linkItem(at: one, to: second)
        let (initial, _) = try await read(env, cache)
        #expect(initial.duplicates == 1 && initial.totals.files == 1)
        try FileManager.default.removeItem(at: second)
        let (latest, _) = try await read(env, cache)
        #expect(latest.incremental == false && latest.duplicates == 0 && latest.totals.files == 1)
        let store = try #require(SnapshotStore(parent: cache.root))
        #expect(store.clear())
        let (empty, _) = try await read(env, cache)
        #expect(empty.incremental == false && empty.totals == latest.totals)
    }
}

extension IncrementalTests {
    @Test func caseOnlyRenameDataProjectionAndProtectedAliases() async throws {
        let env = try Sandbox(parent: Sandbox()), cache = try Sandbox(parent: env.owner)
        let folder = try env.file("Users/Tester/Example/a.txt").deletingLastPathComponent()
        let extra = try env.file("System/Volumes/Data/.extra/report.dat")
        try env.file("System/Volumes/Data/Users/Tester/Example/a.txt")
        try env.file("System/Volumes/VM/ignored")
        let (first, _) = try await read(env, cache)
        #expect(first.totals.files == 2)
        let next = folder.deletingLastPathComponent().appendingPathComponent("EXAMPLE", isDirectory: true)
        try #require(rename(folder.path, next.path) == 0)
        try Data(repeating: 7, count: 5500).write(to: extra)
        let (update, result) = try await read(env, cache)
        #expect(update.incremental == true && update.totals.files == 2)
        #expect(update.totals.logical == 5500 + 4096)
        let files = try await items(result)
        #expect(files.first { $0.name == "a.txt" }?.url.path == next.appendingPathComponent("a.txt").path)
        #expect(files.first { $0.url == extra }?.selectable == false)
        let (full, _) = try await read(env, cache, force: true)
        #expect(update.totals == full.totals && update.omitted == full.omitted)
    }

    @Test func independentSpaceResultSurvivesDetailFailure() throws {
        let env = try Sandbox()
        try env.file("Users/Tester/Example/a.txt")
        let scratch = try ScanScratch()
        // Occupy only the detail name. A failed create must leave that file
        // alone, finish the space map and never advertise a selectable pair.
        let sentinel = Data("untouched".utf8)
        try sentinel.write(to: scratch.database, options: .withoutOverwriting)
        let request: [String: Any] = ["database": scratch.database.path, "active": [], "pins": [], "interactive": true,
                                      "roots": [["path": env.root.path, "source": "startupDisk", "optional": false]]]
        let process = Process(), input = Pipe(), output = Pipe()
        process.executableURL = env.tool
        process.standardInput = input
        process.standardOutput = output
        try process.run()
        try input.fileHandleForWriting.write(contentsOf: JSONSerialization.data(withJSONObject: request) + Data([10]))
        try input.fileHandleForWriting.close()
        let data = output.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        let pulses = try data.split(separator: 10).map { try JSONDecoder().decode(ScanPulse.self, from: $0) }
        #expect(process.terminationStatus == 0)
        #expect(pulses.contains { $0.spaceReady == true && !$0.completed })
        let end = try #require(pulses.last)
        #expect(end.completed && end.detailUnavailable == true && end.totals.files == 1)
        #expect(end.live?.items.first?.name == "Users")
        #expect(try Data(contentsOf: scratch.database) == sentinel)
    }
}

extension IncrementalTests {
    @Test func historicalLayoutDoesNotWaitForWorkerOrAuthorizeSelection() async throws {
        let env = try Sandbox(parent: Sandbox()), cache = try Sandbox(parent: env.owner)
        try env.file("Users/Tester/Documents/private-name.bin", size: 12_000_000)
        let (first, _) = try await read(env, cache)
        let store = try #require(SnapshotStore(parent: cache.root))
        let receipt = try #require(store.manifest())
        #expect(!String(decoding: receipt, as: UTF8.self).contains("private-name.bin"))

        // A worker that never emits a single frame exercises the pre-replay
        // path and ensures stale rows cannot be promoted to a ready index.
        let offline = ScanEngine(tool: URL(fileURLWithPath: "/usr/bin/true"), cacheRoot: cache.root)
        let plan = StartupDisk(root: env.root, home: env.root.appendingPathComponent("Users/Tester")).plan()
        for force in [false, true] {
            var seen = 0
            do {
                for try await event in offline.scan(plan, focus: ScanFocus(), forceFull: force) {
                    guard case .progress(let p) = event else {
                        Issue.record("Historical preview became a selectable snapshot")
                        continue
                    }
                    let frame = try #require(p.live)
                    #expect(frame.historical == true && frame.largest.isEmpty && frame.id == 1)
                    #expect(frame.items.first?.name == "Users" && p.totals == first.totals)
                    #expect(!p.completed && p.spaceReady != true)
                    seen += 1
                }
                Issue.record("Empty worker output should fail")
            } catch InventoryError.invalid {} catch InventoryError.interrupted {}
            #expect(seen == (force ? 0 : 1))
            #expect(store.manifest() == receipt)
        }
    }
}
