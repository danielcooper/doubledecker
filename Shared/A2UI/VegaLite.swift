import Foundation

/// The subset of Vega-Lite that Doubledecker draws with Swift Charts.
/// `VegaLite.parse` is shared by the validator (which reports problems) and
/// the renderer (which draws the model).
enum VegaLite {
    enum MarkType: String, Sendable, CaseIterable {
        case line, area, bar, point, circle, square, rule, rect, arc, text, tick
    }

    enum FieldType: String, Sendable {
        case quantitative, temporal, nominal, ordinal
    }

    enum Channel: String, Sendable, CaseIterable {
        case x, y, color, theta, size, xOffset, text
    }

    enum Aggregate: String, Sendable, CaseIterable {
        case count, sum, mean, average, median, min, max
    }

    enum TimeUnit: String, Sendable, CaseIterable {
        case year, quarter, month, week, date, day, hours, minutes
        case yearmonth, yearmonthdate, yearweek, monthdate, yearquarter
    }

    struct Mark: Sendable {
        var type: MarkType
        var interpolate: String?
        var point = false
        var opacity: Double?
        var color: String?
        var innerRadius: Double?
        var cornerRadius: Double?
        var strokeWidth: Double?
    }

    struct Encoding: Sendable {
        var field: String?
        var type: FieldType?
        var aggregate: Aggregate?
        var timeUnit: TimeUnit?
        var title: String?
        /// A constant position, e.g. a threshold rule: `{"datum": 100}`.
        var datum: JSONValue?
        /// A constant visual value, e.g. `{"value": "red"}`.
        var value: JSONValue?
        var axisHidden = false
        var legendHidden = false
        var domain: [Double]?
        var stackNormalized = false
        var format: String?

        /// The label used for the axis, legend and accessibility.
        var label: String {
            if let title { return title }
            if let field { return aggregate.map { "\($0.rawValue)(\(field))" } ?? field }
            return aggregate?.rawValue ?? ""
        }
    }

    struct Layer: Sendable {
        var mark: Mark
        var encoding: [Channel: Encoding]
    }

    struct Chart: Sendable {
        var title: String?
        var height: Double?
        var layers: [Layer]
        var inlineData: [JSONValue]?
    }

    static let ignoredTopLevel: Set<String> = ["$schema", "description", "name", "width", "autosize", "background", "padding", "config", "usermeta"]
    static let unsupportedTopLevel: [String: String] = [
        "transform": "transforms aren't supported: compute the values before writing them to the data model",
        "params": "params and selections aren't supported",
        "selection": "selections aren't supported",
        "facet": "facets aren't supported: use one Chart per facet in a Grid",
        "hconcat": "concatenation isn't supported: use several Charts in a Row",
        "vconcat": "concatenation isn't supported: use several Charts in a Column",
        "concat": "concatenation isn't supported: use several Charts in a Grid",
        "repeat": "repeat isn't supported: use several Charts",
        "spec": "facet/repeat specs aren't supported",
        "projection": "map projections aren't supported",
        "resolve": "resolve isn't supported",
    ]

    private static let markProps: Set<String> = ["type", "interpolate", "point", "opacity", "color", "fill", "stroke", "innerRadius", "outerRadius", "cornerRadius", "cornerRadiusEnd", "strokeWidth", "size", "filled", "tooltip", "line", "thickness", "orient"]
    private static let encodingProps: Set<String> = ["field", "type", "aggregate", "timeUnit", "title", "axis", "legend", "scale", "stack", "sort", "datum", "value", "format", "bin"]

    struct Result {
        var chart: Chart?
        var problems: [Problem] = []
    }

    static func parse(_ spec: JSONValue, location: String) -> Result {
        var result = Result()
        func error(_ at: String, _ message: String) {
            result.problems.append(Problem(.error, at, message))
        }
        func warning(_ at: String, _ message: String) {
            result.problems.append(Problem(.warning, at, message))
        }

        guard let top = spec.object else {
            error(location, "spec must be a Vega-Lite object")
            return result
        }
        for key in top.keys.sorted() {
            if let reason = unsupportedTopLevel[key] {
                error("\(location).\(key)", reason)
            } else if !ignoredTopLevel.contains(key), !["mark", "encoding", "layer", "data", "title", "height"].contains(key) {
                warning("\(location).\(key)", "not part of Doubledecker's Vega-Lite subset; ignored")
            }
        }

        var chart = Chart(layers: [])
        switch top["title"] {
        case let .string(title)?: chart.title = title
        case let .object(object)?: chart.title = object["text"]?.string
        default: break
        }
        chart.height = top["height"]?.number

        if let data = top["data"] {
            if let values = data["values"]?.array {
                chart.inlineData = values
            } else if data["url"] != nil {
                error("\(location).data.url", "data URLs aren't supported: put the rows in the data model and bind them with the Chart's `data`")
            } else if data["name"] == nil {
                warning("\(location).data", "only data.values is used; bind rows with the Chart's `data` instead")
            }
        }

        let sharedEncoding = top["encoding"]
        if let layers = top["layer"]?.array {
            if top["mark"] != nil {
                error("\(location).mark", "a spec has either mark or layer, not both")
            }
            for (index, layerSpec) in layers.enumerated() {
                let where_ = "\(location).layer[\(index)]"
                for key in (layerSpec.object ?? [:]).keys where !["mark", "encoding", "data", "description", "name", "title"].contains(key) {
                    if let reason = unsupportedTopLevel[key] { error("\(where_).\(key)", reason) }
                }
                if layerSpec["layer"] != nil {
                    error("\(where_).layer", "nested layers aren't supported")
                    continue
                }
                if layerSpec["data"] != nil {
                    warning("\(where_).data", "layers share the chart's data; per-layer data is ignored")
                }
                if let layer = parseLayer(mark: layerSpec["mark"], encoding: merged(sharedEncoding, layerSpec["encoding"]),
                                          location: where_, error: error, warning: warning) {
                    chart.layers.append(layer)
                }
            }
            if layers.isEmpty { error("\(location).layer", "layer is empty") }
        } else if let layer = parseLayer(mark: top["mark"], encoding: sharedEncoding, location: location, error: error, warning: warning) {
            chart.layers.append(layer)
        }

        if !result.problems.contains(where: { $0.severity == .error }) {
            result.chart = chart
        }
        return result
    }

    private static func merged(_ base: JSONValue?, _ overlay: JSONValue?) -> JSONValue? {
        guard var object = base?.object else { return overlay }
        for (key, value) in overlay?.object ?? [:] { object[key] = value }
        return .object(object)
    }

    private static func parseLayer(
        mark markSpec: JSONValue?, encoding encodingSpec: JSONValue?, location: String,
        error: (String, String) -> Void, warning: (String, String) -> Void
    ) -> Layer? {
        guard let markSpec else {
            error("\(location).mark", "missing mark")
            return nil
        }
        let markName = markSpec.string ?? markSpec["type"]?.string ?? ""
        guard let type = MarkType(rawValue: markName) else {
            error("\(location).mark", "mark \"\(markName)\" isn't supported; use one of \(MarkType.allCases.map(\.rawValue).joined(separator: ", "))")
            return nil
        }
        var mark = Mark(type: type)
        if let object = markSpec.object {
            for key in object.keys.sorted() where !markProps.contains(key) {
                warning("\(location).mark.\(key)", "ignored")
            }
            mark.interpolate = object["interpolate"]?.string
            mark.point = object["point"]?.bool ?? (object["point"]?.object != nil)
            mark.opacity = object["opacity"]?.number
            mark.color = object["color"]?.string ?? object["fill"]?.string ?? object["stroke"]?.string
            mark.innerRadius = object["innerRadius"]?.number
            mark.cornerRadius = object["cornerRadius"]?.number ?? object["cornerRadiusEnd"]?.number
            mark.strokeWidth = object["strokeWidth"]?.number
        }

        var encoding: [Channel: Encoding] = [:]
        for (key, value) in (encodingSpec?.object ?? [:]).sorted(by: { $0.key < $1.key }) {
            let where_ = "\(location).encoding.\(key)"
            if key == "tooltip" || key == "href" || key == "order" || key == "key" {
                warning(where_, "ignored")
                continue
            }
            guard let channel = Channel(rawValue: key) else {
                let hint = key == "detail" ? " (use color to split series)" : key == "opacity" ? " (use the mark's opacity)" : ""
                error(where_, "channel \"\(key)\" isn't supported\(hint); use \(Channel.allCases.map(\.rawValue).joined(separator: ", "))")
                continue
            }
            guard let object = value.object else {
                error(where_, "must be an object like {\"field\": …, \"type\": …}")
                continue
            }
            var parsed = Encoding()
            for name in object.keys.sorted() where !encodingProps.contains(name) {
                warning("\(where_).\(name)", "ignored")
            }
            if object["bin"] != nil {
                error("\(where_).bin", "binning isn't supported: bin the values before writing them")
            }
            parsed.field = object["field"]?.string
            if let typeName = object["type"]?.string {
                if let type = FieldType(rawValue: typeName) {
                    parsed.type = type
                } else {
                    error("\(where_).type", "type must be quantitative, temporal, nominal or ordinal")
                }
            }
            if let aggregate = object["aggregate"]?.string {
                if let value = Aggregate(rawValue: aggregate) {
                    parsed.aggregate = value
                } else {
                    error("\(where_).aggregate", "aggregate must be one of \(Aggregate.allCases.map(\.rawValue).joined(separator: ", "))")
                }
            }
            if let unit = object["timeUnit"]?.string {
                if let value = TimeUnit(rawValue: unit) {
                    parsed.timeUnit = value
                } else {
                    error("\(where_).timeUnit", "timeUnit must be one of \(TimeUnit.allCases.map(\.rawValue).joined(separator: ", "))")
                }
            }
            parsed.title = object["title"]?.string
            parsed.datum = object["datum"]
            parsed.value = object["value"]
            parsed.axisHidden = object["axis"] == .null
            parsed.legendHidden = object["legend"] == .null
            parsed.format = object["axis"]?["format"]?.string ?? object["format"]?.string
            if let domain = object["scale"]?["domain"]?.array?.compactMap(\.number), domain.count == 2 {
                parsed.domain = domain
            }
            parsed.stackNormalized = object["stack"]?.string == "normalize"

            if parsed.field == nil, parsed.datum == nil, parsed.value == nil, parsed.aggregate != .count {
                error(where_, "needs a field (or datum, value, or aggregate \"count\")")
            }
            if parsed.field != nil, parsed.type == nil {
                error("\(where_).type", "give a type: quantitative, temporal, nominal or ordinal")
            }
            if parsed.aggregate == .count, parsed.type == nil {
                parsed.type = .quantitative
            }
            if parsed.datum != nil, parsed.type == nil {
                parsed.type = parsed.datum?.number != nil ? .quantitative : .nominal
            }
            encoding[channel] = parsed
        }

        switch type {
        case .arc:
            if encoding[.theta] == nil { error("\(location).encoding.theta", "an arc mark needs theta") }
        case .rule:
            if encoding[.x] == nil, encoding[.y] == nil { error("\(location).encoding", "a rule needs x or y") }
        case .text:
            if encoding[.text] == nil { error("\(location).encoding.text", "a text mark needs text") }
            fallthrough
        default:
            if encoding[.x] == nil || encoding[.y] == nil {
                error("\(location).encoding", "a \(type.rawValue) mark needs both x and y")
            }
        }
        return Layer(mark: mark, encoding: encoding)
    }
}
