import AppKit
import Combine
import Foundation

/// The terminals of the island: one shell per tab, one tab visible at a time. The first tab is the app's
/// long-standing shared session (`TerminalSession.shared`) and is never closed; the others are opened with
/// Cmd+T (or the button) and closed with Cmd+W. A tab keeps its shell while the island is closed: the host view
/// re-attaches the active tab's view each time the island opens, as it always did for the one shell.
///
/// Shells live in this process: quitting the app ends them. Quitting, or relaunching, asks first when a program
/// is still running in any tab.
@MainActor
public final class TerminalTabs: ObservableObject {
    public static let shared = TerminalTabs()

    struct Tab: Identifiable {
        let id: UUID
        let session: TerminalSession
    }

    /// A tab waiting for a second "close" because a program runs in front of its shell.
    struct PendingClose: Equatable {
        let id: UUID
        let program: String
        /// Tells two confirmations of the same tab apart, so a late timer never cancels a newer one.
        let serial: Int
    }

    /// Cmd+1 ... Cmd+9.
    static let maxTabs = 9
    static let closeConfirmationSeconds: TimeInterval = 3
    /// How long a "yes, quit" stays valid. A relaunch asks first, starts the new copy and only then terminates:
    /// the terminate must not ask a second time. Short, so a relaunch that failed leaves no stale yes behind.
    static let quitConfirmationLifetime: TimeInterval = 30

    @Published private(set) var tabs: [Tab]
    @Published private(set) var activeID: UUID
    @Published private(set) var pendingClose: PendingClose?

    typealias Schedule = @MainActor (_ seconds: TimeInterval, _ work: @escaping @MainActor () -> Void) -> Void

    private let makeSession: @MainActor () -> TerminalSession
    private let runningProgram: @MainActor (TerminalSession) -> String?
    private let hasKeyboardFocus: @MainActor (TerminalSession) -> Bool
    private let now: @MainActor () -> Date
    private let askToQuit: @MainActor ([String]) -> Bool
    private let schedule: Schedule
    private var quitConfirmedUntil = Date.distantPast
    private var pendingSerial = 0
    private var focusRequested = false

    /// The real thing. Tests build their own with fake sessions, clock and timer.
    private convenience init() {
        self.init(shared: TerminalSession.shared, makeSession: { TerminalSession() })
    }

    init(
        shared: TerminalSession,
        makeSession: @escaping @MainActor () -> TerminalSession,
        runningProgram: @escaping @MainActor (TerminalSession) -> String? = { $0.runningProgram },
        hasKeyboardFocus: @escaping @MainActor (TerminalSession) -> Bool = { $0.viewHasKeyboardFocus },
        now: @escaping @MainActor () -> Date = { Date() },
        askToQuit: @escaping @MainActor ([String]) -> Bool = TerminalTabs.quitAlert,
        schedule: @escaping Schedule = TerminalTabs.liveSchedule
    ) {
        let first = Tab(id: UUID(), session: shared)
        tabs = [first]
        activeID = first.id
        self.makeSession = makeSession
        self.runningProgram = runningProgram
        self.hasKeyboardFocus = hasKeyboardFocus
        self.now = now
        self.askToQuit = askToQuit
        self.schedule = schedule
    }

    var active: Tab { tabs.first { $0.id == activeID } ?? tabs[0] }
    var activeIndex: Int { tabs.firstIndex { $0.id == activeID } ?? 0 }
    var sessions: [TerminalSession] { tabs.map(\.session) }

    /// The tab's name: its shell's folder (the home folder is "~"). Read from the process, never checked on disk.
    func title(of tab: Tab) -> String {
        let folder = tab.session.currentDirectory
        if folder == NSHomeDirectory() { return "~" }
        let name = (folder as NSString).lastPathComponent
        return name.isEmpty ? "/" : name
    }

    // MARK: Open and select

    /// Opens a tab in the active tab's folder and shows it. False when there are already nine.
    @discardableResult
    public func newTab() -> Bool {
        guard tabs.count < Self.maxTabs else { return false }
        let session = makeSession()
        let tab = Tab(id: UUID(), session: session)
        session.onExit = { [weak self] in self?.close(tab.id) }  // the user typed `exit`
        _ = session.ensureRunning(directory: active.session.currentDirectory)
        tabs.append(tab)
        activeID = tab.id
        return true
    }

    func select(_ id: UUID) {
        guard tabs.contains(where: { $0.id == id }) else { return }
        activeID = id
    }

    /// 0-based; out of range is ignored.
    func select(index: Int) {
        guard tabs.indices.contains(index) else { return }
        activeID = tabs[index].id
    }

    func next() { select(index: (activeIndex + 1) % tabs.count) }
    func previous() { select(index: (activeIndex - 1 + tabs.count) % tabs.count) }

    // MARK: Close

    /// Closes a tab. The first one never closes. When a program runs in front of the tab's shell the first request
    /// only asks (`pendingClose`, for three seconds); the second one closes.
    func requestClose(_ id: UUID) {
        guard let index = tabs.firstIndex(where: { $0.id == id }), index > 0 else { return }
        if let program = runningProgram(tabs[index].session), pendingClose?.id != id {
            pendingSerial += 1
            let pending = PendingClose(id: id, program: program, serial: pendingSerial)
            pendingClose = pending
            schedule(Self.closeConfirmationSeconds) { [weak self] in
                if self?.pendingClose?.serial == pending.serial { self?.pendingClose = nil }
            }
            return
        }
        close(id)
    }

    /// Ends the tab's shell (SIGHUP to the program and the shell, reaped: no orphan) and selects its left neighbour.
    func close(_ id: UUID) {
        guard let index = tabs.firstIndex(where: { $0.id == id }), index > 0 else { return }
        let tab = tabs[index]
        // Asked BEFORE `end()`: it pulls the view out of the island, and the panel then takes the keyboard itself.
        // The host gives the keyboard to the neighbour that becomes active (`takeFocusRequest`).
        if hasKeyboardFocus(tab.session) { focusRequested = true }
        tab.session.onExit = nil
        tab.session.end()
        tabs.remove(at: index)
        if pendingClose?.id == id { pendingClose = nil }
        if activeID == id { activeID = tabs[index - 1].id }
    }

    /// True once after the tab that had the keyboard closed: the host view then makes the new active tab's terminal
    /// first responder. Read and cleared in one call, so it can never fire a second time.
    func takeFocusRequest() -> Bool {
        defer { focusRequested = false }
        return focusRequested
    }

    // MARK: Keys

    /// A tab shortcut from the terminal view. False: not a tab action, the view handles it.
    @discardableResult
    func handle(_ action: TerminalKeyAction) -> Bool {
        switch action {
        case .newTab: newTab()
        case .closeTab: requestClose(activeID)
        case .nextTab: next()
        case .previousTab: previous()
        case .selectTab(let number): select(index: number - 1)
        default: return false
        }
        return true
    }

    // MARK: Quit

    /// The programs running in front of a shell, in every tab.
    func runningPrograms() -> [String] {
        tabs.compactMap { runningProgram($0.session) }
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
            ? "\(names) sera arrêté si vous quittez Mac Island."
            : "\(names) seront arrêtés si vous quittez Mac Island."
        alert.addButton(withTitle: "Annuler")
        alert.addButton(withTitle: "Quitter quand même")
        NSApp.activate(ignoringOtherApps: true)
        return alert.runModal() == .alertSecondButtonReturn
    }

    static func liveSchedule(_ seconds: TimeInterval, _ work: @escaping @MainActor () -> Void) {
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(seconds))
            work()
        }
    }

    // MARK: Leftovers

    /// An earlier build opened terminals in separate windows and saved their layout. Those preferences mean
    /// nothing now: drop them.
    public static func removeLegacyWindowPreferences(_ defaults: UserDefaults) {
        defaults.removeObject(forKey: "terminalWindowLayout")
        defaults.removeObject(forKey: "terminalReopenWindows")
    }
}

extension TerminalSession {
    /// The name of the program running in front of the shell, nil when only the shell is there (or no shell).
    var runningProgram: String? {
        if case .confirm(let process) = resetDecision() { return process }
        return nil
    }
}
