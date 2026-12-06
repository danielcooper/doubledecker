import Foundation
import Testing
@testable import Doubledecker

struct DeckDocumentTests {
    private func parse(_ json: String) -> [JSONValue] {
        try! DeckDocument.parseMessages(Data(json.utf8))
    }

    private let create = #"[{"version": "1.0", "createSurface": {"surfaceId": "t", "components": [{"id": "root", "component": "Text", "text": "a"}], "dataModel": {"title": "T"}}}]"#

    @Test func newDecksGetTheReservedPaths() throws {
        let document = try DeckDocument.applying(parse(create), to: nil)
        #expect(document.dataModel.value(at: "/terminals") == .array([]))
        #expect(document.dataModel.value(at: "/selected") == .string(""))
    }

    @Test func replacingADeckKeepsItsTerminals() throws {
        var document = try DeckDocument.applying(parse(create), to: nil)
        document.dataModel.set(.array([.object(["session": "abcd"])]), at: "/terminals")
        document.dataModel.set("abcd", at: "/selected")
        let replaced = try DeckDocument.applying(parse(create), to: document)
        #expect(replaced.members == ["abcd"])
        #expect(replaced.dataModel.value(at: "/selected") == .string("abcd"))
    }

    @Test func replacingTheWholeDataModelKeepsItsTerminals() throws {
        var document = try DeckDocument.applying(parse(create), to: nil)
        document.dataModel.set(.array([.object(["session": "abcd"])]), at: "/terminals")
        let update = #"[{"version": "1.0", "updateDataModel": {"surfaceId": "t", "path": "/", "value": {"title": "New"}}}]"#
        let updated = try DeckDocument.applying(parse(update), to: document)
        #expect(updated.title == "New")
        #expect(updated.members == ["abcd"])
    }

    @Test func updateComponentsReplacesInPlace() throws {
        let document = try DeckDocument.applying(parse(create), to: nil)
        let update = #"[{"version": "1.0", "updateComponents": {"surfaceId": "t", "components": [{"id": "root", "component": "Text", "text": "b"}, {"id": "extra", "component": "Divider"}]}}]"#
        let updated = try DeckDocument.applying(parse(update), to: document)
        #expect(updated.components.count == 2)
        #expect(updated.components[0]["text"] == .string("b"))
    }

    @Test func filesRoundTrip() throws {
        let document = try DeckDocument.applying(parse(create), to: nil)
        let reread = try DeckDocument.applying(parse(document.fileContents()), to: nil)
        #expect(reread == document)
    }
}

struct JSONValueTests {
    @Test func pointersSetAndRemove() {
        var value: JSONValue = .object([:])
        value.set(.number(1), at: "/a/b")
        value.set(.array(["x", "y"]), at: "/list")
        value.set("z", at: "/list/-")
        value.set(nil, at: "/list/0")
        #expect(value.value(at: "/a/b") == .number(1))
        #expect(value.value(at: "/list") == .array(["y", "z"]))
        value.set(nil, at: "/a")
        #expect(value.value(at: "/a") == nil)
    }

    @Test func compactJSONPutsIdAndComponentFirst() {
        let component: JSONValue = .object(["text": "hi", "component": "Text", "id": "t"])
        #expect(component.compactJSON() == #"{"id": "t", "component": "Text", "text": "hi"}"#)
    }
}
