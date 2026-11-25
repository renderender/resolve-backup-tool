import AppKit
import SwiftUI

struct ResolveProjectPreview: Identifiable {
    let account: String
    let projectPath: String

    var id: String { account + "/" + projectPath }
    var name: String { projectPath.split(separator: "/").last.map(String.init) ?? projectPath }

    static func read(_ library: URL) throws -> [Self] {
        let fm = FileManager.default
        let users = library.appendingPathComponent("Resolve Projects/Users", isDirectory: true)
        let keys: Set<URLResourceKey> = [.isDirectoryKey, .isSymbolicLinkKey, .isRegularFileKey]

        func directory(_ url: URL) throws -> Bool {
            let values = try url.resourceValues(forKeys: keys)
            return values.isDirectory == true && values.isSymbolicLink == false
        }

        guard fm.fileExists(atPath: users.path) else { return [] }
        guard try directory(users.deletingLastPathComponent()), try directory(users) else { return [] }

        var projects: [Self] = []
        for account in try fm.contentsOfDirectory(at: users, includingPropertiesForKeys: Array(keys), options: [.skipsHiddenFiles]) {
            guard try directory(account) else { continue }
            let root = account.appendingPathComponent("Projects", isDirectory: true)
            guard fm.fileExists(atPath: root.path), try directory(root) else { continue }
            var failure: Error?
            guard let tree = fm.enumerator(at: root, includingPropertiesForKeys: Array(keys),
                                          options: [.skipsHiddenFiles], errorHandler: { _, error in
                failure = error
                return false
            }) else { throw BackupError(L("Could not read the project folder: ", "Projektordner kann nicht gelesen werden: ") + root.path) }

            let rootParts = root.pathComponents.count
            for case let file as URL in tree where file.lastPathComponent == "Project.db" && tree.level > 1 {
                try Task.checkCancellation()
                let values = try file.resourceValues(forKeys: keys)
                guard values.isRegularFile == true, values.isSymbolicLink == false else { continue }
                let relative = file.pathComponents.dropFirst(rootParts).dropLast().joined(separator: "/")
                projects.append(Self(account: account.lastPathComponent, projectPath: relative))
            }
            if let failure { throw failure }
        }
        return projects.sorted { $0.id.localizedStandardCompare($1.id) == .orderedAscending }
    }
}

struct ResolveProjectPreviewView: View {
    @AppStorage(AppLanguage.storageKey) private var selectedLanguage = AppLanguage.english
    let title: String
    let library: URL?
    @State private var projects: [ResolveProjectPreview]?
    @State private var error: String?

    var body: some View {
        let _ = selectedLanguage
        VStack(alignment: .leading, spacing: 5) {
            Text(title).font(.headline)
            if let error {
                Text(error).font(.caption).foregroundStyle(.secondary)
            } else if let projects {
                Text(L("\(projects.count) projects found", "\(projects.count) Projekte gefunden")).font(.caption).foregroundStyle(.secondary)
                if !projects.isEmpty {
                    ScrollView {
                        VStack(alignment: .leading, spacing: 5) {
                            ForEach(projects) { project in
                                Text(project.projectPath)
                                    .font(.caption)
                                    .help(project.id)
                            }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .frame(height: 82)
                }
            } else if library != nil {
                ProgressView().controlSize(.small)
            } else {
                Text(L("No existing library selected", "Keine vorhandene Bibliothek ausgewählt")).font(.caption).foregroundStyle(.secondary)
            }
        }
        .frame(maxWidth: .infinity, alignment: .topLeading)
        .task(id: library) {
            projects = nil
            error = nil
            guard let library else { return }
            let reader = Task.detached(priority: .utility) { try ResolveProjectPreview.read(library) }
            do {
                let result = try await withTaskCancellationHandler {
                    try await reader.value
                } onCancel: { reader.cancel() }
                guard !Task.isCancelled else { return }
                projects = result
            } catch {
                guard !Task.isCancelled else { return }
                self.error = L("Could not read the project list: ", "Projektliste konnte nicht gelesen werden: ") + error.localizedDescription
            }
        }
    }
}

@MainActor
final class ResolveLibraryChoice: NSObject {
    private let candidates: [Volume]
    private let label = NSTextField(labelWithString: "")
    private let popup = NSPopUpButton(frame: .zero)

    init(_ candidates: [Volume]) {
        self.candidates = candidates
        super.init()
    }

    func select() -> Volume? {
        let alert = NSAlert()
        alert.messageText = L("Choose Resolve backup source", "Resolve-Backup-Quelle wählen")
        alert.informativeText = L("Multiple Resolve libraries were found on this Mac.", "Auf diesem Mac wurden mehrere Resolve-Bibliotheken gefunden.")
        let accessory = NSView(frame: NSRect(x: 0, y: 0, width: 570, height: 143))
        popup.frame = NSRect(x: 0, y: 113, width: 570, height: 28)
        popup.addItems(withTitles: candidates.map(\.path))
        popup.target = self
        popup.action = #selector(refresh)
        accessory.addSubview(popup)
        label.frame = NSRect(x: 4, y: 0, width: 560, height: 108)
        label.maximumNumberOfLines = 7
        accessory.addSubview(label)
        alert.accessoryView = accessory
        alert.addButton(withTitle: L("Select", "Auswählen"))
        alert.addButton(withTitle: L("Cancel", "Abbrechen"))
        refresh()
        let response = alert.runModal()
        guard response == .alertFirstButtonReturn, candidates.indices.contains(popup.indexOfSelectedItem) else { return nil }
        return candidates[popup.indexOfSelectedItem]
    }

    @objc private func refresh() {
        let index = popup.indexOfSelectedItem
        guard candidates.indices.contains(index) else { return }
        let url = candidates[index].url
        label.stringValue = L("Finding projects…", "Projekte werden gesucht …")
        // Dispatch to the main queue in the modal run-loop mode used by NSAlert.
        DispatchQueue.global(qos: .utility).async { [weak self] in
            let summary: String
            do {
                let projects = try ResolveProjectPreview.read(url)
                summary = ([L("\(projects.count) projects found", "\(projects.count) Projekte gefunden")] + projects.prefix(5).map(\.projectPath)
                           + (projects.count > 5 ? [L("… and \(projects.count - 5) more", "… und \(projects.count - 5) weitere")] : [])).joined(separator: "\n")
            } catch {
                summary = L("Could not read the project list: ", "Projektliste konnte nicht gelesen werden: ") + error.localizedDescription
            }
            RunLoop.main.perform(inModes: [.modalPanel, .default]) { [weak self] in
                guard let self, self.popup.indexOfSelectedItem == index else { return }
                self.label.stringValue = summary
            }
        }
    }
}
