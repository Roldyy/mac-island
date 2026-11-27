import Foundation
import IslandKit
import IslandTestSupport
import Testing
@testable import ShellKit

/// The five one-click island profiles: pure data over island ids only (tab switches and closed-island indicators),
/// a diff from the current state, and a one-level Undo that restores exactly what the profile touched.
@Suite struct IslandProfilesPureTests {
    /// The tab ids of the ported panels the registry gets from the ported lanes at run time (`ShellTabGate.ported`).
    private var knownTabSwitchIDs: Set<String> {
        Set(ShellDescriptors.all.map(\.id)).union(ShellTabGate.ported.features.values.flatMap { $0 })
    }

    /// A state where every id of the universe is in the given state, plus some ids outside it.
    private func state(tabsOn: Set<String>, channelsOn: Set<String>) -> IslandProfileState {
        var switches: [String: Bool] = [:]
        for id in IslandProfiles.tabUniverse { switches[id] = tabsOn.contains(id) }
        for id in ["finder", "dock", "audio", "fans", "commandbar", "defaultapps", "keepawake", "networkNotice"] { switches[id] = true }
        return IslandProfileState(switches: switches, channels: channelsOn)
    }

    private func apply(_ diff: ProfileDiff, to s: IslandProfileState) -> IslandProfileState {
        var next = s
        for id in diff.tabsOn { next.switches[id] = true }
        for id in diff.tabsOff { next.switches[id] = false }
        next.channels.formUnion(diff.channelsOn)
        next.channels.subtract(diff.channelsOff)
        return next
    }

    @Test func thereAreFiveProfilesWithFrenchTitles() {
        #expect(IslandProfiles.all.map(\.title) == ["Quotidien", "Développeur", "Création", "Étudiant", "Minimal"])
        #expect(Set(IslandProfiles.all.map(\.id)).count == 5)
        for p in IslandProfiles.all { #expect(!p.summary.isEmpty && !p.symbol.isEmpty, Comment(rawValue: p.id)) }
    }

    @Test func everyIdOfEveryProfileIsInTheUniverseAndExists() {
        for p in IslandProfiles.all {
            #expect(!p.tabFeatureIDs.isEmpty && !p.channelIDs.isEmpty, Comment(rawValue: p.id))
            for id in p.tabFeatureIDs {
                #expect(IslandProfiles.tabUniverse.contains(id), Comment(rawValue: "\(p.id) tab \(id)"))
            }
            for id in p.channelIDs {
                #expect(IslandProfiles.channelUniverse.contains(id), Comment(rawValue: "\(p.id) channel \(id)"))
            }
            #expect(Set(p.tabFeatureIDs).count == p.tabFeatureIDs.count && Set(p.channelIDs).count == p.channelIDs.count)
        }
    }

    @Test func theUniverseIsMadeOfRealIslandSwitchesAndNoOtherFeature() {
        #expect(!IslandProfiles.tabUniverse.isEmpty)
        #expect(Set(IslandProfiles.tabUniverse).isSubset(of: knownTabSwitchIDs))
        #expect(IslandProfiles.channelUniverse == AmbientChannel.userChoices)
        let outside: Set<String> = ["audio", "fans", "finder", "dock", "commandbar", "defaultapps", "keepawake", "networkNotice"]
        #expect(Set(IslandProfiles.tabUniverse).isDisjoint(with: outside))
    }

    @Test func aProfileTurnsOffEveryOtherIslandIdAndNothingOutsideTheUniverse() throws {
        let all = state(tabsOn: Set(IslandProfiles.tabUniverse), channelsOn: Set(AmbientChannel.userChoices))
        for p in IslandProfiles.all {
            let diff = ProfileDiff.compute(profile: p, from: all)
            let after = apply(diff, to: all)
            for id in IslandProfiles.tabUniverse { #expect(after.switches[id] == p.tabFeatureIDs.contains(id), Comment(rawValue: "\(p.id) \(id)")) }
            #expect(after.channels == Set(p.channelIDs), Comment(rawValue: p.id))
            for id in ["finder", "dock", "audio", "fans", "commandbar", "defaultapps", "keepawake", "networkNotice"] {
                #expect(after.switches[id] == true, Comment(rawValue: "\(p.id) must not touch \(id)"))
            }
            #expect(!diff.tabsOn.contains { !IslandProfiles.tabUniverse.contains($0) } && !diff.tabsOff.contains { !IslandProfiles.tabUniverse.contains($0) })
        }
    }

    @Test func minimalTurnsOffWhatDeveloperTurnedOn() throws {
        let dev = try #require(IslandProfiles.profile("developpeur"))
        let minimal = try #require(IslandProfiles.profile("minimal"))
        let none = state(tabsOn: [], channelsOn: [])
        let afterDev = apply(ProfileDiff.compute(profile: dev, from: none), to: none)
        let diff = ProfileDiff.compute(profile: minimal, from: afterDev)
        for id in dev.tabFeatureIDs where !minimal.tabFeatureIDs.contains(id) { #expect(diff.tabsOff.contains(id), Comment(rawValue: id)) }
        for id in dev.channelIDs where !minimal.channelIDs.contains(id) { #expect(diff.channelsOff.contains(id), Comment(rawValue: id)) }
        #expect(minimal.tabFeatureIDs == ["nowplaying"] && minimal.channelIDs == [AmbientChannel.battery])
    }

    @Test func applyingTheSameProfileTwiceIsANoOp() throws {
        for p in IslandProfiles.all {
            let start = state(tabsOn: ["terminal"], channelsOn: [AmbientChannel.limits])
            let once = apply(ProfileDiff.compute(profile: p, from: start), to: start)
            let again = ProfileDiff.compute(profile: p, from: once)
            #expect(again.isEmpty && again.turnOnCount == 0 && again.turnOffCount == 0, Comment(rawValue: p.id))
        }
    }

    @Test func aSnapshotRestoresExactlyTheTouchedValues() throws {
        let p = try #require(IslandProfiles.profile("creation"))
        let start = state(tabsOn: ["terminal", "clipboard", "notesTab"], channelsOn: [AmbientChannel.limits, AmbientChannel.clock])
        let diff = ProfileDiff.compute(profile: p, from: start)
        let snap = diff.snapshot(profileID: p.id, from: start)
        let after = apply(diff, to: start)
        #expect(after != start)
        var undone = after
        for (id, v) in snap.switches { undone.switches[id] = v }
        for (c, v) in snap.channels { if v { undone.channels.insert(c) } else { undone.channels.remove(c) } }
        #expect(undone == start)
        #expect(Set(snap.switches.keys) == Set(diff.tabsOn + diff.tabsOff))
        #expect(Set(snap.channels.keys) == Set(diff.channelsOn + diff.channelsOff))
        let data = try JSONEncoder().encode(snap)
        #expect(try JSONDecoder().decode(ProfileSnapshot.self, from: data) == snap)
    }

    @Test func anIdTheRegistryDoesNotHoldIsLeftOut() throws {
        let p = try #require(IslandProfiles.profile("quotidien"))
        let current = IslandProfileState(switches: ["shelf": false], channels: [])
        let diff = ProfileDiff.compute(profile: p, from: current)
        #expect(diff.tabsOn == ["shelf"] && diff.tabsOff.isEmpty)
    }
}

@MainActor
@Suite struct IslandProfilesApplyTests {
    let bench = TestDefaults.make()
    let marker = CrashMarker(url: URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("mis-profiles-marker-\(UUID().uuidString)"))

    /// The shell descriptors plus the ported island switches, which the app gets from the ported lanes.
    private func registry() -> FeatureRegistry {
        let ported = ShellTabGate.ported.features.values.flatMap { $0 }.filter { id in !ShellDescriptors.all.contains { $0.id == id } }
        let extra = Set(ported).sorted().map {
            FeatureDescriptor(id: $0, title: $0, summary: "", systemImage: "circle", category: .tools, enabledByDefault: false)
        }
        return FeatureRegistry(descriptors: ShellDescriptors.all + extra, defaults: bench.defaults, crashMarker: marker, withdraw: { _ in })
    }

    private func controller(_ r: FeatureRegistry, _ prefs: ClosedIslandPreferences) -> IslandProfileController {
        IslandProfileController(registry: r, preferences: prefs, defaults: bench.defaults)
    }

    private func clean() { bench.cleanup(); marker.clear() }

    @Test func applyingSwitchesTabsAndIndicatorsAndLeavesTheRestAlone() throws {
        defer { clean() }
        let r = registry()
        let prefs = ClosedIslandPreferences(defaults: bench.defaults)
        let c = controller(r, prefs)
        r.setSwitch("finder", to: true); r.setSwitch("dock", to: false); r.setSwitch("audio", to: true); r.setSwitch("keepawake", to: true)
        let outsideBefore = ["finder", "dock", "audio", "fans", "commandbar", "defaultapps", "keepawake"].map { r.switches[$0] }
        let dev = try #require(IslandProfiles.profile("developpeur"))
        let diff = c.apply(dev)
        #expect(!diff.isEmpty)
        for id in IslandProfiles.tabUniverse where r.switches[id] != nil { #expect(r.switches[id] == dev.tabFeatureIDs.contains(id), Comment(rawValue: id)) }
        #expect(Set(AmbientChannel.userChoices.filter { prefs.settings.isEnabled($0) }) == Set(dev.channelIDs))
        #expect(["finder", "dock", "audio", "fans", "commandbar", "defaultapps", "keepawake"].map { r.switches[$0] } == outsideBefore)
        #expect(r.killSwitch == false && r.safeMode == false)
        #expect(c.lastProfileID == dev.id)
    }

    @Test func theKillSwitchAndSafeModeAreNeverTouched() throws {
        defer { clean() }
        let r = registry()
        let c = controller(r, ClosedIslandPreferences(defaults: bench.defaults))
        r.safeMode = true
        c.apply(try #require(IslandProfiles.profile("minimal")))
        #expect(r.safeMode == true && r.killSwitch == false)
        r.safeMode = false; r.killSwitch = true
        c.apply(try #require(IslandProfiles.profile("quotidien")))
        #expect(r.killSwitch == true && r.safeMode == false)
        c.undo()
        #expect(r.killSwitch == true)
    }

    @Test func noProfileEverSwitchesTheClipboardOffBecauseItOwnsSystemWideHotkeys() {
        #expect(!IslandProfiles.tabUniverse.contains("clipboard"))
        for p in IslandProfiles.all { #expect(!p.tabFeatureIDs.contains("clipboard")) }
    }

    @Test func undoRestoresExactlyThePreviousValuesAndSurvivesARestart() throws {
        defer { clean() }
        let r = registry()
        let prefs = ClosedIslandPreferences(defaults: bench.defaults)
        r.setSwitch("terminal", to: true); r.setSwitch("notesTab", to: true); r.setSwitch("clipboard", to: false)
        prefs.setEnabled(AmbientChannel.disk, true); prefs.setEnabled(AmbientChannel.clock, false)
        let switchesBefore = r.switches
        let channelsBefore = prefs.settings.enabled
        let c = controller(r, prefs)
        #expect(!c.canUndo)
        c.apply(try #require(IslandProfiles.profile("etudiant")))
        #expect(c.canUndo && r.switches != switchesBefore)
        // A new controller over the same defaults: the snapshot is stored, not held in memory.
        let again = controller(r, prefs)
        #expect(again.canUndo)
        #expect(again.undo())
        #expect(r.switches == switchesBefore)
        #expect(prefs.settings.enabled == channelsBefore)
        #expect(!again.canUndo && again.lastProfileID == nil)
        #expect(!again.undo(), "one level: nothing left to undo")
    }

    @Test func applyingTheSameProfileTwiceChangesNothingAndKeepsTheFirstUndo() throws {
        defer { clean() }
        let r = registry()
        let prefs = ClosedIslandPreferences(defaults: bench.defaults)
        let c = controller(r, prefs)
        let before = r.switches
        let p = try #require(IslandProfiles.profile("quotidien"))
        c.apply(p)
        let after = r.switches
        let second = c.apply(p)
        #expect(second.isEmpty && r.switches == after)
        c.undo()
        #expect(r.switches == before)
    }

    @Test func aTabWithAPermissionIsOnlySwitchedNeverAskedFor() throws {
        defer { clean() }
        let r = FeatureRegistry(
            descriptors: ShellDescriptors.all + [FeatureDescriptor(id: "cameraPreview", title: "Miroir", summary: "", systemImage: "web.camera",
                                                                   category: .tools, enabledByDefault: false)],
            defaults: bench.defaults, crashMarker: marker,
            capabilityProvider: { d in d.id == "cameraPreview" ? .needsPermission(.camera) : .available }, withdraw: { _ in })
        let c = controller(r, ClosedIslandPreferences(defaults: bench.defaults))
        c.apply(try #require(IslandProfiles.profile("creation")))
        #expect(r.switches["cameraPreview"] == true)
        #expect(r.state(for: "cameraPreview") == .needsPermission(.camera), "the registry reports it; nothing was requested")
    }

    @Test func theSummaryCountsWhatWillChange() throws {
        defer { clean() }
        let r = registry()
        let c = controller(r, ClosedIslandPreferences(defaults: bench.defaults))
        let p = try #require(IslandProfiles.profile("minimal"))
        let d = c.diff(p)
        #expect(IslandProfiles.changeSummary(d) == "active \(d.turnOnCount), désactive \(d.turnOffCount)")
        c.apply(p)
        #expect(IslandProfiles.changeSummary(c.diff(p)) == "déjà appliqué")
    }
}
