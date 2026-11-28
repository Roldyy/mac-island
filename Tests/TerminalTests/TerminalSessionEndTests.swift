import AppKit
import Darwin
import Foundation
import Testing
@testable import TerminalFeature

// MARK: Ending one session (what closing a tab relies on)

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

    @Test func resettingTheTerminalKeepsItsTabShortcuts() {
        let session = TerminalSession(startShell: { view, directory in
            view.startProcess(
                executable: "/bin/sh", args: ["-c", "exec sleep 600"], environment: nil,
                execName: nil, currentDirectory: directory)
        })
        let first = session.ensureRunning(directory: NSTemporaryDirectory())
        var received: [TerminalKeyAction] = []
        first.onTabCommand = { received.append($0) }
        session.resetToFresh()  // "Réinitialiser", or a colour profile: a NEW view replaces the old one
        let second = session.ensureRunning()
        #expect(second !== first)
        second.perform(.newTab)
        #expect(received == [.newTab])  // Cmd+T still works in the new view
        session.end()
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
