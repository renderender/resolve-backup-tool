import Foundation
import Darwin

enum InstallPayload {
    static let appName = "Resolve Backup Tool.app"
    static let bundleID = "local.diskbackup.app"

    static func existingInstallations(in folders: [URL]) -> [URL] {
        let fm = FileManager.default
        return folders.flatMap { folder in
            let entries = (try? fm.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey],
                                                       options: [.skipsHiddenFiles])) ?? []
            return entries.filter { candidate in
                guard candidate.pathExtension.caseInsensitiveCompare("app") == .orderedSame,
                      let info = try? candidate.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey]),
                      info.isDirectory == true, info.isSymbolicLink == false else { return false }
                return Bundle(url: candidate)?.bundleIdentifier == bundleID
            }.sorted { $0.path < $1.path }
        }
    }

    static func install(from payload: URL, at destination: URL, replacingExisting: Bool,
                        beforePublishing: () throws -> Void) throws -> URL {
        let fm = FileManager.default
        guard Bundle(url: payload)?.bundleIdentifier == bundleID else {
            throw failure("The installer payload is missing or invalid.")
        }
        let folder = destination.deletingLastPathComponent()
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        guard fm.isWritableFile(atPath: folder.path) else {
            throw failure("The selected Applications folder is not writable.")
        }
        let staging = folder.appendingPathComponent(".resolve-backup-setup-" + UUID().uuidString, isDirectory: true)
        try fm.createDirectory(at: staging, withIntermediateDirectories: false)
        defer { try? fm.removeItem(at: staging) }
        let stagedApp = staging.appendingPathComponent(appName, isDirectory: true)
        try fm.copyItem(at: payload, to: stagedApp)
        try verify(stagedApp)
        try beforePublishing()

        let exists: Bool
        do {
            let attributes = try fm.attributesOfItem(atPath: destination.path)
            guard attributes[.type] as? FileAttributeType == .typeDirectory,
                  Bundle(url: destination)?.bundleIdentifier == bundleID else {
                throw failure("An unrelated item already uses the destination name: " + destination.path)
            }
            exists = true
        } catch let error as NSError where error.domain == NSCocoaErrorDomain &&
            [NSFileNoSuchFileError, NSFileReadNoSuchFileError].contains(error.code) {
            exists = false
        }
        guard exists || !replacingExisting else {
            throw failure("The installation selected for update is no longer at " + destination.path)
        }
        let flags = UInt32(exists ? RENAME_SWAP : RENAME_EXCL)
        guard renamex_np(stagedApp.path, destination.path, flags) == 0 else {
            throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno))
        }
        return destination
    }

    private static func verify(_ app: URL) throws {
        let process = Process()
        let pipe = Pipe()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/codesign")
        process.arguments = ["--verify", "--strict", app.path]
        process.standardOutput = pipe
        process.standardError = pipe
        try process.run()
        let output = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else {
            throw failure("The copied app failed signature verification. " + String(decoding: output, as: UTF8.self))
        }
    }

    private static func failure(_ message: String) -> NSError {
        NSError(domain: "ResolveBackupSetup", code: 1, userInfo: [NSLocalizedDescriptionKey: message])
    }
}
