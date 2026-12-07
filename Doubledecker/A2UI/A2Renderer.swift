import SwiftUI

/// An action a deck asked for: `action.event` in A2UI, with its context
/// already resolved against the data model.
struct A2Event {
    let name: String
    let context: [String: JSONValue]
}

struct A2Context {
    let surface: A2Surface
    let perform: @MainActor (A2Event) -> Void

    /// Resolves an A2UI action (an event, or a functionCall such as openUrl)
    /// in `scope` and runs it.
    @MainActor
    func run(_ action: JSONValue?, scope: String) {
        guard let action else { return }
        if let call = action["functionCall"] {
            if call["@call"]?.string == "openUrl" {
                let url = surface.resolve(call["args"]?["url"], scope: scope) ?? .null
                perform(A2Event(name: "openURL", context: ["url": url]))
            }
            return
        }
        guard let event = action["event"], let name = event["name"]?.string else { return }
        var resolved: [String: JSONValue] = [:]
        for (key, value) in event["context"]?.object ?? [:] {
            resolved[key] = surface.resolveDeep(value, scope: scope)
        }
        perform(A2Event(name: name, context: resolved))
    }
}

/// Renders one A2UI component, and through it its children, as native
/// SwiftUI and AppKit. Every component in `Catalog` has a case here.
struct A2Node: View {
    let context: A2Context
    let id: String
    let scope: String

    @Environment(AppModel.self) private var app
    /// True when this component sits directly in a stretching Row.
    @Environment(\.a2StretchHeight) private var stretch

    private var surface: A2Surface { context.surface }

    var body: some View {
        if let component = surface.components[id] {
            rendered(component)
                .modifier(A2Sizing(component: component))
        } else {
            A2Problem(message: "No component has the id “\(id)”.")
        }
    }

    private func str(_ component: JSONValue, _ key: String) -> String? {
        surface.string(component[key], scope: scope)
    }

    @ViewBuilder
    private func rendered(_ component: JSONValue) -> some View {
        switch component["component"]?.string ?? "" {
        // MARK: Layout
        case "Column":
            VStack(alignment: horizontalAlignment(component["align"]), spacing: 8) {
                children(of: component)
            }
            .environment(\.a2ParentAxis, .vertical)
            .frame(maxWidth: component["align"]?.string == "center" ? nil : .infinity,
                   alignment: Alignment(horizontal: horizontalAlignment(component["align"]), vertical: .top))
        case "Row":
            // A2UI's default is stretch: children share the tallest one's height.
            let stretch = (component["align"]?.string ?? "stretch") == "stretch"
            HStack(alignment: stretch ? .top : verticalAlignment(component["align"]), spacing: 8) {
                children(of: component)
            }
            .environment(\.a2ParentAxis, .horizontal)
            .environment(\.a2StretchHeight, stretch)
            .fixedSize(horizontal: false, vertical: stretch)
        case "List":
            if component["direction"]?.string == "horizontal" {
                ScrollView(.horizontal) {
                    HStack(alignment: verticalAlignment(component["align"]), spacing: 8) { children(of: component) }
                        .environment(\.a2ParentAxis, .horizontal)
                }
            } else {
                ScrollView {
                    VStack(alignment: horizontalAlignment(component["align"]), spacing: 8) { children(of: component) }
                        .environment(\.a2ParentAxis, .vertical)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.trailing, 4)
                }
            }
        case "Grid":
            let spacing = component["spacing"]?.number.map { CGFloat($0) } ?? 12
            let columns: [GridItem] = if let count = component["columns"]?.number, count >= 1 {
                Array(repeating: GridItem(.flexible(), spacing: spacing, alignment: .top), count: Int(count))
            } else {
                [GridItem(.adaptive(minimum: component["minColumnWidth"]?.number.map { CGFloat($0) } ?? 220), spacing: spacing, alignment: .top)]
            }
            LazyVGrid(columns: columns, alignment: .leading, spacing: spacing) {
                children(of: component)
            }
            .environment(\.a2ParentAxis, nil)
        case "Split":
            split(component)
        case "Section":
            A2Section(title: str(component, "title") ?? "",
                      collapsible: component["collapsible"]?.bool ?? true,
                      startsCollapsed: component["collapsed"]?.bool ?? false,
                      accessory: component["accessory"]?.string.map { child($0) },
                      content: child(component["child"]?.string))
        case "Card":
            GroupBox {
                child(component["child"]?.string)
                    .frame(maxWidth: .infinity, maxHeight: stretch ? .infinity : nil, alignment: .topLeading)
            }
        case "Tabs":
            TabView {
                ForEach(Array((component["tabs"]?.array ?? []).enumerated()), id: \.offset) { _, tab in
                    child(tab["child"]?.string)
                        .padding(.top, 6)
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                        .tabItem { Text(surface.string(tab["title"], scope: scope) ?? "") }
                }
            }
        case "Modal":
            A2Modal(trigger: child(component["trigger"]?.string), content: child(component["content"]?.string))
        case "Divider":
            Divider()
        case "Spacer":
            Spacer(minLength: component["minLength"]?.number.map { CGFloat($0) } ?? 0)

        // MARK: Content
        case "Text":
            A2Text(text: str(component, "text") ?? "", variant: component["variant"]?.string)
        case "Markdown":
            A2Markdown(text: str(component, "text") ?? "")
        case "Code":
            A2Code(text: str(component, "text") ?? "", language: component["language"]?.string,
                   wrap: component["wrap"]?.bool ?? false)
        case "Diff":
            A2Diff(text: str(component, "text") ?? "")
        case "Image":
            A2Image(url: str(component, "url"), description: str(component, "description"),
                    fit: component["fit"]?.string, variant: component["variant"]?.string)
        case "Icon":
            Image(systemName: A2Icons.symbol(str(component, "name")))
                .font(.system(size: component["size"]?.number.map { CGFloat($0) } ?? 14))
                .foregroundStyle(component["tone"] == nil ? Color.primary : A2Tone.color(component["tone"]?.string))
        case "Avatar":
            A2Avatar(name: str(component, "name"), url: str(component, "url"),
                     size: component["size"]?.number.map { CGFloat($0) } ?? 24)
        case "Link":
            if let url = str(component, "url").flatMap(URL.init(string:)) {
                Link(str(component, "text") ?? url.absoluteString, destination: url)
            } else {
                Text(str(component, "text") ?? "")
            }
        case "RelativeTime":
            A2RelativeTime(date: A2Dates.parse(surface.resolve(component["value"], scope: scope)),
                           caption: component["variant"]?.string != "body")
        case "Video":
            A2Media(url: str(component, "url"), video: true, label: nil)
        case "AudioPlayer":
            A2Media(url: str(component, "url"), video: false, label: str(component, "description"))

        // MARK: Data
        case "Badge":
            A2Badge(text: str(component, "text") ?? "", tone: str(component, "tone"),
                    icon: component["icon"]?.string)
        case "Stat":
            A2Stat(label: str(component, "label") ?? "", value: str(component, "value") ?? "",
                   delta: str(component, "delta"), tone: str(component, "tone"), caption: str(component, "caption"),
                   fill: stretch)
        case "Progress":
            A2Progress(value: surface.number(component["value"], scope: scope),
                       max: component["max"]?.number ?? 1, label: str(component, "label"),
                       ring: component["variant"]?.string == "ring", tone: component["tone"]?.string)
        case "KeyValue":
            A2KeyValue(items: surface.list(component["items"], scope: scope).map { item in
                (surface.string(item["label"], scope: scope) ?? item["key"]?.displayString ?? "",
                 surface.string(item["value"], scope: scope) ?? "")
            })
        case "Table":
            A2Table(context: context, component: component, scope: scope)
        case "Chart":
            A2Chart(spec: component["spec"] ?? .null,
                    rows: component["data"].map { surface.list($0, scope: scope) })
        case "Notice":
            A2Notice(title: str(component, "title"), text: str(component, "text") ?? "", tone: str(component, "tone") ?? "info",
                     fill: stretch)
        case "EmptyState":
            A2EmptyState(title: str(component, "title") ?? "", text: str(component, "text"),
                         icon: component["icon"]?.string, action: component["child"]?.string.map { child($0) })

        // MARK: Input
        case "Button":
            button(component)
        case "TextField", "CheckBox", "ChoicePicker", "Slider", "DateTimeInput":
            A2Input(context: context, component: component, scope: scope)

        // MARK: Terminals
        case "Terminal":
            DeckTerminal(sessionId: str(component, "session") ?? "", perform: context.perform)
                .frame(minHeight: 120, idealHeight: component["height"]?.number.map { CGFloat($0) } ?? 320)
        case "TerminalPreview":
            TerminalPreview(sessionId: str(component, "session") ?? "",
                            lines: Int(component["lines"]?.number ?? 8))
        case "SessionLabel":
            SessionLabel(session: app.daemon.session(str(component, "session") ?? ""),
                         sessionId: str(component, "session") ?? "",
                         highlighted: surface.bool(component["highlight"], scope: scope))
        case "Question":
            if let question = app.daemon.question(str(component, "question") ?? "") {
                QuestionCard(question: question, compact: component["compact"]?.bool ?? true)
            }
        case "AgentStatus":
            AgentStatus(session: app.daemon.session(str(component, "session") ?? ""))

        case let name:
            A2Problem(message: "Unknown component “\(name)” (\(id)).")
        }
    }

    private func button(_ component: JSONValue) -> some View {
        let variant = component["variant"]?.string ?? "default"
        let button = Button {
            context.run(component["action"], scope: scope)
        } label: {
            child(component["child"]?.string)
        }
        return Group {
            switch variant {
            case "primary": button.buttonStyle(.borderedProminent)
            case "borderless": button.buttonStyle(.plain)
            default: button.buttonStyle(.bordered)
            }
        }
    }

    @ViewBuilder
    private func split(_ component: JSONValue) -> some View {
        let refs = childRefs(component["children"])
        if component["direction"]?.string == "vertical" {
            VSplitView {
                ForEach(refs) { ref in
                    node(ref).frame(minHeight: 80, maxHeight: .infinity)
                }
            }
        } else {
            HSplitView {
                ForEach(refs) { ref in
                    node(ref).frame(minWidth: 160, maxWidth: .infinity, maxHeight: .infinity)
                }
            }
        }
    }

    // MARK: Children

    struct ChildRef: Identifiable {
        let id: String
        let componentId: String
        let scope: String
    }

    /// Expands a ChildList: a fixed list of ids, or a template repeated over
    /// a data-model list. Template children are keyed by the item's `id` or
    /// `session` when it has one, so reordering moves views instead of
    /// rebuilding them.
    private func childRefs(_ list: JSONValue?) -> [ChildRef] {
        switch list {
        case let .array(ids)?:
            return ids.compactMap(\.string).map { ChildRef(id: $0, componentId: $0, scope: scope) }
        case let .object(template)?:
            guard let path = template["path"]?.string, let componentId = template["componentId"]?.string else {
                return []
            }
            let listPath = surface.absolutePath(path, scope: scope)
            let items = surface.dataModel.value(at: listPath)?.array ?? []
            var seen = Set<String>()
            return items.enumerated().map { index, item in
                var key = item["id"]?.displayString ?? item["session"]?.string ?? "#\(index)"
                if !seen.insert(key).inserted { key += "#\(index)" }
                return ChildRef(id: "\(componentId)/\(key)", componentId: componentId, scope: "\(listPath)/\(index)")
            }
        default:
            return []
        }
    }

    private func children(of component: JSONValue) -> some View {
        ForEach(childRefs(component["children"])) { ref in
            node(ref)
        }
    }

    private func node(_ ref: ChildRef) -> AnyView {
        AnyView(A2Node(context: context, id: ref.componentId, scope: ref.scope))
    }

    func child(_ id: String?) -> AnyView {
        guard let id else { return AnyView(EmptyView()) }
        return AnyView(A2Node(context: context, id: id, scope: scope))
    }

    private func horizontalAlignment(_ value: JSONValue?) -> HorizontalAlignment {
        switch value?.string {
        case "center": .center
        case "end": .trailing
        default: .leading
        }
    }

    private func verticalAlignment(_ value: JSONValue?) -> VerticalAlignment {
        switch value?.string {
        case "start": .top
        case "end": .bottom
        default: .center
        }
    }
}

/// `weight` fills the space left over; `width` and `height` are preferred
/// sizes (hints, so split panes stay draggable).
private struct A2Sizing: ViewModifier {
    let component: JSONValue
    @Environment(\.a2ParentAxis) private var axis
    @Environment(\.a2StretchHeight) private var stretchHeight

    func body(content: Content) -> some View {
        let width = component["width"]?.number.map { CGFloat($0) }
        let height = component["height"]?.number.map { CGFloat($0) }
        // Weight fills along the parent's axis (and across it in a column).
        let fills = component["weight"] != nil
        let fillsHeight = fills && axis != .horizontal
        content
            .frame(minWidth: width.map { $0 * 0.6 }, idealWidth: width,
                   maxWidth: fills ? .infinity : width.map { $0 * 1.8 })
            .frame(minHeight: height, idealHeight: height,
                   maxHeight: fillsHeight || (stretchHeight && height == nil) ? .infinity : height)
            .environment(\.a2StretchHeight, false)
    }
}

extension EnvironmentValues {
    /// The axis of the Row or Column a component sits in.
    @Entry var a2ParentAxis: Axis? = nil
    /// Set by a stretching Row for its direct children.
    @Entry var a2StretchHeight = false
}

struct A2Section: View {
    let title: String
    let collapsible: Bool
    let startsCollapsed: Bool
    let accessory: AnyView?
    let content: AnyView

    @State private var collapsed: Bool?

    var body: some View {
        let isCollapsed = collapsible && (collapsed ?? startsCollapsed)
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                if collapsible {
                    Image(systemName: "chevron.right")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                        .rotationEffect(.degrees(isCollapsed ? 0 : 90))
                }
                Text(title).font(.headline)
                Spacer(minLength: 8)
                accessory
            }
            .contentShape(Rectangle())
            .onTapGesture {
                guard collapsible else { return }
                withAnimation(.snappy(duration: 0.2)) { collapsed = !isCollapsed }
            }
            if !isCollapsed {
                content
            }
        }
        .padding(.vertical, 4)
    }
}

struct A2Modal: View {
    let trigger: AnyView
    let content: AnyView

    @State private var presented = false

    var body: some View {
        Button {
            presented = true
        } label: {
            trigger
        }
        .sheet(isPresented: $presented) {
            VStack(alignment: .leading, spacing: 16) {
                content
                HStack {
                    Spacer()
                    Button("Done") { presented = false }
                        .keyboardShortcut(.defaultAction)
                }
            }
            .padding(20)
            .frame(minWidth: 360)
        }
    }
}

struct A2Problem: View {
    let message: String

    var body: some View {
        Label(message, systemImage: "exclamationmark.triangle")
            .font(.caption)
            .foregroundStyle(.red)
            .padding(6)
            .background(.red.opacity(0.08), in: RoundedRectangle(cornerRadius: 6))
    }
}

enum A2Tone {
    static func color(_ tone: String?) -> Color {
        switch tone {
        case "info": .blue
        case "success": .green
        case "warning": .orange
        case "danger": .red
        case "working": .purple
        default: .secondary
        }
    }

    static func symbol(_ tone: String?) -> String {
        switch tone {
        case "success": "checkmark.circle.fill"
        case "warning": "exclamationmark.triangle.fill"
        case "danger": "xmark.octagon.fill"
        case "working": "gearshape.2.fill"
        default: "info.circle.fill"
        }
    }
}

enum A2Icons {
    /// An A2UI icon name mapped to an SF Symbol, or an SF Symbol name as is.
    static func symbol(_ name: String?) -> String {
        guard let name else { return "questionmark.square.dashed" }
        return Catalog.iconSymbols[name] ?? name
    }
}
