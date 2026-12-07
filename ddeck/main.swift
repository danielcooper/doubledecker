import Darwin
import Foundation

let usage = """
usage: ddeck <command>

  ls                          list terminals
  new [-t title] [-C dir] [-a] [-- command...]
                              start a terminal (a login shell unless a command
                              is given); -a attaches to it straight away
  attach <id>                 attach this terminal to a session (Ctrl-\\ detaches)
  kill <id>                   end a session
  rename <id> <title>         give a session a title
  tail <id> [-n lines]        a session's recent output as plain text
  send <id> <text>            type text into a session (\n presses Return)
  daemon                      run the daemon in the foreground
  stop                        stop the daemon and every session

questions:
  ask [options] <prompt>      ask the user something and print the answer
                              (ddeck ask --help for the options)
  questions                   list questions waiting on the user
  answer <question> <text>    answer one
  dismiss <question>          withdraw one

decks:
  decks                       list decks
  delete <deck>               delete a deck (to the Trash; its terminals keep running)
  show <deck>                 print a deck
  apply <deck> <file|->       validate A2UI messages and apply them
  check [--deck d] <file|->   validate without applying
  place <session> <deck|->    move a terminal onto a deck (- unplaces it)
  skill <deck>                show a deck's skill and how it's doing
  run <deck>                  run a deck's skill now
  log <deck>                  the output of its last run
  guide                       how to write decks (for agents)
  mcp                         run the MCP server on stdin/stdout
  schema                      JSON Schema for the component catalog

Session ids can be shortened to any unique prefix.
"""

/// The path of this executable, for starting the daemon and session shells.
let executablePath: String = {
    var size: UInt32 = 0
    _NSGetExecutablePath(nil, &size)
    var buffer = [CChar](repeating: 0, count: Int(size))
    _NSGetExecutablePath(&buffer, &size)
    let path = buffer.withUnsafeBufferPointer { String(cString: $0.baseAddress!) }
    return URL(fileURLWithPath: path).resolvingSymlinksInPath().path
}()

func fail(_ message: String) -> Never {
    FileHandle.standardError.write(Data("ddeck: \(message)\n".utf8))
    exit(1)
}

func request(_ request: Request) -> Response {
    do {
        try Spawn.ensureDaemon(executable: executablePath)
        let response = try DaemonConnection.request(request)
        if !response.ok { fail(response.error ?? "the daemon refused") }
        return response
    } catch {
        fail("\(error)")
    }
}

func relative(_ date: Date?) -> String {
    guard let date else { return "-" }
    let seconds = Int(Date().timeIntervalSince(date))
    switch seconds {
    case ..<60: return "\(seconds)s"
    case ..<3600: return "\(seconds / 60)m"
    case ..<86400: return "\(seconds / 3600)h"
    default: return "\(seconds / 86400)d"
    }
}

func tilde(_ path: String) -> String {
    let home = FileManager.default.homeDirectoryForCurrentUser.path
    return path.hasPrefix(home) ? "~" + path.dropFirst(home.count) : path
}

func list() {
    let sessions = request(Request(op: "list")).sessions ?? []
    if sessions.isEmpty {
        print("no terminals")
        return
    }
    let rows = sessions.map { session in
        [
            session.id,
            session.isRunning ? "running" : "exited \(session.exitCode ?? 0)",
            relative(session.lastOutputAt ?? session.createdAt),
            session.displayTitle,
            tilde(session.cwd),
        ]
    }
    let header = ["ID", "STATE", "ACTIVE", "TITLE", "DIRECTORY"]
    let widths = (0 ..< header.count).map { column in
        min(40, ([header] + rows).map { $0[column].count }.max() ?? 0)
    }
    for row in [header] + rows {
        let cells = row.enumerated().map { column, cell in
            let clipped = cell.count > widths[column] ? String(cell.prefix(widths[column] - 1)) + "…" : cell
            return column == row.count - 1 ? clipped : clipped.padding(toLength: widths[column], withPad: " ", startingAt: 0)
        }
        print(cells.joined(separator: "  "))
    }
}

func new(_ arguments: [String]) {
    var title: String?
    var cwd = FileManager.default.currentDirectoryPath
    var attachAfter = false
    var command: [String] = []
    var index = 0
    while index < arguments.count {
        let argument = arguments[index]
        switch argument {
        case "-t":
            index += 1
            guard index < arguments.count else { fail("-t needs a title") }
            title = arguments[index]
        case "-C":
            index += 1
            guard index < arguments.count else { fail("-C needs a directory") }
            cwd = (arguments[index] as NSString).expandingTildeInPath
        case "-a":
            attachAfter = true
        case "--":
            command = Array(arguments[(index + 1)...])
            index = arguments.count
            continue
        default:
            fail("unknown option \(argument)\n\n\(usage)")
        }
        index += 1
    }
    let size = Terminal.windowSize()
    let response = request(Request(
        op: "new", title: title, cwd: cwd, command: command.isEmpty ? nil : command,
        cols: size?.cols, rows: size?.rows))
    guard let session = response.session else { fail("no session came back") }
    if attachAfter {
        Attach.run(id: session.id)
    }
    print(session.id)
}

/// `ddeck _exec [--login] <path> [args...]`: runs in each new session's
/// process, between posix_spawn and the shell. It makes the terminal on
/// stdin the controlling terminal of a new session, then execs the shell.
func execTrampoline(_ arguments: [String]) -> Never {
    var arguments = arguments
    var login = false
    if arguments.first == "--login" {
        login = true
        arguments.removeFirst()
    }
    guard let path = arguments.first else { fail("_exec needs a program") }
    setsid()
    _ = ioctl(0, TTY.setControllingTerminal, 0)
    var argv = arguments
    if login {
        argv[0] = "-" + (path as NSString).lastPathComponent
    }
    let cArguments = argv.map { strdup($0) } + [nil]
    execv(path, cArguments)
    fail("can't run \(path): \(String(cString: strerror(errno)))")
}

let arguments = Array(CommandLine.arguments.dropFirst())
switch arguments.first {
case "ls", "list":
    list()
case "new":
    new(Array(arguments.dropFirst()))
case "attach", "a":
    guard arguments.count == 2 else { fail("usage: ddeck attach <id>") }
    Attach.run(id: arguments[1])
case "kill":
    guard arguments.count == 2 else { fail("usage: ddeck kill <id>") }
    let session = request(Request(op: "kill", id: arguments[1])).session
    print("killed \(session?.id ?? arguments[1])")
case "rename":
    guard arguments.count >= 3 else { fail("usage: ddeck rename <id> <title>") }
    _ = request(Request(op: "rename", id: arguments[1], title: arguments[2...].joined(separator: " ")))
case "ask":
    QuestionCommands.ask(Array(arguments.dropFirst()))
case "questions":
    QuestionCommands.list()
case "answer":
    QuestionCommands.answer(Array(arguments.dropFirst()))
case "dismiss":
    QuestionCommands.dismiss(Array(arguments.dropFirst()))
case "skill":
    SkillCommands.show(Array(arguments.dropFirst()))
case "run":
    SkillCommands.run(Array(arguments.dropFirst()))
case "log":
    SkillCommands.log(Array(arguments.dropFirst()))
case "delete", "rm":
    guard arguments.count == 2 else { fail("usage: ddeck delete <deck>") }
    _ = request(Request(op: "deck.delete", deck: arguments[1]))
    print("deleted \(arguments[1]) (it's in the Trash)")
case "decks":
    DeckClient.listCommand()
case "show":
    DeckClient.showCommand(Array(arguments.dropFirst()))
case "apply":
    DeckClient.applyCommand(Array(arguments.dropFirst()))
case "check":
    DeckCommands.check(Array(arguments.dropFirst()))
case "place":
    DeckClient.placeCommand(Array(arguments.dropFirst()))
case "mcp":
    MCPServer.run()
case "guide":
    DeckCommands.guide()
case "schema":
    DeckCommands.schema()
case "tail":
    guard arguments.count >= 2 else { fail("usage: ddeck tail <id> [-n lines]") }
    let lines = arguments.count >= 4 && arguments[2] == "-n" ? Int(arguments[3]) ?? 20 : 20
    print(request(Request(op: "tail", id: arguments[1], lines: lines)).text ?? "")
case "send":
    guard arguments.count >= 3 else { fail("usage: ddeck send <id> <text>") }
    let text = arguments[2...].joined(separator: " ").replacingOccurrences(of: "\\n", with: "\n")
    _ = request(Request(op: "send", id: arguments[1], text: text))
case "daemon":
    Daemon(executable: executablePath).run()
case "stop":
    if (try? DaemonConnection.request(Request(op: "stop"))) == nil {
        print("the daemon isn't running")
    }
case "_exec":
    execTrampoline(Array(arguments.dropFirst()))
case "-h", "--help", "help", nil:
    print(usage)
default:
    fail("unknown command \(arguments[0])\n\n\(usage)")
}
