#if canImport(AppKit)
    import AppKit
#endif
import Foundation

struct Problem: Codable, Sendable, Hashable, CustomStringConvertible {
    enum Severity: String, Codable, Sendable {
        case error, warning
    }

    var severity: Severity
    /// Where it is, e.g. `components[rows].children.componentId`.
    var location: String
    var message: String

    init(_ severity: Severity, _ location: String, _ message: String) {
        self.severity = severity
        self.location = location
        self.message = message
    }

    var description: String {
        "\(severity.rawValue): \(location): \(message)"
    }
}

extension [Problem] {
    var hasErrors: Bool { contains { $0.severity == .error } }
}

/// Checks A2UI messages against Doubledecker's catalog before they're applied.
enum DeckValidator {
    struct Result {
        var document: DeckDocument?
        var problems: [Problem]
    }

    /// Validates messages and, if there are no errors, returns the deck they
    /// produce when applied to `existing`.
    static func check(_ messages: [JSONValue], applyingTo existing: DeckDocument?) -> Result {
        var problems: [Problem] = []
        if messages.isEmpty {
            problems.append(Problem(.error, "messages", "no messages"))
        }
        var hasCreate = existing != nil
        for (index, message) in messages.enumerated() {
            let where_ = "messages[\(index)]"
            guard let object = message.object else {
                problems.append(Problem(.error, where_, "a message must be an object"))
                continue
            }
            if let version = object["version"], version.string != "1.0" {
                problems.append(Problem(.error, "\(where_).version", "must be \"1.0\""))
            }
            let kinds = ["createSurface", "updateComponents", "updateDataModel", "deleteSurface"].filter { object[$0] != nil }
            let others = object.keys.filter { $0 != "version" && !kinds.contains($0) }
            if kinds.count != 1 {
                problems.append(Problem(.error, where_, "a message has exactly one of createSurface, updateComponents, updateDataModel"
                        + (others.isEmpty ? "" : " (found \(others.sorted().joined(separator: ", ")))")))
                continue
            }
            for key in others {
                problems.append(Problem(.error, "\(where_).\(key)", "unknown key"))
            }
            let body = object[kinds[0]]!
            switch kinds[0] {
            case "createSurface":
                hasCreate = true
                if body["surfaceId"]?.string == nil {
                    problems.append(Problem(.error, "\(where_).createSurface.surfaceId", "required"))
                }
                if let catalog = body["catalogId"]?.string, !catalog.hasPrefix("coops.doubledecker:"),
                   !catalog.contains("a2ui.org") {
                    problems.append(Problem(.warning, "\(where_).createSurface.catalogId", "Doubledecker draws its own catalog (\(DeckDocument.defaultCatalogId)) whatever this says"))
                }
                if let model = body["dataModel"], model.object == nil {
                    problems.append(Problem(.error, "\(where_).createSurface.dataModel", "must be an object"))
                }
                guard let components = body["components"]?.array, !components.isEmpty else {
                    problems.append(Problem(.error, "\(where_).createSurface.components", "a deck needs components, including one with id \"root\""))
                    continue
                }
                problems += checkComponents(components)
            case "updateComponents":
                if !hasCreate {
                    problems.append(Problem(.error, where_, "this deck doesn't exist yet: start with createSurface"))
                }
                guard let components = body["components"]?.array else {
                    problems.append(Problem(.error, "\(where_).updateComponents.components", "required"))
                    continue
                }
                problems += checkComponents(components)
            case "updateDataModel":
                if !hasCreate {
                    problems.append(Problem(.error, where_, "this deck doesn't exist yet: start with createSurface"))
                }
                if let path = body["path"], path.string == nil || !(path.string!.isEmpty || path.string!.hasPrefix("/")) {
                    problems.append(Problem(.error, "\(where_).updateDataModel.path", "must be a JSON Pointer starting with /"))
                }
                if body.object?.keys.contains("value") != true {
                    problems.append(Problem(.error, "\(where_).updateDataModel.value", "required (null deletes)"))
                }
            default:
                problems.append(Problem(.error, where_, "deleteSurface isn't used for decks: delete the deck instead"))
            }
        }
        // Component errors don't stop the whole-deck checks, so one pass
        // reports everything; malformed messages do.
        let shapeErrors = problems.contains { $0.severity == .error && !$0.location.hasPrefix("components[") }
        if shapeErrors {
            return Result(document: nil, problems: problems)
        }
        do {
            let document = try DeckDocument.applying(messages, to: existing)
            problems += checkDocument(document)
            return Result(document: problems.hasErrors ? nil : document, problems: problems)
        } catch {
            problems.append(Problem(.error, "messages", "\(error)"))
            return Result(document: nil, problems: problems)
        }
    }

    // MARK: Components

    static func checkComponents(_ components: [JSONValue]) -> [Problem] {
        var problems: [Problem] = []
        var seen = Set<String>()
        for (index, component) in components.enumerated() {
            guard let object = component.object else {
                problems.append(Problem(.error, "components[\(index)]", "a component must be an object"))
                continue
            }
            guard let id = object["id"]?.string, !id.isEmpty else {
                problems.append(Problem(.error, "components[\(index)]", "missing id"))
                continue
            }
            let where_ = "components[\(id)]"
            if !seen.insert(id).inserted {
                problems.append(Problem(.error, where_, "the id \"\(id)\" is used twice"))
            }
            guard let name = object["component"]?.string else {
                problems.append(Problem(.error, "\(where_).component", "missing component type"))
                continue
            }
            guard let spec = Catalog.componentsByName[name] else {
                problems.append(Problem(.error, "\(where_).component", "unknown component \"\(name)\"\(suggestion(name, Catalog.components.map(\.name)))"))
                continue
            }
            let props = Dictionary(uniqueKeysWithValues: (Catalog.commonProps + spec.props).map { ($0.name, $0) })
            for key in object.keys.sorted() where key != "component" {
                guard let prop = props[key] else {
                    problems.append(Problem(.error, "\(where_).\(key)", "\(name) has no property \"\(key)\"\(suggestion(key, Array(props.keys)))"))
                    continue
                }
                problems += checkValue(object[key]!, prop.kind, location: "\(where_).\(key)", propName: key)
            }
            for prop in spec.props where prop.required && object[prop.name] == nil {
                problems.append(Problem(.error, "\(where_).\(prop.name)", "required by \(name)"))
            }
            if name == "Avatar", object["name"] == nil, object["url"] == nil {
                problems.append(Problem(.error, where_, "an Avatar needs a name or a url"))
            }
        }
        return problems
    }

    static func checkValue(_ value: JSONValue, _ kind: Catalog.Kind, location: String, propName: String = "") -> [Problem] {
        func error(_ message: String) -> [Problem] { [Problem(.error, location, message)] }

        if case let .binding(inner) = kind {
            if value["@path"] == nil {
                return error("must be a binding like {\"@path\": \"/form/name\"} so the control can write to it")
            }
            return checkValue(value, inner, location: location)
        }

        // Bound and computed values are allowed wherever a dynamic value is.
        switch kind {
        case .dynamicString, .dynamicNumber, .dynamicBool, .dynamicStringList, .dynamicList, .dynamicAny:
            if let path = value["@path"] {
                guard path.string != nil, value.object?.count == 1 else {
                    return error("a binding is exactly {\"@path\": \"/a/b\"} (or a relative path inside a template)")
                }
                return []
            }
            if value["@call"] != nil {
                return checkCall(value, location: location)
            }
        default:
            break
        }

        switch kind {
        case .dynamicString:
            if propName == "tone", let tone = value.string, !Catalog.tones.contains(tone) {
                return error("tone must be one of \(Catalog.tones.joined(separator: ", "))")
            }
            if value.string != nil || value.number != nil || value.bool != nil { return [] }
            return error("must be a string, {\"@path\"} or {\"@call\"}")
        case .dynamicNumber:
            return value.number != nil ? [] : error("must be a number, {\"@path\"} or {\"@call\"}")
        case .dynamicBool:
            return value.bool != nil ? [] : error("must be true/false, {\"@path\"} or {\"@call\"}")
        case .dynamicStringList:
            guard let array = value.array, array.allSatisfy({ $0.string != nil }) else {
                return error("must be a list of strings or {\"@path\"}")
            }
            return []
        case .dynamicList:
            return value.array != nil ? [] : error("must be a list or a binding like {\"@path\": \"/rows\"}")
        case .dynamicAny, .json:
            return []
        case .binding:
            return []
        case .literalString:
            return value.string != nil ? [] : error("must be a string")
        case .number:
            return value.number != nil ? [] : error("must be a number")
        case .integer:
            guard let number = value.number, number.rounded() == number else { return error("must be a whole number") }
            return []
        case .bool:
            return value.bool != nil ? [] : error("must be true or false")
        case let .oneOf(options):
            guard let string = value.string, options.contains(string) else {
                return error("must be one of \(options.joined(separator: ", "))")
            }
            return []
        case .child:
            return value.string != nil ? [] : error("must be a component id")
        case .childList:
            if let array = value.array {
                return array.allSatisfy { $0.string != nil } ? [] : error("must be a list of component ids")
            }
            guard let object = value.object, object["path"]?.string != nil, object["componentId"]?.string != nil,
                  object.count == 2
            else {
                return error("must be a list of component ids, or a template {\"path\": \"/items\", \"componentId\": \"itemTemplate\"}")
            }
            return []
        case .action:
            return checkAction(value, location: location)
        case .tabs:
            guard let tabs = value.array, !tabs.isEmpty else { return error("must be a non-empty list of {\"title\", \"child\"}") }
            return tabs.enumerated().flatMap { index, tab -> [Problem] in
                let where_ = "\(location)[\(index)]"
                guard tab["child"]?.string != nil, let title = tab["title"] else {
                    return [Problem(.error, where_, "each tab needs a title and a child")]
                }
                return checkValue(title, .dynamicString, location: "\(where_).title")
            }
        case .options:
            guard let options = value.array, !options.isEmpty else { return error("must be a non-empty list of {\"label\", \"value\"}") }
            return options.enumerated().flatMap { index, option -> [Problem] in
                let where_ = "\(location)[\(index)]"
                guard option["value"]?.string != nil, let label = option["label"] else {
                    return [Problem(.error, where_, "each option needs a label and a string value")]
                }
                return checkValue(label, .dynamicString, location: "\(where_).label")
            }
        case .tableColumns:
            guard let columns = value.array, !columns.isEmpty else { return error("must be a non-empty list of columns") }
            return columns.enumerated().flatMap { index, column -> [Problem] in
                let where_ = "\(location)[\(index)]"
                guard let object = column.object else { return [Problem(.error, where_, "a column must be an object")] }
                var problems: [Problem] = []
                if object["title"]?.string == nil {
                    problems.append(Problem(.error, "\(where_).title", "required"))
                }
                switch (object["value"], object["componentId"]) {
                case (nil, nil), (.some, .some):
                    problems.append(Problem(.error, where_, "give either value (a DynamicString relative to the row) or componentId"))
                case let (value?, nil):
                    problems += checkValue(value, .dynamicString, location: "\(where_).value")
                default:
                    break
                }
                for key in object.keys where !["title", "value", "componentId", "width"].contains(key) {
                    problems.append(Problem(.error, "\(where_).\(key)", "unknown column property"))
                }
                return problems
            }
        case .vegaLite:
            return VegaLite.parse(value, location: location).problems
        case .icon:
            guard let name = value.string else { return error("must be an icon name") }
            if Catalog.iconSymbols[name] != nil { return [] }
            #if canImport(AppKit)
                if NSImage(systemSymbolName: name, accessibilityDescription: nil) != nil { return [] }
            #endif
            return error("\"\(name)\" is neither an A2UI icon name nor an SF Symbol")
        }
    }

    static func checkCall(_ value: JSONValue, location: String) -> [Problem] {
        guard let name = value["@call"]?.string else {
            return [Problem(.error, location, "@call must be a function name")]
        }
        guard let function = Catalog.functionsByName[name] else {
            return [Problem(.error, location, "unknown function \"\(name)\"\(suggestion(name, Catalog.functions.map(\.name)))")]
        }
        var problems: [Problem] = []
        for key in (value.object ?? [:]).keys where !["@call", "args", "catalogId"].contains(key) {
            problems.append(Problem(.error, "\(location).\(key)", "a function call has only @call and args"))
        }
        let args = value["args"]?.object ?? [:]
        let specs = Dictionary(uniqueKeysWithValues: function.args.map { ($0.name, $0) })
        for (key, argument) in args.sorted(by: { $0.key < $1.key }) {
            guard let spec = specs[key] else {
                problems.append(Problem(.error, "\(location).args.\(key)", "\(name) has no argument \"\(key)\""))
                continue
            }
            problems += checkValue(argument, spec.kind, location: "\(location).args.\(key)")
        }
        for spec in function.args where spec.required && args[spec.name] == nil {
            problems.append(Problem(.error, "\(location).args.\(spec.name)", "required by \(name)"))
        }
        return problems
    }

    static func checkAction(_ value: JSONValue, location: String) -> [Problem] {
        if let call = value["functionCall"] {
            return checkCall(call, location: "\(location).functionCall")
        }
        guard let event = value["event"]?.object, value.object?.count == 1 else {
            return [Problem(.error, location, "an action is {\"event\": {\"name\": …, \"context\": {…}}} or {\"functionCall\": …}")]
        }
        guard let name = event["name"]?.string else {
            return [Problem(.error, "\(location).event.name", "required")]
        }
        var problems: [Problem] = []
        let context = event["context"]?.object ?? [:]
        guard let spec = Catalog.actionsByName[name] else {
            problems.append(Problem(.warning, "\(location).event.name", "\"\(name)\" isn't a built-in action; it will only show a notice\(suggestion(name, Catalog.actions.map(\.name)))"))
            return problems
        }
        let specs = Dictionary(uniqueKeysWithValues: spec.context.map { ($0.name, $0) })
        for (key, argument) in context.sorted(by: { $0.key < $1.key }) {
            guard let argSpec = specs[key] else {
                problems.append(Problem(.warning, "\(location).event.context.\(key)", "\(name) doesn't use \"\(key)\""))
                continue
            }
            problems += checkValue(argument, argSpec.kind, location: "\(location).event.context.\(key)")
        }
        for argSpec in spec.context where argSpec.required && context[argSpec.name] == nil {
            problems.append(Problem(.error, "\(location).event.context.\(argSpec.name)", "required by \(name)"))
        }
        for key in event.keys where !["name", "context", "userMessage"].contains(key) {
            problems.append(Problem(.error, "\(location).event.\(key)", "unknown key"))
        }
        return problems
    }

    // MARK: The whole deck

    /// Checks references between components: root, children, templates,
    /// cycles, and components nothing shows.
    static func checkDocument(_ document: DeckDocument) -> [Problem] {
        var problems: [Problem] = []
        let byId = document.componentsById
        guard byId["root"] != nil else {
            return [Problem(.error, "components", "no component has the id \"root\"")]
        }

        func references(_ component: JSONValue) -> [(key: String, id: String)] {
            // Unknown types still get their child/children followed.
            let fallback = [Catalog.prop("child", .child, ""), Catalog.prop("children", .childList, "")]
            let props = component["component"]?.string.flatMap { Catalog.componentsByName[$0]?.props } ?? fallback
            var refs: [(String, String)] = []
            for prop in props {
                guard let value = component[prop.name] else { continue }
                switch prop.kind {
                case .child:
                    if let id = value.string { refs.append((prop.name, id)) }
                case .childList:
                    if let ids = value.array {
                        refs += ids.compactMap(\.string).map { (prop.name, $0) }
                    } else if let id = value["componentId"]?.string {
                        refs.append(("\(prop.name).componentId", id))
                    }
                case .tabs:
                    refs += (value.array ?? []).compactMap { $0["child"]?.string }.map { (prop.name, $0) }
                case .tableColumns:
                    refs += (value.array ?? []).compactMap { $0["componentId"]?.string }.map { (prop.name, $0) }
                default:
                    break
                }
            }
            return refs
        }

        for component in document.components {
            guard let id = component["id"]?.string else { continue }
            for ref in references(component) where byId[ref.id] == nil {
                problems.append(Problem(.error, "components[\(id)].\(ref.key)", "refers to \"\(ref.id)\", which doesn't exist"))
            }
        }

        // Cycles would make the renderer recurse forever.
        var state: [String: Int] = [:] // 1 visiting, 2 done
        var reachable = Set<String>()
        func visit(_ id: String, _ trail: [String]) {
            if state[id] == 2 { return }
            if state[id] == 1 {
                let loop = (trail.drop { $0 != id } + [id]).joined(separator: " → ")
                problems.append(Problem(.error, "components[\(id)]", "contains itself: \(loop)"))
                return
            }
            guard let component = byId[id] else { return }
            state[id] = 1
            reachable.insert(id)
            for ref in references(component) {
                visit(ref.id, trail + [id])
            }
            state[id] = 2
        }
        visit("root", [])

        for component in document.components {
            if let id = component["id"]?.string, !reachable.contains(id) {
                problems.append(Problem(.warning, "components[\(id)]", "nothing shows this component"))
            }
        }

        // Absolute bindings that point nowhere are usually typos.
        let model = document.dataModel
        for component in document.components {
            guard let id = component["id"]?.string else { continue }
            for path in absolutePaths(in: component) where model.value(at: path) == nil
                && !(DeckDocument.reservedPaths + DeckDocument.livePaths).contains(where: { path == $0 || path.hasPrefix($0 + "/") }) {
                problems.append(Problem(.warning, "components[\(id)]", "\(path) isn't in the data model (yet)"))
            }
        }
        return problems
    }

    private static func absolutePaths(in value: JSONValue) -> [String] {
        switch value {
        case let .object(object):
            var paths: [String] = []
            if let path = object["@path"]?.string, path.hasPrefix("/") { paths.append(path) }
            if object["componentId"] != nil, let path = object["path"]?.string, path.hasPrefix("/") { paths.append(path) }
            for (key, child) in object where key != "spec" {
                paths += absolutePaths(in: child)
            }
            return paths
        case let .array(array):
            return array.flatMap(absolutePaths(in:))
        default:
            return []
        }
    }

    /// " (did you mean …?)" for near misses.
    static func suggestion(_ word: String, _ candidates: [String]) -> String {
        let lower = word.lowercased()
        let best = candidates.map { ($0, distance(lower, $0.lowercased())) }.min { $0.1 < $1.1 }
        guard let best, best.1 <= max(2, word.count / 3) else { return "" }
        return " (did you mean \"\(best.0)\"?)"
    }

    private static func distance(_ a: String, _ b: String) -> Int {
        let a = Array(a), b = Array(b)
        if a.isEmpty { return b.count }
        if b.isEmpty { return a.count }
        var previous = Array(0 ... b.count)
        for i in 1 ... a.count {
            var current = [i] + Array(repeating: 0, count: b.count)
            for j in 1 ... b.count {
                current[j] = min(previous[j] + 1, current[j - 1] + 1, previous[j - 1] + (a[i - 1] == b[j - 1] ? 0 : 1))
            }
            previous = current
        }
        return previous[b.count]
    }
}
