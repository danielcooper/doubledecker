import Darwin
import Foundation

/// Runs decks' skills on their schedules, in the daemon, so decks keep
/// refreshing while the app is closed. Skills are `<deck>.skill.md` files in
/// the decks folder; edits by hand are picked up within a second.
/// Confined to the daemon queue.
final class SkillService {
    private struct Entry {
        var config: SkillConfig
        var fileData: Data?
        var pid: pid_t?
        var lastRun: SkillRun?
        var nextRunAt: Date?
        var exitSource: DispatchSourceProcess?
        var timeoutTimer: DispatchSourceTimer?
        var timedOut = false
        /// The prompt was edited since the last run started.
        var promptChanged = false
    }

    private var entries: [String: Entry] = [:]
    private let directory: URL
    private let queue: DispatchQueue
    private let executable: String
    private var timer: DispatchSourceTimer?

    var onChange: (() -> Void)?
    /// Applies a command runner's output to its deck; returns an error, if any.
    var apply: ((String, [JSONValue]) -> String?)?
    var deckExists: ((String) -> Bool)?

    static var logDirectory: URL {
        DDeckPaths.supportDirectory.appendingPathComponent("skills", isDirectory: true)
    }

    init(queue: DispatchQueue, directory: URL, executable: String) {
        self.queue = queue
        self.directory = directory
        self.executable = executable
    }

    func start() {
        try? FileManager.default.createDirectory(at: Self.logDirectory, withIntermediateDirectories: true)
        sync()
        let timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(deadline: .now() + 1, repeating: 1)
        timer.setEventHandler { [weak self] in
            self?.sync()
            self?.runDueSkills()
        }
        timer.resume()
        self.timer = timer
    }

    private func url(_ deck: String) -> URL {
        directory.appendingPathComponent("\(deck).skill.md")
    }

    private func logURL(_ deck: String) -> URL {
        Self.logDirectory.appendingPathComponent("\(deck).log")
    }

    // MARK: Status

    func status(_ deck: String) -> SkillStatus? {
        guard let entry = entries[deck] else { return nil }
        return SkillStatus(config: entry.config, running: entry.pid != nil, lastRun: entry.lastRun,
                           nextRunAt: entry.nextRunAt, logPath: logURL(deck).path)
    }

    /// The `/skill` live data for a deck.
    func overlay(_ deck: String) -> JSONValue? {
        guard let status = status(deck) else { return nil }
        let iso = ISO8601DateFormatter()
        var value: [String: JSONValue] = [
            "running": .bool(status.running),
            "every": status.config.every.map { .string(SkillConfig.formatDuration($0)) } ?? .null,
        ]
        if let run = status.lastRun {
            value["lastRunAt"] = .string(iso.string(from: run.endedAt ?? run.startedAt))
            value["ok"] = run.ok.map(JSONValue.bool) ?? .null
            value["summary"] = .string(run.summary ?? "")
        }
        if let next = status.nextRunAt { value["nextRunAt"] = .string(iso.string(from: next)) }
        return .object(value)
    }

    func log(_ deck: String, lines: Int) -> String {
        guard let data = try? Data(contentsOf: logURL(deck)) else { return "" }
        return TerminalText.lastLines(of: data, count: lines).joined(separator: "\n")
    }

    // MARK: Files

    private func sync() {
        let files = ((try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)) ?? [])
            .filter { $0.lastPathComponent.hasSuffix(".skill.md") }
        var seen = Set<String>()
        var changed = false
        for file in files {
            let deck = String(file.lastPathComponent.dropLast(".skill.md".count))
            seen.insert(deck)
            guard let data = try? Data(contentsOf: file), entries[deck]?.fileData != data else { continue }
            let config = SkillConfig.parse(String(decoding: data, as: UTF8.self))
            var entry = entries[deck] ?? Entry(config: config)
            let scheduleChanged = entry.config.every != config.every || entry.fileData == nil
            if entry.fileData != nil, entry.config.prompt != config.prompt { entry.promptChanged = true }
            entry.config = config
            entry.fileData = data
            if scheduleChanged {
                entry.nextRunAt = firstRun(config)
            }
            entries[deck] = entry
            changed = true
        }
        for deck in entries.keys where !seen.contains(deck) && entries[deck]?.pid == nil {
            entries[deck] = nil
            changed = true
        }
        if changed { onChange?() }
    }

    /// Soon after a skill appears (or the daemon starts), staggered so a
    /// handful of decks don't all run at once.
    private func firstRun(_ config: SkillConfig) -> Date? {
        guard let every = config.every else { return nil }
        return Date().addingTimeInterval(Double(min(every, 60)) + Double.random(in: 0 ... 15))
    }

    /// Saves a skill, or removes it when `config` is nil or empty.
    func set(_ deck: String, _ config: SkillConfig?) {
        if let config, !config.isEmpty {
            let data = Data(config.markdown().utf8)
            try? data.write(to: url(deck), options: .atomic)
            var entry = entries[deck] ?? Entry(config: config)
            if entries[deck] != nil, entry.config.prompt != config.prompt { entry.promptChanged = true }
            entry.config = config
            entry.fileData = data
            entry.nextRunAt = config.every.map { Date().addingTimeInterval(Double($0)) }
            entries[deck] = entry
        } else {
            try? FileManager.default.removeItem(at: url(deck))
            if entries[deck]?.pid == nil { entries[deck] = nil }
        }
        onChange?()
    }

    /// The deck was deleted: stop any run and send its skill to the Trash too.
    func remove(_ deck: String) {
        stop(deck)
        DeckService.trash(url(deck))
        if entries[deck]?.pid == nil { entries[deck] = nil }
        try? FileManager.default.removeItem(at: logURL(deck))
        onChange?()
    }

    // MARK: Running

    private func runDueSkills() {
        let now = Date()
        for (deck, entry) in entries where entry.pid == nil {
            if let next = entry.nextRunAt, next <= now {
                run(deck, trigger: "schedule")
            }
        }
    }

    /// Starts a run unless one is going. Returns false if there's no skill.
    @discardableResult
    func run(_ deck: String, trigger: String) -> Bool {
        guard var entry = entries[deck], !entry.config.isEmpty else { return false }
        if entry.pid != nil { return true }
        let config = entry.config

        let log = Darwin.open(logURL(deck).path, O_WRONLY | O_CREAT | O_TRUNC, 0o644)
        let devNull = Darwin.open("/dev/null", O_RDWR)
        let outputURL = Self.logDirectory.appendingPathComponent("\(deck).out")
        let output = config.runner == "command"
            ? Darwin.open(outputURL.path, O_WRONLY | O_CREAT | O_TRUNC, 0o644) : log
        defer {
            Darwin.close(devNull)
            if output != log { Darwin.close(output) }
            Darwin.close(log)
        }
        let started = Date()
        let header = "[\(ISO8601DateFormatter().string(from: started))] \(trigger) run of \(deck): \(config.runner)\(config.runner == "claude" ? " (\(config.model ?? "default model"))" : "")\n"
        _ = header.withCString { Darwin.write(log, $0, strlen($0)) }

        let shell = Daemon.loginShell()
        // A changed prompt usually means a different deck is wanted, so ask
        // the run to rebuild rather than keep the old layout.
        let changed = entry.promptChanged
        entry.promptChanged = false
        let line = config.runner == "command" ? (config.command ?? "") : claudeCommandLine(deck, config, instructionsChanged: changed)
        var environment = ProcessInfo.processInfo.environment
        // Runs have no terminal, so they'd get a login shell's PATH, which
        // often lacks what .zshrc adds. Use the user's interactive PATH.
        if let path = UserPath.value { environment["PATH"] = path }
        if config.runner != "command", let claude = ClaudeCode.path() {
            let folder = (claude as NSString).deletingLastPathComponent
            environment["PATH"] = folder + ":" + (environment["PATH"] ?? "/usr/bin:/bin")
        }
        environment["DDECK_DECK"] = deck
        environment["DDECK_SKILL_RUN"] = "1"
        environment.removeValue(forKey: "DDECK_SESSION")
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        let cwd = config.cwd.map { ($0 as NSString).expandingTildeInPath } ?? home

        let pid: pid_t
        do {
            pid = try Spawn.run(path: shell, arguments: [shell, "-l", "-c", line], environment: environment,
                                stdio: (devNull, output, log), workingDirectory: cwd, newProcessGroup: true)
        } catch {
            entry.lastRun = SkillRun(startedAt: started, endedAt: Date(), ok: false, summary: "Couldn't start: \(error)", trigger: trigger)
            entry.nextRunAt = config.every.map { Date().addingTimeInterval(Double($0)) }
            entries[deck] = entry
            onChange?()
            return true
        }
        daemonLog("skill \(deck): \(trigger) run started (pid \(pid))")
        entry.pid = pid
        entry.lastRun = SkillRun(startedAt: started, trigger: trigger)
        entry.nextRunAt = nil

        let exit = DispatchSource.makeProcessSource(identifier: pid, eventMask: .exit, queue: queue)
        exit.setEventHandler { [weak self] in self?.finished(deck, pid: pid) }
        exit.resume()
        entry.exitSource = exit

        let timeout = DispatchSource.makeTimerSource(queue: queue)
        timeout.schedule(deadline: .now() + .seconds(config.timeout ?? SkillConfig.defaultTimeout))
        timeout.setEventHandler { [weak self] in
            self?.entries[deck]?.timedOut = true
            self?.appendLog(deck, "\n[stopped: took longer than \(SkillConfig.formatDuration(config.timeout ?? SkillConfig.defaultTimeout))]\n")
            kill(-pid, SIGTERM)
            self?.queue.asyncAfter(deadline: .now() + 5) { kill(-pid, SIGKILL) }
        }
        timeout.resume()
        entry.timeoutTimer = timeout

        entries[deck] = entry
        onChange?()
        return true
    }

    func stop(_ deck: String) {
        if let pid = entries[deck]?.pid {
            kill(-pid, SIGTERM)
        }
    }

    private func finished(_ deck: String, pid: pid_t) {
        var status: Int32 = 0
        waitpid(pid, &status, 0)
        let signal = status & 0x7F
        let code = signal == 0 ? (status >> 8) & 0xFF : 128 + signal
        guard var entry = entries[deck] else { return }
        entry.exitSource?.cancel()
        entry.timeoutTimer?.cancel()
        entry.exitSource = nil
        entry.timeoutTimer = nil
        entry.pid = nil

        var ok = code == 0
        var summary: String?
        if entry.timedOut {
            entry.timedOut = false
            ok = false
            summary = "Stopped: took longer than \(SkillConfig.formatDuration(entry.config.timeout ?? SkillConfig.defaultTimeout))."
        }
        if entry.config.runner == "command", ok {
            // The command printed A2UI messages: validate and apply them.
            let outputURL = Self.logDirectory.appendingPathComponent("\(deck).out")
            let data = (try? Data(contentsOf: outputURL)) ?? Data()
            if data.allSatisfy({ $0 == 0x20 || $0 == 0x0A || $0 == 0x09 || $0 == 0x0D }) {
                summary = "The command printed nothing; the deck is unchanged."
            } else if let messages = try? DeckDocument.parseMessages(data) {
                if let error = apply?(deck, messages) {
                    ok = false
                    summary = "Rejected: \(error)"
                    appendLog(deck, "\n\(error)\n")
                } else {
                    summary = "Applied \(messages.count) message\(messages.count == 1 ? "" : "s")."
                }
            } else {
                ok = false
                summary = "The command's output isn't A2UI messages (a JSON array)."
            }
        }
        if summary == nil {
            let lines = log(deck, lines: 30).split(separator: "\n").map(String.init).filter { !$0.hasPrefix("[") }
            summary = lines.last.map { String($0.prefix(240)) }
            if !ok, summary == nil { summary = "Exited with \(code)." }
        }
        if !ok { appendLog(deck, "\n[exit \(code)]\n") }

        entry.lastRun?.endedAt = Date()
        entry.lastRun?.ok = ok
        entry.lastRun?.summary = summary
        entry.nextRunAt = entry.config.every.map { Date().addingTimeInterval(Double($0)) }
        entries[deck] = entry
        daemonLog("skill \(deck): run finished (\(ok ? "ok" : "failed, exit \(code)"))")
        onChange?()
    }

    private func appendLog(_ deck: String, _ text: String) {
        guard let handle = try? FileHandle(forWritingTo: logURL(deck)) else { return }
        handle.seekToEndOfFile()
        handle.write(Data(text.utf8))
        try? handle.close()
    }

    // MARK: Claude Code

    static func systemPrompt(deck: String, exists: Bool, instructionsChanged: Bool = false) -> String {
        let state = !exists ? "The deck doesn't exist yet."
            : instructionsChanged ? "The instructions may have changed since the deck was built: call get_deck \"\(deck)\", read_guide, and rebuild the layout with createSurface if it doesn't match them."
            : "The deck exists: call get_deck \"\(deck)\" first and keep its layout if it still fits."
        return """
        You are the skill behind the Doubledecker deck "\(deck)", running on a schedule with nobody watching. \
        Each run, do what the instructions ask, then update the deck with the ddeck MCP tools.
        \(state) \
        If you need to build or change the layout, call read_guide, then apply_a2ui with a createSurface \
        (surfaceId "\(deck)"). If the layout is fine, only send updateDataModel messages with fresh values. \
        Put a short "updated" time or summary on the deck if it helps. \
        If apply_a2ui reports problems, fix them and apply again. \
        Don't ask the user questions unless the instructions say to. \
        Finish with one short line saying what changed.
        """
    }

    private func claudeCommandLine(_ deck: String, _ config: SkillConfig, instructionsChanged: Bool) -> String {
        let server: JSONValue = .object(["mcpServers": .object([
            "ddeck": .object(["command": .string(executable), "args": .array(["mcp"])]),
        ])])
        var arguments = [ClaudeCode.path() ?? "claude", "-p"]
        if let model = config.model, !model.isEmpty {
            arguments += ["--model", model]
        }
        arguments += ["--mcp-config", server.compactJSON()]
        switch config.permissions {
        case "all": arguments += ["--permission-mode", "bypassPermissions"]
        case "auto": arguments += ["--permission-mode", "auto"]
        default: break
        }
        arguments += ["--allowedTools", "mcp__ddeck"] + config.tools
        arguments += ["--append-system-prompt", Self.systemPrompt(deck: deck, exists: deckExists?(deck) ?? false, instructionsChanged: instructionsChanged)]
        arguments += ["--", config.prompt]
        return arguments.map(Daemon.shellQuote).joined(separator: " ")
    }
}
