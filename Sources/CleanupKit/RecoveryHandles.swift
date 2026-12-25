import Darwin
import Foundation

/// A bounded view of open handles visible to the current user. A direct PID
/// lookup is appropriate for single files, but repeating a full process search
/// tens of thousands of times would dominate a large cleaning job.
struct RecoveryHandles {
    private struct FileKey: Hashable {
        let device: UInt64
        let inode: UInt64
    }

    private var recent = Set<FileKey>()
    private var expires = ContinuousClock.now
    private var remaining = 0

    mutating func check(_ item: MoveCandidate, bulk: Bool) throws {
        if item.kind != .file {
            try snapshot(directory: item.url.path)
            return
        }
        if !bulk {
            var pid: pid_t = 0
            let bytes = proc_listpidspath(UInt32(PROC_ALL_PIDS), 0, item.url.path, 0, &pid, Int32(MemoryLayout.size(ofValue: pid)))
            if bytes < 0 { throw RecoveryIssue.inspection }
            if bytes > 0 { throw RecoveryIssue.busy }
            return
        }
        if remaining == 0 || ContinuousClock.now >= expires {
            recent.removeAll(keepingCapacity: true)
            try snapshot(directory: nil)
            expires = .now + .milliseconds(150)
            remaining = 128
        }
        remaining -= 1
        if recent.contains(FileKey(device: item.device, inode: item.inode)) { throw RecoveryIssue.busy }
    }

    private mutating func snapshot(directory: String?) throws {
        let stride = MemoryLayout<pid_t>.stride
        let required = proc_listpids(UInt32(PROC_ALL_PIDS), 0, nil, 0)
        guard required > 0, required < 4_194_304 else { throw RecoveryIssue.inspection }
        var pids = [pid_t](repeating: 0, count: Int(required) / stride + 256)
        let size = Int32(pids.count * stride)
        let actual = proc_listpids(UInt32(PROC_ALL_PIDS), 0, &pids, size)
        guard actual > 0, actual < size else { throw RecoveryIssue.inspection }

        let fdStride = MemoryLayout<proc_fdinfo>.stride
        var fds = [proc_fdinfo](repeating: proc_fdinfo(), count: 256)
        var sawSelf = false
        let directory = directory?.precomposedStringWithCanonicalMapping.lowercased()
        for pid in pids.prefix(Int(actual) / stride) where pid > 0 {
            try Task.checkCancellation()
            // The kernel omits or denies access to protected processes. Do not
            // request privileges or inspect any process memory or file data.
            var capacity = Int32(fds.count * fdStride)
            var used = proc_pidinfo(pid, PROC_PIDLISTFDS, 0, &fds, capacity)
            while used >= capacity {
                guard fds.count < 1 << 18 else { throw RecoveryIssue.inspection }
                fds += [proc_fdinfo](repeating: proc_fdinfo(), count: fds.count)
                capacity = Int32(fds.count * fdStride)
                used = proc_pidinfo(pid, PROC_PIDLISTFDS, 0, &fds, capacity)
            }
            guard used > 0 else { continue }
            if pid == getpid() { sawSelf = true }
            for fd in fds.prefix(Int(used) / fdStride) where fd.proc_fdtype == PROX_FDTYPE_VNODE {
                if let directory {
                    var record = vnode_fdinfowithpath()
                    let size = Int32(MemoryLayout.size(ofValue: record))
                    guard proc_pidfdinfo(pid, fd.proc_fd, PROC_PIDFDVNODEPATHINFO, &record, size) == size else { continue }
                    let path = withUnsafeBytes(of: &record.pvip.vip_path) {
                        String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self)
                    }.precomposedStringWithCanonicalMapping.lowercased()
                    if path == directory || path.hasPrefix(directory + "/") { throw RecoveryIssue.busy }
                } else {
                    var record = vnode_fdinfo()
                    let size = Int32(MemoryLayout.size(ofValue: record))
                    guard proc_pidfdinfo(pid, fd.proc_fd, PROC_PIDFDVNODEINFO, &record, size) == size else { continue }
                    let value = record.pvi.vi_stat
                    if value.vst_mode & S_IFMT == S_IFREG {
                        guard recent.count < 1 << 18 else { throw RecoveryIssue.inspection }
                        recent.insert(FileKey(device: UInt64(value.vst_dev), inode: value.vst_ino))
                    }
                }
            }
        }
        guard sawSelf else { throw RecoveryIssue.inspection }
    }
}
