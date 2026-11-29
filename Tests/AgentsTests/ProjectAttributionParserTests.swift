import Foundation
import Testing
@testable import AgentsFeature

/// Synthetic transcripts only (never real content). The transcript folder is named like Claude Code names it:
/// the launch folder with every non alphanumeric character turned into a dash.
@Suite struct ProjectAttributionParserTests {
    static let launchPath = "/work/code"

    static func tool(_ name: String, _ path: String) -> String {
        "{\"type\":\"tool_use\",\"name\":\"\(name)\",\"input\":{\"file_path\":\"\(path)\"}}"
    }

    /// Grep / Glob / LS name a folder in `path`, not a file.
    static func folderTool(_ name: String, _ path: String) -> String {
        "{\"type\":\"tool_use\",\"name\":\"\(name)\",\"input\":{\"path\":\"\(path)\",\"pattern\":\"x\"}}"
    }

    static func line(_ id: String, cwd: String = launchPath, tools: [String] = [], output: Int = 5) -> String {
        """
        {"type":"assistant","timestamp":"2026-10-05T10:00:00.000Z","cwd":"\(cwd)","message":{"id":"\(id)","model":"claude-sonnet-5-5","usage":{"input_tokens":1,"output_tokens":\(output),"cache_creation_input_tokens":0,"cache_read_input_tokens":0},"content":[\(tools.joined(separator: ","))]}}
        """
    }

    /// `subagent`: the file sits where Claude Code keeps a subagent's transcript, `<launch>/<session>/subagents/`.
    private func transcript(_ lines: [String], folder: String?, subagent: Bool) throws -> (URL, URL) {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("agents-attr-\(UUID().uuidString)")
        var dir = root.appendingPathComponent(folder ?? ProjectResolver.encode(Self.launchPath))
        if subagent { dir = dir.appendingPathComponent("session-1").appendingPathComponent("subagents") }
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let file = dir.appendingPathComponent(subagent ? "agent-1.jsonl" : "s.jsonl")
        try (lines.joined(separator: "\n") + "\n").write(to: file, atomically: true, encoding: .utf8)
        return (root, file)
    }

    private func parse(_ lines: [String], repos: Set<String> = [
        "/work/code/autres/mac-island", "/work/code/odoo_tool_box", "/work/code/db19/silac",
    ], seed: ProjectLabel? = nil, folder: String? = nil, unreadable: Bool = false,
       subagent: Bool = false) throws -> [UsageRecord] {
        let (root, file) = try transcript(lines, folder: folder, subagent: subagent)
        defer { try? FileManager.default.removeItem(at: root) }
        let probe = FakeRepoProbe(repos: repos)
        if unreadable { probe.unreadable = [Self.launchPath] }
        let parsed = try ClaudeUsageParser.parse(file: file, seed: seed, resolver: ProjectResolver(probe: probe))
        return parsed.committed.records
    }

    private func labels(_ records: [UsageRecord]) -> [String] {
        records.map { $0.projectParent.isEmpty ? $0.project : "\($0.projectParent)/\($0.project)" }
    }

    // MARK: Per message

    @Test func aMessageIsAttributedToTheRepoOfTheFileItTouched() throws {
        let records = try parse([Self.line("a", tools: [Self.tool("Edit", "/work/code/autres/mac-island/A.swift")])])
        #expect(labels(records) == ["autres/mac-island"])
    }

    @Test func aMessageWithoutAPathKeepsTheLastProjectOfTheSession() throws {
        let records = try parse([
            Self.line("a", tools: [Self.tool("Edit", "/work/code/autres/mac-island/A.swift")]),
            Self.line("b"),  // chat or Bash only, still in the launch folder
            Self.line("c", tools: [Self.tool("Write", "/work/code/odoo_tool_box/x.py")]),
            Self.line("d"),
        ])
        #expect(labels(records) == ["autres/mac-island", "autres/mac-island", "code/odoo_tool_box", "code/odoo_tool_box"])
    }

    @Test func aPathOnALaterLineOfTheSameMessageWinsOverTheCarriedProject() throws {
        // Claude Code writes one line per content block: the usage first, the tool call on a later line.
        let records = try parse([
            Self.line("a", tools: [Self.tool("Edit", "/work/code/odoo_tool_box/x.py")]),
            Self.line("m", output: 9),  // carried: odoo_tool_box
            Self.line("m", tools: [Self.tool("Edit", "/work/code/autres/mac-island/A.swift")], output: 3),
        ])
        #expect(records.count == 2)
        #expect(records[1].outputTokens == 9)  // the fuller usage is kept
        #expect(labels(records)[1] == "autres/mac-island")  // and the project the message really touched
    }

    @Test func aProjectFoundOnTheFirstLineIsNotReplacedByALaterCarriedOne() throws {
        let records = try parse([
            Self.line("m", tools: [Self.tool("Edit", "/work/code/autres/mac-island/A.swift")], output: 3),
            Self.line("m", output: 9),
        ])
        #expect(records.count == 1)
        #expect(records[0].outputTokens == 9)
        #expect(labels(records) == ["autres/mac-island"])
    }

    @Test func whenAMessageTouchesSeveralProjectsTheMostTouchedWins() throws {
        let records = try parse([Self.line("a", tools: [
            Self.tool("Read", "/work/code/odoo_tool_box/a.py"),
            Self.tool("Edit", "/work/code/autres/mac-island/A.swift"),
            Self.tool("Edit", "/work/code/autres/mac-island/B.swift"),
        ])])
        #expect(labels(records) == ["autres/mac-island"])
    }

    @Test func theVotesOfOneMessageAddUpAcrossItsLinesTheWayClaudeCodeWritesThem() throws {
        // Real transcripts hold ONE content block per line: the same message id, one tool call on each line.
        let records = try parse([
            Self.line("m", tools: [Self.tool("Read", "/work/code/odoo_tool_box/a.py")]),
            Self.line("m", tools: [Self.tool("Edit", "/work/code/autres/mac-island/A.swift")]),
            Self.line("m", tools: [Self.tool("Edit", "/work/code/autres/mac-island/B.swift")]),
            Self.line("n"),  // the next message carries what the previous one settled on
        ])
        #expect(labels(records) == ["autres/mac-island", "autres/mac-island"])
    }

    @Test func aTieBetweenProjectsKeepsTheFirstOne() throws {
        let records = try parse([
            Self.line("m", tools: [Self.tool("Read", "/work/code/odoo_tool_box/a.py")]),
            Self.line("m", tools: [Self.tool("Read", "/work/code/autres/mac-island/A.swift")]),
        ])
        #expect(labels(records) == ["code/odoo_tool_box"])
    }

    @Test func aCdIntoAProjectIsASignalAndSurvivesTheReturnToTheLaunchFolder() throws {
        let records = try parse([
            Self.line("a", cwd: "/work/code/autres/mac-island"),
            Self.line("b", cwd: "/work/code"),
        ])
        #expect(labels(records) == ["autres/mac-island", "autres/mac-island"])
    }

    @Test func withNoSignalAtAllTheLaunchFolderIsTheGeneralBucket() throws {
        let records = try parse([Self.line("a"), Self.line("b")])
        #expect(labels(records) == ["code (général)", "code (général)"])
    }

    @Test func readingTheKitDoesNotBillTheKit() throws {
        let records = try parse([
            Self.line("a", tools: [Self.tool("Edit", "/work/code/odoo_tool_box/x.py")]),
            Self.line("b", tools: [Self.tool("Read", "/work/code/.claude/modules/orm.md")]),
        ])
        #expect(labels(records) == ["code/odoo_tool_box", "code/odoo_tool_box"])
    }

    @Test func filesOutsideTheLaunchFolderCreateNoProject() throws {
        let records = try parse([
            Self.line("a", tools: [Self.tool("Edit", "/work/code/odoo_tool_box/x.py")]),
            Self.line("b", tools: [Self.tool("Read", "/Users/me/odoo/addons/a.py")]),
        ], repos: ["/work/code/odoo_tool_box", "/Users/me/odoo"])
        #expect(labels(records) == ["code/odoo_tool_box", "code/odoo_tool_box"])
    }

    // MARK: Resuming and older layouts

    @Test func aResumedReadStartsFromTheLastProjectOfTheCache() throws {
        let records = try parse([Self.line("b")], seed: ProjectLabel(name: "mac-island", parent: "autres"))
        #expect(labels(records) == ["autres/mac-island"])
    }

    @Test func aResumedReadNeverRewritesWhatIsAlreadyCached() throws {
        // The cached part ended in odoo_tool_box: the new lines continue it, they do not go back and change it.
        let records = try parse(
            [Self.line("a"), Self.line("b", tools: [Self.tool("Edit", "/work/code/autres/mac-island/A.swift")])],
            seed: ProjectLabel(name: "odoo_tool_box", parent: "code"))
        #expect(labels(records) == ["code/odoo_tool_box", "autres/mac-island"])
    }

    @Test func aSeedThatIsNotARealProjectIsIgnoredSoAResumeMatchesAColdRead() throws {
        // The cache ended on an old-rule label (no parent): continuing "from" it would invent a project.
        let lines = [Self.line("a", cwd: "/elsewhere/x"), Self.line("b")]
        let cold = try parse(lines)
        let resumed = try parse([lines[1]], seed: ProjectLabel(name: "x", parent: ""))
        #expect(labels(cold).last == labels(resumed).last)
        #expect(labels(resumed) == ["code (général)"])
    }

    @Test func aFolderThatIsNotAnEncodedPathKeepsTheOldRule() throws {
        let records = try parse(
            [Self.line("a", cwd: "/work/code/autres/mac-island", tools: [Self.tool("Edit", "/work/code/odoo_tool_box/x.py")])],
            folder: "p1")
        #expect(labels(records) == ["mac-island"])  // last component of the cwd, no parent
    }

    @Test func anUnreadableLaunchFolderKeepsTheOldRuleInsteadOfGuessing() throws {
        let records = try parse(
            [Self.line("a", cwd: "/work/code", tools: [Self.tool("Edit", "/work/code/autres/mac-island/A.swift")])],
            unreadable: true)
        #expect(labels(records) == ["code"])
    }

    @Test func theOldParsersAreUnchanged() {
        let records = ClaudeUsageParser.parse(lines: [Self.line("a", cwd: "/work/code/autres/mac-island")]).records
        #expect(labels(records) == ["mac-island"])
    }

    // MARK: Folders and the start of a file (found on real data)

    @Test func grepAndGlobNameAFolderAndThatIsASignal() throws {
        let records = try parse([
            Self.line("a", tools: [Self.folderTool("Grep", "/work/code/odoo_tool_box/app")]),
            Self.line("b", tools: [Self.folderTool("Glob", "/work/code/autres/mac-island")]),
        ])
        #expect(labels(records) == ["code/odoo_tool_box", "autres/mac-island"])
    }

    @Test func aGrepOfTheLaunchFolderItselfSaysNothing() throws {
        let records = try parse([Self.line("a", tools: [Self.folderTool("Grep", "/work/code")])])
        #expect(labels(records) == ["code (général)"])
    }

    @Test func aSubagentsFirstMessagesTakeTheFirstProjectItWorksOn() throws {
        // A subagent starts with no context: its first messages ran before it read anything. It works on one
        // project, so they take the first one it names.
        let records = try parse([
            Self.line("a"),
            Self.line("b"),
            Self.line("c", tools: [Self.tool("Edit", "/work/code/autres/mac-island/A.swift")]),
            Self.line("d"),
        ], subagent: true)
        #expect(labels(records) == ["autres/mac-island", "autres/mac-island", "autres/mac-island", "autres/mac-island"])
    }

    @Test func aMainSessionsOpeningStaysGeneralInsteadOfMovingIntoTheFirstProjectEdited() throws {
        // Planning and research at the start of a session belong to no project in particular.
        let records = try parse([
            Self.line("a"),
            Self.line("b", tools: [Self.tool("Edit", "/work/code/autres/mac-island/A.swift")]),
        ])
        #expect(labels(records) == ["code (général)", "autres/mac-island"])
    }

    @Test func aSubagentWithNoSignalStaysGeneralFromStartToEnd() throws {
        #expect(labels(try parse([Self.line("a"), Self.line("b")], subagent: true)) == ["code (général)", "code (général)"])
    }
}

/// The back-fill works on the records alone, so a file read whole and the same file read in two goes agree.
@Suite struct LeadingBackfillTests {
    private func record(_ project: String, _ parent: String = "") -> UsageRecord {
        UsageRecord(messageID: nil, model: "m", timestamp: Date(timeIntervalSince1970: 1), inputTokens: 1, outputTokens: 0,
                    cacheCreationTokens: 0, cacheReadTokens: 0, project: project, projectParent: parent)
    }

    private func names(_ records: [UsageRecord]) -> [String] { records.map { "\($0.projectParent)/\($0.project)" } }

    @Test func theLeadingGeneralRunTakesTheFirstRealProject() {
        var records = [record("code (général)"), record("code (général)"), record("mac-island", "autres"), record("odoo", "code")]
        ClaudeUsageParser.backfillLeading(&records)
        #expect(names(records) == ["autres/mac-island", "autres/mac-island", "autres/mac-island", "code/odoo"])
    }

    @Test func aGeneralRecordAfterTheFirstProjectIsLeftAlone() {
        var records = [record("mac-island", "autres"), record("code (général)")]
        ClaudeUsageParser.backfillLeading(&records)
        #expect(names(records) == ["autres/mac-island", "/code (général)"])
    }

    @Test func nothingChangesWithoutAnyRealProject() {
        var records = [record("code (général)"), record("code (général)")]
        ClaudeUsageParser.backfillLeading(&records)
        #expect(names(records) == ["/code (général)", "/code (général)"])
    }

    @Test func anOldRuleRecordStopsTheRun() {
        var records = [record("code (général)"), record("elsewhere"), record("mac-island", "autres")]
        ClaudeUsageParser.backfillLeading(&records)
        #expect(names(records) == ["/code (général)", "/elsewhere", "autres/mac-island"])
    }

    @Test func aCachedPartAndItsResumedPartGiveTheSameAsOneColdRead() {
        let cold = [record("code (général)"), record("code (général)"), record("mac-island", "autres")]
        var whole = cold
        ClaudeUsageParser.backfillLeading(&whole)
        var resumed = Array(cold.prefix(2))   // cached before the session touched anything
        resumed += Array(cold.suffix(1))      // the resumed read
        ClaudeUsageParser.backfillLeading(&resumed)
        #expect(names(whole) == names(resumed))
    }
}
