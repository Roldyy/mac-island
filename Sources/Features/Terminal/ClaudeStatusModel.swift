import Combine
import Foundation

/// What the status model reads: whether a shell exists, its pid, the last output, and whether Claude runs below it.
@MainActor
protocol ClaudeStatusSource: AnyObject {
    var hasSession: Bool { get }
    var shellPid: pid_t { get }
    var lastOutputAt: Date { get }
    func containsClaude(below pid: pid_t) -> Bool
}

/// One terminal tab as the picker sees it.
struct ClaudeSessionCandidate: Equatable {
    let id: UUID
    let hasSession: Bool
    let claudeRunning: Bool
}

/// Which tab feeds the Claude pill. The pill is mostly read while the island is closed, which is exactly when
/// Claude may be working in a tab that is not the active one.
enum ClaudeSessionPicker {
    /// In order: the tab picked last time while it still runs Claude (so two busy tabs never make the pill flip),
    /// the active tab if it runs Claude, any tab that does, then the active tab if it has a shell, any tab that
    /// has one, and finally the active tab.
    static func pick(candidates: [ClaudeSessionCandidate], activeID: UUID, previous: UUID?) -> UUID {
        func runsClaude(_ candidate: ClaudeSessionCandidate) -> Bool { candidate.hasSession && candidate.claudeRunning }
        if let previous, let kept = candidates.first(where: { $0.id == previous }), runsClaude(kept) { return previous }
        if let active = candidates.first(where: { $0.id == activeID }), runsClaude(active) { return activeID }
        if let any = candidates.first(where: runsClaude) { return any.id }
        if let active = candidates.first(where: { $0.id == activeID }), active.hasSession { return activeID }
        if let any = candidates.first(where: { $0.hasSession }) { return any.id }
        return activeID
    }
}

/// The terminal tabs of the app and the process tree. The tab that feeds the status is chosen once per half second:
/// one poll reads four properties, and they must all describe the same shell (and scan the processes once).
@MainActor
final class LiveClaudeStatusSource: ClaudeStatusSource {
    private let tabs: TerminalTabs
    private let claudeRunning: @MainActor (TerminalSession) -> Bool
    private let now: @MainActor () -> Date
    private var cache: (at: Date, id: UUID)?
    private var previous: UUID?

    init(
        tabs: TerminalTabs, claudeRunning: @escaping @MainActor (TerminalSession) -> Bool,
        now: @escaping @MainActor () -> Date
    ) {
        self.tabs = tabs
        self.claudeRunning = claudeRunning
        self.now = now
    }

    convenience init() {
        self.init(
            tabs: .shared, claudeRunning: { ProcessTree.containsClaude(below: $0.shellPid) }, now: { Date() })
    }

    /// The session that feeds the status right now.
    func chosen() -> TerminalSession {
        let current = now()
        if let cache, current.timeIntervalSince(cache.at) < 0.5,
           let tab = tabs.tabs.first(where: { $0.id == cache.id }) {
            return tab.session
        }
        let candidates = tabs.tabs.map { tab in
            ClaudeSessionCandidate(
                id: tab.id, hasSession: tab.session.hasSession,
                claudeRunning: tab.session.hasSession && claudeRunning(tab.session))
        }
        let id = ClaudeSessionPicker.pick(candidates: candidates, activeID: tabs.activeID, previous: previous)
        previous = id
        cache = (current, id)
        return (tabs.tabs.first { $0.id == id } ?? tabs.tabs[0]).session
    }

    var hasSession: Bool { chosen().hasSession }
    var shellPid: pid_t { chosen().shellPid }
    var lastOutputAt: Date { chosen().lastOutputAt }
    func containsClaude(below pid: pid_t) -> Bool { ProcessTree.containsClaude(below: pid) }
}

/// Schedules a repeating tick and returns the closure that cancels it.
typealias ClaudeStatusTimerFactory = @MainActor (_ interval: TimeInterval, _ tick: @escaping @MainActor () -> Void) -> () -> Void

/// Published Claude status. It is polled once a second only while a terminal shell exists (or while a "Terminé"
/// is still settling back to idle): no shell and an idle status mean no timer at all. The terminal session posts
/// `sessionChanged` when its shell starts or exits, which is what arms and re-checks the timer.
@MainActor
public final class ClaudeStatusModel: ObservableObject {
    /// Posted by `TerminalSession` when its shell starts or exits.
    static let sessionChanged = Notification.Name("be.roldy.macisland.terminal.sessionChanged")

    @Published public private(set) var status: ClaudeStatus = .idle

    private var tracker: ClaudeStatusTracker
    private let source: any ClaudeStatusSource
    private let makeTimer: ClaudeStatusTimerFactory
    private var cancelTimer: (() -> Void)?
    private var observer: NSObjectProtocol?
    private let center: NotificationCenter

    static let liveTimer: ClaudeStatusTimerFactory = { interval, tick in
        let timer = Timer(timeInterval: interval, repeats: true) { _ in MainActor.assumeIsolated { tick() } }
        timer.tolerance = 0.3   // the status changes on a scale of seconds: let the system coalesce the wakeups
        RunLoop.main.add(timer, forMode: .common)
        return { timer.invalidate() }
    }

    public convenience init() {
        self.init(source: LiveClaudeStatusSource(), makeTimer: Self.liveTimer, center: .default,
                  tracker: ClaudeStatusTracker())
    }

    init(source: any ClaudeStatusSource, makeTimer: @escaping ClaudeStatusTimerFactory, center: NotificationCenter,
         tracker: ClaudeStatusTracker) {
        self.source = source
        self.makeTimer = makeTimer
        self.tracker = tracker
        self.center = center
        observer = center.addObserver(forName: Self.sessionChanged, object: nil, queue: nil) { [weak self] _ in
            MainActor.assumeIsolated { self?.sessionChanged() }
        }
        reconcile()   // a shell that already runs when the model is created
    }

    deinit {
        cancelTimer?()
        if let observer { center.removeObserver(observer) }
    }

    private func sessionChanged() {
        poll()   // show the new state at once, not a second later
    }

    private func tick() { poll() }

    private func poll() {
        if source.hasSession {
            let running = source.containsClaude(below: source.shellPid)
            apply(tracker.update(claudeRunning: running, lastOutputAt: source.lastOutputAt))
        } else {
            // No shell: nothing can run. Let the tracker settle on idle/done without scanning processes.
            apply(tracker.update(claudeRunning: false, lastOutputAt: .distantPast))
        }
        reconcile()
    }

    /// One timer while it has something to watch: a shell, or a status that is not yet idle.
    private func reconcile() {
        let needed = source.hasSession || status != .idle
        if needed, cancelTimer == nil {
            cancelTimer = makeTimer(1) { [weak self] in self?.tick() }
        } else if !needed, let cancel = cancelTimer {
            cancel()
            cancelTimer = nil
        }
    }

    private func apply(_ new: ClaudeStatus) {
        if new != status { status = new }
    }
}
