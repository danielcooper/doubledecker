# Doubledecker

A Mac app for working with lots of agent terminals without losing any of them.

![Doubledecker icon](Doubledecker/Media.xcassets/AppIcon.appiconset/icon_256.png)

It has two decks:

- **Upper deck: decks.** Each deck is an [A2UI v1.0](https://a2ui.org) surface,
  drawn with native SwiftUI and AppKit controls. Terminals are just another
  component, so a deck can lay out its terminals however suits the work, next
  to stats, tables, charts and notes. Agents write decks through the daemon.
- **Lower deck: always there.** The sidebar's *Waiting on you*, *Unplaced* and *All terminals*
  lists, and the `ddeck` command, come straight from the daemon and never
  from generated UI. A terminal is always on a deck or under Unplaced, and
  always under All terminals, even when a deck is broken.

## Download

Get the latest `Doubledecker-<version>.zip` from Releases, unzip it and move
**Doubledecker.app** to Applications. Requires macOS 15 or later.

To use `ddeck` from your shell, link it from the app:

```bash
ln -sf /Applications/Doubledecker.app/Contents/MacOS/ddeck ~/.local/bin/ddeck
```

### Opening it the first time

Builds aren't signed with an Apple Developer ID or notarised, so macOS blocks the
first launch:

1. Open Doubledecker. macOS says it can't verify the developer; click **Done**.
2. Open **System Settings → Privacy & Security**, scroll down, and click **Open
   Anyway** next to the message about Doubledecker.
3. Confirm with your password. After that it opens normally.

Alternatively, in Terminal:

```bash
xattr -dr com.apple.quarantine /Applications/Doubledecker.app
```

## How it fits together

```
ddeck daemon ── owns every terminal (PTY + scrollback) and every deck
   │  Unix socket: ~/Library/Application Support/Doubledecker/ddeck.sock
   ├── Doubledecker.app   watches sessions and decks; one attach per terminal view
   ├── ddeck mcp          MCP server for agents (stdio)
   └── ddeck …            the CLI: attach from any terminal or over SSH
```

- **`ddeck`** is one binary: the CLI, the daemon (`ddeck daemon`), the MCP
  server (`ddeck mcp`), and the small `_exec` step that gives each shell its
  controlling terminal. The app ships it in `Contents/MacOS` and starts the
  daemon if it isn't running. Sessions outlive the app (not the daemon).
- **The daemon is the only writer of decks.** Agents, the CLI and the app
  all send A2UI messages to it. Each write is validated against the catalog
  and applied whole or not at all, so concurrent writers can't corrupt a
  deck. Decks are saved in `~/.config/doubledecker/decks/<id>.json`
  (`$XDG_CONFIG_HOME` and `DDECK_DECKS` are respected). Hand edits are
  picked up within a second; if one is broken, the last good version stays
  on screen and the problems are shown.
- **Deleting a deck** (right-click it in the sidebar, Deck → Delete Deck…,
  ⌘⌫, or `ddeck delete`) moves its file and skill to the Trash, so it can be
  undone by moving them back. Its terminals keep running, under Unplaced.
- **Doubledecker owns data-model paths on every deck**: `/terminals`
  (`[{"session": id}]`) and `/selected`, which a fresh `createSurface`
  keeps, and `/questions`, which the daemon fills in live and never saves.
- **Terminal views are cached per session** (`TerminalRegistry`). A deck's
  `Terminal` component borrows the cached libghostty view through
  `TerminalSlot`, which moves it in and out of layouts and never recreates
  it. Data updates, layout changes and full replacements don't reset a terminal.

## Skills

A deck can have a **skill**: instructions that Doubledecker runs on a
schedule so the deck keeps itself up to date, like "the PRs I need to
review, every 20 minutes, with Haiku". Click **Edit** on any deck (or
**New Deck…**, ⌘⇧N) to write the prompt and choose:

- **Refresh**: every N minutes, hours or days, or only when asked.
- **Runner**: Claude Code with a model (Haiku, Sonnet, Opus), or a command
  that prints A2UI messages (validated and applied; no model, no cost).
- **Working folder.**
- **Permissions** for Claude runs:
  - *Let Claude decide* (the default) uses Claude Code's auto mode, where a
    safety check approves routine actions and blocks risky ones.
  - *Only the tools I choose* allows ddeck's tools plus those you tick:
    Claude Code's file and web tools, the command-line tools installed on
    your Mac (gh, git, kubectl…) and your Claude Code MCP servers, or any
    rule you type, like `Bash(gh pr list:*)`.
  - *Allow everything* skips permission checks. Anything a run reads could
    steer it, so keep it for skills that read sources you trust.

Leave the prompt empty and the deck has no skill: it only changes when
agents (over MCP), `ddeck apply` or its buttons change it.

The daemon runs skills, so decks refresh while the app is closed. A run
reads the deck, rebuilds the layout only if it needs to (otherwise it sends
fresh data), and fixes anything the validator rejects. The toolbar shows
when it last ran; click to run it now. Each run's output is kept in
`~/Library/Application Support/Doubledecker/skills/<deck>.log`.

Skills are saved next to their deck as `<deck>.skill.md`, so you can edit
them by hand:

```markdown
---
every: 20m
runner: claude
model: haiku
permissions: tools
cwd: ~/code/app
tools: Bash(gh pr list:*), Bash(gh pr view:*)
---

List the open PRs where I'm a requested reviewer…
```

Decks can show their skill's state through the live `/skill` path
(`running`, `lastRunAt`, `nextRunAt`, `ok`, `summary`), and a Button with
the `refresh` action runs it. Agents can give decks skills with the MCP
tool `set_skill`.

`claude` is found on your PATH or in the usual install places. Set
`DDECK_CLAUDE` in the daemon's environment if yours is somewhere else.

## Questions

Agents (or scripts) ask you things, and wait for the answer:

```sh
ddeck ask -o Ship -o Wait --detail "CI is green." "Ship #412?"   # prints the answer
ddeck ask --deliver terminal -o yes -o no "Continue?"          # types it into $DDECK_SESSION
```

or the MCP tool `ask_user`. Questions live in the daemon, not in deck files.
They show:

- in the sidebar's **Waiting on you** section (native, so never lost), which
  opens the question with the asking terminal underneath;
- on decks, through `/questions`, the questions addressed to that deck or
  asked from a session on it (`Question` component, usually a template);
- on the Dock badge, and as a notification whose buttons and reply box
  answer it without switching apps.

The answer goes back to the waiting asker, or with `--deliver terminal` it's
typed into the asking session followed by Return. That's for programs
waiting at a prompt. If the asker stops waiting (Ctrl-C, a timeout), its
question is withdrawn. MCP askers that time out leave the question up and
check later with `get_answer`.

## The catalog

`Shared/A2UI/Catalog.swift` defines every component, function and action
once. It drives the validator (`ddeck check`), the agent guide
(`ddeck guide`) and a JSON Schema (`ddeck schema`). The app's renderer
implements it in `Doubledecker/A2UI/`.

| Group | Components |
| --- | --- |
| Layout | Row, Column, List, **Grid**, **Split**, **Section**, Card, Tabs, Modal, Divider, **Spacer** |
| Content | Text, **Markdown**, **Code**, **Diff**, Image, Icon (A2UI names or any SF Symbol), **Avatar**, **Link**, **RelativeTime**, Video, AudioPlayer |
| Data | **Badge**, **Stat**, **Progress**, **KeyValue**, **Table**, **Chart**, **Notice**, **EmptyState** |
| Input | Button, TextField, CheckBox, ChoicePicker, Slider, DateTimeInput |
| Terminals and agents | **Terminal**, **TerminalPreview**, **SessionLabel**, **AgentStatus**, **Question** |

Bold ones are Doubledecker's own; the rest are A2UI's basic catalog. Every
component also takes `weight`, `width` and `height`. Input values are written
back to the deck's data model, so agents can read what was entered.

**Charts** are [Vega-Lite](https://vega.github.io/vega-lite/), drawn natively
with Swift Charts. The subset covers line, area, bar (stacked, grouped or
normalised), point, rule, rect (heatmaps), arc (pie and donut) and text
marks. It supports x, y, color, theta, size, xOffset and text channels,
aggregates, time units, layers, axis titles and domains. Transforms,
selections, facets, concat and bins are rejected by name, with a hint to
prepare the data instead. A Chart's `data` is an A2UI binding, so a refresh
only updates the data model.

**Functions**: formatString, formatNumber, formatCurrency, formatDate,
relativeTime, pluralize, count, equals, and/or/not, and A2UI's checks
(required, regex, length, numeric, email), plus `@index` in templates.

**Terminals for items.** A deck that lists things to work on (reviews,
tickets) gives each a button with `newTerminal`. With `key` (e.g. the PR
number), clicking again returns to that item's terminal instead of starting
another. With `data`, details like the PR's title, author and link are
stored on the terminal's `/terminals` entry, so the deck can show them
around the terminal; `/selectedTerminal` is the selected one's entry. With
`ask`, you see the command and folder first and can change them, choosing
from recent folders or any other.

**Actions**: newTerminal (with cwd, command, title, deck, key, data, ask), select, remove,
kill, shuffle, set, openURL, copy, sendToTerminal and refresh. Unknown names
show a notice; later they'll go to the deck's skill.

The **Gallery** deck uses every component. It's the renderer's test and a
reference for agents.

## For agents

```sh
claude --mcp-config '{"mcpServers": {"ddeck": {"command": "/path/to/ddeck", "args": ["mcp"]}}}'
```

| MCP tool | |
| --- | --- |
| `read_guide` (also the `ddeck://guide` resource) | the format, every component, functions, actions, charts |
| `apply_a2ui {deck, messages}` | create or change a deck; rejected with a list of problems if anything is wrong |
| `check_a2ui {messages, deck?}` | validate without applying |
| `get_deck`, `list_decks`, `delete_deck` | |
| `list_terminals`, `read_terminal {session, lines}` | sessions with deck membership, and their recent output as text |
| `new_terminal {cwd, command, title, deck}`, `place_terminal {session, deck?}`, `rename_terminal`, `send_to_terminal` | |
| `ask_user {prompt, options, allow_text, detail, deck, session, wait_seconds}`, `get_answer`, `list_questions` | ask the user and wait for the answer |
| `set_skill {deck, prompt, every, model, cwd, tools, run_now}`, `get_skill`, `run_skill` | give a deck a skill that keeps it up to date |

With only this server and read-only shell tools, Claude Haiku built a repo
dashboard (stats, a bound bar chart, a table and a summary) in about 40
seconds, and validation passed on the first try. Asked to check with the user
first, it called `ask_user`, got the answer and built a deck to suit in 22 seconds.

## ddeck

```
ddeck ls | new [-t title] [-C dir] [-a] [-- command…] | attach <id> | kill <id>
ddeck rename <id> <title> | tail <id> [-n lines] | send <id> <text>
ddeck decks | show <deck> | apply <deck> <file|-> | check [--deck d] <file|-> | delete <deck>
ddeck place <session> <deck|-> | guide | schema | mcp | daemon | stop
ddeck ask [options] <prompt> | questions | answer <q> <text> | dismiss <q>
ddeck skill <deck> | run <deck> | log <deck>
```

Ids can be shortened to any unique prefix. `Ctrl-\` detaches from `attach`.
Set `DDECK_SOCKET` (and `DDECK_DECKS`) to run a separate daemon, e.g. in tests.

## Building from source

Needs Xcode 26. The project uses [XcodeGen](https://github.com/yonaskolb/XcodeGen)
to generate the Xcode project from `project.yml`.

```sh
brew install xcodegen
xcodegen generate
xcodebuild -project Doubledecker.xcodeproj -scheme Doubledecker \
  -derivedDataPath build -allowProvisioningUpdates build
open build/Build/Products/Debug/Doubledecker.app
```

Run the tests (the validator, deck documents, the wire protocol, terminal
text and data binding) with the same command and `test` instead of `build`.

The default decks live in `Decks/`. After editing one, run
`Tools/embed-decks.sh`, which embeds them in the binary so the daemon can
install them on first run. CI fails if the embedded copy is out of date.

The app icon is drawn in code. To change it, edit `Tools/MakeIcon.swift`,
then regenerate the PNGs:

```sh
swiftc -O Tools/MakeIcon.swift -o /tmp/makeicon && /tmp/makeicon Doubledecker/Media.xcassets/AppIcon.appiconset
```

Every push to `main` builds an ad hoc signed Apple Silicon app on GitHub
Actions and keeps it as an artifact. Pushing a `v*` tag builds a universal
app (Apple Silicon and Intel) and publishes it as a release. Changes that
only touch Markdown or the licence don't trigger a build.

## Debug hooks

Debug builds listen for distributed notifications, so scripts can drive and
inspect the app without screen recording:

- `coops.doubledecker.debug.dump` writes `/tmp/doubledecker-debug.json`: the
  decks, and for every cached terminal whether it's mounted and what
  libghostty is showing.
- `coops.doubledecker.debug.snapshot`, object `<deck>:<component>[:<width>]`,
  draws that component with ImageRenderer to `/tmp/doubledecker-snapshot.png`.
  AppKit-backed views (tables, scroll views, terminals, progress bars) come
  out blank.
- `coops.doubledecker.debug.select`, object `deck:<id>`, `terminal:<id>` or `question:<id>`.
- `coops.doubledecker.debug.answer`, object `<question>:<answer>`, answers
  through the same path as the card's buttons.
- `coops.doubledecker.debug.action`, object `shuffle` or `select:<session>`.

The daemon logs each attach and detach to
`~/Library/Application Support/Doubledecker/ddeck.log`. If a deck change
causes a new attach for a terminal that was already shown, its view was
recreated, which is a bug.

## Known gaps

- Reattaching replays raw scrollback (up to 2 MB); a full-screen program
  drawn at another size can look garbled until it redraws. TerminalPreview's
  plain text has the same limit.
- Sessions don't survive a daemon restart.
- `AgentStatus` means "output in the last 3 seconds"; real agent states
  (blocked, done) should come from Claude Code hooks.
- If one session is shown in two places at once, only the last one shows it.
- A skill's next-run time isn't kept across daemon restarts: after one,
  scheduled skills run again within about a minute.

## Licence

Copyright © 2026 Daniel Cooper.

Doubledecker is free software: you can redistribute it and/or modify it under the terms of the GNU General Public License as published by the Free Software Foundation, either version 3 of the License, or (at your option) any later version. See [LICENSE](LICENSE).
