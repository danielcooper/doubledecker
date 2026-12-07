import Foundation

// The daemon protocol. Everything travels over one Unix socket as frames:
// a 4-byte big-endian length (type byte + payload), a type byte, the payload.
//
// A connection starts with one JSON `Request`. The daemon answers with a JSON
// `Response`. After that, depending on `op`:
//   - list/new/kill/rename/stop: the connection closes.
//   - watch: the daemon sends a fresh `Response` (with `sessions`) whenever
//     the session list changes.
//   - attach: output, exit and input/resize frames flow both ways.

enum FrameType: UInt8, Sendable {
    case json = 1
    /// Terminal output, daemon → client.
    case output = 2
    /// Keyboard input, client → daemon.
    case input = 3
    /// A `WindowSize` as JSON, client → daemon.
    case resize = 4
    /// The session's process exited: a `Response` with the session, daemon → client.
    case exited = 5
}

struct Frame: Sendable {
    var type: FrameType
    var payload: Data
}

struct Request: Codable, Sendable {
    var op: String
    var id: String?
    var title: String?
    var cwd: String?
    var command: [String]?
    /// A command line to run through the login shell, instead of `command`.
    var commandLine: String?
    var cols: Int?
    var rows: Int?
    var deck: String?
    var messages: [JSONValue]?
    var text: String?
    var lines: Int?
    /// For deck.add: also make the session the deck's /selected.
    var select: Bool?
    /// For deck.add: details stored on the session's /terminals entry, such
    /// as which review it's for. Merged into an existing entry.
    var entry: JSONValue?
    /// For ask: the question to post.
    var question: QuestionInfo?
    /// For ask: keep the connection open and reply when it's answered.
    var wait: Bool?
    /// For answer: the answer.
    var answer: String?
    /// For skill.set: the new skill (nil or empty removes it).
    var skill: SkillConfig?
}

struct Response: Codable, Sendable {
    var ok: Bool
    var error: String?
    var session: SessionInfo?
    var sessions: [SessionInfo]?
    var decks: [DeckSnapshot]?
    var deck: DeckSnapshot?
    var problems: [Problem]?
    var text: String?
    var questions: [QuestionInfo]?
    var question: QuestionInfo?
    var skill: SkillStatus?

    static func failure(_ message: String, problems: [Problem]? = nil) -> Response {
        Response(ok: false, error: message, problems: problems)
    }
}

/// Something an agent (or script) is asking the user. Questions live in the
/// daemon, not in deck files: they show on decks (through `/questions`),
/// in the sidebar, the Dock badge and a notification, and the answer goes
/// back to whoever asked.
struct QuestionInfo: Codable, Sendable, Hashable, Identifiable {
    struct Option: Codable, Sendable, Hashable {
        var label: String
        /// What's returned when it's picked. Defaults to the label.
        var value: String?
        /// A tone: neutral, info, success, warning, danger.
        var tone: String?
    }

    enum Status: String, Codable, Sendable {
        case pending, answered, dismissed
    }

    var id: String
    var prompt: String
    /// Markdown shown under the prompt.
    var detail: String?
    var options: [Option]?
    /// Offer a text box (always offered when there are no options).
    var allowText: Bool?
    var placeholder: String?
    /// The session asking, if it was asked from a Doubledecker terminal.
    var session: String?
    /// The deck to show it on. Default: the decks holding `session`.
    var deck: String?
    /// "terminal": type the answer into `session`, then press Return.
    var deliver: String?
    /// Who asked, e.g. "ddeck ask" or an MCP client's name.
    var asker: String?
    var askedAt: Date
    var status: Status = .pending
    var answer: String?
    var answeredAt: Date?

    var acceptsText: Bool { allowText ?? (options ?? []).isEmpty }
}

/// A deck as the daemon sends it: the current document (nil if the file has
/// never been valid) plus any problems with the file on disk.
struct DeckSnapshot: Codable, Sendable, Equatable {
    var id: String
    var path: String
    var document: DeckDocument?
    var problems: [Problem]
    /// Sessions on the deck, even when the document couldn't be read.
    var members: [String]
    /// The skill that refreshes the deck, if it has one.
    var skill: SkillStatus?

    var title: String {
        document?.title ?? id.prefix(1).uppercased() + id.dropFirst()
    }
}

struct WindowSize: Codable, Sendable {
    var cols: Int
    var rows: Int
}

struct SessionInfo: Codable, Sendable, Hashable, Identifiable {
    var id: String
    /// A title someone gave the session (`ddeck rename`, or the organiser later).
    var title: String?
    /// The title the program inside set with an OSC 0/2 escape.
    var terminalTitle: String?
    var cwd: String
    var command: [String]
    var pid: Int32
    var createdAt: Date
    var lastOutputAt: Date?
    var exitCode: Int32?
    /// Output in the last few seconds.
    var active: Bool?

    var isRunning: Bool { exitCode == nil }

    var displayTitle: String {
        if let title, !title.isEmpty { return title }
        if let terminalTitle, !terminalTitle.isEmpty { return terminalTitle }
        return command.first.map { ($0 as NSString).lastPathComponent } ?? "shell"
    }
}

enum Wire {
    static let maxFrame = 16 << 20

    static func frame(_ type: FrameType, _ payload: Data) -> Data {
        var data = Data(capacity: payload.count + 5)
        let length = UInt32(payload.count + 1)
        data.append(UInt8(length >> 24 & 0xFF))
        data.append(UInt8(length >> 16 & 0xFF))
        data.append(UInt8(length >> 8 & 0xFF))
        data.append(UInt8(length & 0xFF))
        data.append(type.rawValue)
        data.append(payload)
        return data
    }

    static func json(_ value: some Encodable, type: FrameType = .json) -> Data {
        frame(type, (try? encoder.encode(value)) ?? Data("{}".utf8))
    }

    static func decode<T: Decodable>(_ type: T.Type, from frame: Frame) -> T? {
        try? decoder.decode(type, from: frame.payload)
    }

    static let encoder: JSONEncoder = {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        return encoder
    }()

    static let decoder: JSONDecoder = {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }()
}

/// Splits a byte stream into frames.
struct FrameDecoder: Sendable {
    private var buffer = Data()

    enum Failure: Error { case oversized }

    mutating func feed(_ data: Data) throws -> [Frame] {
        buffer.append(data)
        var frames: [Frame] = []
        var offset = buffer.startIndex
        while buffer.endIndex - offset >= 4 {
            let length = Int(buffer[offset]) << 24 | Int(buffer[offset + 1]) << 16
                | Int(buffer[offset + 2]) << 8 | Int(buffer[offset + 3])
            guard length >= 1, length <= Wire.maxFrame else { throw Failure.oversized }
            guard buffer.endIndex - offset >= 4 + length else { break }
            let typeByte = buffer[offset + 4]
            let payload = buffer.subdata(in: (offset + 5) ..< (offset + 4 + length))
            if let type = FrameType(rawValue: typeByte) {
                frames.append(Frame(type: type, payload: payload))
            }
            offset += 4 + length
        }
        if offset > buffer.startIndex {
            buffer = buffer.subdata(in: offset ..< buffer.endIndex)
        }
        return frames
    }
}

enum DDeckPaths {
    static var supportDirectory: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        return base.appendingPathComponent("Doubledecker", isDirectory: true)
    }

    /// `DDECK_SOCKET` overrides the socket, which keeps tests away from the real daemon.
    static var socket: String {
        if let path = ProcessInfo.processInfo.environment["DDECK_SOCKET"], !path.isEmpty {
            return path
        }
        return supportDirectory.appendingPathComponent("ddeck.sock").path
    }

    /// Where decks live. `DDECK_DECKS` overrides it; otherwise
    /// `$XDG_CONFIG_HOME/doubledecker/decks`, defaulting to `~/.config`.
    static var decksDirectory: URL {
        let environment = ProcessInfo.processInfo.environment
        if let path = environment["DDECK_DECKS"], !path.isEmpty {
            return URL(fileURLWithPath: (path as NSString).expandingTildeInPath, isDirectory: true)
        }
        let config = environment["XDG_CONFIG_HOME"].flatMap { $0.isEmpty ? nil : $0 }
            ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".config").path
        return URL(fileURLWithPath: config, isDirectory: true)
            .appendingPathComponent("doubledecker/decks", isDirectory: true)
    }

    static var daemonLog: URL {
        supportDirectory.appendingPathComponent("ddeck.log")
    }
}
