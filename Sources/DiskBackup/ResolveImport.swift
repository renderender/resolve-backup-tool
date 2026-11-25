import Foundation
import Darwin

enum ResolveRestorePreference: String, CaseIterable, Identifiable, Hashable {
    case user, keyboard, system
    var id: Self { self }
    var label: String {
        switch self {
        case .user: return L("User preferences", "Benutzerpräferenzen")
        case .keyboard: return L("Keyboard mappings", "Tastaturbelegungen")
        case .system: return L("System preferences", "Systempräferenzen")
        }
    }
    var includes: [String] {
        switch self {
        case .user: return ResolveExtras(user: true).includes
        case .keyboard: return ResolveExtras(keyboard: true).includes
        case .system: return ResolveExtras(system: true).includes.filter { $0 != "dblist.conf" }
        }
    }
}

struct ResolveImport {
    struct PreferenceFile {
        let source: URL
        let destination: URL
        let kind: ResolveRestorePreference
    }

    let catalog: ResolveRestoreCatalog
    let version: ResolveRestoreCatalog.Version

    func preferences(roots: [(String, URL)] = ResolveBackup.preferenceRoots) throws -> [PreferenceFile] {
        try catalog.source.check()
        let fm = FileManager.default
        let base = version.directory.appendingPathComponent("Resolve Preferences", isDirectory: true)
        guard try directoryExists(base) else { return [] }
        return try roots.flatMap { name, destination -> [PreferenceFile] in
            let bundle = base.appendingPathComponent(name, isDirectory: true)
            guard try directoryExists(bundle) else { return [] }
            return try fm.contentsOfDirectory(at: bundle, includingPropertiesForKeys: nil).compactMap { url in
                guard let kind = ResolveRestorePreference.allCases.first(where: { kind in
                    kind.includes.contains { fnmatch($0, url.lastPathComponent, 0) == 0 }
                }), try regularFileExists(url) else { return nil }
                return PreferenceFile(source: url, destination: destination.appendingPathComponent(url.lastPathComponent),
                                      kind: kind)
            }
        }
    }

    struct ProductionDestination {
        let url: URL
        let existing: Volume?
    }

    static func productionDestination(for name: String, parent: URL = ResolveBackup.libraryDirectory,
                                      additionalParents: [URL] = [], chosenPath: String? = nil) throws -> ProductionDestination {
        guard ResolveBackup.standardLibraryNames.contains(name) else {
            throw BackupError(L("Unknown library type: ", "Unbekannter Bibliothekstyp: ") + name)
        }
        let found = try ResolveBackup.discoveredLibraries(parents: [parent] + additionalParents)
        if let chosenPath {
            guard let selected = found.first(where: { $0.path == chosenPath }) else {
                throw BackupError(L("The selected Resolve library is no longer available.", "Die ausgewählte Resolve-Bibliothek ist nicht mehr verfügbar."))
            }
            return ProductionDestination(url: selected.url, existing: selected)
        }
        if found.count > 1 {
            throw BackupError(L("Multiple Resolve libraries found. Select the active destination.", "Mehrere Resolve-Bibliotheken gefunden. Wähle das produktive Ziel aus."))
        }
        if let active = found.first { return ProductionDestination(url: active.url, existing: active) }
        return ProductionDestination(url: parent.appendingPathComponent(name, isDirectory: true), existing: nil)
    }

    static func detectedProductionDestination(for name: String, chosenPath: String? = nil) throws -> ProductionDestination {
        try productionDestination(for: name, additionalParents: [ResolveBackup.sharedLibraryDirectory], chosenPath: chosenPath)
    }

    func apply(selectedPreferences: Set<ResolveRestorePreference>, library: Bool, replacing: Bool,
               backupTarget: Volume?, roots: [(String, URL)] = ResolveBackup.preferenceRoots,
               localRoot: URL = ResolveRestoreCatalog.localRoot,
               production: ((String) throws -> ProductionDestination)? = nil,
               requireSafetyBackup: Bool = false) throws -> (library: URL?, previous: URL?, backup: URL?) {
        guard try catalog.versions().contains(version), library || !selectedPreferences.isEmpty,
              !replacing || library else {
            throw BackupError(L("Select an available version and at least one item.", "Wähle eine verfügbare Version und mindestens einen Inhalt aus."))
        }
        if replacing || !selectedPreferences.isEmpty { try requireResolveClosed() }
        let locate = production ?? { try Self.detectedProductionDestination(for: $0) }
        let destination = try replacing ? locate(version.library.lastPathComponent) : nil
        let active = destination?.existing
        if active != nil, requireSafetyBackup, backupTarget == nil {
            throw BackupError(L("Choose where to back up the existing library first.", "Die vorhandene Bibliothek benötigt zuerst ein Sicherungsziel."))
        }
        try active?.check()
        if let active {
            guard try active.url.resourceValues(forKeys: [.volumeIsInternalKey]).volumeIsInternal == true else {
                throw BackupError(L("The library being replaced must be on the internal drive.", "Die zu ersetzende Bibliothek muss auf dem internen Laufwerk liegen."))
            }
            let parent = active.url.deletingLastPathComponent()
            guard FileManager.default.isWritableFile(atPath: parent.path) else {
                throw BackupError(L("This macOS account cannot replace the library in “", "macOS erlaubt diesem Konto nicht, die Bibliothek in „") + parent.path + L("”.", "“ zu ersetzen."))
            }
        }
        let files = try preferences(roots: roots).filter { selectedPreferences.contains($0.kind) }
        guard Set(files.map(\.kind)) == selectedPreferences else {
            throw BackupError(L("At least one selected preference group is missing from this backup.", "Mindestens eine ausgewählte Einstellungsgruppe fehlt in dieser Sicherung."))
        }
        let previousBackup = try backupTarget.flatMap { target in try active.map { try safeguard($0, target: target) } }
        let restored = try library ? catalog.restore(version, into: localRoot) : nil
        let originals = try preparePreferences(files)
        let previous = try installPreferences(originals) {
            guard let destination, let restored else { return nil as URL? }
            try requireResolveClosed()
            let current = try locate(version.library.lastPathComponent)
            guard current.url.path == destination.url.path, current.existing == active else {
                throw BackupError(L("The active library path changed. Start the restore again.", "Der produktive Bibliothekspfad hat sich geändert. Starte die Wiederherstellung erneut."))
            }
            if let active {
                try active.check()
                try Self.swap(restored, with: active.url)
                return restored
            }
            try installNewLibrary(restored, at: destination.url)
            return nil
        }
        return (destination?.url ?? restored, previous, previousBackup)
    }

    private func installNewLibrary(_ restored: URL, at destination: URL) throws {
        let parent = destination.deletingLastPathComponent()
        guard parent.resolvingSymlinksInPath().path == parent.path else {
            throw BackupError(L("The active Resolve location points to a different folder.", "Der produktive Resolve-Pfad verweist auf einen anderen Ordner."))
        }
        try FileManager.default.createDirectory(at: parent, withIntermediateDirectories: true)
        guard try parent.resourceValues(forKeys: [.volumeIsInternalKey]).volumeIsInternal == true,
              parent.resolvingSymlinksInPath().path == parent.path else {
            throw BackupError(L("The active Resolve location must be on the internal drive.", "Der produktive Resolve-Pfad muss auf dem internen Laufwerk liegen."))
        }
        guard renamex_np(restored.path, destination.path, UInt32(RENAME_EXCL)) == 0 else {
            throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno))
        }
    }

    private func safeguard(_ active: Volume, target: Volume) throws -> URL {
        let name = active.url.lastPathComponent == "Resolve Project Library"
            ? "Resolve Project Library" : "Resolve Disk Database"
        let backup = ResolveBackup(target: target, retention: 0, databaseName: name)
        try backup.prepare(source: active)
        defer { backup.discardStaging() }
        let rsync = Rsync.installed
        let code = try rsync.run(rsync.arguments(source: active.url, destination: backup.destination,
                                                 dryRun: false)) { _ in }
        guard code == 0 else {
            throw BackupError(L("The existing library could not be backed up (rsync \(code)).", "Die Sicherung der vorhandenen Bibliothek ist fehlgeschlagen (rsync \(code))."))
        }
        try active.check()
        try backup.validateRoot()
        try rsync.verify(source: active.url, destination: backup.destination, control: RunControl()) { _ in }
        return backup.root.appendingPathComponent(try backup.publish(), isDirectory: true)
    }

    private struct PreferenceChange {
        let destination: URL
        let old: Data?
        let new: Data
    }

    private func preparePreferences(_ files: [PreferenceFile]) throws -> [PreferenceChange] {
        try files.map { file in
            let destination = file.destination
            let parent = destination.deletingLastPathComponent()
            guard parent.resolvingSymlinksInPath().path == parent.path else {
                throw BackupError(L("The Resolve preferences folder points to a different path.", "Der Ordner für Resolve-Präferenzen verweist auf einen anderen Pfad."))
            }
            let old = try regularFileExists(destination) ? Data(contentsOf: destination) : nil
            return PreferenceChange(destination: destination, old: old, new: try Data(contentsOf: file.source))
        }
    }

    private func installPreferences<Result>(_ changes: [PreferenceChange], finish: () throws -> Result) throws -> Result {
        let fm = FileManager.default
        var applied: [PreferenceChange] = []
        do {
            for change in changes {
                try requireResolveClosed()
                try fm.createDirectory(at: change.destination.deletingLastPathComponent(), withIntermediateDirectories: true)
                try change.new.write(to: change.destination, options: .atomic)
                applied.append(change)
            }
            if !changes.isEmpty { try requireResolveClosed() }
            return try finish()
        } catch {
            let failure = error
            var rollbackFailures: [String] = []
            for change in applied.reversed() {
                do {
                    if let old = change.old {
                        try old.write(to: change.destination, options: .atomic)
                    } else {
                        try fm.removeItem(at: change.destination)
                    }
                } catch {
                    rollbackFailures.append(change.destination.path)
                }
            }
            if !rollbackFailures.isEmpty {
                throw BackupError(failure.localizedDescription + L(" Rollback failed: ", " Rücksetzen fehlgeschlagen: ") + rollbackFailures.joined(separator: ", "))
            }
            throw failure
        }
    }

    private func requireResolveClosed() throws {
        do { try ResolveBackup.checkClosed() } catch {
            throw BackupError(L("Quit DaVinci Resolve before restoring preferences or replacing a library.", "Beende DaVinci Resolve vor dem Einspielen von Präferenzen oder dem Ersetzen einer Bibliothek."))
        }
    }

    private func directoryExists(_ url: URL) throws -> Bool {
        try hasType(url, type: .typeDirectory)
    }

    private func regularFileExists(_ url: URL) throws -> Bool {
        try hasType(url, type: .typeRegular)
    }

    private func hasType(_ url: URL, type: FileAttributeType) throws -> Bool {
        do {
            let attributes = try FileManager.default.attributesOfItem(atPath: url.path)
            guard attributes[.type] as? FileAttributeType == type else {
                throw BackupError(L("Unexpected file type: ", "Unerwarteter Dateityp: ") + url.path)
            }
            return true
        } catch let error as NSError where error.domain == NSCocoaErrorDomain &&
            [NSFileNoSuchFileError, NSFileReadNoSuchFileError].contains(error.code) {
            return false
        }
    }

    static func swap(_ restored: URL, with active: URL) throws {
        try ResolveBackup.checkClosed()
        guard renamex_np(restored.path, active.path, UInt32(RENAME_SWAP)) == 0 else {
            let failure = NSError(domain: NSPOSIXErrorDomain, code: Int(errno))
            throw BackupError(L("The existing database could not be replaced. ", "Die vorhandene Datenbank konnte nicht ersetzt werden. ") + failure.localizedDescription)
        }
    }
}
