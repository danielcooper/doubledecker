import AppKit
import Foundation
import Observation

enum SidebarItem: Hashable {
    case deck(String)
    /// A terminal picked from "All terminals".
    case terminal(String)
    /// A terminal picked from "Unplaced".
    case unplaced(String)
    /// A question from "Waiting on you".
    case question(String)
}

@MainActor
@Observable
final class AppModel {
    let daemon = DaemonClient()
    let registry = TerminalRegistry()
    let decks = DeckStore()
    var selection: SidebarItem?
    /// A short message shown at the bottom of the window.
    var notice: String?
    var showingNewDeck = false
    /// The deck waiting for the user to confirm its deletion.
    var deckToDelete: Deck?
    /// A terminal a deck asked to start with `ask`, waiting for the user.
    var pendingTerminal: TerminalRequest?

    @ObservationIgnored private var started = false
    @ObservationIgnored private var pendingEdits: [String: Task<Void, Never>] = [:]
    @ObservationIgnored private let notifications = QuestionNotifications()

    func start() {
        guard !started else { return }
        started = true
        // Unit tests run inside the app; they don't need a daemon or notifications.
        if ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil { return }
        daemon.onSessionsChanged = { [weak self] sessions in
            self?.registry.prune(keeping: Set(sessions.map(\.id)))
        }
        decks.onDeckCreated = { [weak self] deck in
            self?.connect(deck)
        }
        daemon.onDecksChanged = { [weak self] snapshots in
            guard let self else { return }
            decks.apply(snapshots)
            if selection == nil, let first = decks.decks.first {
                selection = .deck(first.id)
            }
        }
        daemon.onQuestionsChanged = { [weak self] questions in
            guard let self else { return }
            NSApp.dockTile.badgeLabel = questions.isEmpty ? nil : "\(questions.count)"
            notifications.update(questions, app: self)
        }
        notifications.start(app: self)
        daemon.start()
        #if DEBUG
            DebugHooks.install(self)
        #endif
    }

    /// Sends a deck's input edits (text fields, pickers…) to the daemon,
    /// a moment after typing stops.
    private func connect(_ deck: Deck) {
        let id = deck.id
        deck.surface?.onEdit = { [weak self] path, value in
            guard let self else { return }
            let key = "\(id)\(path)"
            pendingEdits[key]?.cancel()
            pendingEdits[key] = Task { [weak self] in
                try? await Task.sleep(for: .milliseconds(300))
                guard !Task.isCancelled, let self else { return }
                await daemon.setValue(value, at: path, in: id)
            }
        }
    }

    /// Sessions no deck holds. Nothing can go missing: a terminal is always
    /// either on a deck or here, and always under "All terminals".
    var unplaced: [SessionInfo] {
        let placed = decks.placed
        return daemon.sessions.filter { !placed.contains($0.id) }
    }

    var selectedDeck: Deck? {
        if case let .deck(id) = selection { decks.deck(id) } else { nil }
    }

    func newTerminal(on deck: Deck?, cwd: String? = nil, command: JSONValue? = nil, title: String? = nil) async {
        await start(TerminalRequest(deckId: deck?.id, title: title, command: command, cwd: cwd))
    }

    /// Starts a terminal from a request (a deck's newTerminal action, the
    /// toolbar, or the Start Terminal sheet).
    func start(_ request: TerminalRequest) async {
        var commandList: [String]?
        var commandLine: String?
        switch request.command {
        case let .string(line)? where !line.trimmingCharacters(in: .whitespaces).isEmpty: commandLine = line
        case let .array(parts)?: commandList = parts.map(\.displayString)
        default: break
        }
        guard let session = await daemon.newSession(title: request.title, cwd: request.cwd, command: commandList, commandLine: commandLine) else {
            notice = "Couldn't start a terminal: \(daemon.lastError ?? "the daemon didn't answer")"
            return
        }
        if let cwd = request.cwd { rememberFolder(cwd) }
        if let deckId = request.deckId {
            var entry = request.data?.object ?? [:]
            if let key = request.key { entry["key"] = .string(key) }
            if let title = request.title, entry["title"] == nil { entry["title"] = .string(title) }
            await daemon.add(session.id, to: deckId, select: true, entry: entry.isEmpty ? nil : .object(entry))
        } else {
            selection = .unplaced(session.id)
        }
    }

    // MARK: Recent folders

    private static let recentFoldersKey = "recentFolders"

    var recentFolders: [String] {
        UserDefaults.standard.stringArray(forKey: Self.recentFoldersKey) ?? []
    }

    private func rememberFolder(_ folder: String) {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        let tidy = folder.hasPrefix(home) ? "~" + folder.dropFirst(home.count) : folder
        var folders = recentFolders.filter { $0 != tidy }
        folders.insert(tidy, at: 0)
        UserDefaults.standard.set(Array(folders.prefix(8)), forKey: Self.recentFoldersKey)
    }

    func answer(_ question: QuestionInfo, _ text: String) async {
        let wasSelected = selection == .question(question.id)
        guard await daemon.answer(question.id, with: text) else {
            notice = "Couldn't answer: \(daemon.lastError ?? "the daemon didn't answer")"
            return
        }
        if wasSelected { showNext(after: question) }
    }

    func dismiss(_ question: QuestionInfo) async {
        let wasSelected = selection == .question(question.id)
        await daemon.dismiss(question.id)
        if wasSelected { showNext(after: question) }
    }

    /// After answering from the detail view: the next question, or the
    /// asking terminal, so the flow keeps going.
    private func showNext(after question: QuestionInfo) {
        if let next = daemon.questions.first(where: { $0.id != question.id }) {
            selection = .question(next.id)
        } else if let session = question.session, daemon.session(session) != nil {
            selection = .terminal(session)
        }
    }

    /// Makes a deck from a skill: a placeholder until the first run builds it.
    func createDeck(id: String, title: String, skill: SkillConfig) async -> Bool {
        let placeholder: JSONValue = .object([
            "version": "1.0",
            "createSurface": .object([
                "surfaceId": .string(id),
                "components": .array([
                    .object(["id": "root", "component": "Column", "children": .array(["heading", "status"])]),
                    .object(["id": "heading", "component": "Text", "text": .string("## \(title)")]),
                    .object(["id": "status", "component": "Progress", "label": "Running the skill for the first time…"]),
                ]),
                // Marks it as a stand-in, so the first run builds the real deck.
                "dataModel": .object(["title": .string(title), "placeholder": true]),
            ]),
        ])
        guard let response = await daemon.apply([placeholder], to: id), response.ok else {
            notice = "Couldn't create the deck: \(daemon.lastError ?? "the daemon didn't answer")"
            return false
        }
        if !skill.isEmpty {
            await daemon.setSkill(skill, for: id)
            await daemon.runSkill(id)
        }
        selection = .deck(id)
        return true
    }

    func delete(_ deck: Deck) async {
        let index = decks.decks.firstIndex { $0.id == deck.id }
        guard await daemon.deleteDeck(deck.id) else {
            notice = "Couldn't delete “\(deck.name)”: \(daemon.lastError ?? "the daemon didn't answer")"
            return
        }
        if selection == .deck(deck.id) {
            // Show the deck that was next to it, as Finder and Mail do.
            let rest = decks.decks.filter { $0.id != deck.id }
            let next = index.flatMap { rest.indices.contains($0) ? rest[$0] : rest.last }
            selection = next.map { .deck($0.id) }
        }
        notice = "Deleted “\(deck.name)”. Its file is in the Trash."
    }

    func kill(_ sessionId: String) async {
        await daemon.kill(sessionId)
    }

    /// Handles a deck's actions. Unknown names are reported rather than
    /// dropped; later they'll go to the deck's skill.
    func perform(_ event: A2Event, in deck: Deck) async {
        guard let surface = deck.surface else { return }
        let context = event.context
        let session = context["session"]?.string
        switch event.name {
        case "newTerminal":
            let target = context["deck"]?.string.flatMap { decks.deck($0) } ?? deck
            let key = context["key"].map(\.displayString).flatMap { $0.isEmpty ? nil : $0 }
            // Already a running terminal for this key? Show it instead.
            if let key, let surface = target.surface,
               let existing = surface.dataModel.value(at: "/terminals")?.array?
                   .first(where: { $0["key"]?.displayString == key })?["session"]?.string,
               daemon.session(existing)?.isRunning == true {
                if selection != .deck(target.id) { selection = .deck(target.id) }
                surface.setValue(.string(existing), at: "/selected", send: false)
                await daemon.setValue(.string(existing), at: "/selected", in: target.id)
                return
            }
            let request = TerminalRequest(deckId: target.id, title: context["title"]?.string, command: context["command"],
                                          cwd: context["cwd"]?.string, key: key, data: context["data"])
            if context["ask"]?.bool == true {
                pendingTerminal = request
            } else {
                await start(request)
            }
        case "select":
            surface.setValue(.string(session ?? ""), at: "/selected", send: false)
            await daemon.setValue(.string(session ?? ""), at: "/selected", in: deck.id)
        case "shuffle":
            let list = surface.dataModel.value(at: "/terminals")?.array ?? []
            surface.setValue(.array(list.reversed()), at: "/terminals", send: false)
            await daemon.setValue(.array(list.reversed()), at: "/terminals", in: deck.id)
        case "remove":
            if let session { await daemon.remove(session, from: deck.id) }
        case "kill":
            if let session { await kill(session) }
        case "set":
            if let path = context["path"]?.string {
                surface.setValue(context["value"], at: path, send: false)
                await daemon.setValue(context["value"], at: path, in: deck.id)
            }
        case "openURL":
            if let url = context["url"]?.string.flatMap(URL.init(string:)) {
                NSWorkspace.shared.open(url)
            }
        case "copy":
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(context["text"]?.displayString ?? "", forType: .string)
            notice = "Copied."
        case "sendToTerminal":
            if let session { await daemon.type(context["text"]?.displayString ?? "", into: session) }
        case "refresh":
            if deck.snapshot.skill == nil {
                notice = "“\(deck.name)” has no skill to run. Add one with Edit Skill."
            } else {
                await daemon.runSkill(deck.id)
            }
        default:
            notice = "“\(deck.name)” asked for “\(event.name)”, which nothing handles yet."
        }
    }
}
