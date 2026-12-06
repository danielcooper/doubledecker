import Charts
import SwiftUI

/// The Chart component: Doubledecker's Vega-Lite subset drawn with Swift
/// Charts. `VegaLite.parse` (shared with the validator) reads the spec;
/// `PreparedLayer` turns the rows into typed, aggregated points.
struct A2Chart: View {
    let spec: JSONValue
    /// Rows from the component's `data` binding; nil means use the spec's data.values.
    let rows: [JSONValue]?

    var body: some View {
        let parsed = VegaLite.parse(spec, location: "spec")
        if let chart = parsed.chart {
            let data = rows ?? chart.inlineData ?? []
            let layers = chart.layers.map { PreparedLayer(layer: $0, rows: data, height: chart.height ?? 200) }
            VStack(alignment: .leading, spacing: 6) {
                if let title = chart.title {
                    Text(title).font(.headline)
                }
                if data.isEmpty, chart.layers.allSatisfy({ $0.encoding.values.contains { $0.datum == nil } }) {
                    Text("No data").foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, minHeight: chart.height ?? 200)
                } else {
                    VLChart(layers: layers)
                        .frame(height: chart.height ?? 200)
                }
            }
        } else {
            A2Problem(message: parsed.problems.first { $0.severity == .error }?.description ?? "This chart's spec isn't valid.")
        }
    }
}

/// A plotted value, typed by its Vega-Lite field type.
enum PlotValue: Hashable {
    case number(Double)
    case date(Date)
    case text(String)
}

struct PlotPoint: Identifiable {
    let id: Int
    var x: PlotValue?
    var y: PlotValue?
    var color: PlotValue?
    var size: Double?
    var theta: Double?
    var xOffset: String?
    var text: String?
}

struct PreparedLayer {
    let mark: VegaLite.Mark
    let encoding: [VegaLite.Channel: VegaLite.Encoding]
    let points: [PlotPoint]
    let innerRatio: Double

    init(layer: VegaLite.Layer, rows: [JSONValue], height: Double) {
        mark = layer.mark
        encoding = layer.encoding
        innerRatio = min(0.85, max(0, (layer.mark.innerRadius ?? 0) / max(1, height / 2 - 12)))

        let channels = layer.encoding
        let constantOnly = channels.values.allSatisfy { $0.field == nil && $0.aggregate == nil }
        let source = constantOnly ? [JSONValue.object([:])] : rows

        let aggregated = channels.filter { $0.value.aggregate != nil }
        var points: [PlotPoint] = []
        if aggregated.isEmpty {
            for (index, row) in source.enumerated() {
                var point = PlotPoint(id: index)
                for (channel, encoding) in channels {
                    Self.assign(channel, Self.value(encoding, row), to: &point)
                }
                points.append(point)
            }
        } else {
            // Group by every channel that isn't aggregated, then aggregate.
            var order: [[VegaLite.Channel: PlotValue]] = []
            var groups: [[VegaLite.Channel: PlotValue]: [JSONValue]] = [:]
            for row in source {
                var key: [VegaLite.Channel: PlotValue] = [:]
                for (channel, encoding) in channels where encoding.aggregate == nil {
                    if let value = Self.value(encoding, row) { key[channel] = value }
                }
                if groups[key] == nil { order.append(key) }
                groups[key, default: []].append(row)
            }
            for (index, key) in order.enumerated() {
                var point = PlotPoint(id: index)
                for (channel, value) in key {
                    Self.assign(channel, value, to: &point)
                }
                for (channel, encoding) in aggregated {
                    let numbers = (groups[key] ?? []).compactMap { row in
                        encoding.field.flatMap { Self.number(Self.field($0, in: row)) }
                    }
                    let value: Double = switch encoding.aggregate! {
                    case .count: Double(groups[key]?.count ?? 0)
                    case .sum: numbers.reduce(0, +)
                    case .mean, .average: numbers.isEmpty ? 0 : numbers.reduce(0, +) / Double(numbers.count)
                    case .median: numbers.isEmpty ? 0 : numbers.sorted()[numbers.count / 2]
                    case .min: numbers.min() ?? 0
                    case .max: numbers.max() ?? 0
                    }
                    Self.assign(channel, .number(value), to: &point)
                }
                points.append(point)
            }
        }

        switch layer.mark.type {
        case .arc: self.points = points.filter { $0.theta != nil }
        case .rule: self.points = points.filter { $0.x != nil || $0.y != nil }
        default: self.points = points.filter { $0.x != nil && $0.y != nil }
        }
    }

    func label(_ channel: VegaLite.Channel) -> String {
        encoding[channel]?.label ?? channel.rawValue
    }

    var fixedColor: Color? {
        guard let name = mark.color ?? encoding[.color]?.value?.string else { return nil }
        return Self.color(named: name)
    }

    var stacking: MarkStackingMethod {
        encoding[.y]?.stackNormalized == true || encoding[.x]?.stackNormalized == true ? .normalized : .standard
    }

    var interpolation: InterpolationMethod {
        switch mark.interpolate {
        case "monotone": .monotone
        case "step", "step-after": .stepEnd
        case "step-before": .stepStart
        case "basis", "cardinal", "catmull-rom", "natural": .catmullRom
        default: .linear
        }
    }

    // MARK: Values

    private static func field(_ name: String, in row: JSONValue) -> JSONValue? {
        if let direct = row[name] { return direct }
        // Vega-Lite reads "a.b" as a nested field.
        return name.contains(".") ? row.value(at: "/" + name.replacingOccurrences(of: ".", with: "/")) : nil
    }

    private static func number(_ value: JSONValue?) -> Double? {
        switch value {
        case let .number(number)?: number
        case let .string(string)?: Double(string)
        case let .bool(bool)?: bool ? 1 : 0
        default: nil
        }
    }

    private static func value(_ encoding: VegaLite.Encoding, _ row: JSONValue) -> PlotValue? {
        guard let raw = encoding.datum ?? encoding.field.flatMap({ field($0, in: row) }) else { return nil }
        switch encoding.type ?? .nominal {
        case .quantitative:
            return number(raw).map(PlotValue.number)
        case .temporal:
            return A2Dates.parse(raw).map { .date(truncate($0, to: encoding.timeUnit)) }
        case .nominal, .ordinal:
            return .text(raw.displayString)
        }
    }

    private static func assign(_ channel: VegaLite.Channel, _ value: PlotValue?, to point: inout PlotPoint) {
        switch channel {
        case .x: point.x = value
        case .y: point.y = value
        case .color: point.color = value
        case .size: if case let .number(number)? = value { point.size = number }
        case .theta: if case let .number(number)? = value { point.theta = number }
        case .xOffset: point.xOffset = value.map(describe)
        case .text: point.text = value.map(describe)
        }
    }

    private static func describe(_ value: PlotValue) -> String {
        switch value {
        case let .number(number): number.formatted()
        case let .date(date): date.formatted(date: .abbreviated, time: .omitted)
        case let .text(text): text
        }
    }

    private static func truncate(_ date: Date, to unit: VegaLite.TimeUnit?) -> Date {
        guard let unit else { return date }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        let component: Calendar.Component = switch unit {
        case .year: .year
        case .quarter, .yearquarter: .quarter
        case .month, .yearmonth: .month
        case .week, .yearweek: .weekOfYear
        case .date, .day, .yearmonthdate, .monthdate: .day
        case .hours: .hour
        case .minutes: .minute
        }
        return calendar.dateInterval(of: component, for: date)?.start ?? date
    }

    static func color(named name: String) -> Color {
        switch name.lowercased() {
        case "red": .red
        case "orange": .orange
        case "yellow": .yellow
        case "green": .green
        case "blue": .blue
        case "purple": .purple
        case "pink": .pink
        case "gray", "grey": .gray
        case "black": .black
        case "white": .white
        case "teal": .teal
        default:
            if name.hasPrefix("#"), let rgb = UInt32(name.dropFirst(), radix: 16), name.count == 7 {
                Color(red: Double(rgb >> 16 & 0xFF) / 255, green: Double(rgb >> 8 & 0xFF) / 255, blue: Double(rgb & 0xFF) / 255)
            } else {
                .accentColor
            }
        }
    }
}

struct VLChart: View {
    let layers: [PreparedLayer]

    var body: some View {
        Chart {
            ForEach(Array(layers.enumerated()), id: \.offset) { _, layer in
                ForEach(layer.points) { point in
                    VLMark(layer: layer, point: point)
                }
            }
        }
        .modifier(VLAxes(layers: layers))
    }
}

/// One point of one layer, as the matching Swift Charts mark.
struct VLMark: ChartContent {
    let layer: PreparedLayer
    let point: PlotPoint

    var body: some ChartContent {
        switch layer.mark.type {
        case .arc: arc
        case .rule: rule
        default: xy
        }
    }

    @ChartContentBuilder
    private var arc: some ChartContent {
        if let theta = point.theta {
            colored(SectorMark(angle: .value(layer.label(.theta), theta),
                               innerRadius: .ratio(layer.innerRatio), angularInset: 1)
                    .cornerRadius(layer.mark.cornerRadius ?? 3))
        }
    }

    @ChartContentBuilder
    private var rule: some ChartContent {
        let style = StrokeStyle(lineWidth: layer.mark.strokeWidth ?? 1.5, dash: [5, 3])
        if let y = point.y {
            switch y {
            case let .number(value): colored(RuleMark(y: .value(layer.label(.y), value)).lineStyle(style))
            case let .date(value): colored(RuleMark(y: .value(layer.label(.y), value)).lineStyle(style))
            case let .text(value): colored(RuleMark(y: .value(layer.label(.y), value)).lineStyle(style))
            }
        } else if let x = point.x {
            switch x {
            case let .number(value): colored(RuleMark(x: .value(layer.label(.x), value)).lineStyle(style))
            case let .date(value): colored(RuleMark(x: .value(layer.label(.x), value)).lineStyle(style))
            case let .text(value): colored(RuleMark(x: .value(layer.label(.x), value)).lineStyle(style))
            }
        }
    }

    @ChartContentBuilder
    private var xy: some ChartContent {
        if let x = point.x, let y = point.y {
            let lx = layer.label(.x), ly = layer.label(.y)
            switch (x, y) {
            case let (.number(a), .number(b)): mark(.value(lx, a), .value(ly, b))
            case let (.number(a), .date(b)): mark(.value(lx, a), .value(ly, b))
            case let (.number(a), .text(b)): mark(.value(lx, a), .value(ly, b))
            case let (.date(a), .number(b)): mark(.value(lx, a), .value(ly, b))
            case let (.date(a), .date(b)): mark(.value(lx, a), .value(ly, b))
            case let (.date(a), .text(b)): mark(.value(lx, a), .value(ly, b))
            case let (.text(a), .number(b)): mark(.value(lx, a), .value(ly, b))
            case let (.text(a), .date(b)): mark(.value(lx, a), .value(ly, b))
            case let (.text(a), .text(b)): mark(.value(lx, a), .value(ly, b))
            }
        }
    }

    @ChartContentBuilder
    private func mark<X: Plottable, Y: Plottable>(_ x: PlottableValue<X>, _ y: PlottableValue<Y>) -> some ChartContent {
        switch layer.mark.type {
        case .line:
            if layer.mark.point {
                decorated(LineMark(x: x, y: y).interpolationMethod(layer.interpolation)
                    .lineStyle(StrokeStyle(lineWidth: layer.mark.strokeWidth ?? 2)).symbol(.circle))
            } else {
                decorated(LineMark(x: x, y: y).interpolationMethod(layer.interpolation)
                    .lineStyle(StrokeStyle(lineWidth: layer.mark.strokeWidth ?? 2)))
            }
        case .area:
            decorated(AreaMark(x: x, y: y, stacking: layer.stacking).interpolationMethod(layer.interpolation))
        case .bar:
            decorated(BarMark(x: x, y: y, stacking: layer.stacking).cornerRadius(layer.mark.cornerRadius ?? 0))
        case .rect:
            // Fill the whole band, for heatmaps over ordinal axes.
            decorated(RectangleMark(x: x, y: y, width: .ratio(1), height: .ratio(1)))
        case .text:
            decorated(PointMark(x: x, y: y).symbolSize(0).annotation(position: .overlay) {
                Text(point.text ?? "").font(.caption2)
            })
        case .square, .tick:
            decorated(PointMark(x: x, y: y).symbol(.square))
        default:
            decorated(PointMark(x: x, y: y))
        }
    }

    @ChartContentBuilder
    private func decorated<C: ChartContent>(_ content: C) -> some ChartContent {
        if let offset = point.xOffset {
            colored(content.position(by: .value(layer.label(.xOffset), offset)))
        } else if let size = point.size {
            colored(content.symbolSize(by: .value(layer.label(.size), size)))
        } else {
            colored(content)
        }
    }

    @ChartContentBuilder
    private func colored<C: ChartContent>(_ content: C) -> some ChartContent {
        let opacity = layer.mark.opacity ?? 1
        switch point.color {
        case let .text(value)?:
            content.foregroundStyle(by: .value(layer.label(.color), value)).opacity(opacity)
        case let .number(value)?:
            content.foregroundStyle(by: .value(layer.label(.color), value)).opacity(opacity)
        case let .date(value)?:
            content.foregroundStyle(by: .value(layer.label(.color), value)).opacity(opacity)
        case nil:
            if let fixed = layer.fixedColor {
                content.foregroundStyle(fixed).opacity(opacity)
            } else {
                content.opacity(opacity)
            }
        }
    }
}

/// Axis titles, hidden axes and legends, and the y domain, from the first
/// layer that sets them.
struct VLAxes: ViewModifier {
    let layers: [PreparedLayer]

    func body(content: Content) -> some View {
        let x = layers.compactMap { $0.encoding[.x] }.first
        let y = layers.compactMap { $0.encoding[.y] }.first { $0.field != nil || $0.aggregate != nil }
            ?? layers.compactMap { $0.encoding[.y] }.first
        let legendHidden = layers.contains { $0.encoding[.color]?.legendHidden == true }
        var view = AnyView(content
            .chartXAxis(x?.axisHidden == true ? .hidden : .automatic)
            .chartYAxis(y?.axisHidden == true ? .hidden : .automatic)
            .chartLegend(legendHidden ? .hidden : .automatic))
        if let title = x?.title ?? x?.field, !title.isEmpty {
            view = AnyView(view.chartXAxisLabel(title))
        }
        if let y, let title = y.title ?? y.field ?? (y.aggregate == .count ? "count" : nil), !title.isEmpty {
            view = AnyView(view.chartYAxisLabel(title))
        }
        // Categorical y-axes put their labels inside each band by default,
        // which squashes heatmap cells and horizontal bars; move them out.
        if let y, y.type == .nominal || y.type == .ordinal, !y.axisHidden {
            view = AnyView(view.chartYAxis { AxisMarks(preset: .aligned, position: .leading) })
        }
        if let domain = y?.domain {
            view = AnyView(view.chartYScale(domain: domain[0] ... domain[1]))
        }
        return view
    }
}
