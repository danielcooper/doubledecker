import AppKit
import SwiftUI

/// What to start: from a deck's newTerminal action, before the user confirms.
struct TerminalRequest: Identifiable {
    let id = UUID()
    var deckId: String?
    var title: String?
    var command: JSONValue?
    var cwd: String?
    var key: String?
    var data: JSONValue?
}

/// "Start a terminal": the command and folder a deck suggested, for the user
/// to change before it runs. Shown for newTerminal actions with `ask`.
struct StartTerminalSheet: View {
    let request: TerminalRequest

    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    @State private var command = ""
    @State private var folder = ""
    @State private var folders: [String] = []
    private static let choose = "\u{1}choose"

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Form {
                if let title = request.title {
                    Section { Text(title).font(.headline) }
                }
                Section {
                    TextField("Command", text: $command, prompt: Text("A login shell"), axis: .vertical)
                        .font(.body.monospaced())
                        .lineLimit(1 ... 4)
                    Picker("Folder", selection: $folder) {
                        ForEach(folders, id: \.self) { Text($0).tag($0) }
                        Divider()
                        Text("Choose…").tag(Self.choose)
                    }
                    .onChange(of: folder) { _, picked in
                        if picked == Self.choose { chooseFolder() }
                    }
                }
            }
            .formStyle(.grouped)
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button("Start") {
                    var started = request
                    started.command = command.isEmpty ? nil : .string(command)
                    started.cwd = (folder as NSString).expandingTildeInPath
                    dismiss()
                    Task { await app.start(started) }
                }
                .keyboardShortcut(.defaultAction)
                .disabled(folder.isEmpty || folder == Self.choose)
            }
            .padding()
        }
        .frame(width: 520)
        .onAppear {
            switch request.command {
            case let .string(line)?: command = line
            case let .array(parts)?: command = parts.map(\.displayString).joined(separator: " ")
            default: command = ""
            }
            let suggested = request.cwd ?? "~"
            folders = [suggested] + app.recentFolders.filter { $0 != suggested && ($0 as NSString).expandingTildeInPath != (suggested as NSString).expandingTildeInPath }
            folder = suggested
        }
    }

    private func chooseFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.directoryURL = URL(fileURLWithPath: (folders.first.map { ($0 as NSString).expandingTildeInPath }) ?? NSHomeDirectory())
        if panel.runModal() == .OK, let url = panel.url {
            let home = FileManager.default.homeDirectoryForCurrentUser.path
            let picked = url.path.hasPrefix(home) ? "~" + url.path.dropFirst(home.count) : url.path
            if !folders.contains(picked) { folders.insert(picked, at: 0) }
            folder = picked
        } else {
            folder = folders.first ?? "~"
        }
    }
}
