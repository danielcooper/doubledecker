import Foundation

/// Questions waiting on the user. Kept in memory: an asker waiting for an
/// answer is a live connection, which doesn't survive a daemon restart
/// anyway. Confined to the daemon queue.
final class QuestionService {
    private var pending: [String: QuestionInfo] = [:]
    /// Recently answered or dismissed, for askers that check back later.
    private var finished: [QuestionInfo] = []
    /// Connections waiting for each question's answer.
    private var waiters: [String: [Client]] = [:]
    /// Questions whose asker waited: when every waiter has gone, nobody will
    /// read the answer, so the question goes too.
    private var waitedOn = Set<String>()
    var onChange: (() -> Void)?

    var all: [QuestionInfo] {
        pending.values.sorted { $0.askedAt < $1.askedAt }
    }

    func get(_ id: String) -> QuestionInfo? {
        pending[id] ?? finished.last { $0.id == id }
    }

    func ask(_ question: QuestionInfo) -> QuestionInfo {
        var question = question
        repeat {
            question.id = "q" + String(format: "%04x", UInt16.random(in: 0 ... .max))
        } while pending[question.id] != nil
        question.askedAt = Date()
        question.status = .pending
        question.answer = nil
        pending[question.id] = question
        daemonLog("question \(question.id) from \(question.asker ?? "?"): \(question.prompt.prefix(80))")
        onChange?()
        return question
    }

    func wait(_ id: String, client: Client) {
        waiters[id, default: []].append(client)
        waitedOn.insert(id)
    }

    /// Records the answer and tells everyone waiting. Returns nil if the
    /// question isn't pending.
    func answer(_ id: String, _ text: String) -> QuestionInfo? {
        guard var question = pending.removeValue(forKey: id) else { return nil }
        question.status = .answered
        question.answer = text
        question.answeredAt = Date()
        finish(question, response: Response(ok: true, question: question))
        daemonLog("question \(id) answered")
        return question
    }

    func dismiss(_ id: String) -> QuestionInfo? {
        guard var question = pending.removeValue(forKey: id) else { return nil }
        question.status = .dismissed
        question.answeredAt = Date()
        finish(question, response: Response(ok: false, error: "dismissed", question: question))
        daemonLog("question \(id) dismissed")
        return question
    }

    private func finish(_ question: QuestionInfo, response: Response) {
        for client in waiters.removeValue(forKey: question.id) ?? [] {
            client.reply(response)
            client.close()
        }
        waitedOn.remove(question.id)
        finished.append(question)
        if finished.count > 100 { finished.removeFirst(finished.count - 100) }
        onChange?()
    }

    /// An asker hung up (Ctrl-C, a timeout, a finished agent).
    func clientGone(_ client: Client) {
        for (id, clients) in waiters where clients.contains(where: { $0 === client }) {
            let left = clients.filter { $0 !== client }
            waiters[id] = left.isEmpty ? nil : left
            if left.isEmpty, waitedOn.contains(id), pending[id]?.deliver != "terminal" {
                daemonLog("question \(id): the asker stopped waiting")
                _ = dismiss(id)
            }
        }
    }

    /// Questions for a deck, as its `/questions` data: those addressed to
    /// it, and those from sessions on it.
    func overlay(for deck: String, decksHolding: (String) -> [String]) -> JSONValue {
        let mine = all.filter { question in
            if let target = question.deck { return target == deck }
            if let session = question.session { return decksHolding(session).contains(deck) }
            return false
        }
        return .array(mine.map { question in
            var item: [String: JSONValue] = [
                "id": .string(question.id),
                "prompt": .string(question.prompt),
                "askedAt": .string(ISO8601DateFormatter().string(from: question.askedAt)),
            ]
            if let session = question.session { item["session"] = .string(session) }
            if let asker = question.asker { item["asker"] = .string(asker) }
            return .object(item)
        })
    }
}
