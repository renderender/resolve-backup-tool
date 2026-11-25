import AppKit
import SwiftUI

struct ResolveRestoreCatalog {
    struct Version: Identifiable, Hashable {
        let directory: URL
        let library: URL
        let date: Date
        var id: URL { library }
    }

    let source: Volume
    static let localRoot = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent("Library/Application Support/Resolve Backup Tool/Restored Libraries", isDirectory: true)

    init(selection: URL) throws {
        let selected = try Volume(selection, allowFolder: true)
        let child = selected.url.appendingPathComponent("DR_Backup", isDirectory: true)
        if selected.url.lastPathComponent != "DR_Backup", Self.isDirectory(child) {
            source = try Volume(child, allowFolder: true)
        } else {
            source = selected
        }
    }

    func versions() throws -> [Version] {
        try source.check()
        let fm = FileManager.default
        let clock = DateFormatter()
        clock.locale = Locale(identifier: "en_US_POSIX")
        clock.timeZone = TimeZone(secondsFromGMT: 0)
        clock.dateFormat = "yyyy-MM-dd_HH-mm-ss-SSS"
        let candidates = try fm.contentsOfDirectory(at: source.url, includingPropertiesForKeys: nil,
                                                     options: [.skipsHiddenFiles])
        return candidates.flatMap { directory -> [Version] in
            let name = directory.lastPathComponent
            guard name.hasPrefix("Resolve_"), name.count == 68, name.dropLast(36).last == "_",
                  UUID(uuidString: String(name.suffix(36))) != nil,
                  let date = clock.date(from: String(name.dropFirst(8).prefix(23))),
                  Self.isDirectory(directory) else { return [] }
            let marker = directory.appendingPathComponent(".diskbackup-resolve-version")
            guard let attributes = try? fm.attributesOfItem(atPath: marker.path),
                  attributes[.type] as? FileAttributeType == .typeRegular,
                  (attributes[.size] as? NSNumber)?.intValue == name.utf8.count,
                  (try? String(contentsOf: marker, encoding: .utf8)) == name else { return [] }
            return ["Resolve Disk Database", "Resolve Project Library"].compactMap { libraryName in
                let library = directory.appendingPathComponent(libraryName, isDirectory: true)
                return Self.isDirectory(library) ? Version(directory: directory, library: library, date: date) : nil
            }
        }
        .sorted { $0.date == $1.date ? $0.library.path < $1.library.path : $0.date > $1.date }
    }

    func restore(_ version: Version, into localRoot: URL = Self.localRoot) throws -> URL {
        guard try versions().contains(version) else {
            throw BackupError(L("The backup version is no longer available.", "Die Backup-Version ist nicht mehr verfügbar."))
        }
        let fm = FileManager.default
        let root = localRoot.standardizedFileURL
        let parent = root.deletingLastPathComponent()
        try fm.createDirectory(at: parent, withIntermediateDirectories: true)
        let path = root.resolvingSymlinksInPath()
        guard path.path == root.path,
              try parent.resourceValues(forKeys: [.volumeIsInternalKey]).volumeIsInternal == true,
              !path.path.hasPrefix(version.library.path + "/"), path.path != version.library.path else {
            throw BackupError(L("The restore destination must be on the internal drive.", "Das Wiederherstellungsziel muss auf dem internen Laufwerk liegen."))
        }
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
        guard Self.isDirectory(root),
              try root.resourceValues(forKeys: [.volumeIsInternalKey]).volumeIsInternal == true else {
            throw BackupError(L("The restore destination is not a local folder on the internal drive.", "Das Wiederherstellungsziel ist kein lokaler Ordner auf dem internen Laufwerk."))
        }

        let id = UUID().uuidString
        let staging = root.appendingPathComponent(".restore-" + id, isDirectory: true)
        let result = root.appendingPathComponent(version.directory.lastPathComponent + "_" + id, isDirectory: true)
        try fm.createDirectory(at: staging, withIntermediateDirectories: false)
        defer { try? fm.removeItem(at: staging) }
        let library = staging.appendingPathComponent(version.library.lastPathComponent, isDirectory: true)
        let rsync = Rsync.installed
        var lastError = ""
        let code = try rsync.run(rsync.arguments(source: version.library, destination: library, dryRun: false)) {
            if !$0.hasPrefix("DB|") && !$0.trimmingCharacters(in: .whitespaces).isEmpty { lastError = $0 }
        }
        guard code == 0 else {
            throw BackupError(L("Restore failed (rsync \(code)). ", "Wiederherstellung fehlgeschlagen (rsync \(code)). ") + lastError)
        }
        try source.check()
        try rsync.verify(source: version.library, destination: library, control: RunControl()) { _ in }
        guard try versions().contains(version),
              root.resolvingSymlinksInPath().path == root.path, Self.isDirectory(root) else {
            throw BackupError(L("The source or restore destination is no longer available.", "Quelle oder Wiederherstellungsziel ist nicht mehr verfügbar."))
        }
        try fm.moveItem(at: staging, to: result)
        return result.appendingPathComponent(library.lastPathComponent, isDirectory: true)
    }

    private static func isDirectory(_ url: URL) -> Bool {
        let values = try? url.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
        return values?.isDirectory == true && values?.isSymbolicLink == false
    }
}

@MainActor
final class ResolveRestoreModel: ObservableObject {
    @Published var selection: ResolveRestoreCatalog.Version? {
        didSet {
            selectedPreferences = []
            availablePreferences = []
            restored = nil
            previous = nil
            savedBackup = nil
            chosenProductionPath = nil
            detectedLibraries = []
            if let catalog, let selection {
                do {
                    availablePreferences = Set(try ResolveImport(catalog: catalog, version: selection).preferences().map(\.kind))
                    detectedLibraries = try ResolveBackup.discoveredLibraries()
                    message = ""
                } catch { message = error.localizedDescription }
            }
        }
    }
    @Published var chosenProductionPath: String?
    @Published private(set) var detectedLibraries: [Volume] = []
    @Published var library = true
    @Published var replacing = true
    @Published var saveBeforeReplacing = true
    @Published var selectedPreferences: Set<ResolveRestorePreference> = []
    @Published private(set) var availablePreferences: Set<ResolveRestorePreference> = []
    @Published private(set) var backupTarget: Volume?
    @Published private(set) var previous: URL?
    @Published private(set) var savedBackup: URL?

    var productionDestination: ResolveImport.ProductionDestination? {
        guard let selection else { return nil }
        return try? ResolveImport.detectedProductionDestination(for: selection.library.lastPathComponent,
                                                                  chosenPath: chosenProductionPath)
    }

    var needsBackupTarget: Bool {
        library && replacing && saveBeforeReplacing && productionDestination?.existing != nil
    }
    var canRestore: Bool {
        selection != nil && (library || !selectedPreferences.isEmpty) && (!needsBackupTarget || backupTarget != nil)
            && (!library || !replacing || productionDestination != nil)
    }

    func chooseBackupTarget() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = true
        panel.prompt = L("Choose backup destination", "Sicherungsziel auswählen")
        panel.message = L("The existing library will be backed up here under DR_Backup.", "Die bisherige Bibliothek wird hier unter DR_Backup gesichert.")
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            backupTarget = try Volume(url, allowFolder: true)
            message = ""
        } catch { message = error.localizedDescription }
    }
    @Published private(set) var versions: [ResolveRestoreCatalog.Version] = []
    @Published private(set) var message = ""
    @Published private(set) var restored: URL?
    private var catalog: ResolveRestoreCatalog?

    func chooseSource() -> Bool {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        panel.prompt = L("Choose backup source", "Backup-Quelle wählen")
        panel.message = L("Select DR_Backup or the drive or folder that contains it.", "Wähle den Ordner DR_Backup oder das Laufwerk bzw. den Ordner, in dem er liegt.")
        guard panel.runModal() == .OK, let url = panel.url else { return false }
        versions = []
        selection = nil
        restored = nil
        message = ""
        catalog = nil
        do {
            let source = try ResolveRestoreCatalog(selection: url)
            versions = try source.versions()
            catalog = source
            if versions.isEmpty { message = L("No completed Resolve backups found.", "Keine abgeschlossenen Resolve-Sicherungen gefunden.") }
        } catch {
            message = error.localizedDescription
        }
        return true
    }

    func restore(backup: BackupModel) async {
        guard !backup.busy, canRestore, let catalog, let selection else { return }
        let library = self.library
        let replacing = library && self.replacing
        let preferences = selectedPreferences
        let chosenPath = replacing ? productionDestination?.existing?.path : nil
        let safeguard = replacing && saveBeforeReplacing
        let target = safeguard ? backupTarget : nil
        backup.restoreInProgress = true
        defer { backup.restoreInProgress = false }
        restored = nil
        previous = nil
        savedBackup = nil
        message = L("Restoring selected items…", "Ausgewählte Inhalte werden eingespielt …")
        do {
            let result = try await Task.detached(priority: .userInitiated) {
                try ResolveImport(catalog: catalog, version: selection)
                    .apply(selectedPreferences: preferences, library: library, replacing: replacing, backupTarget: target,
                           production: { try ResolveImport.detectedProductionDestination(for: $0, chosenPath: chosenPath) },
                           requireSafetyBackup: safeguard)
            }.value
            restored = result.library
            previous = result.previous
            savedBackup = result.backup
            if replacing {
                message = L("The project library is now in the active Resolve location.", "Die Projektbibliothek liegt jetzt am produktiven Resolve-Pfad.")
            } else if library {
                message = L("Library restored. In Resolve, open Project Libraries and use Connect to add this folder.", "Bibliothek wiederhergestellt. Verbinde den Ordner in Resolve unter Projektbibliotheken → Verbinden.")
            } else {
                message = L("The selected preferences were restored.", "Die ausgewählten Präferenzen wurden eingespielt.")
            }
        } catch {
            message = error.localizedDescription
        }
    }
}

struct ResolveRestoreCommands: Commands {
    @AppStorage(AppLanguage.storageKey) private var selectedLanguage = AppLanguage.english
    @Environment(\.openWindow) private var openWindow
    @ObservedObject var restore: ResolveRestoreModel
    @ObservedObject var backup: BackupModel

    var body: some Commands {
        let _ = selectedLanguage
        CommandMenu("Tools") {
            Button(L("Restore Resolve database…", "Resolve-Datenbank zurückspielen …")) {
                if restore.chooseSource() { openWindow(id: "resolve-restore") }
            }
            .disabled(backup.busy)
        }
    }
}

struct ResolveRestoreView: View {
    @AppStorage(AppLanguage.storageKey) private var selectedLanguage = AppLanguage.english
    @State private var confirmChanges = false
    @ObservedObject var model: ResolveRestoreModel
    @ObservedObject var backup: BackupModel

    var body: some View {
        let _ = selectedLanguage
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text(L("Restore Resolve database", "Resolve-Datenbank zurückspielen")).font(.title2.bold())
                Spacer()
                Button(L("Choose another source…", "Andere Quelle …")) { _ = model.chooseSource() }.disabled(backup.busy)
            }
            List(selection: $model.selection) {
                ForEach(model.versions) { version in
                    VStack(alignment: .leading, spacing: 3) {
                        Text(version.date.formatted(date: .abbreviated, time: .standard)).font(.headline)
                        Text(version.library.lastPathComponent).font(.caption).foregroundStyle(.secondary)
                    }
                    .tag(version)
                }
            }
            .disabled(backup.restoreInProgress)
            restoreOptions.disabled(backup.restoreInProgress)
            if !model.message.isEmpty { Text(model.message) }
            if let url = model.restored {
                Text(url.path).font(.caption.monospaced()).textSelection(.enabled)
                Button(L("Show in Finder", "Im Finder zeigen")) { NSWorkspace.shared.activateFileViewerSelecting([url]) }
            }
            if let previous = model.previous {
                Button(L("Show previous library in Finder", "Vorherige Bibliothek im Finder zeigen")) {
                    NSWorkspace.shared.activateFileViewerSelecting([previous])
                }
            }
            if let savedBackup = model.savedBackup {
                Text(L("Backup: ", "Sicherung: ") + savedBackup.path).font(.caption).textSelection(.enabled)
            }
            HStack {
                if backup.restoreInProgress { ProgressView().controlSize(.small) }
                Spacer()
                Button(L("Restore", "Wiederherstellen")) {
                    if (model.library && model.replacing) || !model.selectedPreferences.isEmpty {
                        confirmChanges = true
                    } else {
                        Task { await model.restore(backup: backup) }
                    }
                }
                .buttonStyle(.borderedProminent)
                .disabled(!model.canRestore || backup.busy)
            }
        }
        .padding(20)
        .frame(minWidth: 550, minHeight: 490)
        .confirmationDialog(L("Replace existing Resolve data?", "Vorhandene Resolve-Daten ändern?"), isPresented: $confirmChanges,
                            titleVisibility: .visible) {
            Button(L("Restore selected items", "Auswahl einspielen"), role: .destructive) {
                Task { await model.restore(backup: backup) }
            }
            Button(L("Cancel", "Abbrechen"), role: .cancel) {}
        } message: {
            Text(L("The selected items will be restored to their Resolve locations on this Mac. Quit Resolve before continuing.", "Die ausgewählten Inhalte werden an den Resolve-Pfaden auf diesem Mac eingespielt. Beende Resolve, bevor du fortfährst."))
        }
    }

    private var restoreOptions: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(L("What should be restored?", "Was soll eingespielt werden?")).font(.headline)
            Toggle(L("Project library", "Projektbibliothek"), isOn: $model.library)
            if model.library {
                Picker(L("Project library", "Projektbibliothek"), selection: $model.replacing) {
                    Text(L("Save as a separate library", "Als separate Bibliothek ablegen")).tag(false)
                    Text(L("Restore to the active Resolve location", "Am produktiven Resolve-Pfad wiederherstellen")).tag(true)
                }
            }
            if model.library && model.replacing && model.detectedLibraries.count > 1 {
                Picker(L("Active destination", "Produktives Ziel"), selection: $model.chosenProductionPath) {
                    Text(L("Choose a library…", "Bibliothek auswählen …")).tag(nil as String?)
                    ForEach(model.detectedLibraries, id: \.path) { library in
                        Text(library.path).tag(Optional(library.path))
                    }
                }
            }
            if model.library && model.replacing, let destination = model.productionDestination {
                Text(destination.url.path).font(.caption).textSelection(.enabled)
            }
            if model.library && model.replacing && model.productionDestination?.existing != nil {
                Toggle(L("Back up the existing library first", "Vorhandene Bibliothek vorher sichern"), isOn: $model.saveBeforeReplacing)
                if model.saveBeforeReplacing {
                    HStack {
                        Button(L("Choose backup destination…", "Sicherungsziel auswählen …"), action: model.chooseBackupTarget)
                        Text(model.backupTarget?.path ?? L("No backup destination selected", "Kein Sicherungsziel ausgewählt"))
                            .lineLimit(1).truncationMode(.middle).foregroundStyle(.secondary)
                    }
                }
            }
            if let version = model.selection {
                HStack(alignment: .top, spacing: 18) {
                    ResolveProjectPreviewView(title: L("Projects in backup", "Projekte in der Sicherung"), library: version.library)
                    ResolveProjectPreviewView(title: L("Projects at destination", "Projekte im Ziel"),
                                              library: model.replacing ? model.productionDestination?.existing?.url : nil)
                }
                .padding(.vertical, 5)
            }
            ForEach(ResolveRestorePreference.allCases) { kind in
                Toggle(kind.label, isOn: Binding(
                    get: { model.selectedPreferences.contains(kind) },
                    set: { value in
                        if value { model.selectedPreferences.insert(kind) }
                        else { model.selectedPreferences.remove(kind) }
                    }
                ))
                .disabled(!model.availablePreferences.contains(kind))
                .help(model.availablePreferences.contains(kind) ? kind.label : L("Not included in this backup", "In dieser Sicherung nicht enthalten"))
            }
        }
        .toggleStyle(.checkbox)
        .disabled(model.selection == nil)
    }
}
