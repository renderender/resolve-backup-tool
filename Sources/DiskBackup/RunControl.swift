import Foundation
import Darwin

struct JobStopped: Error {}

final class RunControl: @unchecked Sendable {
    private let condition = NSCondition()
    private var pid: pid_t = 0
    private var paused = false
    private var stopped = false
    private var pausedAt: TimeInterval?
    private var pausedTime: TimeInterval = 0

    var activeTime: TimeInterval {
        condition.lock()
        defer { condition.unlock() }
        return (pausedAt ?? ProcessInfo.processInfo.systemUptime) - pausedTime
    }

    func setPaused(_ value: Bool) {
        condition.lock()
        defer { condition.unlock() }
        guard !stopped, paused != value else { return }
        paused = value
        let now = ProcessInfo.processInfo.systemUptime
        if value {
            pausedAt = now
        } else if let started = pausedAt {
            pausedTime += now - started
            pausedAt = nil
        }
        if pid > 0 { kill(-pid, value ? SIGSTOP : SIGCONT) }
        condition.broadcast()
    }

    func stop() {
        condition.lock()
        defer { condition.unlock() }
        guard !stopped else { return }
        stopped = true
        if pid > 0 {
            let group = pid
            kill(-group, SIGTERM)
            kill(-group, SIGCONT)
            DispatchQueue.global().asyncAfter(deadline: .now() + 2) { [weak self] in
                guard let self else { return }
                self.condition.lock()
                if self.pid == group { kill(-group, SIGKILL) }
                self.condition.unlock()
            }
        }
        condition.broadcast()
    }

    func checkpoint() throws {
        condition.lock()
        defer { condition.unlock() }
        while paused && !stopped { condition.wait() }
        if stopped { throw JobStopped() }
    }

    func spawn(_ launch: () throws -> pid_t) throws -> pid_t {
        condition.lock()
        defer { condition.unlock() }
        while paused && !stopped { condition.wait() }
        if stopped { throw JobStopped() }
        pid = try launch()
        return pid
    }

    func reap(_ child: pid_t) -> Int32 {
        // Wait for exit without releasing the PID. Reap and clear it under the
        // same lock used by signal senders so they cannot target a recycled PID.
        var exitInfo = siginfo_t()
        var observed: Int32
        repeat {
            observed = waitid(P_PID, id_t(child), &exitInfo, WEXITED | WNOWAIT)
        } while observed < 0 && errno == EINTR

        condition.lock()
        defer { condition.unlock() }
        pid = 0
        var status: Int32 = 0
        var result: pid_t
        repeat {
            result = waitpid(child, &status, WNOHANG)
        } while result < 0 && errno == EINTR
        guard result == child else { return 1 }
        let signal = status & 0x7f
        return signal == 0 ? (status >> 8) & 0xff : 128 + signal
    }
}

extension Rsync {
    func start(_ arguments: [String], pipe: Pipe) throws -> pid_t {
        func check(_ result: Int32) throws {
            if result != 0 { throw NSError(domain: NSPOSIXErrorDomain, code: Int(result)) }
        }
        var actions: posix_spawn_file_actions_t?
        try check(posix_spawn_file_actions_init(&actions))
        defer { posix_spawn_file_actions_destroy(&actions) }
        var attributes: posix_spawnattr_t?
        try check(posix_spawnattr_init(&attributes))
        defer { posix_spawnattr_destroy(&attributes) }

        let readFD = pipe.fileHandleForReading.fileDescriptor
        let writeFD = pipe.fileHandleForWriting.fileDescriptor
        try check(posix_spawn_file_actions_addclose(&actions, readFD))
        try check(posix_spawn_file_actions_adddup2(&actions, writeFD, STDOUT_FILENO))
        try check(posix_spawn_file_actions_adddup2(&actions, writeFD, STDERR_FILENO))
        try check(posix_spawn_file_actions_addclose(&actions, writeFD))
        try check(posix_spawn_file_actions_addopen(&actions, STDIN_FILENO, "/dev/null", O_RDONLY, 0))
        try check(posix_spawnattr_setpgroup(&attributes, 0))
        try check(posix_spawnattr_setflags(&attributes, Int16(POSIX_SPAWN_SETPGROUP)))

        var environment = ProcessInfo.processInfo.environment
        environment["LC_ALL"] = "C"
        environment.removeValue(forKey: "RSYNC_CHECKSUM_LIST")
        var argv = ([executable] + arguments).map { strdup($0) }
        var envp = environment.map { strdup("\($0.key)=\($0.value)") }
        defer { argv.forEach { free($0) }; envp.forEach { free($0) } }
        argv.append(nil)
        envp.append(nil)
        var child: pid_t = 0
        try check(posix_spawn(&child, executable, &actions, &attributes, &argv, &envp))
        return child
    }
}
