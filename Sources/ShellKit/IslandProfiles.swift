import Foundation
import IslandKit

/// A one-click island profile: which island tabs and closed-island indicators are on. Pure data over island ids only
/// (see `IslandProfiles.tabUniverse` and `channelUniverse`): a profile never names an input, window, sound, file or
/// fan feature, nor the kill switch or safe mode.
public struct IslandProfile: Identifiable, Equatable, Sendable {
    public let id: String
    public let title: String
    public let symbol: String
    public let summary: String
    /// Registry switch ids (the ids `ShellTabGate` and the descriptors use) of the tabs the profile turns on.
    public let tabFeatureIDs: [String]
    /// `AmbientChannel` ids of the closed-island indicators the profile turns on.
    public let channelIDs: [String]
}

/// What a profile reads and writes: the switch of each tab id the registry holds, and the enabled channels.
public struct IslandProfileState: Equatable, Sendable {
    public var switches: [String: Bool]
    public var channels: Set<String>
    public init(switches: [String: Bool], channels: Set<String>) {
        self.switches = switches
        self.channels = channels
    }
}

/// The previous values of exactly the ids a profile touched. Restoring it is the Undo.
public struct ProfileSnapshot: Codable, Equatable, Sendable {
    public var profileID: String
    public var switches: [String: Bool]
    public var channels: [String: Bool]
}

/// What applying a profile would change from a given state. Only ids that really change are listed.
public struct ProfileDiff: Equatable, Sendable {
    public var tabsOn: [String] = []
    public var tabsOff: [String] = []
    public var channelsOn: [String] = []
    public var channelsOff: [String] = []

    public var isEmpty: Bool { tabsOn.isEmpty && tabsOff.isEmpty && channelsOn.isEmpty && channelsOff.isEmpty }
    public var turnOnCount: Int { tabsOn.count + channelsOn.count }
    public var turnOffCount: Int { tabsOff.count + channelsOff.count }

    /// The profile's ids are turned on, every other id of the island universe is turned off. A tab id the registry does
    /// not hold (absent from `from.switches`) is left out; an id outside the universe is never looked at.
    public static func compute(profile: IslandProfile, from state: IslandProfileState) -> ProfileDiff {
        var diff = ProfileDiff()
        let wantedTabs = Set(profile.tabFeatureIDs)
        for id in IslandProfiles.tabUniverse {
            guard let current = state.switches[id] else { continue }
            let wanted = wantedTabs.contains(id)
            if wanted && !current { diff.tabsOn.append(id) } else if !wanted && current { diff.tabsOff.append(id) }
        }
        let wantedChannels = Set(profile.channelIDs)
        for id in IslandProfiles.channelUniverse {
            let current = state.channels.contains(id)
            let wanted = wantedChannels.contains(id)
            if wanted && !current { diff.channelsOn.append(id) } else if !wanted && current { diff.channelsOff.append(id) }
        }
        return diff
    }

    public func snapshot(profileID: String, from state: IslandProfileState) -> ProfileSnapshot {
        var switches: [String: Bool] = [:]
        for id in tabsOn + tabsOff { switches[id] = state.switches[id] ?? false }
        var channels: [String: Bool] = [:]
        for id in channelsOn + channelsOff { channels[id] = state.channels.contains(id) }
        return ProfileSnapshot(profileID: profileID, switches: switches, channels: channels)
    }
}

/// The five profiles and the universe of ids they own.
public enum IslandProfiles {
    /// Every registry switch that adds a panel to the island, and nothing else. Left out on purpose: Mixer, Ventilos,
    /// Finder, Dock, Commandes, Apps par défaut (input, windows, sound, files, system), Presse-papiers (switching it off
    /// stops the system-wide paste hotkeys), Éveil (a running keep-awake
    /// session must not end because a profile was applied), the network notice (no tab) and the three music
    /// sub-switches (lyrics, queue, equalizer: the equalizer asks for audio capture).
    public static let tabUniverse: [String] = [
        "terminal", "agents", "shelf", "nowplaying", "monitor", "ipscanner",
        "notesTab", "colorsTab", "batteryTab",
        "notchTimer", "notchCalendar", "notchNotifications", "notchAccessories", "notchDownloads",
        "mediaTools", "notchWatch", "cameraPreview", "notchMascot",
    ]

    /// Every closed-island indicator the user can switch.
    public static let channelUniverse: [String] = AmbientChannel.userChoices

    public static let all: [IslandProfile] = [
        IslandProfile(
            id: "quotidien", title: "Quotidien", symbol: "sun.max",
            summary: "Lecture, minuteur, calendrier, étagère et notes.",
            tabFeatureIDs: ["nowplaying", "notchTimer", "notchCalendar", "shelf", "notesTab"],
            channelIDs: [AmbientChannel.battery, AmbientChannel.clock, AmbientChannel.keepAwake]),
        IslandProfile(
            id: "developpeur", title: "Développeur", symbol: "chevron.left.forwardslash.chevron.right",
            summary: "Terminal, agents, moniteur et réseau local.",
            tabFeatureIDs: ["terminal", "agents", "monitor", "ipscanner"],
            channelIDs: [AmbientChannel.limits, AmbientChannel.claude, AmbientChannel.system, AmbientChannel.network]),
        IslandProfile(
            id: "creation", title: "Création", symbol: "paintpalette",
            summary: "Couleurs, miroir, étagère, fichiers et lecture.",
            tabFeatureIDs: ["colorsTab", "cameraPreview", "shelf", "mediaTools", "nowplaying"],
            channelIDs: [AmbientChannel.music, AmbientChannel.clock]),
        IslandProfile(
            id: "etudiant", title: "Étudiant", symbol: "graduationcap",
            summary: "Minuteur, calendrier, notes, lecture et étagère.",
            tabFeatureIDs: ["notchTimer", "notchCalendar", "notesTab", "nowplaying", "shelf"],
            channelIDs: [AmbientChannel.clock, AmbientChannel.battery]),
        IslandProfile(
            id: "minimal", title: "Minimal", symbol: "circle",
            summary: "Seulement la lecture et la batterie.",
            tabFeatureIDs: ["nowplaying"],
            channelIDs: [AmbientChannel.battery]),
    ]

    public static func profile(_ id: String) -> IslandProfile? { all.first { $0.id == id } }

    /// The one-line "what will change" of a profile button.
    public static func changeSummary(_ diff: ProfileDiff) -> String {
        diff.isEmpty ? "déjà appliqué" : "active \(diff.turnOnCount), désactive \(diff.turnOffCount)"
    }
}

/// Reads the current state, applies a profile through the two existing doors (`FeatureRegistry.setSwitch` and
/// `ClosedIslandPreferences.setEnabled`) and keeps one Undo level in the defaults, so it survives a restart. Stateless
/// over the defaults: build one wherever it is needed. It never touches the kill switch or safe mode, never requests
/// a permission (a switched-on tab that lacks one only shows "Autoriser", as it does from its own switch).
@MainActor
public struct IslandProfileController {
    static let undoKey = "islandprofiles.undo"
    static let lastKey = "islandprofiles.last"

    private let registry: FeatureRegistry
    private let preferences: ClosedIslandPreferences
    private let defaults: UserDefaults

    public init(registry: FeatureRegistry, preferences: ClosedIslandPreferences, defaults: UserDefaults) {
        self.registry = registry
        self.preferences = preferences
        self.defaults = defaults
    }

    public func currentState() -> IslandProfileState {
        var switches: [String: Bool] = [:]
        for id in IslandProfiles.tabUniverse { if let on = registry.switches[id] { switches[id] = on } }
        let channels = Set(IslandProfiles.channelUniverse.filter { preferences.settings.enabled.contains($0) })
        return IslandProfileState(switches: switches, channels: channels)
    }

    public func diff(_ profile: IslandProfile) -> ProfileDiff { ProfileDiff.compute(profile: profile, from: currentState()) }

    public var canUndo: Bool { snapshot() != nil }
    /// Display only: which profile was applied last. Cleared by Undo.
    public var lastProfileID: String? { defaults.string(forKey: Self.lastKey) }

    /// A no-op diff leaves the stored Undo alone (applying the same profile twice must not erase the first Undo).
    @discardableResult
    public func apply(_ profile: IslandProfile) -> ProfileDiff {
        let state = currentState()
        let diff = ProfileDiff.compute(profile: profile, from: state)
        defaults.set(profile.id, forKey: Self.lastKey)
        guard !diff.isEmpty else { return diff }
        if let data = try? JSONEncoder().encode(diff.snapshot(profileID: profile.id, from: state)) {
            defaults.set(data, forKey: Self.undoKey)
        }
        for id in diff.tabsOn { registry.setSwitch(id, to: true) }
        for id in diff.tabsOff { registry.setSwitch(id, to: false) }
        for id in diff.channelsOn { preferences.setEnabled(id, true) }
        for id in diff.channelsOff { preferences.setEnabled(id, false) }
        return diff
    }

    /// Restores the previous values of what the last profile touched. One level: false when nothing is stored.
    @discardableResult
    public func undo() -> Bool {
        guard let snap = snapshot() else { return false }
        for (id, value) in snap.switches { registry.setSwitch(id, to: value) }
        for (id, value) in snap.channels { preferences.setEnabled(id, value) }
        defaults.removeObject(forKey: Self.undoKey)
        defaults.removeObject(forKey: Self.lastKey)
        return true
    }

    private func snapshot() -> ProfileSnapshot? {
        guard let data = defaults.data(forKey: Self.undoKey) else { return nil }
        return try? JSONDecoder().decode(ProfileSnapshot.self, from: data)
    }
}
