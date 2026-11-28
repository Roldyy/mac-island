import AppKit
import Foundation

/// A terminal window of its own: normal level (Mission Control and window cycling see it), its own shell, a pin
/// button in the title bar for "always on top". Cmd+N opens another window, Cmd+W closes this one.
final class TerminalNSWindow: NSWindow {
    var onNewWindow: (() -> Void)?

    override var canBecomeKey: Bool { true }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        if flags == .command, let key = event.charactersIgnoringModifiers?.lowercased() {
            if key == "n" {
                onNewWindow?()
                return true
            }
            if key == "w" {
                performClose(nil)
                return true
            }
        }
        return super.performKeyEquivalent(with: event)
    }
}

@MainActor
final class TerminalWindowController: NSObject, TerminalWindowHandle, NSWindowDelegate {
    let id: UUID
    let session: TerminalSession
    private(set) var pinned: Bool
    private let window: TerminalNSWindow
    private weak var owner: (any TerminalWindowOwner)?
    private let pinButton = NSButton()
    private var timer: Timer?
    private var lastDirectory: String

    /// `session` is injected by tests; a window normally builds its own.
    init(request: TerminalWindowRequest, owner: any TerminalWindowOwner, session injected: TerminalSession? = nil) {
        id = request.id
        pinned = request.pinned
        self.owner = owner
        lastDirectory = request.directory
        session = injected ?? TerminalSession()
        window = TerminalNSWindow(
            contentRect: CGRect(origin: .zero, size: request.frame.size),
            styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered, defer: false)
        super.init()

        window.isReleasedWhenClosed = false
        window.isRestorable = false
        window.tabbingMode = .disallowed
        window.appearance = NSAppearance(named: .darkAqua)
        window.backgroundColor = NSColor(calibratedWhite: 0.06, alpha: 1)
        window.minSize = TerminalWindowFrame.minimumSize
        window.delegate = self
        window.onNewWindow = { [weak owner] in owner?.openNewWindow() }
        window.setFrame(request.frame, display: false)

        let view = session.ensureRunning(directory: request.directory)
        view.frame = window.contentView?.bounds ?? .zero
        view.autoresizingMask = [.width, .height]
        window.contentView?.addSubview(view)
        session.onExit = { [weak self] in self?.window.close() }

        configurePinButton()
        applyPin()
        refresh()
        timer = Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.refresh() }
        }
    }

    // MARK: TerminalWindowHandle

    var title: String { window.title }
    var frame: CGRect { window.frame }
    var directory: String { lastDirectory }
    var runningProgram: String? { TerminalWindowManager.program(in: session) }

    func show(activate: Bool) {
        guard activate else {
            window.orderFront(nil)
            return
        }
        NSApp.activate(ignoringOtherApps: true)
        if window.isMiniaturized { window.deminiaturize(nil) }
        window.makeKeyAndOrderFront(nil)
        if let view = window.contentView?.subviews.first { window.makeFirstResponder(view) }
    }

    func closeWindow() {
        window.close()
    }

    // MARK: Pin

    private func configurePinButton() {
        pinButton.frame = NSRect(x: 0, y: 0, width: 30, height: 22)
        pinButton.isBordered = false
        pinButton.imagePosition = .imageOnly
        pinButton.target = self
        pinButton.action = #selector(togglePin)
        let accessory = NSTitlebarAccessoryViewController()
        accessory.layoutAttribute = .trailing
        accessory.view = pinButton
        window.addTitlebarAccessoryViewController(accessory)
    }

    @objc private func togglePin() {
        pinned.toggle()
        applyPin()
        owner?.scheduleSave()
    }

    private func applyPin() {
        window.level = pinned ? .floating : .normal
        let name = pinned ? "pin.fill" : "pin"
        pinButton.image = NSImage(systemSymbolName: name, accessibilityDescription: "Garder cette fenêtre au premier plan")
        pinButton.contentTintColor = pinned ? .controlAccentColor : .secondaryLabelColor
        pinButton.toolTip = pinned ? "Ne plus garder cette fenêtre au premier plan" : "Garder cette fenêtre au premier plan"
    }

    // MARK: Title and folder

    /// Follows the shell's folder: the title shows its name, and the layout saves the new folder.
    private func refresh() {
        if session.hasSession {
            let folder = session.currentDirectory
            if folder != lastDirectory {
                lastDirectory = folder
                owner?.scheduleSave()
            }
        }
        let name = lastDirectory == NSHomeDirectory() ? "~" : (lastDirectory as NSString).lastPathComponent
        if window.title != name { window.title = name }
    }

    // MARK: NSWindowDelegate

    /// Asks only when a program is running in front of the shell; an idle shell closes at once.
    func windowShouldClose(_ sender: NSWindow) -> Bool {
        guard let program = runningProgram else { return true }
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = "Fermer ce terminal ?"
        alert.informativeText = "\(program) tourne encore dans cette fenêtre et sera arrêté."
        alert.addButton(withTitle: "Annuler")
        alert.addButton(withTitle: "Fermer")
        return alert.runModal() == .alertSecondButtonReturn
    }

    func windowWillClose(_ notification: Notification) {
        timer?.invalidate()
        timer = nil
        session.onExit = nil
        session.end()
        owner?.closed(id)
    }

    func windowDidMove(_ notification: Notification) { owner?.scheduleSave() }
    func windowDidEndLiveResize(_ notification: Notification) { owner?.scheduleSave() }
}
