import Foundation

// Used only for the copy immediately following this job's own successful dry run.
// An empty, ambiguous or very large plan falls back to the full rsync traversal.
struct TransferPlan {
    private var data = Data()
    private(set) var count = 0
    private var usable = true
    private var sawRoot = false

    func canSkipCopy(complete: Bool) -> Bool {
        complete && usable && sawRoot && count == 0
    }

    mutating func observe(_ item: ItemChange?) {
        guard usable else { return }
        guard let item else { usable = false; return }
        if item.relativePath == "./" { sawRoot = true }
        if item.isUnchanged { return }
        var path = item.relativePath
        if path.hasSuffix("/") { path.removeLast() }
        guard !path.isEmpty, !path.hasPrefix("/"), !path.contains("\0"), !path.contains("\u{fffd}"),
              !path.split(separator: "/").contains(".."),
              path.utf8.count < 1020, data.count < 8 * 1024 * 1024, count < 50_000 else {
            usable = false
            return
        }
        // A trailing slash asks rsync for the contents of a directory. Prefix
        // names to keep '#...' and ';...' from being interpreted as comments.
        if path != "." { data.append(contentsOf: [46, 47]) }
        data.append(contentsOf: path.utf8)
        data.append(0)
        count += 1
    }

    func writeIfUseful(unchanged: Int, complete: Bool) -> URL? {
        guard usable, complete, sawRoot, count > 0, unchanged > count else { return nil }
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        let list = directory.appendingPathComponent("changes")
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false,
                                                    attributes: [.posixPermissions: 0o700])
        } catch { return nil }
        do {
            try data.write(to: list, options: .withoutOverwriting)
            return list
        } catch {
            try? FileManager.default.removeItem(at: directory)
            return nil
        }
    }

    static func options(_ list: URL) -> [String] {
        ["--no-recursive", "--dirs", "--from0", "--files-from=" + list.path]
    }
}
