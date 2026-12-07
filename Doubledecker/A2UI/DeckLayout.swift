import Foundation

enum DeckLayout {
    /// Components that scroll or divide space themselves.
    private static let filling: Set<String> = ["List", "Split", "Tabs", "Table"]

    /// Whether a deck is built to fill the window (its root is a List, Split,
    /// Tabs or Table, or a Column with a weighted child) rather than being a
    /// stack of content that should scroll as a whole.
    @MainActor
    static func fillsWindow(_ surface: A2Surface) -> Bool {
        guard let root = surface.components["root"], let type = root["component"]?.string else { return false }
        if filling.contains(type) { return true }
        guard type == "Column" else { return false }
        let children = root["children"]?.array?.compactMap(\.string) ?? []
        return children.contains { surface.components[$0]?["weight"] != nil }
    }
}
