import AppKit
import IOKit.pwr_mgt

struct BackupOptions: Codable {
    var verify = false
    var eject = false
    var sleep = false
    var resolveExtras: ResolveExtras?
    var excludedSystemFolders: Set<SystemFolderExclusion>?
}

enum SystemFolderExclusion: String, CaseIterable, Codable {
    case spotlight = ".Spotlight-V100"
    case macTrash = ".Trashes"
    case windowsTrash = "$RECYCLE.BIN"

    static let defaults = Set(allCases)

    var label: String {
        switch self {
        case .spotlight: return L("Spotlight index (.Spotlight-V100)", "Spotlight-Index (.Spotlight-V100)")
        case .macTrash: return L("macOS Trash (.Trashes)", "macOS-Papierkorb (.Trashes)")
        case .windowsTrash: return L("Windows Recycle Bin ($RECYCLE.BIN)", "Windows-Papierkorb ($RECYCLE.BIN)")
        }
    }

    var rsyncFilter: String { "--exclude=/" + rawValue + "/" }
}

struct VerificationReminder: Codable {
    static let interval = 10
    private(set) var runsWithoutVerification = 0
    var scheduled = false

    mutating func recordSuccess(verified: Bool) -> Bool {
        if verified {
            runsWithoutVerification = 0
            scheduled = false
            return false
        }
        runsWithoutVerification += 1
        if runsWithoutVerification < Self.interval { return false }
        runsWithoutVerification = 0
        return true
    }
}

struct DriveCapacity: Sendable {
    let free: Int64
    let total: Int64
    var usage: Double { Double(total - free) / Double(total) }

    static func read(_ volume: Volume) -> DriveCapacity? {
        guard (try? volume.check()) != nil,
              let values = try? volume.url.resourceValues(forKeys: [.volumeAvailableCapacityKey, .volumeTotalCapacityKey]),
              let available = values.volumeAvailableCapacity, let total = values.volumeTotalCapacity, total > 0 else {
            return nil
        }
        return DriveCapacity(free: Int64(min(max(0, available), total)), total: Int64(total))
    }
}

enum BackupCompletion {
    static func eject(_ volumes: [Volume]) -> (messages: [String], failed: Bool) {
        var seen = Set<String>()
        var messages: [String] = []
        var failed = false
        var external: [Volume] = []
        for volume in volumes {
            guard (try? volume.check()) != nil,
                  let path = try? volume.url.resourceValues(forKeys: [.volumeURLKey]).volume,
                  path.deletingLastPathComponent().path == "/Volumes",
                  let attributes = try? path.resourceValues(forKeys: [.volumeIsInternalKey, .volumeIsLocalKey, .volumeIsEjectableKey]),
                  attributes.volumeIsLocal != false,
                  attributes.volumeIsInternal == false || attributes.volumeIsEjectable == true,
                  let disk = try? Volume(path), seen.insert(disk.path).inserted else { continue }
            external.append(disk)
        }
        for disk in external {
            // Ejecting one volume can also detach another volume on the same device.
            let mountedPaths = FileManager.default.mountedVolumeURLs(includingResourceValuesForKeys: nil)
                .map { Set($0.map { $0.standardizedFileURL.path }) }
            guard mountedPaths?.contains(disk.path) != false else {
                messages.append(L("“\(disk.name)” is already ejected.", "„\(disk.name)“ ist bereits ausgeworfen."))
                continue
            }
            do {
                try disk.check()
                try NSWorkspace.shared.unmountAndEjectDevice(at: disk.url)
                messages.append(L("Ejected “\(disk.name)”.", "„\(disk.name)“ ausgeworfen."))
            } catch {
                failed = true
                messages.append(L("Could not eject “\(disk.name)”: \(error.localizedDescription)", "„\(disk.name)“ konnte nicht ausgeworfen werden: \(error.localizedDescription)"))
            }
        }
        if external.isEmpty { messages.append(L("No external drives used by this run were found to eject.", "Keine beteiligten externen Laufwerke zum Auswerfen gefunden.")) }
        return (messages, failed)
    }

    static func sleep() -> String? {
        let connection = IOPMFindPowerManagement(mach_port_t(MACH_PORT_NULL))
        guard connection != 0 else { return L("Sleep is unavailable.", "Ruhezustand nicht verfügbar.") }
        defer { IOServiceClose(connection) }
        let result = IOPMSleepSystem(connection)
        return result == kIOReturnSuccess ? nil : L("macOS declined the sleep request (\(result)).", "macOS hat den Ruhezustand abgelehnt (\(result)).")
    }
}
