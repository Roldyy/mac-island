import SwiftUI

/// The island tab's row of terminal windows: one chip per open window (click: bring it to the front) and a
/// button for a new one. Titles refresh every two seconds because a window's title follows its shell's folder.
struct TerminalWindowListView: View {
    @ObservedObject var manager: TerminalWindowManager

    var body: some View {
        HStack(spacing: 6) {
            Button {
                manager.openNewWindow()
            } label: {
                Label("Nouvelle fenêtre", systemImage: "plus.rectangle.on.rectangle")
                    .font(.system(size: 11, weight: .medium))
                    .padding(.horizontal, 8).padding(.vertical, 3)
                    .background(Color.white.opacity(0.10), in: Capsule())
            }
            .buttonStyle(.plain)
            .foregroundStyle(.white.opacity(0.75))
            .help("Ouvre un terminal indépendant dans une fenêtre à part")
            .accessibilityLabel("Nouvelle fenêtre terminal")

            TimelineView(.periodic(from: .now, by: 2)) { _ in
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 4) {
                        ForEach(manager.windows) { info in
                            Button {
                                manager.focus(info.id)
                            } label: {
                                HStack(spacing: 3) {
                                    if info.pinned { Image(systemName: "pin.fill").font(.system(size: 8)) }
                                    Text(info.title).lineLimit(1)
                                }
                                .font(.system(size: 11))
                                .padding(.horizontal, 7).padding(.vertical, 3)
                                .background(Color.white.opacity(0.07), in: Capsule())
                            }
                            .buttonStyle(.plain)
                            .foregroundStyle(.white.opacity(0.7))
                            .help("Passe cette fenêtre au premier plan")
                            .accessibilityLabel("Fenêtre terminal \(info.title)")
                        }
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}
