import Darwin
import Foundation

enum Terminal {
    static func windowSize() -> WindowSize? {
        var size = winsize()
        guard isatty(STDOUT_FILENO) == 1, ioctl(STDOUT_FILENO, TTY.getWindowSize, &size) == 0, size.ws_col > 0 else {
            return nil
        }
        return WindowSize(cols: Int(size.ws_col), rows: Int(size.ws_row))
    }
}

/// `ddeck attach`: connects this terminal to a session. Works with any
/// terminal app or over SSH, and needs nothing from Doubledecker.app.
enum Attach {
    nonisolated(unsafe) private static var savedTerminal = termios()
    nonisolated(unsafe) private static var rawMode = false

    static let detachByte: UInt8 = 0x1C // Ctrl-\

    static func restoreTerminal() {
        if rawMode {
            tcsetattr(STDIN_FILENO, TCSAFLUSH, &savedTerminal)
            rawMode = false
        }
    }

    static func finish(_ message: String?, status: Int32 = 0) -> Never {
        restoreTerminal()
        if let message {
            FileHandle.standardError.write(Data("\r\n[ddeck] \(message)\r\n".utf8))
        }
        exit(status)
    }

    static func run(id: String) -> Never {
        let connection: DaemonConnection
        do {
            try Spawn.ensureDaemon(executable: executablePath)
            connection = try DaemonConnection()
            let size = Terminal.windowSize()
            try connection.send(Request(op: "attach", id: id, cols: size?.cols, rows: size?.rows))
            let response = try connection.nextResponse()
            guard response.ok, let session = response.session else {
                fail(response.error ?? "can't attach")
            }
            if isatty(STDIN_FILENO) == 1 {
                FileHandle.standardError.write(Data("[ddeck] attached to \(session.id) \(session.displayTitle) (Ctrl-\\ detaches)\r\n".utf8))
            }
        } catch {
            fail("\(error)")
        }

        if isatty(STDIN_FILENO) == 1, tcgetattr(STDIN_FILENO, &savedTerminal) == 0 {
            var raw = savedTerminal
            cfmakeraw(&raw)
            tcsetattr(STDIN_FILENO, TCSAFLUSH, &raw)
            rawMode = true
        }
        let interactive = rawMode

        // Daemon → stdout.
        Thread.detachNewThread {
            while true {
                let frame: Frame?
                do {
                    frame = try connection.nextFrame()
                } catch {
                    finish("lost the daemon: \(error)", status: 1)
                }
                guard let frame else { finish("the daemon hung up", status: 1) }
                switch frame.type {
                case .output:
                    try? UnixSocket.writeAll(STDOUT_FILENO, frame.payload)
                case .exited:
                    let code = Wire.decode(Response.self, from: frame)?.session?.exitCode ?? 0
                    finish(interactive ? "session ended (exit \(code))" : nil, status: 0)
                default:
                    break
                }
            }
        }

        // Window size changes → daemon.
        signal(SIGWINCH, SIG_IGN)
        let winch = DispatchSource.makeSignalSource(signal: SIGWINCH, queue: .main)
        winch.setEventHandler {
            if let size = Terminal.windowSize() {
                try? connection.send(Wire.json(size, type: .resize))
            }
        }
        winch.resume()

        // stdin → daemon.
        Thread.detachNewThread {
            while true {
                guard let data = try? UnixSocket.readSome(STDIN_FILENO, max: 4096) else {
                    if interactive { finish("detached") }
                    // Piped input ran out: give the session a moment to answer, then detach.
                    Thread.sleep(forTimeInterval: 1)
                    finish(nil)
                }
                if interactive, let index = data.firstIndex(of: detachByte) {
                    let before = data[data.startIndex ..< index]
                    if !before.isEmpty { try? connection.send(Wire.frame(.input, Data(before))) }
                    finish("detached")
                }
                do {
                    try connection.send(Wire.frame(.input, data))
                } catch {
                    finish("lost the daemon: \(error)", status: 1)
                }
            }
        }

        withExtendedLifetime(winch) {
            dispatchMain()
        }
    }
}
