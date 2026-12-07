import SwiftUI

/// A session's status dot, title, id and directory. Used in the sidebar and
/// as the `SessionLabel` component.
struct SessionLabel: View {
    let session: SessionInfo?
    let sessionId: String
    var highlighted = false

    var body: some View {
        HStack(spacing: 8) {
            StatusDot(session: session)
            VStack(alignment: .leading, spacing: 1) {
                Text(session?.displayTitle ?? "Session \(sessionId)")
                    .lineLimit(1)
                    .fontWeight(highlighted ? .semibold : .regular)
                Text(subtitle)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.head)
            }
            Spacer(minLength: 0)
        }
        .padding(.vertical, 4)
        .padding(.horizontal, 6)
        .background(highlighted ? Color.accentColor.opacity(0.15) : .clear, in: RoundedRectangle(cornerRadius: 6))
        .contentShape(Rectangle())
    }

    private var subtitle: String {
        guard let session else { return "\(sessionId) · gone" }
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        let cwd = session.cwd.hasPrefix(home) ? "~" + session.cwd.dropFirst(home.count) : session.cwd
        let state = session.isRunning ? "" : " · exited \(session.exitCode ?? 0)"
        return "\(session.id) · \(cwd)\(state)"
    }
}

struct StatusDot: View {
    let session: SessionInfo?

    var body: some View {
        Circle()
            .fill(color)
            .frame(width: 8, height: 8)
            .overlay {
                if session?.active == true {
                    Circle().stroke(color.opacity(0.5), lineWidth: 3).scaleEffect(1.6)
                }
            }
    }

    private var color: Color {
        guard let session else { return .red }
        if !session.isRunning { return .gray }
        return session.active == true ? .purple : .green
    }
}

/// The `AgentStatus` component. For now "working" means recent output;
/// real agent states (blocked, done) will come from Claude Code's hooks.
struct AgentStatus: View {
    let session: SessionInfo?

    var body: some View {
        if let session {
            if !session.isRunning {
                A2Badge(text: "exited \(session.exitCode ?? 0)", tone: session.exitCode == 0 ? "neutral" : "danger", icon: nil)
            } else if session.active == true {
                A2Badge(text: "working", tone: "working", icon: nil)
            } else {
                A2Badge(text: "idle", tone: "success", icon: "pause.circle")
            }
        } else {
            A2Badge(text: "gone", tone: "danger", icon: nil)
        }
    }
}

/// The `TerminalPreview` component: the last lines of a session's output as
/// plain text, refreshed every couple of seconds while it's on screen.
struct TerminalPreview: View {
    let sessionId: String
    let lines: Int

    @Environment(AppModel.self) private var app
    @State private var text = ""

    var body: some View {
        // No session yet (e.g. a row whose terminal hasn't been started): take
        // no space, rather than a big empty box.
        if sessionId.isEmpty {
            EmptyView()
        } else if app.daemon.session(sessionId) == nil, app.daemon.isConnected {
            Label("Terminal \(sessionId) has ended", systemImage: "terminal")
                .font(.caption)
                .foregroundStyle(.secondary)
        } else {
            preview
        }
    }

    private var preview: some View {
        Text(text.isEmpty ? " " : text)
            .font(.system(size: 11, design: .monospaced))
            .lineLimit(lines, reservesSpace: true)
            .frame(maxWidth: .infinity, alignment: .topLeading)
            .padding(8)
            .background(.black.opacity(0.85), in: RoundedRectangle(cornerRadius: 6))
            .foregroundStyle(.white.opacity(0.9))
            .task(id: sessionId) {
                while !Task.isCancelled {
                    if let tail = await app.daemon.tail(sessionId, lines: lines) {
                        text = tail
                    }
                    try? await Task.sleep(for: .seconds(2))
                }
            }
    }
}

/// The `Terminal` component: the session's live terminal, or a note saying
/// why there isn't one.
struct DeckTerminal: View {
    let sessionId: String
    let perform: @MainActor (A2Event) -> Void

    @Environment(AppModel.self) private var app

    var body: some View {
        if sessionId.isEmpty {
            placeholder("Pick a terminal", detail: nil)
        } else if app.daemon.session(sessionId) == nil, app.daemon.isConnected {
            placeholder("Session \(sessionId) has gone", detail: sessionId)
        } else {
            TerminalSlot(sessionId: sessionId, registry: app.registry)
                .clipShape(RoundedRectangle(cornerRadius: 6))
        }
    }

    private func placeholder(_ title: String, detail: String?) -> some View {
        VStack(spacing: 10) {
            Text(title).foregroundStyle(.secondary)
            if let detail {
                Button("Remove from deck") {
                    perform(A2Event(name: "remove", context: ["session": .string(detail)]))
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(.quaternary.opacity(0.4), in: RoundedRectangle(cornerRadius: 6))
    }
}

/// A terminal opened from the sidebar: plain native UI, no A2UI involved,
/// so it works even when every deck is broken.
struct TerminalDetail: View {
    let sessionId: String

    @Environment(AppModel.self) private var app

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                SessionLabel(session: app.daemon.session(sessionId), sessionId: sessionId)
                AgentStatus(session: app.daemon.session(sessionId))
                Menu("Decks") {
                    DeckMembershipMenu(sessionId: sessionId)
                }
                .fixedSize()
                Button("Kill", role: .destructive) {
                    Task { await app.kill(sessionId) }
                }
            }
            .padding(8)
            Divider()
            if app.daemon.session(sessionId) == nil, app.daemon.isConnected {
                Text("This session has gone.")
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                TerminalSlot(sessionId: sessionId, registry: app.registry)
            }
        }
        .navigationTitle(app.daemon.session(sessionId)?.displayTitle ?? sessionId)
    }
}

struct DeckMembershipMenu: View {
    let sessionId: String

    @Environment(AppModel.self) private var app

    var body: some View {
        ForEach(app.decks.decks) { deck in
            let isMember = deck.members.contains(sessionId)
            Button {
                Task {
                    if isMember {
                        await app.daemon.remove(sessionId, from: deck.id)
                    } else {
                        await app.daemon.add(sessionId, to: deck.id)
                    }
                }
            } label: {
                if isMember {
                    Label(deck.name, systemImage: "checkmark")
                } else {
                    Text(deck.name)
                }
            }
            .disabled(deck.surface == nil)
        }
    }
}
