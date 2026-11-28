import SwiftUI

/// The island tab's row of terminals: one chip per tab (click: show it), a close cross on every tab but the
/// first, and a button for a new one. A dot marks a hidden tab that printed something in the last seconds.
/// Titles follow each shell's folder, so the row refreshes every two seconds.
struct TerminalTabBar: View {
    @ObservedObject var tabs: TerminalTabs

    var body: some View {
        HStack(spacing: 6) {
            Button {
                tabs.newTab()
            } label: {
                Label("Onglet", systemImage: "plus")
                    .font(.system(size: 11, weight: .medium))
                    .padding(.horizontal, 8).padding(.vertical, 3)
                    .background(Color.white.opacity(0.10), in: Capsule())
            }
            .buttonStyle(.plain)
            .foregroundStyle(.white.opacity(0.75))
            .disabled(tabs.tabs.count >= TerminalTabs.maxTabs)
            .help("Ouvre un terminal dans un nouvel onglet (⌘T), dans le dossier de l’onglet actif")
            .accessibilityLabel("Nouvel onglet terminal")

            TimelineView(.periodic(from: .now, by: 2)) { context in
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 4) {
                        ForEach(Array(tabs.tabs.enumerated()), id: \.element.id) { index, tab in
                            chip(index: index, tab: tab, date: context.date)
                        }
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private func chip(index: Int, tab: TerminalTabs.Tab, date: Date) -> some View {
        let isActive = tab.id == tabs.activeID
        let pending = tabs.pendingClose?.id == tab.id ? tabs.pendingClose : nil
        let recent = !isActive && date.timeIntervalSince(tab.session.lastOutputAt) < 3
        return HStack(spacing: 0) {
            Button {
                tabs.select(tab.id)
            } label: {
                HStack(spacing: 4) {
                    if recent { Circle().fill(Color.green).frame(width: 5, height: 5) }
                    Text(pending.map { "Fermer ? \($0.program)" } ?? tabs.title(of: tab))
                        .lineLimit(1)
                }
                .font(.system(size: 11, weight: isActive ? .semibold : .regular))
                .padding(.leading, 8).padding(.trailing, index == 0 ? 8 : 3).padding(.vertical, 3)
            }
            .buttonStyle(.plain)
            .help("Terminal \(index + 1) (⌘\(index + 1))")
            .accessibilityLabel("Onglet terminal \(index + 1), \(tabs.title(of: tab))")

            if index > 0 {
                Button {
                    tabs.requestClose(tab.id)
                } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 8, weight: .bold))
                        .padding(.horizontal, 5).padding(.vertical, 5)
                }
                .buttonStyle(.plain)
                .help(pending == nil ? "Ferme cet onglet (⌘W)" : "Cliquez encore pour fermer et arrêter \(pending?.program ?? "le programme")")
                .accessibilityLabel("Fermer l’onglet terminal \(index + 1)")
            }
        }
        .foregroundStyle(.white.opacity(isActive ? 0.95 : 0.6))
        .background(
            (pending != nil ? Color.red.opacity(0.35) : Color.white.opacity(isActive ? 0.22 : 0.07)),
            in: Capsule())
    }
}
