import AppKit
import Darwin
import Foundation
import Testing
@testable import TerminalFeature

// MARK: Bench: fake sessions, scripted answers, manual clock and timer

@MainActor
private final class Bench {
    let shared = TerminalSession(startShell: { _, _ in })
    var made: [TerminalSession] = []
    var startDirs: [String] = []
    var programs: [ObjectIdentifier: String] = [:]
    var focused: Set<ObjectIdentifier> = []
    var scheduled: [@MainActor () -> Void] = []
    var asked: [[String]] = []
    var answer = true
    var clock = Date(timeIntervalSince1970: 1_000_000)

    func tabs() -> TerminalTabs {
        TerminalTabs(
            shared: shared,
            makeSession: { [unowned self] in
                let session = TerminalSession(startShell: { [weak self] _, directory in self?.startDirs.append(directory) })
                self.made.append(session)
                return session
            },
            runningProgram: { [unowned self] session in self.programs[ObjectIdentifier(session)] },
            hasKeyboardFocus: { [unowned self] session in self.focused.contains(ObjectIdentifier(session)) },
            now: { [unowned self] in self.clock },
            askToQuit: { [unowned self] programs in
                self.asked.append(programs)
                return self.answer
            },
            schedule: { [unowned self] _, work in self.scheduled.append(work) })
    }
}

private func gone(_ pid: pid_t) -> Bool { kill(pid, 0) == -1 && errno == ESRCH }

@MainActor
private func wait(_ seconds: Double = 6, until condition: () -> Bool) async throws {
    var waited = 0.0
    while !condition(), waited < seconds {
        try await Task.sleep(for: .milliseconds(100))
        waited += 0.1
    }
}

// MARK: Tabs

@MainActor
@Suite struct TerminalTabsTests {
    @Test func startsWithTheSharedSessionAsTheOnlyTab() {
        let bench = Bench()
        let tabs = bench.tabs()
        #expect(tabs.tabs.count == 1)
        #expect(tabs.tabs[0].session === bench.shared)
        #expect(tabs.activeID == tabs.tabs[0].id)
        #expect(tabs.sessions.count == 1)
    }

    @Test func newTabAddsSelectsAndStartsTheShell() {
        let bench = Bench()
        let tabs = bench.tabs()
        #expect(tabs.newTab())
        #expect(tabs.tabs.count == 2)
        #expect(tabs.activeID == tabs.tabs[1].id)
        #expect(bench.made.count == 1)
        #expect(bench.made[0].hasSession)
        #expect(bench.startDirs == [NSHomeDirectory()])
        #expect(tabs.sessions.first === bench.shared)  // the first session stays the shared one
    }

    @Test func thereAreNeverMoreThanNineTabs() {
        let bench = Bench()
        let tabs = bench.tabs()
        for _ in 0..<12 { tabs.newTab() }
        #expect(tabs.tabs.count == TerminalTabs.maxTabs)
        #expect(!tabs.newTab())
        #expect(bench.made.count == TerminalTabs.maxTabs - 1)
    }

    @Test func theFirstTabIsNeverClosed() {
        let bench = Bench()
        let tabs = bench.tabs()
        _ = bench.shared.ensureRunning()  // the shared shell is running
        #expect(bench.shared.hasSession)
        tabs.requestClose(tabs.tabs[0].id)
        tabs.close(tabs.tabs[0].id)  // even a direct close is refused
        #expect(tabs.tabs.count == 1)
        #expect(bench.shared.hasSession)  // and its shell was not ended
    }

    @Test func closingEndsTheShellAndSelectsTheLeftNeighbour() {
        let bench = Bench()
        let tabs = bench.tabs()
        tabs.newTab()
        tabs.newTab()
        let last = tabs.tabs[2]
        tabs.requestClose(last.id)
        #expect(tabs.tabs.count == 2)
        #expect(tabs.activeID == tabs.tabs[1].id)
        #expect(!last.session.hasSession)
    }

    @Test func closingAnotherTabKeepsTheActiveOne() {
        let bench = Bench()
        let tabs = bench.tabs()
        tabs.newTab()
        tabs.newTab()
        tabs.select(tabs.tabs[0].id)
        tabs.requestClose(tabs.tabs[1].id)
        #expect(tabs.tabs.count == 2)
        #expect(tabs.activeID == tabs.tabs[0].id)
    }

    @Test func closingTwiceIsHarmless() {
        let bench = Bench()
        let tabs = bench.tabs()
        tabs.newTab()
        let id = tabs.tabs[1].id
        tabs.requestClose(id)
        tabs.requestClose(id)
        #expect(tabs.tabs.count == 1)
    }

    @Test func aRunningProgramNeedsTwoRequestsToClose() {
        let bench = Bench()
        let tabs = bench.tabs()
        tabs.newTab()
        let tab = tabs.tabs[1]
        bench.programs[ObjectIdentifier(tab.session)] = "claude"
        tabs.requestClose(tab.id)
        #expect(tabs.tabs.count == 2)
        #expect(tabs.pendingClose?.id == tab.id)
        #expect(tabs.pendingClose?.program == "claude")
        tabs.requestClose(tab.id)
        #expect(tabs.tabs.count == 1)
        #expect(tabs.pendingClose == nil)
    }

    @Test func theConfirmationExpires() {
        let bench = Bench()
        let tabs = bench.tabs()
        tabs.newTab()
        let tab = tabs.tabs[1]
        bench.programs[ObjectIdentifier(tab.session)] = "npm"
        tabs.requestClose(tab.id)
        #expect(bench.scheduled.count == 1)
        bench.scheduled[0]()  // the three seconds are up
        #expect(tabs.pendingClose == nil)
        tabs.requestClose(tab.id)  // asks again instead of closing
        #expect(tabs.tabs.count == 2)
        #expect(tabs.pendingClose?.program == "npm")
    }

    @Test func aStaleTimerDoesNotCancelANewerConfirmation() {
        let bench = Bench()
        let tabs = bench.tabs()
        tabs.newTab()
        let tab = tabs.tabs[1]
        bench.programs[ObjectIdentifier(tab.session)] = "npm"
        tabs.requestClose(tab.id)
        bench.scheduled[0]()
        tabs.requestClose(tab.id)  // a second confirmation, with its own timer
        bench.scheduled[0]()  // the FIRST timer fires late
        #expect(tabs.pendingClose?.id == tab.id)
    }

    @Test func selectionWrapsAndIgnoresOutOfRange() {
        let bench = Bench()
        let tabs = bench.tabs()
        tabs.newTab()
        tabs.newTab()
        tabs.select(index: 0)
        tabs.previous()
        #expect(tabs.activeID == tabs.tabs[2].id)
        tabs.next()
        #expect(tabs.activeID == tabs.tabs[0].id)
        tabs.select(index: 7)
        tabs.select(index: -1)
        #expect(tabs.activeID == tabs.tabs[0].id)
        tabs.select(index: 1)
        #expect(tabs.activeID == tabs.tabs[1].id)
    }

    @Test func keyActionsDriveTheTabs() {
        let bench = Bench()
        let tabs = bench.tabs()
        #expect(tabs.handle(.newTab))
        #expect(tabs.tabs.count == 2)
        #expect(tabs.handle(.selectTab(1)))  // keys count from 1
        #expect(tabs.activeID == tabs.tabs[0].id)
        #expect(tabs.handle(.nextTab))
        #expect(tabs.activeID == tabs.tabs[1].id)
        #expect(tabs.handle(.previousTab))
        #expect(tabs.handle(.selectTab(9)))  // no ninth tab: ignored, still consumed
        #expect(tabs.activeID == tabs.tabs[0].id)
        tabs.select(index: 1)
        #expect(tabs.handle(.closeTab))
        #expect(tabs.tabs.count == 1)
        #expect(!tabs.handle(.fontLarger))  // not a tab action
    }

    // MARK: Keyboard focus survives a close

    @Test func closingTheTabThatHadTheKeyboardAsksTheHostToGiveItToTheNeighbour() {
        let bench = Bench()
        let tabs = bench.tabs()
        tabs.newTab()
        bench.focused.insert(ObjectIdentifier(tabs.tabs[1].session))
        tabs.requestClose(tabs.tabs[1].id)
        #expect(tabs.takeFocusRequest())
        #expect(!tabs.takeFocusRequest())  // asked once: the host consumes it
    }

    @Test func closingATabWithoutTheKeyboardAsksForNothing() {
        let bench = Bench()
        let tabs = bench.tabs()
        tabs.newTab()
        tabs.newTab()
        bench.focused.insert(ObjectIdentifier(tabs.tabs[2].session))
        tabs.requestClose(tabs.tabs[1].id)  // not the focused one
        #expect(!tabs.takeFocusRequest())
    }

    @Test func aShellThatExitsWithTheKeyboardAlsoHandsItOver() {
        let bench = Bench()
        let tabs = bench.tabs()
        tabs.newTab()
        let tab = tabs.tabs[1]
        bench.focused.insert(ObjectIdentifier(tab.session))
        tabs.close(tab.id)  // what `onExit` calls
        #expect(tabs.takeFocusRequest())
    }

    @Test func titleIsTheFolderNameAndTildeForHome() {
        let bench = Bench()
        let tabs = bench.tabs()
        #expect(tabs.title(of: tabs.tabs[0]) == "~")
    }

    // MARK: Real shells

    @Test func closingATabKillsItsShellForReal() async throws {
        var made: [TerminalSession] = []
        let tabs = TerminalTabs(
            shared: TerminalSession(startShell: { _, _ in }),
            makeSession: {
                let session = TerminalSession(startShell: { view, directory in
                    view.startProcess(
                        executable: "/bin/sh", args: ["-c", "exec sleep 600"], environment: nil, execName: nil,
                        currentDirectory: directory)
                })
                made.append(session)
                return session
            },
            // A shell that has only just started can have no readable foreground group yet, which counts as "a
            // program may be running" and asks first. Not what this test is about: it checks the kill.
            runningProgram: { _ in nil })
        tabs.newTab()
        let pid = made[0].shellPid
        #expect(pid > 0)
        tabs.requestClose(tabs.tabs[1].id)
        try await wait { gone(pid) }
        #expect(gone(pid))
        #expect(tabs.tabs.count == 1)
    }

    @Test func aShellThatExitsClosesItsTab() async throws {
        let tabs = TerminalTabs(
            shared: TerminalSession(startShell: { _, _ in }),
            makeSession: {
                TerminalSession(startShell: { view, directory in
                    view.startProcess(
                        executable: "/bin/sh", args: ["-c", "sleep 0.3"], environment: nil, execName: nil,
                        currentDirectory: directory)
                })
            })
        tabs.newTab()
        #expect(tabs.tabs.count == 2)
        try await wait { tabs.tabs.count == 1 }
        #expect(tabs.tabs.count == 1)
        #expect(tabs.activeID == tabs.tabs[0].id)
    }

    // MARK: Quit question

    @Test func nothingRunningNeverAsks() {
        let bench = Bench()
        let tabs = bench.tabs()
        tabs.newTab()
        #expect(tabs.confirmQuit())
        #expect(bench.asked.isEmpty)
    }

    @Test func everyTabsProgramIsListedIncludingTheFirst() {
        let bench = Bench()
        let tabs = bench.tabs()
        tabs.newTab()
        bench.programs[ObjectIdentifier(bench.shared)] = "claude"
        bench.programs[ObjectIdentifier(bench.made[0])] = "npm"
        #expect(tabs.runningPrograms().sorted() == ["claude", "npm"])
        #expect(tabs.confirmQuit())
        #expect(bench.asked.first?.sorted() == ["claude", "npm"])
    }

    @Test func aYesIsRememberedSoARelaunchThenTerminateAsksOnce() {
        let bench = Bench()
        let tabs = bench.tabs()
        bench.programs[ObjectIdentifier(bench.shared)] = "claude"
        #expect(tabs.confirmQuit())
        bench.clock = bench.clock.addingTimeInterval(TerminalTabs.quitConfirmationLifetime - 1)
        #expect(tabs.confirmQuit())
        #expect(bench.asked.count == 1)
        bench.clock = bench.clock.addingTimeInterval(5)
        #expect(tabs.confirmQuit())
        #expect(bench.asked.count == 2)
    }

    @Test func aNoIsNeverRemembered() {
        let bench = Bench()
        let tabs = bench.tabs()
        bench.programs[ObjectIdentifier(bench.shared)] = "npm"
        bench.answer = false
        #expect(!tabs.confirmQuit())
        #expect(!tabs.confirmQuit())
        #expect(bench.asked.count == 2)
    }

    // MARK: Leftovers of the window design

    @Test func oldWindowPreferencesAreRemovedAndOthersKept() {
        let suite = "terminal.tabs.tests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set(Data("x".utf8), forKey: "terminalWindowLayout")
        defaults.set(false, forKey: "terminalReopenWindows")
        defaults.set(true, forKey: "terminalAppMouse")
        TerminalTabs.removeLegacyWindowPreferences(defaults)
        #expect(defaults.object(forKey: "terminalWindowLayout") == nil)
        #expect(defaults.object(forKey: "terminalReopenWindows") == nil)
        #expect(defaults.object(forKey: "terminalAppMouse") as? Bool == true)
    }
}

// MARK: Keys (AZERTY included)

@Suite struct TerminalTabKeyRoutingTests {
    private func route(_ key: String?, _ flags: NSEvent.ModifierFlags = .command, keyCode: UInt16? = nil)
        -> TerminalKeyAction?
    {
        TerminalKeyRouting.action(modifiers: flags, key: key, hasSelection: false, keyCode: keyCode)
    }

    @Test func tabShortcutsMapToActions() {
        #expect(route("t") == .newTab)
        #expect(route("T") == .newTab)
        #expect(route("w") == .closeTab)
        #expect(route("[") == .previousTab)
        #expect(route("]") == .nextTab)
    }

    @Test func commandOptionArrowsWorkOnAnyLayout() {
        #expect(route("\u{F702}", [.command, .option]) == .previousTab)  // left arrow
        #expect(route("\u{F703}", [.command, .option]) == .nextTab)  // right arrow
    }

    @Test func digitsFollowThePhysicalKeyNotTheCharacter() {
        let codes: [UInt16] = [18, 19, 20, 21, 23, 22, 26, 28, 25]
        for (index, code) in codes.enumerated() {
            #expect(route("1", keyCode: code) == .selectTab(index + 1))  // QWERTY: the digit itself
        }
        #expect(route("&", keyCode: 18) == .selectTab(1))  // AZERTY: the 1 key types "&"
        #expect(route("é", keyCode: 19) == .selectTab(2))
        #expect(route("\"", keyCode: 20) == .selectTab(3))
    }

    @Test func zeroStillResetsTheFontAndIsNotATab() {
        #expect(route("0", keyCode: 29) == .fontReset)
    }

    @Test func aHeldKeyNeverRepeatsOpeningOrClosing() {
        // Holding Cmd+W must not turn the first press (ask) into a second one (close, SIGHUP to the program).
        #expect(!TerminalKeyRouting.allowsRepeat(.closeTab))
        #expect(!TerminalKeyRouting.allowsRepeat(.newTab))
        // Holding the arrows cycles through the tabs, as in every terminal.
        #expect(TerminalKeyRouting.allowsRepeat(.nextTab))
        #expect(TerminalKeyRouting.allowsRepeat(.previousTab))
        #expect(TerminalKeyRouting.allowsRepeat(.selectTab(2)))
        #expect(TerminalKeyRouting.allowsRepeat(.paste))
        #expect(TerminalKeyRouting.allowsRepeat(.fontLarger))
    }

    @Test func otherCombinationsAreNotTabShortcuts() {
        #expect(route("t", [.command, .shift]) == nil)
        #expect(route("w", [.command, .option]) == nil)
        #expect(route("t", [.control]) == nil)
        #expect(route("1", [.command, .shift], keyCode: 18) == nil)
        #expect(route("1", [], keyCode: 18) == nil)
        #expect(route("\u{F702}", [.command]) == nil)  // plain Cmd+Left stays the shell's
    }
}

// MARK: Which session feeds the Claude pill

@Suite struct ClaudeSessionPickerTests {
    private let a = UUID()
    private let b = UUID()
    private let c = UUID()

    private func candidate(_ id: UUID, session: Bool = true, claude: Bool = false) -> ClaudeSessionCandidate {
        ClaudeSessionCandidate(id: id, hasSession: session, claudeRunning: claude)
    }

    @Test func theActiveTabWinsWhenItRunsClaude() {
        let pick = ClaudeSessionPicker.pick(
            candidates: [candidate(a), candidate(b, claude: true), candidate(c, claude: true)], activeID: c, previous: nil)
        #expect(pick == c)
    }

    @Test func aBackgroundTabIsUsedWhenTheActiveOneRunsNothing() {
        let pick = ClaudeSessionPicker.pick(
            candidates: [candidate(a), candidate(b, claude: true)], activeID: a, previous: nil)
        #expect(pick == b)
    }

    @Test func thePreviousChoiceIsKeptWhileItStillRunsClaude() {
        let pick = ClaudeSessionPicker.pick(
            candidates: [candidate(a, claude: true), candidate(b, claude: true)], activeID: a, previous: b)
        #expect(pick == b)  // no flipping between two busy tabs
    }

    @Test func thePreviousChoiceIsDroppedOnceClaudeEnds() {
        let pick = ClaudeSessionPicker.pick(
            candidates: [candidate(a, claude: true), candidate(b)], activeID: a, previous: b)
        #expect(pick == a)
    }

    @Test func withoutClaudeTheActiveTabIsReported() {
        let pick = ClaudeSessionPicker.pick(candidates: [candidate(a), candidate(b)], activeID: b, previous: nil)
        #expect(pick == b)
    }

    @Test func aDeadActiveSessionFallsBackToOneThatHasAShell() {
        let pick = ClaudeSessionPicker.pick(
            candidates: [candidate(a, session: false), candidate(b)], activeID: a, previous: nil)
        #expect(pick == b)
    }

    @Test func noCandidatesReportsTheActiveId() {
        #expect(ClaudeSessionPicker.pick(candidates: [], activeID: a, previous: nil) == a)
    }
}

@MainActor
@Suite struct LiveClaudeStatusSourceTests {
    @Test func theBackgroundTabThatRunsClaudeFeedsThePill() {
        let shared = TerminalSession(startShell: { _, _ in })
        var made: [TerminalSession] = []
        let tabs = TerminalTabs(shared: shared, makeSession: {
            let session = TerminalSession(startShell: { _, _ in })
            made.append(session)
            return session
        })
        tabs.newTab()
        tabs.select(index: 0)
        let source = LiveClaudeStatusSource(tabs: tabs, claudeRunning: { $0 === made[0] }, now: { Date() })
        #expect(source.chosen() === made[0])
    }

    @Test func theChoiceIsComputedOncePerHalfSecond() {
        let shared = TerminalSession(startShell: { _, _ in })
        var scans = 0
        var clock = Date(timeIntervalSince1970: 5_000)
        let tabs = TerminalTabs(shared: shared, makeSession: { TerminalSession(startShell: { _, _ in }) })
        tabs.newTab()
        let source = LiveClaudeStatusSource(tabs: tabs, claudeRunning: { _ in scans += 1; return false }, now: { clock })
        _ = source.chosen()
        let afterFirst = scans
        _ = source.chosen()
        _ = source.chosen()
        #expect(scans == afterFirst)  // the four properties of one poll share one scan
        clock = clock.addingTimeInterval(0.6)
        _ = source.chosen()
        #expect(scans > afterFirst)
    }
}
