import Foundation
import Observation

/// The app's view of the daemon: live sessions and decks (from a `watch`
/// connection) and one-shot requests.
@MainActor
@Observable
final class DaemonClient {
    private(set) var sessions: [SessionInfo] = []
    /// Questions waiting on the user, oldest first.
    private(set) var questions: [QuestionInfo] = []
    private(set) var isConnected = false
    private(set) var lastError: String?

    @ObservationIgnored var onSessionsChanged: (([SessionInfo]) -> Void)?
    @ObservationIgnored var onDecksChanged: (([DeckSnapshot]) -> Void)?
    @ObservationIgnored var onQuestionsChanged: (([QuestionInfo]) -> Void)?

    func session(_ id: String) -> SessionInfo? {
        sessions.first { $0.id == id }
    }

    func question(_ id: String) -> QuestionInfo? {
        questions.first { $0.id == id }
    }

    /// The bundled `ddeck`, which the app starts as the daemon if none is running.
    nonisolated static var executable: String {
        Bundle.main.path(forAuxiliaryExecutable: "ddeck")
            ?? Bundle.main.bundleURL.appendingPathComponent("Contents/MacOS/ddeck").path
    }

    func start() {
        let executable = Self.executable
        Thread.detachNewThread { [weak self] in
            while true {
                var failure: String?
                do {
                    try Spawn.ensureDaemon(executable: executable)
                    let connection = try DaemonConnection()
                    try connection.send(Request(op: "watch"))
                    while let frame = try connection.nextFrame() {
                        guard frame.type == .json, let response = Wire.decode(Response.self, from: frame) else {
                            continue
                        }
                        Task { @MainActor [weak self] in self?.receive(response) }
                    }
                } catch {
                    failure = "\(error)"
                }
                let message = failure ?? "The daemon hung up."
                Task { @MainActor [weak self] in
                    self?.isConnected = false
                    self?.lastError = message
                }
                sleep(1)
            }
        }
    }

    private func receive(_ response: Response) {
        isConnected = true
        lastError = nil
        if let sessions = response.sessions {
            if sessions != self.sessions { self.sessions = sessions }
            onSessionsChanged?(sessions)
        }
        if let decks = response.decks {
            onDecksChanged?(decks)
        }
        if let questions = response.questions {
            if questions != self.questions { self.questions = questions }
            onQuestionsChanged?(questions)
        }
    }

    @discardableResult
    func send(_ request: Request) async -> Response? {
        let response = await Task.detached { try? DaemonConnection.request(request) }.value
        if let response, !response.ok {
            lastError = response.error
        }
        return response
    }

    func newSession(title: String? = nil, cwd: String? = nil, command: [String]? = nil, commandLine: String? = nil) async -> SessionInfo? {
        let cwd = cwd.map { ($0 as NSString).expandingTildeInPath } ?? FileManager.default.homeDirectoryForCurrentUser.path
        return await send(Request(op: "new", title: title, cwd: cwd, command: command, commandLine: commandLine))?.session
    }

    func kill(_ id: String) async {
        await send(Request(op: "kill", id: id))
    }

    @discardableResult
    func apply(_ messages: [JSONValue], to deck: String) async -> Response? {
        await send(Request(op: "deck.apply", deck: deck, messages: messages))
    }

    func setValue(_ value: JSONValue?, at path: String, in deck: String) async {
        let message: JSONValue = .object([
            "version": "1.0",
            "updateDataModel": .object(["surfaceId": .string(deck), "path": .string(path), "value": value ?? .null]),
        ])
        await apply([message], to: deck)
    }

    func add(_ session: String, to deck: String, select: Bool = false, entry: JSONValue? = nil) async {
        await send(Request(op: "deck.add", id: session, deck: deck, select: select, entry: entry))
    }

    func remove(_ session: String, from deck: String) async {
        await send(Request(op: "deck.remove", id: session, deck: deck))
    }

    func answer(_ question: String, with text: String) async -> Bool {
        await send(Request(op: "answer", id: question, answer: text))?.ok == true
    }

    func dismiss(_ question: String) async {
        await send(Request(op: "dismiss", id: question))
    }

    @discardableResult
    func deleteDeck(_ deck: String) async -> Bool {
        await send(Request(op: "deck.delete", deck: deck))?.ok == true
    }

    /// Saves a deck's skill; nil or an empty one removes it.
    @discardableResult
    func setSkill(_ skill: SkillConfig?, for deck: String) async -> Response? {
        await send(Request(op: "skill.set", deck: deck, skill: skill))
    }

    func runSkill(_ deck: String) async {
        await send(Request(op: "skill.run", deck: deck))
    }

    func stopSkill(_ deck: String) async {
        await send(Request(op: "skill.stop", deck: deck))
    }

    func skillLog(_ deck: String) async -> String {
        await send(Request(op: "skill.log", deck: deck, lines: 400))?.text ?? ""
    }

    func tail(_ session: String, lines: Int) async -> String? {
        await send(Request(op: "tail", id: session, lines: lines))?.text
    }

    func type(_ text: String, into session: String) async {
        await send(Request(op: "send", id: session, text: text))
    }
}
