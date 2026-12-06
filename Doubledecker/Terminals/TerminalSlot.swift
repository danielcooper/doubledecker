import AppKit
import GhosttyTerminal
import SwiftUI

/// A place in a layout where a session's terminal is shown. The slot borrows
/// the session's cached view: it moves the view in when it appears and lets
/// go when SwiftUI throws the slot away, without ever recreating it.
struct TerminalSlot: NSViewRepresentable {
    let sessionId: String
    let registry: TerminalRegistry

    func makeNSView(context _: Context) -> SlotContainer {
        SlotContainer()
    }

    func updateNSView(_ container: SlotContainer, context _: Context) {
        container.mount(registry.host(for: sessionId).view)
    }

    static func dismantleNSView(_ container: SlotContainer, coordinator _: ()) {
        container.unmount()
    }
}

final class SlotContainer: NSView {
    private weak var mounted: TerminalView?

    override var isFlipped: Bool { true }

    func mount(_ terminal: TerminalView) {
        if terminal.superview === self {
            return
        }
        unmount()
        let hadFocus = terminal.window?.firstResponder === terminal
        terminal.removeFromSuperview()
        terminal.frame = bounds
        terminal.autoresizingMask = [.width, .height]
        addSubview(terminal)
        mounted = terminal
        needsLayout = true
        if hadFocus || window?.firstResponder == nil || window?.firstResponder === window {
            DispatchQueue.main.async { [weak terminal] in
                guard let terminal, let window = terminal.window else { return }
                window.makeFirstResponder(terminal)
            }
        }
    }

    func unmount() {
        if let mounted, mounted.superview === self {
            mounted.removeFromSuperview()
        }
        mounted = nil
    }

    override func layout() {
        super.layout()
        if let mounted, mounted.superview === self {
            mounted.frame = bounds
            mounted.fitToSize()
        }
    }
}
