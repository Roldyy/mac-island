import Foundation
import ShellKit
import Testing
@testable import PortKit

/// The shortcuts lent to the island's search are the saved ones, with the switch they depend on.
@MainActor
@Suite struct SearchShortcutsTests {
    @Test func aReboundKeyIsTheOneShown() throws {
        try PortHostFixture.isolated { defaults in
            defaults.set("control+option:40", forKey: GlobalShortcutRole.keepAwake.storageKey)
            let shown = try #require(PortSearchShortcuts.all().first { $0.commandIDs == ["quick.keepawake"] })
            #expect(shown.keys == GlobalShortcut(storageValue: "control+option:40")?.displayString)
            #expect(shown.isActive == AppFeature.keepAwake.isAvailable)
            defaults.set(false, forKey: "keepAwakeShortcutEnabled")
            #expect(PortSearchShortcuts.all().first { $0.commandIDs == ["quick.keepawake"] }?.isActive == false)
        }
    }

    @Test func theKeyOfASwitchedOffFeatureIsInactive() {
        PortHostFixture.isolated { _ in
            @MainActor func isActive() -> Bool? { PortSearchShortcuts.all().first { $0.commandIDs == ["quick.keepawake"] }?.isActive }
            PortHost.availability = { _ in true }
            #expect(isActive() == true)
            PortHost.availability = { _ in false }
            #expect(isActive() == false)
        }
    }

    @Test func everyShortcutPointsToARealPageAndARealCommand() {
        PortHostFixture.isolated { _ in
            let ports = Set(PortDockCommands.ids)
            let ids = PortSearchShortcuts.all().map(\.id)
            #expect(Set(ids).count == ids.count)
            for shortcut in PortSearchShortcuts.all() {
                #expect(SettingsPageCatalog.page(shortcut.pageID) != nil, "\(shortcut.id)")
                for command in shortcut.commandIDs where command.hasPrefix("port.") { #expect(ports.contains(command)) }
            }
        }
    }
}
