// SPDX-License-Identifier: GPL-3.0-or-later
// Mac Island original code (MIS). Not derived from Vorssaint.

import Foundation
import ZipArchive

enum SecureZipError: Error, Equatable {
    case nothingToArchive
    case inputMissing(URL)
    case writeFailed
}

struct SecureZipResult: Equatable {
    let url: URL
    /// Symbolic links and special files found INSIDE a chosen folder, left out on purpose (see `makeArchive`).
    let skippedItems: Int
}

/// Builds a WinZip AES-256 ZIP from files and folders. The passphrase never goes through argv or the disk.
enum SecureZipService {
    /// Archives `inputs` (files or folders, each kept under its own name) into a new, uniquely named .zip inside `destination`.
    ///
    /// * Files are streamed straight from their place into the archive: no plaintext copy is ever made, so a crash leaves
    ///   at worst a partial, encrypted ZIP in a private temp folder.
    /// * A symbolic link that the user put on the shelf is followed (their explicit choice, named after the link). A symbolic
    ///   link INSIDE a chosen folder is never followed and never archived: it could point at a secret outside the selection
    ///   (`cfg -> ~/.aws/credentials`). Such items are counted in `skippedItems` so the user is told.
    /// * The ZIP is completed in the private temp folder and moved into `destination` only on success: a failure leaves
    ///   nothing behind.
    ///
    /// Known limit (upstream): SSZipArchive ignores a read error that strikes in the middle of a file, so a file on a flaky
    /// or cloud-backed volume can end up shorter in the archive without an error. A file that cannot be opened at all fails.
    static func makeArchive(inputs: [URL], destination: URL, passphrase: String, baseName: String = "Archive",
                            workDirectory: URL = FileManager.default.temporaryDirectory) throws -> SecureZipResult {
        guard !inputs.isEmpty else { throw SecureZipError.nothingToArchive }
        let fm = FileManager.default
        for url in inputs where !fm.fileExists(atPath: url.path) { throw SecureZipError.inputMissing(url) }  // dangling link too

        let workRoot = workDirectory.appendingPathComponent("macisland-securezip-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: workRoot, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        defer { try? fm.removeItem(at: workRoot) }

        let partial = workRoot.appendingPathComponent("out.zip")
        let archive = SSZipArchive(path: partial.path)
        guard archive.open() else { throw SecureZipError.writeFailed }
        var closed = false
        defer { if !closed { _ = archive.close() } }

        var used = Set<String>()
        var skipped = 0
        for input in inputs {
            let entryName = uniqueName(input.lastPathComponent, used: &used)
            let source = input.resolvingSymlinksInPath()
            if isDirectory(source) {
                skipped += try addFolder(source, as: entryName, to: archive, passphrase: passphrase)
            } else {
                try addFile(source, as: entryName, to: archive, passphrase: passphrase)
            }
        }
        // SSZipArchive drops its handle even when the close fails, and a second close() asserts: mark it closed first.
        let closedCleanly = archive.close()
        closed = true
        guard closedCleanly, fm.fileExists(atPath: partial.path) else { throw SecureZipError.writeFailed }

        let final = MediaSupport.uniqueOutputURL(in: destination, baseName: baseName, fileExtension: "zip")
        try fm.moveItem(at: partial, to: final)
        return SecureZipResult(url: final, skippedItems: skipped)
    }

    private static func isDirectory(_ url: URL) -> Bool {
        (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true
    }

    private static func isEmptyDirectory(_ url: URL) -> Bool {
        ((try? FileManager.default.contentsOfDirectory(atPath: url.path)) ?? ["?"]).isEmpty
    }

    private static func addFile(_ source: URL, as name: String, to archive: SSZipArchive, passphrase: String) throws {
        guard archive.writeFile(atPath: source.path, withFileName: name, compressionLevel: -1, password: passphrase, aes: true) else {
            throw SecureZipError.writeFailed
        }
    }

    /// Returns how many entries were left out (symbolic links, sockets, pipes, devices).
    private static func addFolder(_ folder: URL, as name: String, to archive: SSZipArchive, passphrase: String) throws -> Int {
        if isEmptyDirectory(folder) {
            guard archive.writeFolder(atPath: folder.path, withFolderName: name, withPassword: nil) else {
                throw SecureZipError.writeFailed
            }
        }
        var unreadable = false
        let keys: [URLResourceKey] = [.isDirectoryKey, .isSymbolicLinkKey, .isRegularFileKey]
        guard let walker = FileManager.default.enumerator(at: folder, includingPropertiesForKeys: keys, options: [],
                                                          errorHandler: { _, _ in unreadable = true; return false }) else {
            throw SecureZipError.writeFailed
        }
        var skipped = 0
        // The entry path is rebuilt from names and depth, never by cutting a path prefix: the enumerator reports
        // /private/var/... where the caller may hold /var/..., and a prefix length would then be wrong.
        var trail: [String] = []
        while let child = walker.nextObject() as? URL {
            let values = try? child.resourceValues(forKeys: Set(keys))
            trail = Array(trail.prefix(walker.level - 1))
            trail.append(child.lastPathComponent)
            let entry = name + "/" + trail.joined(separator: "/")
            if values?.isSymbolicLink == true {
                walker.skipDescendants()  // never followed, never archived
                skipped += 1
            } else if values?.isDirectory == true {
                // Only an empty folder needs an entry of its own: a non-empty one exists through its files' paths. A folder
                // entry holds no data, so it carries no password (SSZipArchive would flag it ZipCrypto-encrypted otherwise).
                if isEmptyDirectory(child) {
                    guard archive.writeFolder(atPath: child.path, withFolderName: entry, withPassword: nil) else {
                        throw SecureZipError.writeFailed
                    }
                }
            } else if values?.isRegularFile == true {
                try addFile(child, as: entry, to: archive, passphrase: passphrase)
            } else {
                skipped += 1  // socket, pipe, device
            }
        }
        // A subfolder that cannot be read is not "empty": archiving without it would be a silent loss.
        if unreadable { throw SecureZipError.writeFailed }
        return skipped
    }

    /// "a.txt", then "a 2.txt", "a 3.txt"... when two inputs share a name (files from different folders, case-insensitive).
    private static func uniqueName(_ name: String, used: inout Set<String>) -> String {
        var candidate = name
        var n = 2
        let ext = (name as NSString).pathExtension
        let stem = (name as NSString).deletingPathExtension
        while used.contains(candidate.lowercased()) {
            candidate = ext.isEmpty ? "\(stem) \(n)" : "\(stem) \(n).\(ext)"
            n += 1
        }
        used.insert(candidate.lowercased())
        return candidate
    }
}
