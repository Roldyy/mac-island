/// When the open island may close by itself. Hover opens it, so leaving closes it; the search page is the exception:
/// results are read while typing, with the pointer anywhere, so it holds the island as long as it has the keyboard.
enum IslandHoldPolicy {
    static func closesOnPointerExit(held: Bool, hasKeyboard: Bool) -> Bool { !(held && hasKeyboard) }

    /// The keyboard went to another window: nothing holds the island any more, only the pointer can.
    static func closesOnKeyboardLoss(isOpen: Bool, pointerInside: Bool) -> Bool { isOpen && !pointerInside }
}
