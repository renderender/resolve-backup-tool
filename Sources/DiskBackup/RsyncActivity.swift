import Foundation
import Darwin

// The receiver can spend minutes checking metadata before the sender
// prints the first transfer. Only sample this job's own process group.
struct RsyncSample {
    var calls: [pid_t: UInt32] = [:]
    var disk: [pid_t: (read: UInt64, written: UInt64)] = [:]
    var openFile: String?

    init(group: pid_t, roots: [String]) {
        var ids = [pid_t](repeating: 0, count: 16)
        let bytes = Int32(ids.count * MemoryLayout<pid_t>.stride)
        let count = proc_listpgrppids(group, &ids, bytes)
        for pid in Set(ids.prefix(max(0, Int(count))) + [group]) where pid > 0 && getpgid(pid) == group {
            var task = proc_taskinfo()
            let size = Int32(MemoryLayout<proc_taskinfo>.size)
            if proc_pidinfo(pid, PROC_PIDTASKINFO, 0, &task, size) == size {
                calls[pid] = UInt32(bitPattern: task.pti_syscalls_unix)
            }
            var usage = rusage_info_v2()
            let status = withUnsafeMutablePointer(to: &usage) {
                $0.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) {
                    proc_pid_rusage(pid, RUSAGE_INFO_V2, $0)
                }
            }
            if status == 0 { disk[pid] = (usage.ri_diskio_bytesread, usage.ri_diskio_byteswritten) }
            if !roots.isEmpty, openFile == nil || pid == group, let path = Self.file(pid, roots: roots) {
                openFile = path
            }
        }
    }

    private static func file(_ pid: pid_t, roots: [String]) -> String? {
        var fds = [proc_fdinfo](repeating: proc_fdinfo(), count: 64)
        let stride = MemoryLayout<proc_fdinfo>.stride
        let capacity = Int32(fds.count * stride)
        let bytes = proc_pidinfo(pid, PROC_PIDLISTFDS, 0, &fds, capacity)
        guard bytes > 0 else { return nil }
        for fd in fds.prefix(Int(bytes) / stride) where fd.proc_fdtype == PROX_FDTYPE_VNODE && fd.proc_fd > 2 {
            var info = vnode_fdinfowithpath()
            let size = Int32(MemoryLayout<vnode_fdinfowithpath>.size)
            guard proc_pidfdinfo(pid, fd.proc_fd, PROC_PIDFDVNODEPATHINFO, &info, size) == size,
                  info.pvip.vip_vi.vi_stat.vst_mode & S_IFMT == S_IFREG else { continue }
            let path = withUnsafeBytes(of: &info.pvip.vip_path) {
                String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self)
            }
            if roots.contains(where: { path.hasPrefix($0 + "/") || path.hasPrefix("/private" + $0 + "/") }) { return path }
        }
        return nil
    }

    struct Rates {
        let read: Double
        let written: Double
    }

    func rates(from previous: Self, interval: TimeInterval) -> Rates? {
        guard interval > 0 else { return nil }
        var read = 0.0, written = 0.0
        var matched = false
        for (pid, value) in disk {
            guard let before = previous.disk[pid], value.read >= before.read,
                  value.written >= before.written else { continue }
            matched = true
            read += Double(value.read - before.read)
            written += Double(value.written - before.written)
        }
        return matched ? Rates(read: read / interval, written: written / interval) : nil
    }

    func change(from previous: Self) -> String? {
        var operations: UInt64 = 0
        for (pid, value) in calls {
            if let before = previous.calls[pid] { operations += UInt64(value &- before) }
        }
        guard operations > 0 else { return nil }
        return L("rsync active · \(operations) system calls in the last sample",
                 "rsync aktiv · \(operations) Systemaufrufe im letzten Messintervall")
    }
}
