import AppKit
import Darwin
import Foundation
import Testing
@testable import TerminalFeature

// MARK: Fakes

@MainActor
private final class FakeHandle: TerminalWindowHandle {
    let id: UUID
    let session: TerminalSession
    var title: String
    var pinned: Bool
    var frame: CGRect
    var directory: String
    var runningProgram: String?
    private(set) var shown = 0
    private(set) var closedCount = 0

    init(_ request: TerminalWindowRequest) {
        id = request.id
        session = TerminalSession(startShell: { _, _ in })
        title = "Terminal"
        pinned = request.pinned
        frame = request.frame
        directory = request.directory
    }

    private(set) var activated = 0
    func show(activate: Bool) {
        shown += 1
        if activate { activated += 1 }
    }
    func closeWindow() { closedCount += 1 }
}

@MainActor
private final class Bench {
    let defaults: UserDefaults
    var handles: [FakeHandle] = []
    let screen = CGRect(x: 0, y: 0, width: 1920, height: 1080)
    var islandProgram: String?

    init() {
        let suite = "terminal.windows.tests.\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suite)!
        defaults.removePersistentDomain(forName: suite)
    }

    func manager(
        now: @escaping () -> Date = Date.init, ask: @escaping ([String]) -> Bool = { _ in true }
    ) -> TerminalWindowManager {
        TerminalWindowManager(
            layout: TerminalLayoutStore(defaults: defaults),
            visibleScreens: { [screen] in [screen] },
            islandProgram: { [unowned self] in self.islandProgram },
            makeHandle: { [unowned self] request, _ in
                let handle = FakeHandle(request)
                self.handles.append(handle)
                return handle
            },
            now: now, askToQuit: ask)
    }
}

// MARK: Manager

@MainActor
@Suite struct TerminalWindowManagerTests {
    @Test func openCreatesOneIndependentSessionPerWindow() {
        let bench = Bench()
        let manager = bench.manager()
        let first = manager.open()
        let second = manager.open()
        #expect(first != second)
        #expect(manager.windows.count == 2)
        #expect(bench.handles.count == 2)
        #expect(bench.handles[0].session !== bench.handles[1].session)
        #expect(bench.handles[0].session !== TerminalSession.shared)
        #expect(bench.handles.allSatisfy { $0.shown == 1 })
    }

    @Test func newWindowsCascadeInsteadOfStackingExactly() {
        let bench = Bench()
        let manager = bench.manager()
        manager.open()
        manager.open()
        #expect(bench.handles[0].frame.origin != bench.handles[1].frame.origin)
        #expect(bench.screen.contains(bench.handles[1].frame))
    }

    @Test func focusShowsTheRightWindowOnly() {
        let bench = Bench()
        let manager = bench.manager()
        let first = manager.open()
        manager.open()
        manager.focus(first)
        #expect(bench.handles[0].shown == 2)
        #expect(bench.handles[1].shown == 1)
    }

    @Test func closedRemovesOnlyThatWindow() {
        let bench = Bench()
        let manager = bench.manager()
        let first = manager.open()
        let second = manager.open()
        manager.closed(first)
        #expect(manager.windows.map(\.id) == [second])
        manager.closed(first)  // twice: nothing happens
        #expect(manager.windows.count == 1)
    }

    @Test func runningProgramsListsEveryWindowAndTheIslandTab() {
        let bench = Bench()
        let manager = bench.manager()
        manager.open()
        manager.open()
        bench.handles[1].runningProgram = "claude"
        bench.islandProgram = "npm"
        #expect(manager.runningPrograms().sorted() == ["claude", "npm"])
        bench.handles[1].runningProgram = nil
        bench.islandProgram = nil
        #expect(manager.runningPrograms().isEmpty)
    }

    @Test func layoutRoundTripsFramesFoldersAndPin() {
        let bench = Bench()
        let manager = bench.manager()
        manager.open()
        manager.open()
        bench.handles[0].frame = CGRect(x: 100, y: 120, width: 800, height: 500)
        bench.handles[0].directory = NSHomeDirectory()
        bench.handles[1].pinned = true
        bench.handles[1].directory = "/tmp"
        manager.saveLayout()

        let later = Bench()
        let restored = TerminalWindowManager(
            layout: TerminalLayoutStore(defaults: bench.defaults),
            visibleScreens: { [bench] in [bench.screen] },
            islandProgram: { nil },
            makeHandle: { request, _ in
                let handle = FakeHandle(request)
                later.handles.append(handle)
                return handle
            })
        restored.restoreLayout()
        #expect(later.handles.count == 2)
        #expect(later.handles[0].frame == CGRect(x: 100, y: 120, width: 800, height: 500))
        #expect(later.handles[1].pinned)
        #expect(later.handles[1].directory == "/tmp")
        #expect(restored.windows.count == 2)
        #expect(later.handles.allSatisfy { $0.activated == 0 })  // reopened at launch: never takes the keyboard
    }

    @Test func restoreDoesNothingWhenReopeningIsOff() {
        let bench = Bench()
        let manager = bench.manager()
        manager.open()
        manager.saveLayout()
        TerminalLayoutStore(defaults: bench.defaults).reopenEnabled = false
        let again = bench.manager()
        again.restoreLayout()
        #expect(again.windows.isEmpty)
    }

    @Test func savingWithNoWindowClearsTheLayout() {
        let bench = Bench()
        let manager = bench.manager()
        let id = manager.open()
        manager.saveLayout()
        manager.closed(id)
        manager.saveLayout()
        let again = bench.manager()
        again.restoreLayout()
        #expect(again.windows.isEmpty)
    }

    // MARK: Quit question

    @Test func noRunningProgramNeverAsks() {
        let bench = Bench()
        var asked = 0
        let manager = bench.manager(ask: { _ in asked += 1; return true })
        manager.open()
        #expect(manager.confirmQuit())
        #expect(asked == 0)
    }

    @Test func aYesIsRememberedSoARelaunchThenTerminateAsksOnce() {
        let bench = Bench()
        bench.islandProgram = "claude"
        var asked: [[String]] = []
        var clock = Date(timeIntervalSince1970: 1_000_000)
        let manager = bench.manager(now: { clock }, ask: { asked.append($0); return true })
        #expect(manager.confirmQuit())
        clock = clock.addingTimeInterval(TerminalWindowManager.quitConfirmationLifetime - 1)
        #expect(manager.confirmQuit())  // the terminate that follows a confirmed relaunch
        #expect(asked == [["claude"]])
        clock = clock.addingTimeInterval(5)  // the yes has expired: a later, unrelated quit asks again
        #expect(manager.confirmQuit())
        #expect(asked.count == 2)
    }

    @Test func aNoIsNeverRemembered() {
        let bench = Bench()
        bench.islandProgram = "npm"
        var asked = 0
        let manager = bench.manager(ask: { _ in asked += 1; return false })
        #expect(!manager.confirmQuit())
        #expect(!manager.confirmQuit())
        #expect(asked == 2)
    }

    // MARK: Uninstall

    @Test func forgettingTheLayoutDropsItAndNothingIsWrittenAtQuit() {
        let bench = Bench()
        let manager = bench.manager()
        manager.open()
        manager.saveLayout()
        manager.forgetLayout()
        manager.prepareForTermination()  // runs at quit, after the preferences were wiped
        manager.scheduleSave()
        let again = bench.manager()
        again.restoreLayout()
        #expect(again.windows.isEmpty)
        #expect(bench.defaults.data(forKey: TerminalLayoutStore.layoutKey) == nil)
    }

    @Test func aCorruptLayoutIsIgnored() {
        let bench = Bench()
        bench.defaults.set(Data("not json".utf8), forKey: TerminalLayoutStore.layoutKey)
        let manager = bench.manager()
        manager.restoreLayout()
        #expect(manager.windows.isEmpty)
    }
}

// MARK: Frames

@Suite struct TerminalWindowFrameTests {
    private let screens = [CGRect(x: 0, y: 0, width: 1920, height: 1080)]

    @Test func aFrameOnAScreenIsKept() {
        let frame = CGRect(x: 200, y: 200, width: 700, height: 400)
        #expect(TerminalWindowFrame.clamped(frame, visibleScreens: screens) == frame)
    }

    @Test func aFrameOnAScreenThatIsGoneComesBackOntoOne() {
        let frame = CGRect(x: 4000, y: -900, width: 700, height: 400)
        let fixed = TerminalWindowFrame.clamped(frame, visibleScreens: screens)
        #expect(screens[0].contains(fixed))
        #expect(fixed.size == frame.size)
    }

    @Test func aFrameBiggerThanTheScreenIsShrunk() {
        let frame = CGRect(x: 0, y: 0, width: 5000, height: 4000)
        let fixed = TerminalWindowFrame.clamped(frame, visibleScreens: screens)
        #expect(screens[0].contains(fixed))
    }

    @Test func noScreenAtAllKeepsTheFrame() {
        let frame = CGRect(x: 10, y: 10, width: 700, height: 400)
        #expect(TerminalWindowFrame.clamped(frame, visibleScreens: []) == frame)
    }
}

// MARK: Ending one session

@MainActor
@Suite struct TerminalSessionEndTests {
    private func gone(_ pid: pid_t) -> Bool { kill(pid, 0) == -1 && errno == ESRCH }

    @Test func endKillsTheShellAndLeavesNoSession() async throws {
        let session = TerminalSession(startShell: { view, directory in
            view.startProcess(
                executable: "/bin/sh", args: ["-c", "exec sleep 600"], environment: nil,
                execName: nil, currentDirectory: directory)
        })
        _ = session.ensureRunning(directory: NSTemporaryDirectory())
        let pid = session.shellPid
        #expect(pid > 0)
        #expect(session.hasSession)
        session.end()
        #expect(!session.hasSession)
        for _ in 0..<60 where !gone(pid) { try await Task.sleep(for: .milliseconds(100)) }
        #expect(gone(pid))
        session.end()  // second call: nothing happens
        #expect(!session.hasSession)
    }

    @Test func ensureRunningWithADirectoryStartsThereAndFallsBackToHome() {
        var started: [String] = []
        let session = TerminalSession(startShell: { _, directory in started.append(directory) })
        _ = session.ensureRunning(directory: "/tmp")
        #expect(started == [TerminalProcessInfo.usableDirectory("/tmp")])
        session.end()
        _ = session.ensureRunning(directory: "/definitely/not/a/folder")
        #expect(started.last == NSHomeDirectory())
    }
}

// MARK: The window itself: closing ends the shell, a shell that exits closes the window

@MainActor
private final class OwnerSpy: TerminalWindowOwner {
    var closedIDs: [UUID] = []
    var saves = 0
    func closed(_ id: UUID) { closedIDs.append(id) }
    func scheduleSave() { saves += 1 }
    func openNewWindow() {}
}

@MainActor
@Suite struct TerminalWindowControllerTests {
    private func gone(_ pid: pid_t) -> Bool { kill(pid, 0) == -1 && errno == ESRCH }

    private func session(running script: String) -> TerminalSession {
        TerminalSession(startShell: { view, directory in
            view.startProcess(
                executable: "/bin/sh", args: ["-c", script], environment: nil, execName: nil,
                currentDirectory: directory)
        })
    }

    private func request(_ id: UUID) -> TerminalWindowRequest {
        TerminalWindowRequest(
            id: id, frame: CGRect(x: 100, y: 100, width: 500, height: 300),
            directory: NSTemporaryDirectory(), pinned: false)
    }

    private func wait(_ seconds: Double = 6, until condition: () -> Bool) async throws {
        var waited = 0.0
        while !condition(), waited < seconds {
            try await Task.sleep(for: .milliseconds(100))
            waited += 0.1
        }
    }

    @Test func closingTheWindowEndsItsShellAndTellsTheOwner() async throws {
        _ = NSApplication.shared
        let spy = OwnerSpy()
        let id = UUID()
        let session = session(running: "exec sleep 600")
        let controller = TerminalWindowController(request: request(id), owner: spy, session: session)
        let pid = session.shellPid
        #expect(pid > 0)
        controller.closeWindow()
        #expect(spy.closedIDs == [id])
        #expect(!session.hasSession)
        try await wait { gone(pid) }
        #expect(gone(pid))
    }

    @Test func aShellThatExitsClosesItsWindow() async throws {
        _ = NSApplication.shared
        let spy = OwnerSpy()
        let id = UUID()
        let controller = TerminalWindowController(
            request: request(id), owner: spy, session: session(running: "sleep 0.3"))
        try await wait { !spy.closedIDs.isEmpty }
        #expect(spy.closedIDs == [id])
        _ = controller
    }

    @Test func anIdleShellClosesWithoutAsking() {
        _ = NSApplication.shared
        let spy = OwnerSpy()
        let controller = TerminalWindowController(
            request: request(UUID()), owner: spy, session: session(running: "exec sleep 600"))
        #expect(controller.runningProgram == nil)
        #expect(controller.windowShouldClose(NSWindow()))
        controller.closeWindow()
    }
}
