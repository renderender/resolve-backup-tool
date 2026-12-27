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
                    Text(L("\(job.transfer.completedFiles.formatted()) / \(expected.formatted()) files to copy", "\(job.transfer.completedFiles.formatted()) / \(expected.formatted()) Dateien zu kopieren"))
                        .font(.headline.monospacedDigit())
                } else {
                    Text(L("\(job.transfer.completedFiles.formatted()) files copied", "\(job.transfer.completedFiles.formatted()) Dateien kopiert"))
                        .font(.headline.monospacedDigit())
                }
                fileActivity
                TimelineView(.periodic(from: .now, by: 1)) { _ in
                    copyMetrics
                }
            } else if let elapsed = job.elapsed {
                let percent = job.fraction.map { "\(Int($0 * 100)) % · " } ?? ""
                Text(L("\(percent)Duration: \(duration(elapsed))", "\(percent)Dauer \(duration(elapsed))")).font(.caption.monospacedDigit())
            } else if job.phase == .ready, let estimate = job.estimate(using: previousRate) {
                Text(L("Estimated copy time: \(duration(estimate))", "Kopierdauer ca. \(duration(estimate))")).font(.caption.monospacedDigit())
            } else if job.phase == .ready, job.comparison?.bytes ?? 0 > 0 {
                Text(L("A time estimate will appear once the transfer rate is known.", "Zeitschätzung sobald die Transferrate bekannt ist.")).font(.caption).foregroundStyle(.secondary)
            }
            if job.phase == .comparing || job.phase == .verifying {
                fileActivity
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

    private func rateLabel(_ value: Double?) -> String {
        guard let value else { return "—" }
        if value == 0 { return "0 B/s" }
        let divisor = value >= 1_000_000 ? 1_000_000.0 : 1_000.0
        let unit = divisor == 1_000_000 ? "MB/s" : "KB/s"
        return (value / divisor).formatted(.number.precision(.fractionLength(1))) + " " + unit
    }

    private func metric(_ label: String, _ symbol: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Label(label, systemImage: symbol).font(.caption).foregroundStyle(.secondary)
            Text(verbatim: value).font(.system(.body, design: .rounded).weight(.semibold))
                .monospacedDigit().foregroundStyle(.primary).lineLimit(1).minimumScaleFactor(0.75)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder private func phaseBar(_ item: FileActivity.Snapshot) -> some View {
        let copying = job.phase == .copying
        let hasBytes = job.transfer.bytes > 0 || item.transferring && (job.comparison?.bytes ?? 0) > 0
        let scan = item.fraction
        let fraction = copying && hasBytes ? job.fraction : scan
        let title = copying && hasBytes ? L("Data transferred", "Daten übertragen") :
            (job.phase == .verifying ? L("Checking file list", "Dateiliste prüfen") :
            (copying ? L("Checking destination", "Ziel prüfen") : L("Comparison", "Vergleich")))
        VStack(alignment: .leading, spacing: 5) {
            HStack {
                Text(title).fontWeight(.semibold)
                if !(copying && hasBytes), let total = item.expectedEntries {
                    Text(L("\(item.processedEntries.formatted()) / \(total.formatted()) entries",
                           "\(item.processedEntries.formatted()) / \(total.formatted()) Einträge"))
                }
                Spacer()
                if let fraction {
                    Text(fraction.formatted(.percent.precision(.fractionLength(1))))
                        .font(.headline).foregroundStyle(.primary)
                }
            }.monospacedDigit()
            if let fraction {
                ProgressView(value: fraction).progressViewStyle(.linear).tint(job.phase.tint)
                    .accessibilityLabel(title)
            } else if !paused {
                ProgressView().progressViewStyle(.linear).tint(job.phase.tint).accessibilityLabel(title)
            }
        }
        .padding(.vertical, 4)
    }

    private func verificationView(_ progress: VerificationProgress, age: TimeInterval, filesRate: String) -> some View {
        let rate = paused || age >= 4 ? nil : progress.rate
        let fraction = progress.fraction ?? 0
        let percent = fraction > 0 && fraction < 0.001 ? "< 0.1 %" :
            (fraction >= 0.9995 && progress.files < progress.count ? "> 99.9 %" :
                fraction.formatted(.percent.precision(.fractionLength(1))))
        return VStack(alignment: .leading, spacing: 7) {
            HStack {
                Text(L("SHA-256 · File contents", "SHA-256 · Dateiinhalte")).fontWeight(.semibold)
                Spacer()
                Text(L("\(progress.files.formatted()) / \(progress.count.formatted()) files verified",
                       "\(progress.files.formatted()) / \(progress.count.formatted()) Dateien verifiziert"))
            }
            HStack(spacing: 10) {
                metric(L("Verified", "Geprüft"), "checkmark.shield", rateLabel(rate))
                metric(L("Files/s", "Dateien/s"), "doc.on.doc", paused ? "—" : filesRate)
                if let rate, rate > 0, progress.total > progress.bytes {
                    metric(L("Remaining", "Restzeit"), "clock", duration(Double(progress.total - progress.bytes) / rate))
                } else {
                    metric(L("Remaining", "Restzeit"), "clock", "—")
                }
            }
            .padding(9)
            .background(.primary.opacity(0.045), in: RoundedRectangle(cornerRadius: 7))
            .help(L("Matching bytes per second. Source and destination count once.",
                    "Übereinstimmende Bytes pro Sekunde. Quelle und Ziel zählen zusammen einmal."))
            HStack {
                Text("\(formatBytes(progress.bytes)) / \(formatBytes(progress.total))")
                Spacer()
                Text(percent).font(.headline).foregroundStyle(.primary)
            }
            ProgressView(value: fraction).progressViewStyle(.linear).tint(job.phase.tint)
                .accessibilityLabel(L("Verified contents", "Geprüfte Inhalte"))
            if !progress.path.isEmpty {
                let path = job.volume.url.appendingPathComponent(progress.path, isDirectory: false).path
                    .replacingOccurrences(of: "\n", with: "␊").replacingOccurrences(of: "\r", with: "␍")
                Text(verbatim: path).font(.system(.caption, design: .monospaced))
                    .lineLimit(1).truncationMode(.middle).help(path).textSelection(.enabled)
            }
            if !paused && age >= 5 {
                Text(L("Waiting for the next block · \(duration(age))", "Warte auf den nächsten Block · \(duration(age))"))
            }
        }
        .font(.caption).monospacedDigit().foregroundStyle(.secondary)
    }

    @ViewBuilder private var fileActivity: some View {
        if let activity = job.activity, !job.showPreferences {
            TimelineView(.periodic(from: .now, by: 0.25)) { _ in
                let now = activeTime()
                let live = activity.metrics(at: now)
                let item = live.item
                let age = max(0, now - item.time)
                let rate = live.rate.map { $0.formatted(.number.precision(.fractionLength(0...1))) } ?? "—"
                if let progress = item.verification {
                    verificationView(progress, age: age, filesRate: rate)
                } else {
                    VStack(alignment: .leading, spacing: 3) {
                        HStack {
                            Text(L("\(item.checked.formatted()) files checked", "\(item.checked.formatted()) Dateien geprüft"))
                                .fontWeight(.semibold).foregroundStyle(.primary)
                            if item.unchanged > 0 {
                                Text(L("· \(item.unchanged.formatted()) skipped", "· \(item.unchanged.formatted()) übersprungen"))
                            }
                        }.monospacedDigit()
                        HStack(spacing: 10) {
                            metric(L("Files/s", "Dateien/s"), "doc.on.doc", paused ? "—" : rate)
                            metric(L("Read", "Lesen"), "arrow.down.circle", paused ? "—" : rateLabel(item.io?.read))
                            metric(L("Write", "Schreiben"), "arrow.up.circle", paused ? "—" : rateLabel(item.io?.written))
                        }
                        .padding(9)
                        .background(.primary.opacity(0.045), in: RoundedRectangle(cornerRadius: 7))
                        .help(L("Files reported by rsync per second and disk I/O attributed to rsync by macOS. Cached data may not appear here.",
                                "Pro Sekunde von rsync gemeldete Dateien und von macOS erfasste Laufwerkszugriffe. Daten im Cache können fehlen."))
                        phaseBar(item)
                        if item.path.isEmpty && item.openFile == nil {
                            Text(L("Waiting for rsync to report a path…", "Warte auf die erste Pfadangabe von rsync …"))
                        } else {
                            let path = (item.openFile ?? job.volume.url.appendingPathComponent(item.path, isDirectory: item.path.hasSuffix("/")).path)
                                .replacingOccurrences(of: "\n", with: "␊").replacingOccurrences(of: "\r", with: "␍")
                            if item.openFile != nil {
                                Text(L("Open in rsync", "In rsync geöffnet"))
                            } else if item.checking && age < 5 {
                                Text(L("Checking destination", "Ziel wird geprüft"))
                            } else {
                                Text(item.transferring && age < 5
                                     ? L("Copying", "Kopiere") : L("Last path reported by rsync", "Zuletzt von rsync gemeldeter Pfad"))
                            }
                            Text(verbatim: path)
                                .font(.system(.caption, design: .monospaced))
                                .lineLimit(1).truncationMode(.middle)
                                .help(path).textSelection(.enabled)
                        }
                        if !paused, age >= 5, let status = item.activity {
                            Text(status).foregroundStyle(.teal).monospacedDigit()
                        } else if !paused && age >= 5 {
                            Text(L("No new file or progress update for \(duration(age))",
                                   "Seit \(duration(age)) keine neue Datei- oder Fortschrittsmeldung"))
                                .monospacedDigit()
                        }
                    }
                    .font(.caption).foregroundStyle(.secondary)
                }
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
            if !paused && !job.transfer.speed.isEmpty { Text(job.transfer.speed) }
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
