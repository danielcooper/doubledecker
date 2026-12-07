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

/// Holds a borrowed terminal view. A terminal can only be in one place, and
/// SwiftUI can keep a container alive (and keep updating it) after it has
/// left the window, so the rule is: a container that's on screen beats one
/// that isn't. Off-screen containers never take a terminal from an on-screen
/// one, and when the holder leaves the screen, another on-screen container
/// that wants the terminal takes it.
final class SlotContainer: NSView {
    /// The terminal this container wants to show.
    private var wanted: TerminalView?
    private static let all = NSHashTable<SlotContainer>.weakObjects()

    override var isFlipped: Bool { true }

    override init(frame: NSRect) {
        super.init(frame: frame)
        Self.all.add(self)
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) {
        fatalError("not used")
    }

    private var holds: Bool {
        wanted.map { $0.superview === self } ?? false
    }

    func mount(_ terminal: TerminalView) {
        if wanted !== terminal {
            if holds { wanted?.removeFromSuperview() }
            wanted = terminal
        }
        claim()
    }

    /// Takes the wanted terminal unless an on-screen container has it and this one isn't on screen.
    private func claim() {
        guard let terminal = wanted, terminal.superview !== self else { return }
        if let holder = terminal.superview as? SlotContainer, holder.window != nil, window == nil {
            return
        }
        let hadFocus = terminal.window?.firstResponder === terminal
        terminal.removeFromSuperview()
        terminal.frame = bounds
        terminal.autoresizingMask = [.width, .height]
        addSubview(terminal)
        needsLayout = true
        if window != nil, hadFocus || window?.firstResponder == nil || window?.firstResponder === window {
            DispatchQueue.main.async { [weak terminal] in
                guard let terminal, let window = terminal.window else { return }
                window.makeFirstResponder(terminal)
            }
        }
    }

    func unmount() {
        if holds {
            let terminal = wanted
            terminal?.removeFromSuperview()
            wanted = nil
            Self.handOff(terminal)
        }
        wanted = nil
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window != nil {
            claim()
        } else if holds {
            Self.handOff(wanted)
        }
    }

    /// The holder left the screen or let go: give the terminal to another
    /// container that wants it and is on screen.
    private static func handOff(_ terminal: TerminalView?) {
        guard let terminal else { return }
        for container in all.allObjects where container.wanted === terminal && container.window != nil && !container.holds {
            container.claim()
            return
        }
    }

    override func layout() {
        super.layout()
        if holds, let terminal = wanted {
            terminal.frame = bounds
            terminal.fitToSize()
        }
    }
}
