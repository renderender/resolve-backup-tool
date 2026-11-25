import AppKit
import Darwin

struct ResolveExtras: Codable {
    var system = false
    var user = false
    var keyboard = false

    var includes: [String] {
        (system ? ["config.dat*", ".config.data*", "config-fairlight.dat", "audiobusingmode.conf", "dblist.conf"] : [])
        + (user ? ["config.user*.xml", "user.data.xml", "UI.preset", "mediametadata.preset.xml",
                   "primaryhdr.preset.xml", "usersmartfilter.xml", "usersmartfolder.xml"] : [])
        + (keyboard ? ["keyboard.preset.xml", "keyboard.preset.xml.bak", "*.keyboard"] : [])
    }
}

struct ResolveBackup {
    static let libraryDirectory = libraryDirectory(in: FileManager.default.homeDirectoryForCurrentUser)

    static func libraryDirectory(in userHome: URL) -> URL {
        userHome.appendingPathComponent("Library/Application Support/Blackmagic Design/DaVinci Resolve",
                                       isDirectory: true)
    }

    static let sharedLibraryDirectory = URL(fileURLWithPath:
        "/Library/Application Support/Blackmagic Design/DaVinci Resolve", isDirectory: true)
    static let standardLibraryNames = ["Resolve Project Library", "Resolve Disk Database"]

    static func discoveredLibraries(parents: [URL] = [libraryDirectory, sharedLibraryDirectory]) throws -> [Volume] {
        let fm = FileManager.default
        var discovered: [Volume] = []
        for parent in parents {
            for name in standardLibraryNames {
                let url = parent.appendingPathComponent(name, isDirectory: true)
                do {
                    let attributes = try fm.attributesOfItem(atPath: url.path)
                    guard attributes[.type] as? FileAttributeType == .typeDirectory,
                          url.resolvingSymlinksInPath().path == url.path else { continue }
                    let volume = try Volume(url, allowFolder: true)
                    if !discovered.contains(where: { $0.path == volume.path }) { discovered.append(volume) }
                } catch let error as NSError where error.domain == NSCocoaErrorDomain &&
                    [NSFileNoSuchFileError, NSFileReadNoSuchFileError].contains(error.code) {
                    continue
                }
            }
        }
        return discovered
    }

    static let retentionOptions = [1, 5, 10, 0]

    let target: Volume
    let retention: Int
    var extras = ResolveExtras()
    var databaseName = "Resolve Disk Database"
    let id = UUID()
    var root: URL { target.url.appendingPathComponent("DR_Backup", isDirectory: true) }
    var staging: URL { root.appendingPathComponent(".in-progress-" + id.uuidString, isDirectory: true) }
    var destination: URL { staging.appendingPathComponent(databaseName, isDirectory: true) }

    static func isResolve(_ application: NSRunningApplication) -> Bool {
        let identifier = application.bundleIdentifier?.lowercased() ?? ""
        let name = application.localizedName?.lowercased() ?? ""
        return identifier.hasPrefix("com.blackmagic-design.davinciresolve")
            || identifier.hasPrefix("com.blackmagicdesign.davinciresolve")
            || name == "davinci resolve" || name == "davinci resolve studio"
    }

    static func checkClosed() throws {
        guard !NSWorkspace.shared.runningApplications.contains(where: isResolve) else {
            throw BackupError(L("Quit DaVinci Resolve before backing up the database.", "Beende DaVinci Resolve vor dem Backup der Datenbank."))
        }
    }

    func validateRoot() throws {
        try target.check()
        let fm = FileManager.default
        if (try? fm.destinationOfSymbolicLink(atPath: root.path)) != nil {
            throw BackupError(L("DR_Backup cannot be a symbolic link.", "DR_Backup darf kein symbolischer Link sein."))
        }
        if let info = try? fm.attributesOfItem(atPath: root.path) {
            let parent = try fm.attributesOfItem(atPath: target.path)
            guard info[.type] as? FileAttributeType == .typeDirectory,
                  info[.systemNumber] as? NSNumber == parent[.systemNumber] as? NSNumber else {
                throw BackupError(L("DR_Backup must be a folder on the selected volume.", "DR_Backup muss ein Ordner auf dem ausgewählten Datenträger sein."))
            }
        }
    }

    func prepare(source: Volume) throws {
        try Self.checkClosed()
        try source.check()
        try validateRoot()
        guard !root.path.hasPrefix(source.path + "/"), root.path != source.path,
              !source.path.hasPrefix(root.path + "/") else {
            throw BackupError(L("Select a destination outside the Resolve database and DR_Backup.", "Wähle einen Zielordner außerhalb der Resolve-Datenbank und von DR_Backup."))
        }
        let fm = FileManager.default
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
        try fm.createDirectory(at: staging, withIntermediateDirectories: false)
    }

    func copyPreferences(rsync: Rsync, verify: Bool, control: RunControl,
                         roots: [(String, URL)] = Self.preferenceRoots, report: (String) -> Void) throws {
        let includes = extras.includes
        guard !includes.isEmpty else { return }
        let filters = includes.map { "--include=/" + $0 } + ["--exclude=*"]
        for (name, path) in roots {
            try control.checkpoint()
            do {
                _ = try FileManager.default.attributesOfItem(atPath: path.path)
            } catch let error as NSError where error.domain == NSCocoaErrorDomain &&
                [NSFileNoSuchFileError, NSFileReadNoSuchFileError].contains(error.code) {
                report(L("Resolve preferences: source missing: ", "Resolve-Einstellungen: Quelle fehlt: ") + path.path)
                continue
            }
            try Self.checkClosed()
            try validateRoot()
            let destination = staging.appendingPathComponent("Resolve Preferences/" + name, isDirectory: true)
            try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: true)
            report(L("Resolve preferences: ", "Resolve-Einstellungen: ") + path.path)
            let args = rsync.arguments(source: path, destination: destination, dryRun: false, filters: filters)
            let code = try rsync.run(args, control: control, line: report)
            guard code == 0 else { throw BackupError(L("Some Resolve preferences could not be backed up (rsync exit code \(code)).", "Resolve-Einstellungen konnten nicht vollständig gesichert werden (rsync-Exit-Code \(code)).")) }
            if verify { try rsync.verify(source: path, destination: destination, control: control, filters: filters, report: report) }
        }
    }

    static let preferenceRoots: [(String, URL)] = {
        let relative = "Library/Preferences/Blackmagic Design/DaVinci Resolve"
        return [
            ("User", FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(relative)),
            ("System", URL(fileURLWithPath: "/").appendingPathComponent(relative))
        ]
    }()

    func discardStaging() {
        guard (try? validateRoot()) != nil else { return }
        try? FileManager.default.removeItem(at: staging)
    }

    func publish() throws -> String {
        try validateRoot()
        try Self.checkClosed()
        let fm = FileManager.default
        let clock = DateFormatter()
        clock.locale = Locale(identifier: "en_US_POSIX")
        clock.timeZone = TimeZone(secondsFromGMT: 0)
        clock.dateFormat = "yyyy-MM-dd_HH-mm-ss-SSS"
        let name = "Resolve_" + clock.string(from: Date()) + "_" + id.uuidString
        let destination = root.appendingPathComponent(name, isDirectory: true)
        let marker = ".diskbackup-resolve-version"
        try name.write(to: staging.appendingPathComponent(marker), atomically: true, encoding: .utf8)
        try fm.moveItem(at: staging, to: destination)

        guard retention > 0 else { return name }
        do {
            let candidates = try fm.contentsOfDirectory(
                at: root, includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey, .volumeIdentifierKey]
            )
            let rootVolume = try root.resourceValues(forKeys: [.volumeIdentifierKey]).volumeIdentifier
            let versions = candidates.filter { url in
                let candidate = url.lastPathComponent
                guard candidate.hasPrefix("Resolve_"), UUID(uuidString: String(candidate.suffix(36))) != nil,
                      let info = try? url.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey, .volumeIdentifierKey]),
                      info.isDirectory == true, info.isSymbolicLink == false,
                      info.volumeIdentifier?.isEqual(rootVolume) == true,
                      let attributes = try? fm.attributesOfItem(atPath: url.appendingPathComponent(marker).path),
                      attributes[.type] as? FileAttributeType == .typeRegular,
                      (attributes[.size] as? NSNumber)?.intValue == candidate.utf8.count,
                      (try? String(contentsOf: url.appendingPathComponent(marker), encoding: .utf8)) == candidate else {
                    return false
                }
                return true
            }.sorted { $0.lastPathComponent > $1.lastPathComponent }
            let older = versions.filter { $0.lastPathComponent != name }.dropFirst(retention - 1)
            for old in older { try fm.removeItem(at: old) }
            return name
        } catch {
            return name + L(" · Some older versions could not be removed: ", " · Ältere Versionen konnten nicht vollständig entfernt werden: ") + error.localizedDescription
        }
    }
}

enum BackupAccess {
    static func fullDiskAccessDenied() -> Bool {
        // Ask the OS to open a protected user location; never read its contents.
        let path = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/com.apple.TCC/TCC.db").path
        let handle = open(path, O_RDONLY | O_CLOEXEC)
        if handle >= 0 { close(handle); return false }
        return errno == EPERM
    }

    static func permissionError(_ error: Error) -> Bool {
        let failure = error as NSError
        if failure.domain == NSPOSIXErrorDomain { return [Int(EPERM), Int(EACCES)].contains(failure.code) }
        if failure.domain == NSCocoaErrorDomain,
           [NSFileReadNoPermissionError, NSFileWriteNoPermissionError].contains(failure.code) { return true }
        if let cause = failure.userInfo[NSUnderlyingErrorKey] as? NSError { return permissionError(cause) }
        return false
    }

    static func denied(in report: String) -> Bool {
        report.split(separator: "\n").contains {
            !$0.hasPrefix("DB|") && ($0.contains("Permission denied") || $0.contains("Operation not permitted"))
        }
    }
}
