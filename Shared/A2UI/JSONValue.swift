import Foundation

/// Any JSON value. A2UI components and data models are kept in this form.
enum JSONValue: Codable, Hashable, Sendable {
    case null
    case bool(Bool)
    case number(Double)
    case string(String)
    case array([JSONValue])
    case object([String: JSONValue])

    init(from decoder: any Decoder) throws {
        let container = try decoder.singleValueContainer()
        if container.decodeNil() {
            self = .null
        } else if let value = try? container.decode(Bool.self) {
            self = .bool(value)
        } else if let value = try? container.decode(Double.self) {
            self = .number(value)
        } else if let value = try? container.decode(String.self) {
            self = .string(value)
        } else if let value = try? container.decode([JSONValue].self) {
            self = .array(value)
        } else {
            self = .object(try container.decode([String: JSONValue].self))
        }
    }

    func encode(to encoder: any Encoder) throws {
        var container = encoder.singleValueContainer()
        switch self {
        case .null: try container.encodeNil()
        case let .bool(value): try container.encode(value)
        case let .number(value): try container.encode(value)
        case let .string(value): try container.encode(value)
        case let .array(value): try container.encode(value)
        case let .object(value): try container.encode(value)
        }
    }

    subscript(key: String) -> JSONValue? {
        if case let .object(object) = self { object[key] } else { nil }
    }

    var string: String? {
        if case let .string(value) = self { value } else { nil }
    }

    var number: Double? {
        if case let .number(value) = self { value } else { nil }
    }

    var bool: Bool? {
        if case let .bool(value) = self { value } else { nil }
    }

    var array: [JSONValue]? {
        if case let .array(value) = self { value } else { nil }
    }

    var object: [String: JSONValue]? {
        if case let .object(value) = self { value } else { nil }
    }

    /// The value as text, for showing in a Text component.
    var displayString: String {
        switch self {
        case .null: ""
        case let .bool(value): value ? "true" : "false"
        case let .number(value):
            value.rounded() == value && abs(value) < 1e15 ? String(Int64(value)) : String(value)
        case let .string(value): value
        case .array, .object: compactJSON()
        }
    }

    // MARK: JSON Pointer (RFC 6901)

    static func tokens(_ pointer: String) -> [String] {
        pointer.split(separator: "/", omittingEmptySubsequences: true).map {
            $0.replacingOccurrences(of: "~1", with: "/").replacingOccurrences(of: "~0", with: "~")
        }
    }

    func value(at pointer: String) -> JSONValue? {
        var current: JSONValue? = self
        for token in Self.tokens(pointer) {
            switch current {
            case let .object(object)?: current = object[token]
            case let .array(array)?:
                guard let index = Int(token), array.indices.contains(index) else { return nil }
                current = array[index]
            default: return nil
            }
        }
        return current
    }

    /// Sets the value at `pointer`, creating objects along the way. A nil
    /// value removes the key or array element.
    mutating func set(_ value: JSONValue?, at pointer: String) {
        self = Self.setting(self, tokens: Self.tokens(pointer)[...], to: value)
    }

    private static func setting(_ root: JSONValue, tokens: ArraySlice<String>, to value: JSONValue?) -> JSONValue {
        guard let key = tokens.first else { return value ?? .null }
        let rest = tokens.dropFirst()
        switch root {
        case var .array(array):
            if key == "-", let value {
                array.append(setting(.null, tokens: rest, to: value))
            } else if let index = Int(key), array.indices.contains(index) {
                if rest.isEmpty, value == nil {
                    array.remove(at: index)
                } else {
                    array[index] = setting(array[index], tokens: rest, to: value)
                }
            } else if let index = Int(key), index == array.count, let value {
                array.append(setting(.null, tokens: rest, to: value))
            }
            return .array(array)
        case var .object(object):
            if rest.isEmpty, value == nil {
                object[key] = nil
            } else {
                object[key] = setting(object[key] ?? .null, tokens: rest, to: value)
            }
            return .object(object)
        default:
            if rest.isEmpty, value == nil { return .object([:]) }
            return .object([key: setting(.null, tokens: rest, to: value)])
        }
    }

    // MARK: Writing

    /// One-line JSON with `id` and `component` first, the rest sorted, so
    /// saved deck files stay readable and diff well.
    func compactJSON() -> String {
        switch self {
        case .null, .bool, .number, .string:
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.withoutEscapingSlashes]
            return (try? encoder.encode(self)).map { String(decoding: $0, as: UTF8.self) } ?? "null"
        case let .array(array):
            return "[" + array.map { $0.compactJSON() }.joined(separator: ", ") + "]"
        case let .object(object):
            let first = ["version", "id", "component"].filter { object[$0] != nil }
            let keys = first + object.keys.filter { !first.contains($0) }.sorted()
            return "{" + keys.map { key in
                JSONValue.string(key).compactJSON() + ": " + object[key]!.compactJSON()
            }.joined(separator: ", ") + "}"
        }
    }
}
