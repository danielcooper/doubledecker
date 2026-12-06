import Darwin
import Foundation

/// `ddeck ask`, `questions`, `answer` and `dismiss`.
enum QuestionCommands {
    static let askUsage = """
    usage: ddeck ask [options] <prompt…>

      -o <label>              an answer to offer (repeat for several)
      --text                  also offer a text box (the default with no -o)
      --placeholder <text>    the text box's placeholder
      --detail <markdown>     more context, shown under the prompt
      --deck <id>             the deck to show it on (default: this session's decks)
      --session <id>          the asking session (default: $DDECK_SESSION)
      --deliver terminal      type the answer into the session, then press Return
      --no-wait               print the question's id and return straight away
      --timeout <seconds>     give up waiting (the question is withdrawn)

    Prints the answer. Exits 2 if the question is dismissed, 3 on timeout.
    """

    static func ask(_ arguments: [String]) -> Never {
        var options: [QuestionInfo.Option] = []
        var allowText: Bool?
        var question = QuestionInfo(
            id: "", prompt: "", session: ProcessInfo.processInfo.environment["DDECK_SESSION"],
            asker: "ddeck ask", askedAt: Date())
        var wait = true
        var timeout: Double?
        var prompt: [String] = []
        var index = 0
        func value() -> String {
            index += 1
            guard index < arguments.count else { fail("\(arguments[index - 1]) needs a value\n\n\(askUsage)") }
            return arguments[index]
        }
        while index < arguments.count {
            switch arguments[index] {
            case "-o", "--option": options.append(.init(label: value()))
            case "--text": allowText = true
            case "--placeholder": question.placeholder = value()
            case "--detail": question.detail = value()
            case "--deck": question.deck = value()
            case "--session": question.session = value()
            case "--deliver": question.deliver = value()
            case "--no-wait": wait = false
            case "--timeout": timeout = Double(value())
            case "-h", "--help": print(askUsage); exit(0)
            case "--": prompt += arguments[(index + 1)...]; index = arguments.count; continue
            default: prompt.append(arguments[index])
            }
            index += 1
        }
        question.prompt = prompt.joined(separator: " ")
        guard !question.prompt.isEmpty else { fail(askUsage) }
        if !options.isEmpty { question.options = options }
        question.allowText = allowText
        if let deliver = question.deliver, deliver != "terminal" { fail("--deliver only knows terminal") }

        do {
            try Spawn.ensureDaemon(executable: executablePath)
            let connection = try DaemonConnection()
            try connection.send(Request(op: "ask", question: question, wait: wait))
            let ack = try connection.nextResponse()
            guard ack.ok, let asked = ack.question else { fail(ack.error ?? "the daemon refused the question") }
            guard wait else {
                print(asked.id)
                exit(0)
            }
            if let timeout {
                var limit = timeval(tv_sec: Int(timeout), tv_usec: Int32((timeout - timeout.rounded(.down)) * 1_000_000))
                setsockopt(connection.fd, SOL_SOCKET, SO_RCVTIMEO, &limit, socklen_t(MemoryLayout<timeval>.size))
            }
            let response: Response
            do {
                response = try connection.nextResponse()
            } catch {
                FileHandle.standardError.write(Data("ddeck: no answer to \(asked.id) in time\n".utf8))
                exit(3)
            }
            if response.question?.status == .dismissed {
                FileHandle.standardError.write(Data("ddeck: \(asked.id) was dismissed\n".utf8))
                exit(2)
            }
            print(response.question?.answer ?? "")
            exit(0)
        } catch {
            fail("\(error)")
        }
    }

    static func list() {
        let questions = request(Request(op: "questions")).questions ?? []
        if questions.isEmpty {
            print("nothing is waiting on you")
            return
        }
        for question in questions {
            let options = question.options.map { " [" + $0.map(\.label).joined(separator: " / ") + "]" } ?? ""
            let from = question.session.map { " (from \($0))" } ?? question.asker.map { " (\($0))" } ?? ""
            print("\(question.id)  \(question.prompt)\(options)\(from)")
        }
    }

    static func answer(_ arguments: [String]) {
        guard arguments.count >= 2 else { fail("usage: ddeck answer <question> <answer…>") }
        _ = request(Request(op: "answer", id: arguments[0], answer: arguments[1...].joined(separator: " ")))
    }

    static func dismiss(_ arguments: [String]) {
        guard arguments.count == 1 else { fail("usage: ddeck dismiss <question>") }
        _ = request(Request(op: "dismiss", id: arguments[0]))
    }
}
