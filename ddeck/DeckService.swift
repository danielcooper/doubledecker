import Foundation

/// The daemon's decks. The daemon is the only writer: agents, the CLI and
/// the app all send changes here, where they're validated and applied one
/// at a time, then saved and broadcast. Files can still be edited by hand;
/// the service notices, validates the edit, and keeps the last good version
/// if it's broken. Confined to the daemon queue.
final class DeckService {
    struct Entry {
        var document: DeckDocument?
        var problems: [Problem] = []
        /// The file's bytes when last read or written, to spot outside edits.
        var fileData: Data?
    }

    private(set) var entries: [String: Entry] = [:]
    let directory: URL
    private let queue: DispatchQueue
    private var timer: DispatchSourceTimer?
    var onChange: (() -> Void)?
    /// Live data added to every deck's snapshot (not saved), by path:
    /// `/questions` and `/skill`.
    var overlay: ((String) -> [String: JSONValue])?
    var skillStatus: ((String) -> SkillStatus?)?

    init(queue: DispatchQueue) {
        self.queue = queue
        directory = DDeckPaths.decksDirectory
    }

    func start() {
        let fileManager = FileManager.default
        let isNew = !fileManager.fileExists(atPath: directory.path)
        try? fileManager.createDirectory(at: directory, withIntermediateDirectories: true)
        if isNew {
            migrateOldDecks()
            for deck in DefaultDecks.all where !fileManager.fileExists(atPath: url(deck.id).path) {
                try? Data(deck.json.utf8).write(to: url(deck.id))
            }
        }
        sync()
        // Sessions don't outlive the daemon, so any left on decks are gone.
        for id in entries.keys {
            if entries[id]?.document?.members.isEmpty == false {
                _ = update(id) { document in
                    document.dataModel.set(.array([]), at: "/terminals")
                    document.dataModel.set(.string(""), at: "/selected")
                }
            }
        }
        let timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(deadline: .now() + 1, repeating: 1)
        timer.setEventHandler { [weak self] in self?.sync() }
        timer.resume()
        self.timer = timer
    }

    /// The first test build kept decks under Application Support.
    private func migrateOldDecks() {
        let old = DDeckPaths.supportDirectory.appendingPathComponent("Decks", isDirectory: true)
        for file in (try? FileManager.default.contentsOfDirectory(at: old, includingPropertiesForKeys: nil)) ?? []
            where file.pathExtension == "json" {
            try? FileManager.default.copyItem(at: file, to: directory.appendingPathComponent(file.lastPathComponent))
        }
    }

    func url(_ id: String) -> URL {
        directory.appendingPathComponent("\(id).json")
    }

    static func isValidId(_ id: String) -> Bool {
        !id.isEmpty && id.count <= 64 && id.allSatisfy { $0.isLetter || $0.isNumber || $0 == "-" || $0 == "_" }
            && id.first != "-"
    }

    // MARK: Reading

    var snapshots: [DeckSnapshot] {
        entries.keys.sorted().map { snapshot($0)! }
    }

    func snapshot(_ id: String) -> DeckSnapshot? {
        guard let entry = entries[id] else { return nil }
        var members = entry.document?.members ?? []
        if entry.document == nil, let data = entry.fileData {
            members = Self.rescueSessionIds(String(decoding: data, as: UTF8.self))
        }
        var document = entry.document
        for (path, value) in overlay?(id) ?? [:] {
            document?.dataModel.set(value, at: path)
        }
        // /selectedTerminal: the /terminals entry of the selected session, so a
        // pane showing it can show what it's for.
        if let model = document?.dataModel {
            let selected = model.value(at: "/selected")?.string ?? ""
            let match = model.value(at: "/terminals")?.array?.first { $0["session"]?.string == selected }
            document?.dataModel.set(match ?? .null, at: "/selectedTerminal")
        }
        return DeckSnapshot(id: id, path: url(id).path, document: document, problems: entry.problems,
                            members: members, skill: skillStatus?(id))
    }

    /// Picks up files that were added, removed or edited outside the daemon.
    func sync() {
        let files = ((try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)) ?? [])
            .filter { $0.pathExtension == "json" }
        var changed = false
        var seen = Set<String>()
        for file in files {
            let id = file.deletingPathExtension().lastPathComponent
            guard Self.isValidId(id) else { continue }
            seen.insert(id)
            guard let data = try? Data(contentsOf: file) else { continue }
            if entries[id]?.fileData == data { continue }
            var entry = entries[id] ?? Entry()
            entry.fileData = data
            do {
                let messages = try DeckDocument.parseMessages(data)
                let result = DeckValidator.check(messages, applyingTo: nil)
                if let document = result.document {
                    entry.document = document
                }
                entry.problems = result.problems
            } catch {
                entry.problems = [Problem(.error, "\(id).json", "isn't valid JSON: \(error)")]
            }
            entries[id] = entry
            changed = true
            if entry.problems.hasErrors {
                daemonLog("deck \(id): the file has \(entry.problems.filter { $0.severity == .error }.count) errors\(entry.document == nil ? "" : "; keeping the last good version")")
            }
        }
        for id in entries.keys where !seen.contains(id) {
            entries[id] = nil
            changed = true
        }
        if changed { onChange?() }
    }

    // MARK: Writing

    struct Rejection: Error {
        let message: String
        let problems: [Problem]
    }

    /// Validates and applies A2UI messages, creating the deck if it's new.
    @discardableResult
    func apply(_ id: String, _ messages: [JSONValue]) throws(Rejection) -> (DeckSnapshot, [Problem]) {
        guard Self.isValidId(id) else {
            throw Rejection(message: "deck ids are letters, digits, - and _", problems: [])
        }
        let result = DeckValidator.check(messages, applyingTo: entries[id]?.document)
        guard let document = result.document else {
            let errors = result.problems.filter { $0.severity == .error }.count
            throw Rejection(message: "\(errors) problem\(errors == 1 ? "" : "s"); nothing was changed", problems: result.problems)
        }
        save(id, document, problems: [])
        return (snapshot(id)!, result.problems)
    }

    func check(_ id: String?, _ messages: [JSONValue]) -> [Problem] {
        DeckValidator.check(messages, applyingTo: id.flatMap { entries[$0]?.document }).problems
    }

    /// Moves the deck's file to the Trash, so a deletion can be undone.
    func delete(_ id: String) -> Bool {
        guard entries[id] != nil else { return false }
        Self.trash(url(id))
        entries[id] = nil
        onChange?()
        return true
    }

    /// Moves a file to the Trash, or deletes it if there's no Trash to use.
    static func trash(_ url: URL) {
        guard FileManager.default.fileExists(atPath: url.path) else { return }
        var trashed: NSURL?
        if (try? FileManager.default.trashItem(at: url, resultingItemURL: &trashed)) != nil {
            daemonLog("moved \(url.lastPathComponent) to \(trashed?.path ?? "the Trash")")
        } else {
            try? FileManager.default.removeItem(at: url)
            daemonLog("deleted \(url.lastPathComponent) (no Trash available)")
        }
    }

    private func save(_ id: String, _ document: DeckDocument, problems: [Problem]) {
        let data = Data(document.fileContents().utf8)
        try? data.write(to: url(id), options: .atomic)
        entries[id] = Entry(document: document, problems: problems, fileData: data)
        onChange?()
    }

    /// Changes a deck's data model directly (membership and selection).
    private func update(_ id: String, _ change: (inout DeckDocument) -> Void) -> Bool {
        guard var document = entries[id]?.document else { return false }
        let before = document
        change(&document)
        if document != before {
            save(id, document, problems: entries[id]?.problems.filter { $0.severity == .warning } ?? [])
        }
        return true
    }

    // MARK: Terminals on decks

    /// Puts a session on a deck. `entry` adds details to its /terminals
    /// entry (e.g. the review it's for); the session id always wins.
    func add(_ session: String, to id: String, select: Bool, entry: JSONValue? = nil) -> Bool {
        update(id) { document in
            var list = document.dataModel.value(at: "/terminals")?.array ?? []
            var fields = entry?.object ?? [:]
            fields["session"] = .string(session)
            if let index = list.firstIndex(where: { $0["session"]?.string == session }) {
                var merged = list[index].object ?? [:]
                merged.merge(fields) { _, new in new }
                list[index] = .object(merged)
            } else {
                list.append(.object(fields))
            }
            document.dataModel.set(.array(list), at: "/terminals")
            let selected = document.dataModel.value(at: "/selected")?.string ?? ""
            if select || selected.isEmpty {
                document.dataModel.set(.string(session), at: "/selected")
            }
        }
    }

    func remove(_ session: String, from id: String) -> Bool {
        update(id) { document in
            let list = document.dataModel.value(at: "/terminals")?.array ?? []
            let kept = list.filter { $0["session"]?.string != session }
            document.dataModel.set(.array(kept), at: "/terminals")
            if document.dataModel.value(at: "/selected")?.string == session {
                document.dataModel.set(.string(kept.first?["session"]?.string ?? ""), at: "/selected")
            }
        }
    }

    /// Moves a session onto one deck and off every other; nil unplaces it.
    func place(_ session: String, on target: String?) -> Bool {
        if let target, entries[target]?.document == nil { return false }
        for id in entries.keys where id != target {
            if entries[id]?.document?.members.contains(session) == true {
                _ = remove(session, from: id)
            }
        }
        if let target { return add(session, to: target, select: false) }
        return true
    }

    func forget(_ session: String) {
        for id in entries.keys where entries[id]?.document?.members.contains(session) == true {
            _ = remove(session, from: id)
        }
    }

    func decks(holding session: String) -> [String] {
        entries.keys.sorted().filter { entries[$0]?.document?.members.contains(session) == true }
    }

    private static func rescueSessionIds(_ text: String) -> [String] {
        guard let regex = try? NSRegularExpression(pattern: #""session"\s*:\s*"([0-9a-f]{4,})""#) else { return [] }
        let range = NSRange(text.startIndex..., in: text)
        return regex.matches(in: text, range: range).compactMap {
            Range($0.range(at: 1), in: text).map { String(text[$0]) }
        }
    }
}
