import AppKit
import SwiftUI

/// The fields of a skill, shared by Edit Skill and New Deck.
struct SkillForm: View {
    @Binding var config: SkillConfig
    @Binding var scheduled: Bool
    @Binding var amount: Int
    @Binding var unit: Int // seconds per unit

    static let models = ["haiku", "sonnet", "opus"]

    var body: some View {
        Section {
            ZStack(alignment: .topLeading) {
                TextEditor(text: $config.prompt)
                    .font(.body)
                    .frame(minHeight: 140)
                    .scrollContentBackground(.hidden)
                if config.prompt.isEmpty {
                    Text("e.g. List the open PRs where I'm a requested reviewer, with author, age and CI status. Add a Review button on each that opens a Claude session in the repo.")
                        .foregroundStyle(.tertiary)
                        .padding(.top, 1)
                        .padding(.leading, 5)
                        .allowsHitTesting(false)
                }
            }
            .padding(4)
            .background(.background, in: RoundedRectangle(cornerRadius: 6))
            .overlay(RoundedRectangle(cornerRadius: 6).stroke(.separator))
        } header: {
            Text("What should this deck show?")
        } footer: {
            Text("Leave it empty and the deck only changes when agents (over MCP), `ddeck apply` or its own buttons change it.")
                .foregroundStyle(.secondary)
        }
        .disabled(config.runner == "command")

        Section("Refresh") {
            Toggle("Refresh automatically", isOn: $scheduled)
            if scheduled {
                HStack {
                    Text("Every")
                    TextField("", value: $amount, format: .number)
                        .frame(width: 56)
                        .multilineTextAlignment(.trailing)
                    Stepper("", value: $amount, in: 1 ... 999).labelsHidden()
                    Picker("", selection: $unit) {
                        Text(amount == 1 ? "minute" : "minutes").tag(60)
                        Text(amount == 1 ? "hour" : "hours").tag(3600)
                        Text(amount == 1 ? "day" : "days").tag(86400)
                    }
                    .labelsHidden()
                    .fixedSize()
                }
            }
        }

        Section("Runner") {
            Picker("Run with", selection: $config.runner) {
                Text("Claude Code").tag("claude")
                Text("A command").tag("command")
            }
            .pickerStyle(.segmented)
            if config.runner == "command" {
                TextField("Command", text: Binding(get: { config.command ?? "" }, set: { config.command = $0 }),
                          prompt: Text("e.g. ~/bin/deploys-deck.sh"))
                Text("Runs through your login shell and prints A2UI messages (a JSON array) on stdout. They're validated and applied to the deck.")
                    .font(.caption).foregroundStyle(.secondary)
            } else {
                Picker("Model", selection: Binding(get: { config.model ?? "haiku" }, set: { config.model = $0 })) {
                    ForEach(Self.models, id: \.self) { Text($0.capitalized).tag($0) }
                    if let model = config.model, !Self.models.contains(model) {
                        Text(model).tag(model)
                    }
                }
                TextField("Allowed tools", text: Binding(
                    get: { config.tools.joined(separator: ", ") },
                    set: { config.tools = $0.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty } }),
                    prompt: Text("e.g. Bash(gh:*), mcp__slack"))
                Text("Tools a run may use without asking. ddeck's own tools are always allowed, and your Claude Code MCP servers are available.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            HStack {
                TextField("Working folder", text: Binding(get: { config.cwd ?? "" }, set: { config.cwd = $0.isEmpty ? nil : $0 }),
                          prompt: Text("Home"))
                Button("Choose…") {
                    let panel = NSOpenPanel()
                    panel.canChooseDirectories = true
                    panel.canChooseFiles = false
                    if panel.runModal() == .OK, let url = panel.url {
                        let home = FileManager.default.homeDirectoryForCurrentUser.path
                        config.cwd = url.path.hasPrefix(home) ? "~" + url.path.dropFirst(home.count) : url.path
                    }
                }
            }
        }
    }
}

/// Edit Skill: a deck's skill, schedule and runner, and its last run.
struct SkillEditor: View {
    let deck: Deck

    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    @State private var config = SkillConfig()
    @State private var scheduled = true
    @State private var amount = 20
    @State private var unit = 60
    @State private var log = ""
    @State private var loaded = false

    var body: some View {
        VStack(spacing: 0) {
            Form {
                SkillForm(config: $config, scheduled: $scheduled, amount: $amount, unit: $unit)
                if let status = deck.snapshot.skill {
                    Section("Last run") {
                        SkillStatusLine(status: status)
                        DisclosureGroup("Log") {
                            ScrollView {
                                Text(log.isEmpty ? "No output yet." : log)
                                    .font(.system(.caption, design: .monospaced))
                                    .textSelection(.enabled)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                            }
                            .frame(height: 160)
                        }
                    }
                }
            }
            .formStyle(.grouped)

            HStack {
                if deck.snapshot.skill != nil {
                    Button("Remove Skill", role: .destructive) {
                        Task {
                            await app.daemon.setSkill(nil, for: deck.id)
                            dismiss()
                        }
                    }
                }
                Spacer()
                Button("Cancel") { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button("Save") { save(run: false) }
                Button("Save and Run") { save(run: true) }
                    .keyboardShortcut(.defaultAction)
                    .disabled(config.isEmpty)
            }
            .padding()
        }
        .frame(width: 560, height: 640)
        .navigationTitle("Skill for \(deck.name)")
        .task {
            guard !loaded else { return }
            loaded = true
            if let status = deck.snapshot.skill {
                config = status.config
                if let every = status.config.every {
                    scheduled = true
                    unit = every % 86400 == 0 ? 86400 : every % 3600 == 0 ? 3600 : 60
                    amount = max(1, every / unit)
                } else {
                    scheduled = false
                }
            }
            while !Task.isCancelled {
                log = await app.daemon.skillLog(deck.id)
                try? await Task.sleep(for: .seconds(2))
            }
        }
    }

    private func save(run: Bool) {
        var skill = config
        skill.every = scheduled ? max(60, amount * unit) : nil
        Task {
            await app.daemon.setSkill(skill.isEmpty ? nil : skill, for: deck.id)
            if run, !skill.isEmpty { await app.daemon.runSkill(deck.id) }
            dismiss()
        }
    }
}

/// New Deck: a name and a skill. The deck appears straight away and the
/// first run fills it in.
struct NewDeckSheet: View {
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    @State private var title = ""
    @State private var config = SkillConfig()
    @State private var scheduled = true
    @State private var amount = 20
    @State private var unit = 60
    @State private var creating = false

    private var id: String {
        let slug = title.lowercased().map { $0.isLetter || $0.isNumber ? $0 : "-" }
        return String(slug).split(separator: "-").joined(separator: "-")
    }

    private var taken: Bool { app.decks.deck(id) != nil }

    var body: some View {
        VStack(spacing: 0) {
            Form {
                Section {
                    TextField("Name", text: $title, prompt: Text("e.g. Reviews"))
                    if !id.isEmpty {
                        Text(taken ? "There's already a deck called \(id)." : "Saved as \(id).json")
                            .font(.caption)
                            .foregroundStyle(taken ? .red : .secondary)
                    }
                }
                SkillForm(config: $config, scheduled: $scheduled, amount: $amount, unit: $unit)
            }
            .formStyle(.grouped)
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button(config.isEmpty ? "Create Empty Deck" : "Create and Run") {
                    creating = true
                    var skill = config
                    skill.every = scheduled ? max(60, amount * unit) : nil
                    Task {
                        if await app.createDeck(id: id, title: title.trimmingCharacters(in: .whitespaces), skill: skill) {
                            dismiss()
                        }
                        creating = false
                    }
                }
                .keyboardShortcut(.defaultAction)
                .disabled(id.isEmpty || taken || creating)
            }
            .padding()
        }
        .frame(width: 560, height: 620)
    }
}

/// "Ran 3 minutes ago · next in 17 minutes", or a spinner while it runs.
struct SkillStatusLine: View {
    let status: SkillStatus

    var body: some View {
        TimelineView(.periodic(from: .now, by: 15)) { _ in
            HStack(spacing: 6) {
                if status.running {
                    ProgressView().controlSize(.small)
                    Text("Running…")
                } else if let run = status.lastRun {
                    Image(systemName: run.ok == true ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                        .foregroundStyle(run.ok == true ? .green : .orange)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Ran \(A2Dates.relative(run.endedAt ?? run.startedAt))\(next)")
                        if let summary = run.summary, !summary.isEmpty {
                            Text(summary).font(.caption).foregroundStyle(.secondary).lineLimit(3)
                        }
                    }
                } else {
                    Image(systemName: "clock")
                    Text("Hasn't run yet\(next)")
                }
            }
        }
    }

    private var next: String {
        guard let next = status.nextRunAt else { return status.config.every == nil ? " · runs when asked" : "" }
        return " · next \(A2Dates.relative(next))"
    }
}

/// The deck toolbar's skill button: status at a glance, Run Now and Edit.
struct SkillToolbarItem: View {
    let deck: Deck
    @Binding var editing: Bool

    @Environment(AppModel.self) private var app

    var body: some View {
        if let status = deck.snapshot.skill {
            Menu {
                Button(status.running ? "Stop Run" : "Run Now") {
                    Task {
                        if status.running { await app.daemon.stopSkill(deck.id) } else { await app.daemon.runSkill(deck.id) }
                    }
                }
                Button("Edit Skill…") { editing = true }
                Divider()
                Button("Show Log") { NSWorkspace.shared.open(URL(fileURLWithPath: status.logPath)) }
            } label: {
                if status.running {
                    Label("Running", systemImage: "arrow.triangle.2.circlepath")
                } else if status.lastRun?.ok == false {
                    Label("Last run failed", systemImage: "exclamationmark.triangle")
                } else {
                    Label(status.config.every.map { "Every \(SkillConfig.formatDuration($0))" } ?? "On demand",
                          systemImage: "arrow.clockwise")
                }
            } primaryAction: {
                Task { await app.daemon.runSkill(deck.id) }
            }
            .help(status.running ? "The skill is running" : "Run the skill now (hold for more)")
        } else {
            Button {
                editing = true
            } label: {
                Label("Add Skill", systemImage: "wand.and.stars")
            }
            .help("Give this deck a skill that keeps it up to date")
        }
    }
}
