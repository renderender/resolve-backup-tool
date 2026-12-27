import Foundation

@main
struct BackupTests {
    static func main() throws {
        let tests = BackupTests()
        try tests.testItemizedOutput()
        tests.testStopRunningProcess()
        try tests.testSilentComparisonTimeout()
        try tests.testVerificationReminder()
        try tests.testVolumeExclusions()
        tests.testFileAndByteProgress()
        try tests.testFileActivity()
        try tests.testReceiverActivity()
        try tests.testIncrementalPlan()
        try tests.testLiveMetrics()
        try tests.testContentVerification()
        try tests.testResolveRestore()
        try tests.testResolvePathsFollowUserHome()
        try tests.testResolveDiscoveryAndPreview()
        try tests.testSelectiveResolveImport()
        try tests.testChecksumDetectsCorruptionWithSameSizeAndTimestamp()
        try tests.testStoppedCopyDoesNotPublishOrPrune()
        try tests.testRetentionKeepsUnmarkedAndForeignDirectories()
        print("Parser, Prüfsummen, Stopp, fehlgeschlagene Verifizierung und Retention: OK")
    }

    func testSelectiveResolveImport() throws {
        try withScratch { temporary in
            let root = temporary.resolvingSymlinksInPath()
            let fm = FileManager.default
            let active = try directory("active", in: root)
            let store = try directory("backup", in: root)
            let safety = try directory("safety", in: root)
            let prefs = try directory("prefs", in: root).url
            let old = active.url.appendingPathComponent("project.db")
            try Data("old".utf8).write(to: old)
            try Data("existing-system".utf8).write(to: prefs.appendingPathComponent("config.dat"))
            let backup = ResolveBackup(target: store, retention: 0)
            try backup.prepare(source: active)
            try fm.createDirectory(at: backup.destination, withIntermediateDirectories: false)
            try Data("new".utf8).write(to: backup.destination.appendingPathComponent("project.db"))
            let bundle = backup.staging.appendingPathComponent("Resolve Preferences/User")
            try fm.createDirectory(at: bundle, withIntermediateDirectories: true)
            try Data("backup-user".utf8).write(to: bundle.appendingPathComponent("config.user.xml"))
            try Data("backup-system".utf8).write(to: bundle.appendingPathComponent("config.dat"))
            _ = try backup.publish()
            let catalog = try ResolveRestoreCatalog(selection: store.url)
            let version = try unwrap(try catalog.versions().first)
            let action = ResolveImport(catalog: catalog, version: version)
            let result = try action.apply(selectedPreferences: [.user], library: true, replacing: true,
                                          backupTarget: safety, roots: [("User", prefs)],
                                          localRoot: root.appendingPathComponent("restored"),
                                          production: { _ in .init(url: active.url, existing: active) })
            equal(try Data(contentsOf: old), Data("new".utf8))
            equal(try Data(contentsOf: prefs.appendingPathComponent("config.user.xml")), Data("backup-user".utf8))
            equal(try Data(contentsOf: prefs.appendingPathComponent("config.dat")), Data("existing-system".utf8))
            let previous = try unwrap(result.previous)
            equal(try Data(contentsOf: previous.appendingPathComponent("project.db")), Data("old".utf8))
            let clean = root.appendingPathComponent("clean-resolve", isDirectory: true)
            let installed = try action.apply(selectedPreferences: [], library: true, replacing: true,
                                             backupTarget: nil, localRoot: root.appendingPathComponent("staging"),
                                             production: { try ResolveImport.productionDestination(for: $0, parent: clean) },
                                             requireSafetyBackup: true)
            let installedURL = try unwrap(installed.library)
            equal(installedURL.path, clean.appendingPathComponent("Resolve Disk Database").path)
            equal(try Data(contentsOf: installedURL.appendingPathComponent("project.db")), Data("new".utf8))
            expectNil(installed.previous)
            throwsError(try action.apply(selectedPreferences: [], library: true, replacing: true,
                                         backupTarget: nil, localRoot: root.appendingPathComponent("staging"),
                                         production: { try ResolveImport.productionDestination(for: $0, parent: clean) },
                                         requireSafetyBackup: true))
            let safeguard = try ResolveRestoreCatalog(selection: safety.url)
            let safeguarded = try unwrap(try safeguard.versions().first)
            equal(try Data(contentsOf: safeguarded.library.appendingPathComponent("project.db")), Data("old".utf8))
        }
    }

    func testResolveDiscoveryAndPreview() throws {
        try withScratch { temporary in
            let root = temporary.resolvingSymlinksInPath()
            let user = try directory("user", in: root).url
            let shared = try directory("shared", in: root).url
            let local = try directory("Resolve Project Library", in: user)
            let legacy = try directory("Resolve Disk Database", in: shared)
            let fm = FileManager.default
            let projectRoot = legacy.url.appendingPathComponent("Resolve Projects/Users/guest/Projects")
            for name in ["Dokumentation", "Kunden/Interview"] {
                let project = projectRoot.appendingPathComponent(name)
                try fm.createDirectory(at: project, withIntermediateDirectories: true)
                try Data().write(to: project.appendingPathComponent("Project.db"))
            }
            try fm.createSymbolicLink(at: projectRoot.appendingPathComponent("Alias"),
                                     withDestinationURL: projectRoot.appendingPathComponent("Dokumentation"))
            let discovered = try ResolveBackup.discoveredLibraries(parents: [user, shared])
            equal(discovered.map(\.path), [local.path, legacy.path])
            throwsError(try ResolveImport.productionDestination(for: "Resolve Project Library",
                                                               parent: user, additionalParents: [shared]))
            let selected = try ResolveImport.productionDestination(for: "Resolve Project Library",
                                                                   parent: user, additionalParents: [shared],
                                                                   chosenPath: legacy.path)
            equal(selected.url.path, legacy.path)
            let projects = try ResolveProjectPreview.read(legacy.url)
            equal(projects.map(\.projectPath), ["Dokumentation", "Kunden/Interview"])
            equal(projects.map(\.name), ["Dokumentation", "Interview"])
            expect(try ResolveProjectPreview.read(local.url).isEmpty)
        }
    }

    func testResolvePathsFollowUserHome() throws {
        try withScratch { temporary in
            let root = temporary.resolvingSymlinksInPath()
            for account in ["Editor A", "Editor B"] {
                let home = root.appendingPathComponent(account, isDirectory: true)
                let folder = ResolveBackup.libraryDirectory(in: home)
                equal(folder.path, home.path + "/Library/Application Support/Blackmagic Design/DaVinci Resolve")
                let destination = try ResolveImport.productionDestination(for: "Resolve Project Library", parent: folder)
                equal(destination.url.path, folder.path + "/Resolve Project Library")
                expectNil(destination.existing)
            }
        }
    }

    func testResolveRestore() throws {
        try withScratch { root in
            let fm = FileManager.default
            let source = try directory("source", in: root)
            let target = try directory("backup", in: root)
            let first = ResolveBackup(target: target, retention: 0)
            try first.prepare(source: source)
            try fm.createDirectory(at: first.destination, withIntermediateDirectories: false)
            try Data("previous".utf8).write(to: first.destination.appendingPathComponent("project.db"))
            let firstName = try first.publish()
            let second = ResolveBackup(target: target, retention: 0, databaseName: "Resolve Project Library")
            try second.prepare(source: source)
            try fm.createDirectory(at: second.destination, withIntermediateDirectories: false)
            try Data("transfer".utf8).write(to: second.destination.appendingPathComponent("project.db"))
            let secondName = try second.publish()
            let pending = ResolveBackup(target: target, retention: 1)
            try pending.prepare(source: source)
            try fm.createDirectory(at: pending.destination, withIntermediateDirectories: false)
            let catalog = try ResolveRestoreCatalog(selection: target.url)
            let versions = try catalog.versions()
            equal(Set(versions.map { $0.directory.lastPathComponent }), Set([firstName, secondName]))
            let selected = try unwrap(versions.first { $0.directory.lastPathComponent == secondName })
            let local = root.resolvingSymlinksInPath().appendingPathComponent("restored")
            let a = try catalog.restore(selected, into: local)
            let b = try catalog.restore(selected, into: local)
            expect(a != b)
            equal(try Data(contentsOf: a.appendingPathComponent("project.db")), Data("transfer".utf8))
            equal(try Data(contentsOf: b.appendingPathComponent("project.db")), Data("transfer".utf8))
            equal(try catalog.versions().count, 2)
        }
    }

    func testContentVerification() throws {
        try withScratch { root in
            let source = try directory("source", in: root).url
            let target = try directory("target", in: root).url
            let media = try directory("Media", in: source).url
            let file = media.appendingPathComponent("clip #1.mov")
            let data = Data(repeating: 42, count: 5 * 1024 * 1024 + 17)
            try data.write(to: file)
            try Data().write(to: source.appendingPathComponent(".empty"))
            let rsync = Rsync.installed
            let filters = ["--exclude=/.Trashes/"]
            let ignored = try directory(".Trashes", in: source).url
            try data.write(to: ignored.appendingPathComponent("ignored"))
            equal(try rsync.run(rsync.arguments(source: source, destination: target, dryRun: false, filters: filters)) { _ in }, 0)
            let activity = FileActivity()
            func verify(_ control: RunControl = RunControl()) throws {
                activity.record(nil, at: control.activeTime)
                try rsync.verifyContents(source: source, destination: target, control: control,
                                         filters: filters, activity: activity) { _ in }
            }
            try verify()
            let result = try unwrap(activity.snapshot.verification)
            equal(result.files, 2)
            equal(result.bytes, Int64(data.count))
            equal(result.fraction, 1)
            var half = VerificationProgress(total: 100, count: 1)
            half.bytes = 50
            equal(half.fraction, 0.5)
            equal(half.files, 0)
            let stopped = RunControl()
            stopped.stop()
            throwsError(try verify(stopped))
            let copied = target.appendingPathComponent("Media/clip #1.mov")
            let fm = FileManager.default
            let timestamp = try unwrap(try fm.attributesOfItem(atPath: copied.path)[.modificationDate] as? Date)
            var corrupt = data
            corrupt[corrupt.count - 1] = 0
            try corrupt.write(to: copied)
            try fm.setAttributes([.modificationDate: timestamp], ofItemAtPath: copied.path)
            throwsError(try verify())
            equal(activity.snapshot.verification?.bytes, 4 * 1024 * 1024)
            try fm.removeItem(at: copied)
            throwsError(try verify())
            try fm.createSymbolicLink(at: copied, withDestinationURL: file)
            throwsError(try verify())
        }
    }

    func testLiveMetrics() throws {
        let activity = FileActivity()
        expectNil(activity.snapshot.fraction)
        expect(activity.listMessage("Transfer starting: 4 files"))
        expectFalse(activity.listMessage("rsync: error: Permission denied"))
        _ = activity.metrics(at: 0)
        activity.record(ItemChange("DB|.d       |96|./"), at: 0.1)
        expect(activity.receiverMessage("rsync(123): : clip: skipping: up to date", at: 0.2))
        equal(activity.snapshot.fraction, 0.5)
        activity.record(ItemChange("DB|.f       |23|clip"), at: 0.3)
        equal(activity.snapshot.fraction, 0.5)
        activity.record(ItemChange("DB|>f+++++++|30|clip 2"), at: 0.4)
        equal(activity.metrics(at: 1).rate, 2)
        equal(activity.snapshot.fraction, 0.75)
        equal(activity.metrics(at: 3).rate, 0)
        activity.record(nil, at: 4)
        expectNil(activity.metrics(at: 4).rate)
        expectNil(activity.snapshot.fraction)
        var a = RsyncSample(group: getpid(), roots: [])
        var b = a
        a.disk = [1: (100, 200), 2: (0, 0)]
        b.disk = [1: (2100, 200), 2: (0, 1000), 3: (500, 500)]
        let rates = try unwrap(b.rates(from: a, interval: 2))
        equal(rates.read, 1000)
        equal(rates.written, 500)
        expectNil(b.rates(from: a, interval: 0))
        var transfer = Transfer()
        var atTick = 0
        let shell = Rsync(executable: "/bin/sh", modern: false)
        let script = "echo 'DB|>f+++++++|12|one'; echo '12 100% 1MB/s 00:00:00 (xfer#1, to-check=0/1)'; sleep 2"
        equal(try shell.run(["-c", script], activity: activity, onTick: {
            atTick = transfer.completedFiles
        }) { _ = transfer.update($0) }, 0)
        equal(atTick, 1)
    }

    func testIncrementalPlan() throws {
        try withScratch { root in
            let rsync = Rsync.installed
            let source = try directory("source", in: root).url
            let target = try directory("target", in: root).url
            let folder = try directory("media", in: source).url
            let fm = FileManager.default
            for i in 0..<100 {
                try Data("same".utf8).write(to: folder.appendingPathComponent("clip-\(i)"))
            }
            let copy = rsync.arguments(source: source, destination: target, dryRun: false)
            equal(try rsync.run(copy) { _ in }, 0)
            let names = ["#clip", ";clip", "media/hidden\nclip", "media/clip-3", "media/Ü | clip", "media/.secret", "media/a\\#123"]
            for name in names { try Data("changed".utf8).write(to: source.appendingPathComponent(name)) }
            _ = try directory("empty", in: folder)
            try fm.createSymbolicLink(atPath: folder.appendingPathComponent("link").path, withDestinationPath: "clip-3")
            try Data("keep".utf8).write(to: target.appendingPathComponent("only-at-target"))
            let dry = rsync.listOptions + rsync.arguments(source: source, destination: target, dryRun: true, includeUnchanged: true)
            var plan = TransferPlan()
            expectFalse(plan.canSkipCopy(complete: true))
            plan.observe(ItemChange("DB|.d       |96|./"))
            expect(plan.canSkipCopy(complete: true))
            expectFalse(plan.canSkipCopy(complete: false))
            var result = Comparison()
            plan = TransferPlan()
            let activity = FileActivity()
            equal(try rsync.run(dry) { line in
                if activity.listMessage(line) { return }
                let item = ItemChange(line)
                activity.record(item, at: 0)
                plan.observe(item)
                if let item { result.add(item, destination: target) }
            }, 0)
            if !rsync.modern { equal(activity.snapshot.fraction, 1) }
            equal(result.unchanged, 99)
            expectNil(plan.writeIfUseful(unchanged: 99, complete: false))
            let list = try unwrap(plan.writeIfUseful(unchanged: result.unchanged, complete: true))
            defer { try? fm.removeItem(at: list.deletingLastPathComponent()) }
            let fast = rsync.arguments(source: source, destination: target, dryRun: false,
                                       filters: TransferPlan.options(list), includeUnchanged: true)
            var transfer = Transfer()
            equal(try rsync.run(fast) { line in
                expectFalse(line.contains("media/clip-99"))
                _ = transfer.update(line)
            }, 0)
            equal(transfer.completedFiles, names.count)
            for name in names { equal(try Data(contentsOf: target.appendingPathComponent(name)), Data("changed".utf8)) }
            expect(fm.fileExists(atPath: target.appendingPathComponent("media/empty").path))
            equal(try fm.destinationOfSymbolicLink(atPath: target.appendingPathComponent("media/link").path), "clip-3")
            equal(try Data(contentsOf: target.appendingPathComponent("only-at-target")), Data("keep".utf8))
            try rsync.verify(source: source, destination: target, control: RunControl()) { _ in }
            plan.observe(nil)
            expectNil(plan.writeIfUseful(unchanged: 99, complete: true))
        }
    }

    func testReceiverActivity() throws {
        let activity = FileActivity()
        expectFalse(activity.receiverMessage("rsync(123): error: Permission denied", at: 1))
        expect(activity.receiverMessage("rsync(123): : folder/one: two.mov: skipping: up to date", at: 2))
        equal(activity.snapshot.path, "folder/one: two.mov")
        equal(activity.snapshot.unchanged, 1)
        activity.record(nil, at: 3)
        equal(activity.snapshot.unchanged, 0)
        try withScratch { root in
            let source = try directory("source", in: root).url.resolvingSymlinksInPath()
            let target = try directory("target", in: root).url
            let file = source.appendingPathComponent("clip 01.mov")
            try Data("footage".utf8).write(to: file)
            let rsync = Rsync.installed
            if !rsync.modern {
                let args = ["-vvv"] + rsync.arguments(source: source, destination: target, dryRun: false, includeUnchanged: true)
                for pass in 0...1 {
                    var transfer = Transfer()
                    equal(try rsync.run(args) { line in
                        if !activity.receiverMessage(line, at: 4) { _ = transfer.update(line) }
                    }, 0)
                    equal(transfer.completedFiles, 1 - pass)
                    equal(activity.snapshot.unchanged, pass)
                }
            }
            let shell = Rsync(executable: "/bin/sh", modern: false)
            equal(try shell.run(["-c", "exec 3< \"$1\"; sleep 2", "test", file.path],
                                activity: activity, roots: [source.path]) { _ in }, 0)
            equal(activity.snapshot.openFile.map { URL(fileURLWithPath: $0).resolvingSymlinksInPath().path }, file.path)
        }
    }

    func testFileActivity() throws {
        try withScratch { root in
            let source = try directory("source", in: root).url
            let target = try directory("target", in: root).url
            let name = "clip 01.mov"
            try Data("footage".utf8).write(to: source.appendingPathComponent(name))
            let activity = FileActivity()
            let rsync = Rsync.installed
            let args = rsync.arguments(source: source, destination: target, dryRun: false, includeUnchanged: true)
            for copying in [true, false] {
                var transfer = Transfer()
                var seen = false
                equal(try rsync.run(args) { line in
                    let item = ItemChange(line)
                    if let item, item.isFile {
                        activity.record(item, at: 1, transferring: item.transfersData)
                        equal(activity.snapshot.path, name)
                        equal(activity.snapshot.transferring, copying)
                        seen = true
                    }
                    _ = transfer.update(line, item: item)
                }, 0)
                expect(seen)
                equal(transfer.completedFiles, copying ? 1 : 0)
                equal(transfer.bytes, copying ? 7 : 0)
            }
            activity.record(nil, at: 2)
            equal(activity.snapshot.path, "")
            try rsync.verify(source: source, destination: target, control: RunControl(), activity: activity) {
                expectFalse($0.contains(name))
            }
            equal(activity.snapshot.path, name)
        }
    }

    func testFileAndByteProgress() {
        var transfer = Transfer()
        expect(transfer.update("DB|>f+++++++|0|empty"))
        expect(transfer.update("0 nan% 00:00:00 (xfer#1, to-check=1/3)"))
        equal(transfer.completedFiles, 1)
        equal(transfer.bytes, 0)
        expect(transfer.update("DB|>f+++++++++|2000|folder/large file"))
        expect(transfer.update("1,000 50% 1.00MB/s 00:00:01"))
        equal(transfer.completedFiles, 1)
        equal(transfer.bytes, 1000)
        equal(transfer.file, "folder/large file")
        expect(transfer.update("2,000 100% 1.00MB/s 00:00:01 (xfr#2, to-chk=0/3)"))
        expect(transfer.update("2,000 100% 1.00MB/s 00:00:01 (xfr#2, to-chk=0/3)"))
        equal(transfer.completedFiles, 2)
        equal(transfer.bytes, 2000)
    }

    func testVolumeExclusions() throws {
        try withScratch { root in
            let fm = FileManager.default
            let source = try directory("source", in: root).url
            let target = try directory("target", in: root).url
            let filters = SystemFolderExclusion.allCases.map(\.rsyncFilter)
            for folder in SystemFolderExclusion.allCases {
                for base in [source, target] {
                    let excluded = base.appendingPathComponent(folder.rawValue)
                    try fm.createDirectory(at: excluded, withIntermediateDirectories: false)
                    try Data(base.lastPathComponent.utf8).write(to: excluded.appendingPathComponent("keep"))
                }
            }
            let nested = source.appendingPathComponent("folder/.Trashes", isDirectory: true)
            try fm.createDirectory(at: nested, withIntermediateDirectories: true)
            try Data("nested".utf8).write(to: nested.appendingPathComponent("file"))
            let rsync = Rsync.installed
            var result = Comparison()
            let dry = rsync.arguments(source: source, destination: target, dryRun: true, filters: filters, includeUnchanged: true)
            equal(try rsync.run(dry) { if let item = ItemChange($0) { result.add(item, destination: target) } }, 0)
            equal(result.new, 1)
            equal(result.unchanged, 0)
            let copy = rsync.arguments(source: source, destination: target, dryRun: false, filters: filters)
            equal(try rsync.run(copy) { _ in }, 0)
            expect(fm.fileExists(atPath: target.appendingPathComponent("folder/.Trashes/file").path))
            result = Comparison()
            equal(try rsync.run(dry) { if let item = ItemChange($0) { result.add(item, destination: target) } }, 0)
            equal(result.unchanged, 1)
            equal(result.new, 0)
            equal(result.changed, 0)
            for folder in SystemFolderExclusion.allCases {
                equal(try Data(contentsOf: target.appendingPathComponent(folder.rawValue + "/keep")), Data("target".utf8))
            }
            try rsync.verify(source: source, destination: target, control: RunControl(), filters: filters) { _ in }
            throwsError(try rsync.verify(source: source, destination: target, control: RunControl()) { _ in })
        }
    }

    func testVerificationReminder() throws {
        var reminder = VerificationReminder()
        for _ in 1..<VerificationReminder.interval { expectFalse(reminder.recordSuccess(verified: false)) }
        expect(reminder.recordSuccess(verified: false))
        reminder.scheduled = true
        let data = try JSONEncoder().encode(reminder)
        reminder = try JSONDecoder().decode(VerificationReminder.self, from: data)
        expect(reminder.scheduled)
        expectFalse(reminder.recordSuccess(verified: true))
        expectFalse(reminder.scheduled)
        for _ in 1..<VerificationReminder.interval { expectFalse(reminder.recordSuccess(verified: false)) }
        expect(reminder.recordSuccess(verified: false))
    }

    func testSilentComparisonTimeout() throws {
        let start = ProcessInfo.processInfo.systemUptime
        do {
            _ = try Rsync(executable: "/bin/sleep", modern: false).run(["30"], idleTimeout: 1) { _ in }
            preconditionFailure("Expected a timeout")
        } catch is BackupError {
            expect(ProcessInfo.processInfo.systemUptime - start < 5)
        }
    }

    func testStopRunningProcess() {
        let control = RunControl()
        let started = DispatchSemaphore(value: 0)
        let stopped = DispatchSemaphore(value: 0)
        DispatchQueue.global().async {
            do {
                _ = try Rsync(executable: "/bin/sh", modern: false).run(
                    ["-c", "echo ready; /bin/sleep 30 & wait"], control: control
                ) { _ in started.signal() }
            } catch is JobStopped {
                stopped.signal()
            } catch {
                return
            }
        }
        expect(started.wait(timeout: .now() + 5) == .success)
        control.setPaused(true)
        control.setPaused(false)
        control.stop()
        expect(stopped.wait(timeout: .now() + 5) == .success)
    }

    func testItemizedOutput() throws {
        expectNil(ItemChange("DB|invalid|42|file"))
        let entry = try unwrap(ItemChange(##"DB|>f+++++++|42|a|\#303\#244\#012.txt"##))
        equal(entry.relativePath, "a|ä\n.txt")
        equal(entry.name, "a|ä␊.txt")
        expect(entry.isNew && entry.isFile && entry.transfersData)
        expect(try unwrap(ItemChange("DB|>fc........|42|file")).requiresContentUpdate)
        expectFalse(try unwrap(ItemChange("DB|.f..t....|42|file")).requiresContentUpdate)
    }

    func testChecksumDetectsCorruptionWithSameSizeAndTimestamp() throws {
        try withScratch { root in
            let source = root.appendingPathComponent("source")
            let target = root.appendingPathComponent("target")
            try FileManager.default.createDirectory(at: source, withIntermediateDirectories: false)
            let file = source.appendingPathComponent("data")
            try Data("original".utf8).write(to: file)
            let rsync = Rsync.installed
            let code = try rsync.run(rsync.arguments(source: source, destination: target, dryRun: false)) { _ in }
            equal(code, 0)
            try rsync.verify(source: source, destination: target, control: RunControl()) { _ in }
            let copied = target.appendingPathComponent("data")
            let attributes = try FileManager.default.attributesOfItem(atPath: copied.path)
            let timestamp = try unwrap(attributes[.modificationDate] as? Date)
            try Data("modified".utf8).write(to: copied)
            try FileManager.default.setAttributes([.modificationDate: timestamp], ofItemAtPath: copied.path)
            throwsError(try rsync.verify(source: source, destination: target, control: RunControl()) { _ in })
        }
    }

    func testStoppedCopyDoesNotPublishOrPrune() throws {
        try withScratch { root in
            let source = try directory("source", in: root)
            let target = try directory("target", in: root)
            let old = ResolveBackup(target: target, retention: 0)
            try old.prepare(source: source)
            try FileManager.default.createDirectory(at: old.destination, withIntermediateDirectories: false)
            let oldName = try old.publish()
            try Data("original".utf8).write(to: source.url.appendingPathComponent("data"))
            let paths = BackupPaths(source: source, target: target)

            let stopped = ResolveBackup(target: target, retention: 1)
            let control = RunControl()
            let stoppedResult = JobRunner(paths: paths, resolve: stopped, copy: true, verify: true, control: control)
                .run { event in
                    if case .comparison = event { control.stop() }
                }
            equal(stoppedResult.phase, .stopped)

            let corrupt = ResolveBackup(target: target, retention: 1)
            var corruptionError: Error?
            let corruptResult = JobRunner(paths: paths, resolve: corrupt, copy: true, verify: true, control: RunControl())
                .run { event in
                    if case .verification = event {
                        do {
                            try Data("modified".utf8).write(to: corrupt.destination.appendingPathComponent("data"))
                        } catch { corruptionError = error }
                    }
                }
            if let corruptionError { throw corruptionError }
            equal(corruptResult.phase, .failed)
            expect(corruptResult.detail.contains(L("Verification failed", "Verifizierung fehlgeschlagen")))
            let remaining = try FileManager.default.contentsOfDirectory(atPath: stopped.root.path)
            equal(remaining, [oldName])
        }
    }

    func testRetentionKeepsUnmarkedAndForeignDirectories() throws {
        try withScratch { root in
            let source = try directory("source", in: root)
            let target = try directory("target", in: root)
            for limit in [1, 5, 10, 0] {
                let selected = try directory("retention-\(limit)", in: target.url)
                let first = ResolveBackup(target: selected, retention: 0)
                try first.prepare(source: source)
                _ = try first.publish()
                let foreign = first.root.appendingPathComponent("Resolve_foreign_" + UUID().uuidString)
                try FileManager.default.createDirectory(at: foreign, withIntermediateDirectories: false)
                let link = first.root.appendingPathComponent("Resolve_link_" + UUID().uuidString)
                try FileManager.default.createSymbolicLink(at: link, withDestinationURL: foreign)
                for _ in 0..<11 {
                    let next = ResolveBackup(target: selected, retention: limit)
                    try next.prepare(source: source)
                    _ = try next.publish()
                }
                let versions = try FileManager.default.contentsOfDirectory(atPath: first.root.path)
                expect(versions.contains(foreign.lastPathComponent))
                expect(versions.contains(link.lastPathComponent))
                equal(versions.count - 2, limit == 0 ? 12 : limit)
            }
        }
    }

    private func directory(_ name: String, in parent: URL) throws -> Volume {
        let url = parent.appendingPathComponent(name)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: false)
        return try Volume(url, allowFolder: true)
    }

    private func withScratch(_ body: (URL) throws -> Void) throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: url) }
        try body(url)
    }
}

private func expect(_ condition: Bool, file: StaticString = #file, line: UInt = #line) {
    precondition(condition, "Regressionsprüfung fehlgeschlagen", file: file, line: line)
}

private func expectFalse(_ condition: Bool, file: StaticString = #file, line: UInt = #line) {
    expect(!condition, file: file, line: line)
}

private func expectNil<T>(_ value: T?, file: StaticString = #file, line: UInt = #line) {
    expect(value == nil, file: file, line: line)
}

private func equal<T: Equatable>(_ lhs: T, _ rhs: T, file: StaticString = #file, line: UInt = #line) {
    precondition(lhs == rhs, "\(lhs) ≠ \(rhs)", file: file, line: line)
}

private func unwrap<T>(_ value: T?, file: StaticString = #file, line: UInt = #line) throws -> T {
    guard let value else { preconditionFailure("Wert fehlt", file: file, line: line) }
    return value
}

private func throwsError<T>(_ expression: @autoclosure () throws -> T,
                            file: StaticString = #file, line: UInt = #line) {
    do { _ = try expression() } catch { return }
    preconditionFailure("Fehler erwartet", file: file, line: line)
}
