import Darwin
import Foundation

enum Spawn {
    struct Failure: Error, CustomStringConvertible {
        let code: Int32
        var description: String { "posix_spawn: \(String(cString: strerror(code)))" }
    }

    /// Starts `path` with `arguments` (argv[0] included). `stdio` gives the
    /// descriptors for 0, 1 and 2; every other descriptor is closed in the child.
    /// Signal handling and the signal mask are reset to defaults, so a parent
    /// that ignores SIGPIPE doesn't pass that on.
    static func run(
        path: String,
        arguments: [String],
        environment: [String: String],
        stdio: (Int32, Int32, Int32),
        workingDirectory: String? = nil,
        newProcessGroup: Bool = false
    ) throws -> pid_t {
        var actions: posix_spawn_file_actions_t?
        posix_spawn_file_actions_init(&actions)
        defer { posix_spawn_file_actions_destroy(&actions) }
        posix_spawn_file_actions_adddup2(&actions, stdio.0, 0)
        posix_spawn_file_actions_adddup2(&actions, stdio.1, 1)
        posix_spawn_file_actions_adddup2(&actions, stdio.2, 2)
        if let workingDirectory {
            posix_spawn_file_actions_addchdir_np(&actions, workingDirectory)
        }

        var attributes: posix_spawnattr_t?
        posix_spawnattr_init(&attributes)
        defer { posix_spawnattr_destroy(&attributes) }
        var defaults = sigset_t()
        sigfillset(&defaults)
        posix_spawnattr_setsigdefault(&attributes, &defaults)
        var mask = sigset_t()
        sigemptyset(&mask)
        posix_spawnattr_setsigmask(&attributes, &mask)
        var flags = POSIX_SPAWN_SETSIGDEF | POSIX_SPAWN_SETSIGMASK | POSIX_SPAWN_CLOEXEC_DEFAULT
        if newProcessGroup {
            // So the whole run (a shell and what it starts) can be stopped at once.
            flags |= POSIX_SPAWN_SETPGROUP
            posix_spawnattr_setpgroup(&attributes, 0)
        }
        posix_spawnattr_setflags(&attributes, Int16(flags))

        let argv = arguments.map { strdup($0) } + [nil]
        let envp = environment.map { strdup("\($0.key)=\($0.value)") } + [nil]
        defer {
            argv.forEach { free($0) }
            envp.forEach { free($0) }
        }

        var pid: pid_t = 0
        let result = posix_spawn(&pid, path, &actions, &attributes, argv, envp)
        guard result == 0 else { throw Failure(code: result) }
        return pid
    }

    /// Makes sure a daemon is listening, starting `ddeck daemon` from
    /// `executable` if not. Waits up to three seconds for it to come up.
    static func ensureDaemon(executable: String) throws {
        if (try? DaemonConnection.request(Request(op: "ping"))) != nil { return }

        try FileManager.default.createDirectory(
            at: DDeckPaths.supportDirectory, withIntermediateDirectories: true)
        let devNull = open("/dev/null", O_RDWR)
        let log = open(DDeckPaths.daemonLog.path, O_WRONLY | O_CREAT | O_APPEND, 0o644)
        defer {
            close(devNull)
            if log >= 0 { close(log) }
        }
        let output = log >= 0 ? log : devNull
        let pid = try run(
            path: executable,
            arguments: ["ddeck", "daemon"],
            environment: ProcessInfo.processInfo.environment,
            stdio: (devNull, output, output))

        // The daemon detaches into its own session; reap it if it exits early.
        DispatchQueue.global().async {
            var status: Int32 = 0
            waitpid(pid, &status, 0)
        }

        let deadline = Date().addingTimeInterval(3)
        while Date() < deadline {
            if (try? DaemonConnection.request(Request(op: "ping"))) != nil { return }
            usleep(50_000)
        }
        throw SocketError.system("connect (daemon did not start, see \(DDeckPaths.daemonLog.path))", ECONNREFUSED)
    }
}

/// ioctl request numbers that Swift can't import from the C macros.
enum TTY {
    static let setControllingTerminal: UInt = 0x2000_7461 // TIOCSCTTY
    static let getWindowSize: UInt = 0x4008_7468 // TIOCGWINSZ
    static let setWindowSize: UInt = 0x8008_7467 // TIOCSWINSZ
}
