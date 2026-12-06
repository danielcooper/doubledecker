import Foundation
import Testing
@testable import Doubledecker

private func messages(_ json: String) -> [JSONValue] {
    try! DeckDocument.parseMessages(Data(json.utf8))
}

private func deck(_ components: String, data: String = "{}") -> [JSONValue] {
    messages(#"[{"version": "1.0", "createSurface": {"surfaceId": "t", "components": [\#(components)], "dataModel": \#(data)}}]"#)
}

private func errors(_ result: DeckValidator.Result) -> [String] {
    result.problems.filter { $0.severity == .error }.map(\.description)
}

struct DefaultDeckTests {
    @Test(arguments: DefaultDecks.all.map(\.id))
    func defaultDecksAreValid(id: String) throws {
        let json = try #require(DefaultDecks.all.first { $0.id == id }?.json)
        let result = DeckValidator.check(messages(json), applyingTo: nil)
        #expect(errors(result).isEmpty, "\(errors(result))")
        #expect(result.document != nil)
    }
}

struct ValidatorTests {
    @Test func acceptsAMinimalDeck() {
        let result = DeckValidator.check(deck(#"{"id": "root", "component": "Text", "text": "hi"}"#), applyingTo: nil)
        #expect(errors(result).isEmpty)
        #expect(result.document?.components.count == 1)
    }

    @Test func suggestsCloseComponentNames() {
        let result = DeckValidator.check(deck(#"{"id": "root", "component": "Colum", "children": []}"#), applyingTo: nil)
        #expect(errors(result).contains { $0.contains(#"unknown component "Colum" (did you mean "Column"?)"#) })
        #expect(result.document == nil)
    }

    @Test func reportsUnknownPropertiesAndMissingRequiredOnes() {
        let result = DeckValidator.check(deck(#"{"id": "root", "component": "Text", "txt": "hi"}"#), applyingTo: nil)
        #expect(errors(result).contains { $0.contains(#"has no property "txt" (did you mean "text"?)"#) })
        #expect(errors(result).contains { $0.contains("required by Text") })
    }

    @Test func findsMissingReferencesAndCycles() {
        let result = DeckValidator.check(deck(#"""
            {"id": "root", "component": "Column", "children": ["a", "nowhere"]},
            {"id": "a", "component": "Card", "child": "b"},
            {"id": "b", "component": "Column", "children": ["a"]}
            """#), applyingTo: nil)
        #expect(errors(result).contains { $0.contains(#"refers to "nowhere""#) })
        #expect(errors(result).contains { $0.contains("contains itself") })
    }

    @Test func inputsNeedABinding() {
        let result = DeckValidator.check(deck(#"{"id": "root", "component": "TextField", "label": "Name", "value": "x"}"#), applyingTo: nil)
        #expect(errors(result).contains { $0.contains("must be a binding") })
    }

    @Test func checksLiteralTones() {
        let result = DeckValidator.check(deck(#"{"id": "root", "component": "Badge", "text": "x", "tone": "purple"}"#), applyingTo: nil)
        #expect(errors(result).contains { $0.contains("tone must be one of") })
    }

    @Test func rejectsUnsupportedVegaLite() {
        let result = DeckValidator.check(deck(#"""
            {"id": "root", "component": "Chart", "spec": {"mark": "boxplot", "transform": [],
             "encoding": {"x": {"field": "a"}, "detail": {"field": "b", "type": "nominal"}}}}
            """#), applyingTo: nil)
        let found = errors(result)
        #expect(found.contains { $0.contains("transforms aren't supported") })
        #expect(found.contains { $0.contains(#"mark "boxplot" isn't supported"#) })
    }

    @Test func acceptsSupportedVegaLite() {
        let spec = #"{"mark": "bar", "encoding": {"x": {"field": "k", "type": "nominal"}, "y": {"aggregate": "count"}}}"#
        let result = DeckValidator.check(deck(#"{"id": "root", "component": "Chart", "spec": \#(spec), "data": {"@path": "/rows"}}"#, data: #"{"rows": []}"#), applyingTo: nil)
        #expect(errors(result).isEmpty, "\(errors(result))")
    }

    @Test func updatesNeedAnExistingDeck() {
        let result = DeckValidator.check(messages(#"[{"version": "1.0", "updateDataModel": {"surfaceId": "t", "path": "/a", "value": 1}}]"#), applyingTo: nil)
        #expect(errors(result).contains { $0.contains("start with createSurface") })
    }

    @Test func doesNotWarnAboutLivePaths() {
        let result = DeckValidator.check(deck(#"""
            {"id": "root", "component": "List", "children": {"path": "/questions", "componentId": "q"}},
            {"id": "q", "component": "Question", "question": {"@path": "id"}}
            """#), applyingTo: nil)
        #expect(result.problems.isEmpty, "\(result.problems)")
    }
}
