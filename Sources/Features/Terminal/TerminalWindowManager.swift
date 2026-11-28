import AppKit
import Combine
import Foundation
import IslandKit

/// A terminal window as the manager sees it. The real one is `TerminalWindowController`; tests use a fake.
@MainActor
protocol TerminalWindowHandle: AnyObject {
    var id: UUID { get }
    var session: TerminalSession { get }
    var title: String { get }
    var pinned: Bool { get }
    var frame: CGRect { get }
    /// The shell's current folder (the last known one once the shell has ended).
    var directory: String { get }
    /// The name of the program running in front of the shell, nil when only the shell is there.
    var runningProgram: String? { get }
    /// Brings the window to the front. `activate: true` also gives it the keyboard; false (windows reopened at
    /// launch) only puts it on screen, so it never takes the keyboard from what the user is doing.
    func show(activate: Bool)
    /// Ends the shell and closes the window without asking.
    func closeWindow()
}

/// What a terminal window tells the one that owns it. The manager is the real owner; a test uses a recorder.
@MainActor
protocol TerminalWindowOwner: AnyObject {
    /// The window closed (the user, or its shell ended).
    func closed(_ id: UUID)
    /// Something about the layout changed (moved, resized, folder, pin).
    func scheduleSave()
    /// Cmd+N inside a terminal window.
    func openNewWindow()
}

/// What the island's window list shows for one terminal window.
public struct TerminalWindowInfo: Identifiable, Equatable {
    public let id: UUID
    public let title: String
    public let pinned: Bool
}

/// Owns every independent terminal window (each has its own shell, separate from the island tab's one).
/// Windows reopen at launch from a saved layout (frame, folder, pin) with new shells: the shells themselves
/// do not survive a relaunch, and quitting asks first when a program is still running.
@MainActor
public final class TerminalWindowManager: ObservableObject {
    public static let shared = TerminalWindowManager(
        layout: TerminalLayoutStore(defaults: AppDefaults.make() ?? .standard),
        visibleScreens: { NSScreen.screens.map(\.visibleFrame) },
        islandProgram: { TerminalWindowManager.program(in: TerminalSession.shared) },
        makeHandle: { request, owner in TerminalWindowController(request: request, owner: owner) })

    typealias MakeHandle = @MainActor (TerminalWindowRequest, any TerminalWindowOwner) -> TerminalWindowHandle

    /// How long a "yes, quit" stays valid. A relaunch asks first, starts the new copy and only then terminates:
    /// the terminate must not ask a second time. Short, so a relaunch that failed leaves no stale yes behind.
    static let quitConfirmationLifetime: TimeInterval = 30

    @Published private var handles: [TerminalWindowHandle] = []

    private let layout: TerminalLayoutStore
    private let visibleScreens: () -> [CGRect]
    private let islandProgram: () -> String?
    private let makeHandle: MakeHandle
    private var saveWork: DispatchWorkItem?
    private var terminating = false
    private var layoutDiscarded = false
    private var quitConfirmedUntil = Date.distantPast
    private let now: () -> Date
    private let askToQuit: ([String]) -> Bool

    init(
        layout: TerminalLayoutStore, visibleScreens: @escaping () -> [CGRect],
        islandProgram: @escaping () -> String?, makeHandle: @escaping MakeHandle,
        now: @escaping () -> Date = Date.init,
        askToQuit: @escaping ([String]) -> Bool = TerminalWindowManager.quitAlert
    ) {
        self.now = now
        self.askToQuit = askToQuit
        self.layout = layout
        self.visibleScreens = visibleScreens
        self.islandProgram = islandProgram
        self.makeHandle = makeHandle
    }

    /// The shell of every open window (the island tab's is `TerminalSession.shared`).
    var sessions: [TerminalSession] { handles.map(\.session) }

    public var windows: [TerminalWindowInfo] {
        handles.map { TerminalWindowInfo(id: $0.id, title: $0.title, pinned: $0.pinned) }
    }

    // MARK: Open, focus, close

    /// Opens a new terminal window in the home folder, cascaded from the last one.
    public func openNewWindow() { open() }

    @discardableResult
    func open(
        directory: String? = nil, frame: CGRect? = nil, pinned: Bool = false, id: UUID = UUID(), activate: Bool = true
    ) -> UUID {
        let screens = visibleScreens()
        let request = TerminalWindowRequest(
            id: id,
            frame: TerminalWindowFrame.clamped(frame ?? nextFrame(screens), visibleScreens: screens),
            directory: directory ?? NSHomeDirectory(), pinned: pinned)
        let handle = makeHandle(request, self)
        handles.append(handle)
        handle.show(activate: activate)
        scheduleSave()
        return id
    }

    public func focus(_ id: UUID) {
        handles.first { $0.id == id }?.show(activate: true)
    }

    /// A window closed (the user, or its shell ended). Safe to call twice.
    func closed(_ id: UUID) {
        guard handles.contains(where: { $0.id == id }) else { return }
        handles.removeAll { $0.id == id }
        if !terminating { scheduleSave() }
    }

    /// Offset from the last window so a new one does not hide it; the default spot when there is none or the
    /// offset would leave the screen.
    private func nextFrame(_ screens: [CGRect]) -> CGRect {
        let size = TerminalWindowFrame.defaultSize
        let fallback: CGRect = {
            guard let screen = screens.first else { return CGRect(origin: CGPoint(x: 120, y: 120), size: size) }
            return CGRect(x: screen.midX - size.width / 2, y: screen.midY - size.height / 2, width: size.width, height: size.height)
        }()
        guard let last = handles.last?.frame else { return fallback }
        let moved = last.offsetBy(dx: 28, dy: -28)
        guard screens.contains(where: { $0.contains(moved) }) else { return fallback }
        return moved
    }

    // MARK: Layout

    /// Saved a moment after the last change, so dragging a window does not write on every pixel.
    func scheduleSave() {
        guard !terminating else { return }
        saveWork?.cancel()
        let work = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated { self?.saveLayout() }
        }
        saveWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5, execute: work)
    }

    func saveLayout() {
        layout.save(handles.map {
            SavedTerminalWindow(id: $0.id, frame: $0.frame, directory: $0.directory, pinned: $0.pinned)
        })
    }

    /// Reopens the windows of the last session, new shells in the saved folders. Does nothing when reopening is
    /// off, or when windows are already open.
    public func restoreLayout() {
        guard layout.reopenEnabled, handles.isEmpty else { return }
        for saved in layout.load() {
            open(directory: saved.directory, frame: saved.frame, pinned: saved.pinned, id: saved.id, activate: false)
        }
    }

    // MARK: Quit

    /// The programs running in front of a shell, in every window and in the island tab.
    func runningPrograms() -> [String] {
        handles.compactMap(\.runningProgram) + [islandProgram()].compactMap { $0 }
    }

    /// Asks before quitting when a program is still running in a terminal. True: quit.
    /// A yes is remembered for `quitConfirmationLifetime`, so asking before a relaunch and again when the app
    /// terminates shows one alert, not two.
    public func confirmQuit() -> Bool {
        if now() < quitConfirmedUntil { return true }
        let programs = runningPrograms()
        guard !programs.isEmpty else { return true }
        guard askToQuit(programs) else { return false }
        quitConfirmedUntil = now().addingTimeInterval(Self.quitConfirmationLifetime)
        return true
    }

    /// The real question: Cancel is the default button.
    static func quitAlert(_ programs: [String]) -> Bool {
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = programs.count == 1
            ? "Un programme tourne encore dans un terminal"
            : "\(programs.count) programmes tournent encore dans des terminaux"
        let names = programs.joined(separator: ", ")
        alert.informativeText = programs.count == 1
            ? "\(names) sera arrêté si vous quittez Mac Island. Les fenêtres terminal se rouvriront au prochain lancement, avec de nouveaux shells."
            : "\(names) seront arrêtés si vous quittez Mac Island. Les fenêtres terminal se rouvriront au prochain lancement, avec de nouveaux shells."
        alert.addButton(withTitle: "Annuler")
        alert.addButton(withTitle: "Quitter quand même")
        NSApp.activate(ignoringOtherApps: true)
        return alert.runModal() == .alertSecondButtonReturn
    }

    /// Last call before the process exits: writes the layout once, then stops reacting to windows closing.
    public func prepareForTermination() {
        saveWork?.cancel()
        if !layoutDiscarded { saveLayout() }
        terminating = true
    }

    /// The app is erasing its preferences ("Désinstaller complètement"): drop the saved layout and write nothing
    /// more, or the terminal folders would come back in the preferences file at quit.
    public func forgetLayout() {
        saveWork?.cancel()
        layout.save([])
        layoutDiscarded = true
        terminating = true
    }

    static func program(in session: TerminalSession) -> String? {
        if case .confirm(let process) = session.resetDecision() { return process }
        return nil
    }
}

extension TerminalWindowManager: TerminalWindowOwner {}
