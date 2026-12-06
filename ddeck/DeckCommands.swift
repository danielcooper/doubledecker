import Foundation

/// `ddeck check`, `guide` and `schema`: the parts that work without the daemon.
enum DeckCommands {
    static func readInput(_ path: String) -> Data {
        if path == "-" {
            return FileHandle.standardInput.readDataToEndOfFile()
        }
        guard let data = FileManager.default.contents(atPath: (path as NSString).expandingTildeInPath) else {
            fail("can't read \(path)")
        }
        return data
    }

    static func parse(_ data: Data, source: String) -> [JSONValue] {
        do {
            return try DeckDocument.parseMessages(data)
        } catch let error as DecodingError {
            fail("\(source) isn't valid JSON: \(describe(error))")
        } catch {
            fail("\(source): \(error)")
        }
    }

    static func describe(_ error: DecodingError) -> String {
        switch error {
        case let .dataCorrupted(context):
            (context.underlyingError as NSError?)?.userInfo[NSDebugDescriptionErrorKey] as? String ?? context.debugDescription
        default:
            "\(error)"
        }
    }

    /// Prints problems, errors first. Returns true when there are no errors.
    @discardableResult
    static func report(_ problems: [Problem], quiet: Bool = false) -> Bool {
        let sorted = problems.filter { $0.severity == .error } + problems.filter { $0.severity == .warning }
        for problem in sorted {
            print(problem)
        }
        return !problems.hasErrors
    }

    /// `ddeck check <file|->`: validates messages without applying them.
    /// With `--deck <id>`, checks them against that deck as it is now.
    static func check(_ arguments: [String]) {
        var path: String?
        var deckId: String?
        var index = 0
        while index < arguments.count {
            if arguments[index] == "--deck", index + 1 < arguments.count {
                deckId = arguments[index + 1]
                index += 2
                continue
            }
            path = arguments[index]
            index += 1
        }
        guard let path else { fail("usage: ddeck check [--deck <id>] <file|->") }
        let messages = parse(readInput(path), source: path)

        var existing: DeckDocument?
        if let deckId {
            existing = DeckClient.get(deckId)?.document
        }
        let result = DeckValidator.check(messages, applyingTo: existing)
        let ok = report(result.problems)
        if ok, let document = result.document {
            let warnings = result.problems.count
            print("ok: \(document.components.count) components\(warnings > 0 ? ", \(warnings) warning\(warnings == 1 ? "" : "s")" : "")")
        }
        exit(ok ? 0 : 1)
    }

    static func guide() {
        print(Guide.text)
    }

    static func schema() {
        let schema = CatalogSchema.make()
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        if let data = try? encoder.encode(schema) {
            FileHandle.standardOutput.write(data)
            print()
        }
    }
}
