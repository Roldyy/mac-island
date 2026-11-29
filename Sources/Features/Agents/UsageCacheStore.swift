import Foundation

/// Where the parse cache lives on disk: `Application Support/be.roldy.macisland/usage-cache-v<schema>.bin`,
/// owner-only (0600). The file holds token counts, model ids, folder names and message ids, never message text.
/// A record's project is two short names (its repo's folder and the folder above it), never a path; the key of
/// each cached transcript is its own path, as it has been since the first schema.
struct UsageCacheStore: Sendable {
    var url: URL

    init(url: URL) { self.url = url }

    static var `default`: UsageCacheStore {
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        return UsageCacheStore(url: support.appendingPathComponent("be.roldy.macisland", isDirectory: true)
            .appendingPathComponent("usage-cache-v\(UsageCacheCodec.version).bin"))
    }

    /// nil for a missing file and for one that is corrupt, truncated or from another schema (it is
    /// ignored and replaced by the next `write`).
    func read() -> [String: UsageFileCache.Entry]? {
        guard let data = try? Data(contentsOf: url, options: .mappedIfSafe) else { return nil }
        return try? UsageCacheCodec.decode(data)
    }

    /// Atomic: a temp file in the same folder (created 0600) is renamed over the old one, so a crash
    /// mid-write never leaves a half cache. Failures are swallowed by design: a cache that cannot be
    /// saved only costs one slow launch.
    @discardableResult
    func write(_ entries: [String: UsageFileCache.Entry], keepingSince: Date?) -> Bool {
        let data = UsageCacheCodec.encode(entries, keepingSince: keepingSince)
        let folder = url.deletingLastPathComponent()
        let manager = FileManager.default
        do {
            try manager.createDirectory(at: folder, withIntermediateDirectories: true,
                                        attributes: [.posixPermissions: 0o700])
            let temp = folder.appendingPathComponent(".usage-cache-\(UUID().uuidString).tmp")
            guard manager.createFile(atPath: temp.path, contents: data, attributes: [.posixPermissions: 0o600]) else {
                return false
            }
            if manager.fileExists(atPath: url.path) {
                _ = try manager.replaceItemAt(url, withItemAt: temp)
            } else {
                try manager.moveItem(at: temp, to: url)
            }
            removeSuperseded(in: folder)
            return true
        } catch {
            return false
        }
    }

    /// A cache of an older schema is rejected whole and never read again: once the new one is on disk, the old
    /// files (`usage-cache-v3.bin`, ...) only take room. Files of a newer schema or of another name are left alone.
    private func removeSuperseded(in folder: URL) {
        let prefix = "usage-cache-v", suffix = ".bin"
        let names = (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []
        for name in names where name.hasPrefix(prefix) && name.hasSuffix(suffix) {
            guard let version = UInt32(name.dropFirst(prefix.count).dropLast(suffix.count)),
                  version < UsageCacheCodec.version else { continue }
            try? FileManager.default.removeItem(at: folder.appendingPathComponent(name))
        }
    }

    func remove() { try? FileManager.default.removeItem(at: url) }
}
