import AppKit
import SwiftUI
import UniformTypeIdentifiers

@MainActor
final class BackupModel: ObservableObject {
    enum Phase: Equatable {
        case idle, comparing, ready, incomplete, copying, verifying, success, partial, failed, stopped
        var text: String {
            switch self {
            case .idle: return L("Ready", "Bereit")
            case .comparing: return L("Comparing…", "Vergleich läuft …")
            case .ready: return L("Comparison complete", "Vergleich abgeschlossen")
            case .incomplete: return L("Comparison incomplete", "Vergleich unvollständig")
            case .copying: return L("Backing up…", "Backup läuft …")
            case .verifying: return L("Verifying…", "Verifizierung läuft …")
            case .success: return L("Backup complete", "Backup erfolgreich")
            case .partial: return L("Backup partially complete", "Backup teilweise erfolgreich")
            case .failed: return L("Operation failed", "Vorgang fehlgeschlagen")
            case .stopped: return L("Stopped", "Gestoppt")
            }
        }
    }

    struct Job: Identifiable {
        let id: UUID
        let volume: Volume
        var resolve: ResolveBackup?
        var phase: Phase = .idle
        var detail = ""
        var comparison: Comparison?
        var transfer = Transfer()
        var activity: FileActivity?
        var showPreferences = false
        var startedAt: TimeInterval?
        var elapsed: TimeInterval?
        var sampleTime: TimeInterval = 0
        var completePlan = false

        init(volume: Volume, id: UUID = UUID()) {
            self.volume = volume
            self.id = id
        }

        var fraction: Double? {
            if phase == .success { return 1 }
            guard completePlan, let bytes = comparison?.bytes, bytes > 0,
                  phase == .copying || elapsed != nil, transfer.bytes <= bytes else { return nil }
            return Double(transfer.bytes) / Double(bytes)
        }

        func estimate(using previousRate: Double?) -> TimeInterval? {
            guard completePlan, let bytes = comparison?.bytes, bytes > transfer.bytes else { return nil }
            let rate = sampleTime >= 1 && transfer.bytes > 0 ? Double(transfer.bytes) / sampleTime : previousRate
            guard let rate, rate > 0 else { return nil }
            return Double(bytes - transfer.bytes) / rate
        }
    }

    @Published var jobs: [Job] = []
    @Published private(set) var activeIndex: Int?
    @Published private(set) var loadingDrop = false
    @Published private(set) var dropMessage = ""
    @Published var target: Volume?
    @Published var phase: Phase = .idle
    @Published private(set) var previousRate: Double?
    @Published var detail = ""
    @Published var log = ""
    @Published private(set) var resolveTarget: Volume?
    @Published private(set) var retention = 0
    @Published private(set) var paused = false
    @Published private(set) var stopping = false
    @Published var accessNotice = false
    @Published var showSettings = false
    @Published var showVerificationReminder = false
    @Published private(set) var verificationReminder = VerificationReminder() {
        didSet {
            if let data = try? JSONEncoder().encode(verificationReminder) {
                UserDefaults.standard.set(data, forKey: Self.verificationReminderKey)
            }
        }
    }
    private static let verificationReminderKey = "verification-reminder"
    @Published var options = BackupOptions() {
        didSet {
            if let encoded = try? JSONEncoder().encode(options) {
                UserDefaults.standard.set(encoded, forKey: Self.optionsKey)
            }
        }
    }
    @Published private(set) var completing = false
    private var runOptions = BackupOptions()
    private var completionVolumes: [Volume] = []
    private var runIndices: [Int] = []
    private var runIsCopy = false

    struct OverallProgress {
        let finished: Int
        let total: Int
        let bytes: (done: Int64, total: Int64)?
        let eta: TimeInterval?

        var fraction: Double {
            if let bytes, bytes.total > 0 { return Double(bytes.done) / Double(bytes.total) }
            return Double(finished) / Double(total)
        }
    }

    var overallProgress: OverallProgress? {
        guard runIsCopy, let activeIndex, !runIndices.isEmpty else { return nil }
        let group = runIndices.map { jobs[$0] }
        let finished = group.filter { $0.phase == .success }.count
        let known = group.allSatisfy { $0.completePlan && $0.comparison != nil }
        let expected = group.reduce(Int64(0)) { $0 + ($1.comparison?.bytes ?? 0) }
        let done = group.reduce(Int64(0)) { $0 + $1.transfer.bytes }
        let byteProgress = known && expected > 0 && done <= expected ? (done: done, total: expected) : nil
        let active = jobs[activeIndex]
        let measuredRate = active.sampleTime >= 1 && active.transfer.bytes > 0
            ? Double(active.transfer.bytes) / active.sampleTime : previousRate
        let eta = byteProgress.flatMap { bytes in
            measuredRate.flatMap { rate in
                rate > 0 && bytes.done < bytes.total ? Double(bytes.total - bytes.done) / rate : nil
            }
        }
        return OverallProgress(finished: finished, total: group.count, bytes: byteProgress, eta: eta)
    }
    @Published var includeResolve = false
    private static let optionsKey = "backup-options"
    private var checkedAccess = false
    private var stopQueue = false
    private var stopMessage: String?
    private var control: RunControl?
    private static let targetKey = "backup-volume"
    private static let resolveTargetKey = "resolve-target"
    private static let retentionKey = "resolve-retention"

    init() {
        if let data = UserDefaults.standard.data(forKey: Self.targetKey),
           let saved = try? JSONDecoder().decode(Volume.self, from: data), saved.uuid != nil {
            target = saved
        }
        if let data = UserDefaults.standard.data(forKey: Self.resolveTargetKey) {
            resolveTarget = try? JSONDecoder().decode(Volume.self, from: data)
        }
        if let value = UserDefaults.standard.object(forKey: Self.retentionKey) as? Int,
           ResolveBackup.retentionOptions.contains(value) { retention = value }
        if let data = UserDefaults.standard.data(forKey: Self.verificationReminderKey),
           let saved = try? JSONDecoder().decode(VerificationReminder.self, from: data) {
            verificationReminder = saved
        }
        if let data = UserDefaults.standard.data(forKey: Self.optionsKey),
           let saved = try? JSONDecoder().decode(BackupOptions.self, from: data) { options = saved }
    }

    var hasStandardJobs: Bool { jobs.contains { $0.resolve == nil } }
    var activeTime: TimeInterval { control?.activeTime ?? ProcessInfo.processInfo.systemUptime }

    func checkAccessOnce() async {
        guard !checkedAccess else { return }
        checkedAccess = true
        if await Task.detached(priority: .utility, operation: BackupAccess.fullDiskAccessDenied).value {
            accessNotice = true
        }
    }

    func togglePause() {
        guard let control, !stopping else { return }
        paused.toggle()
        control.setPaused(paused)
    }

    func stopJob(all: Bool = false, reason: String? = nil) {
        guard let control else { return }
        if all { stopQueue = true }
        if let reason { stopMessage = reason }
        stopping = true
        paused = false
        control.stop()
    }

    func resolveLaunched(_ notification: Notification) {
        guard let index = activeIndex, jobs[index].resolve != nil,
              let app = notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication,
              ResolveBackup.isResolve(app) else { return }
        stopJob(reason: L("DaVinci Resolve opened during the backup. Quit Resolve and run the backup again.", "DaVinci Resolve wurde während des Backups geöffnet. Starte das Backup nach dem Beenden erneut."))
    }

    func chooseResolveTarget() -> Bool {
        guard !busy else { return false }
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.message = L("Select the folder where Resolve Backup Tool should create DR_Backup.", "Wähle den Ordner, in dem DiskBackup den Zielordner DR_Backup anlegt.")
        panel.prompt = L("Choose destination folder", "Zielordner auswählen")
        guard panel.runModal() == .OK, let url = panel.url else { return false }
        do {
            let destination = try Volume(url, allowFolder: true)
            resolveTarget = destination
            let data = try JSONEncoder().encode(destination)
            UserDefaults.standard.set(data, forKey: Self.resolveTargetKey)
            dropMessage = ""
            return true
        } catch {
            dropMessage = error.localizedDescription
            if BackupAccess.permissionError(error) { accessNotice = true }
            return false
        }
    }

    func setRetention(_ value: Int) {
        guard !busy, ResolveBackup.retentionOptions.contains(value) else { return }
        retention = value
        UserDefaults.standard.set(value, forKey: Self.retentionKey)
    }

    private func resolveJob() -> Job? {
        do {
            try ResolveBackup.checkClosed()
            let candidates = try ResolveBackup.discoveredLibraries()
            guard let first = candidates.first else {
                throw BackupError(L("No standard Resolve library found in ~/Library or /Library.", "Keine Resolve-Standardbibliothek in der Benutzer-Library oder in /Library gefunden."))
            }
            let source: Volume
            if candidates.count == 1 {
                source = first
            } else {
                guard let chosen = ResolveLibraryChoice(candidates).select() else { return nil }
                source = chosen
            }
            if resolveTarget == nil, !chooseResolveTarget() { return nil }
            guard let resolveTarget else { return nil }
            var job = Job(volume: source)
            job.resolve = ResolveBackup(target: resolveTarget, retention: retention,
                                        extras: options.resolveExtras ?? ResolveExtras(), databaseName: source.url.lastPathComponent)
            return job
        } catch {
            if BackupAccess.permissionError(error) { accessNotice = true }
            dropMessage = L("Resolve backup: ", "Resolve-Backup: ") + error.localizedDescription
            return nil
        }
    }

    func runResolve() {
        guard !busy, let job = resolveJob(), let destination = job.resolve?.target else { return }
        jobs.removeAll { $0.resolve != nil }
        jobs.append(job)
        let index = jobs.count - 1
        phase = .idle
        detail = ""
        dropMessage = ""
        log = ""
        runOptions = options
        runIndices = [index]
        completionVolumes = [job.volume, destination]
        runJob(at: index, target: destination, copy: true)
    }

    @Published var restoreInProgress = false
    var busy: Bool { activeIndex != nil || loadingDrop || completing || restoreInProgress }

    func openFullDiskAccess() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_AllFiles"),
           NSWorkspace.shared.open(url) { return }
        NSWorkspace.shared.open(URL(fileURLWithPath: "/System/Applications/System Settings.app"))
    }

    func chooseTarget() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        panel.directoryURL = URL(fileURLWithPath: "/Volumes", isDirectory: true)
        panel.prompt = L("Choose drive", "Laufwerk auswählen")
        panel.message = L("Select the destination drive itself.", "Wähle das Ziellaufwerk selbst aus.")
        guard !busy, panel.runModal() == .OK, let url = panel.url else { return }
        do {
            let volume = try Volume(url)
            if target != volume { previousRate = nil }
            target = volume
            if volume.uuid != nil, let data = try? JSONEncoder().encode(volume) {
                UserDefaults.standard.set(data, forKey: Self.targetKey)
            } else {
                UserDefaults.standard.removeObject(forKey: Self.targetKey)
            }
            resetResults()
        } catch {
            dropMessage = error.localizedDescription
            if BackupAccess.permissionError(error) { accessNotice = true }
        }
    }

    func drop(_ providers: [NSItemProvider]) -> Bool {
        guard !busy, !providers.isEmpty else { return false }
        loadingDrop = true
        let group = DispatchGroup()
        var results = Array<Result<URL, Error>?>(repeating: nil, count: providers.count)
        for (index, provider) in providers.enumerated() {
            group.enter()
            _ = provider.loadObject(ofClass: URL.self) { url, error in
                DispatchQueue.main.async {
                    if let url {
                        results[index] = .success(url)
                    } else {
                        results[index] = .failure(error ?? BackupError(L("A dropped item could not be read.", "Ein gezogenes Objekt konnte nicht gelesen werden.")))
                    }
                    group.leave()
                }
            }
        }
        group.notify(queue: .main) { [weak self] in
            guard let self else { return }
            self.enqueue(results.compactMap { $0 })
            self.loadingDrop = false
        }
        return true
    }

    func enqueue(_ selections: [Result<URL, Error>]) {
        var messages: [String] = []
        let previousCount = jobs.count
        for selection in selections {
            do {
                let volume = try Volume(selection.get(), allowFolder: true)
                if jobs.contains(where: { $0.resolve == nil && ($0.volume.path == volume.path ||
                    (!volume.isFolder && !$0.volume.isFolder && volume.uuid != nil && $0.volume.uuid == volume.uuid)) }) {
                    continue
                }
                if jobs.contains(where: { $0.resolve == nil && $0.volume.name.compare(volume.name, options: .caseInsensitive) == .orderedSame }) {
                    throw BackupError(L("“\(volume.name)” would use the same destination folder as another source.", "„\(volume.name)“ würde denselben Zielordner wie eine andere Quelle verwenden."))
                }
                jobs.append(Job(volume: volume))
            } catch {
                messages.append(error.localizedDescription)
                if BackupAccess.permissionError(error) { accessNotice = true }
            }
        }
        if jobs.count != previousCount { resetResults() }
        dropMessage = messages.joined(separator: "\n")
    }

    func remove(_ job: Job) {
        guard !busy else { return }
        jobs.removeAll { $0.id == job.id }
        resetResults()
    }

    private func resetResults(keepingPlans: Bool = false) {
        jobs = jobs.map { job in
            if job.resolve != nil { return job }
            var fresh = Job(volume: job.volume, id: job.id)
            if keepingPlans {
                fresh.comparison = job.comparison
                fresh.completePlan = job.completePlan
            }
            return fresh
        }
        phase = .idle
        detail = ""
        dropMessage = ""
        log = ""
    }

    func scheduleVerification() {
        verificationReminder.scheduled = true
    }

    func run(copy: Bool) {
        guard !busy, !hasStandardJobs || target != nil else { return }
        let include = copy && includeResolve
        guard hasStandardJobs || include else { return }
        var extra: Job?
        if include {
            guard let job = resolveJob() else { return }
            extra = job
        }
        resetResults(keepingPlans: copy)
        runIndices = jobs.indices.filter { jobs[$0].resolve == nil }
        completionVolumes = runIndices.map { jobs[$0].volume }
        if hasStandardJobs, let target { completionVolumes.append(target) }
        if let extra, let resolve = extra.resolve {
            jobs.removeAll { $0.resolve != nil }
            jobs.append(extra)
            runIndices = Array(jobs.indices)
            completionVolumes += [extra.volume, resolve.target]
            includeResolve = false
        }
        runOptions = options
        if copy && hasStandardJobs && verificationReminder.scheduled { runOptions.verify = true }
        guard let first = runIndices.first, let destination = jobs[first].resolve?.target ?? target else { return }
        runJob(at: first, target: destination, copy: copy)
    }

    private func runJob(at index: Int, target: Volume, copy: Bool) {
        runIsCopy = copy
        let control = RunControl()
        self.control = control
        if paused { control.setPaused(true) }
        stopping = false
        stopMessage = nil
        activeIndex = index
        jobs[index].phase = .comparing
        jobs[index].detail = ""
        jobs[index].comparison = nil
        jobs[index].completePlan = false
        let paths = BackupPaths(source: jobs[index].volume, target: target)
        let resolve = jobs[index].resolve
        phase = .comparing
        detail = copy ? L("Checking for changes before copying.", "Prüfe Änderungen vor dem Start.") : ""
        let runner = JobRunner(paths: paths, resolve: resolve, copy: copy, verify: runOptions.verify, control: control,
                               excludedSystemFolders: runOptions.excludedSystemFolders ?? SystemFolderExclusion.defaults)
        jobs[index].activity = runner.activity
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let outcome = runner.run { event in
                DispatchQueue.main.async { [weak self] in
                    self?.apply(event, at: index, control: control)
                }
            }
            DispatchQueue.main.async { [weak self] in
                self?.finish(outcome, at: index, copy: copy)
            }
        }
    }

    private func apply(_ event: JobRunner.Event, at index: Int, control: RunControl) {
        switch event {
        case let .scanning(count):
            jobs[index].detail = L("\(count.formatted()) files compared", "\(count.formatted()) Dateien verglichen")
        case let .comparison(result, incomplete, copyStartedAt):
            jobs[index].comparison = result
            jobs[index].completePlan = !incomplete
            if let copyStartedAt {
                jobs[index].startedAt = copyStartedAt
                jobs[index].phase = .copying
                phase = .copying
                jobs[index].detail = incomplete ? L("The comparison was incomplete. The transfer size is an estimate.", "Der Vergleich war unvollständig. Die Übertragungsmenge ist eine Schätzung.") : ""
            }
        case let .progress(snapshot, startedAt):
            jobs[index].transfer = snapshot
            jobs[index].sampleTime = control.activeTime - startedAt
        case .preferences:
            jobs[index].showPreferences = true
            jobs[index].detail = L("Backing up Resolve preferences…", "Resolve-Einstellungen werden gesichert …")
        case let .verification(snapshot):
            jobs[index].showPreferences = false
            jobs[index].transfer = snapshot
            jobs[index].phase = .verifying
            jobs[index].detail = ""
            phase = .verifying
        }
    }

    private func finish(_ outcome: JobRunner.Outcome, at index: Int, copy: Bool) {
        jobs[index].activity = nil
        let phase = outcome.phase
        let message = phase == .stopped ? (stopMessage ?? outcome.detail) : outcome.detail
        if outcome.accessDenied { accessNotice = true }
        if let snapshot = outcome.transfer { jobs[index].transfer = snapshot }
        jobs[index].elapsed = outcome.elapsed
        if jobs[index].resolve == nil, phase == .success, let elapsed = outcome.elapsed, elapsed >= 1,
           let snapshot = outcome.transfer, snapshot.bytes > 0 {
            previousRate = Double(snapshot.bytes) / elapsed
        }
        if !log.isEmpty { log += "\n" }
        log += outcome.report + "\n" + message + "\n"
        jobs[index].phase = phase
        jobs[index].detail = message
        let pending = runIndices.filter { $0 > index }
        if stopQueue {
            for next in pending {
                jobs[next].phase = .stopped
                jobs[next].detail = L("Skipped by Stop all.", "Durch Alles stoppen übersprungen.")
                log += "\n" + jobs[next].volume.path + L(": skipped.\n", ": übersprungen.\n")
            }
            completeQueue(copy: copy, phase: .stopped, detail: message)
        } else if let next = pending.first, let destination = jobs[next].resolve?.target ?? target {
            runJob(at: next, target: destination, copy: copy)
        } else {
            completeQueue(copy: copy, phase: phase, detail: message)
        }
    }

    private func finishRun() {
        activeIndex = nil
        control = nil
        paused = false
        stopping = false
        stopQueue = false
    }

    private func completeQueue(copy: Bool, phase lastPhase: Phase, detail lastDetail: String) {
        let standard = runIndices.map { jobs[$0] }
        let wasStopped = stopQueue
        if copy, !wasStopped, standard.contains(where: { $0.resolve == nil }),
           standard.allSatisfy({ $0.phase == .success }),
           verificationReminder.recordSuccess(verified: runOptions.verify) {
            showVerificationReminder = true
        }
        finishRun()
        guard standard.count > 1 else {
            phase = lastPhase
            detail = lastDetail
            runCompletionIfNeeded(succeeded: copy && lastPhase == .success && !wasStopped)
            return
        }
        let complete = standard.filter { $0.phase == (copy ? .success : .ready) }.count
        let partial = standard.filter { $0.phase == .partial || $0.phase == .incomplete }.count
        let stopped = standard.filter { $0.phase == .stopped }.count
        let failed = standard.count - complete - partial - stopped
        if wasStopped || stopped == standard.count {
            phase = .stopped
        } else if failed == standard.count {
            phase = .failed
        } else if complete == standard.count {
            phase = copy ? .success : .ready
        } else {
            phase = copy ? .partial : .incomplete
        }
        detail = L("\(complete) completed · \(partial) incomplete · \(failed) failed · \(stopped) stopped", "\(complete) abgeschlossen · \(partial) unvollständig · \(failed) fehlgeschlagen · \(stopped) gestoppt")
        runCompletionIfNeeded(succeeded: copy && !wasStopped && complete == standard.count)
    }

    private func runCompletionIfNeeded(succeeded: Bool) {
        let options = runOptions
        guard succeeded, options.eject || options.sleep else { return }
        let volumes = completionVolumes
        completing = true
        Task {
            let outcome = await Task.detached(priority: .utility) {
                options.eject ? BackupCompletion.eject(volumes) : (messages: [], failed: false)
            }.value
            for message in outcome.messages { log += "\n" + message + "\n" }
            if outcome.failed {
                dropMessage = L("At least one drive could not be ejected. See the log for details.", "Mindestens ein Laufwerk konnte nicht ausgeworfen werden. Details stehen im Protokoll.")
            }
            if options.sleep && !outcome.failed {
                log += L("\nSleep requested.\n", "\nRuhezustand angefordert.\n")
                let failure = await Task.detached(priority: .utility, operation: BackupCompletion.sleep).value
                if let failure {
                    dropMessage = failure
                    log += failure + "\n"
                }
            }
            completing = false
        }
    }

    func saveLog() {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = L("DiskBackup-Log.txt", "DiskBackup-Protokoll.txt")
        panel.allowedContentTypes = [.plainText]
        guard panel.runModal() == .OK, let file = panel.url else { return }
        do {
            try log.write(to: file, atomically: true, encoding: .utf8)
        } catch {
            NSAlert(error: error).runModal()
        }
    }
}
