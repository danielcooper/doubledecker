import Foundation

/// A deck as data: an A2UI surface's components (in order) and data model.
/// The daemon keeps one per deck and is the only thing that changes them.
struct DeckDocument: Codable, Sendable, Equatable {
    static let defaultCatalogId = "coops.doubledecker:deck/v1"

    /// Paths in the data model that belong to Doubledecker, not to whoever
    /// writes the deck: which terminals are on it and which one is selected.
    /// A fresh createSurface keeps their current values.
    static let reservedPaths = ["/terminals", "/selected"]

    /// Paths the daemon fills in live on every deck and never saves:
    /// `/questions` lists the questions waiting on the user for that deck.
    /// `/skill` says how the deck's skill is doing: running, lastRunAt,
    /// nextRunAt, ok and summary.
    /// `/selectedTerminal` is the /terminals entry of the session in /selected.
    static let livePaths = ["/questions", "/skill", "/selectedTerminal"]

    var surfaceId: String
    var catalogId: String
    var components: [JSONValue]
    var dataModel: JSONValue

    struct Failure: Error, CustomStringConvertible {
        let description: String
    }

    var componentsById: [String: JSONValue] {
        var byId: [String: JSONValue] = [:]
        for component in components {
            if let id = component["id"]?.string { byId[id] = component }
        }
        return byId
    }

    var title: String? {
        dataModel.value(at: "/title")?.string
    }

    var members: [String] {
        dataModel.value(at: "/terminals")?.array?.compactMap { $0["session"]?.string } ?? []
    }

    /// Applies A2UI messages to an existing deck, or builds a new one (the
    /// first message must then be createSurface).
    static func applying(_ messages: [JSONValue], to existing: DeckDocument?) throws -> DeckDocument {
        var document = existing
        for message in messages {
            if let create = message["createSurface"] {
                var fresh = DeckDocument(
                    surfaceId: create["surfaceId"]?.string ?? existing?.surfaceId ?? "deck",
                    catalogId: create["catalogId"]?.string ?? defaultCatalogId,
                    components: [],
                    dataModel: create["dataModel"] ?? .object([:]))
                if fresh.dataModel.object == nil { fresh.dataModel = .object([:]) }
                if let previous = document {
                    for path in reservedPaths {
                        if let value = previous.dataModel.value(at: path) {
                            fresh.dataModel.set(value, at: path)
                        }
                    }
                }
                if fresh.dataModel.value(at: "/terminals")?.array == nil {
                    fresh.dataModel.set(.array([]), at: "/terminals")
                }
                if fresh.dataModel.value(at: "/selected") == nil {
                    fresh.dataModel.set(.string(""), at: "/selected")
                }
                fresh.merge(create["components"]?.array ?? [])
                document = fresh
                continue
            }
            guard var current = document else {
                throw Failure(description: "This deck doesn't exist yet, so the first message must be createSurface.")
            }
            if let update = message["updateComponents"] {
                current.merge(update["components"]?.array ?? [])
            } else if let update = message["updateDataModel"] {
                let path = update["path"]?.string ?? "/"
                let value = update["value"]
                if path == "/" || path.isEmpty {
                    var replacement = value ?? .object([:])
                    if replacement.object == nil { replacement = .object([:]) }
                    for reserved in reservedPaths where value?.value(at: reserved) == nil {
                        if let kept = current.dataModel.value(at: reserved) {
                            replacement.set(kept, at: reserved)
                        }
                    }
                    current.dataModel = replacement
                } else {
                    current.dataModel.set(value == .null ? nil : value, at: path)
                }
            } else if message["deleteSurface"] != nil {
                throw Failure(description: "deleteSurface isn't applied to a deck; delete the deck instead.")
            } else {
                throw Failure(description: "Unknown message: \(message.compactJSON().prefix(100))")
            }
            document = current
        }
        guard let document else { throw Failure(description: "No messages.") }
        return document
    }

    /// Adds components, replacing any with the same id in place.
    private mutating func merge(_ list: [JSONValue]) {
        var index: [String: Int] = [:]
        for (position, component) in components.enumerated() {
            if let id = component["id"]?.string { index[id] = position }
        }
        for component in list {
            if let id = component["id"]?.string, let position = index[id] {
                components[position] = component
            } else {
                if let id = component["id"]?.string { index[id] = components.count }
                components.append(component)
            }
        }
    }

    /// Reads a deck file: a JSON array of A2UI messages, or a single message.
    static func parseMessages(_ data: Data) throws -> [JSONValue] {
        let value = try JSONDecoder().decode(JSONValue.self, from: data)
        if let array = value.array { return array }
        if value.object != nil { return [value] }
        throw Failure(description: "A deck must be a JSON array of A2UI messages.")
    }

    var createMessage: JSONValue {
        .object([
            "version": .string("1.0"),
            "createSurface": .object([
                "surfaceId": .string(surfaceId),
                "catalogId": .string(catalogId),
                "components": .array(components),
                "dataModel": dataModel,
            ]),
        ])
    }

    /// The deck as a file: one createSurface message, one component per line,
    /// so files stay readable and diff well.
    func fileContents() -> String {
        let lines = components.map { "      " + $0.compactJSON() }
        return """
        [
          {"version": "1.0", "createSurface": {
            "surfaceId": \(JSONValue.string(surfaceId).compactJSON()),
            "catalogId": \(JSONValue.string(catalogId).compactJSON()),
            "components": [
        \(lines.joined(separator: ",\n"))
            ],
            "dataModel": \(dataModel.compactJSON())
          }}
        ]

        """
    }
}
