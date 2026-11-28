import Darwin
import Foundation

/// What applying a colour profile must do to the running terminal.
enum TerminalRestartDecision: Equatable {
    /// No shell is running: the profile is simply read when the terminal starts.
    case colorsOnNextStart
    /// Only the shell is in the foreground: restart it at once.
    case restart
    /// Another program owns the terminal: ask before ending it, never kill it silently.
    case confirm(process: String)

    /// `foregroundGroup` is the terminal's foreground process group; the shell leads its own group, so a
    /// different group means a command is running in front of it (a background job does not count).
    /// A group that cannot be read (nil or 0) is unknown, not "only the shell": the user is asked.
    static func decide(hasSession: Bool, shellPid: pid_t, foregroundGroup: pid_t?, foregroundName: String?) -> Self {
        guard hasSession else { return .colorsOnNextStart }
        guard let group = foregroundGroup, group > 0 else {
            return .confirm(process: TerminalColorProfile.sanitizedName(foregroundName ?? "", fallback: "un programme"))
        }
        guard group != shellPid else { return .restart }
        let name = TerminalColorProfile.sanitizedName(foregroundName ?? "", fallback: "un programme")
        return .confirm(process: name)
    }
}

extension TerminalRestartDecision {
    /// One decision for several terminals (the island's and every window's): any program in front of a shell
    /// asks, and every program is named once, in order; otherwise any running shell restarts; otherwise the
    /// colours simply wait for the next start.
    static func combine(_ decisions: [TerminalRestartDecision]) -> TerminalRestartDecision {
        var programs: [String] = []
        var anyRestart = false
        for decision in decisions {
            switch decision {
            case .confirm(let process): if !programs.contains(process) { programs.append(process) }
            case .restart: anyRestart = true
            case .colorsOnNextStart: break
            }
        }
        if !programs.isEmpty { return .confirm(process: programs.joined(separator: ", ")) }
        return anyRestart ? .restart : .colorsOnNextStart
    }
}

/// What the terminal session offers the Settings model: a decision, then the restart itself.
@MainActor
protocol TerminalRestarting: AnyObject {
    func restartDecision() -> TerminalRestartDecision
    func restartWithActiveProfile()
}

/// Every terminal as one: the island tab's shell and each terminal window. A colour profile applies to all of
/// them, with one question when programs are running. The list is read on each call, so a window opened after
/// the settings page was built is included.
@MainActor
final class AllTerminalsRestarter: TerminalRestarting {
    private let terminals: () -> [TerminalRestarting]

    init(terminals: @escaping () -> [TerminalRestarting]) { self.terminals = terminals }

    func restartDecision() -> TerminalRestartDecision {
        TerminalRestartDecision.combine(terminals().map { $0.restartDecision() })
    }

    func restartWithActiveProfile() {
        for terminal in terminals() { terminal.restartWithActiveProfile() }
    }
}

/// Reads about a child process; nothing is kept.
enum TerminalProcessInfo {
    /// The shell's current directory, only when it is an existing directory; otherwise the home folder.
    static func usableDirectory(of pid: pid_t) -> String {
        guard let path = currentDirectory(of: pid) else { return NSHomeDirectory() }
        return usableDirectory(path)
    }

    static func usableDirectory(_ path: String) -> String {
        var isDirectory: ObjCBool = false
        guard path.hasPrefix("/"), FileManager.default.fileExists(atPath: path, isDirectory: &isDirectory), isDirectory.boolValue
        else { return NSHomeDirectory() }
        return path
    }

    static func currentDirectory(of pid: pid_t) -> String? {
        guard pid > 0 else { return nil }
        var info = proc_vnodepathinfo()
        let size = Int32(MemoryLayout<proc_vnodepathinfo>.size)
        guard proc_pidinfo(pid, PROC_PIDVNODEPATHINFO, 0, &info, size) == size else { return nil }
        let path = withUnsafePointer(to: &info.pvi_cdir.vip_path) {
            $0.withMemoryRebound(to: CChar.self, capacity: Int(MAXPATHLEN)) { String(cString: $0) }
        }
        return path.isEmpty ? nil : path
    }

    /// The foreground process group of the pseudo-terminal whose primary side is `masterFd`.
    static func foregroundGroup(masterFd: Int32) -> pid_t? {
        guard masterFd >= 0 else { return nil }
        let group = tcgetpgrp(masterFd)
        return group > 0 ? group : nil
    }

    static func processName(_ pid: pid_t) -> String? {
        var buffer = [CChar](repeating: 0, count: 256)
        guard proc_name(pid, &buffer, UInt32(buffer.count)) > 0 else { return nil }
        return String(cString: buffer)
    }
}
