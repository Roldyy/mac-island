import Foundation
import Testing
@testable import AgentsFeature

/// The v4 cache (a parent name per record), the rows keyed by (parent, project) and the card's row text.
@Suite struct ProjectCacheAndRowsTests {
    private func record(_ id: String, project: String, parent: String = "", tokens: Int = 100) -> UsageRecord {
        UsageRecord(
            messageID: id, model: "claude-sonnet-5-5", timestamp: Date(timeIntervalSince1970: 1_790_000_000),
            inputTokens: tokens, outputTokens: 0, cacheCreationTokens: 0, cacheReadTokens: 0,
            project: project, projectParent: parent)
    }

    private func entry(_ records: [UsageRecord]) -> UsageFileCache.Entry {
        var parse = ClaudeUsageParser.FileParse()
        parse.committed.records = records
        parse.committedOffset = 10
        return UsageFileCache.Entry(key: .init(size: 10, mtime: Date(timeIntervalSince1970: 1_790_000_000)), parse: parse,
                                    fingerprint: Data([1, 2, 3]))
    }

    // MARK: Cache

    @Test func theParentNameSurvivesTheCacheRoundTrip() throws {
        let data = UsageCacheCodec.encode(["a.jsonl": entry([
            record("1", project: "mac-island", parent: "autres"),
            record("2", project: "code (général)"),
        ])])
        let back = try UsageCacheCodec.decode(data)
        let records = try #require(back["a.jsonl"]?.parse.committed.records)
        #expect(records.map(\.project) == ["mac-island", "code (général)"])
        #expect(records.map(\.projectParent) == ["autres", ""])
    }

    @Test func aVersion3CacheIsRejectedWhole() throws {
        var data = UsageCacheCodec.encode(["a.jsonl": entry([record("1", project: "x")])])
        data.replaceSubrange(4..<8, with: [3, 0, 0, 0])  // the schema version, little endian
        #expect(throws: UsageCacheCodec.DecodeError.self) { try UsageCacheCodec.decode(data) }
        #expect(UsageCacheCodec.version == 4)
    }

    @Test func writingTheNewCacheRemovesTheSupersededFilesOnly() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("agents-cache-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        for name in ["usage-cache-v2.bin", "usage-cache-v3.bin", "usage-cache-v9.bin", "notes.txt"] {
            try Data([0]).write(to: folder.appendingPathComponent(name))
        }
        let store = UsageCacheStore(url: folder.appendingPathComponent("usage-cache-v\(UsageCacheCodec.version).bin"))
        #expect(store.write(["a.jsonl": entry([record("1", project: "x")])], keepingSince: nil))
        let left = try FileManager.default.contentsOfDirectory(atPath: folder.path).sorted()
        #expect(left == ["notes.txt", "usage-cache-v4.bin", "usage-cache-v9.bin"])
    }

    // MARK: Rows

    @Test func theSameNameUnderTwoParentsIsTwoRows() {
        let records = [
            record("1", project: "app", parent: "flutter", tokens: 300),
            record("2", project: "app", parent: "db19", tokens: 200),
            record("3", project: "app", parent: "flutter", tokens: 100),
        ]
        let summary = UsageAggregator.summarize(records, now: Date(timeIntervalSince1970: 1_790_000_100),
                                                calendar: UsageFormat.calendar, period: .month)
        #expect(summary.perProject.map(\.parent) == ["flutter", "db19"])
        #expect(summary.perProject.map(\.tokens) == [400, 200])
        #expect(Set(summary.perProject.map(\.id)).count == 2)
    }

    @Test func recordsWithoutAParentGroupLikeBefore() {
        let records = [record("1", project: "demo"), record("2", project: "demo"), record("3", project: "")]
        let summary = UsageAggregator.summarize(records, now: Date(timeIntervalSince1970: 1_790_000_100),
                                                calendar: UsageFormat.calendar, period: .month)
        #expect(summary.perProject.map(\.name).sorted() == [UsageAggregator.noProject, "demo"])
        #expect(summary.perProject.allSatisfy { $0.parent.isEmpty })
    }

    @Test func aRowShowsItsParentInGreyAndNamesItFully() {
        let row = ShareRow(name: "mac-island", tokens: 1, cost: 1, estimated: false, prefix: "autres")
        #expect(row.fullName == "autres › mac-island")
        #expect(ShareRow(name: "demo", tokens: 1, cost: 1, estimated: false).fullName == "demo")
        let other = ShareRow(name: "mac-island", tokens: 1, cost: 1, estimated: false, prefix: "flutter")
        #expect(row.id != other.id)  // two rows with one name must not collide in the list
    }
}
