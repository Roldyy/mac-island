import CoreGraphics
import Foundation
import Testing
@testable import PortKit

/// Pure maths of the grid picker, the Todo strip and the named layouts. Rects are AppKit rects (y up); grid rows
/// count from the TOP of the visible frame, which is how a person reads a picker.
struct WindowLayoutGridTests {
    static let visible = CGRect(x: 0, y: 40, width: 1440, height: 860)

    // MARK: Grid

    @Test func defaultGridIsSixByFour() {
        #expect(WindowGridSpec.standard.columns == 6)
        #expect(WindowGridSpec.standard.rows == 4)
    }

    @Test func gridSpecClampsToSaneBounds() {
        #expect(WindowGridSpec(columns: 0, rows: -3) == WindowGridSpec(columns: 1, rows: 1))
        #expect(WindowGridSpec(columns: 500, rows: 99) == WindowGridSpec(columns: 24, rows: 24))
    }

    @Test func singleCellSitsInTheTopLeftCorner() {
        let sel = WindowGridSelection(first: .init(column: 0, row: 0), last: .init(column: 0, row: 0))
        let r = WindowGridGeometry.rect(for: sel, grid: .standard, visibleFrame: Self.visible)
        #expect(r == CGRect(x: 0, y: 685, width: 240, height: 215))
    }

    @Test func rangeSpansAndIsOrderIndependent() {
        let a = WindowGridSelection(first: .init(column: 1, row: 1), last: .init(column: 3, row: 2))
        let b = WindowGridSelection(first: .init(column: 3, row: 2), last: .init(column: 1, row: 1))
        let ra = WindowGridGeometry.rect(for: a, grid: .standard, visibleFrame: Self.visible)
        #expect(ra == CGRect(x: 240, y: 255, width: 720, height: 430))
        #expect(ra == WindowGridGeometry.rect(for: b, grid: .standard, visibleFrame: Self.visible))
    }

    @Test func fullRangeFillsTheVisibleFrame() {
        let sel = WindowGridSelection(first: .init(column: 0, row: 0), last: .init(column: 5, row: 3))
        #expect(WindowGridGeometry.rect(for: sel, grid: .standard, visibleFrame: Self.visible) == Self.visible)
    }

    @Test func outOfRangeCellsAreClampedIntoTheGrid() {
        let sel = WindowGridSelection(first: .init(column: -4, row: -1), last: .init(column: 99, row: 99))
        #expect(WindowGridGeometry.rect(for: sel, grid: .standard, visibleFrame: Self.visible) == Self.visible)
    }

    @Test func nonDivisibleWidthsTileWithoutHolesOrOverlap() {
        let frame = CGRect(x: 0, y: 0, width: 1000, height: 500)
        let grid = WindowGridSpec(columns: 3, rows: 1)
        var edges: [CGRect] = []
        for c in 0..<3 {
            let s = WindowGridSelection(first: .init(column: c, row: 0), last: .init(column: c, row: 0))
            edges.append(WindowGridGeometry.rect(for: s, grid: grid, visibleFrame: frame))
        }
        #expect(edges[0].maxX == edges[1].minX)
        #expect(edges[1].maxX == edges[2].minX)
        #expect(edges[0].minX == 0 && edges[2].maxX == 1000)
    }

    @Test func gapsInsetOuterByScreenGapAndInnerByHalfWindowGap() {
        let grid = WindowGridSpec(columns: 2, rows: 1)
        let frame = CGRect(x: 0, y: 0, width: 1000, height: 500)
        let left = WindowGridGeometry.rect(
            for: .init(first: .init(column: 0, row: 0), last: .init(column: 0, row: 0)),
            grid: grid, visibleFrame: frame, windowGap: 10, screenGap: 20)
        let right = WindowGridGeometry.rect(
            for: .init(first: .init(column: 1, row: 0), last: .init(column: 1, row: 0)),
            grid: grid, visibleFrame: frame, windowGap: 10, screenGap: 20)
        #expect(left == CGRect(x: 20, y: 20, width: 475, height: 460))
        #expect(right == CGRect(x: 505, y: 20, width: 475, height: 460))
        #expect(right.minX - left.maxX == 10)
    }

    @Test func cellAtPointMapsTopRowFirstAndClamps() {
        let g = WindowGridSpec.standard
        #expect(WindowGridGeometry.cell(at: CGPoint(x: 10, y: 899), grid: g, visibleFrame: Self.visible)
                == .init(column: 0, row: 0))
        #expect(WindowGridGeometry.cell(at: CGPoint(x: 1439, y: 41), grid: g, visibleFrame: Self.visible)
                == .init(column: 5, row: 3))
        #expect(WindowGridGeometry.cell(at: CGPoint(x: -50, y: 5000), grid: g, visibleFrame: Self.visible)
                == .init(column: 0, row: 0))
    }

    // MARK: Todo strip

    @Test func todoStripHugsTheChosenEdge() {
        let right = WindowTodoGeometry.stripRect(edge: .right, widthFraction: 0.25, visibleFrame: Self.visible)
        #expect(right == CGRect(x: 1080, y: 40, width: 360, height: 860))
        let left = WindowTodoGeometry.stripRect(edge: .left, widthFraction: 0.25, visibleFrame: Self.visible)
        #expect(left == CGRect(x: 0, y: 40, width: 360, height: 860))
    }

    @Test func todoFractionIsClampedAndFallsBackWhenInvalid() {
        #expect(WindowTodoGeometry.clampedFraction(0.01) == WindowTodoGeometry.minFraction)
        #expect(WindowTodoGeometry.clampedFraction(0.99) == WindowTodoGeometry.maxFraction)
        #expect(WindowTodoGeometry.clampedFraction(.nan) == WindowTodoGeometry.defaultFraction)
        #expect(WindowTodoGeometry.clampedFraction(0.3) == 0.3)
    }

    @Test func restOfScreenIsTheComplementOfTheStrip() {
        let strip = WindowTodoGeometry.stripRect(edge: .right, widthFraction: 0.25, visibleFrame: Self.visible)
        let rest = WindowTodoGeometry.remainingRect(edge: .right, widthFraction: 0.25, visibleFrame: Self.visible)
        #expect(rest == CGRect(x: 0, y: 40, width: 1080, height: 860))
        #expect(rest.maxX == strip.minX)
        #expect(rest.width + strip.width == Self.visible.width)
    }

    @Test func todoStripNeverBelowAUsableMinimumWidthOnNarrowScreens() {
        let narrow = CGRect(x: 0, y: 0, width: 800, height: 600)
        let r = WindowTodoGeometry.stripRect(edge: .left, widthFraction: 0.1, visibleFrame: narrow)
        #expect(r.width >= 200)
        #expect(r.width <= narrow.width / 2)
    }

    @Test func todoStripHonoursTheScreenGap() {
        let r = WindowTodoGeometry.stripRect(edge: .right, widthFraction: 0.25,
                                             visibleFrame: Self.visible, screenGap: 10)
        #expect(r == CGRect(x: 1070, y: 50, width: 360, height: 840))
    }

    // MARK: Named layouts

    private func entry(_ app: String, _ title: String?, _ x: CGFloat) -> WindowLayoutEntry {
        WindowLayoutEntry(bundleID: app, title: title, frame: CGRect(x: x, y: 100, width: 500, height: 400))
    }

    @Test func libraryTrimsNamesRejectsEmptyAndReplacesSameName() {
        var lib = NamedLayoutLibrary()
        let rejected = lib.save(name: "   ", displays: [1], entries: [entry("a", nil, 0)], at: Date(timeIntervalSince1970: 1))
        #expect(rejected == false)
        let saved = lib.save(name: " Bureau ", displays: [1], entries: [entry("a", nil, 0)], at: Date(timeIntervalSince1970: 1))
        #expect(saved)
        let savedAgain = lib.save(name: "bureau", displays: [1, 2], entries: [entry("b", nil, 5)], at: Date(timeIntervalSince1970: 2))
        #expect(savedAgain)
        #expect(lib.layouts.count == 1)
        #expect(lib.layout(named: "BUREAU")?.displayIDs == [1, 2])
        #expect(lib.layouts[0].name == "bureau")
    }

    @Test func libraryCapsTheNumberOfLayouts() {
        var lib = NamedLayoutLibrary()
        for i in 0..<(NamedLayoutLibrary.maxLayouts + 5) {
            _ = lib.save(name: "L\(i)", displays: [1], entries: [entry("a", nil, 0)], at: Date(timeIntervalSince1970: Double(i)))
        }
        #expect(lib.layouts.count == NamedLayoutLibrary.maxLayouts)
    }

    @Test func libraryRemovesByName() {
        var lib = NamedLayoutLibrary()
        _ = lib.save(name: "A", displays: [1], entries: [entry("a", nil, 0)], at: .distantPast)
        lib.remove(named: "a")
        #expect(lib.layouts.isEmpty)
    }

    @Test func entriesAreCappedAndEmptySaveIsRejected() {
        var lib = NamedLayoutLibrary()
        let rejected = lib.save(name: "Vide", displays: [1], entries: [], at: .distantPast)
        #expect(rejected == false)
        let many = (0..<500).map { entry("app\($0)", nil, CGFloat($0)) }
        let saved = lib.save(name: "Gros", displays: [1], entries: many, at: .distantPast)
        #expect(saved)
        #expect(lib.layout(named: "Gros")!.entries.count == NamedLayoutLibrary.maxEntries)
    }

    @Test func autoRestoreMatchesExactDisplaySetNewestFirst() {
        var lib = NamedLayoutLibrary()
        _ = lib.save(name: "Solo", displays: [1], entries: [entry("a", nil, 0)], at: Date(timeIntervalSince1970: 1))
        _ = lib.save(name: "Double", displays: [1, 2], entries: [entry("a", nil, 0)], at: Date(timeIntervalSince1970: 2))
        _ = lib.save(name: "Double bis", displays: [2, 1], entries: [entry("a", nil, 0)], at: Date(timeIntervalSince1970: 3))
        for name in ["Solo", "Double", "Double bis"] { lib.setAutoRestore(true, named: name) }
        #expect(lib.autoRestoreMatch(for: [2, 1])?.name == "Double bis")
        #expect(lib.autoRestoreMatch(for: [1])?.name == "Solo")
        #expect(lib.autoRestoreMatch(for: [3]) == nil)
        #expect(lib.autoRestoreMatch(for: []) == nil)
    }

    @Test func autoRestoreCanBeSwitchedOffPerLayout() {
        var lib = NamedLayoutLibrary()
        _ = lib.save(name: "Solo", displays: [1], entries: [entry("a", nil, 0)], at: .distantPast)
        lib.setAutoRestore(true, named: "solo")
        #expect(lib.autoRestoreMatch(for: [1])?.name == "Solo")
        lib.setAutoRestore(false, named: "solo")
        #expect(lib.autoRestoreMatch(for: [1]) == nil)
        #expect(lib.layout(named: "Solo") != nil)
    }

    @Test func reconnectTriggersOnlyOnARealChangeOfTheDisplaySet() {
        var lib = NamedLayoutLibrary()
        _ = lib.save(name: "Double", displays: [1, 2], entries: [entry("a", nil, 0)], at: .distantPast)
        lib.setAutoRestore(true, named: "Double")
        #expect(lib.layoutToAutoRestore(previous: [1], current: [1, 2])?.name == "Double")
        #expect(lib.layoutToAutoRestore(previous: [1, 2], current: [1, 2]) == nil)
        #expect(lib.layoutToAutoRestore(previous: [1, 2], current: [1]) == nil)
        #expect(lib.layoutToAutoRestore(previous: nil, current: [1, 2])?.name == "Double")
    }

    @Test func jsonRoundTripAndGarbageIsEmptyLibrary() {
        var lib = NamedLayoutLibrary()
        _ = lib.save(name: "A", displays: [7, 3], entries: [entry("com.x", "Doc", 10)], at: Date(timeIntervalSince1970: 5))
        let json = lib.jsonString()
        #expect(NamedLayoutLibrary(jsonString: json) == lib)
        #expect(NamedLayoutLibrary(jsonString: "not json") == NamedLayoutLibrary())
        #expect(NamedLayoutLibrary(jsonString: "") == NamedLayoutLibrary())
        #expect(NamedLayoutLibrary(jsonString: nil) == NamedLayoutLibrary())
    }

    @Test func displayIDsAreStoredSortedAndUnique() {
        var lib = NamedLayoutLibrary()
        _ = lib.save(name: "A", displays: [9, 2, 9], entries: [entry("a", nil, 0)], at: .distantPast)
        #expect(lib.layout(named: "A")?.displayIDs == [2, 9])
    }

    // MARK: Restore plan

    @Test func planMatchesByAppThenTitleThenOrder() {
        let layout = NamedWindowLayout(name: "L", displayIDs: [1], savedAt: .distantPast, autoRestore: true, entries: [
            entry("safari", "Docs", 0), entry("safari", "Mail", 600), entry("term", nil, 1000)])
        let windows = [
            WindowLayoutLiveWindow(id: 10, bundleID: "safari", title: "Mail"),
            WindowLayoutLiveWindow(id: 11, bundleID: "safari", title: "Docs"),
            WindowLayoutLiveWindow(id: 12, bundleID: "term", title: "zsh"),
            WindowLayoutLiveWindow(id: 13, bundleID: "other", title: "x"),
        ]
        let visible = [CGRect(x: 0, y: 0, width: 2000, height: 1000)]
        let plan = WindowLayoutRestorePlanner.plan(layout: layout, windows: windows, visibleFrames: visible)
        #expect(plan.count == 3)
        #expect(plan.first { $0.windowID == 10 }?.frame.minX == 600)
        #expect(plan.first { $0.windowID == 11 }?.frame.minX == 0)
        #expect(plan.first { $0.windowID == 12 }?.frame.minX == 1000)
        #expect(plan.contains { $0.windowID == 13 } == false)
    }

    @Test func planUsesEachWindowOnceAndFallsBackToOrderOnTitleMiss() {
        let layout = NamedWindowLayout(name: "L", displayIDs: [1], savedAt: .distantPast, autoRestore: true, entries: [
            entry("a", "Old1", 0), entry("a", "Old2", 700)])
        let windows = [WindowLayoutLiveWindow(id: 1, bundleID: "a", title: "New1"),
                       WindowLayoutLiveWindow(id: 2, bundleID: "a", title: "New2"),
                       WindowLayoutLiveWindow(id: 3, bundleID: "a", title: "New3")]
        let plan = WindowLayoutRestorePlanner.plan(layout: layout, windows: windows,
                                                   visibleFrames: [CGRect(x: 0, y: 0, width: 2000, height: 1000)])
        #expect(plan.map(\.windowID) == [1, 2])
        #expect(Set(plan.map(\.windowID)).count == plan.count)
    }

    @Test func planClampsFramesOfAMissingDisplayIntoVisibleOnes() {
        let layout = NamedWindowLayout(name: "L", displayIDs: [1, 2], savedAt: .distantPast, autoRestore: true, entries: [
            WindowLayoutEntry(bundleID: "a", title: nil, frame: CGRect(x: 5000, y: 100, width: 500, height: 400))])
        let visible = [CGRect(x: 0, y: 0, width: 1440, height: 900)]
        let plan = WindowLayoutRestorePlanner.plan(layout: layout,
                                                   windows: [WindowLayoutLiveWindow(id: 1, bundleID: "a", title: nil)],
                                                   visibleFrames: visible)
        #expect(plan.count == 1)
        #expect(visible[0].contains(plan[0].frame))
    }
}

@Suite struct WindowLayoutExtrasPreferencesTests {
    private func suite() -> UserDefaults {
        let name = "wl-extras-\(UUID().uuidString)"
        let d = UserDefaults(suiteName: name)!
        d.removePersistentDomain(forName: name)
        return d
    }

    @Test func emptyStoreGivesDocumentedDefaults() {
        let d = suite()
        #expect(WindowLayoutExtrasPreferences.grid(d) == .standard)
        #expect(WindowLayoutExtrasPreferences.todoEdge(d) == .right)
        #expect(WindowLayoutExtrasPreferences.todoWidthFraction(d) == 0.25)
        #expect(WindowLayoutExtrasPreferences.autoRestoreEnabled(d) == false)
        #expect(WindowLayoutExtrasPreferences.library(d).layouts.isEmpty)
    }

    @Test func storedValuesAreSanitisedAndLibraryRoundTrips() {
        let d = suite()
        d.set(99, forKey: DefaultsKey.windowLayoutGridColumns)
        d.set("diagonal", forKey: DefaultsKey.windowLayoutTodoEdge)
        d.set(5.0, forKey: DefaultsKey.windowLayoutTodoWidthFraction)
        #expect(WindowLayoutExtrasPreferences.grid(d).columns == 24)
        #expect(WindowLayoutExtrasPreferences.todoEdge(d) == .right)
        #expect(WindowLayoutExtrasPreferences.todoWidthFraction(d) == 0.5)
        var lib = NamedLayoutLibrary()
        _ = lib.save(name: "A", displays: [1], entries: [WindowLayoutEntry(bundleID: "x", title: nil, frame: CGRect(x: 0, y: 0, width: 300, height: 300))], at: .distantPast)
        WindowLayoutExtrasPreferences.store(lib, d)
        #expect(WindowLayoutExtrasPreferences.library(d) == lib)
    }

    @Test func registeredDefaultsExist() {
        let keys = [DefaultsKey.windowLayoutGridColumns, DefaultsKey.windowLayoutGridRows,
                    DefaultsKey.windowLayoutTodoEdge, DefaultsKey.windowLayoutTodoWidthFraction,
                    DefaultsKey.windowLayoutNamedLayouts, DefaultsKey.windowLayoutNamedAutoRestore]
        for key in keys { #expect(Defaults.registeredDefaults[key] != nil, "\(key)") }
    }

    @Test func autoRestoreIsOptInByDefault() {
        #expect(Defaults.registeredDefaults[DefaultsKey.windowLayoutNamedAutoRestore] as? Bool == false)
        #expect(WindowLayoutExtrasPreferences.autoRestoreEnabled(suite()) == false)
    }

    @Test func corruptStoredLibraryIsNeverOverwritten() {
        let d = suite()
        d.set("{\"layouts\": [ truncated", forKey: DefaultsKey.windowLayoutNamedLayouts)
        let changed = WindowLayoutExtrasPreferences.updateLibrary(d) { lib in
            lib.save(name: "A", displays: [1], entries: [WindowLayoutEntry(bundleID: "x", title: nil, frame: CGRect(x: 0, y: 0, width: 300, height: 300))], at: .distantPast)
        }
        #expect(changed == false)
        #expect(d.string(forKey: DefaultsKey.windowLayoutNamedLayouts) == "{\"layouts\": [ truncated")
    }

    @Test func updateLibraryWritesWhenStoreIsEmptyOrValid() {
        let d = suite()
        let entry = WindowLayoutEntry(bundleID: "x", title: nil, frame: CGRect(x: 0, y: 0, width: 300, height: 300))
        #expect(WindowLayoutExtrasPreferences.updateLibrary(d) { $0.save(name: "A", displays: [1], entries: [entry], at: .distantPast) })
        #expect(WindowLayoutExtrasPreferences.updateLibrary(d) { $0.save(name: "B", displays: [1], entries: [entry], at: .distantPast) })
        #expect(WindowLayoutExtrasPreferences.library(d).layouts.count == 2)
        // A change that reports false writes nothing.
        let before = d.string(forKey: DefaultsKey.windowLayoutNamedLayouts)
        #expect(WindowLayoutExtrasPreferences.updateLibrary(d) { _ in false } == false)
        #expect(d.string(forKey: DefaultsKey.windowLayoutNamedLayouts) == before)
    }
}

// MARK: - Review fixes: acceptance, defaults, naming, door entries

struct WindowLayoutExtrasReviewTests {
    private let entry = WindowLayoutEntry(bundleID: "x", title: nil, frame: CGRect(x: 0, y: 0, width: 300, height: 300))

    private let screen = CGRect(x: 0, y: 40, width: 1440, height: 860)

    @Test func anchorFollowsTheScreenEdgesTheTargetTouches() {
        let tol: CGFloat = 2
        func action(_ r: CGRect) -> WindowLayoutAction {
            WindowLayoutExtras.placementAction(target: r, visibleFrame: screen, tolerance: tol)
        }
        #expect(action(CGRect(x: 1080, y: 40, width: 360, height: 860)) == .topRight)       // right Todo strip
        #expect(action(CGRect(x: 0, y: 40, width: 360, height: 860)) == .topLeft)
        #expect(action(CGRect(x: 600, y: 40, width: 240, height: 215)) == .bottomLeft)      // bottom row, middle
        #expect(action(CGRect(x: 1200, y: 40, width: 240, height: 215)) == .bottomRight)    // last col, bottom row
        #expect(action(CGRect(x: 1200, y: 685, width: 240, height: 215)) == .topRight)
        #expect(action(CGRect(x: 0, y: 40, width: 240, height: 215)) == .bottomLeft)
        #expect(action(CGRect(x: 400, y: 300, width: 240, height: 215)) == .topLeft)        // interior
        #expect(action(screen) == .topLeft)                                                  // whole screen
    }

    @Test func clampedWindowAtEveryEdgeIsAcceptedWithTheChosenAnchor() {
        let targets = [
            CGRect(x: 1080, y: 40, width: 360, height: 860),   // right edge
            CGRect(x: 600, y: 40, width: 240, height: 215),    // bottom edge
            CGRect(x: 1200, y: 40, width: 240, height: 215),   // bottom-right corner
            CGRect(x: 0, y: 685, width: 240, height: 215),
        ]
        for target in targets {
            let size = CGSize(width: max(target.width, 520), height: max(target.height, 400)) // app minimum
            let action = WindowLayoutExtras.placementAction(target: target, visibleFrame: screen, tolerance: 2)
            let placed = WindowLayoutGeometry.anchoredRect(for: action, targetRect: target, actualSize: size,
                                                           visibleFrame: screen)
            #expect(WindowLayoutGeometry.accepts(actualRect: placed, targetRect: target, action: action,
                                                 anchorTolerance: 36), "\(target) \(action)")
        }
        // The old fixed top-left anchor rejected the right-edge case.
        let strip = targets[0]
        let big = WindowLayoutGeometry.anchoredRect(for: .topRight, targetRect: strip,
                                                    actualSize: CGSize(width: 520, height: 860), visibleFrame: screen)
        #expect(WindowLayoutGeometry.accepts(actualRect: big, targetRect: strip, action: .topLeft,
                                             anchorTolerance: 36) == false)
    }

    @Test func newLayoutsDefaultToNoAutoRestoreAndReplacingKeepsTheChoice() {
        var lib = NamedLayoutLibrary()
        _ = lib.save(name: "A", displays: [1], entries: [entry], at: .distantPast)
        #expect(lib.layout(named: "A")?.autoRestore == false)
        lib.setAutoRestore(true, named: "A")
        _ = lib.save(name: "a", displays: [1], entries: [entry], at: Date())
        #expect(lib.layout(named: "A")?.autoRestore == true)
    }

    @Test func olderJSONWithoutOptionalFieldsStillDecodes() {
        let json = #"{"layouts":[{"name":"Old","displayIDs":[1],"entries":[{"bundleID":"x","frame":[[0,0],[300,300]]}]}]}"#
        let lib = NamedLayoutLibrary(jsonString: json)
        #expect(lib.layouts.count == 1)
        #expect(lib.layouts[0].autoRestore == false)
        #expect(lib.layouts[0].entries[0].titleHash == nil)
    }

    @Test func autoNameIsUniqueAmongExisting() {
        let date = Date(timeIntervalSince1970: 1_800_000_000)
        let first = WindowLayoutNaming.autoName(date: date, existing: [])
        #expect(first.hasPrefix("Disposition "))
        let second = WindowLayoutNaming.autoName(date: date, existing: [first.uppercased()])
        #expect(second != first)
        #expect(second.hasPrefix(first))
    }

    @Test func todoToggleRecognisesAParkedWindowEvenWhenClampedWider() {
        let strip = CGRect(x: 1080, y: 40, width: 360, height: 860)
        func parked(_ r: CGRect) -> Bool {
            WindowLayoutExtras.isParked(current: r, target: strip, visibleFrame: screen, tolerance: 2,
                                        anchorTolerance: 36)
        }
        #expect(parked(strip.offsetBy(dx: 3, dy: -2)))
        #expect(parked(CGRect(x: 920, y: 40, width: 520, height: 860)))          // clamped wider, right-anchored
        #expect(parked(CGRect(x: 0, y: 40, width: 700, height: 860)) == false)   // elsewhere
        #expect(parked(screen) == false)                                          // maximized is not the strip
    }

    @Test func titlesAreStoredAsHashesOnly() {
        var lib = NamedLayoutLibrary()
        let e = WindowLayoutEntry(bundleID: "mail", title: "Re: salaire de Jean Dupont",
                                  frame: CGRect(x: 0, y: 0, width: 300, height: 300))
        _ = lib.save(name: "A", displays: [1], entries: [e], at: .distantPast)
        let json = lib.jsonString()
        #expect(json.contains("Dupont") == false)
        #expect(json.contains("salaire") == false)
        let hash = WindowLayoutEntry.titleHash("Re: salaire de Jean Dupont")
        #expect(hash?.count == 16)
        #expect(hash == WindowLayoutEntry.titleHash("Re: salaire de Jean Dupont"))
        #expect(hash != WindowLayoutEntry.titleHash("Autre"))
        #expect(WindowLayoutEntry.titleHash(nil) == nil && WindowLayoutEntry.titleHash("") == nil)
        #expect(NamedLayoutLibrary(jsonString: json).layouts[0].entries[0].titleHash == hash)
    }

    @Test func legacyClearTitleIsIgnoredOnDecode() {
        let json = #"{"layouts":[{"name":"Old","displayIDs":[1],"entries":[{"bundleID":"x","title":"Secret","frame":[[0,0],[300,300]]}]}]}"#
        let lib = NamedLayoutLibrary(jsonString: json)
        #expect(lib.layouts[0].entries[0].titleHash == nil)
        #expect(lib.jsonString().contains("Secret") == false)
    }

    @Test func plannerMatchesTitlesByHash() {
        let layout = NamedWindowLayout(name: "L", displayIDs: [1], savedAt: .distantPast, autoRestore: false, entries: [
            WindowLayoutEntry(bundleID: "a", title: "Second", frame: CGRect(x: 700, y: 100, width: 300, height: 300)),
            WindowLayoutEntry(bundleID: "a", title: "First", frame: CGRect(x: 0, y: 100, width: 300, height: 300))])
        let windows = [WindowLayoutLiveWindow(id: 1, bundleID: "a", title: "First"),
                       WindowLayoutLiveWindow(id: 2, bundleID: "a", title: "Second")]
        let plan = WindowLayoutRestorePlanner.plan(layout: layout, windows: windows,
                                                   visibleFrames: [CGRect(x: 0, y: 0, width: 2000, height: 1000)])
        #expect(plan.first { $0.windowID == 2 }?.frame.minX == 700)
        #expect(plan.first { $0.windowID == 1 }?.frame.minX == 0)
    }

    // MARK: Door entries

    private final class Spy {
        var calls: [String] = []
    }

    private func entries(library: NamedLayoutLibrary = NamedLayoutLibrary(), autoRestore: Bool = false,
                         language: AppLanguage = .fr, spy: Spy) -> [CommandBarEntry] {
        WindowLayoutExtrasEntries.build(
            library: library, grid: .standard, autoRestore: autoRestore, language: language,
            areaTitle: "Disposition", trouble: nil,
            now: { Date(timeIntervalSince1970: 1_800_000_000) },
            actions: WindowLayoutExtrasActions(
                grid: { spy.calls.append("grid \($0.first.column),\($0.first.row)-\($0.last.column),\($0.last.row)") },
                todo: { spy.calls.append("todo") },
                save: { spy.calls.append("save \($0)") },
                restore: { spy.calls.append("restore \($0)") },
                delete: { spy.calls.append("delete \($0)") },
                setAutoRestore: { spy.calls.append("auto \($0)") }))
    }

    @Test func gridRowsCoverCellsColumnsAndRows() {
        let spy = Spy()
        let all = entries(spy: spy)
        #expect(all.filter { $0.id.hasPrefix("action.layout.grid.cell.") }.count == 24)
        #expect(all.filter { $0.id.hasPrefix("action.layout.grid.col.") }.count == 6)
        #expect(all.filter { $0.id.hasPrefix("action.layout.grid.row.") }.count == 4)
        #expect(Set(all.map(\.id)).count == all.count)
        all.first { $0.id == "action.layout.grid.cell.2.1" }!.run(nil)
        all.first { $0.id == "action.layout.grid.col.5" }!.run(nil)
        all.first { $0.id == "action.layout.grid.row.3" }!.run(nil)
        #expect(spy.calls == ["grid 2,1-2,1", "grid 5,0-5,3", "grid 0,3-5,3"])
    }

    @Test func todoSaveAndAutoRestoreRowsHaveFrenchLabels() {
        let spy = Spy()
        let all = entries(autoRestore: true, spy: spy)
        let todo = all.first { $0.id == "action.layout.todo" }!
        #expect(todo.title == "Mode Todo")
        todo.run(nil)
        let save = all.first { $0.id == "action.layout.save" }!
        #expect(save.title == "Enregistrer la disposition")
        save.run(nil)
        let auto = all.first { $0.id == "action.layout.autoRestore" }!
        #expect(auto.isActive)
        #expect(auto.title.contains("Restaurer automatiquement"))
        auto.run(nil)
        #expect(spy.calls.count == 3)
        #expect(spy.calls[0] == "todo")
        #expect(spy.calls[1].hasPrefix("save Disposition "))
        #expect(spy.calls[2] == "auto false")
    }

    @Test func savedLayoutsGetRestoreAndConfirmedDeleteRows() {
        var lib = NamedLayoutLibrary()
        _ = lib.save(name: "Bureau", displays: [1], entries: [entry], at: .distantPast)
        let spy = Spy()
        let all = entries(library: lib, spy: spy)
        let restore = all.first { $0.id == "action.layout.restore.bureau" }!
        #expect(restore.title == "Restaurer la disposition « Bureau »")
        restore.run(nil)
        let del = all.first { $0.id == "action.layout.delete.bureau" }!
        #expect(del.confirmationPrompt != nil)
        del.run(nil)
        #expect(spy.calls == ["restore Bureau", "delete Bureau"])
    }

    @Test func noRestoreRowsWithoutSavedLayouts() {
        let all = entries(spy: Spy())
        #expect(all.contains { $0.id.hasPrefix("action.layout.restore.") } == false)
        #expect(all.contains { $0.id.hasPrefix("action.layout.delete.") } == false)
    }

    @Test func globalAutoRestoreSwitchAppliesToEveryLayout() {
        var lib = NamedLayoutLibrary()
        _ = lib.save(name: "A", displays: [1], entries: [entry], at: .distantPast)
        _ = lib.save(name: "B", displays: [2], entries: [entry], at: .distantPast)
        lib.setAutoRestoreForAll(true)
        let allOn = lib.layouts.allSatisfy { $0.autoRestore }
        #expect(allOn)
        lib.setAutoRestoreForAll(false)
        let anyOn = lib.layouts.contains { $0.autoRestore }
        #expect(anyOn == false)
    }
}
