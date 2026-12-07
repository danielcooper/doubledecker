import Darwin
import Foundation

/// Owns every terminal. All state lives on one serial queue; each client has
/// its own write queue so a slow reader can't stall the others.
final class Daemon: @unchecked Sendable {
    private let queue = DispatchQueue(label: "ddeck.daemon")
    private var sessions: [String: Session] = [:]
    private var watchers: [ObjectIdentifier: Client] = [:]
    private var clients: [ObjectIdentifier: Client] = [:]
    private var acceptSource: DispatchSourceRead?
    private let executable: String
    private lazy var decks = DeckService(queue: queue)
    private let questions = QuestionService()
    private lazy var skills = SkillService(queue: queue, directory: DDeckPaths.decksDirectory, executable: executable)
    private var activityTimer: DispatchSourceTimer?

    /// Output kept per session and replayed to clients when they attach.
    static let scrollbackLimit = 2 << 20

    init(executable: String) {
        self.executable = executable
    }

    func run() -> Never {
        signal(SIGPIPE, SIG_IGN)
        setsid()
        let path = DDeckPaths.socket
        try? FileManager.default.createDirectory(
            at: URL(fileURLWithPath: path).deletingLastPathComponent(), withIntermediateDirectories: true)

        if (try? DaemonConnection.request(Request(op: "ping"))) != nil {
            daemonLog("a daemon is already listening on \(path)")
            exit(0)
        }
        unlink(path)

        let fd: Int32
        do {
            fd = try UnixSocket.listen(path: path)
        } catch {
            daemonLog("can't listen on \(path): \(error)")
            exit(1)
        }
        daemonLog("listening on \(path) (pid \(getpid()))")

        Self.learnUserPath()

        // Load decks before taking requests; after this, everything runs on `queue`.
        queue.sync {
            decks.onChange = { [unowned self] in broadcastDecks() }
            decks.overlay = { [unowned self] deck in
                var live: [String: JSONValue] = [
                    "/questions": questions.overlay(for: deck) { [unowned self] session in decks.decks(holding: session) },
                ]
                live["/skill"] = skills.overlay(deck)
                return live
            }
            decks.skillStatus = { [unowned self] deck in skills.status(deck) }
            skills.onChange = { [unowned self] in broadcastDecks() }
            skills.deckExists = { [unowned self] deck in
                // A New Deck placeholder doesn't count: the first run should replace it.
                guard let document = decks.snapshot(deck)?.document else { return false }
                return document.dataModel.value(at: "/placeholder") != .bool(true)
            }
            skills.apply = { [unowned self] deck, messages in
                do {
                    try decks.apply(deck, messages)
                    return nil
                } catch let rejection as DeckService.Rejection {
                    return ([rejection.message] + rejection.problems.filter { $0.severity == .error }.map(\.description)).joined(separator: "\n")
                } catch {
                    return "\(error)"
                }
            }
            questions.onChange = { [unowned self] in
                broadcastQuestions()
                broadcastDecks()
            }
            decks.start()
            skills.start()
        }
        daemonLog("decks in \(decks.directory.path)")

        let source = DispatchSource.makeReadSource(fileDescriptor: fd, queue: queue)
        source.setEventHandler { [unowned self] in
            let clientFD = accept(fd, nil, nil)
            guard clientFD >= 0 else { return }
            var on: Int32 = 1
            setsockopt(clientFD, SOL_SOCKET, SO_NOSIGPIPE, &on, socklen_t(MemoryLayout<Int32>.size))
            _ = fcntl(clientFD, F_SETFD, FD_CLOEXEC)
            let client = Client(fd: clientFD, daemon: self, queue: queue)
            clients[ObjectIdentifier(client)] = client
            client.start()
        }
        source.resume()
        acceptSource = source

        // Sessions count as active while they've produced output recently.
        let timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(deadline: .now() + 2, repeating: 2)
        timer.setEventHandler { [unowned self] in updateActivity() }
        timer.resume()
        activityTimer = timer

        for sig in [SIGTERM, SIGINT] {
            signal(sig, SIG_IGN)
            let source = DispatchSource.makeSignalSource(signal: sig, queue: queue)
            source.setEventHandler { [unowned self] in shutdown() }
            source.resume()
            signalSources.append(source)
        }

        dispatchMain()
    }

    private var signalSources: [DispatchSourceSignal] = []

    // MARK: Requests (on `queue`)

    func handle(_ request: Request, from client: Client) {
        switch request.op {
        case "ping":
            client.reply(Response(ok: true))
            client.close()

        case "list":
            client.reply(Response(ok: true, sessions: sortedInfos()))
            client.close()

        case "watch":
            client.reply(Response(ok: true, sessions: sortedInfos(), decks: decks.snapshots, questions: questions.all))
            watchers[ObjectIdentifier(client)] = client

        case "new":
            do {
                let session = try createSession(request)
                client.reply(Response(ok: true, session: session.info))
            } catch {
                client.reply(.failure("\(error)"))
            }
            client.close()
            broadcastList()

        case "attach":
            guard let session = resolve(request.id, client: client) else { return }
            client.reply(Response(ok: true, session: session.info))
            daemonLog("client attached to \(session.info.id) (\(session.clients.count + 1) attached)")
            client.attached = session
            session.clients[ObjectIdentifier(client)] = client
            if !session.scrollback.isEmpty {
                client.send(Wire.frame(.output, session.scrollback))
            }
            if let cols = request.cols, let rows = request.rows {
                session.resize(WindowSize(cols: cols, rows: rows))
            }
            if !session.info.isRunning {
                client.send(Wire.json(Response(ok: true, session: session.info), type: .exited))
            }

        case "kill":
            guard let session = resolve(request.id, client: client) else { return }
            session.terminate()
            sessions[session.info.id] = nil
            decks.forget(session.info.id)
            client.reply(Response(ok: true, session: session.info))
            client.close()
            broadcastList()

        case "rename":
            guard let session = resolve(request.id, client: client) else { return }
            session.info.title = request.title
            client.reply(Response(ok: true, session: session.info))
            client.close()
            broadcastList()

        case "tail":
            guard let session = resolve(request.id, client: client) else { return }
            let lines = TerminalText.lastLines(of: session.scrollback, count: max(1, min(request.lines ?? 20, 500)))
            client.reply(Response(ok: true, session: session.info, text: lines.joined(separator: "\n")))
            client.close()

        case "send":
            guard let session = resolve(request.id, client: client) else { return }
            session.write(Data((request.text ?? "").utf8))
            client.reply(Response(ok: true, session: session.info))
            client.close()

        case "decks":
            client.reply(Response(ok: true, decks: decks.snapshots))
            client.close()

        case "deck.get":
            if let id = request.deck, let snapshot = decks.snapshot(id) {
                client.reply(Response(ok: true, deck: snapshot))
            } else {
                client.reply(.failure("no deck \(request.deck ?? "")"))
            }
            client.close()

        case "deck.apply":
            guard let id = request.deck, let messages = request.messages else {
                client.reply(.failure("deck.apply needs deck and messages"))
                client.close()
                return
            }
            do {
                let (snapshot, warnings) = try decks.apply(id, messages)
                client.reply(Response(ok: true, deck: snapshot, problems: warnings))
            } catch {
                client.reply(.failure(error.message, problems: error.problems))
            }
            client.close()

        case "deck.check":
            let problems = decks.check(request.deck, request.messages ?? [])
            client.reply(Response(ok: !problems.hasErrors, problems: problems))
            client.close()

        case "deck.delete":
            let deleted = request.deck.map { decks.delete($0) } ?? false
            if deleted, let deck = request.deck { skills.remove(deck) }
            client.reply(deleted ? Response(ok: true) : .failure("no deck \(request.deck ?? "")"))
            client.close()

        case "deck.add", "deck.remove", "deck.place":
            guard let session = resolve(request.id, client: client) else { return }
            let id = session.info.id
            let done: Bool = switch request.op {
            case "deck.add": request.deck.map { decks.add(id, to: $0, select: request.select ?? false, entry: request.entry) } ?? false
            case "deck.remove": request.deck.map { decks.remove(id, from: $0) } ?? false
            default: decks.place(id, on: request.deck?.isEmpty == true ? nil : request.deck)
            }
            client.reply(done ? Response(ok: true, session: session.info) : .failure("no deck \(request.deck ?? "")"))
            client.close()

        case "ask":
            guard var question = request.question, !question.prompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                client.reply(.failure("a question needs a prompt"))
                client.close()
                return
            }
            if let session = question.session, sessions[session] == nil {
                question.session = nil
            }
            if question.deliver == "terminal", question.session == nil {
                client.reply(.failure("deliver: terminal needs the asking session"))
                client.close()
                return
            }
            if let deck = question.deck, decks.snapshot(deck) == nil {
                client.reply(.failure("no deck \(deck)"))
                client.close()
                return
            }
            let asked = questions.ask(question)
            client.reply(Response(ok: true, question: asked))
            if request.wait == true {
                questions.wait(asked.id, client: client)
            } else {
                client.close()
            }

        case "answer":
            guard let id = request.id, let answer = request.answer else {
                client.reply(.failure("answer needs id and answer"))
                client.close()
                return
            }
            if let question = questions.answer(id, answer) {
                if question.deliver == "terminal", let session = question.session.flatMap({ sessions[$0] }) {
                    session.write(Data((answer + "\r").utf8))
                }
                client.reply(Response(ok: true, question: question))
            } else {
                client.reply(.failure("no pending question \(id)"))
            }
            client.close()

        case "dismiss":
            if let id = request.id, let question = questions.dismiss(id) {
                client.reply(Response(ok: true, question: question))
            } else {
                client.reply(.failure("no pending question \(request.id ?? "")"))
            }
            client.close()

        case "questions":
            client.reply(Response(ok: true, questions: questions.all))
            client.close()

        case "question.get":
            if let id = request.id, let question = questions.get(id) {
                client.reply(Response(ok: true, question: question))
            } else {
                client.reply(.failure("no question \(request.id ?? "")"))
            }
            client.close()

        case "skill.get":
            client.reply(Response(ok: true, skill: request.deck.flatMap { skills.status($0) }))
            client.close()

        case "skill.set":
            guard let deck = request.deck, DeckService.isValidId(deck) else {
                client.reply(.failure("skill.set needs a deck id"))
                client.close()
                return
            }
            if let every = request.skill?.every, every < 60 {
                client.reply(.failure("skills run at most once a minute"))
                client.close()
                return
            }
            skills.set(deck, request.skill)
            client.reply(Response(ok: true, skill: skills.status(deck)))
            client.close()

        case "skill.run":
            if let deck = request.deck, skills.run(deck, trigger: "manual") {
                client.reply(Response(ok: true, skill: skills.status(deck)))
            } else {
                client.reply(.failure("\(request.deck ?? "that deck") has no skill"))
            }
            client.close()

        case "skill.stop":
            request.deck.map { skills.stop($0) }
            client.reply(Response(ok: true))
            client.close()

        case "skill.log":
            client.reply(Response(ok: true, text: request.deck.map { skills.log($0, lines: request.lines ?? 400) }))
            client.close()

        case "stop":
            client.reply(Response(ok: true))
            client.close()
            shutdown()

        default:
            client.reply(.failure("unknown op \(request.op)"))
            client.close()
        }
    }

    func handle(_ frame: Frame, from client: Client) {
        guard let session = client.attached else { return }
        switch frame.type {
        case .input:
            session.write(frame.payload)
        case .resize:
            if let size = Wire.decode(WindowSize.self, from: frame) {
                session.resize(size)
            }
        default:
            break
        }
    }

    func disconnected(_ client: Client) {
        let id = ObjectIdentifier(client)
        clients[id] = nil
        watchers[id] = nil
        questions.clientGone(client)
        if let session = client.attached {
            session.clients[id] = nil
            daemonLog("client detached from \(session.info.id) (\(session.clients.count) attached)")
        }
        client.attached = nil
    }

    /// Finds a session by id or unique id prefix, replying with an error if not.
    private func resolve(_ id: String?, client: Client) -> Session? {
        guard let id, !id.isEmpty else {
            client.reply(.failure("no session id given"))
            client.close()
            return nil
        }
        if let exact = sessions[id] { return exact }
        let matches = sessions.values.filter { $0.info.id.hasPrefix(id) }
        if matches.count == 1 { return matches[0] }
        client.reply(.failure(matches.isEmpty ? "no session \(id)" : "\(id) matches more than one session"))
        client.close()
        return nil
    }

    // MARK: Sessions

    private func sortedInfos() -> [SessionInfo] {
        sessions.values.map(\.info).sorted { $0.createdAt < $1.createdAt }
    }

    func broadcastQuestions() {
        let frame = Wire.json(Response(ok: true, questions: questions.all))
        for watcher in watchers.values {
            watcher.send(frame)
        }
    }

    func broadcastDecks() {
        let frame = Wire.json(Response(ok: true, decks: decks.snapshots))
        for watcher in watchers.values {
            watcher.send(frame)
        }
    }

    private func updateActivity() {
        let now = Date()
        var changed = false
        for session in sessions.values {
            let active = session.info.isRunning && session.info.lastOutputAt.map { now.timeIntervalSince($0) < 3 } == true
            if session.info.active != active {
                session.info.active = active
                changed = true
            }
        }
        if changed { broadcastList() }
    }

    func broadcastList() {
        let frame = Wire.json(Response(ok: true, sessions: sortedInfos()))
        for watcher in watchers.values {
            watcher.send(frame)
        }
    }

    private func newID() -> String {
        while true {
            let id = String(format: "%04x", UInt16.random(in: 0 ... .max))
            if sessions[id] == nil { return id }
        }
    }

    private func createSession(_ request: Request) throws -> Session {
        let id = newID()
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        var cwd = request.cwd.map { ($0 as NSString).expandingTildeInPath } ?? home
        var isDirectory: ObjCBool = false
        if !FileManager.default.fileExists(atPath: cwd, isDirectory: &isDirectory) || !isDirectory.boolValue {
            cwd = home
        }

        let shell = Self.loginShell()
        var command = request.command ?? []
        // Commands run in an interactive login shell, so they see the same
        // PATH, aliases and functions as a command typed in the user's own
        // terminal (installers often add to PATH only in .zshrc).
        var arguments = ["ddeck", "_exec"]
        if let line = request.commandLine, !line.trimmingCharacters(in: .whitespaces).isEmpty {
            arguments += [shell, "-l", "-i", "-c", line]
            command = [line]
        } else if command.isEmpty {
            arguments += ["--login", shell]
        } else {
            arguments += [shell, "-l", "-i", "-c", command.map(Self.shellQuote).joined(separator: " ")]
        }

        var environment = ProcessInfo.processInfo.environment
        if let path = UserPath.value { environment["PATH"] = path }
        environment["TERM"] = "xterm-256color"
        environment["COLORTERM"] = "truecolor"
        environment["TERM_PROGRAM"] = "Doubledecker"
        environment["DDECK_SESSION"] = id
        environment["PWD"] = cwd

        let size = WindowSize(cols: request.cols ?? 100, rows: request.rows ?? 30)
        let pty = try PTY.open(size: size)
        defer { close(pty.replica) }
        let pid = try Spawn.run(
            path: executable,
            arguments: arguments,
            environment: environment,
            stdio: (pty.replica, pty.replica, pty.replica),
            workingDirectory: cwd)

        let info = SessionInfo(
            id: id,
            title: request.title,
            terminalTitle: nil,
            cwd: cwd,
            command: command.isEmpty ? [shell] : command,
            pid: pid,
            createdAt: Date())
        let session = Session(info: info, primary: pty.primary, daemon: self, queue: queue)
        sessions[id] = session
        session.start()
        daemonLog("session \(id) started: pid \(pid) in \(cwd)")
        return session
    }

    func sessionExited(_ session: Session) {
        daemonLog("session \(session.info.id) exited with \(session.info.exitCode ?? -1)")
        let frame = Wire.json(Response(ok: true, session: session.info), type: .exited)
        for client in session.clients.values {
            client.send(frame)
        }
        broadcastList()
    }

    private func shutdown() {
        daemonLog("stopping")
        for session in sessions.values {
            session.terminate()
        }
        unlink(DDeckPaths.socket)
        exit(0)
    }

    /// Starts finding the user's interactive PATH, for skill runs and sessions.
    static func learnUserPath() {
        Thread.detachNewThread { UserPath.learn(shell: loginShell()) }
    }

    static func loginShell() -> String {
        if let shell = ProcessInfo.processInfo.environment["SHELL"], !shell.isEmpty {
            return shell
        }
        if let entry = getpwuid(getuid()), let shell = entry.pointee.pw_shell {
            return String(cString: shell)
        }
        return "/bin/zsh"
    }

    static func shellQuote(_ argument: String) -> String {
        if !argument.isEmpty, argument.allSatisfy({ $0.isLetter || $0.isNumber || "-_./=:@%+,".contains($0) }) {
            return argument
        }
        return "'" + argument.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }
}

func daemonLog(_ message: String) {
    let stamp = ISO8601DateFormatter().string(from: Date())
    FileHandle.standardError.write(Data("\(stamp) \(message)\n".utf8))
}

// MARK: - PTY

enum PTY {
    static func open(size: WindowSize) throws -> (primary: Int32, replica: Int32) {
        let primary = posix_openpt(O_RDWR | O_NOCTTY)
        guard primary >= 0 else { throw SocketError.system("posix_openpt", errno) }
        guard grantpt(primary) == 0, unlockpt(primary) == 0, let name = ptsname(primary) else {
            let code = errno
            close(primary)
            throw SocketError.system("grantpt", code)
        }
        let replica = Darwin.open(name, O_RDWR | O_NOCTTY)
        guard replica >= 0 else {
            let code = errno
            close(primary)
            throw SocketError.system("open pty", code)
        }
        _ = fcntl(primary, F_SETFD, FD_CLOEXEC)
        var winsize = winsize(ws_row: UInt16(size.rows), ws_col: UInt16(size.cols), ws_xpixel: 0, ws_ypixel: 0)
        _ = ioctl(primary, TTY.setWindowSize, &winsize)
        return (primary, replica)
    }
}

// MARK: - Session

/// Confined to the daemon queue.
final class Session: @unchecked Sendable {
    var info: SessionInfo
    let primary: Int32
    unowned let daemon: Daemon
    let queue: DispatchQueue
    var scrollback = Data()
    var clients: [ObjectIdentifier: Client] = [:]
    private var readSource: DispatchSourceRead?
    private var exitSource: DispatchSourceProcess?
    private var titleScanner = TitleScanner()
    private var closed = false

    init(info: SessionInfo, primary: Int32, daemon: Daemon, queue: DispatchQueue) {
        self.info = info
        self.primary = primary
        self.daemon = daemon
        self.queue = queue
    }

    func start() {
        let read = DispatchSource.makeReadSource(fileDescriptor: primary, queue: queue)
        read.setEventHandler { [weak self] in self?.readOutput() }
        read.resume()
        readSource = read

        let exit = DispatchSource.makeProcessSource(identifier: info.pid, eventMask: .exit, queue: queue)
        exit.setEventHandler { [weak self] in self?.processExited() }
        exit.resume()
        exitSource = exit
    }

    private func readOutput() {
        var buffer = [UInt8](repeating: 0, count: 65536)
        let count = Darwin.read(primary, &buffer, buffer.count)
        guard count > 0 else {
            // EOF or EIO: the last process holding the terminal has gone.
            readSource?.cancel()
            readSource = nil
            return
        }
        let data = Data(buffer[0 ..< count])
        scrollback.append(data)
        if scrollback.count > Daemon.scrollbackLimit {
            scrollback = scrollback.suffix(Daemon.scrollbackLimit * 3 / 4)
        }
        info.lastOutputAt = Date()

        let frame = Wire.frame(.output, data)
        for client in clients.values {
            client.send(frame)
        }

        if let title = titleScanner.scan(data), title != info.terminalTitle {
            info.terminalTitle = title
            daemon.broadcastList()
        }
    }

    private func processExited() {
        var status: Int32 = 0
        waitpid(info.pid, &status, WNOHANG)
        let signal = status & 0x7F
        info.exitCode = signal == 0 ? (status >> 8) & 0xFF : 128 + signal
        exitSource?.cancel()
        exitSource = nil
        // Pick up output still in flight before reporting the exit.
        queue.asyncAfter(deadline: .now() + 0.2) { [weak self] in
            guard let self else { return }
            daemon.sessionExited(self)
        }
    }

    func write(_ data: Data) {
        guard !closed else { return }
        data.withUnsafeBytes { raw in
            guard var pointer = raw.baseAddress else { return }
            var remaining = raw.count
            while remaining > 0 {
                let written = Darwin.write(primary, pointer, remaining)
                if written < 0 {
                    if errno == EINTR || errno == EAGAIN { continue }
                    return
                }
                remaining -= written
                pointer += written
            }
        }
    }

    func resize(_ size: WindowSize) {
        guard !closed, size.cols > 0, size.rows > 0 else { return }
        var winsize = winsize(ws_row: UInt16(size.rows), ws_col: UInt16(size.cols), ws_xpixel: 0, ws_ypixel: 0)
        _ = ioctl(primary, TTY.setWindowSize, &winsize)
    }

    /// Hangs up the terminal and ends the session.
    func terminate() {
        if info.isRunning {
            kill(-info.pid, SIGHUP)
            kill(info.pid, SIGHUP)
        }
        for client in clients.values {
            client.close()
        }
        clients.removeAll()
        readSource?.cancel()
        exitSource?.cancel()
        if !closed {
            closed = true
            close(primary)
        }
    }
}

/// Picks window titles (OSC 0 and OSC 2) out of terminal output.
/// Titles split across two reads are missed, which is fine for a label.
struct TitleScanner {
    func scan(_ data: Data) -> String? {
        guard data.contains(0x1B) else { return nil }
        let bytes = [UInt8](data)
        var latest: String?
        var index = 0
        while index + 3 < bytes.count {
            if bytes[index] == 0x1B, bytes[index + 1] == 0x5D, // ESC ]
               bytes[index + 2] == 0x30 || bytes[index + 2] == 0x32, // 0 or 2
               bytes[index + 3] == 0x3B { // ;
                var end = index + 4
                while end < bytes.count, bytes[end] != 0x07, bytes[end] != 0x1B {
                    end += 1
                }
                if end < bytes.count {
                    latest = String(decoding: bytes[(index + 4) ..< end], as: UTF8.self)
                    index = end
                    continue
                }
            }
            index += 1
        }
        return latest
    }
}

// MARK: - Client

/// Confined to the daemon queue, except `send`, which uses its own write queue.
final class Client: @unchecked Sendable {
    let fd: Int32
    unowned let daemon: Daemon
    private let queue: DispatchQueue
    private let writeQueue: DispatchQueue
    private var source: DispatchSourceRead?
    private var decoder = FrameDecoder()
    private var gotRequest = false
    private var closed = false
    var attached: Session?

    init(fd: Int32, daemon: Daemon, queue: DispatchQueue) {
        self.fd = fd
        self.daemon = daemon
        self.queue = queue
        writeQueue = DispatchQueue(label: "ddeck.client.\(fd)")
    }

    func start() {
        let source = DispatchSource.makeReadSource(fileDescriptor: fd, queue: queue)
        source.setEventHandler { [unowned self] in readInput() }
        source.setCancelHandler { [fd, writeQueue] in
            // Close only after queued writes (like a final reply) have gone out.
            writeQueue.async { Darwin.close(fd) }
        }
        source.resume()
        self.source = source
    }

    private func readInput() {
        var buffer = [UInt8](repeating: 0, count: 65536)
        let count = Darwin.read(fd, &buffer, buffer.count)
        guard count > 0 else {
            close()
            return
        }
        let frames: [Frame]
        do {
            frames = try decoder.feed(Data(buffer[0 ..< count]))
        } catch {
            close()
            return
        }
        for frame in frames {
            if !gotRequest {
                gotRequest = true
                guard frame.type == .json, let request = Wire.decode(Request.self, from: frame) else {
                    reply(.failure("expected a request"))
                    close()
                    return
                }
                daemon.handle(request, from: self)
            } else {
                daemon.handle(frame, from: self)
            }
            if closed { return }
        }
    }

    func send(_ data: Data) {
        writeQueue.async { [fd] in
            try? UnixSocket.writeAll(fd, data)
        }
    }

    func reply(_ response: Response) {
        send(Wire.json(response))
    }

    func close() {
        guard !closed else { return }
        closed = true
        source?.cancel()
        source = nil
        daemon.disconnected(self)
    }
}
