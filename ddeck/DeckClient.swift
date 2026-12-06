import Foundation

/// Deck requests to the daemon, for the CLI and the MCP server.
enum DeckClient {
    static func get(_ id: String) -> DeckSnapshot? {
        request(Request(op: "deck.get", deck: id)).deck
    }

    static func list() -> [DeckSnapshot] {
        request(Request(op: "decks")).decks ?? []
    }

    /// `ddeck apply <deck> <file|->`
    static func applyCommand(_ arguments: [String]) {
        guard arguments.count == 2 else { fail("usage: ddeck apply <deck> <file|->") }
        let messages = DeckCommands.parse(DeckCommands.readInput(arguments[1]), source: arguments[1])
        let response = tryRequest(Request(op: "deck.apply", deck: arguments[0], messages: messages))
        DeckCommands.report(response.problems ?? [])
        guard response.ok, let deck = response.deck else {
            fail(response.error ?? "rejected")
        }
        print("applied to \(deck.id) (\(deck.document?.components.count ?? 0) components)")
    }

    /// `ddeck decks`
    static func listCommand() {
        let decks = list()
        if decks.isEmpty {
            print("no decks in \(DDeckPaths.decksDirectory.path)")
            return
        }
        for deck in decks {
            let state = deck.document == nil ? "broken" : deck.problems.hasErrors ? "file has errors, showing last good" : "ok"
            print("\(deck.id.padding(toLength: 14, withPad: " ", startingAt: 0))  \(deck.title.padding(toLength: 18, withPad: " ", startingAt: 0))  \(deck.members.count) terminals  \(state)")
        }
    }

    /// `ddeck show <deck>`: the deck's current contents, as a file.
    static func showCommand(_ arguments: [String]) {
        guard arguments.count == 1 else { fail("usage: ddeck show <deck>") }
        guard let deck = get(arguments[0]) else { fail("no deck \(arguments[0])") }
        if let document = deck.document {
            print(document.fileContents(), terminator: "")
        }
        DeckCommands.report(deck.problems)
    }

    /// `ddeck place <session> <deck|->`
    static func placeCommand(_ arguments: [String]) {
        guard arguments.count == 2 else { fail("usage: ddeck place <session> <deck|-> (- unplaces it)") }
        let target = arguments[1] == "-" ? "" : arguments[1]
        let response = request(Request(op: "deck.place", id: arguments[0], deck: target))
        print(target.isEmpty ? "unplaced \(response.session?.id ?? arguments[0])" : "placed \(response.session?.id ?? arguments[0]) on \(target)")
    }

    /// Like `request`, but returns refusals instead of exiting, so problems can be printed.
    static func tryRequest(_ request: Request) -> Response {
        do {
            try Spawn.ensureDaemon(executable: executablePath)
            return try DaemonConnection.request(request)
        } catch {
            fail("\(error)")
        }
    }
}
