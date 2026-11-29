import Foundation
import Testing
@testable import AgentsFeature

/// Synthetic folders only: the probe is a fake, no disk is read.
final class FakeRepoProbe: RepoProbe, @unchecked Sendable {
    var repos: Set<String>
    var unreadable: Set<String> = []
    var files: Set<String> = []
    /// Paths that do not exist (a deleted or renamed folder): not listable, and `exists` says so.
    var missing: Set<String> = []
    private let lock = NSLock()
    private var counts: [String: Int] = [:]

    init(repos: Set<String>) { self.repos = repos }

    func isRepoRoot(_ directory: String) -> Bool {
        lock.withLock { counts[directory, default: 0] += 1 }
        return repos.contains(directory)
    }

    func canRead(_ directory: String) -> Bool { !unreadable.contains(directory) && !missing.contains(directory) }

    func exists(_ path: String) -> Bool { !missing.contains(path) }

    func isFile(_ path: String) -> Bool { files.contains(path) }

    func calls(_ directory: String) -> Int { lock.withLock { counts[directory] ?? 0 } }
}

@Suite struct ProjectResolverTests {
    private let launchPath = "/work/code"
    private var launch: String { ProjectResolver.encode(launchPath) }

    private func resolver(_ repos: Set<String>) -> (ProjectResolver, FakeRepoProbe) {
        let probe = FakeRepoProbe(repos: repos)
        return (ProjectResolver(probe: probe), probe)
    }

    // MARK: Which folder a touched file belongs to

    @Test func theTopmostRepoWinsSoASubmoduleDoesNotStealItsParent() {
        let (resolver, _) = resolver(["/work/code/db19/silac", "/work/code/db19/silac/shared"])
        let label = resolver.label(forPath: "/work/code/db19/silac/shared/models/a.py", tool: .write, launch: launch)
        #expect(label == ProjectLabel(name: "silac", parent: "db19"))
    }

    @Test func aRepoRightBelowTheLaunchFolderIsPrefixedByTheLaunchFolder() {
        let (resolver, _) = resolver(["/work/code/odoo_tool_box"])
        let label = resolver.label(forPath: "/work/code/odoo_tool_box/app/x.py", tool: .write, launch: launch)
        #expect(label == ProjectLabel(name: "odoo_tool_box", parent: "code"))
    }

    @Test func aRepoTwoLevelsDownIsPrefixedByItsParentFolder() {
        let (resolver, _) = resolver(["/work/code/autres/mac-island"])
        let label = resolver.label(forPath: "/work/code/autres/mac-island/Sources/A.swift", tool: .write, launch: launch)
        #expect(label == ProjectLabel(name: "mac-island", parent: "autres"))
    }

    @Test func whenTheLaunchFolderIsARepoEverythingBelowIsThatRepo() {
        let (resolver, _) = resolver(["/work/code", "/work/code/vendor/lib"])
        let label = resolver.label(forPath: "/work/code/vendor/lib/a.c", tool: .write, launch: launch)
        #expect(label == ProjectLabel(name: "code", parent: "work"))
    }

    @Test func noRepoFallsBackToTheFirstFolderBelowTheLaunchFolder() {
        let (resolver, _) = resolver([])
        let label = resolver.label(forPath: "/work/code/skills/x/y.md", tool: .write, launch: launch)
        #expect(label == ProjectLabel(name: "skills", parent: "code"))
    }

    @Test func aFileDirectlyInTheLaunchFolderGivesNoSignal() {
        let (resolver, _) = resolver([])
        #expect(resolver.label(forPath: "/work/code/README.md", tool: .write, launch: launch) == nil)
    }

    @Test func pathsOutsideTheLaunchFolderGiveNoSignal() {
        let (resolver, _) = resolver(["/Users/me/odoo", "/tmp/x"])
        #expect(resolver.label(forPath: "/Users/me/odoo/addons/a.py", tool: .read, launch: launch) == nil)
        #expect(resolver.label(forPath: "/Users/me/.claude/CLAUDE.md", tool: .write, launch: launch) == nil)
        #expect(resolver.label(forPath: "/tmp/x/a.txt", tool: .write, launch: launch) == nil)
    }

    @Test func aSiblingFolderWithTheSamePrefixIsNotInsideTheLaunchFolder() {
        let (resolver, _) = resolver(["/work/code2/app"])
        #expect(resolver.label(forPath: "/work/code2/app/a.py", tool: .write, launch: launch) == nil)
    }

    @Test func readingTheKitNeverBillsItButEditingItDoes() {
        let (resolver, _) = resolver([])
        #expect(resolver.label(forPath: "/work/code/.claude/modules/orm.md", tool: .read, launch: launch) == nil)
        #expect(resolver.label(forPath: "/work/code/.claude/modules/orm.md", tool: .write, launch: launch)
            == ProjectLabel(name: ".claude", parent: "code"))
    }

    @Test func spacesDotsAndUnderscoresEncodeTheWayClaudeCodeNamesItsFolders() {
        #expect(ProjectResolver.encode("/Users/me/Desktop/GOOGLE DRIVE/code") == "-Users-me-Desktop-GOOGLE-DRIVE-code")
        #expect(ProjectResolver.encode("/work/a.b_c") == "-work-a-b-c")
        let spaced = "/Users/me/Desktop/GOOGLE DRIVE/code"
        let (resolver, _) = resolver(["\(spaced)/autres/mac-island"])
        let label = resolver.label(
            forPath: "\(spaced)/autres/mac-island/a.swift", tool: .write, launch: ProjectResolver.encode(spaced))
        #expect(label == ProjectLabel(name: "mac-island", parent: "autres"))
    }

    @Test func eachFolderIsProbedOnce() {
        let (resolver, probe) = resolver(["/work/code/autres/mac-island"])
        for file in ["a.swift", "b.swift", "Sources/c.swift"] {
            _ = resolver.label(forPath: "/work/code/autres/mac-island/\(file)", tool: .write, launch: launch)
        }
        #expect(probe.calls("/work/code/autres/mac-island") == 1)
        #expect(probe.calls("/work/code/autres") == 1)
    }

    @Test func anUnreadableLaunchFolderGivesNoSignalInsteadOfAGuess() {
        // macOS can refuse the Desktop folder: every `.git` would look absent and every repo would collapse
        // into its first folder. No signal is the honest answer.
        let (resolver, probe) = resolver(["/work/code/autres/mac-island"])
        probe.unreadable = ["/work/code"]
        #expect(resolver.label(forPath: "/work/code/autres/mac-island/a.swift", tool: .write, launch: launch) == nil)
    }

    // MARK: Where a session stands (its cwd)

    @Test func theLaunchFolderItselfIsTheGeneralBucket() {
        let (resolver, _) = resolver([])
        #expect(resolver.directory("/work/code", launch: launch)
            == .atLaunch(ProjectLabel(name: "code (général)", parent: "")))
    }

    @Test func aLaunchFolderThatIsARepoIsThatRepoNotAGeneralBucket() {
        let (resolver, _) = resolver(["/work/code"])
        #expect(resolver.directory("/work/code", launch: launch) == .atLaunch(ProjectLabel(name: "code", parent: "work")))
    }

    @Test func aCwdInsideAProjectIsThatProject() {
        let (resolver, _) = resolver(["/work/code/autres/mac-island"])
        #expect(resolver.directory("/work/code/autres/mac-island/Sources", launch: launch)
            == .project(ProjectLabel(name: "mac-island", parent: "autres")))
        #expect(resolver.directory("/work/code/autres/mac-island", launch: launch)
            == .project(ProjectLabel(name: "mac-island", parent: "autres")))
    }

    @Test func aCwdOutsideTheLaunchFolderIsOutside() {
        let (resolver, _) = resolver([])
        #expect(resolver.directory("/tmp/scratch", launch: launch) == .outside)
    }

    @Test func namesAreCappedAndCleaned() {
        let long = String(repeating: "n", count: 200)
        let (resolver, _) = resolver(["/work/code/\(long)"])
        let label = resolver.label(forPath: "/work/code/\(long)/a.txt", tool: .write, launch: launch)
        #expect(label?.name.count == 64)
    }

    // MARK: Worktrees and nested transcripts (found on real data)

    @Test func aWorktreeCountsForItsMainRepoNotForAProjectNamedAfterTheAgent() {
        let worktree = "/work/code/autres/mac-island/.claude/worktrees/agent-a1b2"
        let (resolver, _) = resolver([worktree, "/work/code/autres/mac-island"])
        let launch = ProjectResolver.encode(worktree)
        #expect(resolver.directory(worktree, launch: launch)
            == .atLaunch(ProjectLabel(name: "mac-island", parent: "autres")))
        #expect(resolver.label(forPath: worktree + "/Sources/A.swift", tool: .write, launch: launch)
            == ProjectLabel(name: "mac-island", parent: "autres"))
    }

    @Test func aWorktreeInsideTheLaunchFolderIsItsMainRepoToo() {
        let (resolver, _) = resolver(["/work/code/autres/mac-island"])
        let path = "/work/code/autres/mac-island/.claude/worktrees/agent-a1b2/Sources/A.swift"
        #expect(resolver.label(forPath: path, tool: .write, launch: launch)
            == ProjectLabel(name: "mac-island", parent: "autres"))
    }

    @Test func theLaunchFolderIsFoundFromANestedSubagentTranscript() {
        let top = URL(fileURLWithPath: "/h/.claude/projects/-work-code/aaaa-bbbb.jsonl")
        let nested = URL(fileURLWithPath: "/h/.claude/projects/-work-code/aaaa-bbbb/subagents/agent-1.jsonl")
        let notEncoded = URL(fileURLWithPath: "/tmp/p1/x.jsonl")
        #expect(ClaudeUsageParser.launchFolder(of: top) == "-work-code")
        #expect(ClaudeUsageParser.launchFolder(of: nested) == "-work-code")
        #expect(ClaudeUsageParser.launchFolder(of: notEncoded) == nil)
    }

    // MARK: Found on real data: case and the home folder

    @Test func aLaunchFolderNamedWithAnotherCaseStillMatches() {
        // macOS volumes ignore case: Claude Code named the transcript folder "...-Code" for a path now reported
        // as ".../code".
        let (resolver, _) = resolver(["/work/code/autres/mac-island"])
        let label = resolver.label(
            forPath: "/work/code/autres/mac-island/a.swift", tool: .write, launch: ProjectResolver.encode("/work/Code"))
        #expect(label == ProjectLabel(name: "mac-island", parent: "autres"))
    }

    @Test func theHomeFolderIsATildeNeverTheUserName() {
        let probe = FakeRepoProbe(repos: ["/Users/me/squareflow_tools_box"])
        let resolver = ProjectResolver(probe: probe, home: "/Users/me")
        let launch = ProjectResolver.encode("/Users/me")
        #expect(resolver.directory("/Users/me", launch: launch) == .atLaunch(ProjectLabel(name: "~ (général)", parent: "")))
        #expect(resolver.label(forPath: "/Users/me/squareflow_tools_box/a.py", tool: .write, launch: launch)
            == ProjectLabel(name: "squareflow_tools_box", parent: "~"))
    }

    @Test func aFolderTouchedByGrepOrGlobCountsLikeAFileInsideIt() {
        let (resolver, _) = resolver(["/work/code/autres/mac-island"])
        #expect(resolver.label(forPath: "/work/code/autres/mac-island", tool: .read, launch: launch, isDirectory: true)
            == ProjectLabel(name: "mac-island", parent: "autres"))
        #expect(resolver.label(forPath: "/work/code/autres/mac-island/Sources", tool: .read, launch: launch, isDirectory: true)
            == ProjectLabel(name: "mac-island", parent: "autres"))
        #expect(resolver.label(forPath: "/work/code", tool: .read, launch: launch, isDirectory: true) == nil)
    }

    // MARK: What the review found

    @Test func aGrepOnASingleFileNamesNoProjectAfterTheFile() {
        let (resolver, probe) = resolver(["/work/code/autres/mac-island"])
        probe.files = ["/work/code/CLAUDE.md", "/work/code/autres/mac-island/README.md"]
        #expect(resolver.label(forPath: "/work/code/CLAUDE.md", tool: .read, launch: launch, isDirectory: true) == nil)
        #expect(resolver.label(forPath: "/work/code/autres/mac-island/README.md", tool: .read, launch: launch, isDirectory: true)
            == ProjectLabel(name: "mac-island", parent: "autres"))
    }

    @Test func aFirstFolderThatMacOSWillNotListIsNoSignalInsteadOfAGuess() {
        // The launch folder is "~" and Desktop is refused: every repo under it would collapse into "~ > Desktop".
        let (resolver, probe) = resolver([])
        probe.unreadable = ["/work/code/skills"]
        #expect(resolver.label(forPath: "/work/code/skills/x/y.md", tool: .write, launch: launch) == nil)
        #expect(resolver.label(forPath: "/work/code/tasks/x/y.md", tool: .write, launch: launch)
            == ProjectLabel(name: "tasks", parent: "code"))
    }

    @Test func aRepoCreatedLaterIsFoundOnceTheNegativeAnswerHasExpired() {
        let probe = FakeRepoProbe(repos: [])
        var uptime = 1_000.0
        let resolver = ProjectResolver(probe: probe, home: "/Users/me", now: { uptime })
        let path = "/work/code/autres/newapp/a.swift"
        #expect(resolver.label(forPath: path, tool: .write, launch: launch) == ProjectLabel(name: "autres", parent: "code"))
        probe.repos = ["/work/code/autres/newapp"]   // `git init` ran while the app stayed open
        uptime += 10
        #expect(resolver.label(forPath: path, tool: .write, launch: launch) == ProjectLabel(name: "autres", parent: "code"))
        uptime += ProjectResolver.negativeLifetime
        #expect(resolver.label(forPath: path, tool: .write, launch: launch) == ProjectLabel(name: "newapp", parent: "autres"))
    }

    @Test func aRepoNeverStopsBeingOneAndAnUnreadableFolderIsAskedAgain() {
        let probe = FakeRepoProbe(repos: ["/work/code/autres/mac-island"])
        var uptime = 5.0
        let resolver = ProjectResolver(probe: probe, home: "/Users/me", now: { uptime })
        probe.unreadable = ["/work/code"]
        #expect(resolver.label(forPath: "/work/code/autres/mac-island/a.swift", tool: .write, launch: launch) == nil)
        probe.unreadable = []   // the user granted access to the folder
        #expect(resolver.label(forPath: "/work/code/autres/mac-island/a.swift", tool: .write, launch: launch)
            == ProjectLabel(name: "mac-island", parent: "autres"))
        uptime += 100_000
        #expect(resolver.label(forPath: "/work/code/autres/mac-island/b.swift", tool: .write, launch: launch)
            == ProjectLabel(name: "mac-island", parent: "autres"))
        #expect(probe.calls("/work/code/autres/mac-island") == 1)   // a positive answer is kept
    }

    @Test func aDeletedFolderKeepsItsNameWhileARefusedOneGivesNoSignal() {
        let (resolver, probe) = resolver([])
        probe.missing = ["/work/code/old_proj"]       // renamed or removed since the session
        probe.unreadable = ["/work/code/skills"]      // exists, but macOS will not list it
        #expect(resolver.label(forPath: "/work/code/old_proj/y.py", tool: .write, launch: launch)
            == ProjectLabel(name: "old_proj", parent: "code"))
        #expect(resolver.label(forPath: "/work/code/skills/y.py", tool: .write, launch: launch) == nil)
    }
}
