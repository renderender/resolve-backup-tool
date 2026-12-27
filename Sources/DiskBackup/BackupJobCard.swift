import SwiftUI

extension BackupModel.Phase {
    var symbol: String {
        switch self {
        case .idle: return "clock"
        case .comparing: return "magnifyingglass"
        case .ready: return "list.bullet.clipboard"
        case .copying: return "arrow.down.circle.fill"
        case .verifying: return "checkmark.shield"
        case .success: return "checkmark.circle.fill"
        case .incomplete, .partial: return "exclamationmark.triangle.fill"
        case .failed: return "xmark.circle.fill"
        case .stopped: return "stop.circle.fill"
        }
    }

    var tint: Color {
        switch self {
        case .copying, .comparing, .verifying: return .teal
        case .success: return .green
        case .incomplete, .partial: return .orange
        case .failed: return .red
        case .idle, .ready, .stopped: return .secondary
        }
    }
}

struct BackupJobCard: View {
    @AppStorage(AppLanguage.storageKey) private var selectedLanguage = AppLanguage.english
    let job: BackupModel.Job
    let index: Int
    let target: Volume?
    let previousRate: Double?
    let busy: Bool
    let paused: Bool
    let activeTime: () -> TimeInterval
    let remove: () -> Void

    var body: some View {
        let _ = selectedLanguage
        VStack(alignment: .leading, spacing: 9) {
            HStack(alignment: .top, spacing: 10) {
                Image(systemName: job.resolve != nil ? "film.stack.fill" : (job.volume.isFolder ? "folder.fill" : "externaldrive.fill"))
                    .foregroundStyle(job.phase.tint)
                    .frame(width: 27, height: 27)
                    .background(job.phase.tint.opacity(0.10), in: RoundedRectangle(cornerRadius: 7))
                VStack(alignment: .leading, spacing: 3) {
                    Text("\(index + 1). \(job.volume.name)").font(.headline)
                    Text(job.resolve?.root.path ?? target.map { BackupPaths(source: job.volume, target: $0).destination.path } ?? job.volume.path)
                        .font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                        .textSelection(.enabled)
                }
                Spacer()
                Label(paused ? L("Paused", "Pausiert") : (job.phase == .idle ? L("Waiting", "Wartet") : job.phase.text),
                      systemImage: paused ? "pause.circle.fill" : job.phase.symbol)
                    .font(.caption.weight(.semibold))
                    .padding(.horizontal, 8).padding(.vertical, 5)
                    .foregroundStyle(job.phase.tint)
                    .background(job.phase.tint.opacity(0.10), in: Capsule())
                if !busy {
                    Button(action: remove) { Image(systemName: "xmark.circle") }
                        .buttonStyle(.borderless)
                        .accessibilityLabel(L("Remove \(job.volume.name)", "\(job.volume.name) entfernen"))
                }
            }
            if job.phase == .copying {
                Divider()
                if let expected = job.comparison?.filesToTransfer, job.completePlan,
                   job.transfer.completedFiles <= expected {
                    Text(L("\(job.transfer.completedFiles.formatted()) / \(expected.formatted()) files", "\(job.transfer.completedFiles.formatted()) / \(expected.formatted()) Dateien"))
                        .font(.headline.monospacedDigit())
                } else {
                    Text(L("\(job.transfer.completedFiles.formatted()) files copied", "\(job.transfer.completedFiles.formatted()) Dateien kopiert"))
                        .font(.headline.monospacedDigit())
                }
                fileActivity
                if let fraction = job.fraction {
                    HStack {
                        ProgressView(value: fraction).tint(job.phase.tint)
                            .accessibilityLabel(L("Data transfer progress", "Datenfortschritt"))
                        Text("\(Int(fraction * 100)) %").font(.headline.monospacedDigit())
                    }
                } else if !paused {
                    ProgressView().tint(job.phase.tint).accessibilityLabel(job.phase.text)
                }
                TimelineView(.periodic(from: .now, by: 1)) { _ in
                    copyMetrics
                }
            } else if let elapsed = job.elapsed {
                let percent = job.fraction.map { "\(Int($0 * 100)) % · " } ?? ""
                Text(L("\(percent)Duration: \(duration(elapsed))", "\(percent)Dauer \(duration(elapsed))")).font(.caption.monospacedDigit())
            } else if let estimate = job.estimate(using: previousRate) {
                Text(L("Estimated copy time: \(duration(estimate))", "Kopierdauer ca. \(duration(estimate))")).font(.caption.monospacedDigit())
            } else if job.phase == .ready, job.comparison?.bytes ?? 0 > 0 {
                Text(L("A time estimate will appear once the transfer rate is known.", "Zeitschätzung sobald die Transferrate bekannt ist.")).font(.caption).foregroundStyle(.secondary)
            }
            if job.phase == .comparing || job.phase == .verifying {
                fileActivity
            }
            if !paused && (job.phase == .comparing || job.phase == .verifying) {
                ProgressView().tint(job.phase.tint).accessibilityLabel(job.phase.text)
            }
            if let plan = job.comparison, job.phase == .ready {
                Text(L("\(plan.new) new · \(plan.changed) changed · \(plan.unchanged) unchanged · \(formatBytes(plan.bytes))", "\(plan.new) neu · \(plan.changed) geändert · \(plan.unchanged) unverändert · \(formatBytes(plan.bytes))"))
                    .font(.caption).foregroundStyle(.secondary).monospacedDigit()
            } else if !job.detail.isEmpty {
                Text(job.detail).font(.caption).foregroundStyle(.secondary).textSelection(.enabled)
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(job.phase.tint.opacity(0.055), in: RoundedRectangle(cornerRadius: 11))
        .overlay {
            RoundedRectangle(cornerRadius: 11).strokeBorder(job.phase.tint.opacity(0.22))
        }
    }

    @ViewBuilder private var fileActivity: some View {
        if let activity = job.activity, !job.showPreferences {
            TimelineView(.periodic(from: .now, by: 0.25)) { _ in
                let item = activity.snapshot
                let age = max(0, activeTime() - item.time)
                VStack(alignment: .leading, spacing: 3) {
                    if item.path.isEmpty {
                        Text(L("Waiting for rsync to report a path…", "Warte auf die erste Pfadangabe von rsync …"))
                    } else {
                        let path = job.volume.url.appendingPathComponent(item.path, isDirectory: item.path.hasSuffix("/")).path
                            .replacingOccurrences(of: "\n", with: "␊").replacingOccurrences(of: "\r", with: "␍")
                        Text(item.transferring && age < 5
                             ? L("Copying", "Kopiere") : L("Last path reported by rsync", "Zuletzt von rsync gemeldeter Pfad"))
                        Text(verbatim: path)
                            .font(.system(.caption, design: .monospaced))
                            .lineLimit(1).truncationMode(.middle)
                            .help(path).textSelection(.enabled)
                    }
                    if !paused && age >= 5 {
                        Text(L("No new file or progress update for \(duration(age))",
                               "Seit \(duration(age)) keine neue Datei- oder Fortschrittsmeldung"))
                            .monospacedDigit()
                    }
                }
                .font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    private var copyMetrics: some View {
        HStack {
            if job.fraction != nil, let expected = job.comparison?.bytes {
                Text("\(formatBytes(job.transfer.bytes)) / \(formatBytes(expected))")
            } else {
                Text(L("\(formatBytes(job.transfer.bytes)) transferred", "\(formatBytes(job.transfer.bytes)) übertragen"))
            }
            if !job.transfer.speed.isEmpty { Text(job.transfer.speed) }
            Spacer()
            if let startedAt = job.startedAt {
                Text(L("Elapsed: \(duration(activeTime() - startedAt))", "Läuft \(duration(activeTime() - startedAt))"))
                    .foregroundStyle(.secondary)
            }
            if !paused, let estimate = job.estimate(using: previousRate) {
                Text(L("About \(duration(estimate)) remaining", "Noch ca. \(duration(estimate))")).fontWeight(.semibold)
            } else if !paused, let plan = job.comparison, plan.bytes > job.transfer.bytes {
                Text(L("Estimating time remaining", "Restzeit wird ermittelt")).foregroundStyle(.secondary)
            }
        }
        .font(.caption.monospacedDigit())
        .lineLimit(1)
    }

}
