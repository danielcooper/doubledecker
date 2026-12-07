import Foundation

/// The skill behind a deck: what to show and how to fetch it, plus when to
/// refresh. Saved next to the deck as `<deck>.skill.md`: simple frontmatter,
/// then the prompt as the body. A deck without a skill is only changed by
/// agents (over MCP), `ddeck apply` and its own buttons.
struct SkillConfig: Codable, Sendable, Equatable {
    /// What the deck should show; the instructions for a Claude Code run.
    var prompt: String = ""
    /// Seconds between runs; nil means it only runs when asked.
    var every: Int?
    /// "claude" (a Claude Code run) or "command" (a script that prints A2UI messages).
    var runner: String = "claude"
    /// Claude Code's --model, e.g. haiku, sonnet, opus.
    var model: String? = "haiku"
    /// For the command runner: a shell command line.
    var command: String?
    /// Working directory for the run. Default home.
    var cwd: String?
    /// Extra tools the run may use without asking, e.g. "Bash(gh:*)",
    /// "mcp__slack". ddeck's own tools are always allowed.
    var tools: [String] = []
    /// How a Claude run handles anything not in `tools`:
    /// "auto" lets Claude Code's auto mode decide (a safety check approves
    /// routine actions and blocks risky ones); "tools" allows only `tools`;
    /// "all" skips permission checks entirely.
    var permissions: String = "auto"
    /// Seconds before a run is stopped. Default 10 minutes.
    var timeout: Int?

    static let defaultTimeout = 600

    var isEmpty: Bool {
        runner == "command"
            ? (command ?? "").trimmingCharacters(in: .whitespaces).isEmpty
            : prompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    // MARK: File format

    static func parse(_ text: String) -> SkillConfig {
        var config = SkillConfig()
        // Files from before permission modes allowed only their listed tools.
        config.permissions = "tools"
        var body = text
        let lines = text.components(separatedBy: "\n")
        if lines.first?.trimmingCharacters(in: .whitespaces) == "---",
           let end = lines.dropFirst().firstIndex(where: { $0.trimmingCharacters(in: .whitespaces) == "---" }) {
            for line in lines[1 ..< end] {
                guard let colon = line.firstIndex(of: ":") else { continue }
                let key = line[..<colon].trimmingCharacters(in: .whitespaces)
                let value = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
                switch key {
                case "every": config.every = parseDuration(value)
                case "runner": config.runner = value.isEmpty ? "claude" : value
                case "model": config.model = value.isEmpty ? nil : value
                case "command": config.command = value.isEmpty ? nil : value
                case "cwd": config.cwd = value.isEmpty ? nil : value
                case "tools": config.tools = value.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
                case "timeout": config.timeout = parseDuration(value)
                case "permissions": config.permissions = ["auto", "tools", "all"].contains(value) ? value : "tools"
                default: break
                }
            }
            body = lines[(end + 1)...].joined(separator: "\n")
        }
        config.prompt = body.trimmingCharacters(in: .whitespacesAndNewlines)
        return config
    }

    func markdown() -> String {
        var front = ["every: \(every.map(Self.formatDuration) ?? "off")", "runner: \(runner)"]
        if runner == "command" {
            front.append("command: \(command ?? "")")
        } else {
            if let model { front.append("model: \(model)") }
            front.append("permissions: \(permissions)")
        }
        if let cwd { front.append("cwd: \(cwd)") }
        if !tools.isEmpty { front.append("tools: \(tools.joined(separator: ", "))") }
        if let timeout { front.append("timeout: \(Self.formatDuration(timeout))") }
        return "---\n" + front.joined(separator: "\n") + "\n---\n\n" + prompt + "\n"
    }

    /// "20m", "1h", "90s", "1d" or a number of minutes. "off" is nil.
    static func parseDuration(_ text: String) -> Int? {
        let value = text.trimmingCharacters(in: .whitespaces).lowercased()
        if value.isEmpty || value == "off" || value == "never" || value == "manual" { return nil }
        let units: [(String, Int)] = [("d", 86400), ("h", 3600), ("m", 60), ("s", 1)]
        for (suffix, seconds) in units where value.hasSuffix(suffix) {
            if let number = Double(value.dropLast().trimmingCharacters(in: .whitespaces)), number > 0 {
                return Int(number * Double(seconds))
            }
        }
        if let minutes = Double(value), minutes > 0 { return Int(minutes * 60) }
        return nil
    }

    static func formatDuration(_ seconds: Int) -> String {
        if seconds % 86400 == 0 { return "\(seconds / 86400)d" }
        if seconds % 3600 == 0 { return "\(seconds / 3600)h" }
        if seconds % 60 == 0 { return "\(seconds / 60)m" }
        return "\(seconds)s"
    }
}

struct SkillRun: Codable, Sendable, Equatable {
    var startedAt: Date
    var endedAt: Date?
    var ok: Bool?
    /// The run's last line of output, e.g. Claude's one-line reply.
    var summary: String?
    /// "schedule", "manual" or "new".
    var trigger: String
}

/// A skill as the daemon reports it: its settings and how it's getting on.
struct SkillStatus: Codable, Sendable, Equatable {
    var config: SkillConfig
    var running: Bool
    var lastRun: SkillRun?
    var nextRunAt: Date?
    var logPath: String
}
