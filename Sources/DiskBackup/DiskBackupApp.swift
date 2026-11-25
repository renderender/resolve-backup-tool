import AppKit
import SwiftUI

@main
struct DiskBackupApp: App {
    @AppStorage(AppLanguage.storageKey) private var selectedLanguage = AppLanguage.english
    @StateObject private var model = BackupModel()
    @StateObject private var restore = ResolveRestoreModel()
    @State private var quitting = false
    var body: some Scene {
        let _ = selectedLanguage
        Window("Resolve Backup Tool", id: "backup") {
            BackupView(model: model)
                .background(MainWindowCloseObserver(onClose: quitFromMainWindow))
        }
        .defaultSize(width: 770, height: 680)
        .commands {
            ResolveRestoreCommands(restore: restore, backup: model)
            CommandGroup(replacing: .appSettings) {
                Button(L("Settings…", "Einstellungen …")) { model.showSettings = true }
                    .keyboardShortcut(",", modifiers: .command)
            }
        }
        Window(L("Restore Resolve database", "Resolve-Datenbank zurückspielen"), id: "resolve-restore") {
            ResolveRestoreView(model: restore, backup: model)
        }
        .defaultSize(width: 650, height: 450)
        .commandsRemoved()
    }

    @MainActor
    private func quitFromMainWindow() {
        guard !quitting else { return }
        quitting = true
        model.stopJob(all: true)
        Task { @MainActor in
            while model.activeIndex != nil || model.restoreInProgress || model.completing {
                try? await Task.sleep(nanoseconds: 100_000_000)
            }
            NSApp.terminate(nil)
        }
    }

}

private struct MainWindowCloseObserver: NSViewRepresentable {
    let onClose: () -> Void

    func makeNSView(context: Context) -> WindowObserver {
        let view = WindowObserver()
        view.onClose = onClose
        return view
    }

    func updateNSView(_ view: WindowObserver, context: Context) {
        view.onClose = onClose
    }

    final class WindowObserver: NSView {
        var onClose: (() -> Void)?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            let center = NotificationCenter.default
            center.removeObserver(self, name: NSWindow.willCloseNotification, object: nil)
            if let window {
                center.addObserver(self, selector: #selector(windowWillClose),
                                   name: NSWindow.willCloseNotification, object: window)
            }
        }

        @objc private func windowWillClose() {
            onClose?()
        }
    }
}
