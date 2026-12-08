// SPDX-License-Identifier: GPL-3.0-or-later
// Mac Island original code (MIS). Not derived from Vorssaint.

import AppKit

/// Sums the size of files and folders. Free of any actor so it can run off the main thread.
enum SecureZipSize {
    static func totalBytes(of urls: [URL]) -> Int64 {
        var total: Int64 = 0
        let keys: Set<URLResourceKey> = [.isDirectoryKey, .fileSizeKey]
        for url in urls {
            guard let values = try? url.resourceValues(forKeys: keys) else { continue }
            if values.isDirectory == true {
                let walker = FileManager.default.enumerator(at: url, includingPropertiesForKeys: Array(keys))
                while let child = walker?.nextObject() as? URL {
                    total += Int64((try? child.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? 0)
                }
            } else {
                total += Int64(values.fileSize ?? 0)
            }
        }
        return total
    }
}

/// The shelf's "ZIP protégé" action, from the tile menu, the floating panel and the island strip alike:
/// confirm, build the AES-256 archive in Téléchargements, copy the generated passphrase, show it once.
/// Nothing about the passphrase is stored: it lives in this call, in the pasteboard for a minute, and on screen.
@MainActor
final class SecureZipPresenter {
    static let shared = SecureZipPresenter()
    private var busy = false
    private init() {}

    /// `urls` nil: the panel buttons' rule, the selection or else the whole shelf (as Share). A tile's context menu passes
    /// its own targets (`fileURLsForActions(startingAt:)`): that tile, or the selection it belongs to, never the whole shelf.
    func start(urls explicit: [URL]? = nil) {
        guard !busy else { return }
        let urls: [URL]
        if let explicit {
            urls = explicit
        } else {
            let hadFiles = ShelfService.shared.hasFilesForActions
            urls = ShelfService.shared.fileURLsForActions()
            // Files that all vanished: the shelf already said so and retired them, a second dialog would contradict it.
            if urls.isEmpty, hadFiles { return }
        }
        guard !urls.isEmpty else {
            notify(SecureZipStrings.nothingTitle, SecureZipStrings.nothingMessage)
            return
        }
        busy = true
        Task { [weak self] in
            defer { self?.busy = false }
            await self?.run(urls)
        }
    }

    private func run(_ urls: [URL]) async {
        let bytes = await Task.detached(priority: .userInitiated) { SecureZipSize.totalBytes(of: urls) }.value
        let size = ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
        guard NSAlert.confirmAboveIsland(SecureZipStrings.confirmTitle,
                                         message: SecureZipStrings.confirmMessage(count: urls.count, size: size),
                                         action: SecureZipStrings.confirmAction,
                                         destructive: false,
                                         cancel: SecureZipStrings.cancel) else { return }

        let passphrase = PassphraseGenerator().generate()
        let destination = FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask).first
            ?? FileManager.default.homeDirectoryForCurrentUser
        do {
            let result = try await Task.detached(priority: .userInitiated) {
                try SecureZipService.makeArchive(inputs: urls, destination: destination,
                                                 passphrase: passphrase, baseName: "Archive protégée")
            }.value
            SecureZipClipboard.copy(passphrase)
            _ = ShelfService.shared.addFiles([result.url])
            showResult(result, passphrase: passphrase)
        } catch {
            notify(SecureZipStrings.failedTitle, SecureZipStrings.failedMessage(error), critical: true)
        }
    }

    private func showResult(_ result: SecureZipResult, passphrase: String) {
        let zip = result.url
        let alert = NSAlert()
        alert.messageText = SecureZipStrings.doneTitle
        alert.informativeText = SecureZipStrings.doneMessage(name: zip.lastPathComponent, skipped: result.skippedItems)
        let field = NSTextField(wrappingLabelWithString: passphrase)
        // Not selectable on purpose: a manual Cmd-C would put the passphrase on the pasteboard without the concealed and
        // transient flags and without the wipe. "Copier à nouveau" is the only way, and it goes through SecureZipClipboard.
        field.isSelectable = false
        field.alignment = .center
        field.font = .monospacedSystemFont(ofSize: 13, weight: .medium)
        field.frame = NSRect(x: 0, y: 0, width: 420, height: 40)
        alert.accessoryView = field
        alert.addButton(withTitle: SecureZipStrings.close)
        alert.addButton(withTitle: SecureZipStrings.copyAgain)
        alert.addButton(withTitle: SecureZipStrings.reveal)
        defer { field.stringValue = "" }
        while true {
            switch alert.runAboveIsland() {
            case .alertSecondButtonReturn:
                SecureZipClipboard.copy(passphrase)  // the alert returns on every button: show it again
            case .alertThirdButtonReturn:
                NSWorkspace.shared.activateFileViewerSelecting([zip])
                return
            default:
                return
            }
        }
    }

    private func notify(_ title: String, _ message: String, critical: Bool = false) {
        let alert = NSAlert()
        alert.alertStyle = critical ? .critical : .informational
        alert.messageText = title
        alert.informativeText = message
        alert.addButton(withTitle: SecureZipStrings.close)
        _ = alert.runAboveIsland()
    }
}
