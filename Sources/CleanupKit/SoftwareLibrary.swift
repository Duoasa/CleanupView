import AppKit
import CoreServices
import Darwin
import Foundation

public enum SoftwareSource: String, CaseIterable, Sendable {
    case installed = "已安装"
    case discarded = "废纸篓残留"
}

public struct SoftwareApp: Identifiable, Hashable, Sendable {
    public var id: URL { url }
    public let url: URL
    public let source: SoftwareSource
    public let name: String
    public let version: String
    public let identifier: String?
    public let isRunning: Bool
    public internal(set) var lastOpened: Date?
    public var isUnused: Bool {
        guard !isRunning, let lastOpened,
              let cutoff = Calendar.current.date(byAdding: .month, value: -6, to: .now)
        else { return false }
        return lastOpened < cutoff
    }
    public let restriction: String?
    public var allocatedBytes: Int64? { size?.bytes }
    public var isPartial: Bool { size?.partial == true }
    public var removalIssue: String? {
        if source == .discarded { return "已在废纸篓中" }
        if let restriction { return restriction }
        guard let size else { return "待核对应用内容" }
        return size.restriction
    }
    let ticket: UUID
    let evidence: SoftwareEvidence
    var size: SoftwareTree?
}

struct SoftwareEvidence: Sendable, Hashable {
    let parent: SoftwareDirectoryID
    let package: SoftwareNode
    let manifest: SoftwareNode?
    let executable: SoftwareNode?
    let binaryName: String?
}

public struct SoftwareListing: Sendable {
    public let apps: [SoftwareApp]
    public let skipped: Int
    fileprivate let watched: [URL: SoftwareNode]

    /// A preview can reuse the installed app list while its roots and groups
    /// have not changed. A missing ~/Applications may appear later.
    fileprivate func stillCurrent(_ roots: [URL]) -> Bool {
        for root in roots where watched[root] == nil {
            if FileManager.default.fileExists(atPath: root.path) { return false }
        }
        return watched.allSatisfy { url, prior in
            (try? SoftwareFolder(url).node) == prior
        }
    }
}

public struct SoftwareData: Identifiable, Hashable, Sendable {
    public var id: URL { url }
    public let url: URL
    public let kind: SoftwareDataKind
    public let restriction: String?
    public var allocatedBytes: Int64? { size?.bytes ?? (node.isFile ? node.bytes : nil) }
    public var isPartial: Bool { size?.partial == true }
    let app: SoftwareApp
    let parent: SoftwareDirectoryID
    let node: SoftwareNode
    let size: SoftwareTree?
}

public struct SoftwareRelations: Sendable {
    public let items: [SoftwareData]
    public let skipped: Int
    public let note: String?
}

/// All OS entry points are injectable. No process termination, privilege
/// prompts, login item removal, or direct deletion is part of this module.
struct SoftwareContext: Sendable {
    typealias Running = [(identifier: String?, path: String?)]
    let installations: [URL]
    let discarded: URL
    let library: URL
    let systemLibrary: URL
    let lastOpened: @Sendable (URL) -> Date?
    let running: @Sendable () -> Running
    let knownCopies: @Sendable (String) -> [URL]
    let busy: @Sendable (String) -> Bool

    static var live: SoftwareContext {
        let home = FileManager.default.homeDirectoryForCurrentUser
        return SoftwareContext(
            installations: [URL(fileURLWithPath: "/Applications", isDirectory: true),
                            home.appendingPathComponent("Applications", isDirectory: true)],
            discarded: home.appendingPathComponent(".Trash", isDirectory: true),
            library: home.appendingPathComponent("Library", isDirectory: true),
            systemLibrary: URL(fileURLWithPath: "/Library", isDirectory: true),
            lastOpened: { url in
                guard let metadata = MDItemCreateWithURL(kCFAllocatorDefault, url as CFURL) else { return nil }
                return MDItemCopyAttribute(metadata, kMDItemLastUsedDate) as? Date
            },
            running: {
                NSWorkspace.shared.runningApplications.compactMap {
                    $0.isTerminated ? nil : ($0.bundleIdentifier, $0.bundleURL?.path ?? $0.executableURL?.path)
                }
            },
            knownCopies: { NSWorkspace.shared.urlsForApplications(withBundleIdentifier: $0) },
            busy: { path in
                var pid: pid_t = 0
                // Reject an inaccessible process list as well as an actual match.
                return proc_listpidspath(UInt32(PROC_ALL_PIDS), 0, path,
                                        UInt32(PROC_LISTPIDSPATH_EXCLUDE_EVTONLY), &pid,
                                        Int32(MemoryLayout<pid_t>.size)) != 0
            }
        )
    }

    func list(source: SoftwareSource, ticket: UUID) throws -> SoftwareListing {
        let isTrash = source == .discarded
        let processes = running()
        var rows = [SoftwareApp]()
        var skipped = 0
        var watched = [URL: SoftwareNode]()

        func explore(_ url: URL, _ folder: SoftwareFolder, groups: Bool) throws {
            watched[url] = folder.node
            try folder.visit { label in
                guard !label.hasPrefix("."), SoftwarePolicy.isComponent(label) else { return }
                let application = label.lowercased().hasSuffix(".app")
                guard application || (groups && !label.contains(".")) else { return }
                do {
                    guard let entry = try folder.inspect(label), entry.isDirectory else { return }
                    let childURL = url.appendingPathComponent(label, isDirectory: true)
                    let child = try folder.child(label, node: entry)
                    if application {
                        let item = autoreleasepool {
                            identify(childURL, source: source, ticket: ticket, parent: folder,
                                     package: child, processes: processes)
                        }
                        rows.append(item)
                    } else {
                        try explore(childURL, child, groups: false)
                    }
                } catch is CancellationError { throw CancellationError() }
                catch { skipped += 1 }
            }
        }

        for url in isTrash ? [discarded] : installations {
            try Task.checkCancellation()
            do {
                let folder = try SoftwareFolder(url)
                try explore(url, folder, groups: !isTrash)
            } catch is CancellationError { throw CancellationError() }
            catch let error as POSIXError where error.code == .ENOENT {
                // ~/Applications and ~/.Trash are not present in every account.
                continue
            } catch { skipped += 1 }
        }
        guard skipped == 0 || !rows.isEmpty else { throw SoftwareError.unreadable }
        guard Set(rows.map(\.url)).count == rows.count else { throw SoftwareError.invalidated }
        let sorted = rows.sorted {
            let order = $0.name.localizedStandardCompare($1.name)
            return order == .orderedSame ? $0.url.path < $1.url.path : order == .orderedAscending
        }
        return SoftwareListing(apps: sorted, skipped: skipped, watched: watched)
    }

    private func identify(_ url: URL, source: SoftwareSource, ticket: UUID, parent: SoftwareFolder,
                          package: SoftwareFolder, processes: Running) -> SoftwareApp {
        let metadata = try? package.manifest()
        let dictionary = metadata?.dictionary ?? [:]
        let id = SoftwarePolicy.identifier(dictionary["CFBundleIdentifier"] as? String)
        let binary = dictionary["CFBundleExecutable"] as? String
        let executable = metadata?.executable
        let name = publicLabel(dictionary["CFBundleDisplayName"]) ?? publicLabel(dictionary["CFBundleName"]) ??
            url.deletingPathExtension().lastPathComponent
        let version = publicLabel(dictionary["CFBundleShortVersionString"]) ?? publicLabel(dictionary["CFBundleVersion"]) ?? ""
        let active = processes.contains { instance in
            if let id, instance.identifier?.lowercased() == id.lowercased() { return true }
            guard let path = instance.path else { return false }
            return path == url.path || path.hasPrefix(url.path + "/")
        }
        let base = SoftwarePolicy.restriction(for: url, identifier: id, folder: package,
                                              metadata: metadata, writable: parent.isWritable)
        let restriction = base ?? (active ? "请先退出应用并刷新" : nil) ?? id.flatMap(serviceIssue)
        let evidence = SoftwareEvidence(parent: parent.id, package: package.node, manifest: metadata?.stamp,
                                        executable: executable, binaryName: binary)
        return SoftwareApp(url: url, source: source, name: name, version: version,
                           identifier: id, isRunning: active, restriction: restriction, ticket: ticket, evidence: evidence)
    }

    // An exact privileged companion is a reason to prefer the vendor's own
    // uninstaller. Test these two paths without enumerating system services.
    private func serviceIssue(_ identifier: String) -> String? {
        for kind in [SoftwareDataKind.daemon, .helper] {
            let parent = systemLibrary.appendingPathComponent(kind.folder, isDirectory: true)
            do {
                if try SoftwareFolder(parent).inspect(kind.filename(identifier)) != nil {
                    return "检测到特权服务，请使用官方卸载程序"
                }
            } catch let error as POSIXError where error.code == .ENOENT {
                continue
            } catch { return "无法排除特权服务，请使用官方卸载程序" }
        }
        return nil
    }

    private func publicLabel(_ raw: Any?) -> String? {
        guard let value = raw as? String, !value.isEmpty, value.utf8.count <= 480, value.count <= 160,
              !value.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) }) else { return nil }
        return value
    }

    /// A scan receipt binds the bundle to its parent, executable and manifest.
    /// Rechecking it does not require reading any application user data.
    func open(_ item: SoftwareApp, forExecution: Bool) throws -> SoftwareFolder {
        let parent = try SoftwareFolder(item.url.deletingLastPathComponent())
        let folder = try parent.child(item.url.lastPathComponent, node: item.evidence.package)
        guard parent.id == item.evidence.parent else { throw SoftwareError.invalidated }
        if forExecution {
            let latest = identify(item.url, source: item.source, ticket: item.ticket, parent: parent,
                                  package: folder, processes: running())
            if let reason = latest.restriction { throw SoftwareError.restricted(reason) }
            guard latest.evidence == item.evidence, latest.identifier == item.identifier,
                  let binary = latest.evidence.binaryName else { throw SoftwareError.invalidated }
            if busy(item.url.path + "/Contents/MacOS/" + binary) {
                throw SoftwareError.restricted("应用正在使用或无法核实使用状态")
            }
        }
        return folder
    }

    func duplicateIssue(_ item: SoftwareApp, cached: SoftwareListing? = nil) throws -> String? {
        guard let id = item.identifier else { return "缺少有效的应用标识" }
        let other = "检测到同标识应用，保留共用数据"
        if knownCopies(id).contains(where: { $0.path != item.url.path }) { return other }
        // Also catch a fresh copy not yet visible to Launch Services.
        let scan = try cached ?? list(source: .installed, ticket: item.ticket)
        if scan.skipped > 0 { return "部分目录无法读取，无法排除其他副本" }
        if scan.apps.contains(where: { $0.url != item.url && $0.identifier?.lowercased() == id.lowercased() }) {
            return other
        }
        return nil
    }

    func related(to item: SoftwareApp, cached: SoftwareListing?, additional: Bool) throws -> SoftwareRelations {
        guard let id = item.identifier else {
            return SoftwareRelations(items: [], skipped: 0, note: "无法根据应用标识查找关联项目")
        }
        _ = try open(item, forExecution: false)
        var rows = [SoftwareData]()
        var skipped = 0
        let issue: String?
        if additional {
            issue = nil
        } else if let restriction = item.restriction {
            issue = restriction
        } else {
            do { issue = try duplicateIssue(item, cached: cached) }
            catch is CancellationError { throw CancellationError() }
            catch { issue = "无法排除其他副本，保留关联数据" }
        }
        for kind in SoftwareDataKind.allCases where kind.additional == additional {
            try Task.checkCancellation()
            let name = kind.filename(id)
            let root = (kind.system ? systemLibrary : library).appendingPathComponent(kind.folder, isDirectory: true)
            do {
                let parent = try SoftwareFolder(root)
                guard let node = try parent.inspect(name) else { continue }
                let url = root.appendingPathComponent(name, isDirectory: node.isDirectory)
                let restriction: String?
                var size: SoftwareTree?
                if !kind.removable {
                    restriction = kind.note
                } else if let issue {
                    restriction = issue
                } else if !node.hasLocalData || node.owner != getuid() || node.device != parent.node.device ||
                            node.isLocked || !parent.isWritable {
                    restriction = "无法确认所有权或移除权限"
                } else if kind.individualFile {
                    restriction = node.isFile && SoftwarePolicy.isDisposable(name, node: node) ? nil : "无法确认文件类型或独占状态"
                } else if !node.isDirectory {
                    restriction = "无法确认目录类型"
                } else {
                    size = try SoftwareTree.read(parent.child(name, node: node), data: true)
                    restriction = size?.restriction
                }
                rows.append(.init(url: url, kind: kind, restriction: restriction,
                                  app: item, parent: parent.id, node: node, size: size))
            } catch is CancellationError { throw CancellationError() }
            catch let error as POSIXError where error.code == .ENOENT { continue }
            catch { skipped += 1 }
        }
        return SoftwareRelations(items: rows, skipped: skipped, note: issue)
    }
}

/// Metadata appears first. Size checks are requested individually by the UI,
/// so the selected package gets priority, and a stopped scan keeps verified rows.
public actor SoftwareLibrary {
    let context: SoftwareContext
    private(set) var ticket = UUID()
    var applying = false
    private var installed: SoftwareListing?
    private let meter = SoftwareMeter()

    public init() { context = .live }
    init(context: SoftwareContext) { self.context = context }

    public func list(_ source: SoftwareSource) throws -> SoftwareListing {
        try Task.checkCancellation()
        guard !applying else { throw SoftwareError.invalidated }
        ticket = UUID()
        installed = nil
        let listing = try context.list(source: source, ticket: ticket)
        if source == .installed { installed = listing }
        return listing
    }

    public func measure(_ item: SoftwareApp) async throws -> SoftwareApp {
        try Task.checkCancellation()
        guard !applying, item.ticket == ticket, item.source == .installed else { throw SoftwareError.invalidated }
        let result = try await meter.measure(item, in: context)
        guard item.ticket == ticket else { throw SoftwareError.invalidated }
        return result
    }

    public func related(to item: SoftwareApp) throws -> SoftwareRelations {
        try Task.checkCancellation()
        guard !applying, item.ticket == ticket else { throw SoftwareError.invalidated }
        // Only preview lookups reuse discovery. Execution always rereads all roots.
        if installed?.stillCurrent(context.installations) != true {
            installed = try? context.list(source: .installed, ticket: ticket)
        }
        return try context.related(to: item, cached: installed, additional: false)
    }

    /// Opt-in exact-name probes only. Never enumerate a container, parse cookies,
    /// or infer deletability from the existence of a similarly named service.
    public func additionalLocations(for item: SoftwareApp) throws -> SoftwareRelations {
        try Task.checkCancellation()
        guard !applying, item.ticket == ticket else { throw SoftwareError.invalidated }
        return try context.related(to: item, cached: nil, additional: true)
    }
}

/// A long size pass on a large package must not delay selection or cancellation.
/// Exactly one meter and one on-demand inspector can walk directories at a time.
private actor SoftwareMeter {
    func measure(_ item: SoftwareApp, in context: SoftwareContext) throws -> SoftwareApp {
        try Task.checkCancellation()
        var measured = item
        do {
            let folder = try context.open(item, forExecution: false)
            measured.size = try SoftwareTree.read(folder, data: false)
            try Task.checkCancellation()
            measured.lastOpened = context.lastOpened(item.url)
        } catch is CancellationError { throw CancellationError() }
        catch {
            measured.size = SoftwareTree(bytes: 0, proof: 0, partial: true, restriction: "应用已变化或无法读取")
        }
        return measured
    }
}
