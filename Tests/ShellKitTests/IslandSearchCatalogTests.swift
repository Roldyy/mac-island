import AppKit
import Foundation
import IslandKit
import IslandTestSupport
import SwiftUI
import Testing
@testable import ShellKit

/// The search over the real catalog: what it lists, what a result carries, and the page on screen.
@MainActor
@Suite struct IslandSearchCatalogTests {
    private static let shortcuts = [
        SearchShortcut(id: "clip", title: "Presse-papiers", keys: "⌃⌥⌘V", isActive: true, pageID: "clipboard", commandIDs: ["tab.clipboard"]),
        SearchShortcut(id: "shot", title: "Capture d’écran", keys: "⌃⌥⌘4", isActive: false, pageID: "shortcuts", commandIDs: ["quick.capture"]),
        SearchShortcut(id: "last", title: "Modifier la dernière capture", keys: "⌃⌥⌘E", isActive: true, pageID: "shortcuts"),
    ]

    private func withContext(_ body: (ShellContext) async -> Void) async {
        let bench = TestDefaults.make()
        let marker = CrashMarker(url: FileManager.default.temporaryDirectory.appendingPathComponent("mis-search-marker-\(UUID().uuidString)"))
        defer { bench.cleanup(); marker.clear() }
        let registry = FeatureRegistry(descriptors: ShellDescriptors.all, defaults: bench.defaults, crashMarker: marker)
        registry.switches = Dictionary(uniqueKeysWithValues: ShellDescriptors.all.map { ($0.id, $0.id != "shelf") })
        let tabs = ShellDescriptors.all.compactMap { d in
            d.tabID.map { IslandTab(id: $0, title: d.title, systemImage: d.systemImage) { AnyView(Color.clear) } }
        }
        let table = QuickActionTable()
        for id in QuickAccessCatalog.defaultIDs { table.register(id) {} }
        let off = LevelBackend.unsupported("x")
        await body(ShellContext(
            tabs: tabs, registry: registry, navigation: ShellNavigation(),
            quickAccess: QuickAccessModel(defaults: bench.defaults, table: table),
            home: HomeModel(defaults: bench.defaults, volume: off, brightness: off, keyboardLight: off),
            searchShortcuts: { Self.shortcuts }))
    }

    @Test func everyEntryHasItsOwnIDAndATargetThatExists() async {
        await withContext { context in
            let entries = context.searchEntries()
            #expect(Set(entries.map(\.id)).count == entries.count)
            let commands = Set(context.dockCatalog().map(\.id))
            for entry in entries {
                switch entry.target {
                case .command(let id): #expect(commands.contains(id), "\(entry.id)")
                case .settings(let pageID): #expect(SettingsPageCatalog.page(pageID) != nil, "\(entry.id)")
                }
            }
        }
    }

    @Test func aFeatureComesWithItsLiveShortcut() async {
        await withContext { context in
            let index = IslandSearchIndex(entries: context.searchEntries())
            let clipboard = index.search("presse papiers").first
            #expect(clipboard?.id == "tab.clipboard")
            #expect(clipboard?.shortcut?.keys == "⌃⌥⌘V")
            let capture = index.search("screenshot").first
            #expect(capture?.id == "quick.capture")
            #expect(capture?.shortcut?.isActive == false)
            #expect(index.search("raccourci modifier dernière capture").first?.id == "shortcut.last")
        }
    }

    @Test func anOptionInsideASettingsPageIsFound() async {
        await withContext { context in
            let index = IslandSearchIndex(entries: context.searchEntries())
            let hit = index.search("vider presse-papiers mise en veille").first
            #expect(hit?.kind == .setting)
            #expect(hit?.target == .settings(pageID: "clipboard"))
            #expect(index.search("langue").contains { $0.target == .settings(pageID: "general") })
        }
    }

    @Test func aSwitchSaysWhatItWillDo() async {
        await withContext { context in
            let titles = context.searchEntries().filter { $0.kind == .toggle }.map(\.title)
            #expect(titles.contains("Activer Étagère"))
            #expect(titles.contains("Désactiver Presse-papiers"))
        }
    }

    @Test func aHeldReturnOrADoubleClickDoesNotConfirm() {
        let asked = Date(timeIntervalSince1970: 1_000)
        #expect(!IslandSearchConfirmation.accepts(askedAt: asked, now: asked.addingTimeInterval(0.2)))
        #expect(IslandSearchConfirmation.accepts(askedAt: asked, now: asked.addingTimeInterval(1)))
    }

    @Test func aPageThatOnlySetsAKeyDoesNotShowIt() async {
        await withContext { context in
            var lent = context
            lent.searchShortcuts = { [SearchShortcut(id: "awake", title: "Garder éveillé", keys: "⌃⌥⌘K", isActive: true, pageID: "general", commandIDs: ["quick.keepawake"])] }
            let entries = lent.searchEntries()
            #expect(entries.first { $0.id == "page.general" }?.shortcut == nil)
            #expect(entries.first { $0.id == "quick.keepawake" }?.shortcut != nil)
        }
    }

    @Test func aQuickReopenStartsFromTheHome() async {
        await withContext { context in
            let rig = IslandRig(context: context)
            defer { rig.close() }
            rig.state.isOpen = true
            context.navigation.openSearch()
            await rig.wait(0.6)
            rig.state.isOpen = false
            await rig.wait(0.05)
            rig.state.isOpen = true
            #expect(await reachesHome(rig, context))
        }
    }

    @Test func theSuggestionsAreTheWorkingShortcuts() async {
        await withContext { context in
            let keys = ShellContext.searchSuggestions(context.searchEntries()).compactMap(\.shortcut?.keys)
            #expect(Set(keys) == ["⌃⌥⌘V", "⌃⌥⌘E"])
        }
    }

    /// One keystroke must stay far under a frame on the whole catalog (a debug build is several times slower).
    @Test func aKeystrokeIsFast() async {
        await withContext { context in
            let index = IslandSearchIndex(entries: context.searchEntries())
            let start = ContinuousClock.now
            for _ in 0..<10 { _ = index.search("comment empêcher la mise en veille") }
            let each = (ContinuousClock.now - start) / 10
            print("search: \(index.entries.count) entries, \(each) per query")
            #expect(each < .milliseconds(250))
        }
    }

    /// The page and the pill, drawn for real (PNGs in the temp directory `mac-island-nav`), and the way back.
    @Test func thePageOpensAtItsSizeAndIsLeftWhenTheIslandCloses() async {
        await withContext { context in
            let rig = IslandRig(context: context)
            defer { rig.close() }
            rig.state.isOpen = true
            await rig.wait(0.8)
            save(rig, "search-0-home")
            context.navigation.openSearch()
            await rig.settle(to: context.panelSize)
            await rig.wait(0.5)
            save(rig, "search-1-page")
            #expect(rig.panelFrameSize == context.panelSize)
            rig.state.isOpen = false
            #expect(await reachesHome(rig, context))
        }
    }

    /// Waits for the state, not for a fixed time: the close animation takes longer on a loaded machine.
    private func reachesHome(_ rig: IslandRig, _ context: ShellContext) async -> Bool {
        let limit = Date().addingTimeInterval(15)
        while context.navigation.route != .home, Date() < limit { await rig.wait(0.05) }
        return context.navigation.route == .home
    }

    private func save(_ rig: IslandRig, _ name: String) {
        guard let png = rig.snapshot()?.representation(using: .png, properties: [:]) else { return }
        try? png.write(to: HomeNavigationRenderTests.outputDirectory.appendingPathComponent("\(name).png"))
    }
}
