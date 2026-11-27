import IslandKit
import IslandUI
import SwiftUI

/// "Profils de l'île": five one-click presets for the island's tabs and closed-island indicators, and an Undo.
/// The change is shown on each button ("active 4, désactive 7"), so no confirmation is needed: the Undo is there.
struct IslandProfilesSection: View {
    @Bindable var registry: FeatureRegistry
    @ObservedObject var preferences: ClosedIslandPreferences
    let defaults: UserDefaults
    /// The stored Undo is not observable: bumped after each apply or undo so the buttons redraw.
    @State private var revision = 0

    private var controller: IslandProfileController {
        IslandProfileController(registry: registry, preferences: preferences, defaults: defaults)
    }

    var body: some View {
        let c = controller
        _ = revision
        return Group {
            ForEach(IslandProfiles.all) { profile in
                let diff = c.diff(profile)
                let isCurrent = c.lastProfileID == profile.id && diff.isEmpty
                HStack(spacing: 10) {
                    Image(systemName: profile.symbol).frame(width: 24).foregroundStyle(.secondary)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(profile.title).font(.system(size: 13, weight: .medium))
                        Text(profile.summary).font(.system(size: 11)).foregroundStyle(.secondary)
                        Text(IslandProfiles.changeSummary(diff)).font(.system(size: 11)).foregroundStyle(.secondary)
                    }
                    Spacer(minLength: 8)
                    if isCurrent {
                        Label("Profil actuel", systemImage: "checkmark.circle.fill")
                            .font(.system(size: 11)).foregroundStyle(.secondary)
                    }
                    Button("Appliquer") { c.apply(profile); revision += 1 }
                        .buttonStyle(IslandButtonStyle())
                        .disabled(diff.isEmpty)
                        .help("Allume les onglets et indicateurs de ce profil, éteint les autres. Annulable.")
                }
                .padding(.vertical, 3)
                .accessibilityElement(children: .combine)
            }
            HStack {
                Button("Annuler le dernier profil") { c.undo(); revision += 1 }
                    .buttonStyle(IslandButtonStyle())
                    .disabled(!c.canUndo)
                Spacer()
            }
            .padding(.vertical, 3)
        }
    }
}
