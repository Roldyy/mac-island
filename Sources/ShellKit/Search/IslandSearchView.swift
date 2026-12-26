import IslandKit
import IslandUI
import SwiftUI

/// The search page of the open island: a field, then the results with their shortcut. Arrows move, Return runs, Escape
/// clears and then closes. It is reached by a click only, which is what allows it to take the keyboard.
struct IslandSearchView: View {
    let context: ShellContext

    @Environment(\.islandActions) private var island
    @FocusState private var focused: Bool
    @State private var query = ""
    @State private var selected = 0
    @State private var index = IslandSearchIndex(entries: [])
    @State private var commands: [String: DockCommand] = [:]
    @State private var results: [IslandSearchEntry] = []
    /// The command whose question is on screen: a second Return, or a click, confirms it.
    @State private var confirming: String?
    @State private var askedAt = Date.distantPast

    var body: some View {
        VStack(spacing: IslandSpacing.s) {
            header
            if results.isEmpty {
                IslandEmptyState(symbol: "magnifyingglass",
                                 message: query.isEmpty ? "Cherche une fonction, un réglage ou un raccourci." : "Aucun résultat pour « \(query) ».")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                list
            }
        }
        .padding(.horizontal, IslandSpacing.l - 2)
        .padding(.top, HomeGeometry.bandGap)
        .padding(.bottom, HomeGeometry.bottomPadding)
        .onAppear {
            rebuild()
            island.holdOpen(true)
            island.focusKeyboard()
            focused = true
        }
        .onDisappear { island.holdOpen(false) }
        .onChange(of: query) { _, _ in refresh() }
    }

    private var header: some View {
        HStack(spacing: IslandSpacing.s) {
            Button { context.navigation.goHome() } label: {
                Image(systemName: "chevron.left").font(.islandCaptionEmphasis)
                    .foregroundStyle(IslandPalette.textSecondary.color)
                    .frame(width: 22, height: 22).contentShape(Rectangle())
            }
            .buttonStyle(HomeTapStyle())
            .help("Retour à l'accueil").accessibilityLabel("Retour à l'accueil")
            HStack(spacing: IslandSpacing.xs) {
                Image(systemName: "magnifyingglass").foregroundStyle(IslandPalette.textSecondary.color).accessibilityHidden(true)
                TextField("Fonction, réglage, raccourci…", text: $query)
                    .textFieldStyle(.plain).font(.islandBody)
                    .foregroundStyle(IslandPalette.textPrimary.color)
                    .focused($focused)
                    .simultaneousGesture(TapGesture().onEnded { island.focusKeyboard() })
                    .onSubmit { runSelected() }
                    .onKeyPress(.downArrow) { move(1) }
                    .onKeyPress(.upArrow) { move(-1) }
                    .onExitCommand { escape() }
                    .accessibilityLabel("Rechercher dans Mac Island")
                if !query.isEmpty {
                    Button { query = ""; focused = true } label: {
                        Image(systemName: "xmark.circle.fill").foregroundStyle(IslandPalette.textSecondary.color)
                    }
                    .buttonStyle(HomeTapStyle()).help("Effacer la recherche").accessibilityLabel("Effacer la recherche")
                }
            }
            .padding(.horizontal, IslandSpacing.s)
            .frame(height: HomeGeometry.searchField)
            .background(IslandPalette.textPrimary.color.opacity(0.1), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
        }
        .frame(height: HomeGeometry.searchField)
    }

    private var list: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(spacing: 0) {
                    ForEach(Array(results.enumerated()), id: \.element.id) { offset, entry in
                        IslandSearchRow(entry: entry, isSelected: offset == selected, reason: reason(entry),
                                        question: confirming == entry.id ? question(entry) : nil) {
                            selected = offset
                            run(entry)
                        }
                        .id(entry.id)
                    }
                }
            }
            .onChange(of: selected) { _, new in
                if results.indices.contains(new) { proxy.scrollTo(results[new].id) }
            }
        }
    }

    // MARK: - Actions

    private func rebuild() {
        commands = Dictionary(context.dockCatalog().map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        index = IslandSearchIndex(entries: context.searchEntries())
        refresh()
    }

    private func refresh() {
        let blank = query.trimmingCharacters(in: .whitespaces).isEmpty
        results = blank ? ShellContext.searchSuggestions(index.entries) : index.search(query)
        selected = 0
        confirming = nil
    }

    private func move(_ step: Int) -> KeyPress.Result {
        guard !results.isEmpty else { return .ignored }
        selected = min(max(selected + step, 0), results.count - 1)
        confirming = nil
        return .handled
    }

    private func escape() {
        if query.isEmpty { island.close() } else { query = "" }
    }

    private func runSelected() {
        focused = true  // Return ends the editing of a field: keep the keyboard for the next key
        if results.indices.contains(selected) { run(results[selected]) }
    }

    private func command(_ entry: IslandSearchEntry) -> DockCommand? {
        if case .command(let id) = entry.target { commands[id] } else { nil }
    }

    private func reason(_ entry: IslandSearchEntry) -> String? {
        command(entry).flatMap { context.dockAvailability($0).reason }
    }

    private func question(_ entry: IslandSearchEntry) -> String? { command(entry)?.confirmation }

    private func run(_ entry: IslandSearchEntry) {
        switch entry.target {
        case .settings(let pageID):
            island.close()
            if let open = context.openSettingsPage { open(pageID) } else { context.openSettings() }
        case .command(let id):
            guard let command = commands[id], context.dockAvailability(command).isAvailable else { return }
            if command.needsConfirmation {
                guard confirming == entry.id else {
                    confirming = entry.id
                    askedAt = Date()
                    return
                }
                guard IslandSearchConfirmation.accepts(askedAt: askedAt, now: Date()) else { return }
            }
            context.performDock(command)
            if entry.kind == .toggle {
                rebuild()  // its title says the opposite now, so its rank may change: follow the entry, not the position
                selected = results.firstIndex { $0.id == entry.id } ?? 0
            } else if command.category != .panels, context.navigation.route == .search {
                island.close()
            }
        }
    }
}

/// A question must be read before it is answered: a double click or a held Return never confirms.
enum IslandSearchConfirmation {
    static let readingTime: TimeInterval = 0.6

    static func accepts(askedAt: Date, now: Date) -> Bool { now.timeIntervalSince(askedAt) >= readingTime }
}

/// One result: symbol, title, where it lives, and its shortcut.
struct IslandSearchRow: View {
    let entry: IslandSearchEntry
    let isSelected: Bool
    /// Why it cannot run now, nil when it can.
    let reason: String?
    /// Non-nil while the row asks for a confirmation.
    let question: String?
    let run: () -> Void

    var body: some View {
        Button(action: run) {
            HStack(spacing: IslandSpacing.s) {
                Image(systemName: entry.symbol).frame(width: 22).accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 0) {
                    Text(entry.title).font(.islandBody).lineLimit(1)
                        .foregroundStyle(IslandPalette.textPrimary.color)
                    Text(detail).font(.islandFootnote).lineLimit(1)
                        .foregroundStyle(question == nil ? IslandPalette.textSecondary.color : IslandPalette.statusWarning.color)
                }
                Spacer(minLength: IslandSpacing.xs)
                if let shortcut = entry.shortcut { keys(shortcut) }
            }
            .padding(.horizontal, IslandSpacing.s)
            .frame(height: HomeGeometry.searchRow)
            .background(IslandPalette.textPrimary.color.opacity(isSelected ? 0.14 : 0), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            .opacity(reason == nil ? 1 : 0.6)
            .contentShape(Rectangle())
        }
        .buttonStyle(HomeTapStyle())
        .foregroundStyle(IslandPalette.textPrimary.color)
        .help(question ?? reason ?? entry.title)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(entry.title)
        .accessibilityValue([detail, entry.shortcut.map { "raccourci \($0.keys)" + ($0.isActive ? "" : ", inactif") }]
            .compactMap { $0 }.joined(separator: ", "))
        .accessibilityAddTraits(isSelected ? [.isButton, .isSelected] : .isButton)
    }

    private var detail: String {
        if let question { return "\(question) Entrée pour confirmer." }
        return reason ?? entry.subtitle
    }

    private func keys(_ shortcut: SearchShortcut) -> some View {
        HStack(spacing: IslandSpacing.xs) {
            if !shortcut.isActive {
                Text("inactif").font(.islandFootnote).foregroundStyle(IslandPalette.textSecondary.color)
            }
            Text(shortcut.keys).font(.islandCaptionEmphasis).fixedSize()
                .padding(.horizontal, 6).padding(.vertical, 2)
                .background(IslandPalette.textPrimary.color.opacity(0.12), in: RoundedRectangle(cornerRadius: 5, style: .continuous))
                .opacity(shortcut.isActive ? 1 : 0.55)
        }
    }
}

/// The way in: a small pill in the free left side of the notch band, on every page of the open island.
struct IslandSearchPill: View {
    let context: ShellContext

    var body: some View {
        Button { context.navigation.openSearch() } label: {
            ViewThatFits(in: .horizontal) {
                Label("Rechercher", systemImage: "magnifyingglass").fixedSize()
                Image(systemName: "magnifyingglass")
            }
            .font(.system(size: IslandType.minimumSize, weight: .medium))
            .foregroundStyle(IslandPalette.textSecondary.color)
            .padding(.horizontal, IslandSpacing.s).padding(.vertical, 4)
            .background(IslandPalette.textPrimary.color.opacity(0.1), in: Capsule())
            .contentShape(Capsule())
        }
        .buttonStyle(HomeTapStyle())
        .help("Rechercher une fonction, un réglage ou un raccourci")
        .accessibilityLabel("Rechercher")
    }
}
