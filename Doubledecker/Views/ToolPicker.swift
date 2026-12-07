import Foundation
import Observation
import SwiftUI

/// Tools a skill run can be allowed to use: Claude Code's own, command-line
/// tools installed on this Mac, and the MCP servers in the user's Claude
/// Code setup.
@MainActor
@Observable
final class ToolCatalog {
    struct Tool: Identifiable, Hashable {
        let rule: String
        let title: String
        let detail: String
        var id: String { rule }
    }

    static let shared = ToolCatalog()

    let builtIn: [Tool] = [
        Tool(rule: "Read", title: "Read files", detail: "Read any file"),
        Tool(rule: "Grep", title: "Search files", detail: "Search file contents"),
        Tool(rule: "Glob", title: "Find files", detail: "Find files by name"),
        Tool(rule: "WebFetch", title: "Fetch web pages", detail: "Read a URL"),
        Tool(rule: "WebSearch", title: "Search the web", detail: "Run web searches"),
    ]
    private(set) var commands: [Tool] = []
    private(set) var mcpServers: [Tool] = []
    private(set) var loadingServers = false
    private var loaded = false

    /// Command-line tools worth offering, when installed.
    private static let knownCommands: [(String, String)] = [
        ("gh", "GitHub"), ("glab", "GitLab"), ("git", "Git"), ("jq", "JSON"), ("yq", "YAML"),
        ("curl", "HTTP requests"), ("kubectl", "Kubernetes"), ("docker", "Docker"), ("aws", "AWS"),
        ("gcloud", "Google Cloud"), ("az", "Azure"), ("terraform", "Terraform"), ("psql", "Postgres"),
        ("sqlite3", "SQLite"), ("linear", "Linear"), ("jira", "Jira"), ("op", "1Password"),
        ("npm", "npm"), ("python3", "Python"), ("make", "make"), ("ddeck", "Doubledecker"),
    ]

    func load() {
        guard !loaded else { return }
        loaded = true
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        let folders = ["/opt/homebrew/bin", "/usr/local/bin", "/usr/bin", "/bin", "\(home)/.local/bin", "\(home)/bin"]
        commands = Self.knownCommands.compactMap { name, detail in
            guard folders.contains(where: { FileManager.default.isExecutableFile(atPath: "\($0)/\(name)") }) else { return nil }
            return Tool(rule: "Bash(\(name):*)", title: name, detail: detail)
        }
        loadingServers = true
        Task.detached {
            let servers = Self.listMCPServers()
            await MainActor.run {
                self.mcpServers = servers
                self.loadingServers = false
            }
        }
    }

    /// Asks Claude Code which MCP servers are set up (`claude mcp list`).
    nonisolated private static func listMCPServers() -> [Tool] {
        guard let claude = ClaudeCode.path() else { return [] }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: claude)
        process.arguments = ["mcp", "list"]
        var environment = ProcessInfo.processInfo.environment
        environment["PATH"] = (claude as NSString).deletingLastPathComponent + ":" + (environment["PATH"] ?? "/usr/bin:/bin")
        process.environment = environment
        process.currentDirectoryURL = FileManager.default.homeDirectoryForCurrentUser
        let output = Pipe()
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        process.standardInput = FileHandle.nullDevice
        do { try process.run() } catch { return [] }
        let data = output.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return String(decoding: data, as: UTF8.self).split(separator: "\n").compactMap { line in
            guard let range = line.range(of: ": "), !line.hasPrefix("Checking") else { return nil }
            let name = String(line[..<range.lowerBound])
            guard name != "ddeck" else { return nil }
            let detail = line.contains("Needs authentication") ? "needs signing in" : String(line[range.upperBound...]).components(separatedBy: " - ").first ?? ""
            return Tool(rule: ClaudeCode.toolPrefix(forServer: name), title: name, detail: detail)
        }
    }

    var all: [Tool] { builtIn + commands + mcpServers }
}

/// Permissions for a skill's Claude runs: auto mode, a chosen list, or everything.
struct SkillPermissions: View {
    @Binding var config: SkillConfig

    @State private var catalog = ToolCatalog.shared
    @State private var custom = ""

    var body: some View {
        Picker("Permissions", selection: $config.permissions) {
            Text("Let Claude decide (auto mode)").tag("auto")
            Text("Only the tools I choose").tag("tools")
            Text("Allow everything").tag("all")
        }
        .pickerStyle(.radioGroup)

        switch config.permissions {
        case "all":
            Label("Runs can run any command and change any file without asking. Anything a run reads, like a PR description or a Slack message, could steer it. Use this only for skills that read sources you trust.",
                  systemImage: "exclamationmark.triangle.fill")
                .font(.caption)
                .foregroundStyle(.orange)
        case "auto":
            Text("A safety check approves routine actions and blocks risky ones. Tools ticked below are always allowed.")
                .font(.caption).foregroundStyle(.secondary)
            toolList
        default:
            Text("Runs can use ddeck's tools and the ones ticked here, nothing else.")
                .font(.caption).foregroundStyle(.secondary)
            toolList
        }
    }

    @ViewBuilder
    private var toolList: some View {
        DisclosureGroup("Tools (\(config.tools.count) allowed)") {
            group("Claude Code", catalog.builtIn)
            group("Commands on this Mac", catalog.commands)
            if catalog.loadingServers {
                HStack {
                    ProgressView().controlSize(.small)
                    Text("Finding your MCP servers…").foregroundStyle(.secondary)
                }
            } else {
                group("Your MCP servers", catalog.mcpServers)
            }
            let extras = config.tools.filter { rule in !catalog.all.contains { $0.rule == rule } }
            ForEach(extras, id: \.self) { rule in
                Toggle(isOn: binding(rule)) { Text(rule).font(.callout.monospaced()) }
            }
            HStack {
                TextField("Other rule", text: $custom, prompt: Text("e.g. Bash(gh pr list:*)"))
                    .onSubmit(addCustom)
                Button("Add", action: addCustom)
                    .disabled(custom.trimmingCharacters(in: .whitespaces).isEmpty)
            }
        }
        .onAppear { catalog.load() }
    }

    @ViewBuilder
    private func group(_ title: String, _ tools: [ToolCatalog.Tool]) -> some View {
        if !tools.isEmpty {
            Text(title).font(.caption.weight(.semibold)).foregroundStyle(.secondary).padding(.top, 4)
            ForEach(tools) { tool in
                Toggle(isOn: binding(tool.rule)) {
                    HStack {
                        Text(tool.title)
                        Text(tool.detail).font(.caption).foregroundStyle(.secondary)
                    }
                }
                .help(tool.rule)
            }
        }
    }

    private func binding(_ rule: String) -> Binding<Bool> {
        Binding(
            get: { config.tools.contains(rule) },
            set: { on in
                if on {
                    if !config.tools.contains(rule) { config.tools.append(rule) }
                } else {
                    config.tools.removeAll { $0 == rule }
                }
            })
    }

    private func addCustom() {
        let rule = custom.trimmingCharacters(in: .whitespaces)
        guard !rule.isEmpty else { return }
        if !config.tools.contains(rule) { config.tools.append(rule) }
        custom = ""
    }
}
