import Foundation
import Testing
@testable import TerminalFeature

@MainActor
private final class FakeRestarting: TerminalRestarting {
    var decision: TerminalRestartDecision
    private(set) var restarts = 0
    init(_ decision: TerminalRestartDecision) { self.decision = decision }
    func restartDecision() -> TerminalRestartDecision { decision }
    func restartWithActiveProfile() { restarts += 1 }
}

@Suite struct TerminalRestartDecisionCombineTests {
    @Test func nothingRunningMeansColoursOnNextStart() {
        #expect(TerminalRestartDecision.combine([]) == .colorsOnNextStart)
        #expect(TerminalRestartDecision.combine([.colorsOnNextStart, .colorsOnNextStart]) == .colorsOnNextStart)
    }

    @Test func aShellInFrontOfNothingElseRestartsAtOnce() {
        #expect(TerminalRestartDecision.combine([.colorsOnNextStart, .restart, .restart]) == .restart)
    }

    @Test func oneProgramAnywhereAsksAndNamesIt() {
        #expect(TerminalRestartDecision.combine([.restart, .confirm(process: "claude")]) == .confirm(process: "claude"))
    }

    @Test func severalProgramsAreAllNamedOnceInOrder() {
        let decisions: [TerminalRestartDecision] = [
            .confirm(process: "claude"), .restart, .confirm(process: "npm"), .confirm(process: "claude"),
        ]
        #expect(TerminalRestartDecision.combine(decisions) == .confirm(process: "claude, npm"))
    }
}

@MainActor
@Suite struct AllTerminalsRestarterTests {
    @Test func decisionComesFromEveryTerminal() {
        let island = FakeRestarting(.restart)
        let window = FakeRestarting(.confirm(process: "claude"))
        let restarter = AllTerminalsRestarter(terminals: { [island, window] })
        #expect(restarter.restartDecision() == .confirm(process: "claude"))
    }

    @Test func restartReachesEveryTerminalIncludingWindowsOpenedLater() {
        let island = FakeRestarting(.restart)
        var windows: [FakeRestarting] = []
        let restarter = AllTerminalsRestarter(terminals: { [island] + windows })
        restarter.restartWithActiveProfile()
        let late = FakeRestarting(.restart)
        windows.append(late)  // a window opened after the restarter was built is still reached
        restarter.restartWithActiveProfile()
        #expect(island.restarts == 2)
        #expect(late.restarts == 1)
    }

    @Test func noTerminalMeansNothingToDo() {
        let restarter = AllTerminalsRestarter(terminals: { [] })
        #expect(restarter.restartDecision() == .colorsOnNextStart)
        restarter.restartWithActiveProfile()
    }
}
