#if DEBUG
    import AppKit
    import Foundation
    import SwiftUI

    /// Debug builds only: lets scripts inspect and steer the app without
    /// screen recording or UI scripting.
    ///
    ///   coops.doubledecker.debug.dump    writes /tmp/doubledecker-debug.json
    ///   coops.doubledecker.debug.select  object "deck:<id>" or "terminal:<id>"
    ///   coops.doubledecker.debug.action  object "shuffle" or "select:<session>"
    ///   coops.doubledecker.debug.delete  object "<deck>": deletes it as the confirmation alert does
    @MainActor
    enum DebugHooks {
        private static var observers: [NSObjectProtocol] = []
        /// Each shown deck's content height against its window, for checking scrolling.
        static var layout: [String: String] = [:]
        static var contentHeights: [String: Int] = [:]
        static var viewportHeights: [String: Int] = [:]

        static func install(_ app: AppModel) {
            let center = DistributedNotificationCenter.default()
            observers.append(center.addObserver(
                forName: .init("coops.doubledecker.debug.dump"), object: nil, queue: .main
            ) { _ in
                MainActor.assumeIsolated { dump(app) }
            })
            observers.append(center.addObserver(
                forName: .init("coops.doubledecker.debug.snapshot"), object: nil, queue: .main
            ) { note in
                let spec = note.object as? String ?? ""
                MainActor.assumeIsolated { snapshot(spec, app) }
            })
            observers.append(center.addObserver(
                forName: .init("coops.doubledecker.debug.answer"), object: nil, queue: .main
            ) { note in
                let spec = note.object as? String ?? ""
                MainActor.assumeIsolated { answer(spec, app) }
            })
            observers.append(center.addObserver(
                forName: .init("coops.doubledecker.debug.newdeck"), object: nil, queue: .main
            ) { note in
                let spec = note.object as? String ?? ""
                MainActor.assumeIsolated { newDeck(spec, app) }
            })
            observers.append(center.addObserver(
                forName: .init("coops.doubledecker.debug.event"), object: nil, queue: .main
            ) { note in
                // {"deck", "name", "context"}: runs a deck action as a button would.
                let spec = note.object as? String ?? ""
                MainActor.assumeIsolated {
                    guard let value = try? JSONDecoder().decode(JSONValue.self, from: Data(spec.utf8)),
                          let deck = value["deck"]?.string.flatMap({ app.decks.deck($0) }),
                          let name = value["name"]?.string else { return }
                    if name == "_cancelPending" { app.pendingTerminal = nil; return }
                    Task { await app.perform(A2Event(name: name, context: value["context"]?.object ?? [:]), in: deck) }
                }
            })
            observers.append(center.addObserver(
                forName: .init("coops.doubledecker.debug.delete"), object: nil, queue: .main
            ) { note in
                let id = note.object as? String ?? ""
                MainActor.assumeIsolated {
                    if let deck = app.decks.deck(id) { Task { await app.delete(deck) } }
                }
            })
            observers.append(center.addObserver(
                forName: .init("coops.doubledecker.debug.action"), object: nil, queue: .main
            ) { note in
                let spec = note.object as? String ?? ""
                MainActor.assumeIsolated { perform(spec, app) }
            })
            observers.append(center.addObserver(
                forName: .init("coops.doubledecker.debug.select"), object: nil, queue: .main
            ) { note in
                let target = note.object as? String ?? ""
                MainActor.assumeIsolated {
                    if target.hasPrefix("deck:") {
                        app.selection = .deck(String(target.dropFirst(5)))
                    } else if target.hasPrefix("question:") {
                        app.selection = .question(String(target.dropFirst(9)))
                    } else if target.hasPrefix("terminal:") {
                        app.selection = .terminal(String(target.dropFirst(9)))
                    }
                }
            })
        }

        /// "<deck>:<component>[:<width>]": draws that component with
        /// ImageRenderer to /tmp/doubledecker-snapshot.png. AppKit-backed
        /// views (tables, terminals, tabs) come out blank.
        static func snapshot(_ spec: String, _ app: AppModel) {
            let parts = spec.split(separator: ":").map(String.init)
            guard parts.count >= 2, let deck = app.decks.deck(parts[0]), let surface = deck.surface else { return }
            let width = parts.count > 2 ? Double(parts[2]) ?? 900 : 900
            let view = A2Node(context: A2Context(surface: surface, perform: { _ in }), id: parts[1], scope: "")
                .environment(app)
                .padding(16)
                .frame(width: width, alignment: .topLeading)
                .background(Color(nsColor: .windowBackgroundColor))
            let renderer = ImageRenderer(content: view)
            renderer.scale = 2
            if let image = renderer.nsImage, let tiff = image.tiffRepresentation,
               let png = NSBitmapImageRep(data: tiff)?.representation(using: .png, properties: [:]) {
                try? png.write(to: URL(fileURLWithPath: "/tmp/doubledecker-snapshot.png"))
            }
        }

        /// "<question>:<answer>": answers through the same path as the card's buttons.
        static func answer(_ spec: String, _ app: AppModel) {
            let parts = spec.split(separator: ":", maxSplits: 1).map(String.init)
            guard parts.count == 2, let question = app.daemon.question(parts[0]) else { return }
            Task { await app.answer(question, parts[1]) }
        }

        /// JSON {"id", "title", "prompt", "every"}: creates a deck exactly as New Deck does.
        static func newDeck(_ spec: String, _ app: AppModel) {
            guard let value = try? JSONDecoder().decode(JSONValue.self, from: Data(spec.utf8)),
                  let id = value["id"]?.string else { return }
            var skill = SkillConfig()
            skill.prompt = value["prompt"]?.string ?? ""
            skill.every = value["every"]?.string.flatMap(SkillConfig.parseDuration)
            skill.tools = value["tools"]?.array?.compactMap(\.string) ?? []
            skill.cwd = value["cwd"]?.string
            Task { _ = await app.createDeck(id: id, title: value["title"]?.string ?? id, skill: skill) }
        }

        /// "shuffle", or "select:<session>": runs a deck action on the shown deck
        /// exactly as its button would.
        static func perform(_ spec: String, _ app: AppModel) {
            guard let deck = app.selectedDeck else { return }
            let parts = spec.split(separator: ":", maxSplits: 1).map(String.init)
            var context: [String: JSONValue] = [:]
            if parts.count == 2 { context["session"] = .string(parts[1]) }
            Task { await app.perform(A2Event(name: parts[0], context: context), in: deck) }
        }

        private static func dump(_ app: AppModel) {
            let hosts: [[String: Any]] = app.registry.allHosts.map { host in
                let text = host.viewportText() ?? ""
                let lines = text.split(separator: "\n", omittingEmptySubsequences: false)
                    .map { String($0).trimmingCharacters(in: .whitespaces) }
                    .filter { !$0.isEmpty }
                return [
                    "session": host.sessionId,
                    "inWindow": host.view.window != nil,
                    "size": "\(Int(host.view.frame.width))x\(Int(host.view.frame.height))",
                    "firstLines": Array(lines.prefix(4)),
                    "lastLines": Array(lines.suffix(3)),
                ]
            }
            let decks: [[String: Any]] = app.decks.decks.map { deck in
                [
                    "id": deck.id,
                    "revision": deck.revision,
                    "members": deck.members,
                    "errors": deck.errors.map(\.description),
                    "broken": deck.surface == nil,
                    "skill": deck.snapshot.skill.map { "\($0.running ? "running" : "idle") \($0.lastRun?.ok.map { $0 ? "ok" : "failed" } ?? "-") \($0.lastRun?.summary ?? "")" } ?? "none",
                ]
            }
            let report: [String: Any] = [
                "selection": "\(String(describing: app.selection))",
                "connected": app.daemon.isConnected,
                "sessions": app.daemon.sessions.map(\.id),
                "unplaced": app.unplaced.map(\.id),
                "questions": app.daemon.questions.map { "\($0.id): \($0.prompt)" },
                "dockBadge": NSApp.dockTile.badgeLabel ?? "",
                "pendingTerminal": app.pendingTerminal.map { "\($0.title ?? "") in \($0.cwd ?? "~")" } ?? "",
                "layout": layout.mapValues { $0 },
                "contentHeights": contentHeights,
                "viewportHeights": viewportHeights,
                "decks": decks,
                "hosts": hosts,
            ]
            if let data = try? JSONSerialization.data(withJSONObject: report, options: [.prettyPrinted, .sortedKeys]) {
                try? data.write(to: URL(fileURLWithPath: "/tmp/doubledecker-debug.json"))
            }
        }
    }
#endif
