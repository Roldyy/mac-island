import Foundation
import IslandKit
import IslandTestSupport
import SwiftUI
import Testing
@testable import ShellKit

/// The island's search: ranking on a small fixed list, then the real catalog.
@Suite struct IslandSearchRankingTests {
    private static let keepAwakeKeys = SearchShortcut(id: "k", title: "Garder éveillé", keys: "⌃⌥⌘K", isActive: true, pageID: "keepawake")

    private static func entry(_ id: String, _ title: String, _ keywords: [String] = [], kind: IslandSearchEntry.Kind = .command,
                              shortcut: SearchShortcut? = nil) -> IslandSearchEntry {
        IslandSearchEntry(id: id, title: title, subtitle: "", symbol: "circle", keywords: keywords, kind: kind,
                          target: .command(id), shortcut: shortcut)
    }

    private let index = IslandSearchIndex(entries: [
        entry("capture", "Capture d’écran", ["zone"]),
        entry("capturePage", "Capture d’écran", ["zone"], kind: .page),
        entry("record", "Enregistrer l’écran"),
        entry("awake", "Garder éveillé", ["caféine"], shortcut: keepAwakeKeys),
        entry("awakeSetting", "Garder l’écran allumé", kind: .setting),
        entry("clipboard", "Presse-papiers", ["historique"]),
        entry("toggle", "Désactiver Capture d’écran", ["activer", "désactiver"], kind: .toggle),
        entry("windows", "Disposition des fenêtres", kind: .page),
    ])

    private func ids(_ query: String) -> [String] { index.search(query).map(\.id) }

    @Test func accentsCaseAndPluralsDoNotMatter() {
        #expect(ids("GARDER EVEILLE").first == "awake")
        #expect(ids("fenetre").first == "windows")
    }

    @Test func aPrefixIsEnough() { #expect(ids("cap").first == "capture") }

    @Test func aTypoStillFindsIt() {
        #expect(ids("captrue").first == "capture")
        #expect(ids("press papier").first == "clipboard")
    }

    @Test func englishAndEverydayWordsFindTheFrenchTitle() {
        #expect(ids("screenshot").first == "capture")
        #expect(ids("clipboard").first == "clipboard")
        #expect(ids("sleep").first == "awake")
    }

    @Test func aSentenceWorks() {
        #expect(ids("comment empêcher la mise en veille").first == "awake")
    }

    @Test func askingForAShortcutFindsTheThingItRuns() {
        #expect(ids("raccourci garder éveillé").first == "awake")
        #expect(index.search("raccourci veille").first?.shortcut?.keys == "⌃⌥⌘K")
    }

    @Test func theCommandComesBeforeItsPageAndItsSwitch() {
        #expect(ids("capture d'écran") .prefix(2) == ["capture", "capturePage"])
        #expect(ids("désactiver capture").first == "toggle")
    }

    @Test func nonsenseFindsNothing() {
        #expect(ids("xyzqwv").isEmpty)
        #expect(ids("   ").isEmpty)
    }

    @Test func theLimitHolds() { #expect(index.search("capture", limit: 1).count == 1) }
}
