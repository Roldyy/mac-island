// SPDX-License-Identifier: GPL-3.0-or-later
// Mac Island original code (MIS). Not derived from Vorssaint.

import AppKit

/// Puts the passphrase on the pasteboard the way password managers do: flagged concealed and transient, so clipboard
/// histories (ours included, see `PasteboardFilter`) skip it, and erased after `lifetime` if nothing else was copied since.
enum SecureZipClipboard {
    static let concealedType = NSPasteboard.PasteboardType("org.nspasteboard.ConcealedType")
    static let transientType = NSPasteboard.PasteboardType("org.nspasteboard.TransientType")
    static let defaultLifetime: TimeInterval = 60

    @MainActor
    static func copy(_ passphrase: String, to pasteboard: NSPasteboard = .general, lifetime: TimeInterval = defaultLifetime) {
        pasteboard.clearContents()
        pasteboard.declareTypes([.string, concealedType, transientType], owner: nil)
        pasteboard.setString(passphrase, forType: .string)
        pasteboard.setString("", forType: concealedType)
        pasteboard.setString("", forType: transientType)
        let change = pasteboard.changeCount
        DispatchQueue.main.asyncAfter(deadline: .now() + lifetime) {
            // Someone copied something else since: that content is theirs, not ours to wipe.
            if pasteboard.changeCount == change { pasteboard.clearContents() }
        }
    }
}
