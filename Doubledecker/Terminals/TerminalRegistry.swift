import AppKit
import GhosttyTerminal

/// One libghostty view per session, created the first time the session is
/// shown and kept until the session goes away. Layouts never own terminal
/// views: they borrow them through `TerminalSlot`, so rebuilding a deck's
/// component tree can't reset a terminal.
@MainActor
final class TerminalRegistry {
    private var hosts: [String: TerminalHost] = [:]
    private let controller = TerminalController { builder in
        builder.withFontSize(13)
        builder.withWindowPaddingX(6)
        builder.withWindowPaddingY(4)
    }

    var allHosts: [TerminalHost] {
        hosts.values.sorted { $0.sessionId < $1.sessionId }
    }

    func host(for sessionId: String) -> TerminalHost {
        if let host = hosts[sessionId] { return host }
        let host = TerminalHost(sessionId: sessionId, controller: controller)
        hosts[sessionId] = host
        return host
    }

    /// Drops views for sessions the daemon no longer has.
    func prune(keeping ids: Set<String>) {
        for (id, host) in hosts where !ids.contains(id) {
            host.close()
            hosts[id] = nil
        }
    }
}

@MainActor
final class TerminalHost {
    let sessionId: String
    let view: TerminalView
    private let link: AttachLink
    private let session: InMemoryTerminalSession

    init(sessionId: String, controller: TerminalController) {
        self.sessionId = sessionId
        let link = AttachLink(sessionId: sessionId)
        let session = InMemoryTerminalSession(
            write: { data in link.send(Wire.frame(.input, data)) },
            resize: { viewport in link.resize(cols: Int(viewport.columns), rows: Int(viewport.rows)) })
        self.link = link
        self.session = session

        view = TerminalView(frame: NSRect(x: 0, y: 0, width: 640, height: 360))
        view.controller = controller
        view.configuration = TerminalSurfaceOptions(backend: .inMemory(session))

        link.start(onOutput: { data in session.receive(data) })
    }

    func close() {
        link.close()
    }

    /// What libghostty is showing right now, row by row.
    func viewportText() -> String? {
        session.readViewportText()
    }
}

/// The attach connection behind one terminal view. Output is read on a
/// background thread and handed to libghostty, which queues it for the surface.
final class AttachLink: @unchecked Sendable {
    let sessionId: String
    private let lock = NSLock()
    private var connection: DaemonConnection?
    private var size: WindowSize?
    private var closed = false

    init(sessionId: String) {
        self.sessionId = sessionId
    }

    func start(onOutput: @escaping @Sendable (Data) -> Void) {
        Thread.detachNewThread { [self] in
            do {
                let connection = try DaemonConnection()
                lock.lock()
                let size = size
                self.connection = connection
                let closed = closed
                lock.unlock()
                if closed { return }
                try connection.send(Request(op: "attach", id: sessionId, cols: size?.cols, rows: size?.rows))
                let response = try connection.nextResponse()
                guard response.ok else {
                    onOutput(Data("\r\n[doubledecker] \(response.error ?? "can't attach")\r\n".utf8))
                    return
                }
                while let frame = try connection.nextFrame() {
                    switch frame.type {
                    case .output:
                        onOutput(frame.payload)
                    case .exited:
                        let code = Wire.decode(Response.self, from: frame)?.session?.exitCode ?? 0
                        onOutput(Data("\r\n\u{1B}[2m[process exited with \(code)]\u{1B}[0m\r\n".utf8))
                    default:
                        break
                    }
                }
            } catch {
                onOutput(Data("\r\n[doubledecker] lost the daemon: \(error)\r\n".utf8))
            }
        }
    }

    func send(_ data: Data) {
        lock.lock()
        let connection = connection
        lock.unlock()
        try? connection?.send(data)
    }

    func resize(cols: Int, rows: Int) {
        guard cols > 0, rows > 0 else { return }
        let size = WindowSize(cols: cols, rows: rows)
        lock.lock()
        self.size = size
        let connection = connection
        lock.unlock()
        try? connection?.send(Wire.json(size, type: .resize))
    }

    func close() {
        lock.lock()
        closed = true
        let connection = connection
        lock.unlock()
        connection?.shutdown()
    }
}
