import AppKit
import IslandKit
import SwiftUI

/// Hosts the active tab's persistent SwiftTerm view. Hover never touches the keyboard: the first click asks the
/// island for it (`focusKeyboard`) and only then makes the terminal first responder. Every tab's view gets the
/// container's frame, so switching tabs never resizes a terminal (no reflow, no SIGWINCH).
struct TerminalHostView: NSViewRepresentable {
    @Environment(\.islandActions) private var actions
    @ObservedObject var tabs: TerminalTabs

    func makeNSView(context: Context) -> NSView {
        let container = NSView()
        attach(to: container)
        return container
    }

    func updateNSView(_ container: NSView, context: Context) {
        attach(to: container)
    }

    private func attach(to container: NSView) {
        let store = tabs
        let view = store.active.session.ensureRunning()
        let focus = actions.focusKeyboard
        view.onClick = { focus() }
        view.onTabCommand = { action in store.handle(action) }
        guard view.superview !== container else { return }
        // The keyboard stays with the terminal when a shortcut (or a click on a tab) swaps the view.
        // A tab that closed with the keyboard has already left the container: `takeFocusRequest` remembers it.
        // Always read (and so cleared), even when the focus was found directly.
        let closedWithFocus = store.takeFocusRequest()
        let hadFocus = container.subviews.contains { $0.window?.firstResponder === $0 }
        container.subviews.forEach { $0.removeFromSuperview() }
        view.removeFromSuperview()
        view.frame = container.bounds
        view.autoresizingMask = [.width, .height]
        container.addSubview(view)
        if hadFocus || closedWithFocus { container.window?.makeFirstResponder(view) }
    }
}
