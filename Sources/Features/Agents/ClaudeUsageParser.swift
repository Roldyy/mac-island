import ClaudeLiveKit
import Foundation

/// Pure parser for Claude Code `~/.claude/projects/**/*.jsonl` lines.
/// JSONL fields read (names only): type, timestamp, cwd, message.id, message.model, message.usage.
/// {input_tokens, output_tokens, cache_creation_input_tokens, cache_read_input_tokens}.
enum ClaudeUsageParser {
    struct Result: Sendable {
        var records: [UsageRecord] = []
        var hooks: [HookRun] = []
        var malformedLines = 0

        mutating func append(_ other: Result) {
            records.append(contentsOf: other.records)
            hooks.append(contentsOf: other.hooks)
            malformedLines += other.malformedLines
        }
    }

    private struct Line: Decodable {
        struct Message: Decodable {
            struct Usage: Decodable {
                var input_tokens: Int?
                var output_tokens: Int?
                var cache_creation_input_tokens: Int?
                var cache_read_input_tokens: Int?
            }
            /// Tool calls of the message. Lenient on purpose: `content` is a plain string on some lines and an item
            /// with an odd `input` must never turn the whole line into a malformed one.
            struct Item: Decodable {
                var type: String?
                var name: String?
                var command: String?
                /// The file a Read / Edit / Write / NotebookEdit call touched. Used to name the project, never kept.
                var path: String?
                /// The folder a Grep / Glob / LS call searched (its `path`). Same use, never kept.
                var folder: String?
                private enum Keys: String, CodingKey { case type, name, input }
                private enum InputKeys: String, CodingKey { case command, file_path, notebook_path, path }
                init(from decoder: Decoder) throws {
                    let c = try decoder.container(keyedBy: Keys.self)
                    type = try? c.decode(String.self, forKey: .type)
                    name = try? c.decode(String.self, forKey: .name)
                    let input = try? c.nestedContainer(keyedBy: InputKeys.self, forKey: .input)
                    command = input.flatMap { try? $0.decode(String.self, forKey: .command) }
                    path = input.flatMap { (try? $0.decode(String.self, forKey: .file_path))
                        ?? (try? $0.decode(String.self, forKey: .notebook_path)) }
                    folder = input.flatMap { try? $0.decode(String.self, forKey: .path) }
                }
            }
            struct Content: Decodable {
                var items: [Item] = []
                init(from decoder: Decoder) throws {
                    items = (try? [Item](from: decoder)) ?? []
                }
            }
            var id: String?
            var model: String?
            var usage: Usage?
            var content: Content?
        }
        var type: String?
        var timestamp: String?
        var cwd: String?
        var message: Message?
        // Undocumented fields: a value that is not a string is ignored, never a malformed line (its tokens count).
        var attributionAgent: LenientString?
        var attributionSkill: LenientString?
        var attributionMcpServer: LenientString?
        var attributionPlugin: LenientString?
    }

    /// A hook run: an `attachment` line of type hook_success / hook_cancelled. Numbers are read as Double so an
    /// odd JSON number never fails the decode.
    private struct HookLine: Decodable {
        struct Attachment: Decodable {
            var type: String?
            var hookName: String?
            var hookEvent: String?
            var exitCode: Double?
            var durationMs: Double?
            var timeoutMs: Double?
        }
        var type: String?
        var timestamp: String?
        var uuid: String?
        var attachment: Attachment?
    }

    private struct LenientString: Decodable {
        var value: String?
        init(from decoder: Decoder) throws {
            value = try? decoder.singleValueContainer().decode(String.self)
        }
    }

    /// "cd \"/a b\" && FOO=1 gh pr list" -> "gh". Quote-aware: a path with a blank is one word. Wrappers (cd, env
    /// assignments, sudo, env, time, nohup, command, builtin) are skipped, a loop or condition (for, while, until,
    /// if) yields the command after its `do` / `then`, and a path keeps its last component. nil when nothing
    /// runnable is left.
    static func bashBinary(_ command: String) -> String? {
        let wrappers: Set<String> = ["sudo", "env", "time", "nohup", "command", "exec", "builtin"]
        let loops: Set<String> = ["for", "while", "until", "if", "elif", "select", "case"]
        let joiners: Set<String> = ["&&", ";", "||"]
        var words = shellWords(command)
        for _ in 0..<40 {
            guard let raw = words.first else { return nil }
            let first = raw.trimmingCharacters(in: CharacterSet(charactersIn: "({"))
            if first.isEmpty { words.removeFirst(); continue }
            words[0] = first
            if first == "cd" || first == "pushd" {
                guard let end = words.indices.dropFirst().first(where: { joiners.contains(words[$0]) || words[$0].hasSuffix(";") })
                else { return nil }
                words.removeSubrange(0...end)
            } else if loops.contains(first) {
                guard let end = words.firstIndex(where: { $0 == "do" || $0 == "then" }) else { return nil }
                words.removeSubrange(0...end)
            } else if ["do", "then", "else"].contains(first) {
                words.removeFirst()
            } else if first.contains("="), !first.hasPrefix("-"), !first.hasPrefix("/") {
                words.removeFirst()
            } else if wrappers.contains(first) {
                words.removeFirst()
                while let flag = words.first, flag.hasPrefix("-") { words.removeFirst() }
            } else {
                break
            }
        }
        guard let word = words.first?.trimmingCharacters(in: CharacterSet(charactersIn: "({;)&|")),
              let initial = word.first, initial.isLetter || initial.isNumber || initial == "." || initial == "/" || initial == "_"
        else { return nil }
        let name = word.split(separator: "/").last.map(String.init) ?? word
        // A word only: a quoted phrase, an escape or a variable is a piece of the command, never a binary name.
        guard !name.isEmpty, name.count <= 40,
              name.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || "._+-".contains($0)) }) else { return nil }
        return name
    }

    /// Splits on blanks outside quotes; the quotes themselves are dropped.
    private static func shellWords(_ text: String) -> [String] {
        var words: [String] = []
        var current = ""
        var quote: Character?
        var started = false
        for character in text {
            if let open = quote {
                if character == open { quote = nil } else { current.append(character) }
            } else if character == "\"" || character == "'" {
                quote = character
                started = true
            } else if character == " " || character == "\t" || character == "\n" {
                if started || !current.isEmpty { words.append(current); current = ""; started = false }
            } else {
                current.append(character)
            }
        }
        if started || !current.isEmpty { words.append(current) }
        return words
    }

    static func parse(lines: [String]) -> Result {
        var result = Result()
        let parser = LineParser()
        for line in lines { parser.consume(Data(line.utf8), into: &result) }
        return result
    }

    static func parse(data: Data) -> Result {
        var result = Result()
        let parser = LineParser()
        for slice in data.split(separator: 0x0A, omittingEmptySubsequences: true) {
            parser.consume(Data(slice), into: &result)
        }
        return result
    }

    /// Streams a file from `offset`. `committed` holds only newline-terminated lines (safe to cache and to
    /// resume from `committedOffset`); `tail` is a last line without newline, parsed but never cached. A tail
    /// still being written counts as malformed until its newline lands (transient, the counter is only a hint).
    struct FileParse: Sendable {
        var committed = Result()
        var tail = Result()
        var committedOffset: UInt64 = 0
    }

    /// Most records one file keeps in memory. A real log holds a few thousand messages; the cap only stops a
    /// pathological file from growing the arrays without bound. Records past it are counted in `malformedLines`.
    static let maxRecordsPerFile = 250_000

    /// `seed` is the project the session was in when the cached part of this file ended (a resumed read starts
    /// from it). The launch folder comes from the transcript's own folder name; a folder that is not an encoded
    /// path (a test tree, another layout) keeps the plain cwd rule.
    static func parse(file url: URL, from offset: UInt64 = 0, maxRecords: Int = maxRecordsPerFile,
                      seed: ProjectLabel? = nil, resolver: ProjectResolver = .shared) throws -> FileParse {
        var out = FileParse()
        let launch = launchFolder(of: url)
        // Streams: a message id repeated once per content block is folded into one record as the lines arrive,
        // so the array never holds the repeats (they were the bulk of a transient copy per big file).
        let parser = LineParser(deduplicating: true, maxRecords: maxRecords, launch: launch, resolver: resolver, seed: seed)
        let outcome = try JSONLStream.read(url: url, from: offset) { parser.consume($0, into: &out.committed) }
        out.committed.malformedLines += outcome.oversizedLines
        out.committedOffset = outcome.committedOffset
        if offset == 0, isSubagentTranscript(url) { backfillLeading(&out.committed.records) }
        if let tail = outcome.tail {
            var scratch = Result()
            // Same session state as the committed part, so the tail names its project the same way.
            LineParser(deduplicating: false, maxRecords: maxRecords, launch: launch, resolver: resolver,
                       seed: parser.carried).consume(tail, into: &scratch)
            out.tail = scratch
        }
        return out
    }

    /// A subagent's transcript, kept in `<launch>/<session>/subagents/`.
    static func isSubagentTranscript(_ file: URL) -> Bool { file.path.contains("/subagents/") }

    /// A subagent starts with no context: its first messages, before it read or searched anything, hold the
    /// "general" label. It works on one project, so they take the first real project it names. Works on the
    /// records alone, so a file read whole and the same file resumed after a refresh give the same labels. A main
    /// session is never filled in: its opening (planning, research) belongs to no project in particular.
    static func backfillLeading(_ records: inout [UsageRecord]) {
        func isGeneral(_ record: UsageRecord) -> Bool { record.projectParent.isEmpty && record.project.hasSuffix(" (général)") }
        var end = 0
        while end < records.count, isGeneral(records[end]) { end += 1 }
        guard end > 0, end < records.count, !records[end].projectParent.isEmpty else { return }
        let name = Interner.shared.intern(records[end].project), parent = Interner.shared.intern(records[end].projectParent)
        for index in 0..<end {
            records[index].project = name
            records[index].projectParent = parent
        }
    }

    /// The encoded launch folder: the nearest folder above the transcript whose name looks like one (Claude Code
    /// starts it with a dash, the encoded leading slash). A subagent's transcript sits deeper, in
    /// `<launch>/<session>/subagents/`: most of the files of a real log are of that kind.
    static func launchFolder(of file: URL) -> String? {
        var folder = file.deletingLastPathComponent()
        for _ in 0..<4 {
            let name = folder.lastPathComponent
            if name.hasPrefix("-"), name.count > 1 { return name }
            if name == "projects" || name == "/" || name.isEmpty { return nil }
            folder = folder.deletingLastPathComponent()
        }
        return nil
    }

    /// Model and project names repeat across every record: one shared string each instead of a heap copy per
    /// record. Bounded, so a hostile log of unique names cannot grow it.
    private final class Interner: @unchecked Sendable {
        static let shared = Interner()
        private let lock = NSLock()
        private var table: [String: String] = [:]
        func intern(_ value: String) -> String {
            lock.withLock {
                if let known = table[value] { return known }
                if table.count < 512 { table[value] = value }
                return value
            }
        }
    }

    private final class LineParser {
        private let deduplicating: Bool
        private let maxRecords: Int
        /// message id -> index in the result being filled (streaming mode only, one result per parser).
        private var index: [String: Int] = [:]
        /// The encoded launch folder, nil = no sub-project detail (the plain cwd rule).
        private let launch: String?
        private let resolver: ProjectResolver
        /// The project the session was last seen in: a message with no file of its own carries it forward.
        private var carry: ProjectLabel?
        /// Ids whose project came from a file they touched (it wins over a carried one on a later line).
        private var touchedIDs: Set<String> = []
        /// The votes of the message being read. Claude Code writes ONE content block per line, repeating the message
        /// id, so the files a message touched are spread over its lines: the tally lives across them.
        private var tallyID: String?
        private var tally: [ProjectLabel: Int] = [:]
        private var tallyOrder: [ProjectLabel] = []

        init(deduplicating: Bool = false, maxRecords: Int = ClaudeUsageParser.maxRecordsPerFile,
             launch: String? = nil, resolver: ProjectResolver = .shared, seed: ProjectLabel? = nil) {
            self.deduplicating = deduplicating
            self.maxRecords = maxRecords
            self.launch = launch
            self.resolver = resolver
            // Only a real project (it has a parent) is a context to continue: an old-rule or general label is not,
            // and continuing from it would make a resumed read differ from a cold one.
            self.carry = seed.flatMap { $0.parent.isEmpty ? nil : $0 }
        }

        var carried: ProjectLabel? { carry }

        /// Tools whose `file_path` says which project a message worked on.
        private static let writeTools: Set<String> = ["Edit", "Write", "MultiEdit", "NotebookEdit"]
        /// Tools that search a folder: its `path` says where.
        private static let folderTools: Set<String> = ["Grep", "Glob", "LS"]

        /// The project of one line: the file it touched (the most touched when several), else the folder the
        /// session `cd`'d into, else the last project of the session, else where it was launched.
        private func label(for line: Line) -> (label: ProjectLabel?, fromFile: Bool) {
            guard let launch else { return (nil, false) }
            let id = line.message?.id
            if id == nil || id != tallyID { tally = [:]; tallyOrder = []; tallyID = id }
            for item in line.message?.content?.items ?? [] where item.type == "tool_use" {
                guard let name = item.name else { continue }
                let found: ProjectLabel?
                if Self.writeTools.contains(name), let path = item.path {
                    found = resolver.label(forPath: path, tool: .write, launch: launch)
                } else if name == "Read", let path = item.path {
                    found = resolver.label(forPath: path, tool: .read, launch: launch)
                } else if Self.folderTools.contains(name), let folder = item.folder {
                    found = resolver.label(forPath: folder, tool: .read, launch: launch, isDirectory: true)
                } else {
                    continue
                }
                guard let found else { continue }
                if tally[found] == nil { tallyOrder.append(found) }
                tally[found, default: 0] += 1
            }
            // The most touched project of the message so far (a tie keeps the first one seen).
            if let best = tallyOrder.max(by: { tally[$0, default: 0] < tally[$1, default: 0] }) {
                carry = best
                return (best, true)
            }
            guard let cwd = line.cwd else { return (carry, false) }
            switch resolver.directory(cwd, launch: launch) {
            case .project(let label):
                carry = label
                return (label, false)
            case .atLaunch(let general):
                return (carry ?? general, false)   // back at the launch folder: the last project stays the context
            case .outside:
                return (carry, false)
            }
        }

        private let withFraction: ISO8601DateFormatter = {
            let f = ISO8601DateFormatter()
            f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
            return f
        }()
        private let plain = ISO8601DateFormatter()
        private let decoder = JSONDecoder()
        private let usageMarker = Data("\"usage\"".utf8)
        private let hookMarkers = [Data("\"hook_success\"".utf8), Data("\"hook_cancelled\"".utf8)]

        /// True when the line was a hook run. A line that merely quotes the marker (an assistant message talking
        /// about hooks) does not decode as one and goes on through the usage path untouched.
        private func consumeHook(_ raw: Data, into result: inout Result) -> Bool {
            guard hookMarkers.contains(where: { raw.range(of: $0) != nil }),
                  let line = try? decoder.decode(HookLine.self, from: raw), line.type == "attachment",
                  let attachment = line.attachment, let kind = attachment.type,
                  kind == "hook_success" || kind == "hook_cancelled",
                  let stamp = line.timestamp, let date = withFraction.date(from: stamp) ?? plain.date(from: stamp)
            else { return false }
            if result.hooks.count < maxRecords {
                let code = attachment.exitCode.flatMap { $0.isFinite ? Int(max(-1e6, min(1e6, $0))) : nil } ?? 0
                // A hook that timed out ran for the time it was allowed: the logged wait can be minutes longer.
                let shown = kind == "hook_cancelled" ? (attachment.timeoutMs ?? attachment.durationMs) : attachment.durationMs
                let duration = shown.flatMap { $0.isFinite ? Int(max(0, min(1e9, $0))) : nil } ?? 0
                result.hooks.append(HookRun(
                    name: Interner.shared.intern(attachment.hookName ?? "hook"),
                    event: Interner.shared.intern(attachment.hookEvent ?? ""),
                    durationMs: duration, failed: kind == "hook_cancelled" || code != 0,
                    timestamp: date, uuid: line.uuid))
            }
            return true
        }

        func consume(_ raw: Data, into result: inout Result) {
            guard let first = raw.first(where: { $0 != 0x20 && $0 != 0x09 && $0 != 0x0D }) else { return }
            if consumeHook(raw, into: &result) { return }
            // Cheap path: lines without usage are never decoded, only checked for truncation.
            if raw.range(of: usageMarker) == nil {
                let last = raw.last(where: { $0 != 0x20 && $0 != 0x09 && $0 != 0x0D })
                if first != UInt8(ascii: "{") || last != UInt8(ascii: "}") { result.malformedLines += 1 }
                return
            }
            guard let line = try? decoder.decode(Line.self, from: raw) else {
                result.malformedLines += 1
                return
            }
            guard line.type == "assistant", let usage = line.message?.usage else { return }
            guard let stamp = line.timestamp,
                  let date = withFraction.date(from: stamp) ?? plain.date(from: stamp) else {
                result.malformedLines += 1
                return
            }
            let resolved = label(for: line)
            let record = UsageRecord(
                messageID: line.message?.id,
                model: Interner.shared.intern(line.message?.model ?? "unknown"),
                timestamp: date,
                inputTokens: usage.input_tokens ?? 0,
                outputTokens: usage.output_tokens ?? 0,
                cacheCreationTokens: usage.cache_creation_input_tokens ?? 0,
                cacheReadTokens: usage.cache_read_input_tokens ?? 0,
                project: Interner.shared.intern(resolved.label?.name ?? line.cwd.map(ClaudeText.folderName(fromCwd:)) ?? ""),
                projectParent: Interner.shared.intern(resolved.label?.parent ?? ""),
                attributionAgent: line.attributionAgent?.value.map(Interner.shared.intern),
                attributionSkill: line.attributionSkill?.value.map(Interner.shared.intern),
                attributionMcpServer: line.attributionMcpServer?.value.map(Interner.shared.intern),
                attributionPlugin: line.attributionPlugin?.value.map(Interner.shared.intern),
                cliBinaries: (line.message?.content?.items ?? []).compactMap {
                    $0.type == "tool_use" && $0.name == "Bash" ? $0.command.flatMap(ClaudeUsageParser.bashBinary) : nil
                }.map(Interner.shared.intern))
            guard deduplicating else { result.records.append(record); return }
            // Same rule as `UsageRecord.deduplicated`: the largest output per id wins, first position kept.
            if let id = record.messageID, let at = index[id] {
                // Each line of one message is a distinct content block: the Bash calls of all of them count.
                let binaries = result.records[at].cliBinaries + record.cliBinaries
                // The message keeps the project of the file it touched, whichever line holds the fuller usage:
                // the usage and the tool call are usually on different lines of the same message.
                var project = (name: result.records[at].project, parent: result.records[at].projectParent)
                if record.outputTokens > result.records[at].outputTokens {
                    result.records[at] = record
                    if !touchedIDs.contains(id) { project = (record.project, record.projectParent) }
                }
                if resolved.fromFile {
                    // The tally already holds the votes of the earlier lines: this is the message's best project.
                    project = (record.project, record.projectParent)
                    touchedIDs.insert(id)
                }
                result.records[at].project = project.name
                result.records[at].projectParent = project.parent
                result.records[at].cliBinaries = binaries
            } else if result.records.count >= maxRecords {
                result.malformedLines += 1
            } else {
                if let id = record.messageID {
                    index[id] = result.records.count
                    if resolved.fromFile { touchedIDs.insert(id) }
                }
                result.records.append(record)
            }
        }
    }
}
