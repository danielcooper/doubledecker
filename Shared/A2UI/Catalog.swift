import Foundation

/// Doubledecker's A2UI catalog: the A2UI v1.0 basic catalog plus our own
/// components, functions and actions. This one definition drives the
/// validator (`ddeck check`), the agent guide (`ddeck guide`) and the JSON
/// Schema export (`ddeck schema`); the app's renderer implements it.
enum Catalog {
    /// What a property accepts.
    indirect enum Kind: Sendable {
        /// A string, `{"@path"}` or `{"@call"}`. Numbers are accepted and shown as text.
        case dynamicString
        case dynamicNumber
        case dynamicBool
        /// A list of strings, or a binding to one.
        case dynamicStringList
        /// A list of objects (or any values), or a binding to one.
        case dynamicList
        /// Any value, literal or bound.
        case dynamicAny
        /// A binding the component writes back to, like a text field's value.
        case binding(Kind)
        case literalString
        case number
        case integer
        case bool
        case oneOf([String])
        /// The id of another component.
        case child
        /// A list of component ids, or a template `{"path", "componentId"}`.
        case childList
        case action
        case tabs
        case options
        case tableColumns
        case vegaLite
        case icon
        /// Literal JSON of any shape.
        case json
    }

    struct Prop: Sendable {
        let name: String
        let kind: Kind
        var required = false
        let doc: String
    }

    struct Component: Sendable {
        let name: String
        let group: Group
        let doc: String
        let props: [Prop]
        /// Basic-catalog components come from A2UI itself; the rest are Doubledecker's.
        var basic = false
    }

    enum Group: String, CaseIterable, Sendable {
        case layout = "Layout"
        case content = "Content"
        case data = "Data"
        case input = "Input"
        case terminals = "Terminals and agents"
    }

    struct Function: Sendable {
        let name: String
        let doc: String
        let args: [Prop]
    }

    struct Action: Sendable {
        let name: String
        let doc: String
        let context: [Prop]
    }

    static func prop(_ name: String, _ kind: Kind, required: Bool = false, _ doc: String) -> Prop {
        Prop(name: name, kind: kind, required: required, doc: doc)
    }

    /// Properties every component may have.
    static let commonProps: [Prop] = [
        prop("id", .literalString, required: true, "Unique id. The top component's id is \"root\"."),
        prop("weight", .number, "Fill the space left over in a Row, Column or Grid (relative to siblings)."),
        prop("width", .number, "Preferred width in points."),
        prop("height", .number, "Preferred height in points."),
        prop("@accessibility", .json, "A2UI accessibility attributes."),
        prop("@metadata", .json, "A2UI vendor metadata."),
        prop("@catalogId", .literalString, "Catalog override (ignored)."),
        prop("@checks", .json, "A2UI input checks (shown, not enforced, for now)."),
    ]

    static let tones = ["neutral", "info", "success", "warning", "danger", "working"]
    private static let justify = ["start", "center", "end", "spaceBetween", "spaceAround", "spaceEvenly", "stretch"]
    private static let align = ["start", "center", "end", "stretch"]

    static let components: [Component] = [
        // MARK: Layout
        Component(name: "Row", group: .layout, doc: "Children side by side.", props: [
            prop("children", .childList, required: true, "Component ids, or a template over a data-model list."),
            prop("justify", .oneOf(justify), "Spacing along the row."),
            prop("align", .oneOf(align), "Vertical alignment. Default center."),
        ], basic: true),
        Component(name: "Column", group: .layout, doc: "Children stacked top to bottom.", props: [
            prop("children", .childList, required: true, "Component ids, or a template over a data-model list."),
            prop("justify", .oneOf(justify), "Spacing down the column."),
            prop("align", .oneOf(align), "Horizontal alignment. Default start."),
        ], basic: true),
        Component(name: "List", group: .layout, doc: "A scrolling list, usually a template over data.", props: [
            prop("children", .childList, required: true, "Component ids, or a template over a data-model list."),
            prop("direction", .oneOf(["vertical", "horizontal"]), "Default vertical."),
            prop("align", .oneOf(align), "Cross-axis alignment."),
        ], basic: true),
        Component(name: "Grid", group: .layout, doc: "Children in a grid of columns, for dashboards.", props: [
            prop("children", .childList, required: true, "Component ids, or a template over a data-model list."),
            prop("columns", .integer, "A fixed number of columns."),
            prop("minColumnWidth", .number, "Without `columns`: as many columns as fit at this width. Default 220."),
            prop("spacing", .number, "Gap between cells. Default 12."),
        ]),
        Component(name: "Split", group: .layout, doc: "Resizable panes with draggable dividers.", props: [
            prop("children", .childList, required: true, "Two or more panes."),
            prop("direction", .oneOf(["horizontal", "vertical"]), "Default horizontal (panes side by side)."),
        ]),
        Component(name: "Section", group: .layout, doc: "A titled group that can collapse.", props: [
            prop("title", .dynamicString, required: true, "Heading."),
            prop("child", .child, required: true, "Content."),
            prop("accessory", .child, "Shown at the right of the heading, e.g. a Badge or Button."),
            prop("collapsible", .bool, "Default true."),
            prop("collapsed", .bool, "Start collapsed. Default false."),
        ]),
        Component(name: "Card", group: .layout, doc: "A rounded box around one child.", props: [
            prop("child", .child, required: true, "Content."),
        ], basic: true),
        Component(name: "Tabs", group: .layout, doc: "Tabbed panes.", props: [
            prop("tabs", .tabs, required: true, "[{\"title\": DynamicString, \"child\": id}]"),
        ], basic: true),
        Component(name: "Modal", group: .layout, doc: "Clicking the trigger opens the content in a sheet.", props: [
            prop("trigger", .child, required: true, "What to click, e.g. a Button's label Text."),
            prop("content", .child, required: true, "What the sheet shows."),
        ], basic: true),
        Component(name: "Divider", group: .layout, doc: "A line.", props: [
            prop("axis", .oneOf(["horizontal", "vertical"]), "Default horizontal."),
        ], basic: true),
        Component(name: "Spacer", group: .layout, doc: "Pushes siblings apart in a Row or Column.", props: [
            prop("minLength", .number, "Smallest size. Default 0."),
        ]),

        // MARK: Content
        Component(name: "Text", group: .content, doc: "A line or paragraph. Inline Markdown (bold, italic, `code`, links); lines starting with # to ###### are headings.", props: [
            prop("text", .dynamicString, required: true, "The text."),
            prop("variant", .oneOf(["caption", "body"]), "caption is small and grey."),
        ], basic: true),
        Component(name: "Markdown", group: .content, doc: "Block Markdown: headings, lists, quotes, code blocks, paragraphs. For summaries.", props: [
            prop("text", .dynamicString, required: true, "Markdown."),
        ]),
        Component(name: "Code", group: .content, doc: "Monospaced text with a copy button.", props: [
            prop("text", .dynamicString, required: true, "The code."),
            prop("language", .literalString, "Shown as a label."),
            prop("wrap", .bool, "Wrap long lines. Default false (scrolls)."),
        ]),
        Component(name: "Diff", group: .content, doc: "A unified diff with added and removed lines coloured.", props: [
            prop("text", .dynamicString, required: true, "Unified diff text, as from git diff."),
        ]),
        Component(name: "Image", group: .content, doc: "An image from a URL.", props: [
            prop("url", .dynamicString, required: true, "https://, file:// or data: URL."),
            prop("description", .dynamicString, "Alt text."),
            prop("fit", .oneOf(["contain", "cover", "fill", "none", "scaleDown"]), "Default contain."),
            prop("variant", .oneOf(["icon", "avatar", "smallFeature", "mediumFeature", "largeFeature", "header"]), "Size hint."),
        ], basic: true),
        Component(name: "Icon", group: .content, doc: "An icon: an A2UI icon name or any SF Symbol name.", props: [
            prop("name", .icon, required: true, "e.g. \"refresh\" or \"checkmark.seal.fill\"."),
            prop("tone", .oneOf(tones), "Colour."),
            prop("size", .number, "Point size. Default 14."),
        ], basic: true),
        Component(name: "Avatar", group: .content, doc: "A round picture, or initials when there's no picture.", props: [
            prop("name", .dynamicString, "Used for initials and the tooltip."),
            prop("url", .dynamicString, "Picture URL."),
            prop("size", .number, "Diameter. Default 24."),
        ]),
        Component(name: "Link", group: .content, doc: "Text that opens a URL in the browser.", props: [
            prop("text", .dynamicString, required: true, "Link text."),
            prop("url", .dynamicString, required: true, "URL."),
        ]),
        Component(name: "RelativeTime", group: .content, doc: "\"3 minutes ago\", kept up to date.", props: [
            prop("value", .dynamicAny, required: true, "ISO 8601 date, or milliseconds since 1970."),
            prop("variant", .oneOf(["caption", "body"]), "Default caption."),
        ]),
        Component(name: "Video", group: .content, doc: "A video player.", props: [
            prop("url", .dynamicString, required: true, "Video URL."),
            prop("posterUrl", .dynamicString, "Ignored for now."),
        ], basic: true),
        Component(name: "AudioPlayer", group: .content, doc: "An audio player.", props: [
            prop("url", .dynamicString, required: true, "Audio URL."),
            prop("description", .dynamicString, "Label."),
        ], basic: true),

        // MARK: Data
        Component(name: "Badge", group: .data, doc: "A small coloured label, e.g. a CI state.", props: [
            prop("text", .dynamicString, required: true, "Label."),
            prop("tone", .dynamicString, "One of neutral, info, success, warning, danger, working. Default neutral."),
            prop("icon", .icon, "Optional icon."),
        ]),
        Component(name: "Stat", group: .data, doc: "A headline number with a label and change.", props: [
            prop("label", .dynamicString, required: true, "What it measures."),
            prop("value", .dynamicString, required: true, "The number, already formatted."),
            prop("delta", .dynamicString, "Change, e.g. \"+12%\"."),
            prop("tone", .dynamicString, "Colour of the change (a tone). Default neutral."),
            prop("caption", .dynamicString, "Small text underneath."),
        ]),
        Component(name: "Progress", group: .data, doc: "A progress bar or ring.", props: [
            prop("value", .dynamicNumber, "Progress; leave out for a spinner."),
            prop("max", .number, "The value meaning done. Default 1."),
            prop("label", .dynamicString, "Shown beside it."),
            prop("variant", .oneOf(["bar", "ring"]), "Default bar."),
            prop("tone", .oneOf(tones), "Colour."),
        ]),
        Component(name: "KeyValue", group: .data, doc: "Label and value pairs in two aligned columns.", props: [
            prop("items", .dynamicList, required: true, "[{\"label\": …, \"value\": …}] or a binding to one."),
        ]),
        Component(name: "Table", group: .data, doc: "A native table. Each row is an item of `rows`; column values bind relative to the row.", props: [
            prop("rows", .dynamicList, required: true, "A binding to a list of objects (or a literal list)."),
            prop("columns", .tableColumns, required: true, "[{\"title\", \"value\": DynamicString relative to the row, or \"componentId\": a template drawn per row, \"width\"}]"),
            prop("rowAction", .action, "Runs on double-click; bindings in its context are relative to the row."),
            prop("emptyText", .dynamicString, "Shown when there are no rows."),
        ]),
        Component(name: "Chart", group: .data, doc: "A chart from a Vega-Lite spec (a subset, drawn natively).", props: [
            prop("spec", .vegaLite, required: true, "Vega-Lite: mark, encoding, layer, title. See the Charts section."),
            prop("data", .dynamicList, "The rows to plot, usually {\"@path\": …}. Overrides the spec's data.values."),
        ]),
        Component(name: "Notice", group: .data, doc: "A coloured banner.", props: [
            prop("text", .dynamicString, required: true, "Message."),
            prop("title", .dynamicString, "Bold first line."),
            prop("tone", .dynamicString, "A tone. Default info."),
        ]),
        Component(name: "EmptyState", group: .data, doc: "A centred placeholder for when there's nothing to show.", props: [
            prop("title", .dynamicString, required: true, "Headline."),
            prop("text", .dynamicString, "Explanation."),
            prop("icon", .icon, "Icon."),
            prop("child", .child, "Optional action, e.g. a Button."),
        ]),

        // MARK: Input
        Component(name: "Button", group: .input, doc: "Runs an action.", props: [
            prop("child", .child, required: true, "Its label, usually a Text."),
            prop("action", .action, required: true, "{\"event\": {\"name\", \"context\"}} or {\"functionCall\": …}."),
            prop("variant", .oneOf(["default", "primary", "borderless"]), "Style."),
        ], basic: true),
        Component(name: "TextField", group: .input, doc: "Edits a string in the data model.", props: [
            prop("label", .dynamicString, required: true, "Label."),
            prop("value", .binding(.dynamicString), required: true, "{\"@path\": …} to read and write."),
            prop("placeholder", .dynamicString, "Placeholder."),
            prop("variant", .oneOf(["shortText", "longText", "number", "obscured"]), "Default shortText."),
        ], basic: true),
        Component(name: "CheckBox", group: .input, doc: "Edits a boolean in the data model.", props: [
            prop("label", .dynamicString, required: true, "Label."),
            prop("value", .binding(.dynamicBool), required: true, "{\"@path\": …}."),
        ], basic: true),
        Component(name: "ChoicePicker", group: .input, doc: "Pick one or several options; the value is a list of option values.", props: [
            prop("options", .options, required: true, "[{\"label\": DynamicString, \"value\": string}]"),
            prop("value", .binding(.dynamicStringList), required: true, "{\"@path\": …} to a list of strings."),
            prop("label", .dynamicString, "Label."),
            prop("variant", .oneOf(["multipleSelection", "mutuallyExclusive"]), "Default mutuallyExclusive."),
            prop("displayStyle", .oneOf(["checkbox", "chips"]), "Default chips."),
            prop("filterable", .bool, "Ignored for now."),
        ], basic: true),
        Component(name: "Slider", group: .input, doc: "Edits a number in the data model.", props: [
            prop("value", .binding(.dynamicNumber), required: true, "{\"@path\": …}."),
            prop("max", .number, required: true, "Maximum."),
            prop("min", .number, "Minimum. Default 0."),
            prop("steps", .integer, "Number of steps."),
            prop("label", .dynamicString, "Label."),
        ], basic: true),
        Component(name: "DateTimeInput", group: .input, doc: "Edits an ISO 8601 date in the data model.", props: [
            prop("value", .binding(.dynamicString), required: true, "{\"@path\": …}."),
            prop("enableDate", .bool, "Default true."),
            prop("enableTime", .bool, "Default false."),
            prop("min", .json, "Ignored for now."),
            prop("max", .json, "Ignored for now."),
            prop("label", .dynamicString, "Label."),
        ], basic: true),

        // MARK: Terminals
        Component(name: "Terminal", group: .terminals, doc: "A live, interactive terminal for a session.", props: [
            prop("session", .dynamicString, required: true, "Session id, usually {\"@path\": \"session\"} in a template over /terminals."),
        ]),
        Component(name: "TerminalPreview", group: .terminals, doc: "The last lines of a session's output, as plain text. Cheap enough to show many.", props: [
            prop("session", .dynamicString, required: true, "Session id."),
            prop("lines", .integer, "How many lines. Default 8."),
        ]),
        Component(name: "SessionLabel", group: .terminals, doc: "A session's status dot, title, id and directory.", props: [
            prop("session", .dynamicString, required: true, "Session id."),
            prop("highlight", .dynamicBool, "Draw it selected."),
        ]),
        Component(name: "Question", group: .terminals, doc: "A question an agent is waiting on you to answer, with its options or a text box. Usually a template over /questions.", props: [
            prop("question", .dynamicString, required: true, "Question id, usually {\"@path\": \"id\"} in a template over /questions."),
            prop("compact", .bool, "Smaller, for lists. Default true."),
        ]),
        Component(name: "AgentStatus", group: .terminals, doc: "A badge saying whether a session is working, idle or has exited.", props: [
            prop("session", .dynamicString, required: true, "Session id."),
        ]),
    ]

    static let functions: [Function] = [
        Function(name: "formatString", doc: "Fills in ${/path} and ${relative/path} from the data model.", args: [
            prop("value", .dynamicString, required: true, "Template."),
        ]),
        Function(name: "formatNumber", doc: "Formats a number.", args: [
            prop("value", .dynamicNumber, required: true, "Number."),
            prop("decimals", .integer, "Decimal places."),
            prop("grouping", .bool, "Thousands separators. Default true."),
        ]),
        Function(name: "formatCurrency", doc: "Formats money.", args: [
            prop("value", .dynamicNumber, required: true, "Amount."),
            prop("currency", .literalString, required: true, "ISO code, e.g. GBP."),
            prop("decimals", .integer, "Decimal places."),
            prop("grouping", .bool, "Thousands separators."),
        ]),
        Function(name: "formatDate", doc: "Formats an ISO 8601 date with a Unicode pattern such as \"EEE d MMM, HH:mm\".", args: [
            prop("value", .dynamicString, required: true, "Date."),
            prop("format", .literalString, required: true, "Pattern."),
        ]),
        Function(name: "relativeTime", doc: "\"3 minutes ago\" (fixed when drawn; use RelativeTime to keep it current).", args: [
            prop("value", .dynamicAny, required: true, "ISO 8601 date or milliseconds."),
        ]),
        Function(name: "pluralize", doc: "Picks a word form for a count.", args: [
            prop("value", .dynamicNumber, required: true, "Count."),
            prop("zero", .dynamicString, "For 0."),
            prop("one", .dynamicString, "For 1."),
            prop("two", .dynamicString, "Unused in English."),
            prop("few", .dynamicString, "Unused in English."),
            prop("many", .dynamicString, "Unused in English."),
            prop("other", .dynamicString, required: true, "Otherwise."),
        ]),
        Function(name: "count", doc: "The length of a list.", args: [
            prop("value", .dynamicList, required: true, "List."),
        ]),
        Function(name: "equals", doc: "True when a and b are equal.", args: [
            prop("a", .dynamicAny, required: true, "First value."),
            prop("b", .dynamicAny, required: true, "Second value."),
        ]),
        Function(name: "and", doc: "True when every value is true.", args: [
            prop("values", .json, required: true, "List of booleans or bindings."),
        ]),
        Function(name: "or", doc: "True when any value is true.", args: [
            prop("values", .json, required: true, "List of booleans or bindings."),
        ]),
        Function(name: "not", doc: "Negates a boolean.", args: [
            prop("value", .dynamicBool, required: true, "Boolean."),
        ]),
        Function(name: "required", doc: "True when the value isn't empty.", args: [
            prop("value", .dynamicAny, required: true, "Value."),
        ]),
        Function(name: "regex", doc: "True when the value matches the pattern.", args: [
            prop("value", .dynamicString, required: true, "Text."),
            prop("pattern", .literalString, required: true, "Regular expression."),
        ]),
        Function(name: "length", doc: "True when the text's length is within bounds.", args: [
            prop("value", .dynamicString, required: true, "Text."),
            prop("min", .integer, "Minimum."),
            prop("max", .integer, "Maximum."),
        ]),
        Function(name: "numeric", doc: "True when the value is a number within bounds.", args: [
            prop("value", .dynamicAny, required: true, "Value."),
            prop("min", .number, "Minimum."),
            prop("max", .number, "Maximum."),
        ]),
        Function(name: "email", doc: "True when the value looks like an email address.", args: [
            prop("value", .dynamicString, required: true, "Text."),
        ]),
        Function(name: "openUrl", doc: "As an action ({\"functionCall\": …}): opens a URL.", args: [
            prop("url", .dynamicString, required: true, "URL."),
        ]),
        Function(name: "@index", doc: "Inside a template: the item's index.", args: [
            prop("offset", .dynamicNumber, "Added to the index."),
        ]),
    ]

    static let actions: [Action] = [
        Action(name: "newTerminal", doc: "Starts a terminal and puts it on this deck (or `deck`), and selects it.", context: [
            prop("cwd", .dynamicString, "Working directory. Default home."),
            prop("command", .dynamicAny, "A command line, or a list of arguments. Default a login shell."),
            prop("title", .dynamicString, "Title."),
            prop("deck", .dynamicString, "Deck to put it on. Default this one."),
            prop("key", .dynamicString, "Identifies what it's for (e.g. a PR number). If this deck already has a running terminal with this key, that one is selected instead of starting another."),
            prop("data", .json, "Details stored on its /terminals entry, e.g. {\"title\": …, \"author\": …, \"url\": …}, for decorating it. Values can be bindings."),
            prop("ask", .dynamicBool, "Show the user the command and folder first, so they can change them."),
        ]),
        Action(name: "select", doc: "Sets /selected, e.g. to choose which terminal a pane shows.", context: [
            prop("session", .dynamicString, required: true, "Session id."),
        ]),
        Action(name: "remove", doc: "Takes a terminal off this deck (it moves to Unplaced).", context: [
            prop("session", .dynamicString, required: true, "Session id."),
        ]),
        Action(name: "kill", doc: "Ends a session.", context: [
            prop("session", .dynamicString, required: true, "Session id."),
        ]),
        Action(name: "shuffle", doc: "Reverses the order of /terminals.", context: []),
        Action(name: "set", doc: "Sets a data-model value.", context: [
            prop("path", .literalString, required: true, "JSON Pointer."),
            prop("value", .dynamicAny, "New value; leave out to delete."),
        ]),
        Action(name: "openURL", doc: "Opens a URL in the browser.", context: [
            prop("url", .dynamicString, required: true, "URL."),
        ]),
        Action(name: "copy", doc: "Copies text to the clipboard.", context: [
            prop("text", .dynamicString, required: true, "Text."),
        ]),
        Action(name: "sendToTerminal", doc: "Types text into a session. End with \\n to press Return.", context: [
            prop("session", .dynamicString, required: true, "Session id."),
            prop("text", .dynamicString, required: true, "Text."),
        ]),
        Action(name: "refresh", doc: "Re-runs the deck's skill (once skills exist).", context: []),
    ]

    static let componentsByName: [String: Component] = Dictionary(uniqueKeysWithValues: components.map { ($0.name, $0) })
    static let functionsByName: [String: Function] = Dictionary(uniqueKeysWithValues: functions.map { ($0.name, $0) })
    static let actionsByName: [String: Action] = Dictionary(uniqueKeysWithValues: actions.map { ($0.name, $0) })

    /// The A2UI basic catalog's icon names, mapped to SF Symbols.
    static let iconSymbols: [String: String] = [
        "accountCircle": "person.crop.circle", "add": "plus", "arrowBack": "arrow.left", "arrowForward": "arrow.right",
        "attachFile": "paperclip", "calendarToday": "calendar", "call": "phone", "camera": "camera", "check": "checkmark",
        "close": "xmark", "delete": "trash", "download": "arrow.down.circle", "edit": "pencil", "event": "calendar.badge.clock",
        "error": "exclamationmark.octagon", "fastForward": "forward", "favorite": "heart.fill", "favoriteOff": "heart",
        "folder": "folder", "help": "questionmark.circle", "home": "house", "info": "info.circle", "locationOn": "mappin",
        "lock": "lock", "lockOpen": "lock.open", "mail": "envelope", "menu": "line.3.horizontal", "moreVert": "ellipsis.vertical",
        "moreHoriz": "ellipsis", "notificationsOff": "bell.slash", "notifications": "bell", "pause": "pause.fill",
        "payment": "creditcard", "person": "person", "phone": "iphone", "photo": "photo", "play": "play.fill",
        "print": "printer", "refresh": "arrow.clockwise", "rewind": "backward", "search": "magnifyingglass",
        "send": "paperplane", "settings": "gearshape", "share": "square.and.arrow.up", "shoppingCart": "cart",
        "skipNext": "forward.end", "skipPrevious": "backward.end", "star": "star.fill", "starHalf": "star.leadinghalf.filled",
        "starOff": "star", "stop": "stop.fill", "upload": "arrow.up.circle", "visibility": "eye", "visibilityOff": "eye.slash",
        "volumeDown": "speaker.wave.1", "volumeMute": "speaker", "volumeOff": "speaker.slash", "volumeUp": "speaker.wave.3",
        "warning": "exclamationmark.triangle",
    ]
}
