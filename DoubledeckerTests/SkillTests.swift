import Foundation
import Testing
@testable import Doubledecker

struct SkillTests {
    @Test func durations() {
        #expect(SkillConfig.parseDuration("20m") == 1200)
        #expect(SkillConfig.parseDuration("1h") == 3600)
        #expect(SkillConfig.parseDuration("1.5h") == 5400)
        #expect(SkillConfig.parseDuration("45") == 2700)
        #expect(SkillConfig.parseDuration("off") == nil)
        #expect(SkillConfig.formatDuration(1200) == "20m")
        #expect(SkillConfig.formatDuration(86400) == "1d")
    }

    @Test func filesRoundTrip() {
        var config = SkillConfig()
        config.prompt = "List my PRs.\n\nWith CI status."
        config.every = 1200
        config.model = "sonnet"
        config.cwd = "~/code/app"
        config.tools = ["Bash(gh:*)", "mcp__slack"]
        config.timeout = 300
        config.permissions = "all"
        #expect(SkillConfig.parse(config.markdown()) == config)
    }

    @Test func readsHandWrittenFiles() {
        let config = SkillConfig.parse("""
        ---
        every: 1h
        runner: command
        command: ~/bin/deploys.sh
        ---
        """)
        #expect(config.every == 3600)
        #expect(config.runner == "command")
        #expect(config.command == "~/bin/deploys.sh")
        #expect(!config.isEmpty)
        // Older files without permissions keep to their listed tools.
        #expect(config.permissions == "tools")
    }

    @Test func newSkillsUseAutoMode() {
        #expect(SkillConfig().permissions == "auto")
        #expect(ClaudeCode.toolPrefix(forServer: "claude.ai Last.fm") == "mcp__claude_ai_Last_fm")
    }

    @Test func anEmptyPromptIsNoSkill() {
        #expect(SkillConfig.parse("---\nevery: 20m\n---\n\n").isEmpty)
        #expect(SkillConfig.parse("Just a prompt, no frontmatter.").prompt == "Just a prompt, no frontmatter.")
    }
}
