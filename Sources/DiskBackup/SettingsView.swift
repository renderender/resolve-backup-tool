import SwiftUI

struct BackupSettingsView: View {
    @AppStorage(AppLanguage.storageKey) private var selectedLanguage = AppLanguage.english
    @Environment(\.dismiss) private var dismiss
    @Binding var options: BackupOptions
    @Binding var retention: Int
    let retentionLocked: Bool

    var body: some View {
        let _ = selectedLanguage
        ScrollView {
            contents
        }
        .frame(idealWidth: 520, maxWidth: 520, idealHeight: 650, maxHeight: 690)
    }

    private var contents: some View {
        VStack(alignment: .leading, spacing: 16) {
            Label(L("Settings", "Einstellungen"), systemImage: "gearshape").font(.title2.bold())
            Picker(L("Language", "Sprache"), selection: $selectedLanguage) {
                Text("English").tag(AppLanguage.english)
                Text("Deutsch").tag(AppLanguage.german)
            }
            .pickerStyle(.menu)
            VStack(alignment: .leading, spacing: 13) {
                setting(L("Verify backup after copying", "Backup nach dem Kopieren verifizieren"), value: $options.verify,
                        detail: L("Compare source and destination file contents using checksums.", "Dateiinhalte von Quelle und Ziel per Prüfsumme vergleichen."))
                setting(L("Eject external drives", "Externe Laufwerke auswerfen"), value: $options.eject,
                        detail: L("Eject the external source and destination drives after a successful run.", "Beteiligte externe Quell- und Ziellaufwerke nach erfolgreichem Lauf auswerfen."))
                setting(L("Put the Mac to sleep", "Mac in den Ruhezustand versetzen"), value: $options.sleep,
                        detail: L("After a successful run and any enabled completion actions.", "Nach einem erfolgreichen Lauf und den aktivierten Abschlussaktionen."))
            }
            Divider()
            VStack(alignment: .leading, spacing: 6) {
                Text(L("Drive root exclusions", "Ausschlüsse am Laufwerksstamm")).font(.headline)
                ForEach(SystemFolderExclusion.allCases, id: \.self) { folder in
                    Toggle(folder.label + L(" excluded", " ausschließen"), isOn: exclusionSetting(folder))
                }
            }
            Divider()
            Picker(L("Resolve version retention", "Resolve-Versionierung"), selection: $retention) {
                Text(L("Keep all versions", "Unbegrenzt behalten")).tag(0)
                Text(L("Keep 1 version", "1 Version behalten")).tag(1)
                Text(L("Keep 5 versions", "5 Versionen behalten")).tag(5)
                Text(L("Keep 10 versions", "10 Versionen behalten")).tag(10)
            }
            .disabled(retentionLocked)
            Text(L("Back up alongside the Resolve database", "Zusätzlich zur Resolve-Datenbank sichern")).font(.headline)
            Toggle(L("Resolve system preferences", "Resolve-Systemeinstellungen"), isOn: resolveSetting(\.system))
            Toggle(L("Resolve user preferences", "Resolve-Benutzereinstellungen"), isOn: resolveSetting(\.user))
            Toggle(L("Resolve keyboard mappings", "Resolve-Tastaturbelegungen"), isOn: resolveSetting(\.keyboard))
            Divider()
            VStack(alignment: .leading, spacing: 5) {
                Text(L("Resolve library paths", "Resolve-Bibliothekspfade")).font(.headline)
                pathLine(L("Backup source", "Backup-Quelle"), path: backupSourcePath)
                pathLine(L("Active restore destination", "Produktives Wiederherstellungsziel"), path: restoreTargetPath)
            }
            Text(L("Changes apply to the next backup.", "Änderungen gelten ab dem nächsten Backup."))
                .font(.caption).foregroundStyle(.secondary)
            HStack {
                Spacer()
                Button(L("Done", "Fertig")) { dismiss() }.keyboardShortcut(.defaultAction)
            }
        }
        .padding(24)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var backupSourcePath: String {
        do {
            let libraries = try ResolveBackup.discoveredLibraries()
            if libraries.isEmpty { return L("No library found in ~/Library or /Library.", "Keine Bibliothek in ~/Library oder /Library gefunden.") }
            return libraries.map(\.path).joined(separator: "\n")
        } catch { return error.localizedDescription }
    }

    private var restoreTargetPath: String {
        do {
            let destination = try ResolveImport.detectedProductionDestination(for: "Resolve Project Library")
            if destination.existing != nil { return destination.url.path }
            return ResolveBackup.libraryDirectory.path + L(" (library name from the selected backup version)", " (Bibliotheksname aus gewählter Backup-Version)")
        } catch { return error.localizedDescription }
    }

    private func pathLine(_ title: String, path: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title).font(.caption.weight(.semibold))
            Text(path).font(.system(.caption, design: .monospaced))
                .foregroundStyle(.secondary).textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func exclusionSetting(_ folder: SystemFolderExclusion) -> Binding<Bool> {
        Binding {
            (options.excludedSystemFolders ?? SystemFolderExclusion.defaults).contains(folder)
        } set: { excluded in
            var selection = options.excludedSystemFolders ?? SystemFolderExclusion.defaults
            if excluded { selection.insert(folder) } else { selection.remove(folder) }
            options.excludedSystemFolders = selection
        }
    }

    private func resolveSetting(_ key: WritableKeyPath<ResolveExtras, Bool>) -> Binding<Bool> {
        Binding {
            (options.resolveExtras ?? ResolveExtras())[keyPath: key]
        } set: { enabled in
            var updated = options.resolveExtras ?? ResolveExtras()
            updated[keyPath: key] = enabled
            options.resolveExtras = updated
        }
    }

    private func setting(_ title: String, value: Binding<Bool>, detail: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Toggle(title, isOn: value)
            Text(detail).font(.caption).foregroundStyle(.secondary)
        }
    }
}

struct TargetDriveView: View {
    @AppStorage(AppLanguage.storageKey) private var selectedLanguage = AppLanguage.english
    let volume: Volume?
    let busy: Bool
    let detail: String
    let accessibilityTitle: String
    let choose: () -> Void
    @State private var capacity: DriveCapacity?
    @State private var loaded = false

    var body: some View {
        let _ = selectedLanguage
        VStack(alignment: .leading, spacing: 4) {
            Button(action: choose) {
                HStack(spacing: 5) {
                    Text(L("Backup destination", "Backup-Ziel")).font(.headline)
                    Image(systemName: "chevron.down").font(.caption.weight(.semibold))
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(accessibilityTitle)
            Text(detail).font(.caption).foregroundStyle(.secondary)
                .lineLimit(1).truncationMode(.middle).textSelection(.enabled)
            if let capacity {
                ProgressView(value: capacity.usage)
                    .tint(capacity.usage > 0.95 ? Color.orange : Color.teal)
                    .frame(maxWidth: 200)
                    .accessibilityLabel(L("Storage usage", "Speicherbelegung"))
                Text(L("\(formatSize(capacity.free)) free of \(formatSize(capacity.total))", "\(formatSize(capacity.free)) frei von \(formatSize(capacity.total))"))
                    .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
            } else if volume != nil && loaded {
                Text(L("Storage information unavailable", "Speicherplatz nicht verfügbar")).font(.caption).foregroundStyle(.secondary)
            }
        }
        .task(id: busy ? nil : volume) {
            guard !busy else { return }
            capacity = nil
            loaded = false
            guard let volume else { return }
            while !Task.isCancelled {
                let value = await Task.detached(priority: .utility) { DriveCapacity.read(volume) }.value
                guard !Task.isCancelled else { return }
                capacity = value
                loaded = true
                do { try await Task.sleep(nanoseconds: 8_000_000_000) } catch { return }
            }
        }
    }

    private func formatSize(_ size: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: size, countStyle: .file)
    }
}
