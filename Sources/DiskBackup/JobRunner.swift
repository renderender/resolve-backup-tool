import Foundation

// Keep only the latest item. A fast scan must not queue a UI event per path.
final class FileActivity: @unchecked Sendable {
    struct Snapshot {
        var path = ""
        var transferring = false
        var time: TimeInterval
    }

    private let lock = NSLock()
    private var latest = Snapshot(time: ProcessInfo.processInfo.systemUptime)

    var snapshot: Snapshot {
        lock.lock()
        defer { lock.unlock() }
        return latest
    }

    func record(_ item: ItemChange?, at time: TimeInterval, transferring: Bool = false) {
        lock.lock()
        defer { lock.unlock() }
        latest = Snapshot(path: item?.relativePath ?? "", transferring: transferring, time: time)
    }

    func progress(at time: TimeInterval) {
        lock.lock()
        defer { lock.unlock() }
        latest.time = time
    }
}

struct JobRunner {
    var activity = FileActivity()
    enum Event {
        case scanning(Int)
        case comparison(Comparison, incomplete: Bool, copyStartedAt: TimeInterval?)
        case progress(Transfer, startedAt: TimeInterval)
        case preferences
        case verification(Transfer)
    }

    struct Outcome {
        let phase: BackupModel.Phase
        let detail: String
        let transfer: Transfer?
        let elapsed: TimeInterval?
        let report: String
        let accessDenied: Bool
    }

    let paths: BackupPaths
    let resolve: ResolveBackup?
    let copy: Bool
    let verify: Bool
    let control: RunControl
    var rsync = Rsync.installed
    var excludedSystemFolders: Set<SystemFolderExclusion> = []

    // This runs on a worker thread because reading rsync's pipe blocks.
    func run(event: (Event) -> Void) -> Outcome {
        let destination = resolve?.destination ?? paths.destination
        let exclusions = resolve == nil && !paths.source.isFolder ? excludedSystemFolders : []
        let filters = SystemFolderExclusion.allCases.filter { exclusions.contains($0) }.map(\.rsyncFilter)
        var report = L("\(rsync.executable)\n\(paths.source.path) → \(resolve?.root.path ?? destination.path)\n\nComparison\n", "\(rsync.executable)\n\(paths.source.path) → \(resolve?.root.path ?? destination.path)\n\nVergleich\n")
        if !filters.isEmpty {
            report += L("Excluded at drive root: ", "Ausgeschlossen am Laufwerksstamm: ") +
                SystemFolderExclusion.allCases.filter { exclusions.contains($0) }.map(\.rawValue).joined(separator: ", ") + "\n"
        }
        var prepared = false
        defer { if prepared { resolve?.discardStaging() } }
        var copyStartedAt: TimeInterval?
        var progress = Transfer()

        func finish(_ phase: BackupModel.Phase, _ detail: String, _ snapshot: Transfer? = nil,
                    denied: Bool = false) -> Outcome {
            Outcome(phase: phase, detail: detail, transfer: snapshot,
                    elapsed: copyStartedAt.map { control.activeTime - $0 }, report: report,
                    accessDenied: denied || BackupAccess.denied(in: report))
        }

        do {
            try control.checkpoint()
            if let resolve {
                try resolve.prepare(source: paths.source)
                prepared = true
            } else {
                try paths.check()
            }
            var result = Comparison()
            let arguments = rsync.arguments(source: paths.source.url, destination: destination, dryRun: true,
                                           filters: filters, includeUnchanged: true)
            var lastScanUpdate: TimeInterval = 0
            let dryCode = try rsync.run(arguments, control: control, idleTimeout: 300) { line in
                guard let item = ItemChange(line) else {
                    report += line + "\n"
                    return
                }
                activity.record(item, at: control.activeTime)
                if !item.isUnchanged { report += line + "\n" }
                guard item.isFile else { return }
                result.add(item, destination: destination)
                let now = ProcessInfo.processInfo.systemUptime
                if now - lastScanUpdate >= 0.25 {
                    lastScanUpdate = now
                    event(.scanning(result.new + result.changed + result.unchanged))
                }
            }
            guard [0, 23, 24].contains(dryCode) else {
                throw BackupError(L("rsync comparison failed (exit code \(dryCode)).", "rsync-Vergleich fehlgeschlagen (Exit-Code \(dryCode))."))
            }
            let incomplete = dryCode != 0
            try control.checkpoint()
            if let resolve {
                try resolve.validateRoot()
                try ResolveBackup.checkClosed()
                guard !incomplete else { throw BackupError(L("The Resolve database could not be read in full.", "Die Resolve-Datenbank konnte nicht vollständig gelesen werden.")) }
            } else {
                try paths.check()
            }
            let startedAt = control.activeTime
            if copy {
                copyStartedAt = startedAt
                activity.record(nil, at: startedAt)
            }
            event(.comparison(result, incomplete: incomplete, copyStartedAt: copyStartedAt))
            guard copy else {
                let message = incomplete ? L("Some entries could not be read during comparison. See the log for details.", "Einige Einträge konnten beim Vergleich nicht gelesen werden. Details stehen im Protokoll.") :
                    L("\(result.new) new, \(result.changed) changed, \(result.unchanged) unchanged · \(formatBytes(result.bytes)).", "\(result.new) neu, \(result.changed) geändert, \(result.unchanged) unverändert · \(formatBytes(result.bytes)).")
                return finish(incomplete ? .incomplete : .ready, message)
            }

            report += L("\nBackup\n", "\nSicherung\n")
            var lastUpdate: TimeInterval = 0
            let code = try rsync.run(rsync.arguments(source: paths.source.url,
                                                     destination: destination, dryRun: false, filters: filters,
                                                     includeUnchanged: true), control: control) { line in
                let item = ItemChange(line)
                if let item {
                    activity.record(item, at: control.activeTime, transferring: item.transfersData)
                    if item.isUnchanged { return }
                }
                let updated = progress.update(line, item: item)
                if updated && item == nil { activity.progress(at: control.activeTime) }
                if !updated || line.hasPrefix("DB|") { report += line + "\n" }
                let now = ProcessInfo.processInfo.systemUptime
                if updated, now - lastUpdate >= 0.1 {
                    let snapshot = progress
                    lastUpdate = now
                    event(.progress(snapshot, startedAt: startedAt))
                }
            }
            if code == 0 {
                try control.checkpoint()
                if let resolve, !resolve.extras.includes.isEmpty {
                    event(.preferences)
                    try resolve.copyPreferences(rsync: rsync, verify: verify, control: control) {
                        report += $0 + "\n"
                    }
                    try control.checkpoint()
                }
                if verify {
                    if let resolve { try resolve.validateRoot() } else { try paths.check() }
                    report += L("\nChecksum verification\n", "\nVerifizierung per Prüfsumme\n")
                    activity.record(nil, at: control.activeTime)
                    event(.verification(progress))
                    try rsync.verify(source: paths.source.url, destination: destination, control: control, filters: filters, activity: activity) {
                        report += $0 + "\n"
                    }
                    report += L("Checksum verification passed.\n", "Prüfsummenprüfung erfolgreich.\n")
                }
                try control.checkpoint()
                if let resolve {
                    let name = try resolve.publish()
                    prepared = false
                    return finish(.success, L("Version saved: ", "Version gespeichert: ") + name + (verify ? L(" · Verified", " · Verifiziert") : ""), progress)
                } else {
                    try paths.check()
                    return finish(.success, L("\(formatBytes(progress.bytes)) transferred.", "\(formatBytes(progress.bytes)) übertragen.") + (verify ? L(" Verified.", " Verifiziert.") : ""), progress)
                }
            } else if resolve != nil {
                return finish(.failed, L("The Resolve version was not saved (rsync exit code \(code)).", "Die Resolve-Version wurde nicht gespeichert (rsync-Exit-Code \(code))."), progress)
            } else if code == 23 || code == 24 {
                let hint = report.contains("Permission denied") || report.contains("Operation not permitted")
                    ? L(" Check Full Disk Access and the permissions of the affected folders.", " Prüfe den Festplattenvollzugriff und die Zugriffsrechte der betroffenen Ordner.") : ""
                return finish(.partial, L("Some files could not be backed up (rsync exit code \(code)).", "Einige Dateien konnten nicht gesichert werden (rsync-Exit-Code \(code)).") + hint, progress)
            } else {
                return finish(.failed, L("rsync exited with code \(code).", "rsync wurde mit Exit-Code \(code) beendet."), progress)
            }
        } catch is JobStopped {
            return finish(.stopped, L("Job stopped.", "Job gestoppt."), copyStartedAt == nil ? nil : progress)
        } catch {
            return finish(.failed, error.localizedDescription, copyStartedAt == nil ? nil : progress,
                   denied: BackupAccess.permissionError(error))
        }
    }
}
