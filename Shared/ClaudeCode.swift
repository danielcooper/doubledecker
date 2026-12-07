import Foundation

enum ClaudeCode {
    /// Where `claude` is. A login shell doesn't always have it on its PATH
    /// (installers often add it in .zshrc), so look in the usual places too.
    /// `DDECK_CLAUDE` overrides it.
    static func path() -> String? {
        let environment = ProcessInfo.processInfo.environment
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        var candidates: [String] = []
        if let configured = environment["DDECK_CLAUDE"], !configured.isEmpty { candidates.append(configured) }
        candidates += (environment["PATH"] ?? "").split(separator: ":").map { "\($0)/claude" }
        candidates += ["\(home)/.local/bin/claude", "\(home)/.claude/local/claude", "/opt/homebrew/bin/claude",
                       "/usr/local/bin/claude", "\(home)/.npm-global/bin/claude", "\(home)/.bun/bin/claude"]
        return candidates.first { FileManager.default.isExecutableFile(atPath: $0) }
    }

    /// An MCP server's tool prefix as Claude Code names it: "claude.ai Last.fm"
    /// becomes "mcp__claude_ai_Last_fm".
    static func toolPrefix(forServer name: String) -> String {
        "mcp__" + String(name.map { $0.isLetter || $0.isNumber || $0 == "-" ? $0 : "_" })
    }
}
