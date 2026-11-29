import Foundation
import Testing
@testable import AgentsFeature

/// A file read in two goes (the model refreshes every minute while a session works) must end with the same
/// labels as the same file read whole, even when the refresh lands in the middle of a message.
@Suite struct ProjectResumeTests {
    private let launchPath = "/work/code"
    private let repos: Set<String> = ["/work/code/autres/mac-island", "/work/code/odoo_tool_box"]

    private func makeFolder() throws -> (root: URL, file: URL) {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("agents-resume-\(UUID().uuidString)")
        let dir = root.appendingPathComponent(ProjectResolver.encode(launchPath))
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return (root, dir.appendingPathComponent("s.jsonl"))
    }

    private func append(_ lines: [String], to file: URL) throws {
        let text = lines.joined(separator: "\n") + "\n"
        if let handle = try? FileHandle(forWritingTo: file) {
            defer { try? handle.close() }
            try handle.seekToEnd()
            try handle.write(contentsOf: Data(text.utf8))
        } else {
            try text.write(to: file, atomically: true, encoding: .utf8)
        }
    }

    private func source(_ root: URL) -> ClaudeUsageSource {
        var source = ClaudeUsageSource(directory: root, store: nil)
        source.resolver = ProjectResolver(probe: FakeRepoProbe(repos: repos))
        return source
    }

    private func label(_ records: [UsageRecord], _ id: String) -> String? {
        records.first { $0.messageID == id }.map { "\($0.projectParent)/\($0.project)" }
    }

    private func line(_ id: String, tools: [String] = [], output: Int) -> String {
        ProjectAttributionParserTests.line(id, tools: tools, output: output)
    }

    private func edit(_ project: String, _ file: String) -> String {
        ProjectAttributionParserTests.tool("Edit", "/work/code/\(project)/\(file)")
    }

    @Test func aRefreshInsideAMessageGivesTheLabelOfAColdRead() throws {
        let (root, file) = try makeFolder()
        defer { try? FileManager.default.removeItem(at: root) }
        let first = [line("m", tools: [edit("autres/mac-island", "A.swift")], output: 3),
                     line("m", tools: [edit("autres/mac-island", "B.swift")], output: 4)]
        let later = [line("m", tools: [ProjectAttributionParserTests.tool("Read", "/work/code/odoo_tool_box/a.py")], output: 5)]

        try append(first, to: file)
        let resumable = source(root)
        _ = resumable.load(modifiedSince: nil)        // the refresh lands here, inside message m
        try append(later, to: file)
        let resumed = resumable.load(modifiedSince: nil)
        let cold = source(root).load(modifiedSince: nil)   // a fresh source: nothing cached, the file read whole

        #expect(label(cold.records, "m") == "autres/mac-island")   // 2 votes against 1
        #expect(label(resumed.records, "m") == label(cold.records, "m"))
        #expect(resumed.records.count == cold.records.count)
    }

    @Test func aRefreshInsideAMessageWithEqualOutputAlsoMatches() throws {
        let (root, file) = try makeFolder()
        defer { try? FileManager.default.removeItem(at: root) }
        let first = [line("a", tools: [edit("odoo_tool_box", "x.py")], output: 5),
                     line("m", output: 5)]                                   // text only: carried odoo_tool_box
        let later = [line("m", tools: [edit("autres/mac-island", "A.swift")], output: 5)]

        try append(first, to: file)
        let resumable = source(root)
        _ = resumable.load(modifiedSince: nil)
        try append(later, to: file)
        let resumed = resumable.load(modifiedSince: nil)
        let cold = source(root).load(modifiedSince: nil)

        #expect(label(cold.records, "m") == "autres/mac-island")
        #expect(label(resumed.records, "m") == label(cold.records, "m"))
    }

    @Test func aRefreshBetweenTwoMessagesStillResumesFromTheCache() throws {
        let (root, file) = try makeFolder()
        defer { try? FileManager.default.removeItem(at: root) }
        try append([line("a", tools: [edit("odoo_tool_box", "x.py")], output: 5)], to: file)
        let resumable = source(root)
        _ = resumable.load(modifiedSince: nil)
        try append([line("b", output: 5)], to: file)                          // no file: carries odoo_tool_box
        let resumed = resumable.load(modifiedSince: nil)
        #expect(label(resumed.records, "b") == "code/odoo_tool_box")
        #expect(resumed.records.count == 2)
    }
}
