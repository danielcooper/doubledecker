import Foundation

/// A JSON Schema for Doubledecker's components, generated from the catalog
/// (`ddeck schema`). It checks shapes only; `ddeck check` does the rest
/// (references, cycles, Vega-Lite, actions).
enum CatalogSchema {
    static func make() -> JSONValue {
        let common = "https://a2ui.org/specification/v1_0/common_types.json#/$defs/"
        func ref(_ name: String) -> JSONValue { .object(["$ref": .string(common + name)]) }

        func schema(_ kind: Catalog.Kind) -> JSONValue {
            switch kind {
            case .dynamicString: ref("DynamicString")
            case .dynamicNumber: ref("DynamicNumber")
            case .dynamicBool: ref("DynamicBoolean")
            case .dynamicStringList: ref("DynamicStringList")
            case .dynamicList, .dynamicAny: ref("DynamicValue")
            case .binding: ref("DataBinding")
            case .literalString, .icon: .object(["type": "string"])
            case .number: .object(["type": "number"])
            case .integer: .object(["type": "integer"])
            case .bool: .object(["type": "boolean"])
            case let .oneOf(options): .object(["enum": .array(options.map(JSONValue.string))])
            case .child: ref("ComponentId")
            case .childList: ref("ChildList")
            case .action: ref("Action")
            case .tabs, .options, .tableColumns: .object(["type": "array", "items": .object(["type": "object"])])
            case .vegaLite: .object(["type": "object", "description": "Vega-Lite (Doubledecker subset)"])
            case .json: .object([:])
            }
        }

        let components: [JSONValue] = Catalog.components.map { component in
            var properties: [String: JSONValue] = ["component": .object(["const": .string(component.name)])]
            for prop in Catalog.commonProps + component.props {
                var property = schema(prop.kind)
                if case var .object(object) = property {
                    object["description"] = .string(prop.doc)
                    property = .object(object)
                }
                properties[prop.name] = property
            }
            let required = ["id", "component"] + component.props.filter(\.required).map(\.name)
            return .object([
                "type": "object",
                "description": .string(component.doc),
                "properties": .object(properties),
                "required": .array(required.map(JSONValue.string)),
                "additionalProperties": false,
            ])
        }

        return .object([
            "$schema": "https://json-schema.org/draft/2020-12/schema",
            "$id": .string("https://doubledecker.local/catalog/\(DeckDocument.defaultCatalogId)"),
            "title": "Doubledecker component",
            "oneOf": .array(components),
        ])
    }
}

extension JSONValue: ExpressibleByStringLiteral, ExpressibleByBooleanLiteral {
    init(stringLiteral value: String) { self = .string(value) }
    init(booleanLiteral value: Bool) { self = .bool(value) }
}
