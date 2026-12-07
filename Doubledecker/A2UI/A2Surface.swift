import Foundation
import Observation

/// A deck as the renderer sees it: components by id and the data model.
/// The daemon owns the deck; this mirrors it and is updated in place, so
/// views keep their identity when an agent changes the deck.
@MainActor
@Observable
final class A2Surface {
    private(set) var components: [String: JSONValue] = [:]
    private(set) var dataModel: JSONValue = .object([:])

    /// Values the user just changed (typing in a field), kept over incoming
    /// updates for a moment so an echo of an older value can't undo them.
    @ObservationIgnored private var recentEdits: [String: (value: JSONValue?, at: Date)] = [:]
    /// Called when an input changes the data model, to send it to the daemon.
    @ObservationIgnored var onEdit: ((String, JSONValue?) -> Void)?

    init(document: DeckDocument) {
        update(from: document)
    }

    func update(from document: DeckDocument) {
        let byId = document.componentsById
        if byId != components { components = byId }
        var model = document.dataModel
        let now = Date()
        recentEdits = recentEdits.filter { now.timeIntervalSince($0.value.at) < 2 }
        for (path, edit) in recentEdits {
            model.set(edit.value, at: path)
        }
        if model != dataModel { dataModel = model }
    }

    /// A local change from an action or an input. It shows straight away and
    /// goes to the daemon through `onEdit` (unless `send` is false).
    func setValue(_ value: JSONValue?, at path: String, send: Bool = true) {
        dataModel.set(value, at: path)
        recentEdits[path] = (value, Date())
        if send { onEdit?(path, value) }
    }

    // MARK: Data binding

    /// Turns a binding path into an absolute JSON Pointer. Paths that don't
    /// start with "/" are relative to the current template item.
    func absolutePath(_ path: String, scope: String) -> String {
        if path.hasPrefix("/") { return path }
        if path.isEmpty || path == "." { return scope }
        return scope + "/" + path
    }

    /// Resolves a dynamic value: a literal, `{"@path": …}` or `{"@call": …}`.
    func resolve(_ value: JSONValue?, scope: String) -> JSONValue? {
        guard let value else { return nil }
        if let path = value["@path"]?.string {
            return dataModel.value(at: absolutePath(path, scope: scope))
        }
        if let call = value["@call"]?.string {
            return callFunction(call, args: value["args"], scope: scope)
        }
        return value
    }

    /// Like `resolve`, but also resolves bindings nested inside literal
    /// objects and lists, e.g. an action's `data: {"title": {"@path": "title"}}`.
    func resolveDeep(_ value: JSONValue?, scope: String) -> JSONValue? {
        guard let value else { return nil }
        if value["@path"] != nil || value["@call"] != nil { return resolve(value, scope: scope) }
        switch value {
        case let .object(object): return .object(object.mapValues { resolveDeep($0, scope: scope) ?? .null })
        case let .array(array): return .array(array.map { resolveDeep($0, scope: scope) ?? .null })
        default: return value
        }
    }

    func string(_ value: JSONValue?, scope: String) -> String? {
        resolve(value, scope: scope)?.displayString
    }

    func number(_ value: JSONValue?, scope: String) -> Double? {
        switch resolve(value, scope: scope) {
        case let .number(number)?: number
        case let .string(string)?: Double(string)
        default: nil
        }
    }

    func bool(_ value: JSONValue?, scope: String) -> Bool {
        resolve(value, scope: scope)?.bool ?? false
    }

    func list(_ value: JSONValue?, scope: String) -> [JSONValue] {
        resolve(value, scope: scope)?.array ?? []
    }

    /// Writes an input's value through its binding.
    func write(_ value: JSONValue?, binding: JSONValue?, scope: String) {
        guard let path = binding?["@path"]?.string else { return }
        setValue(value, at: absolutePath(path, scope: scope))
    }

    // MARK: Functions

    private func callFunction(_ name: String, args: JSONValue?, scope: String) -> JSONValue? {
        func arg(_ key: String) -> JSONValue? { resolve(args?[key], scope: scope) }
        func num(_ key: String) -> Double? { number(args?[key], scope: scope) }

        switch name {
        case "formatString":
            guard let template = arg("value")?.string else { return nil }
            return .string(interpolate(template, scope: scope))
        case "formatNumber":
            guard let value = num("value") else { return nil }
            let formatter = NumberFormatter()
            formatter.numberStyle = .decimal
            formatter.usesGroupingSeparator = arg("grouping")?.bool ?? true
            if let decimals = num("decimals") {
                formatter.minimumFractionDigits = Int(decimals)
                formatter.maximumFractionDigits = Int(decimals)
            }
            return .string(formatter.string(from: NSNumber(value: value)) ?? "\(value)")
        case "formatCurrency":
            guard let value = num("value") else { return nil }
            let formatter = NumberFormatter()
            formatter.numberStyle = .currency
            formatter.currencyCode = arg("currency")?.string ?? "USD"
            formatter.usesGroupingSeparator = arg("grouping")?.bool ?? true
            if let decimals = num("decimals") {
                formatter.minimumFractionDigits = Int(decimals)
                formatter.maximumFractionDigits = Int(decimals)
            }
            return .string(formatter.string(from: NSNumber(value: value)) ?? "\(value)")
        case "formatDate":
            guard let date = A2Dates.parse(arg("value")) else { return nil }
            let formatter = DateFormatter()
            formatter.dateFormat = arg("format")?.string ?? "d MMM yyyy, HH:mm"
            return .string(formatter.string(from: date))
        case "relativeTime":
            guard let date = A2Dates.parse(arg("value")) else { return nil }
            return .string(A2Dates.relative(date))
        case "pluralize":
            let count = num("value") ?? 0
            let key = count == 0 && args?["zero"] != nil ? "zero" : count == 1 ? "one" : "other"
            return arg(key) ?? arg("other")
        case "count":
            return .number(Double(arg("value")?.array?.count ?? 0))
        case "equals":
            return .bool(arg("a") == arg("b"))
        case "and":
            return .bool((args?["values"]?.array ?? []).allSatisfy { resolve($0, scope: scope)?.bool == true })
        case "or":
            return .bool((args?["values"]?.array ?? []).contains { resolve($0, scope: scope)?.bool == true })
        case "not":
            return .bool(!(arg("value")?.bool ?? false))
        case "required":
            switch arg("value") {
            case nil, .null?: return .bool(false)
            case let .string(string)?: return .bool(!string.isEmpty)
            case let .array(array)?: return .bool(!array.isEmpty)
            default: return .bool(true)
            }
        case "regex":
            guard let text = arg("value")?.string, let pattern = arg("pattern")?.string else { return .bool(false) }
            return .bool(text.range(of: pattern, options: .regularExpression) != nil)
        case "length":
            let length = Double(arg("value")?.string?.count ?? 0)
            return .bool(length >= (num("min") ?? 0) && length <= (num("max") ?? .infinity))
        case "numeric":
            guard let value = num("value") else { return .bool(false) }
            return .bool(value >= (num("min") ?? -.infinity) && value <= (num("max") ?? .infinity))
        case "email":
            let text = arg("value")?.string ?? ""
            return .bool(text.range(of: #"^[^@\s]+@[^@\s]+\.[^@\s]+$"#, options: .regularExpression) != nil)
        case "@index":
            let index = scope.split(separator: "/").last.flatMap { Double($0) } ?? 0
            return .number(index + (num("offset") ?? 0))
        default:
            return .string("⚠︎ \(name)")
        }
    }

    /// Replaces `${/path}` and `${relative}` with values from the data model.
    private func interpolate(_ template: String, scope: String) -> String {
        var result = ""
        var rest = Substring(template)
        while let start = rest.range(of: "${") {
            result += rest[..<start.lowerBound]
            guard let end = rest[start.upperBound...].firstIndex(of: "}") else {
                rest = rest[start.lowerBound...]
                break
            }
            let path = String(rest[start.upperBound ..< end])
            result += dataModel.value(at: absolutePath(path, scope: scope))?.displayString ?? ""
            rest = rest[rest.index(after: end)...]
        }
        return result + rest
    }
}

enum A2Dates {
    nonisolated(unsafe) private static let iso: ISO8601DateFormatter = {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return formatter
    }()

    nonisolated(unsafe) private static let isoPlain = ISO8601DateFormatter()

    nonisolated(unsafe) private static let day: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(identifier: "UTC")
        formatter.dateFormat = "yyyy-MM-dd"
        return formatter
    }()

    /// ISO 8601 (with or without time) or milliseconds since 1970.
    static func parse(_ value: JSONValue?) -> Date? {
        switch value {
        case let .number(milliseconds)?:
            return Date(timeIntervalSince1970: milliseconds / 1000)
        case let .string(text)?:
            return iso.date(from: text) ?? isoPlain.date(from: text) ?? day.date(from: text)
        default:
            return nil
        }
    }

    static func relative(_ date: Date) -> String {
        let formatter = RelativeDateTimeFormatter()
        formatter.unitsStyle = .full
        return formatter.localizedString(for: date, relativeTo: Date())
    }
}
