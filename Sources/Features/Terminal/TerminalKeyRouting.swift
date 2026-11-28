import AppKit

/// What a key equivalent does inside the terminal. The island has no main menu, so none of these
/// shortcuts reaches the terminal through a menu item: the view routes them itself.
enum TerminalKeyAction: Equatable {
    case copy
    case paste
    case selectAll
    case clear
    case fontLarger
    case fontSmaller
    case fontReset
    /// Command-C with nothing selected: the terminal convention, the foreground program gets ^C.
    case interrupt
    // Terminal tabs of the island. The view only reports them: `TerminalTabs` acts.
    case newTab
    case closeTab
    case nextTab
    case previousTab
    /// 1-based, as the keys are numbered.
    case selectTab(Int)
}

enum TerminalKeyRouting {
    /// Whether holding the key may repeat the action. Opening and closing a tab must not: the first press of a
    /// close only asks (a program is running), and a held key would turn the second, repeated event into the
    /// confirmation. Everything else may repeat (holding the arrows cycles through the tabs).
    static func allowsRepeat(_ action: TerminalKeyAction) -> Bool {
        switch action {
        case .newTab, .closeTab: return false
        default: return true
        }
    }

    /// Physical keys of the number row, 1 to 9 (`kVK_ANSI_1` ...). Tabs are picked by position, not by the
    /// character: on an AZERTY keyboard the 1 key types "&", and the digit needs Shift.
    static let digitKeyCodes: [UInt16] = [18, 19, 20, 21, 23, 22, 26, 28, 25]

    /// Pure routing table. `key` is `charactersIgnoringModifiers`, `keyCode` the physical key. Nil means "not
    /// ours": the event goes on (command-Q and the like must never be swallowed). Only a bare command modifier
    /// counts, apart from shift on the plus key (how most layouts type it) and command-option with an arrow
    /// (previous / next tab, the same on every layout).
    static func action(
        modifiers: NSEvent.ModifierFlags, key: String?, hasSelection: Bool, keyCode: UInt16? = nil
    ) -> TerminalKeyAction? {
        let flags = modifiers.intersection(.deviceIndependentFlagsMask)
            .subtracting([.capsLock, .numericPad, .function])
        guard let key = key?.lowercased(), key.count == 1 else { return nil }
        if flags == [.command, .option] {
            switch key {
            case "\u{F702}": return .previousTab  // left arrow
            case "\u{F703}": return .nextTab  // right arrow
            default: return nil
            }
        }
        let plusKey = key == "+" || key == "="
        guard flags == .command || (plusKey && flags == [.command, .shift]) else { return nil }
        if flags == .command, let keyCode, let index = digitKeyCodes.firstIndex(of: keyCode) {
            return .selectTab(index + 1)
        }
        switch key {
        case "c": return hasSelection ? .copy : .interrupt
        case "v": return .paste
        case "a": return .selectAll
        case "k": return .clear
        case "+", "=": return .fontLarger
        case "-": return .fontSmaller
        case "0": return .fontReset
        case "t": return .newTab
        case "w": return .closeTab
        case "[": return .previousTab
        case "]": return .nextTab
        default: return nil
        }
    }
}
