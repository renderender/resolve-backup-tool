import Foundation
import Darwin
import CryptoKit

struct VerificationProgress {
    let total: Int64
    let count: Int
    var bytes: Int64 = 0
    var files = 0
    var path = ""
    var rate: Double?

    var fraction: Double? {
        if total > 0 { return Double(bytes) / Double(total) }
        return count > 0 ? Double(files) / Double(count) : nil
    }
}

// One reader and reusable buffer per drive. All relative opens stay below
// the selected directory and refuse to traverse symlinks.
private final class VerificationReader {
    private let root: Int32
    private var fd: Int32 = -1
    private var before = stat()
    private let buffer = UnsafeMutableRawBufferPointer.allocate(byteCount: 2 * 1024 * 1024, alignment: 4096)
    private(set) var digest: SHA256.Digest?
    private(set) var failure: Error?

    init(_ url: URL) throws {
        root = Darwin.open(url.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard root >= 0 else {
            let code = errno
            throw NSError(domain: NSPOSIXErrorDomain, code: Int(code))
        }
    }

    deinit {
        closeFile()
        if root >= 0 { Darwin.close(root) }
        buffer.deallocate()
    }

    func closeFile() {
        if fd >= 0 { Darwin.close(fd); fd = -1 }
    }

    func start(_ path: String, size: Int64) throws {
        fd = openat(root, path, O_RDONLY | O_NOFOLLOW_ANY | O_NONBLOCK | O_CLOEXEC)
        guard fd >= 0, fstat(fd, &before) == 0 else { throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno)) }
        guard before.st_mode & S_IFMT == S_IFREG, before.st_size == size else {
            throw BackupError(L("Unexpected file type or size.", "Dateityp oder Größe stimmt nicht überein."))
        }
    }

    func readBlock(_ length: Int) {
        failure = nil
        digest = nil
        var offset = 0
        while offset < length {
            let n = Darwin.read(fd, buffer.baseAddress!.advanced(by: offset), length - offset)
            if n < 0 && errno == EINTR { continue }
            guard n > 0 else {
                failure = NSError(domain: NSPOSIXErrorDomain, code: Int(n == 0 ? EIO : errno))
                return
            }
            offset += n
        }
        var hash = SHA256()
        hash.update(bufferPointer: UnsafeRawBufferPointer(start: buffer.baseAddress, count: length))
        digest = hash.finalize()
    }

    func checkStable(_ path: String) throws {
        var after = stat()
        guard fstatat(root, path, &after, AT_SYMLINK_NOFOLLOW) == 0,
              before.st_ino == after.st_ino, before.st_dev == after.st_dev, before.st_size == after.st_size,
              before.st_mtimespec.tv_sec == after.st_mtimespec.tv_sec,
              before.st_mtimespec.tv_nsec == after.st_mtimespec.tv_nsec,
              before.st_ctimespec.tv_sec == after.st_ctimespec.tv_sec,
              before.st_ctimespec.tv_nsec == after.st_ctimespec.tv_nsec else {
            throw BackupError(L("File changed during verification.", "Datei während der Prüfung geändert."))
        }
    }
}

extension Rsync {
    // A fresh itemized dry run checks links, empty directories, filters and sizes.
    // Hash every regular file, even if both size and modification time match.
    func verifyContents(source: URL, destination: URL, control: RunControl, filters: [String],
                        activity: FileActivity, report: (String) -> Void) throws {
        var files: [(path: String, size: Int64)] = []
        var bytes: Int64 = 0
        var differences = 0
        var rootSeen = false
        let args = arguments(source: source, destination: destination, dryRun: true,
                             filters: filters, includeUnchanged: true)
        let status = try run(listOptions + ["--size-only"] + args, control: control, activity: activity,
                             roots: [source.path, destination.path]) { line in
            if !modern && activity.listMessage(line) { return }
            guard let item = ItemChange(line) else {
                report(line)
                if line.hasPrefix("DB|") { differences += 1 }
                return
            }
            activity.record(item, at: control.activeTime)
            let path = item.relativePath
            if path == "./" { rootSeen = true }
            if item.requiresContentUpdate {
                differences += 1
                report(line)
            } else if item.isFile {
                guard !path.isEmpty, !path.hasPrefix("/"), !path.contains("\0"), !path.contains("\u{fffd}"),
                      !path.split(separator: "/").contains(".."), item.size >= 0, item.size <= Int64.max - bytes else {
                    differences += 1
                    report(line)
                    return
                }
                files.append((path, item.size))
                bytes += item.size
            }
        }
        try control.checkpoint()
        let snapshot = activity.snapshot
        guard status == 0, rootSeen, differences == 0,
              snapshot.expectedEntries == nil || snapshot.expectedEntries == snapshot.entries else {
            report("rsync exit \(status) · \(differences) mismatches · \(snapshot.entries) entries")
            throw BackupError(L("Verification failed. Incomplete list or mismatched entries. See the log.",
                                "Verifizierung fehlgeschlagen. Unvollständige Liste oder abweichende Einträge. Siehe Protokoll."))
        }
        let readers = try [VerificationReader(source), VerificationReader(destination)]
        var progress = VerificationProgress(total: bytes, count: files.count)
        let started = control.activeTime
        var sampleTime = started
        var sampledBytes: Int64 = 0
        activity.record(nil, at: sampleTime)
        activity.verifying(progress, at: sampleTime)
        for file in files {
            try control.checkpoint()
            progress.path = file.path
            activity.verifying(progress, at: control.activeTime)
            defer { for reader in readers { reader.closeFile() } }
            do {
                for reader in readers { try reader.start(file.path, size: file.size) }
                var remaining = file.size
                while remaining > 0 {
                    try control.checkpoint()
                    let length = Int(min(remaining, 2 * 1024 * 1024))
                    if length >= 128 * 1024 {
                        DispatchQueue.concurrentPerform(iterations: 2) { readers[$0].readBlock(length) }
                    } else {
                        for reader in readers { reader.readBlock(length) }
                    }
                    for reader in readers { if let error = reader.failure { throw error } }
                    guard let hash = readers[0].digest, hash == readers[1].digest else {
                        throw BackupError(L("SHA-256 mismatch.", "SHA-256 stimmt nicht überein."))
                    }
                    remaining -= Int64(length)
                    progress.bytes += Int64(length)
                    let now = control.activeTime
                    if now - sampleTime >= 1 {
                        progress.rate = Double(progress.bytes - sampledBytes) / (now - sampleTime)
                        sampledBytes = progress.bytes
                        sampleTime = now
                    }
                    if remaining > 0 { activity.verifying(progress, at: now) }
                }
                for reader in readers { try reader.checkStable(file.path) }
                progress.files += 1
                activity.verifying(progress, at: control.activeTime)
            } catch is JobStopped {
                throw JobStopped()
            } catch {
                report(file.path + " · " + error.localizedDescription)
                throw BackupError(L("Verification failed: ","Verifizierung fehlgeschlagen: ") + file.path + " · " + error.localizedDescription)
            }
        }
        try control.checkpoint()
        let elapsed = duration(control.activeTime - started)
        report(L("SHA-256 · \(progress.files) files · \(formatBytes(progress.bytes)) · \(elapsed)",
                 "SHA-256 · \(progress.files) Dateien · \(formatBytes(progress.bytes)) · \(elapsed)"))
    }
}
