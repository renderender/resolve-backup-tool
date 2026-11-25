import AppKit
import SwiftUI

@MainActor
final class InstallerModel: ObservableObject {
    enum Phase: Equatable { case ready, installing, installed, failed }

    @Published private(set) var phase = Phase.ready
    @Published private(set) var installedURL: URL?
    @Published var showDetails = false
    @Published var error = ""
    @Published var folder: URL
    @Published private(set) var existingApps: [URL] = []
    @Published var openAfterInstall = true

    let systemFolder = URL(fileURLWithPath: "/Applications", isDirectory: true)
    let userFolder = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Applications", isDirectory: true)
    var version: String { Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "" }

    init() {
        let fm = FileManager.default
        let existing = InstallPayload.existingInstallations(in: [systemFolder, userFolder])
        existingApps = existing
        folder = existing.first ?? (fm.isWritableFile(atPath: systemFolder.path) ? systemFolder : userFolder)
    }

    func install() {
        guard phase == .ready || phase == .failed, let resources = Bundle.main.resourceURL else { return }
        phase = .installing
        error = ""
        let replacingExisting = !existingApps.isEmpty
        let target = replacingExisting ? folder : folder.appendingPathComponent(InstallPayload.appName, isDirectory: true)
        let payload = resources.appendingPathComponent(InstallPayload.appName, isDirectory: true)
        Task {
            do {
                let app = try await Task.detached(priority: .userInitiated) {
                    try InstallPayload.install(from: payload, at: target, replacingExisting: replacingExisting) {
                        guard NSRunningApplication.runningApplications(withBundleIdentifier: InstallPayload.bundleID).isEmpty else {
                            throw NSError(domain: "ResolveBackupSetup", code: 2,
                                          userInfo: [NSLocalizedDescriptionKey: "Quit Resolve Backup Tool, then try again."])
                        }
                    }
                }.value
                installedURL = app
                phase = .installed
                if openAfterInstall {
                    do { _ = try await NSWorkspace.shared.openApplication(at: app, configuration: .init()) }
                    catch {
                        self.error = "The app was installed, but could not be opened: " + error.localizedDescription
                        showDetails = true
                    }
                }
            } catch {
                self.error = error.localizedDescription
                phase = .failed
            }
        }
    }
}

struct InstallerView: View {
    @ObservedObject var model: InstallerModel

    var body: some View {
        VStack(spacing: 20) {
            Image(nsImage: applicationIcon)
                .resizable().scaledToFit().frame(width: 90, height: 90)
                .accessibilityHidden(true)
            VStack(spacing: 6) {
                Text(title).font(.title.bold())
                Text(subtitle).foregroundStyle(.secondary).multilineTextAlignment(.center)
            }
            if model.phase == .installing {
                ProgressView().frame(maxWidth: 330)
            } else if model.phase != .installed {
                if model.existingApps.count <= 1 {
                    Text(model.existingApps.isEmpty
                         ? model.folder.appendingPathComponent(InstallPayload.appName).path
                         : model.folder.path)
                        .font(.caption).textSelection(.enabled)
                } else {
                    Picker("Update installation", selection: $model.folder) {
                        ForEach(model.existingApps, id: \.self) { app in
                            Text(app.path).tag(app)
                        }
                    }
                    .frame(maxWidth: 395)
                }
                Toggle("Open Resolve Backup Tool when finished", isOn: $model.openAfterInstall)
                    .toggleStyle(.checkbox)
            }
            HStack {
                if model.phase == .failed {
                    Button("Show details…") { model.showDetails = true }
                }
                if model.phase == .installed, let installedURL = model.installedURL {
                    Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([installedURL]) }
                }
                Button(actionTitle) {
                    if model.phase == .installed { NSApp.terminate(nil) }
                    else { model.install() }
                }
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.defaultAction)
                .disabled(model.phase == .installing)
            }
            Text("Version " + model.version + " · Apple silicon · macOS 13+")
                .font(.caption).foregroundStyle(.secondary)
        }
        .padding(32)
        .frame(width: 480, height: 390)
        .alert("Installation details", isPresented: $model.showDetails) {
            Button("Close", role: .cancel) {}
        } message: {
            Text(model.error)
        }
        .background(InstallerWindowGuard(installing: model.phase == .installing))
    }

    private var applicationIcon: NSImage {
        if let url = Bundle.main.url(forResource: "SetupIcon", withExtension: "png"),
           let icon = NSImage(contentsOf: url) { return icon }
        return NSWorkspace.shared.icon(forFile: Bundle.main.bundlePath)
    }

    private var title: String {
        switch model.phase {
        case .ready: return "Resolve Backup Tool Setup"
        case .installing: return "Installing…"
        case .installed: return "Ready to go"
        case .failed: return "Installation could not finish"
        }
    }

    private var subtitle: String {
        switch model.phase {
        case .ready: return model.existingApps.isEmpty ? "Install Resolve Backup Tool." : "Replace the selected installation in place."
        case .installing: return "Your existing app settings stay in place."
        case .installed: return model.installedURL?.path ?? "Resolve Backup Tool is installed."
        case .failed: return "Review the details and try again."
        }
    }

    private var actionTitle: String {
        switch model.phase {
        case .ready: return model.existingApps.isEmpty ? "Install" : "Update"
        case .installing: return "Installing…"
        case .installed: return "Done"
        case .failed: return "Try Again"
        }
    }
}

private struct InstallerWindowGuard: NSViewRepresentable {
    let installing: Bool

    func makeNSView(context: Context) -> NSView { NSView(frame: .zero) }
    func updateNSView(_ view: NSView, context: Context) {
        DispatchQueue.main.async {
            view.window?.standardWindowButton(.closeButton)?.isEnabled = !installing
        }
    }
}

private final class InstallerDelegate: NSObject, NSApplicationDelegate {
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }
}

@main
struct InstallerApp: App {
    @NSApplicationDelegateAdaptor(InstallerDelegate.self) private var delegate
    @StateObject private var model = InstallerModel()

    var body: some Scene {
        Window("Resolve Backup Tool Setup", id: "setup") {
            InstallerView(model: model)
        }
        .windowResizability(.contentSize)
        .commands {
            CommandGroup(replacing: .appTermination) {
                Button("Quit Setup") { NSApp.terminate(nil) }
                    .keyboardShortcut("q")
                    .disabled(model.phase == .installing)
            }
        }
    }
}
