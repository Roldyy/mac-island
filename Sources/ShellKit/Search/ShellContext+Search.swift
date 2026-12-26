import Foundation

/// What the island's search looks through: the command catalog, every Settings page and its options, and the live
/// global shortcuts. Built when the search opens, so it follows what exists at that moment.
@MainActor
extension ShellContext {
    public func searchEntries() -> [IslandSearchEntry] {
        let shortcuts = searchShortcuts()
        let byCommand = Dictionary(shortcuts.flatMap { shortcut in shortcut.commandIDs.map { ($0, shortcut) } },
                                   uniquingKeysWith: { first, _ in first })
        let commands = dockCatalog()
            .filter { !$0.id.hasPrefix("settings.") }  // the pages come below, with their own subtitle
            .map { command in
                IslandSearchEntry(id: command.id, title: title(of: command), subtitle: command.category.title,
                                  symbol: command.systemImage, keywords: command.keywords,
                                  kind: command.category == .features ? .toggle : .command,
                                  target: .command(command.id), shortcut: byCommand[command.id])
            }
        let pageShortcuts = Dictionary(grouping: shortcuts, by: \.pageID)
        var settings: [IslandSearchEntry] = []
        for page in SettingsPageCatalog.all where !page.isComingSoon {
            // A page with several shortcuts shows none: naming one of them would be a guess.
            // "Général" sets the Keep Awake key among many other things: that key does not open what the page is about.
            let own = page.id == "general" ? [] : pageShortcuts[page.id] ?? []
            settings.append(IslandSearchEntry(
                id: "page.\(page.id)", title: page.title, subtitle: "Réglages", symbol: page.symbol,
                keywords: page.keywords + [page.id, page.section.title, page.summary], kind: .page,
                target: .settings(pageID: page.id), shortcut: own.count == 1 ? own[0] : nil))
            settings += SettingsSearchRows.labels(for: page).map { label in
                IslandSearchEntry(id: "row.\(page.id).\(label)", title: label, subtitle: "Réglages › \(page.title)", symbol: page.symbol,
                                  keywords: [], kind: .setting, target: .settings(pageID: page.id))
            }
        }
        // A shortcut that fires nothing the catalog can run ("Modifier la dernière capture") is still a result.
        let alone = shortcuts.filter { $0.commandIDs.isEmpty }.map {
            IslandSearchEntry(id: "shortcut.\($0.id)", title: $0.title, subtitle: "Raccourci clavier", symbol: "keyboard",
                              keywords: ["raccourci", "shortcut"], kind: .shortcut, target: .settings(pageID: $0.pageID), shortcut: $0)
        }
        return commands + alone + settings
    }

    private func title(of command: DockCommand) -> String {
        guard command.category == .features, let isOn = command.isOn, command.id.hasPrefix("feature."),
              let feature = registry.descriptor(String(command.id.dropFirst("feature.".count))) else { return command.title }
        return (isOn() ? "Désactiver " : "Activer ") + feature.title
    }

    /// Shown before anything is typed: the things that have a working shortcut, as a reminder of it.
    static func searchSuggestions(_ entries: [IslandSearchEntry]) -> [IslandSearchEntry] {
        entries.filter { $0.kind != .page && $0.shortcut?.isActive == true }
    }
}

/// The option labels of a Settings page that are worth finding.
enum SettingsSearchRows {
    static func labels(for page: SettingsPage) -> [String] {
        guard page.id != "shortcuts" else { return [] }  // its rows are the live shortcuts, listed on their own
        let labels: [String]
        if !SettingsLive.isEmpty(pageID: page.id) {
            labels = SettingsPageModel.blocks(for: page).flatMap(\.rows).filter(\.isLive).map(\.item.label)
        } else if page.kind != .declarative || SettingsPageBodies.hasBody(for: page.id) {
            // The ported code draws the page; the noted rows name the same options.
            labels = SettingsPageContent.items(for: page.id).filter { $0.kind != .heading && $0.kind != .field }.map(\.label)
        } else {
            labels = []
        }
        var seen: Set<String> = [page.title]
        return labels.filter { isUseful($0) && seen.insert($0).inserted }
    }

    /// Leaves out what is no option name: a bare "Raccourci", a key combination, a noted state ("..., Inactif, 2").
    static func isUseful(_ label: String) -> Bool {
        label.count > 3 && label != "Raccourci" && !label.contains("⌘") && !label.contains(", Actif") && !label.contains(", Inactif")
    }
}
