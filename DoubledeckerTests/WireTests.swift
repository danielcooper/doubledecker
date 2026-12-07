import Foundation
import Testing
@testable import Doubledecker

struct WireTests {
    @Test func framesSurviveBeingSplitAndJoined() throws {
        let one = Wire.frame(.output, Data("hello".utf8))
        let two = Wire.json(Request(op: "ping"))
        let stream = one + two
        var decoder = FrameDecoder()
        var frames = try decoder.feed(stream.prefix(3))
        #expect(frames.isEmpty)
        frames = try decoder.feed(stream.dropFirst(3))
        #expect(frames.count == 2)
        #expect(frames[0].type == .output)
        #expect(String(decoding: frames[0].payload, as: UTF8.self) == "hello")
        #expect(Wire.decode(Request.self, from: frames[1])?.op == "ping")
    }

    @Test func questionsRoundTrip() throws {
        let question = QuestionInfo(id: "q1", prompt: "Ship?", options: [.init(label: "Yes", value: "y", tone: "success")],
                                    session: "abcd", asker: "test", askedAt: Date(timeIntervalSince1970: 1_000_000))
        let frame = try #require(try FrameDecoder().feedOnce(Wire.json(Response(ok: true, question: question))))
        let decoded = try #require(Wire.decode(Response.self, from: frame)?.question)
        #expect(decoded == question)
        #expect(decoded.acceptsText == false)
    }
}

private extension FrameDecoder {
    func feedOnce(_ data: Data) throws -> Frame? {
        var copy = self
        return try copy.feed(data).first
    }
}

struct TerminalTextTests {
    private func lines(_ text: String, _ count: Int = 10) -> [String] {
        TerminalText.lastLines(of: Data(text.utf8), count: count)
    }

    @Test func dropsColoursAndTitles() {
        #expect(lines("\u{1B}[36mtick\u{1B}[0m 1\n\u{1B}]0;title\u{07}done\n") == ["tick 1", "done"])
    }

    @Test func carriageReturnsOverwrite() {
        #expect(lines("downloading 10%\rdownloading 100%\n") == ["downloading 100%"])
    }

    @Test func eraseBelowKeepsHistory() {
        #expect(lines("one\ntwo\n% \u{1B}[J") == ["one", "two", "%"])
    }

    @Test func clearScreenStartsAgain() {
        #expect(lines("old\n\u{1B}[2Jnew\n") == ["new"])
    }

    @Test func keepsTheLastLines() {
        #expect(lines("a\nb\nc\nd\n", 2) == ["c", "d"])
    }
}

@MainActor
struct SurfaceTests {
    private func surface(_ data: String) throws -> A2Surface {
        let json = #"[{"version": "1.0", "createSurface": {"surfaceId": "t", "components": [{"id": "root", "component": "Text", "text": "x"}], "dataModel": \#(data)}}]"#
        return A2Surface(document: try DeckDocument.applying(DeckDocument.parseMessages(Data(json.utf8)), to: nil))
    }

    @Test func relativePathsReadTheTemplateItem() throws {
        let surface = try surface(#"{"prs": [{"title": "One"}, {"title": "Two"}]}"#)
        #expect(surface.string(.object(["@path": "title"]), scope: "/prs/1") == "Two")
        #expect(surface.string(.object(["@call": "@index"]), scope: "/prs/1") == "1")
    }

    @Test func actionDataResolvesNestedBindings() throws {
        let surface = try surface(#"{"prs": [{"number": 7, "title": "Fix it", "author": "Ada"}]}"#)
        let data: JSONValue = .object([
            "title": .object(["@path": "title"]),
            "who": .object(["name": .object(["@path": "author"])]),
            "fixed": "yes",
        ])
        let resolved = surface.resolveDeep(data, scope: "/prs/0")
        #expect(resolved == .object(["title": "Fix it", "who": .object(["name": "Ada"]), "fixed": "yes"]))
    }

    @Test func functionsFormat() throws {
        let surface = try surface(#"{"n": 3, "name": "Ada"}"#)
        let greeting: JSONValue = .object(["@call": "formatString", "args": .object(["value": "Hi ${/name}, ${/n} open"])])
        #expect(surface.string(greeting, scope: "") == "Hi Ada, 3 open")
        let plural: JSONValue = .object(["@call": "pluralize", "args": .object(["value": .object(["@path": "/n"]), "one": "PR", "other": "PRs"])])
        #expect(surface.string(plural, scope: "") == "PRs")
    }
}
