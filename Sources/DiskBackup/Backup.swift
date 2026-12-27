import Foundation
import Darwin

struct BackupError: LocalizedError {
    let errorDescription: String?
    init(_ message: String) { errorDescription = message }
}

struct Volume: Codable, Equatable {
    let path: String
    let uuid: String?
    let device: Int
    let name: String
    private let folder: Bool?

    var isFolder: Bool { folder == true }

    var url: URL { URL(fileURLWithPath: path, isDirectory: true) }

    init(_ selection: URL, allowFolder: Bool = false) throws {
        let root = selection.standardizedFileURL.resolvingSymlinksInPath()
        let values = try root.resourceValues(forKeys: [.volumeURLKey, .volumeUUIDStringKey, .volumeNameKey, .isDirectoryKey])
        let mountPath = values.volume?.standardizedFileURL.path
        let externalRoot = root.deletingLastPathComponent().path == "/Volumes" && mountPath == root.path
        guard values.isDirectory == true, externalRoot || (
            allowFolder && mountPath != nil && mountPath != root.path && root.path != "/Volumes"
        ) else {
            throw BackupError(allowFolder ? L("Drop a mounted drive or folder here.", "Bitte ein eingebundenes Laufwerk oder einen Ordner hineinziehen.") :
                L("Select the mounted destination drive itself.", "Bitte das eingebundene Ziellaufwerk selbst auswählen."))
        }
        let attributes = try FileManager.default.attributesOfItem(atPath: root.path)
        guard let device = (attributes[.systemNumber] as? NSNumber)?.intValue else {
            throw BackupError(L("The volume could not be identified.", "Das Laufwerk konnte nicht identifiziert werden."))
        }
        self.path = root.path
        self.uuid = values.volumeUUIDString
        self.device = device
        self.folder = !externalRoot
        let label = externalRoot ? (values.volumeName ?? root.lastPathComponent) : root.lastPathComponent
        self.name = label.isEmpty || label == "." || label == ".." || label.contains("/")
            ? root.lastPathComponent : label
    }

    func check() throws {
        do {
            let current = try Volume(url, allowFolder: isFolder)
            guard current.path == path, current.isFolder == isFolder,
                  uuid.map({ $0 == current.uuid }) ?? (device == current.device) else {
                throw BackupError(L("“\(name)” is not available at the expected path.", "„\(name)“ ist am erwarteten Pfad nicht verfügbar."))
            }
        } catch {
            if BackupAccess.permissionError(error) { throw error }
            throw BackupError(L("“\(name)” is not available at the expected path.", "„\(name)“ ist am erwarteten Pfad nicht verfügbar."))
        }
    }
}

struct BackupPaths {
    let source: Volume
    let target: Volume
    var destination: URL { target.url.appendingPathComponent(source.name, isDirectory: true) }

    func check() throws {
        try source.check()
        try target.check()
        guard !target.path.hasPrefix(source.path + "/"),
              !source.path.hasPrefix(target.path + "/"), source.path != target.path,
              VolumeDevice.current(source.url) != VolumeDevice.current(target.url),
              source.uuid == nil || source.uuid != target.uuid else {
            throw BackupError(L("The source and destination must be on different volumes.", "Quelle und Ziel müssen unterschiedliche Laufwerke sein."))
        }
        let fm = FileManager.default
        if (try? fm.destinationOfSymbolicLink(atPath: destination.path)) != nil {
            throw BackupError(L("The destination folder is a symbolic link.", "Der Zielordner ist ein symbolischer Link."))
        }
        // lstat-style attributes also catch a destination occupied by a regular file.
        if let attributes = try? fm.attributesOfItem(atPath: destination.path) {
            guard attributes[.type] as? FileAttributeType == .typeDirectory,
                  let directoryDevice = (attributes[.systemNumber] as? NSNumber)?.intValue,
                  directoryDevice == VolumeDevice.current(target.url) else {
                throw BackupError(L("The destination path must be a folder on the destination drive.", "Der Zielpfad muss ein Ordner direkt auf dem Ziellaufwerk sein."))
            }
        }
    }
}

private enum VolumeDevice {
    static func current(_ url: URL) -> Int? {
        let attrs = try? FileManager.default.attributesOfItem(atPath: url.path)
        return (attrs?[.systemNumber] as? NSNumber)?.intValue
    }
}

struct Rsync {
    let executable: String
    let modern: Bool

    static var installed: Rsync {
        for path in ["/opt/homebrew/bin/rsync", "/usr/local/bin/rsync"] {
            if FileManager.default.isExecutableFile(atPath: path) {
                return Rsync(executable: path, modern: true)
            }
        }
        return Rsync(executable: "/usr/bin/rsync", modern: false)
    }

    var listOptions: [String] { modern ? [] : ["-v"] }

    func arguments(source: URL, destination: URL, dryRun: Bool, filters: [String] = [],
                   includeUnchanged: Bool = false) -> [String] {
        // openrsync supports -ii but ignores a repeated --itemize-changes.
        let itemization = includeUnchanged ? "-ii" : "--itemize-changes"
        var args = ["-a", itemization, "--out-format=DB|%i|%l|%n"]
        if dryRun {
            args.append("--dry-run")
        } else {
            args.append("--progress")
        }
        if modern { args.append("--outbuf=L") }
        return args + filters + ["--", source.path + "/", destination.path + "/"]
    }

    func verify(source: URL, destination: URL, control: RunControl, filters: [String] = [], activity: FileActivity? = nil, report: (String) -> Void) throws {
        var differences = 0
        let args = arguments(source: source, destination: destination, dryRun: true, filters: filters, includeUnchanged: activity != nil)
        let code = try run((activity == nil ? [] : listOptions) + ["--checksum"] + args, control: control, activity: activity, roots: [source.path, destination.path]) { line in
            if !modern && activity?.listMessage(line) == true { return }
            if let item = ItemChange(line) {
                activity?.record(item, at: control.activeTime)
                if item.isUnchanged { return }
                if item.requiresContentUpdate { differences += 1 }
            }
            report(line)
        }
        guard code == 0 else { throw BackupError(L("Verification failed (rsync exit code \(code)).", "Verifizierung fehlgeschlagen (rsync-Exit-Code \(code)).")) }
        guard differences == 0 else {
            throw BackupError(L("Verification failed: \(differences) missing or mismatched entries. See the log for details.", "Verifizierung fehlgeschlagen: \(differences) fehlende oder abweichende Einträge. Details stehen im Protokoll."))
        }
    }

    func run(_ arguments: [String], control: RunControl = RunControl(),
             idleTimeout: TimeInterval? = nil, activity: FileActivity? = nil, roots: [String] = [],
             onTick: () -> Void = {}, line: (String) -> Void) throws -> Int32 {
        let pipe = Pipe()
        let child = try control.spawn { try start(arguments, pipe: pipe) }
        pipe.fileHandleForWriting.closeFile()
        var reaped = false
        defer {
            if !reaped {
                control.stop()
                _ = control.reap(child)
            }
        }
        var pending = [UInt8]()
        let descriptor = pipe.fileHandleForReading.fileDescriptor
        var buffer = [UInt8](repeating: 0, count: 16_384)
        var lastOutput = control.activeTime
        var sampleTime = lastOutput
        var previous = activity.map { _ in RsyncSample(group: child, roots: []) }
        var readiness = pollfd(fd: descriptor, events: Int16(POLLIN), revents: 0)
        while true {
            if idleTimeout != nil || activity != nil {
                let ready = Darwin.poll(&readiness, 1, 1000)
                if ready < 0 {
                    if errno == EINTR { continue }
                    throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno))
                }
                let now = control.activeTime
                if let activity, now - sampleTime >= 0.95 {
                    try control.checkpoint()
                    let current = RsyncSample(group: child, roots: ready == 0 ? roots : [])
                    activity.sample(current, previous: previous, interval: now - sampleTime)
                    previous = current
                    sampleTime = now
                    onTick()
                }
                if ready == 0 {
                    try control.checkpoint()
                    if let idleTimeout, control.activeTime - lastOutput >= idleTimeout {
                        throw BackupError(L("Comparison stopped after five minutes without rsync output. Check the source and destination drives.",
                                            "Vergleich nach fünf Minuten ohne rsync-Ausgabe beendet. Prüfe Quell- und Ziellaufwerk."))
                    }
                    continue
                }
                lastOutput = now
            }
            let count = Darwin.read(descriptor, &buffer, buffer.count)
            if count == 0 { break }
            if count < 0 {
                if errno == EINTR { continue }
                throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno))
            }
            for byte in buffer.prefix(count) {
                if byte == 10 || byte == 13 {
                    if !pending.isEmpty {
                        line(String(decoding: pending, as: UTF8.self))
                        pending.removeAll(keepingCapacity: true)
                    }
                } else {
                    pending.append(byte)
                }
            }
        }
        if !pending.isEmpty { line(String(decoding: pending, as: UTF8.self)) }
        let code = control.reap(child)
        reaped = true
        try control.checkpoint()
        return code
    }
}

struct ItemChange {
    let code: Substring
    let size: Int64
    let relativePath: String
    var name: String {
        relativePath.replacingOccurrences(of: "\r", with: "␍")
            .replacingOccurrences(of: "\n", with: "␊")
    }

    init?(_ line: String) {
        let fields = line.split(separator: "|", maxSplits: 3, omittingEmptySubsequences: false)
        guard fields.count == 4, fields[0] == "DB", [9, 11].contains(fields[1].count),
              let size = Int64(fields[2]) else { return nil }
        self.code = fields[1]
        self.size = size
        self.relativePath = Self.decodePath(String(fields[3]))
    }

    var isUnchanged: Bool { code.first == "." && code.dropFirst(2).allSatisfy { $0 == " " } }
    var isFile: Bool { code.dropFirst().first == "f" }
    var isNew: Bool { code.dropFirst(2).contains("+") }
    var transfersData: Bool { isFile && code.first == ">" }
    var requiresContentUpdate: Bool {
        guard let change = code.first else { return false }
        if change == ">" || change == "<" { return true }
        if change == "c" { return code.dropFirst().first != "d" || isNew }
        return code.hasPrefix("*")
    }

    private static func decodePath(_ name: String) -> String {
        let bytes = Array(name.utf8)
        var result = [UInt8]()
        var index = 0
        while index < bytes.count {
            if index + 4 < bytes.count, bytes[index] == 92, bytes[index + 1] == 35,
               let value = UInt8(String(decoding: bytes[(index + 2)...(index + 4)], as: UTF8.self), radix: 8) {
                result.append(value)
                index += 5
            } else {
                result.append(bytes[index])
                index += 1
            }
        }
        return String(decoding: result, as: UTF8.self)
    }
}

struct Comparison {
    var new = 0
    var changed = 0
    var unchanged = 0
    var bytes: Int64 = 0
    var filesToTransfer = 0

    mutating func add(_ item: ItemChange, destination: URL) {
        guard item.isFile else { return }
        if item.isUnchanged {
            unchanged += 1
            return
        }
        // openrsync can emit this code for new files beneath a missing destination directory.
        let missing = item.code == ">f......." && !FileManager.default.fileExists(
            atPath: destination.appendingPathComponent(item.relativePath).path
        )
        if item.isNew || missing { new += 1 } else { changed += 1 }
        if item.transfersData {
            bytes += item.size
            filesToTransfer += 1
        }
    }
}

struct Transfer {
    var completedBytes: Int64 = 0
    var fileBytes: Int64 = 0
    var fileSize: Int64 = 0
    var file = ""
    var speed = ""
    private(set) var completedFiles = 0
    private var currentFileComplete = false
    var bytes: Int64 { completedBytes + fileBytes }

    mutating func update(_ line: String) -> Bool {
        update(line, item: ItemChange(line))
    }

    mutating func update(_ line: String, item: ItemChange?) -> Bool {
        if let item {
            guard item.transfersData else { return false }
            completedBytes += fileBytes
            fileBytes = 0
            fileSize = item.size
            file = item.name
            currentFileComplete = false
            return true
        }
        let fields = line.split(whereSeparator: \.isWhitespace)
        guard !file.isEmpty, fields.count >= 4, fields[1].hasSuffix("%"),
              let amount = Int64(fields[0].replacingOccurrences(of: ",", with: "")) else { return false }
        fileBytes = min(amount, fileSize)
        if fields[2].contains("/s") { speed = String(fields[2]) }
        if !currentFileComplete, fileBytes == fileSize,
           fields.contains(where: { $0.hasPrefix("(xfer#") || $0.hasPrefix("(xfr#") }) {
            completedFiles += 1
            currentFileComplete = true
        }
        return true
    }
}
