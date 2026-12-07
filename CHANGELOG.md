# Changelog

Notable changes to Doubledecker. The format follows [Keep a Changelog](https://keepachangelog.com/en/1.1.0/),
and version numbers follow [semantic versioning](https://semver.org/spec/v2.0.0.html).

## [Unreleased]

First version: agent terminals that can't get lost, on decks that agents draw.

### Added

- **Terminals that outlive the app.** A daemon (`ddeck daemon`) owns every terminal and its
  scrollback. The app shows them with libghostty, and `ddeck attach` reaches them from any
  terminal or over SSH.
- **Decks.** Screens written in A2UI v1.0 and drawn with native controls, with live terminals
  as one of the components. Agents create and refresh them through the daemon, which
  validates every write and applies it whole or not at all.
- **About 40 components.** The A2UI basic catalog plus Grid, Split, Section, Markdown, Code,
  Diff, Avatar, Link, RelativeTime, Badge, Stat, Progress, KeyValue, Table, Notice,
  EmptyState, Terminal, TerminalPreview, SessionLabel, AgentStatus and Question.
- **Charts from Vega-Lite**, drawn natively with Swift Charts: lines, areas, stacked and
  grouped bars, points, rules, heatmaps, pies and donuts, with aggregates and layers.
- **Skills and schedules.** Every deck has an Edit button that opens its skill: what it should
  show, how often to refresh, and whether to run Claude Code (with a model and allowed tools)
  or a command. Claude runs use auto mode by default, or only the tools you tick from a list of
  Claude Code's tools, the command-line tools on your Mac and your MCP servers, or no checks at
  all. The daemon runs skills on their schedules, so decks stay current while the
  app is closed. New Deck makes a deck from a skill and runs it straight away. Leave the
  prompt empty and the deck is only changed by agents over MCP.
- **Terminals that know what they're for.** A deck's newTerminal action can attach details (a
  PR's title, author, link) to the terminal so the deck can show them around it, reuse one
  terminal per item with a `key`, and ask you to confirm the command and choose the folder.
- **Deleting decks** from the sidebar, the Deck menu (⌘⌫) or `ddeck delete`. The deck and its
  skill go to the Trash, and its terminals keep running under Unplaced.
- **Questions.** Agents and scripts ask with `ask_user` or `ddeck ask` and wait for the
  answer. Questions show in a "Waiting on you" list, on decks, on the Dock badge and as
  notifications you can answer from. An answer can also be typed into the asking terminal.
- **Never lose a terminal.** The sidebar's Waiting on you, Unplaced and All terminals lists
  come straight from the daemon, not from generated UI, so they work even when a deck is
  broken.
- **An MCP server** (`ddeck mcp`) for agents: write and check decks, read the guide, list,
  start, place, read and type into terminals, and ask questions.
- **`ddeck`**: `ls`, `new`, `attach`, `kill`, `rename`, `tail`, `send`, `decks`, `show`,
  `apply`, `check`, `place`, `ask`, `questions`, `answer`, `dismiss`, `guide`, `schema`.
- **Gallery, Workbench and Spikes** decks to start from.
