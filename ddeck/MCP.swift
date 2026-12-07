import Foundation

/// `ddeck mcp`: an MCP server on stdin/stdout (newline-delimited JSON-RPC).
/// It's a thin client of the daemon, so every deck write is validated and
/// applied there, one at a time, whichever agent sends it.
enum MCPServer {
    static let protocolVersions = ["2026-07-28", "2025-11-25", "2025-06-18", "2025-03-26", "2024-11-05"]

    static let instructions = """
    Doubledecker shows decks: native macOS screens built from A2UI that can hold live terminals. \
    Read the guide (read_guide, or the ddeck://guide resource) before writing a deck. \
    Write with apply_a2ui; it validates and rejects bad messages with a list of problems to fix. \
    For refreshes, change data with updateDataModel instead of rebuilding the layout.
    """

    /// The connected client's name, shown as who asked a question.
    nonisolated(unsafe) static var clientName = "an agent"

    static func run() -> Never {
        signal(SIGPIPE, SIG_IGN)
        while let line = readLine(strippingNewline: true) {
            guard !line.trimmingCharacters(in: .whitespaces).isEmpty else { continue }
            guard let message = try? JSONDecoder().decode(JSONValue.self, from: Data(line.utf8)) else {
                send(.object(["jsonrpc": "2.0", "id": .null, "error": .object(["code": .number(-32700), "message": "parse error"])]))
                continue
            }
            for request in message.array ?? [message] {
                if let reply = handle(request) { send(reply) }
            }
        }
        exit(0)
    }

    private static func send(_ value: JSONValue) {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.withoutEscapingSlashes]
        guard var data = try? encoder.encode(value) else { return }
        data.append(0x0A)
        FileHandle.standardOutput.write(data)
    }

    /// Answers one JSON-RPC message; notifications get no reply.
    static func handle(_ request: JSONValue) -> JSONValue? {
        guard let method = request["method"]?.string else { return nil }
        guard let id = request["id"] else { return nil } // a notification
        func result(_ value: JSONValue) -> JSONValue {
            .object(["jsonrpc": "2.0", "id": id, "result": value])
        }
        func error(_ code: Int, _ message: String) -> JSONValue {
            .object(["jsonrpc": "2.0", "id": id, "error": .object(["code": .number(Double(code)), "message": .string(message)])])
        }

        switch method {
        case "initialize":
            if let name = request["params"]?["clientInfo"]?["name"]?.string { clientName = name }
            let asked = request["params"]?["protocolVersion"]?.string ?? ""
            return result(.object([
                "protocolVersion": .string(protocolVersions.contains(asked) ? asked : protocolVersions[0]),
                "capabilities": .object(["tools": .object([:]), "resources": .object([:])]),
                "serverInfo": .object(["name": "ddeck", "title": "Doubledecker", "version": "0.0.1"]),
                "instructions": .string(instructions),
            ]))
        case "ping":
            return result(.object([:]))
        case "tools/list":
            return result(.object(["tools": .array(tools.map(\.definition))]))
        case "tools/call":
            let name = request["params"]?["name"]?.string ?? ""
            let arguments = request["params"]?["arguments"] ?? .object([:])
            guard let tool = tools.first(where: { $0.name == name }) else {
                return error(-32602, "unknown tool \(name)")
            }
            let outcome = tool.run(arguments)
            return result(.object([
                "content": .array([.object(["type": "text", "text": .string(outcome.text)])]),
                "isError": .bool(!outcome.ok),
            ]))
        case "resources/list":
            return result(.object(["resources": .array([.object([
                "uri": "ddeck://guide", "name": "guide", "title": "Writing Doubledecker decks",
                "mimeType": "text/markdown",
            ])])]))
        case "resources/read":
            guard request["params"]?["uri"]?.string == "ddeck://guide" else {
                return error(-32002, "no such resource")
            }
            return result(.object(["contents": .array([.object([
                "uri": "ddeck://guide", "mimeType": "text/markdown", "text": .string(Guide.text),
            ])])]))
        default:
            return error(-32601, "method not found: \(method)")
        }
    }

    // MARK: Tools

    struct Outcome: Error {
        var ok: Bool
        var text: String
    }

    struct Tool: Sendable {
        let name: String
        let description: String
        let properties: [String: JSONValue]
        let required: [String]
        let run: @Sendable (JSONValue) -> Outcome

        var definition: JSONValue {
            .object([
                "name": .string(name),
                "description": .string(description),
                "inputSchema": .object([
                    "type": "object",
                    "properties": .object(properties),
                    "required": .array(required.map(JSONValue.string)),
                ]),
            ])
        }
    }

    private static func string(_ description: String) -> JSONValue {
        .object(["type": "string", "description": .string(description)])
    }

    private static let messagesSchema: JSONValue = .object([
        "type": "array",
        "description": "A2UI v1.0 messages: createSurface, updateComponents or updateDataModel. See read_guide.",
        "items": .object(["type": "object"]),
    ])

    /// Sends a request to the daemon, starting it if needed.
    private static func call(_ request: Request) -> Result<Response, Outcome> {
        do {
            try Spawn.ensureDaemon(executable: executablePath)
            let response = try DaemonConnection.request(request)
            if !response.ok {
                return .failure(Outcome(ok: false, text: describe(response.error ?? "refused", response.problems ?? [])))
            }
            return .success(response)
        } catch {
            return .failure(Outcome(ok: false, text: "Couldn't reach the Doubledecker daemon: \(error)"))
        }
    }

    private static func describe(_ headline: String, _ problems: [Problem]) -> String {
        guard !problems.isEmpty else { return headline }
        let errors = problems.filter { $0.severity == .error }
        let warnings = problems.filter { $0.severity == .warning }
        return ([headline] + errors.map { "- \($0)" } + warnings.map { "- \($0)" }).joined(separator: "\n")
    }

    /// `messages` may arrive as an array, or as a JSON string of one.
    private static func messages(_ arguments: JSONValue) -> [JSONValue]? {
        if let array = arguments["messages"]?.array { return array }
        if let text = arguments["messages"]?.string,
           let value = try? JSONDecoder().decode(JSONValue.self, from: Data(text.utf8)) {
            return value.array ?? [value]
        }
        return nil
    }

    private static func pretty(_ value: JSONValue) -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        return (try? encoder.encode(value)).map { String(decoding: $0, as: UTF8.self) } ?? "{}"
    }

    static let tools: [Tool] = [
        Tool(name: "read_guide", description: "How to write Doubledecker decks: the A2UI format, every component, functions, actions and charts. Read this first.",
             properties: [:], required: []) { _ in
            Outcome(ok: true, text: Guide.text)
        },

        Tool(name: "list_decks", description: "List decks with their titles, how many terminals each holds, and whether their files have problems.",
             properties: [:], required: []) { _ in
            switch call(Request(op: "decks")) {
            case let .failure(outcome): return outcome
            case let .success(response):
                let decks: [JSONValue] = (response.decks ?? []).map { deck in
                    .object([
                        "deck": .string(deck.id), "title": .string(deck.title),
                        "terminals": .array(deck.members.map(JSONValue.string)),
                        "errors": .number(Double(deck.problems.filter { $0.severity == .error }.count)),
                    ])
                }
                return Outcome(ok: true, text: pretty(.array(decks)))
            }
        },

        Tool(name: "get_deck", description: "A deck's current components and data model, as a createSurface message, plus any problems with its file.",
             properties: ["deck": string("Deck id.")], required: ["deck"]) { arguments in
            switch call(Request(op: "deck.get", deck: arguments["deck"]?.string)) {
            case let .failure(outcome): return outcome
            case let .success(response):
                guard let deck = response.deck else { return Outcome(ok: false, text: "no such deck") }
                var text = deck.document?.fileContents() ?? "(the deck's file has never been valid)"
                if !deck.problems.isEmpty { text += "\n" + describe("Problems with the file:", deck.problems) }
                return Outcome(ok: true, text: text)
            }
        },

        Tool(name: "check_a2ui", description: "Validate A2UI messages without applying them. Give deck to check them against that deck as it is now.",
             properties: ["messages": messagesSchema, "deck": string("Optional deck id.")], required: ["messages"]) { arguments in
            guard let messages = messages(arguments) else { return Outcome(ok: false, text: "messages must be a list of A2UI messages") }
            switch call(Request(op: "deck.check", deck: arguments["deck"]?.string, messages: messages)) {
            case let .failure(outcome): return outcome
            case let .success(response):
                let problems = response.problems ?? []
                return Outcome(ok: true, text: problems.isEmpty ? "ok" : describe("ok, with warnings:", problems))
            }
        },

        Tool(name: "apply_a2ui", description: "Create or change a deck. The first write to a new deck must be createSurface. Messages are validated first; if anything is wrong, nothing changes and you get the list of problems.",
             properties: ["deck": string("Deck id: letters, digits, - and _. A new id creates a deck."), "messages": messagesSchema],
             required: ["deck", "messages"]) { arguments in
            guard let messages = messages(arguments) else { return Outcome(ok: false, text: "messages must be a list of A2UI messages") }
            switch call(Request(op: "deck.apply", deck: arguments["deck"]?.string, messages: messages)) {
            case let .failure(outcome): return outcome
            case let .success(response):
                let count = response.deck?.document?.components.count ?? 0
                return Outcome(ok: true, text: describe("Applied. \(response.deck?.id ?? "") has \(count) components.", response.problems ?? []))
            }
        },

        Tool(name: "delete_deck", description: "Delete a deck and its skill (they go to the Trash). Its terminals keep running and show under Unplaced. Only do this when the user asks.",
             properties: ["deck": string("Deck id.")], required: ["deck"]) { arguments in
            switch call(Request(op: "deck.delete", deck: arguments["deck"]?.string)) {
            case let .failure(outcome): return outcome
            case .success: return Outcome(ok: true, text: "Deleted.")
            }
        },

        Tool(name: "get_skill", description: "A deck's skill: what it fetches and shows, its schedule and runner, and how its last run went.",
             properties: ["deck": string("Deck id.")], required: ["deck"]) { arguments in
            switch call(Request(op: "skill.get", deck: arguments["deck"]?.string)) {
            case let .failure(outcome): return outcome
            case let .success(response):
                guard let status = response.skill else { return Outcome(ok: true, text: "This deck has no skill.") }
                return Outcome(ok: true, text: status.config.markdown() + "\n" + SkillCommands.describe(status))
            }
        },

        Tool(name: "set_skill",
             description: """
             Give a deck a skill so it keeps itself up to date: Doubledecker runs Claude Code with the prompt on a \
             schedule, and the run updates the deck with these same tools. Write the prompt as instructions for that run: \
             what to fetch, how, and what to show. An empty prompt removes the skill.
             """,
             properties: [
                 "deck": string("Deck id. It can be new; the first run will build it."),
                 "prompt": string("Instructions for each run."),
                 "every": string("How often, e.g. 20m, 1h, 1d. Leave out to run only when asked."),
                 "model": string("Claude model for runs: haiku (default), sonnet or opus."),
                 "cwd": string("Working directory for runs."),
                 "tools": .object(["type": "array", "items": .object(["type": "string"]),
                                   "description": "Tools runs may use without asking, e.g. Bash(gh:*) or mcp__slack. ddeck's tools are always allowed."]),
                 "permissions": string("auto (default: a safety check approves routine actions), tools (only the listed tools), or all (no checks; only for trusted inputs)."),
                 "run_now": .object(["type": "boolean", "description": "Run it straight away. Default true."]),
             ], required: ["deck", "prompt"]) { arguments in
            guard let deck = arguments["deck"]?.string else { return Outcome(ok: false, text: "deck is required") }
            var config = SkillConfig()
            config.prompt = arguments["prompt"]?.string ?? ""
            config.every = arguments["every"]?.string.flatMap(SkillConfig.parseDuration)
            config.model = arguments["model"]?.string ?? "haiku"
            config.cwd = arguments["cwd"]?.string
            config.tools = arguments["tools"]?.array?.compactMap(\.string) ?? []
            if let permissions = arguments["permissions"]?.string, ["auto", "tools", "all"].contains(permissions) {
                config.permissions = permissions
            }
            switch call(Request(op: "skill.set", deck: deck, skill: config)) {
            case let .failure(outcome): return outcome
            case .success:
                if config.isEmpty { return Outcome(ok: true, text: "Removed \(deck)'s skill.") }
                if arguments["run_now"]?.bool ?? true {
                    _ = call(Request(op: "skill.run", deck: deck))
                    return Outcome(ok: true, text: "Saved, and running now. Check with get_skill.")
                }
                return Outcome(ok: true, text: "Saved.")
            }
        },

        Tool(name: "run_skill", description: "Run a deck's skill now.",
             properties: ["deck": string("Deck id.")], required: ["deck"]) { arguments in
            switch call(Request(op: "skill.run", deck: arguments["deck"]?.string)) {
            case let .failure(outcome): return outcome
            case .success: return Outcome(ok: true, text: "Running.")
            }
        },

        Tool(name: "list_terminals", description: "Every terminal session: id, title, directory, command, whether it's running or recently active, and which decks it's on.",
             properties: [:], required: []) { _ in
            let sessions: [SessionInfo]
            let decks: [DeckSnapshot]
            switch call(Request(op: "list")) {
            case let .failure(outcome): return outcome
            case let .success(response): sessions = response.sessions ?? []
            }
            switch call(Request(op: "decks")) {
            case let .failure(outcome): return outcome
            case let .success(response): decks = response.decks ?? []
            }
            let list: [JSONValue] = sessions.map { session in
                .object([
                    "session": .string(session.id),
                    "title": .string(session.displayTitle),
                    "cwd": .string(session.cwd),
                    "command": .string(session.command.joined(separator: " ")),
                    "state": .string(session.isRunning ? (session.active == true ? "active" : "idle") : "exited \(session.exitCode ?? 0)"),
                    "decks": .array(decks.filter { $0.members.contains(session.id) }.map { .string($0.id) }),
                ])
            }
            return Outcome(ok: true, text: pretty(.array(list)))
        },

        Tool(name: "read_terminal", description: "A session's recent output as plain text (for summarising or organising).",
             properties: ["session": string("Session id."), "lines": .object(["type": "integer", "description": "How many lines. Default 40."])],
             required: ["session"]) { arguments in
            let lines = Int(arguments["lines"]?.number ?? 40)
            switch call(Request(op: "tail", id: arguments["session"]?.string, lines: lines)) {
            case let .failure(outcome): return outcome
            case let .success(response): return Outcome(ok: true, text: response.text ?? "")
            }
        },

        Tool(name: "new_terminal", description: "Start a terminal (a login shell, or a command line), optionally on a deck.",
             properties: [
                 "cwd": string("Working directory. Default home."),
                 "command": string("A command line, run by the user's login shell. Default an interactive shell."),
                 "title": string("Title."),
                 "deck": string("Deck to put it on."),
             ], required: []) { arguments in
            let cwd = arguments["cwd"]?.string.map { ($0 as NSString).expandingTildeInPath }
            let response: Response
            switch call(Request(op: "new", title: arguments["title"]?.string, cwd: cwd, commandLine: arguments["command"]?.string)) {
            case let .failure(outcome): return outcome
            case let .success(value): response = value
            }
            guard let session = response.session else { return Outcome(ok: false, text: "no session came back") }
            if let deck = arguments["deck"]?.string {
                if case let .failure(outcome) = call(Request(op: "deck.add", id: session.id, deck: deck, select: true)) {
                    return Outcome(ok: false, text: "Started \(session.id), but couldn't put it on \(deck): \(outcome.text)")
                }
                return Outcome(ok: true, text: "Started \(session.id) on \(deck).")
            }
            return Outcome(ok: true, text: "Started \(session.id) (unplaced).")
        },

        Tool(name: "place_terminal", description: "Move a terminal onto a deck, taking it off any other. Leave deck out to unplace it.",
             properties: ["session": string("Session id."), "deck": string("Deck id; omit to unplace.")], required: ["session"]) { arguments in
            let deck = arguments["deck"]?.string ?? ""
            switch call(Request(op: "deck.place", id: arguments["session"]?.string, deck: deck)) {
            case let .failure(outcome): return outcome
            case .success: return Outcome(ok: true, text: deck.isEmpty ? "Unplaced." : "Placed on \(deck).")
            }
        },

        Tool(name: "rename_terminal", description: "Give a terminal a title, shown in the sidebar and on decks.",
             properties: ["session": string("Session id."), "title": string("Title.")], required: ["session", "title"]) { arguments in
            switch call(Request(op: "rename", id: arguments["session"]?.string, title: arguments["title"]?.string)) {
            case let .failure(outcome): return outcome
            case .success: return Outcome(ok: true, text: "Renamed.")
            }
        },

        Tool(name: "ask_user",
             description: """
             Ask the user a question and wait for the answer. It appears in Doubledecker's "Waiting on you" list, \
             on the deck you name (or the decks holding your session), on the Dock badge and as a notification. \
             Give options for quick answers; a text box is offered when there are none (or allow_text is true). \
             If there's no answer within wait_seconds, the question stays up: call get_answer later.
             """,
             properties: [
                 "prompt": string("The question, short. Markdown is fine."),
                 "options": .object(["type": "array", "description": "Answers to offer: strings, or {\"label\", \"value\", \"tone\"} (tone: success, warning, danger, info).",
                                     "items": .object(["anyOf": .array([.object(["type": "string"]), .object(["type": "object"])])])]),
                 "allow_text": .object(["type": "boolean", "description": "Also offer a text box."]),
                 "detail": string("Markdown context shown under the prompt, e.g. what you'll do with the answer."),
                 "placeholder": string("Placeholder for the text box."),
                 "deck": string("Deck to show it on."),
                 "session": string("The asking terminal session. Default: $DDECK_SESSION, set inside Doubledecker terminals."),
                 "wait_seconds": .object(["type": "integer", "description": "How long to wait for the answer. Default 300; 0 returns straight away with the question id."]),
             ], required: ["prompt"]) { arguments in
            var question = QuestionInfo(
                id: "", prompt: arguments["prompt"]?.string ?? "",
                detail: arguments["detail"]?.string, allowText: arguments["allow_text"]?.bool,
                placeholder: arguments["placeholder"]?.string,
                session: arguments["session"]?.string ?? ProcessInfo.processInfo.environment["DDECK_SESSION"],
                deck: arguments["deck"]?.string, asker: clientName, askedAt: Date())
            if let options = arguments["options"]?.array, !options.isEmpty {
                question.options = options.map { option in
                    if let label = option.string { return .init(label: label) }
                    return .init(label: option["label"]?.displayString ?? "", value: option["value"]?.string, tone: option["tone"]?.string)
                }
            }
            let asked: QuestionInfo
            switch call(Request(op: "ask", question: question, wait: false)) {
            case let .failure(outcome): return outcome
            case let .success(response):
                guard let value = response.question else { return Outcome(ok: false, text: "no question came back") }
                asked = value
            }
            let deadline = Date().addingTimeInterval(arguments["wait_seconds"]?.number ?? 300)
            while Date() < deadline {
                Thread.sleep(forTimeInterval: 0.5)
                guard case let .success(response) = call(Request(op: "question.get", id: asked.id)), let current = response.question else { continue }
                switch current.status {
                case .answered: return Outcome(ok: true, text: "The user answered: \(current.answer ?? "")")
                case .dismissed: return Outcome(ok: true, text: "The user dismissed the question without answering.")
                case .pending: continue
                }
            }
            return Outcome(ok: true, text: "No answer yet. The question (\(asked.id)) is still showing; call get_answer with it later.")
        },

        Tool(name: "get_answer", description: "Check on a question asked earlier with ask_user.",
             properties: ["question": string("The question id, e.g. q1a2b.")], required: ["question"]) { arguments in
            switch call(Request(op: "question.get", id: arguments["question"]?.string)) {
            case let .failure(outcome): return outcome
            case let .success(response):
                guard let question = response.question else { return Outcome(ok: false, text: "no such question") }
                switch question.status {
                case .answered: return Outcome(ok: true, text: "Answered: \(question.answer ?? "")")
                case .dismissed: return Outcome(ok: true, text: "Dismissed without an answer.")
                case .pending: return Outcome(ok: true, text: "Still waiting on the user.")
                }
            }
        },

        Tool(name: "list_questions", description: "Questions currently waiting on the user, from every agent.",
             properties: [:], required: []) { _ in
            switch call(Request(op: "questions")) {
            case let .failure(outcome): return outcome
            case let .success(response):
                let list: [JSONValue] = (response.questions ?? []).map { question in
                    .object(["question": .string(question.id), "prompt": .string(question.prompt),
                             "asker": .string(question.asker ?? ""), "session": .string(question.session ?? "")])
                }
                return Outcome(ok: true, text: pretty(.array(list)))
            }
        },

        Tool(name: "send_to_terminal", description: "Type text into a terminal, as if at the keyboard. End with \\n to press Return.",
             properties: ["session": string("Session id."), "text": string("Text to type.")], required: ["session", "text"]) { arguments in
            switch call(Request(op: "send", id: arguments["session"]?.string, text: arguments["text"]?.string)) {
            case let .failure(outcome): return outcome
            case .success: return Outcome(ok: true, text: "Sent.")
            }
        },
    ]
}
