import Foundation

/// Which Claude account is signed in, from the `oauthAccount` that Claude Code keeps in `~/.claude.json`. It is shown on
/// the limits card and nowhere else: never logged, never stored, never sent.
struct ClaudeIdentity: Equatable, Sendable {
    var name: String?
    var email: String?
    var organization: String?

    /// "Ada Lovelace · ada@example.com": the address tells two accounts of one person apart.
    var label: String { [name, email].compactMap { $0 }.joined(separator: " · ") }

    /// nil when nobody is signed in with an account (API key), or when it has neither name nor address.
    static func parse(_ data: Data) -> ClaudeIdentity? {
        guard let root = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let account = root["oauthAccount"] as? [String: Any] else { return nil }
        func text(_ key: String) -> String? {
            let value = (account[key] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
            return value?.isEmpty == false ? value : nil
        }
        let identity = ClaudeIdentity(name: text("fullName") ?? text("displayName"), email: text("emailAddress"),
                                      organization: text("organizationName"))
        return identity.label.isEmpty ? nil : identity
    }

    static func load(url: URL = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".claude.json")) -> ClaudeIdentity? {
        let size = (try? url.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? 0
        guard size > 0, size <= PlanTierSource.maxBytes, let data = try? Data(contentsOf: url) else { return nil }
        return parse(data)
    }
}
