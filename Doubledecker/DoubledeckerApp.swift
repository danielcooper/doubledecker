import AppKit
import SwiftUI

@main
struct DoubledeckerApp: App {
    @State private var app = AppModel()

    var body: some Scene {
        Window("Doubledecker", id: "main") {
            ContentView()
                .environment(app)
                .frame(minWidth: 800, minHeight: 500)
                .task { app.start() }
        }
        .defaultSize(width: 1280, height: 820)
        .commands {
            CommandGroup(replacing: .newItem) {
                Button("New Terminal") {
                    Task { await app.newTerminal(on: app.selectedDeck) }
                }
                .keyboardShortcut("t")
                Button("New Deck…") {
                    app.showingNewDeck = true
                }
                .keyboardShortcut("n", modifiers: [.command, .shift])
            }
            CommandMenu("Deck") {
                Button("Run Skill Now") {
                    if let deck = app.selectedDeck { Task { await app.daemon.runSkill(deck.id) } }
                }
                .keyboardShortcut("r", modifiers: [.command, .shift])
                .disabled(app.selectedDeck?.snapshot.skill == nil)
                Divider()
                Button("Rebuild Deck") {
                    app.selectedDeck?.rebuild()
                }
                .keyboardShortcut("r")
                .disabled(app.selectedDeck == nil)
                Button("Show Deck File") {
                    if let deck = app.selectedDeck {
                        NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: deck.path)])
                    }
                }
                .disabled(app.selectedDeck == nil)
                Divider()
                Button("Delete Deck…") {
                    app.deckToDelete = app.selectedDeck
                }
                .keyboardShortcut(.delete, modifiers: .command)
                .disabled(app.selectedDeck == nil)
                Divider()
                Button("Open Decks Folder") {
                    NSWorkspace.shared.open(DDeckPaths.decksDirectory)
                }
            }
        }
    }
}
