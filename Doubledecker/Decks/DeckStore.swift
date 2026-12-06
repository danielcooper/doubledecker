import Foundation
import Observation

/// The app's copy of one deck, kept in step with the daemon. The daemon owns
/// the deck; changes made here are sent to it (see AppModel).
@MainActor
@Observable
final class Deck: Identifiable {
    let id: String
    private(set) var snapshot: DeckSnapshot
    private(set) var surface: A2Surface?
    /// Bumped by Rebuild so the deck's views are made from scratch.
    private(set) var revision = 0

    init(snapshot: DeckSnapshot) {
        id = snapshot.id
        self.snapshot = snapshot
        update(snapshot)
    }

    var name: String { snapshot.title }
    var members: [String] { snapshot.members }
    var path: String { snapshot.path }
    var errors: [Problem] { snapshot.problems.filter { $0.severity == .error } }

    func update(_ snapshot: DeckSnapshot) {
        self.snapshot = snapshot
        if let document = snapshot.document {
            if let surface {
                surface.update(from: document)
            } else {
                surface = A2Surface(document: document)
            }
        } else {
            surface = nil
        }
    }

    func rebuild() {
        revision += 1
    }
}

@MainActor
@Observable
final class DeckStore {
    private(set) var decks: [Deck] = []

    /// Called with each new deck, so the app can hook up its surface.
    @ObservationIgnored var onDeckCreated: ((Deck) -> Void)?

    func apply(_ snapshots: [DeckSnapshot]) {
        var updated: [Deck] = []
        for snapshot in snapshots {
            if let deck = decks.first(where: { $0.id == snapshot.id }) {
                if deck.snapshot != snapshot { deck.update(snapshot) }
                updated.append(deck)
            } else {
                updated.append(Deck(snapshot: snapshot))
            }
        }
        if updated.map(\.id) != decks.map(\.id) {
            decks = updated
        }
        // New decks, and decks whose file became valid, get a fresh surface.
        for deck in decks where deck.surface != nil && deck.surface?.onEdit == nil {
            onDeckCreated?(deck)
        }
    }

    func deck(_ id: String) -> Deck? {
        decks.first { $0.id == id }
    }

    /// Every session that some deck holds.
    var placed: Set<String> {
        Set(decks.flatMap(\.members))
    }

    func decks(holding sessionId: String) -> [Deck] {
        decks.filter { $0.members.contains(sessionId) }
    }
}
