import AppKit
import AVKit
import SwiftUI

// MARK: - Text

struct A2Text: View {
    let text: String
    let variant: String?

    var body: some View {
        var level = 0
        var body = Substring(text)
        while body.hasPrefix("#"), level < 6 {
            level += 1
            body = body.dropFirst()
        }
        if level > 0 { body = body.drop { $0 == " " } }
        return Text(A2Inline.attributed(String(body)))
            .font(A2Inline.headingFont(level, caption: variant == "caption"))
            .foregroundStyle(variant == "caption" ? .secondary : .primary)
            .textSelection(.enabled)
            .fixedSize(horizontal: false, vertical: true)
    }
}

enum A2Inline {
    static func attributed(_ text: String) -> AttributedString {
        (try? AttributedString(markdown: text, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace)))
            ?? AttributedString(text)
    }

    static func headingFont(_ level: Int, caption: Bool = false) -> Font {
        switch level {
        case 1: .largeTitle.bold()
        case 2: .title.bold()
        case 3: .title2.bold()
        case 4: .title3.bold()
        case 5: .headline
        case 6: .subheadline.bold()
        default: caption ? .caption : .body
        }
    }
}

/// Block Markdown: headings, bullet and numbered lists, quotes, fenced code
/// and paragraphs. Inline formatting inside each block.
struct A2Markdown: View {
    let text: String

    enum Block: Hashable {
        case heading(Int, String)
        case paragraph(String)
        case bullet(String, depth: Int)
        case numbered(String, String)
        case quote(String)
        case code(String)
        case rule
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            ForEach(Array(Self.blocks(text).enumerated()), id: \.offset) { _, block in
                switch block {
                case let .heading(level, text):
                    Text(A2Inline.attributed(text)).font(A2Inline.headingFont(min(6, level + 1)))
                        .padding(.top, level <= 2 ? 4 : 0)
                case let .paragraph(text):
                    Text(A2Inline.attributed(text))
                case let .bullet(text, depth):
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        Text("•").foregroundStyle(.secondary)
                        Text(A2Inline.attributed(text))
                    }
                    .padding(.leading, CGFloat(depth) * 16)
                case let .numbered(number, text):
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        Text(number).foregroundStyle(.secondary).monospacedDigit()
                        Text(A2Inline.attributed(text))
                    }
                case let .quote(text):
                    Text(A2Inline.attributed(text))
                        .foregroundStyle(.secondary)
                        .padding(.leading, 10)
                        .overlay(alignment: .leading) {
                            Rectangle().fill(.tertiary).frame(width: 3)
                        }
                case let .code(code):
                    A2Code(text: code, language: nil, wrap: false)
                case .rule:
                    Divider()
                }
            }
        }
        .textSelection(.enabled)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    static func blocks(_ text: String) -> [Block] {
        var blocks: [Block] = []
        var paragraph: [String] = []
        var code: [String]?
        func flush() {
            if !paragraph.isEmpty {
                blocks.append(.paragraph(paragraph.joined(separator: " ")))
                paragraph = []
            }
        }
        for rawLine in text.components(separatedBy: "\n") {
            let line = rawLine.trimmingCharacters(in: .whitespaces)
            if line.hasPrefix("```") {
                if let lines = code {
                    blocks.append(.code(lines.joined(separator: "\n")))
                    code = nil
                } else {
                    flush()
                    code = []
                }
                continue
            }
            if code != nil {
                code?.append(rawLine)
                continue
            }
            if line.isEmpty {
                flush()
            } else if let match = line.firstMatch(of: /^(#{1,6})\s+(.*)$/) {
                flush()
                blocks.append(.heading(match.1.count, String(match.2)))
            } else if line == "---" || line == "***" {
                flush()
                blocks.append(.rule)
            } else if let match = line.firstMatch(of: /^[-*+]\s+(.*)$/) {
                flush()
                let indent = rawLine.prefix { $0 == " " }.count
                blocks.append(.bullet(String(match.1), depth: indent / 2))
            } else if let match = line.firstMatch(of: /^(\d+[.)])\s+(.*)$/) {
                flush()
                blocks.append(.numbered(String(match.1), String(match.2)))
            } else if line.hasPrefix(">") {
                flush()
                blocks.append(.quote(String(line.dropFirst()).trimmingCharacters(in: .whitespaces)))
            } else {
                paragraph.append(line)
            }
        }
        if let code { blocks.append(.code(code.joined(separator: "\n"))) }
        flush()
        return blocks
    }
}

struct A2Code: View {
    let text: String
    let language: String?
    let wrap: Bool

    @State private var copied = false

    var body: some View {
        let code = Text(text)
            .font(.system(.callout, design: .monospaced))
            .textSelection(.enabled)
            .padding(10)
            .frame(maxWidth: .infinity, alignment: .leading)
        Group {
            if wrap {
                code
            } else {
                ScrollView(.horizontal) { code.fixedSize() }
            }
        }
        .background(.quaternary.opacity(0.6), in: RoundedRectangle(cornerRadius: 8))
        .overlay(alignment: .topTrailing) {
            HStack(spacing: 6) {
                if let language {
                    Text(language).font(.caption2).foregroundStyle(.secondary)
                }
                Button {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(text, forType: .string)
                    copied = true
                    Task {
                        try? await Task.sleep(for: .seconds(1.5))
                        copied = false
                    }
                } label: {
                    Image(systemName: copied ? "checkmark" : "doc.on.doc")
                }
                .buttonStyle(.borderless)
                .help("Copy")
            }
            .padding(6)
        }
    }
}

struct A2Diff: View {
    let text: String

    var body: some View {
        ScrollView(.horizontal) {
            VStack(alignment: .leading, spacing: 0) {
                ForEach(Array(text.components(separatedBy: "\n").enumerated()), id: \.offset) { _, line in
                    Text(line.isEmpty ? " " : line)
                        .font(.system(.callout, design: .monospaced))
                        .foregroundStyle(color(line))
                        .padding(.horizontal, 8)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(background(line))
                }
            }
            .fixedSize(horizontal: true, vertical: false)
            .padding(.vertical, 6)
        }
        .textSelection(.enabled)
        .background(.quaternary.opacity(0.4), in: RoundedRectangle(cornerRadius: 8))
    }

    private func isHeader(_ line: String) -> Bool {
        line.hasPrefix("+++") || line.hasPrefix("---") || line.hasPrefix("diff ") || line.hasPrefix("index ")
    }

    private func color(_ line: String) -> Color {
        if isHeader(line) { return .secondary }
        if line.hasPrefix("@@") { return .blue }
        if line.hasPrefix("+") { return .green }
        if line.hasPrefix("-") { return .red }
        return .primary
    }

    private func background(_ line: String) -> Color {
        if isHeader(line) || line.hasPrefix("@@") { return .clear }
        if line.hasPrefix("+") { return .green.opacity(0.12) }
        if line.hasPrefix("-") { return .red.opacity(0.12) }
        return .clear
    }
}

// MARK: - Media

struct A2Image: View {
    let url: String?
    let description: String?
    let fit: String?
    let variant: String?

    var body: some View {
        AsyncImage(url: url.flatMap(URL.init(string:))) { phase in
            switch phase {
            case let .success(image):
                switch fit {
                case "cover": image.resizable().scaledToFill()
                case "fill": image.resizable()
                case "none": image
                default: image.resizable().scaledToFit()
                }
            case .failure:
                Image(systemName: "photo").foregroundStyle(.tertiary)
            default:
                ProgressView().controlSize(.small)
            }
        }
        .frame(width: side, height: side ?? (variant == "header" ? 160 : nil))
        .frame(maxWidth: variant == "header" ? .infinity : nil)
        .clipShape(variant == "avatar" ? AnyShape(Circle()) : AnyShape(RoundedRectangle(cornerRadius: 6)))
        .accessibilityLabel(description ?? "")
    }

    private var side: CGFloat? {
        switch variant {
        case "icon": 24
        case "avatar": 40
        case "smallFeature": 80
        case "mediumFeature": 160
        case "largeFeature": 240
        default: nil
        }
    }
}

struct A2Avatar: View {
    let name: String?
    let url: String?
    let size: CGFloat

    var body: some View {
        Group {
            if let url = url.flatMap(URL.init(string:)) {
                AsyncImage(url: url) { image in
                    image.resizable().scaledToFill()
                } placeholder: {
                    initials
                }
            } else {
                initials
            }
        }
        .frame(width: size, height: size)
        .clipShape(Circle())
        .help(name ?? "")
    }

    private var initials: some View {
        let words = (name ?? "?").split(separator: " ")
        let letters = words.prefix(2).compactMap(\.first).map(String.init).joined().uppercased()
        // A stable colour per name (hashValue changes between launches).
        let hue = Double((name ?? "").unicodeScalars.reduce(0) { ($0 * 31 + Int($1.value)) % 360 }) / 360
        return Circle()
            .fill(Color(hue: hue, saturation: 0.45, brightness: 0.75))
            .overlay {
                Text(letters.isEmpty ? "?" : letters)
                    .font(.system(size: size * 0.42, weight: .semibold))
                    .foregroundStyle(.white)
            }
    }
}

struct A2Media: View {
    let url: String?
    let video: Bool
    let label: String?

    @State private var player: AVPlayer?
    @State private var playing = false

    var body: some View {
        Group {
            if video {
                VideoPlayer(player: player)
                    .frame(minHeight: 180)
                    .aspectRatio(16 / 9, contentMode: .fit)
            } else {
                HStack {
                    Button {
                        playing ? player?.pause() : player?.play()
                        playing.toggle()
                    } label: {
                        Image(systemName: playing ? "pause.circle.fill" : "play.circle.fill").font(.title2)
                    }
                    .buttonStyle(.plain)
                    Text(label ?? url ?? "").lineLimit(1)
                }
            }
        }
        .onAppear {
            if player == nil, let url = url.flatMap(URL.init(string:)) {
                player = AVPlayer(url: url)
            }
        }
    }
}

struct A2RelativeTime: View {
    let date: Date?
    let caption: Bool

    var body: some View {
        TimelineView(.periodic(from: .now, by: 30)) { _ in
            Text(date.map(A2Dates.relative) ?? "–")
                .font(caption ? .caption : .body)
                .foregroundStyle(caption ? .secondary : .primary)
                .help(date.map { $0.formatted(date: .abbreviated, time: .shortened) } ?? "")
        }
    }
}

// MARK: - Data

struct A2Badge: View {
    let text: String
    let tone: String?
    let icon: String?

    var body: some View {
        let color = A2Tone.color(tone)
        HStack(spacing: 4) {
            if tone == "working" {
                ProgressView().controlSize(.mini)
            } else if let icon {
                Image(systemName: A2Icons.symbol(icon))
            }
            Text(text).lineLimit(1)
        }
        .font(.caption.weight(.medium))
        .foregroundStyle(tone == nil || tone == "neutral" ? Color.secondary : color)
        .padding(.horizontal, 7)
        .padding(.vertical, 2)
        .background((tone == nil || tone == "neutral" ? Color.secondary : color).opacity(0.14), in: Capsule())
        .fixedSize()
    }
}

struct A2Stat: View {
    let label: String
    let value: String
    let delta: String?
    let tone: String?
    let caption: String?
    var fill = false

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(label).font(.caption).foregroundStyle(.secondary).lineLimit(1)
            Text(value)
                .font(.system(size: 26, weight: .semibold, design: .rounded))
                .monospacedDigit()
                .lineLimit(1)
                .minimumScaleFactor(0.6)
            if delta != nil || caption != nil {
                HStack(spacing: 6) {
                    if let delta {
                        Text(delta).font(.caption.weight(.semibold)).foregroundStyle(A2Tone.color(tone))
                    }
                    if let caption {
                        Text(caption).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                    }
                }
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, maxHeight: fill ? .infinity : nil, alignment: .topLeading)
        .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 10))
    }
}

struct A2Progress: View {
    let value: Double?
    let max: Double
    let label: String?
    let ring: Bool
    let tone: String?

    var body: some View {
        let tint = tone == nil ? Color.accentColor : A2Tone.color(tone)
        if let value {
            let fraction = Swift.max(0, Swift.min(1, value / (max == 0 ? 1 : max)))
            if ring {
                HStack(spacing: 8) {
                    ZStack {
                        Circle().stroke(.quaternary, lineWidth: 5)
                        Circle().trim(from: 0, to: fraction)
                            .stroke(tint, style: StrokeStyle(lineWidth: 5, lineCap: .round))
                            .rotationEffect(.degrees(-90))
                        Text("\(Int((fraction * 100).rounded()))").font(.caption2.weight(.semibold)).monospacedDigit()
                    }
                    .frame(width: 38, height: 38)
                    if let label { Text(label).font(.callout) }
                }
            } else {
                ProgressView(value: fraction) {
                    if let label { Text(label).font(.callout) }
                } currentValueLabel: {
                    Text("\(Int((fraction * 100).rounded()))%").monospacedDigit()
                }
                .tint(tint)
            }
        } else {
            HStack(spacing: 8) {
                ProgressView().controlSize(.small)
                if let label { Text(label).font(.callout).foregroundStyle(.secondary) }
            }
        }
    }
}

struct A2KeyValue: View {
    let items: [(String, String)]

    var body: some View {
        Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: 16, verticalSpacing: 6) {
            ForEach(Array(items.enumerated()), id: \.offset) { _, item in
                GridRow {
                    Text(item.0).foregroundStyle(.secondary)
                    Text(item.1).textSelection(.enabled)
                }
            }
        }
    }
}

struct A2Notice: View {
    let title: String?
    let text: String
    let tone: String
    var fill = false

    var body: some View {
        let color = A2Tone.color(tone)
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Image(systemName: A2Tone.symbol(tone)).foregroundStyle(color)
            VStack(alignment: .leading, spacing: 2) {
                if let title { Text(title).fontWeight(.semibold) }
                Text(A2Inline.attributed(text))
            }
            Spacer(minLength: 0)
        }
        .padding(10)
        .frame(maxHeight: fill ? .infinity : nil, alignment: .top)
        .background(color.opacity(0.1), in: RoundedRectangle(cornerRadius: 8))
        .overlay(RoundedRectangle(cornerRadius: 8).stroke(color.opacity(0.3)))
    }
}

struct A2EmptyState: View {
    let title: String
    let text: String?
    let icon: String?
    let action: AnyView?

    var body: some View {
        ContentUnavailableView {
            Label(title, systemImage: A2Icons.symbol(icon ?? "tray"))
        } description: {
            if let text { Text(text) }
        } actions: {
            if let action { action }
        }
    }
}

// MARK: - Table

/// A native table over a data-model list. Column values and template cells
/// bind relative to their row; double-clicking a row runs `rowAction`.
struct A2Table: View {
    let context: A2Context
    let component: JSONValue
    let scope: String

    @State private var selection = Set<Int>()

    struct Row: Identifiable {
        let id: Int
        let scope: String?
        let item: JSONValue
    }

    struct Column: Identifiable {
        let id: Int
        let title: String
        let value: JSONValue?
        let componentId: String?
        let width: CGFloat?
    }

    private var surface: A2Surface { context.surface }

    private var rows: [Row] {
        let binding = component["rows"]
        if let path = binding?["@path"]?.string {
            let listPath = surface.absolutePath(path, scope: scope)
            let items = surface.dataModel.value(at: listPath)?.array ?? []
            return items.enumerated().map { Row(id: $0.offset, scope: "\(listPath)/\($0.offset)", item: $0.element) }
        }
        return surface.list(binding, scope: scope).enumerated().map { Row(id: $0.offset, scope: nil, item: $0.element) }
    }

    private var columns: [Column] {
        (component["columns"]?.array ?? []).enumerated().map { index, column in
            Column(id: index, title: column["title"]?.string ?? "", value: column["value"],
                   componentId: column["componentId"]?.string, width: column["width"]?.number.map { CGFloat($0) })
        }
    }

    var body: some View {
        let rows = rows
        Table(rows, selection: $selection) {
            TableColumnForEach(columns) { column in
                TableColumn(column.title) { row in
                    cell(column, row)
                }
                .width(min: column.width ?? 60, ideal: column.width ?? 160, max: column.width ?? .infinity)
            }
        }
        .contextMenu(forSelectionType: Int.self) { _ in
            EmptyView()
        } primaryAction: { ids in
            guard let id = ids.first, let row = rows.first(where: { $0.id == id }) else { return }
            context.run(component["rowAction"], scope: row.scope ?? scope)
        }
        .overlay {
            if rows.isEmpty {
                Text(surface.string(component["emptyText"], scope: scope) ?? "Nothing here")
                    .foregroundStyle(.secondary)
            }
        }
        .frame(minHeight: 120)
    }

    @ViewBuilder
    private func cell(_ column: Column, _ row: Row) -> some View {
        if let componentId = column.componentId, let rowScope = row.scope {
            A2Node(context: context, id: componentId, scope: rowScope)
        } else if let rowScope = row.scope {
            Text(surface.string(column.value, scope: rowScope) ?? "")
        } else if let path = column.value?["@path"]?.string {
            // Literal rows: relative paths read straight from the row.
            Text(row.item.value(at: "/" + path)?.displayString ?? "")
        } else {
            Text(column.value?.displayString ?? "")
        }
    }
}
