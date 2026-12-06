import SwiftUI

/// A question waiting on the user: who's asking, the prompt and detail,
/// option buttons and/or a text box. Used by the Question component, the
/// sidebar's detail view and (in spirit) the notification.
struct QuestionCard: View {
    let question: QuestionInfo
    var compact = true

    @Environment(AppModel.self) private var app
    @State private var text = ""

    var body: some View {
        VStack(alignment: .leading, spacing: compact ? 8 : 12) {
            HStack(spacing: 6) {
                Image(systemName: "questionmark.bubble.fill").foregroundStyle(.orange)
                Text(source).font(.caption.weight(.medium)).foregroundStyle(.secondary).lineLimit(1)
                Spacer(minLength: 8)
                A2RelativeTime(date: question.askedAt, caption: true)
                Button {
                    Task { await app.dismiss(question) }
                } label: {
                    Image(systemName: "xmark")
                }
                .buttonStyle(.borderless)
                .help("Dismiss without answering")
            }

            Text(A2Inline.attributed(question.prompt))
                .font(compact ? .headline : .title3.weight(.semibold))
                .fixedSize(horizontal: false, vertical: true)
                .textSelection(.enabled)

            if let detail = question.detail, !detail.isEmpty {
                A2Markdown(text: detail)
                    .font(compact ? .callout : .body)
                    .foregroundStyle(.secondary)
            }

            if let options = question.options, !options.isEmpty {
                FlowLayout(spacing: 6) {
                    ForEach(Array(options.enumerated()), id: \.offset) { index, option in
                        optionButton(option, index: index)
                    }
                }
            }

            if question.acceptsText {
                HStack(alignment: .bottom) {
                    TextField(question.placeholder ?? "Answer", text: $text, axis: .vertical)
                        .lineLimit(1 ... 6)
                        .textFieldStyle(.roundedBorder)
                        .onSubmit(send)
                    Button("Send", action: send)
                        .disabled(text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                        .keyboardShortcut(compact ? nil : .defaultAction)
                }
            }

            if !compact, let session = question.session {
                Text(question.deliver == "terminal"
                    ? "Your answer will be typed into \(sessionTitle(session)), followed by Return."
                    : "Your answer goes back to \(question.asker ?? "the agent") in \(sessionTitle(session)).")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(compact ? 10 : 16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.orange.opacity(0.07), in: RoundedRectangle(cornerRadius: 10))
        .overlay(RoundedRectangle(cornerRadius: 10).stroke(.orange.opacity(0.35)))
    }

    @ViewBuilder
    private func optionButton(_ option: QuestionInfo.Option, index: Int) -> some View {
        let button = Button {
            Task { await app.answer(question, option.value ?? option.label) }
        } label: {
            Text(option.label).padding(.horizontal, 4)
        }
        .tint(option.tone.map { A2Tone.color($0) })
        .help(!compact && index < 9 ? "⌘\(index + 1)" : "")
        Group {
            if index == 0 {
                button.buttonStyle(.borderedProminent)
            } else {
                button.buttonStyle(.bordered)
            }
        }
        .keyboardShortcut(!compact && index < 9 ? KeyboardShortcut(KeyEquivalent(Character("\(index + 1)")), modifiers: .command) : nil)
    }

    private var source: String {
        if let session = question.session {
            return "\(sessionTitle(session)) · \(question.asker ?? "asks")"
        }
        return question.asker ?? "A question"
    }

    private func sessionTitle(_ id: String) -> String {
        app.daemon.session(id)?.displayTitle ?? id
    }

    private func send() {
        let answer = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !answer.isEmpty else { return }
        Task { await app.answer(question, answer) }
    }
}

/// A question opened from the sidebar: the card, and the asking terminal
/// under it when there is one, so the context is right there.
struct QuestionDetail: View {
    let questionId: String

    @Environment(AppModel.self) private var app

    var body: some View {
        if let question = app.daemon.question(questionId) {
            VStack(spacing: 0) {
                ScrollView {
                    QuestionCard(question: question, compact: false)
                        .frame(maxWidth: 680)
                        .padding(20)
                        .frame(maxWidth: .infinity)
                }
                .frame(minHeight: 200, idealHeight: 320)
                if let session = question.session, app.daemon.session(session) != nil {
                    Divider()
                    HStack {
                        SessionLabel(session: app.daemon.session(session), sessionId: session)
                        AgentStatus(session: app.daemon.session(session))
                    }
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                    TerminalSlot(sessionId: session, registry: app.registry)
                }
            }
            .navigationTitle("Waiting on you")
        } else {
            ContentUnavailableView("Answered", systemImage: "checkmark.bubble",
                                   description: Text("Nothing else is waiting on you."))
        }
    }
}

/// Lays children out in rows, wrapping when a row is full.
struct FlowLayout: Layout {
    var spacing: CGFloat = 6

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache _: inout ()) -> CGSize {
        let rows = rows(for: subviews, width: proposal.width ?? .infinity)
        let height = rows.map(\.height).reduce(0, +) + spacing * CGFloat(max(0, rows.count - 1))
        let width = rows.map(\.width).max() ?? 0
        return CGSize(width: proposal.width ?? width, height: height)
    }

    func placeSubviews(in bounds: CGRect, proposal _: ProposedViewSize, subviews: Subviews, cache _: inout ()) {
        var y = bounds.minY
        for row in rows(for: subviews, width: bounds.width) {
            var x = bounds.minX
            for index in row.indices {
                let size = subviews[index].sizeThatFits(.unspecified)
                subviews[index].place(at: CGPoint(x: x, y: y), proposal: ProposedViewSize(size))
                x += size.width + spacing
            }
            y += row.height + spacing
        }
    }

    private struct Row {
        var indices: [Int] = []
        var width: CGFloat = 0
        var height: CGFloat = 0
    }

    private func rows(for subviews: Subviews, width: CGFloat) -> [Row] {
        var rows: [Row] = []
        var current = Row()
        for index in subviews.indices {
            let size = subviews[index].sizeThatFits(.unspecified)
            if !current.indices.isEmpty, current.width + spacing + size.width > width {
                rows.append(current)
                current = Row()
            }
            current.width += (current.indices.isEmpty ? 0 : spacing) + size.width
            current.height = max(current.height, size.height)
            current.indices.append(index)
        }
        if !current.indices.isEmpty { rows.append(current) }
        return rows
    }
}

/// A row in the sidebar's "Waiting on you" section.
struct QuestionRow: View {
    let question: QuestionInfo

    @Environment(AppModel.self) private var app

    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: "questionmark.bubble.fill").foregroundStyle(.orange)
            VStack(alignment: .leading, spacing: 1) {
                Text(question.prompt).lineLimit(2)
                Text(question.session.flatMap { app.daemon.session($0)?.displayTitle } ?? question.asker ?? "")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
        }
        .padding(.vertical, 2)
        .contextMenu {
            Button("Dismiss") { Task { await app.dismiss(question) } }
        }
    }
}
