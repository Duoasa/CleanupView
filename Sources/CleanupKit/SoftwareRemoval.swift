import Foundation

/// A batch contains either independent application packages, or explicitly
/// checked associations belonging to one application plus its optional package.
private enum SoftwareTarget: Sendable {
    case app(SoftwareApp)
    case association(SoftwareData)

    var candidate: MoveCandidate {
        let node: SoftwareNode
        let url: URL
        let bytes: Int64
        let kind: MoveCandidate.Kind
        switch self {
        case .app(let item):
            (node, url, bytes, kind) = (item.evidence.package, item.url, item.allocatedBytes ?? 0, .application)
        case .association(let item):
            (node, url, bytes, kind) = (item.node, item.url, item.allocatedBytes ?? 0,
                                        item.kind.individualFile ? .file : .appCache)
        }
        return MoveCandidate(url: url, device: node.device, inode: node.inode, changedSeconds: node.seconds,
                             changedNanos: node.nanoseconds, allocatedBytes: bytes, kind: kind)
    }

    func check(in context: SoftwareContext) throws {
        try Task.checkCancellation()
        switch self {
        case .app(let app):
            let folder = try context.open(app, forExecution: false)
            let actual = try SoftwareTree.read(folder, data: false)
            guard actual == app.size, actual.restriction == nil else { throw SoftwareError.invalidated }
            _ = try context.open(app, forExecution: true)
        case .association(let item):
            let app = item.app
            guard let identifier = app.identifier, item.kind.removable else { throw SoftwareError.invalidated }
            let parentURL = context.library.appendingPathComponent(item.kind.folder, isDirectory: true)
            let expected = parentURL.appendingPathComponent(item.kind.filename(identifier), isDirectory: !item.kind.individualFile)
            let folder = try SoftwareFolder(parentURL)
            guard expected == item.url, folder.id == item.parent, folder.isWritable else {
                throw SoftwareError.invalidated
            }
            if item.kind.individualFile {
                guard item.node.isFile, try folder.inspect(expected.lastPathComponent) == item.node,
                      SoftwarePolicy.isDisposable(expected.lastPathComponent, node: item.node)
                else { throw SoftwareError.invalidated }
            } else {
                let actual = try SoftwareTree.read(folder.child(expected.lastPathComponent, node: item.node), data: true)
                guard actual == item.size, actual.restriction == nil else { throw SoftwareError.invalidated }
            }
            if let issue = try context.duplicateIssue(app) { throw SoftwareError.restricted(issue) }
            _ = try context.open(app, forExecution: true)
        }
    }
}

extension SoftwareLibrary {
    public func remove(_ applications: [SoftwareApp], data: [SoftwareData], via store: RecoveryStore,
                       protectedPaths: [String], progress: @escaping @Sendable (Int) -> Void = { _ in }) async throws -> MoveSummary {
        guard !applying, !applications.isEmpty || !data.isEmpty else { throw SoftwareError.invalidated }
        if let owner = data.first?.app.url {
            guard data.allSatisfy({ $0.app.url == owner }), applications.allSatisfy({ $0.url == owner }) else {
                throw SoftwareError.invalidated
            }
        }
        for item in applications {
            guard ticket == item.ticket, item.source == .installed else { throw SoftwareError.invalidated }
            if let issue = item.removalIssue { throw SoftwareError.restricted(issue) }
        }
        for row in data {
            guard row.app.ticket == ticket, row.app.restriction == nil, row.allocatedBytes != nil,
                  row.restriction == nil, row.kind.removable else { throw SoftwareError.invalidated }
        }

        // Validate associated data while the package still exists. Each move
        // is recorded independently and may be restored independently.
        let targets = data.map(SoftwareTarget.association) + applications.map(SoftwareTarget.app)
        let moves = targets.map(\.candidate)
        guard Set(moves.map(\.url)).count == moves.count else { throw SoftwareError.invalidated }
        let lookup = Dictionary(uniqueKeysWithValues: zip(moves, targets))
        let environment = context
        applying = true
        defer { applying = false }
        return try await store.move(moves, title: applications.isEmpty ? "清理应用数据" : "软件卸载",
                                    protectedPaths: protectedPaths, validate: { move in
            guard let target = lookup[move] else { throw SoftwareError.invalidated }
            try target.check(in: environment)
        }, progress: progress)
    }
}
