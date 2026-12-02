// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Roldy Management
// MIS_0127: the Agents page's account reading, through the ported Claude Code check.

import AgentsFeature
import Foundation

/// Asks the local Claude Code for the account's limits and extra credit (`get_usage`, the data of `/usage`), the
/// same way the ported agents service does: no user message, no model request, no tool, no MCP server, no hook
/// but those an organization manages, and no session saved. Claude Code signs in by itself; this app never reads
/// its credentials. One process of about 2 s per read; the Agents page decides how often (at most once a minute
/// on the page, every 5 min otherwise; during a block every 30 min, every 5 min with the page open).
public struct AgentsAccountBridge: ClaudeAccountReader {
    public init() {}

    public func read() async -> ClaudeAccountReading? {
        await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .utility).async {
                continuation.resume(returning: Self.readNow())
            }
        }
    }

    /// Blocking: runs on a background queue only. Bounded by `AgentClaudeServer.timeout`.
    private static func readNow() -> ClaudeAccountReading? {
        let home = FileManager.default.homeDirectoryForCurrentUser
        guard let executable = AgentClaudeServer.executable(home: home, searchPath: ProcessInfo.processInfo.environment["PATH"])
        else { return nil }
        var environment = AgentCodexServer.environment(for: executable, searchPath: nil)
        environment["PATH"] = AgentClaudeServer.searchPath(after: environment["PATH"] ?? "", home: home)
        let asked = Date()
        guard case .success(let answer) = AgentClaudeServer.Request().fetch(executable, home: home, environment: environment)
        else { return nil }
        // Claude Code has exited: the copy it saved for this answer, if it reached the account, is on disk.
        let saved = AgentClaudeServer.profile(home: home).usageFetched
        return ClaudeAccountReading.parse(answer, askedAt: asked, savedAt: saved, now: Date(), reuse: AgentClaudeServer.reuse)
    }
}
