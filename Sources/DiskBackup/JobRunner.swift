import Foundation

// Keep only the latest item. A fast scan must not queue a UI event per path.
final class FileActivity: @unchecked Sendable {
    struct Snapshot {
        var path = ""
        var transferring = false
        var time: TimeInterval
        var unchanged = 0
        var checking = false
        var openFile: String?
        var activity: String?
        var verification: VerificationProgress?
        var io: RsyncSample.Rates?
        var expectedEntries: Int?
        var entries = 0
        var files = 0
        var reportedUnchanged = 0
        var checked: Int { files + max(0, unchanged - reportedUnchanged) }
        var processedEntries: Int { entries + max(0, unchanged - reportedUnchanged) }
        var fraction: Double? {
            guard let total = expectedEntries, total > 0, processedEntries <= total else { return nil }
            return Double(processedEntries) / Double(total)
        }
    }

    private let lock = NSLock()
    private var latest = Snapshot(time: ProcessInfo.processInfo.systemUptime)
    private var samples: [(time: TimeInterval, files: Int)] = []

    var snapshot: Snapshot {
        lock.lock()
        defer { lock.unlock() }
        return latest
    }

    // Sample at UI refresh cadence. Paused time is removed by RunControl.
    func metrics(at now: TimeInterval) -> (item: Snapshot, rate: Double?) {
        lock.lock()
        defer { lock.unlock() }
        if now > (samples.last?.time ?? -1) {
            samples.append((now, latest.checked))
        }
        while samples.count > 1 && samples[1].time <= now - 2 { samples.removeFirst() }
        guard let start = samples.first, now - start.time >= 0.5 else { return (latest, nil) }
        return (latest, Double(latest.checked - start.files) / (now - start.time))
    }

    // Openrsync counts directories and links in its list as well as regular files.
    func listMessage(_ line: String) -> Bool {
        if line.hasPrefix("Transfer starting: "), line.hasSuffix(" files"),
           let total = Int(line.dropFirst("Transfer starting: ".count).dropLast(6)), total > 0 {
            lock.lock()
            latest.expectedEntries = total
            lock.unlock()
            return true
        }
        return (line.hasPrefix("sent ") && line.hasSuffix(" bytes/sec")) ||
            (line.hasPrefix("total size is ") && line.contains("speedup is "))
    }

    func record(_ item: ItemChange?, at time: TimeInterval, transferring: Bool = false) {
        lock.lock()
        defer { lock.unlock() }
        guard let item else {
            latest = Snapshot(time: time)
            samples.removeAll(keepingCapacity: true)
            return
        }
        latest.entries += 1
        if item.isFile {
            latest.files += 1
            if item.isUnchanged { latest.reportedUnchanged += 1 }
        }
        latest.path = item.relativePath
        latest.transferring = transferring
        latest.checking = false
        latest.time = time
        latest.openFile = nil
        latest.activity = nil
    }

    func verifying(_ progress: VerificationProgress, at time: TimeInterval) {
        lock.lock()
        defer { lock.unlock() }
        latest.path = progress.path
        latest.files = progress.files
        latest.time = time
        latest.verification = progress
    }

    func sample(_ current: RsyncSample, previous: RsyncSample?, interval: TimeInterval) {
        let rates = previous.flatMap { current.rates(from: $0, interval: interval) }
        lock.lock()
        defer { lock.unlock() }
        latest.openFile = current.openFile
        latest.io = rates
        latest.activity = previous.flatMap { current.change(from: $0) }
    }

    // Apple's receiver reports skipped paths before the normal itemized output arrives.
    func receiverMessage(_ line: String, at time: TimeInterval) -> Bool {
        guard line.hasPrefix("rsync("), let end = line.firstIndex(of: ")"),
              line[end...].hasPrefix("): : ") else { return false }
        let message = line[end...].dropFirst(5)
        let skipped = ": skipping: up to date"
        let directory = ": updating directory"
        let unchanged = message.hasSuffix(skipped)
        if unchanged || message.hasSuffix(directory) {
            let path = String(message.dropLast(unchanged ? skipped.count : directory.count))
            lock.lock()
            latest.path = path
            latest.time = time
            latest.checking = true
            latest.transferring = false
            latest.openFile = nil
            latest.activity = nil
            if unchanged { latest.unchanged += 1 }
            lock.unlock()
        }
        return true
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
            let roots = [paths.source.path, destination.path]
            var result = Comparison()
            var plan = TransferPlan()
            let planCopy = copy && resolve == nil && FileManager.default.fileExists(atPath: destination.path)
            let arguments = rsync.listOptions + rsync.arguments(source: paths.source.url, destination: destination, dryRun: true,
                                           filters: filters, includeUnchanged: true)
            let comparisonStart = control.activeTime
            let dryCode = try rsync.run(arguments, control: control, idleTimeout: 300, activity: activity, roots: roots) { line in
                if !rsync.modern && activity.listMessage(line) { return }
                let parsed = ItemChange(line)
                if planCopy { plan.observe(parsed) }
                guard let item = parsed else {
                    report += line + "\n"
                    return
                }
                activity.record(item, at: control.activeTime)
                if !item.isUnchanged { report += line + "\n" }
                guard item.isFile else { return }
                result.add(item, destination: destination)
            }
            let comparisonSeconds = String(format: "%.2f", control.activeTime - comparisonStart)
            report += L("Comparison took \(comparisonSeconds) s · \(result.unchanged) unchanged files.\n",
                        "Vergleich dauerte \(comparisonSeconds) s · \(result.unchanged) unveränderte Dateien.\n")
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
            var pendingProgress = false
            func publishProgress() {
                guard pendingProgress else { return }
                pendingProgress = false
                lastUpdate = control.activeTime
                event(.progress(progress, startedAt: startedAt))
            }
            let list = plan.writeIfUseful(unchanged: result.unchanged, complete: !incomplete)
            defer {
                if let list { try? FileManager.default.removeItem(at: list.deletingLastPathComponent()) }
            }
            if list != nil {
                report += L("Using the comparison list (\(plan.count) entries).\n",
                            "Kopiere anhand der Vergleichsliste (\(plan.count) Einträge).\n")
            }
            let code: Int32
            if plan.canSkipCopy(complete: !incomplete) {
                report += L("No changes. Skipped the copy pass.\n", "Keine Änderungen. Kopierlauf übersprungen.\n")
                code = 0
            } else {
                let copyOptions = (list.map(TransferPlan.options) ?? []) + filters
                let verboseReceiver = list == nil && !rsync.modern && rsync.executable == "/usr/bin/rsync"
                code = try rsync.run((verboseReceiver ? ["-vvv"] : rsync.listOptions) + rsync.arguments(source: paths.source.url,
                                                         destination: destination, dryRun: false, filters: copyOptions,
                                                         includeUnchanged: true), control: control, activity: activity, roots: roots,
                                     onTick: publishProgress) { line in
                    if !rsync.modern && activity.listMessage(line) { return }
                    if verboseReceiver && activity.receiverMessage(line, at: control.activeTime) { return }
                    let item = ItemChange(line)
                    if let item {
                        activity.record(item, at: control.activeTime, transferring: item.transfersData)
                        if item.isUnchanged { return }
                    }
                    let updated = progress.update(line, item: item)
                    if updated && item == nil { activity.progress(at: control.activeTime) }
                    if !updated || line.hasPrefix("DB|") { report += line + "\n" }
                    if updated {
                        pendingProgress = true
                        if control.activeTime - lastUpdate >= 0.1 { publishProgress() }
                    }
                }
                publishProgress()
            }
            let copySeconds = String(format: "%.2f", control.activeTime - startedAt)
            report += L("Copy took \(copySeconds) s.\n", "Kopierlauf dauerte \(copySeconds) s.\n")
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
                    try rsync.verifyContents(source: paths.source.url, destination: destination, control: control, filters: filters, activity: activity) {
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
