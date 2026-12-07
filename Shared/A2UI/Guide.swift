import Foundation

/// The guide agents read before writing a deck (`ddeck guide`, and the MCP
/// server's guide resource). The component reference is generated from the
/// catalog, so it always matches what the validator accepts.
enum Guide {
    static var text: String {
        intro + "\n" + componentReference + "\n" + functionReference + "\n" + actionReference + "\n" + charts + "\n" + example
    }

    static let intro = """
    # Writing Doubledecker decks

    A deck is a screen in Doubledecker: an A2UI v1.0 surface (a component tree
    plus a data model) that the app draws with native macOS controls. Decks can
    hold live terminals, so a deck is both a dashboard and a workspace.

    ## How to write one

    Every write goes through the Doubledecker daemon, which validates it and
    rejects it with a list of problems if anything is wrong. Fix them and try
    again. Never edit deck files directly.

    - MCP: `apply_a2ui {deck, messages}`; `check_a2ui` to validate without applying.
    - Shell: `ddeck apply <deck> <file>` (or `-` for stdin); `ddeck check <file>`.

    `messages` is a list of A2UI messages:

    - `{"version": "1.0", "createSurface": {"surfaceId": "<deck>", "components": [...], "dataModel": {...}}}`
      creates or replaces a deck. The first write to a new deck must be this.
    - `{"version": "1.0", "updateComponents": {"surfaceId": "<deck>", "components": [...]}}`
      adds or replaces components by id.
    - `{"version": "1.0", "updateDataModel": {"surfaceId": "<deck>", "path": "/stats/open", "value": 12}}`
      changes data only. Prefer this for refreshes: build the layout once, then
      update the data it binds to.

    There's no message to delete a component: to remove some, send a fresh
    createSurface with the whole deck.

    ## Components

    Components are a flat list. Each has an `id` and a `component` type; the
    top one has id `root`. Containers refer to their children by id:
    `"child": "header"` or `"children": ["a", "b"]`.

    Repeat a component for every item of a data-model list with a template:
    `"children": {"path": "/prs", "componentId": "prRow"}`. Inside the template,
    relative paths read from the current item: `{"@path": "title"}`.

    ## Data binding

    Any dynamic value can be a literal, a binding `{"@path": "/stats/open"}`
    (a JSON Pointer into the data model), or a function call
    `{"@call": "formatString", "args": {"value": "${/stats/open} open"}}`.

    ## Terminals

    Doubledecker owns these data-model paths on every deck:

    - `/terminals`: the terminals on the deck, a list of `{"session": "<id>"}`.
    - `/selected`: the session id a pane is showing, if the deck uses one.

    Bind to them (e.g. a List over /terminals with a Terminal in its template),
    but don't set them in createSurface: replacing a deck keeps their values.
    Use the MCP tools `place_terminal` and `new_terminal`, or the actions below,
    to change them.

    Write `title` at the top of the data model to name the deck: `"dataModel": {"title": "Reviews"}`.

    ## Terminals for items (reviews, tickets, incidents)

    When a deck lists things the user works on one at a time, give each item
    a button that opens its terminal with `newTerminal`, and say what it's for:

    - `key`: the item's id (a PR number). Clicking again returns to that
      terminal instead of starting another.
    - `data`: details stored on its `/terminals` entry, such as
      `{"title": …, "author": …, "url": …}`. Values can be bindings to the item.
    - `ask: true`: the user sees the command and folder first and can change
      them, for example to pick which checkout to review in.

    Then decorate terminals with their entry's details. `/selectedTerminal`
    is the entry for `/selected`, so a pane can label the terminal it shows:

    ```json
    {"id": "root", "component": "Split", "children": ["items", "pane"]},
    {"id": "items", "component": "List", "children": {"path": "/prs", "componentId": "card"}, "width": 380},
    {"id": "card", "component": "Card", "child": "cardBody"},
    {"id": "cardBody", "component": "Column", "children": ["cardTitle", "cardMeta", "review"]},
    {"id": "cardTitle", "component": "Text", "text": {"@path": "title"}},
    {"id": "cardMeta", "component": "Text", "variant": "caption", "text": {"@call": "formatString", "args": {"value": "${author} · +${additions} −${deletions}"}}},
    {"id": "review", "component": "Button", "child": "reviewLabel", "action": {"event": {"name": "newTerminal", "context": {
      "key": {"@path": "number"}, "title": {"@path": "title"}, "cwd": "~/code/app", "ask": true,
      "command": {"@call": "formatString", "args": {"value": "claude '/review ${number}'"}},
      "data": {"title": {"@path": "title"}, "author": {"@path": "author"}, "url": {"@path": "url"}}}}}},
    {"id": "reviewLabel", "component": "Text", "text": "Review"},
    {"id": "pane", "component": "Column", "children": ["paneTitle", "paneLink", "term"]},
    {"id": "paneTitle", "component": "Text", "text": {"@call": "formatString", "args": {"value": "### ${/selectedTerminal/title}"}}},
    {"id": "paneLink", "component": "Link", "text": "Open on GitHub", "url": {"@path": "/selectedTerminal/url"}},
    {"id": "term", "component": "Terminal", "session": {"@path": "/selected"}, "weight": 1}
    ```

    Or show every open terminal with its details: a List over /terminals whose
    template is a Card holding the entry's title and a Terminal with a
    `height`. Don't list terminals without saying what they're for.

    ## Questions

    Agents ask the user things with the MCP tool `ask_user` (or `ddeck ask` in
    a shell), and get the answer back. Questions show in Doubledecker's
    "Waiting on you" list, and on decks through a third live path:

    - `/questions`: questions for this deck (addressed to it, or from a
      session on it), a list of `{"id", "prompt", "session", "asker", "askedAt"}`.

    ## Skills

    A deck can have a skill: instructions Doubledecker runs with Claude Code
    on a schedule (or a command that prints A2UI messages), so the deck keeps
    itself up to date. Set one with the MCP tool `set_skill` {deck, prompt,
    every, model, cwd, tools}. Write the prompt as instructions for each run:
    what to fetch, how, and what to show. Runs get these same tools.

    `/skill` is live on every deck with a skill: `{"running", "every",
    "lastRunAt", "nextRunAt", "ok", "summary"}`. Bind a RelativeTime to
    `/skill/lastRunAt` to show when it last updated, and give a Button the
    `refresh` action to run it now.

    Show questions with a List over /questions whose template is
    `{"component": "Question", "question": {"@path": "id"}}`. Don't write
    /questions yourself; it's filled in live and never saved.

    ## Layout tips

    - Fill space with `weight` (like flex-grow). Give scrolling things a `height`.
    - Split makes resizable panes; Grid suits dashboards of Cards and Stats.
    - Keep text short and use Badge, Stat and Table for structured data.
    - Make the root a List when the deck may be taller than the window.
    - Don't repeat a Section's title as the chart's title inside it.
    - A deck whose root is a List, Split, Tabs or Table, or a Column with a
      weighted child, fills the window, and its lists and tables scroll. Any
      other deck scrolls as a whole when it's taller than the window.
    - A few dense sections read better than one card per item.
    - Only show a Terminal or TerminalPreview for sessions that exist (from
      /terminals or new_terminal). A preview with an empty session shows nothing.
    - Tones: neutral, info, success, warning, danger, working.

    """

    static var componentReference: String {
        var lines = ["## Component reference", ""]
        lines.append("Every component also takes: " + Catalog.commonProps.filter { !$0.name.hasPrefix("@") }
            .map { "`\($0.name)` (\($0.doc))" }.joined(separator: ", ") + ".")
        lines.append("")
        for group in Catalog.Group.allCases {
            lines.append("### \(group.rawValue)")
            lines.append("")
            for component in Catalog.components where component.group == group {
                lines.append("**\(component.name)**: \(component.doc)")
                for prop in component.props {
                    lines.append("  - `\(prop.name)`\(prop.required ? " (required)" : ""): \(kindName(prop.kind)). \(prop.doc)")
                }
                lines.append("")
            }
        }
        return lines.joined(separator: "\n")
    }

    static var functionReference: String {
        var lines = ["## Functions", "", "Call with `{\"@call\": \"name\", \"args\": {…}}`.", ""]
        for function in Catalog.functions {
            let args = function.args.map { "\($0.name)\($0.required ? "" : "?")" }.joined(separator: ", ")
            lines.append("- `\(function.name)(\(args))`: \(function.doc)")
        }
        return lines.joined(separator: "\n") + "\n"
    }

    static var actionReference: String {
        var lines = [
            "## Actions",
            "",
            "A Button's `action` (or a Table's `rowAction`) is `{\"event\": {\"name\": \"…\", \"context\": {…}}}`.",
            "Context values can be bindings; inside templates they're relative to the item.",
            "",
        ]
        for action in Catalog.actions {
            let context = action.context.map { "\($0.name)\($0.required ? "" : "?")" }.joined(separator: ", ")
            lines.append("- `\(action.name)`\(context.isEmpty ? "" : " {\(context)}"): \(action.doc)")
        }
        lines.append("- `{\"functionCall\": {\"@call\": \"openUrl\", \"args\": {\"url\": …}}}` also opens a URL.")
        return lines.joined(separator: "\n") + "\n"
    }

    static let charts = """
    ## Charts

    `Chart.spec` is Vega-Lite, drawn natively. Bind the rows with the Chart's
    `data` ({"@path": "/series"}), so a refresh only updates the data model.

    Supported:
    - mark: \(VegaLite.MarkType.allCases.map(\.rawValue).joined(separator: ", ")) (string or {"type", "interpolate", "point", "opacity", "color", "innerRadius", "cornerRadius"})
    - encoding channels: \(VegaLite.Channel.allCases.map(\.rawValue).joined(separator: ", "))
    - field types: quantitative, temporal, nominal, ordinal (always give `type`)
    - aggregate: \(VegaLite.Aggregate.allCases.map(\.rawValue).joined(separator: ", "))
    - timeUnit: \(VegaLite.TimeUnit.allCases.map(\.rawValue).joined(separator: ", "))
    - layer (marks sharing data, e.g. a line plus a threshold rule with {"datum": 100}),
      title, height, axis title / axis: null, legend: null, scale.domain, stack: "normalize",
      xOffset for grouped bars.

    Not supported: transform, params/selections, facet, concat/repeat, bin,
    data.url, projections. Prepare the rows yourself instead. Temporal values
    are ISO 8601 strings or milliseconds since 1970.

    """

    static let example = """
    ## Example: a PR review deck

    ```json
    [{"version": "1.0", "createSurface": {"surfaceId": "reviews", "components": [
      {"id": "root", "component": "Split", "children": ["side", "pane"]},
      {"id": "side", "component": "Column", "children": ["stats", "table"], "width": 420},
      {"id": "stats", "component": "Row", "children": ["waiting", "oldest"]},
      {"id": "waiting", "component": "Stat", "label": "Waiting on you", "value": {"@path": "/summary/count"}, "weight": 1},
      {"id": "oldest", "component": "Stat", "label": "Oldest", "value": {"@path": "/summary/oldest"}, "weight": 1},
      {"id": "table", "component": "Table", "rows": {"@path": "/prs"}, "weight": 1,
       "columns": [{"title": "PR", "value": {"@path": "title"}}, {"title": "CI", "componentId": "ci", "width": 80}],
       "rowAction": {"event": {"name": "newTerminal", "context": {"cwd": {"@path": "repoPath"}, "command": {"@path": "reviewCommand"}, "title": {"@path": "title"}}}}},
      {"id": "ci", "component": "Badge", "text": {"@path": "ci"}, "tone": {"@path": "ciTone"}},
      {"id": "pane", "component": "Terminal", "session": {"@path": "/selected"}, "weight": 1}
    ], "dataModel": {"title": "Reviews", "summary": {"count": "3", "oldest": "2 days"},
      "prs": [{"title": "#412 Retry flaky uploads", "ci": "passing", "ciTone": "success",
               "repoPath": "~/code/app", "reviewCommand": "claude 'Review PR 412'"}]}}}]
    ```

    Later, refresh just the data:
    `[{"version": "1.0", "updateDataModel": {"surfaceId": "reviews", "path": "/prs", "value": [...]}}]`
    """

    static func kindName(_ kind: Catalog.Kind) -> String {
        switch kind {
        case .dynamicString: "DynamicString"
        case .dynamicNumber: "DynamicNumber"
        case .dynamicBool: "DynamicBoolean"
        case .dynamicStringList: "DynamicStringList"
        case .dynamicList: "DynamicList"
        case .dynamicAny: "DynamicValue"
        case let .binding(inner): "binding (\(kindName(inner)))"
        case .literalString: "string"
        case .number: "number"
        case .integer: "integer"
        case .bool: "boolean"
        case let .oneOf(options): options.map { "\"\($0)\"" }.joined(separator: " | ")
        case .child: "component id"
        case .childList: "ChildList"
        case .action: "Action"
        case .tabs: "tabs"
        case .options: "options"
        case .tableColumns: "columns"
        case .vegaLite: "Vega-Lite spec"
        case .icon: "icon name"
        case .json: "JSON"
        }
    }
}
