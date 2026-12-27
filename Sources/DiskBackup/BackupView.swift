import AppKit
import SwiftUI
import UniformTypeIdentifiers

struct BackupView: View {
    @AppStorage(AppLanguage.storageKey) private var selectedLanguage = AppLanguage.english
    @ObservedObject var model: BackupModel
    @State private var hovering = false
    @State private var showLog = false

    var body: some View {
        let _ = selectedLanguage
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                HStack(spacing: 12) {
                    DiskBackupMark(size: 55)
                    Text("Resolve Backup Tool").font(.largeTitle.bold()).accessibilityAddTraits(.isHeader)
                    Spacer()
                    Button { model.showSettings = true } label: {
                        Image(systemName: "gearshape").font(.title3)
                    }
                    .accessibilityLabel(L("Settings", "Einstellungen"))
                    .help(L("Open settings", "Einstellungen öffnen"))
                }
                if !model.dropMessage.isEmpty {
                    Label(model.dropMessage, systemImage: "exclamationmark.triangle").foregroundStyle(.secondary)
                }
                driveSection
                resolveSection
                Divider()
                if !model.jobs.isEmpty {
                    VStack(alignment: .leading, spacing: 10) {
                        Text(L("Queue", "Warteschlange")).font(.headline)
                        ViewThatFits(in: .horizontal) {
                            if model.jobs.count > 1 {
                                wideQueue.frame(minWidth: 900)
                            }
                            VStack(spacing: 10) {
                                ForEach(model.jobs.indices, id: \.self) { index in jobCard(at: index) }
                            }
                        }
                    }
                }
                if model.activeIndex == nil, model.jobs.count > 1, !model.detail.isEmpty {
                    Label(model.detail, systemImage: model.phase.symbol)
                        .font(.callout).foregroundStyle(model.phase.tint)
                }

            }
            .padding(24)
            .frame(maxWidth: 1220)
            .frame(maxWidth: .infinity)
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            controls
        }
        .frame(minWidth: 720, minHeight: 440)
        .task { await model.checkAccessOnce() }
        .onReceive(NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.didLaunchApplicationNotification)
            .receive(on: DispatchQueue.main)) {
            model.resolveLaunched($0)
        }
        .alert(L("Resolve Backup Tool needs access", "Resolve Backup Tool fehlt ein Zugriff"), isPresented: $model.accessNotice) {
            Button(L("Open System Settings", "Systemeinstellungen öffnen"), action: model.openFullDiskAccess)
            Button(L("Later", "Später"), role: .cancel) {}
        } message: {
            Text(L("macOS denied access. Add Resolve Backup Tool in Privacy & Security → Full Disk Access, then reopen the app. If access is already enabled, check the permissions of the affected files or folders.", "macOS hat einen Zugriff verweigert. Füge Resolve Backup Tool unter „Datenschutz & Sicherheit → Festplattenvollzugriff“ hinzu und starte es neu. Wenn der Zugriff bereits aktiv ist, prüfe die Zugriffsrechte der betroffenen Dateien oder Ordner."))
        }
        .alert(L("Full verification recommended", "Vollprüfung empfohlen"), isPresented: $model.showVerificationReminder) {
            Button(L("Schedule for the next run", "Für nächsten Lauf vormerken"), action: model.scheduleVerification)
            Button(L("Later", "Später"), role: .cancel) {}
        } message: {
            Text(L("Ten backups have completed without full verification. The next run can compare checksums even for unchanged files on the source and destination.", "Zehn Backup-Läufe ohne Vollprüfung sind abgeschlossen. Beim nächsten Lauf kann das Tool auch unveränderte Dateien auf Quelle und Ziel per Prüfsumme vergleichen."))
        }
        .sheet(isPresented: $model.showSettings) {
            BackupSettingsView(options: $model.options, retention: Binding(
                get: { model.retention }, set: { model.setRetention($0) }
            ), retentionLocked: model.busy)
        }
        .sheet(isPresented: $showLog) {
            VStack(alignment: .leading, spacing: 12) {
                Text(L("Log", "Protokoll")).font(.title2.bold())
                ScrollView {
                    Text(verbatim: model.log.count > 60_000 ? "…\n" + String(model.log.suffix(60_000)) : model.log)
                        .font(.system(.caption, design: .monospaced))
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                HStack {
                    Button(L("Save log…", "Protokoll speichern …"), action: model.saveLog)
                    Spacer()
                    Button(L("Close", "Schließen")) { showLog = false }.keyboardShortcut(.cancelAction)
                }
            }
            .padding(20)
            .frame(width: 650, height: 440)
        }
    }

    private var driveSection: some View {
        destinationRow {
            VStack(spacing: 5) {
                Image(systemName: "externaldrive.fill").font(.system(size: 23)).foregroundStyle(.teal)
                    .accessibilityHidden(true)
                Text(L("Drives / Folders", "Laufwerke / Ordner")).font(.caption.weight(.semibold))
            }
        } details: {
            TargetDriveView(volume: model.target, busy: model.busy, detail: model.target?.path ?? L("No destination drive selected", "Kein Ziellaufwerk ausgewählt"),
                            accessibilityTitle: L("Backup destination for drives and folders", "Backup-Ziel für Laufwerke und Ordner"), choose: model.chooseTarget)
        } middle: {
            Color.clear
        } trailing: {
            VStack(spacing: 5) {
                Image(systemName: "tray.and.arrow.down.fill").foregroundStyle(.teal)
                    .accessibilityHidden(true)
                Text(L("Drop here", "Hierher ziehen")).font(.caption.weight(.semibold))
            }
            .frame(maxWidth: .infinity, minHeight: 57)
            .background(Color.teal.opacity(hovering ? 0.19 : 0.05), in: RoundedRectangle(cornerRadius: 8))
            .overlay {
                RoundedRectangle(cornerRadius: 8)
                    .strokeBorder(Color.teal.opacity(0.55), style: StrokeStyle(lineWidth: 1, dash: [4, 3]))
            }
            .accessibilityLabel(L("Drop drives and folders here", "Laufwerke und Ordner hierher ziehen"))
            .onDrop(of: [.fileURL], isTargeted: $hovering, perform: model.drop)
        }
    }

    private var resolveSection: some View {
        destinationRow {
            Button(action: model.runResolve) {
                VStack(spacing: 4) {
                    ResolveColorMark().scaleEffect(1.2).padding(.bottom, 2)
                    Text("Database\n& preferences")
                        .font(.caption.weight(.semibold)).multilineTextAlignment(.center)
                }
                .padding(.vertical, 4)
                .frame(maxWidth: .infinity)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(model.busy)
            .accessibilityLabel(L("Back up the Resolve database and preferences", "Resolve-Datenbank und Einstellungen sichern"))
            .help(L("Start a Resolve backup now", "Resolve-Backup sofort starten"))
        } details: {
            TargetDriveView(volume: model.resolveTarget, busy: model.busy,
                            detail: model.resolveTarget.map { $0.url.appendingPathComponent("DR_Backup").path }
                                ?? L("No Resolve destination selected", "Kein Resolve-Ziel ausgewählt"),
                            accessibilityTitle: L("Resolve backup destination", "Backup-Ziel für Resolve"),
                            choose: { _ = model.chooseResolveTarget() })
        } middle: {
            Toggle("Backup", isOn: $model.includeResolve)
                .toggleStyle(.checkbox)
                .disabled(model.busy)
                .help(L("Include Resolve in the next backup run", "Resolve beim nächsten Backup-Lauf einschließen"))
        } trailing: {
            VStack(spacing: 5) {
                Button { model.showSettings = true } label: {
                    Label(L("Version retention", "Versionierung"), systemImage: "gearshape")
                }
                Text(retentionLabel(model.retention))
                    .font(.caption).foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity)
        }
    }

    private func destinationRow<Icon: View, Details: View, Middle: View, Trailing: View>(
        @ViewBuilder icon: () -> Icon, @ViewBuilder details: () -> Details,
        @ViewBuilder middle: () -> Middle, @ViewBuilder trailing: () -> Trailing
    ) -> some View {
        HStack(spacing: 14) {
            icon().frame(width: 100)
            Divider()
            details().disabled(model.busy).frame(maxWidth: .infinity, alignment: .leading)
            middle().frame(width: 69, height: 20, alignment: .leading)
            Divider()
            trailing().frame(width: 144)
        }
        .padding(12)
        .frame(minHeight: 96)
        .fixedSize(horizontal: false, vertical: true)
        .background(Color.secondary.opacity(0.035), in: RoundedRectangle(cornerRadius: 11))
        .overlay {
            RoundedRectangle(cornerRadius: 11).strokeBorder(Color.secondary.opacity(0.24))
        }
    }

    private var wideQueue: some View {
        let indices = Array(model.jobs.indices)
        let before = indices.prefix { $0 != model.activeIndex }
        let after = indices.dropFirst(before.count + (model.activeIndex == nil ? 0 : 1))
        return Grid(alignment: .topLeading, horizontalSpacing: 10, verticalSpacing: 10) {
            pairedRows(Array(before))
            if let active = model.activeIndex {
                GridRow { jobCard(at: active).gridCellColumns(2) }
            }
            pairedRows(Array(after))
        }
    }

    private func pairedRows(_ indices: [Int]) -> some View {
        ForEach(Array(stride(from: 0, to: indices.count, by: 2)), id: \.self) { offset in
            GridRow {
                jobCard(at: indices[offset])
                if indices.indices.contains(offset + 1) {
                    jobCard(at: indices[offset + 1])
                } else {
                    Color.clear.frame(maxWidth: .infinity).gridCellUnsizedAxes(.vertical)
                }
            }
        }
    }

    private func jobCard(at index: Int) -> some View {
        let job = model.jobs[index]
        return BackupJobCard(job: job, index: index, target: model.target,
                             previousRate: job.resolve == nil ? model.previousRate : nil,
                             busy: model.busy, paused: model.paused && model.activeIndex == index,
                             activeTime: { model.activeTime }) {
            model.remove(job)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func overallBar(_ progress: BackupModel.OverallProgress) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack {
                Text(progress.bytes == nil ? L("Job queue", "Warteschlange") : L("Overall transfer", "Gesamte Übertragung")).fontWeight(.semibold)
                Text(L("\(progress.finished) / \(progress.total) jobs completed", "\(progress.finished) / \(progress.total) Jobs abgeschlossen"))
                if let bytes = progress.bytes {
                    Text("· \(formatBytes(bytes.done)) / \(formatBytes(bytes.total))")
                }
                Spacer()
                if model.paused {
                    Text(L("Paused", "Pausiert"))
                } else if let eta = progress.eta {
                    Text(L("About \(duration(eta)) of copying left", "Kopierzeit noch ca. \(duration(eta))")).fontWeight(.semibold)
                } else if progress.bytes == nil {
                    Text(L("Time remaining unavailable", "Restzeit noch offen")).foregroundStyle(.secondary)
                }
            }
            .font(.caption.monospacedDigit())
            ProgressView(value: progress.fraction)
                .tint(.teal)
                .accessibilityLabel(progress.bytes == nil ? L("Completed jobs", "Abgeschlossene Jobs") : L("Data transferred across all jobs", "Übertragene Daten aller Jobs"))
        }
        .padding(.horizontal, 24)
        .padding(.bottom, 12)
    }

    private var controls: some View {
        VStack(spacing: 0) {
            Divider()
            HStack {
                Button(L("Compare", "Vergleichen")) { model.run(copy: false) }
                    .disabled(!model.hasStandardJobs || model.target == nil || model.busy)
                Button(L("Start backup", "Backup starten")) { model.run(copy: true) }
                    .buttonStyle(.borderedProminent)
                    .disabled(model.busy || (!model.hasStandardJobs && !model.includeResolve)
                              || (model.hasStandardJobs && model.target == nil))
                Button(model.paused ? L("Resume", "Fortsetzen") : L("Pause", "Pausieren"), action: model.togglePause)
                    .disabled(model.activeIndex == nil || model.stopping)
                Button(L("Stop job", "Job stoppen")) { model.stopJob() }
                    .help(L("Stop the active job and continue with the queue.", "Stoppt den aktiven Job und lässt die Warteschlange weiterlaufen."))
                    .disabled(model.activeIndex == nil || model.stopping)
                Button(L("Stop all", "Alles stoppen"), role: .destructive) { model.stopJob(all: true) }
                    .disabled(model.activeIndex == nil)
                Spacer()
                if model.verificationReminder.scheduled {
                    Image(systemName: "checkmark.shield")
                        .help(L("Full verification scheduled for the next run with drives or folders", "Vollprüfung für den nächsten Lauf mit Laufwerken oder Ordnern vorgemerkt"))
                        .accessibilityLabel(L("Full verification scheduled", "Vollprüfung vorgemerkt"))
                }
                if model.completing { ProgressView().controlSize(.small).accessibilityLabel(L("Finishing backup actions", "Abschlussaktionen laufen")) }
                Button(L("Log…", "Protokoll …")) { showLog = true }.disabled(model.log.isEmpty || model.busy)
            }
            .padding(.horizontal, 24).padding(.vertical, 14)
            if let progress = model.overallProgress { overallBar(progress) }
        }
        .background(.regularMaterial)
    }

    private func retentionLabel(_ value: Int) -> String {
        switch value {
        case 0: return L("Keep all versions", "Unbegrenzt behalten")
        case 1: return L("Keep 1 version", "1 Version behalten")
        default: return L("Keep \(value) versions", "\(value) Versionen behalten")
        }
    }

}
