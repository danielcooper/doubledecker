import AppKit
import SwiftUI

struct ContentView: View {
    @Environment(AppModel.self) private var app

    var body: some View {
        @Bindable var app = app
        NavigationSplitView {
            Sidebar()
                .navigationSplitViewColumnWidth(min: 200, ideal: 250, max: 360)
        } detail: {
            detail
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .toolbar {
            ToolbarItem {
                Button {
                    Task { await app.newTerminal(on: app.selectedDeck) }
                } label: {
                    Label("New Terminal", systemImage: "plus")
                }
                .help(app.selectedDeck.map { "New terminal on \($0.name)" } ?? "New unplaced terminal")
            }
        }
        .sheet(isPresented: $app.showingNewDeck) {
            NewDeckSheet()
        }
        .sheet(item: $app.pendingTerminal) { request in
            StartTerminalSheet(request: request)
        }
        .alert(
            "Delete “\(app.deckToDelete?.name ?? "")”?",
            isPresented: Binding(get: { app.deckToDelete != nil }, set: { if !$0 { app.deckToDelete = nil } }),
            presenting: app.deckToDelete
        ) { deck in
            Button("Delete", role: .destructive) {
                Task { await app.delete(deck) }
            }
            Button("Cancel", role: .cancel) {}
        } message: { deck in
            Text(deleteMessage(deck))
        }
        .overlay(alignment: .bottom) {
            if let notice = app.notice {
                Text(notice)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 8)
                    .background(.regularMaterial, in: Capsule())
                    .padding()
                    .onTapGesture { app.notice = nil }
                    .task(id: notice) {
                        try? await Task.sleep(for: .seconds(5))
                        if app.notice == notice { app.notice = nil }
                    }
            }
        }
    }

    private func deleteMessage(_ deck: Deck) -> String {
        var parts = ["Its file\(deck.snapshot.skill == nil ? "" : " and skill") will go to the Trash."]
        let count = deck.members.count
        if count > 0 {
            parts.append("Its \(count == 1 ? "terminal keeps" : "\(count) terminals keep") running and \(count == 1 ? "moves" : "move") to Unplaced.")
        }
        return parts.joined(separator: " ")
    }

    @ViewBuilder
    private var detail: some View {
        switch app.selection {
        case let .deck(id)?:
            if let deck = app.decks.deck(id) {
                DeckView(deck: deck)
            } else {
                Text("No such deck").foregroundStyle(.secondary)
            }
        case let .terminal(id)?, let .unplaced(id)?:
            TerminalDetail(sessionId: id)
        case let .question(id)?:
            QuestionDetail(questionId: id)
        case nil:
            Text("Pick a deck or a terminal").foregroundStyle(.secondary)
        }
    }
}

/// The lower deck: plain native lists fed straight from the daemon, never
/// from generated UI.
struct Sidebar: View {
    @Environment(AppModel.self) private var app

    var body: some View {
        @Bindable var app = app
        List(selection: $app.selection) {
            if !app.daemon.questions.isEmpty {
                Section("Waiting on you") {
                    ForEach(app.daemon.questions) { question in
                        QuestionRow(question: question).tag(SidebarItem.question(question.id))
                    }
                }
            }

            Section {
                ForEach(app.decks.decks) { deck in
                    Label {
                        HStack {
                            Text(deck.name)
                            Spacer()
                            if deck.snapshot.skill?.running == true {
                                ProgressView().controlSize(.mini)
                            } else if deck.snapshot.skill?.lastRun?.ok == false {
                                Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange).font(.caption)
                            } else if deck.snapshot.skill != nil {
                                Image(systemName: "arrow.clockwise").foregroundStyle(.tertiary).font(.caption)
                            }
                            Text("\(deck.members.count)")
                                .foregroundStyle(.secondary)
                                .monospacedDigit()
                        }
                    } icon: {
                        Image(systemName: deck.surface == nil ? "exclamationmark.triangle" : deck.errors.isEmpty ? "rectangle.split.2x1" : "exclamationmark.triangle.fill")
                    }
                    .tag(SidebarItem.deck(deck.id))
                    .contextMenu {
                        Button("Delete Deck…", role: .destructive) { app.deckToDelete = deck }
                    }
                }
            } header: {
                HStack {
                    Text("Decks")
                    Spacer()
                    Button {
                        app.showingNewDeck = true
                    } label: {
                        Image(systemName: "plus")
                    }
                    .buttonStyle(.borderless)
                    .help("New Deck")
                }
            }

            Section("Unplaced") {
                if app.unplaced.isEmpty {
                    Text("Every terminal is on a deck")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(app.unplaced) { session in
                        row(session).tag(SidebarItem.unplaced(session.id))
                    }
                }
            }

            Section("All terminals") {
                ForEach(app.daemon.sessions) { session in
                    row(session).tag(SidebarItem.terminal(session.id))
                }
            }
        }
        .onDeleteCommand {
            if let deck = app.selectedDeck { app.deckToDelete = deck }
        }
        .safeAreaInset(edge: .bottom) {
            if !app.daemon.isConnected {
                Label(app.daemon.lastError ?? "Connecting to the daemon…", systemImage: "bolt.horizontal.circle")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .padding(8)
            }
        }
    }

    private func row(_ session: SessionInfo) -> some View {
        SessionLabel(session: session, sessionId: session.id)
            .contextMenu {
                Menu("Add to Deck") {
                    DeckMembershipMenu(sessionId: session.id)
                }
                Divider()
                Button("Kill", role: .destructive) {
                    Task { await app.kill(session.id) }
                }
            }
    }
}

struct DeckView: View {
    let deck: Deck

    @Environment(AppModel.self) private var app
    @State private var editingSkill = false

    var body: some View {
        VStack(spacing: 0) {
            if deck.surface != nil, !deck.errors.isEmpty {
                // Someone saved a broken file: say so, but keep drawing the last good version.
                DeckProblemsBanner(deck: deck)
            }
            if let surface = deck.surface {
                let root = A2Node(context: A2Context(surface: surface, perform: { event in
                    Task { await app.perform(event, in: deck) }
                }), id: "root", scope: "")
                    .padding(10)
                    #if DEBUG
                    .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { height in
                        DebugHooks.contentHeights[deck.id] = Int(height)
                    }
                    #endif
                Group {
                    if DeckLayout.fillsWindow(surface) {
                        // Built to fill the window; its lists, tables and tabs scroll
                        // themselves. The GeometryReader gives it exactly the window's
                        // size, so a deck's content can never make the window grow.
                        GeometryReader { viewport in
                            root.frame(width: viewport.size.width, height: viewport.size.height, alignment: .topLeading)
                                .clipped()
                        }
                    } else {
                        // A plain stack of content: the whole deck scrolls when it's taller than the window.
                        ScrollView(.vertical) {
                            root.frame(maxWidth: .infinity, alignment: .topLeading)
                        }
                        .scrollBounceBehavior(.basedOnSize)
                    }
                }
                #if DEBUG
                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { height in
                    DebugHooks.layout[deck.id, default: ""] = DeckLayout.fillsWindow(surface) ? "fill" : "scroll"
                    DebugHooks.viewportHeights[deck.id] = Int(height)
                }
                #endif
                // Each deck (and each rebuild) gets its own views and view state.
                .id("\(deck.id)#\(deck.revision)")
            } else {
                BrokenDeck(deck: deck)
            }
        }
        .navigationTitle(deck.name)
        .toolbar {
            ToolbarItem {
                SkillToolbarItem(deck: deck)
            }
            ToolbarItem {
                Button {
                    editingSkill = true
                } label: {
                    Label("Edit", systemImage: "pencil")
                }
                .help("Edit this deck's skill and schedule")
            }
        }
        .sheet(isPresented: $editingSkill) {
            SkillEditor(deck: deck)
        }
    }
}

struct DeckProblemsBanner: View {
    let deck: Deck
    @State private var expanded = false

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Button {
                expanded.toggle()
            } label: {
                Label("\(deck.id).json has \(deck.errors.count) error\(deck.errors.count == 1 ? "" : "s"); showing the last good version.",
                      systemImage: "exclamationmark.triangle.fill")
            }
            .buttonStyle(.plain)
            if expanded {
                ForEach(deck.errors, id: \.self) { problem in
                    Text(problem.description).font(.caption.monospaced()).textSelection(.enabled)
                }
            }
        }
        .padding(8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.orange.opacity(0.15))
    }
}

/// What a deck shows when its file won't load: the error, and its
/// terminals as a plain list so none of them are stranded.
struct BrokenDeck: View {
    let deck: Deck

    @Environment(AppModel.self) private var app

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Label("This deck couldn't be drawn", systemImage: "exclamationmark.triangle")
                .font(.title3.bold())
            ForEach(deck.errors, id: \.self) { problem in
                Text(problem.description)
                    .font(.callout.monospaced())
                    .textSelection(.enabled)
            }
            Text("Its terminals:").font(.headline)
            if deck.members.isEmpty {
                Text("None that could be found. Any it had are under Unplaced.")
                    .foregroundStyle(.secondary)
            }
            ForEach(deck.members, id: \.self) { id in
                Button {
                    app.selection = .terminal(id)
                } label: {
                    SessionLabel(session: app.daemon.session(id), sessionId: id)
                }
                .buttonStyle(.plain)
            }
            Spacer()
        }
        .padding(20)
        .frame(maxWidth: 520, alignment: .leading)
    }
}
