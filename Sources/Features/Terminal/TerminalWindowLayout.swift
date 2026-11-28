import CoreGraphics
import Foundation

/// What a terminal window needs to be created: a new one, or one reopened from the saved layout.
struct TerminalWindowRequest: Equatable {
    var id: UUID
    var frame: CGRect
    var directory: String
    var pinned: Bool
}

/// One window as it is written to the defaults. Only the layout is kept: the shells do not survive a relaunch,
/// so a reopened window starts a new shell in the saved folder.
struct SavedTerminalWindow: Codable, Equatable {
    var id: UUID
    var x: Double
    var y: Double
    var width: Double
    var height: Double
    var directory: String
    var pinned: Bool

    init(id: UUID, frame: CGRect, directory: String, pinned: Bool) {
        self.id = id
        x = frame.origin.x
        y = frame.origin.y
        width = frame.size.width
        height = frame.size.height
        self.directory = directory
        self.pinned = pinned
    }

    var frame: CGRect { CGRect(x: x, y: y, width: width, height: height) }
}

/// Reads and writes the saved layout. A missing or unreadable value is an empty layout, never an error.
struct TerminalLayoutStore {
    static let layoutKey = "terminalWindowLayout"
    static let reopenKey = "terminalReopenWindows"

    let defaults: UserDefaults

    /// Whether the windows come back at launch. On unless the user turned it off.
    var reopenEnabled: Bool {
        get { (defaults.object(forKey: Self.reopenKey) as? Bool) ?? true }
        nonmutating set { defaults.set(newValue, forKey: Self.reopenKey) }
    }

    func load() -> [SavedTerminalWindow] {
        guard let data = defaults.data(forKey: Self.layoutKey),
              let list = try? JSONDecoder().decode([SavedTerminalWindow].self, from: data)
        else { return [] }
        return list
    }

    /// An empty list clears the saved layout.
    func save(_ list: [SavedTerminalWindow]) {
        guard !list.isEmpty, let data = try? JSONEncoder().encode(list) else {
            defaults.removeObject(forKey: Self.layoutKey)
            return
        }
        defaults.set(data, forKey: Self.layoutKey)
    }
}

/// Keeps a window on a screen that exists now: a layout saved with the lid closed on an external display must
/// not reopen off screen once that display is gone.
enum TerminalWindowFrame {
    static let defaultSize = CGSize(width: 720, height: 420)
    static let minimumSize = CGSize(width: 320, height: 180)
    /// How much of a window must overlap a screen for the window to count as being on it.
    private static let minimumOverlap = CGSize(width: 80, height: 40)

    /// `visibleScreens` are the screens' visible frames. With none, the frame is returned as it is.
    static func clamped(_ frame: CGRect, visibleScreens: [CGRect]) -> CGRect {
        guard let first = visibleScreens.first else { return frame }
        let wanted = CGSize(
            width: max(frame.width, minimumSize.width), height: max(frame.height, minimumSize.height))

        let onScreen = visibleScreens
            .map { (screen: $0, overlap: $0.intersection(frame)) }
            .filter { !$0.overlap.isNull && $0.overlap.width >= minimumOverlap.width && $0.overlap.height >= minimumOverlap.height }
            .max { $0.overlap.width * $0.overlap.height < $1.overlap.width * $1.overlap.height }

        guard let target = onScreen?.screen else {
            let size = fit(wanted, in: first)
            return CGRect(
                x: first.midX - size.width / 2, y: first.midY - size.height / 2,
                width: size.width, height: size.height)
        }
        let size = fit(wanted, in: target)
        let x = min(max(frame.origin.x, target.minX), target.maxX - size.width)
        let y = min(max(frame.origin.y, target.minY), target.maxY - size.height)
        return CGRect(x: x, y: y, width: size.width, height: size.height)
    }

    private static func fit(_ size: CGSize, in screen: CGRect) -> CGSize {
        CGSize(width: min(size.width, screen.width), height: min(size.height, screen.height))
    }
}
