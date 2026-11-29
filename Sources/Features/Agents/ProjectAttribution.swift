import ClaudeLiveKit
import Foundation

/// A project as the usage card names it: the folder of its git repo and the folder above it ("autres › mac-island").
/// Names only, never a path: the usage cache keeps nothing else.
struct ProjectLabel: Hashable, Sendable {
    var name: String
    var parent: String
}

/// What the resolver needs from the disk, injectable so tests never read it.
protocol RepoProbe: Sendable {
    /// The folder holds a `.git` (a folder, or the file a submodule or worktree has).
    func isRepoRoot(_ directory: String) -> Bool
    /// The folder can be listed. False when macOS refused access (the Desktop folder, say): then every `.git` would
    /// look absent, so nothing may be concluded from the disk.
    func canRead(_ directory: String) -> Bool
    /// The path exists and is a file (a Grep can name a single file in its `path`). A missing path is not a file.
    func isFile(_ path: String) -> Bool
    /// The path exists, listable or not. Tells a folder that was deleted or renamed (it exists no more) from one
    /// macOS refuses to list (it exists, and nothing may be concluded from its contents).
    func exists(_ path: String) -> Bool
}

struct DiskRepoProbe: RepoProbe {
    func isRepoRoot(_ directory: String) -> Bool {
        FileManager.default.fileExists(atPath: directory + "/.git")
    }

    func canRead(_ directory: String) -> Bool {
        (try? FileManager.default.contentsOfDirectory(atPath: directory)) != nil
    }

    func exists(_ path: String) -> Bool { FileManager.default.fileExists(atPath: path) }

    func isFile(_ path: String) -> Bool {
        var isDirectory: ObjCBool = false
        return FileManager.default.fileExists(atPath: path, isDirectory: &isDirectory) && !isDirectory.boolValue
    }
}

/// Finds which project a touched file or a working directory belongs to, below the folder a session was launched
/// from. Claude Code keeps a session's transcripts in `~/.claude/projects/<launch folder with every non
/// alphanumeric character turned into a dash>/`: that name is the only thing known about the launch folder, so a
/// path is matched by encoding it the same way (no path is stored, and a dash in a folder name is no ambiguity).
///
/// The rule, in order: a launch folder that is itself a repo owns everything below it; otherwise the TOPMOST repo
/// between the launch folder and the file (a submodule must not steal its parent repo); otherwise the first folder
/// below the launch folder. A path outside the launch folder, or directly in it, is no signal at all.
final class ProjectResolver: @unchecked Sendable {
    static let shared = ProjectResolver(probe: DiskRepoProbe())

    enum Tool { case read, write }

    enum DirectoryResult: Equatable {
        /// The directory is not under the launch folder.
        case outside
        /// The launch folder itself: its repo, or the general bucket when it is a plain folder.
        case atLaunch(ProjectLabel)
        /// A project below the launch folder.
        case project(ProjectLabel)
    }

    /// How long "this folder is not a repo" is trusted. A project can be scaffolded and `git init`-ed while the app
    /// stays open: after this, the folder is asked again. "It is a repo" is kept for good.
    static let negativeLifetime: TimeInterval = 300

    private let probe: RepoProbe
    private let home: String
    private let now: () -> TimeInterval
    private let lock = NSLock()
    private var repos: [String: (isRepo: Bool, at: TimeInterval)] = [:]
    private var readable: Set<String> = []
    private var files: [String: Bool] = [:]
    private static let maxCached = 16_384

    init(probe: RepoProbe, home: String = NSHomeDirectory(),
         now: @escaping () -> TimeInterval = { ProcessInfo.processInfo.systemUptime }) {
        self.probe = probe
        self.home = home
        self.now = now
    }

    /// Claude Code's folder naming: every character that is not an ASCII letter or digit becomes a dash.
    static func encode(_ path: String) -> String {
        String(path.unicodeScalars.map { scalar in
            let letter = (scalar.value >= 0x30 && scalar.value <= 0x39) || (scalar.value >= 0x41 && scalar.value <= 0x5A)
                || (scalar.value >= 0x61 && scalar.value <= 0x7A)
            return letter ? Character(scalar) : "-"
        })
    }

    // MARK: Files

    /// The project of a file a tool call touched, nil when the file says nothing about it. `isDirectory` for a
    /// call that names a folder (Grep, Glob, LS): the last component is then a folder too.
    func label(forPath path: String, tool: Tool, launch: String, isDirectory: Bool = false) -> ProjectLabel? {
        guard let split = split(path, launch: launch) else { return nil }
        // A Grep names a folder... or a single file: only a folder keeps its last component as a folder.
        let namesAFolder = isDirectory && !isFile(path)
        let directories = namesAFolder ? split.below : Array(split.below.dropLast())   // else the last one is the file name
        if tool == .read, directories.first?.hasPrefix(".") == true { return nil }   // reading the kit bills nobody
        return core(launchPath: split.launchPath, directories: directories)
    }

    // MARK: Working directories

    /// Where a session's cwd stands relative to its launch folder.
    func directory(_ cwd: String, launch: String) -> DirectoryResult {
        guard let split = split(cwd, launch: launch), canRead(split.launchPath) else { return .outside }
        if let label = core(launchPath: split.launchPath, directories: split.below) {
            return split.below.isEmpty ? .atLaunch(label) : .project(label)
        }
        return .atLaunch(ProjectLabel(name: "\(display(split.launchPath)) (général)", parent: ""))
    }

    // MARK: Rule

    /// `directories` = the folders between the launch folder and the place in question, outermost first.
    private func core(launchPath: String, directories: [String]) -> ProjectLabel? {
        guard canRead(launchPath) else { return nil }
        // A session launched in a git worktree (`<repo>/.claude/worktrees/<agent>`) works on that repo.
        if let main = Self.mainRepo(ofWorktree: launchPath) {
            return ProjectLabel(name: display(main), parent: display(Self.parent(main)))
        }
        let launchName = display(launchPath)
        if isRepo(launchPath) {
            return ProjectLabel(name: launchName, parent: display(Self.parent(launchPath)))
        }
        guard let first = directories.first else { return nil }
        // No repo found: the first folder below the launch folder, unless macOS will not even list it (the launch
        // folder is "~" and Desktop is refused): then every repo would collapse into it, and no signal is honest.
        var current = launchPath
        for (index, directory) in directories.enumerated() {
            current += "/" + directory
            if isRepo(current) {
                return ProjectLabel(name: Self.clean(directory),
                                    parent: index == 0 ? launchName : Self.clean(directories[index - 1]))
            }
        }
        // A folder that is gone (renamed, deleted since the session) keeps its name; one that exists but cannot be
        // listed says nothing.
        let firstPath = launchPath + "/" + first
        if !canRead(firstPath), probe.exists(firstPath) { return nil }
        return ProjectLabel(name: Self.clean(first), parent: launchName)
    }

    // MARK: Paths

    /// The launch folder's real path (the shortest prefix of `path` that encodes to `launch`) and what lies below it.
    private func split(_ path: String, launch: String) -> (launchPath: String, below: [String])? {
        guard path.hasPrefix("/") else { return nil }
        let components = path.split(separator: "/", omittingEmptySubsequences: true).map(String.init)
        var prefix = ""
        for (index, component) in components.enumerated() {
            prefix += "/" + component
            let encoded = Self.encode(prefix)
            if encoded.count > launch.count { return nil }   // already longer: this path is not under the launch folder
            // macOS volumes ignore case: the transcript folder can say "Code" for a path now reported as "code".
            if encoded.caseInsensitiveCompare(launch) == .orderedSame { return (prefix, Array(components[(index + 1)...])) }
        }
        return nil
    }

    /// `/a/repo/.claude/worktrees/agent-x` -> `/a/repo`; nil for any other path.
    private static func mainRepo(ofWorktree path: String) -> String? {
        guard let range = path.range(of: "/.claude/worktrees/") ?? (path.hasSuffix("/.claude/worktrees") ? path.range(of: "/.claude/worktrees") : nil)
        else { return nil }
        let main = String(path[..<range.lowerBound])
        return main.isEmpty ? nil : main
    }

    private static func last(_ path: String) -> String {
        path.split(separator: "/", omittingEmptySubsequences: true).last.map(String.init) ?? ""
    }

    private static func parent(_ path: String) -> String {
        var parts = path.split(separator: "/", omittingEmptySubsequences: true)
        if !parts.isEmpty { parts.removeLast() }
        return "/" + parts.joined(separator: "/")
    }

    /// A folder's name as the card shows it: "~" for the home folder (never the user name), else its last component.
    private func display(_ path: String) -> String {
        path == home || path == home + "/" ? "~" : Self.clean(Self.last(path))
    }

    /// Same sanitising as the folder name of a cwd: control characters dropped, bounded.
    private static func clean(_ name: String) -> String { ClaudeText.folderName(fromCwd: name) }

    // MARK: Disk, once per folder

    private func isRepo(_ directory: String) -> Bool {
        let moment = now()
        if let known = lock.withLock({ repos[directory] }), known.isRepo || moment - known.at < Self.negativeLifetime {
            return known.isRepo
        }
        let answer = probe.isRepoRoot(directory)
        lock.withLock { if repos.count < Self.maxCached || repos[directory] != nil { repos[directory] = (answer, moment) } }
        return answer
    }

    /// Only "yes" is remembered: a folder macOS refused can be allowed a moment later, and must then be asked again.
    private func canRead(_ directory: String) -> Bool {
        if lock.withLock({ readable.contains(directory) }) { return true }
        let answer = probe.canRead(directory)
        if answer { lock.withLock { if readable.count < Self.maxCached { readable.insert(directory) } } }
        return answer
    }

    private func isFile(_ path: String) -> Bool {
        if let known = lock.withLock({ files[path] }) { return known }
        let answer = probe.isFile(path)
        lock.withLock { if files.count < Self.maxCached { files[path] = answer } }
        return answer
    }
}
