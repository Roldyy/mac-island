// SPDX-License-Identifier: GPL-3.0-or-later
// Command-bar rows for the grid picker, Todo mode and named layouts. No Settings page: the command bar is the door.
// Pure: the actions are injected, so the rows are tested without a window server.

import Foundation

struct WindowLayoutExtrasActions {
    var grid: (WindowGridSelection) -> Void
    var todo: () -> Void
    var save: (String) -> Void
    var restore: (String) -> Void
    var delete: (String) -> Void
    var setAutoRestore: (Bool) -> Void
}

enum WindowLayoutExtrasEntries {
    private struct Text {
        let grid: String, cell: (Int, Int) -> String, column: (Int) -> String, row: (Int) -> String
        let todo: String, save: String, restore: (String) -> String, delete: (String) -> String
        let deleteConfirm: (String) -> String, autoRestore: String, gridKeywords: String

        static func make(_ language: AppLanguage) -> Text {
            if language == .fr {
                return Text(
                    grid: "Grille", cell: { "Grille : colonne \($0 + 1), ligne \($1 + 1)" },
                    column: { "Grille : colonne \($0 + 1) entière" }, row: { "Grille : ligne \($0 + 1) entière" },
                    todo: "Mode Todo", save: "Enregistrer la disposition",
                    restore: { "Restaurer la disposition « \($0) »" },
                    delete: { "Supprimer la disposition « \($0) »" },
                    deleteConfirm: { "Supprimer « \($0) » ?" },
                    autoRestore: "Restaurer automatiquement les dispositions à la reconnexion des écrans",
                    gridKeywords: "grille placer fenêtre cellule")
            }
            return Text(
                grid: "Grid", cell: { "Grid: column \($0 + 1), row \($1 + 1)" },
                column: { "Grid: whole column \($0 + 1)" }, row: { "Grid: whole row \($0 + 1)" },
                todo: "Todo mode", save: "Save window layout",
                restore: { "Restore layout \"\($0)\"" }, delete: { "Delete layout \"\($0)\"" },
                deleteConfirm: { "Delete \"\($0)\"?" },
                autoRestore: "Restore layouts automatically when displays reconnect",
                gridKeywords: "grid place window cell")
        }
    }

    static func build(library: NamedLayoutLibrary, grid: WindowGridSpec, autoRestore: Bool, language: AppLanguage,
                      areaTitle: String, trouble: CommandBarEntry.Trouble?, now: @escaping () -> Date,
                      actions: WindowLayoutExtrasActions) -> [CommandBarEntry] {
        let t = Text.make(language)
        var rows: [CommandBarEntry] = []

        func row(_ id: String, _ title: String, _ symbol: String, keywords: String = "", active: Bool = false,
                 confirm: String? = nil, run: @escaping () -> Void) -> CommandBarEntry {
            CommandBarEntry(id: id, title: title, subtitle: areaTitle, keywords: keywords + " " + areaTitle,
                            icon: .symbol(symbol), isActive: active, trouble: trouble, confirmationPrompt: confirm,
                            run: { _ in run() })
        }
        func select(_ c0: Int, _ r0: Int, _ c1: Int, _ r1: Int) -> WindowGridSelection {
            WindowGridSelection(first: .init(column: c0, row: r0), last: .init(column: c1, row: r1))
        }

        for r in 0..<grid.rows {
            for c in 0..<grid.columns {
                rows.append(row("action.layout.grid.cell.\(c).\(r)", t.cell(c, r), "square.grid.3x3",
                                keywords: t.gridKeywords) { actions.grid(select(c, r, c, r)) })
            }
        }
        for c in 0..<grid.columns {
            rows.append(row("action.layout.grid.col.\(c)", t.column(c), "rectangle.split.3x1",
                            keywords: t.gridKeywords) { actions.grid(select(c, 0, c, grid.rows - 1)) })
        }
        for r in 0..<grid.rows {
            rows.append(row("action.layout.grid.row.\(r)", t.row(r), "rectangle.split.1x2",
                            keywords: t.gridKeywords) { actions.grid(select(0, r, grid.columns - 1, r)) })
        }
        rows.append(row("action.layout.todo", t.todo, "sidebar.right", keywords: "todo strip bande") { actions.todo() })
        rows.append(row("action.layout.save", t.save, "square.and.arrow.down",
                        keywords: "layout disposition save enregistrer") {
            actions.save(WindowLayoutNaming.autoName(date: now(), existing: library.layouts.map(\.name)))
        })
        for layout in library.layouts.sorted(by: { $0.savedAt > $1.savedAt }) {
            let key = layout.name.lowercased()
            let name = layout.name
            rows.append(row("action.layout.restore.\(key)", t.restore(name), "arrow.uturn.backward.square",
                            keywords: "layout disposition restore") { actions.restore(name) })
            rows.append(row("action.layout.delete.\(key)", t.delete(name), "trash", confirm: t.deleteConfirm(name)) {
                actions.delete(name)
            })
        }
        rows.append(row("action.layout.autoRestore", t.autoRestore, "display.2", active: autoRestore) {
            actions.setAutoRestore(!autoRestore)
        })
        return rows
    }
}
