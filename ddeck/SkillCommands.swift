import Foundation

/// `ddeck skill`, `run` and `log`.
enum SkillCommands {
    static func show(_ arguments: [String]) {
        guard arguments.count == 1 else { fail("usage: ddeck skill <deck>") }
        guard let status = request(Request(op: "skill.get", deck: arguments[0])).skill else {
            print("\(arguments[0]) has no skill: it only changes when agents or ddeck apply change it.")
            return
        }
        print(status.config.markdown(), terminator: "")
        print("---")
        print(describe(status))
    }

    static func describe(_ status: SkillStatus) -> String {
        var lines: [String] = []
        if status.running {
            lines.append("running now")
        } else if let run = status.lastRun {
            let when = run.endedAt.map { relative($0) } ?? "?"
            lines.append("last run \(when) ago: \(run.ok == true ? "ok" : "failed")\(run.summary.map { ": \($0)" } ?? "")")
        } else {
            lines.append("hasn't run yet")
        }
        if let next = status.nextRunAt {
            let seconds = max(0, Int(next.timeIntervalSinceNow))
            lines.append("next run in \(SkillConfig.formatDuration(max(1, seconds)))")
        } else if status.config.every == nil {
            lines.append("runs only when asked (ddeck run)")
        }
        lines.append("log: \(status.logPath)")
        return lines.joined(separator: "\n")
    }

    static func run(_ arguments: [String]) {
        guard arguments.count == 1 else { fail("usage: ddeck run <deck>") }
        _ = request(Request(op: "skill.run", deck: arguments[0]))
        print("running \(arguments[0])'s skill (ddeck log \(arguments[0]) to follow it)")
    }

    static func log(_ arguments: [String]) {
        guard arguments.count >= 1 else { fail("usage: ddeck log <deck>") }
        print(request(Request(op: "skill.log", deck: arguments[0], lines: 400)).text ?? "")
    }
}
