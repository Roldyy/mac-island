// SPDX-License-Identifier: GPL-3.0-or-later
// Window Layout extras: grid picker, Todo strip and named layouts. Pure logic only: no AX, no NSScreen, no
// UserDefaults. Rects are AppKit rects (origin bottom-left, y up) like `WindowLayoutGeometry`; the service does the
// AX conversion and the window moves.

import CoreGraphics
import CryptoKit
import Foundation

// MARK: - Grid picker

/// Columns x rows of the picker. Default 6 x 4; each side is clamped to 1...24.
struct WindowGridSpec: Equatable {
    static let range = 1...24
    static let standard = WindowGridSpec(columns: 6, rows: 4)

    let columns: Int
    let rows: Int

    init(columns: Int, rows: Int) {
        self.columns = min(max(columns, Self.range.lowerBound), Self.range.upperBound)
        self.rows = min(max(rows, Self.range.lowerBound), Self.range.upperBound)
    }
}

/// One cell; row 0 is the TOP row.
struct WindowGridCell: Equatable, Hashable {
    var column: Int
    var row: Int
}

/// A rectangular range of cells between two corners, in any order.
struct WindowGridSelection: Equatable {
    var first: WindowGridCell
    var last: WindowGridCell
}

enum WindowGridGeometry {
    /// The frame covered by the selection inside `visibleFrame`. Outer sides are inset by `screenGap`, sides shared
    /// with a neighbouring cell by half of `windowGap`, so two adjacent placements end `windowGap` apart. Edges are
    /// rounded on the grid lines, so tiles never overlap and never leave a hole.
    static func rect(for selection: WindowGridSelection, grid: WindowGridSpec, visibleFrame: CGRect,
                     windowGap: CGFloat = 0, screenGap: CGFloat = 0) -> CGRect {
        func clamp(_ value: Int, _ count: Int) -> Int { min(max(value, 0), count - 1) }
        let c0 = clamp(min(selection.first.column, selection.last.column), grid.columns)
        let c1 = clamp(max(selection.first.column, selection.last.column), grid.columns)
        let r0 = clamp(min(selection.first.row, selection.last.row), grid.rows)
        let r1 = clamp(max(selection.first.row, selection.last.row), grid.rows)

        func line(_ index: Int, _ count: Int, _ extent: CGFloat) -> CGFloat {
            (extent * CGFloat(index) / CGFloat(count)).rounded()
        }
        let left = visibleFrame.minX + line(c0, grid.columns, visibleFrame.width)
        let right = visibleFrame.minX + line(c1 + 1, grid.columns, visibleFrame.width)
        let top = visibleFrame.maxY - line(r0, grid.rows, visibleFrame.height)
        let bottom = visibleFrame.maxY - line(r1 + 1, grid.rows, visibleFrame.height)

        let inner = max(windowGap, 0) / 2
        let outer = max(screenGap, 0)
        let l = left + (c0 == 0 ? outer : inner)
        let r = right - (c1 == grid.columns - 1 ? outer : inner)
        let b = bottom + (r1 == grid.rows - 1 ? outer : inner)
        let t = top - (r0 == 0 ? outer : inner)
        return CGRect(x: l, y: b, width: max(r - l, 1), height: max(t - b, 1))
    }

    /// The cell under an AppKit point; a point outside the frame lands on the nearest border cell.
    static func cell(at point: CGPoint, grid: WindowGridSpec, visibleFrame: CGRect) -> WindowGridCell {
        guard visibleFrame.width > 0, visibleFrame.height > 0 else { return WindowGridCell(column: 0, row: 0) }
        let fx = (point.x - visibleFrame.minX) / visibleFrame.width
        let fy = (visibleFrame.maxY - point.y) / visibleFrame.height
        func index(_ fraction: CGFloat, _ count: Int) -> Int {
            guard fraction.isFinite else { return 0 }
            return min(max(Int((fraction * CGFloat(count)).rounded(.down)), 0), count - 1)
        }
        return WindowGridCell(column: index(fx, grid.columns), row: index(fy, grid.rows))
    }
}

// MARK: - Todo mode

enum WindowTodoEdge: String, Equatable, CaseIterable {
    case left, right
}

enum WindowTodoGeometry {
    static let minFraction: CGFloat = 0.1
    static let maxFraction: CGFloat = 0.5
    static let defaultFraction: CGFloat = 0.25
    /// A strip narrower than this is not usable, so a small screen gets it widened (never past half the screen).
    static let minimumStripWidth: CGFloat = 200

    static func clampedFraction(_ value: Double) -> CGFloat {
        guard value.isFinite else { return defaultFraction }
        return min(max(CGFloat(value), minFraction), maxFraction)
    }

    static func stripWidth(widthFraction: Double, visibleFrame: CGRect) -> CGFloat {
        let wanted = (visibleFrame.width * clampedFraction(widthFraction)).rounded()
        let floor = min(minimumStripWidth, visibleFrame.width / 2)
        return min(max(wanted, floor), visibleFrame.width / 2)
    }

    /// The narrow full-height strip on one edge, inset by `screenGap` on the three sides that touch the screen.
    static func stripRect(edge: WindowTodoEdge, widthFraction: Double, visibleFrame: CGRect,
                          screenGap: CGFloat = 0) -> CGRect {
        let width = stripWidth(widthFraction: widthFraction, visibleFrame: visibleFrame)
        let gap = max(screenGap, 0)
        let x = edge == .left ? visibleFrame.minX + gap : visibleFrame.maxX - gap - width
        return CGRect(x: x, y: visibleFrame.minY + gap, width: width,
                      height: max(visibleFrame.height - 2 * gap, 1))
    }

    /// What is left for every other window: the visible frame minus the strip.
    static func remainingRect(edge: WindowTodoEdge, widthFraction: Double, visibleFrame: CGRect) -> CGRect {
        let width = stripWidth(widthFraction: widthFraction, visibleFrame: visibleFrame)
        let x = edge == .left ? visibleFrame.minX + width : visibleFrame.minX
        return CGRect(x: x, y: visibleFrame.minY, width: visibleFrame.width - width, height: visibleFrame.height)
    }
}

// MARK: - Named layouts

struct WindowLayoutEntry: Codable, Equatable {
    var bundleID: String
    /// A short hash of the window title, used only to pair a saved entry with a live window. The title itself is
    /// never stored: a mail subject or a document name must not sit in clear text in the preferences.
    var titleHash: String?
    var frame: CGRect

    init(bundleID: String, titleHash: String?, frame: CGRect) {
        self.bundleID = bundleID
        self.titleHash = titleHash
        self.frame = frame
    }

    init(bundleID: String, title: String?, frame: CGRect) {
        self.init(bundleID: bundleID, titleHash: Self.titleHash(title), frame: frame)
    }

    /// First 8 bytes of SHA-256 as 16 hex characters; nil for a missing or empty title.
    static func titleHash(_ title: String?) -> String? {
        guard let title, !title.isEmpty else { return nil }
        return SHA256.hash(data: Data(title.utf8)).prefix(8).map { String(format: "%02x", $0) }.joined()
    }

    // An older shape stored a clear `title`; it is not a key here, so decoding drops it and the next save
    // rewrites the entry without it. A missing hash simply never matches by title.
    private enum CodingKeys: String, CodingKey { case bundleID, titleHash, frame }
}

struct NamedWindowLayout: Codable, Equatable {
    var name: String
    /// Sorted, unique `CGDirectDisplayID`s of the screens connected when the layout was saved.
    var displayIDs: [UInt32]
    var savedAt: Date
    /// Opt-in: a layout never moves windows by itself until the person turns this on.
    var autoRestore: Bool
    var entries: [WindowLayoutEntry]

    init(name: String, displayIDs: [UInt32], savedAt: Date, autoRestore: Bool, entries: [WindowLayoutEntry]) {
        self.name = name
        self.displayIDs = displayIDs
        self.savedAt = savedAt
        self.autoRestore = autoRestore
        self.entries = entries
    }

    /// Only the name and the entries are core; a field a later version adds or an older one lacks falls back.
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        name = try c.decode(String.self, forKey: .name)
        entries = try c.decode([WindowLayoutEntry].self, forKey: .entries)
        displayIDs = try c.decodeIfPresent([UInt32].self, forKey: .displayIDs) ?? []
        savedAt = try c.decodeIfPresent(Date.self, forKey: .savedAt) ?? Date(timeIntervalSince1970: 0)
        autoRestore = try c.decodeIfPresent(Bool.self, forKey: .autoRestore) ?? false
    }
}

struct NamedLayoutLibrary: Codable, Equatable {
    static let maxLayouts = 20
    static let maxEntries = 64
    static let maxNameLength = 60

    private(set) var layouts: [NamedWindowLayout] = []

    init() {}

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        layouts = try c.decodeIfPresent([NamedWindowLayout].self, forKey: .layouts) ?? []
    }

    /// Reading is lenient: a missing or undecodable string is an empty library.
    init(jsonString: String?) {
        self = Self.decode(jsonString) ?? NamedLayoutLibrary()
    }

    /// nil when the string is non-empty and does not decode: the caller must then leave the stored text alone.
    static func decode(_ jsonString: String?) -> NamedLayoutLibrary? {
        guard let text = jsonString, !text.isEmpty else { return NamedLayoutLibrary() }
        guard let data = text.data(using: .utf8),
              let decoded = try? JSONDecoder().decode(NamedLayoutLibrary.self, from: data) else { return nil }
        return decoded
    }

    func jsonString() -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        guard let data = try? encoder.encode(self) else { return "" }
        return String(data: data, encoding: .utf8) ?? ""
    }

    private static func key(_ name: String) -> String {
        name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }

    func layout(named name: String) -> NamedWindowLayout? {
        let k = Self.key(name)
        return layouts.first { Self.key($0.name) == k }
    }

    /// Saves (or replaces, case-insensitively) a layout. False when the name is blank or there is nothing to save.
    @discardableResult
    mutating func save(name: String, displays: [UInt32], entries: [WindowLayoutEntry], at date: Date) -> Bool {
        let trimmed = String(name.trimmingCharacters(in: .whitespacesAndNewlines).prefix(Self.maxNameLength))
        guard !trimmed.isEmpty, !entries.isEmpty else { return false }
        let k = Self.key(trimmed)
        let previousAuto = layouts.first { Self.key($0.name) == k }?.autoRestore ?? false
        layouts.removeAll { Self.key($0.name) == k }
        layouts.append(NamedWindowLayout(name: trimmed, displayIDs: Array(Set(displays)).sorted(), savedAt: date,
                                         autoRestore: previousAuto,
                                         entries: Array(entries.prefix(Self.maxEntries))))
        while layouts.count > Self.maxLayouts,
              let oldest = layouts.indices.min(by: { layouts[$0].savedAt < layouts[$1].savedAt }) {
            layouts.remove(at: oldest)
        }
        return true
    }

    mutating func remove(named name: String) {
        let k = Self.key(name)
        layouts.removeAll { Self.key($0.name) == k }
    }

    mutating func setAutoRestore(_ on: Bool, named name: String) {
        let k = Self.key(name)
        guard let i = layouts.firstIndex(where: { Self.key($0.name) == k }) else { return }
        layouts[i].autoRestore = on
    }

    mutating func setAutoRestoreForAll(_ on: Bool) {
        for i in layouts.indices { layouts[i].autoRestore = on }
    }

    /// The newest auto-restore layout saved for exactly this set of displays.
    func autoRestoreMatch(for displays: Set<UInt32>) -> NamedWindowLayout? {
        guard !displays.isEmpty else { return nil }
        return layouts.filter { $0.autoRestore && Set($0.displayIDs) == displays }
            .max { $0.savedAt < $1.savedAt }
    }

    /// The layout to restore after a display change: only when the set really changed to a new one that has a match.
    func layoutToAutoRestore(previous: Set<UInt32>?, current: Set<UInt32>) -> NamedWindowLayout? {
        guard previous != current else { return nil }
        return autoRestoreMatch(for: current)
    }
}

// MARK: - Restore plan

struct WindowLayoutLiveWindow: Equatable {
    var id: Int
    var bundleID: String
    var title: String?
}

struct WindowLayoutRestoreStep: Equatable {
    var windowID: Int
    var frame: CGRect
}

enum WindowLayoutRestorePlanner {
    /// Pairs every saved entry with one live window of the same app (title match first, then saved order), each
    /// window used once, and clamps the target onto the visible frames that exist now.
    static func plan(layout: NamedWindowLayout, windows: [WindowLayoutLiveWindow],
                     visibleFrames: [CGRect]) -> [WindowLayoutRestoreStep] {
        var used = Set<Int>()
        var assigned: [Int: Int] = [:] // entry index -> window id
        for (i, entry) in layout.entries.enumerated() {
            guard let hash = entry.titleHash,
                  let w = windows.first(where: { !used.contains($0.id) && $0.bundleID == entry.bundleID
                    && WindowLayoutEntry.titleHash($0.title) == hash })
            else { continue }
            used.insert(w.id)
            assigned[i] = w.id
        }
        for (i, entry) in layout.entries.enumerated() where assigned[i] == nil {
            guard let w = windows.first(where: { !used.contains($0.id) && $0.bundleID == entry.bundleID }) else { continue }
            used.insert(w.id)
            assigned[i] = w.id
        }
        return layout.entries.indices.compactMap { i in
            guard let id = assigned[i] else { return nil }
            return WindowLayoutRestoreStep(
                windowID: id,
                frame: WindowLayoutVisibility.clamped(layout.entries[i].frame, toVisibleFrames: visibleFrames))
        }
    }
}

// MARK: - Preferences

/// Reads the extras' settings with the same sanitising as the pure types; the defaults store is injectable.
enum WindowLayoutExtrasPreferences {
    static func grid(_ defaults: UserDefaults = PortHost.defaults) -> WindowGridSpec {
        WindowGridSpec(
            columns: defaults.object(forKey: DefaultsKey.windowLayoutGridColumns) as? Int ?? WindowGridSpec.standard.columns,
            rows: defaults.object(forKey: DefaultsKey.windowLayoutGridRows) as? Int ?? WindowGridSpec.standard.rows)
    }

    static func todoEdge(_ defaults: UserDefaults = PortHost.defaults) -> WindowTodoEdge {
        defaults.string(forKey: DefaultsKey.windowLayoutTodoEdge).flatMap(WindowTodoEdge.init(rawValue:)) ?? .right
    }

    static func todoWidthFraction(_ defaults: UserDefaults = PortHost.defaults) -> Double {
        Double(WindowTodoGeometry.clampedFraction(
            defaults.object(forKey: DefaultsKey.windowLayoutTodoWidthFraction) as? Double
                ?? Double(WindowTodoGeometry.defaultFraction)))
    }

    static func library(_ defaults: UserDefaults = PortHost.defaults) -> NamedLayoutLibrary {
        NamedLayoutLibrary(jsonString: defaults.string(forKey: DefaultsKey.windowLayoutNamedLayouts))
    }

    static func store(_ library: NamedLayoutLibrary, _ defaults: UserDefaults = PortHost.defaults) {
        defaults.set(library.jsonString(), forKey: DefaultsKey.windowLayoutNamedLayouts)
    }

    /// Read-modify-write that never replaces a stored text it cannot decode (a truncated write, a newer app
    /// version): false and nothing written then, and also when `change` returns false.
    @discardableResult
    static func updateLibrary(_ defaults: UserDefaults = PortHost.defaults,
                              _ change: (inout NamedLayoutLibrary) -> Bool) -> Bool {
        guard var library = NamedLayoutLibrary.decode(defaults.string(forKey: DefaultsKey.windowLayoutNamedLayouts))
        else { return false }
        guard change(&library) else { return false }
        store(library, defaults)
        return true
    }

    static func autoRestoreEnabled(_ defaults: UserDefaults = PortHost.defaults) -> Bool {
        defaults.object(forKey: DefaultsKey.windowLayoutNamedAutoRestore) as? Bool ?? false
    }
}

// MARK: - Placement, naming

enum WindowLayoutExtras {
    /// The anchor (and so the acceptance rule) of a grid, Todo or named placement, chosen from the screen edges the
    /// target touches: an app that refuses to go smaller than its minimum size grows away from the screen edge, not
    /// off it, and is accepted (like the corner shortcuts) instead of being judged a failure. Interior targets and
    /// targets spanning both sides of an axis anchor left / top.
    static func placementAction(target: CGRect, visibleFrame: CGRect, tolerance: CGFloat) -> WindowLayoutAction {
        let left = target.minX <= visibleFrame.minX + tolerance
        let right = target.maxX >= visibleFrame.maxX - tolerance
        let bottom = target.minY <= visibleFrame.minY + tolerance
        let top = target.maxY >= visibleFrame.maxY - tolerance
        let useRight = right && !left
        let useBottom = bottom && !top
        switch (useRight, useBottom) {
        case (false, false): return .topLeft
        case (true, false): return .topRight
        case (false, true): return .bottomLeft
        case (true, true): return .bottomRight
        }
    }

    /// True when a window already sits on `target`, judged by the same acceptance as the placement (so a window an
    /// app clamped wider than the strip still counts), but never a window covering most of the screen.
    static func isParked(current: CGRect, target: CGRect, visibleFrame: CGRect, tolerance: CGFloat,
                         anchorTolerance: CGFloat) -> Bool {
        guard current.width < visibleFrame.width * 0.8 || target.width >= visibleFrame.width * 0.8 else { return false }
        let action = placementAction(target: target, visibleFrame: visibleFrame, tolerance: tolerance)
        return WindowLayoutGeometry.accepts(actualRect: current, targetRect: target, action: action,
                                            anchorTolerance: anchorTolerance)
    }
}

enum WindowLayoutNaming {
    /// "Disposition 27/11 14:05"; a clash with an existing name (case-insensitive) gets " 2", " 3"...
    static func autoName(date: Date, existing: [String]) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "dd/MM HH:mm"
        let base = "Disposition " + formatter.string(from: date)
        let taken = Set(existing.map { $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() })
        guard taken.contains(base.lowercased()) else { return base }
        var n = 2
        while taken.contains("\(base) \(n)".lowercased()) { n += 1 }
        return "\(base) \(n)"
    }
}
