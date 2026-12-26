import Testing
@testable import IslandKit

/// When the pointer leaves, the island closes, except while the search holds it open with the keyboard.
@Suite struct IslandHoldPolicyTests {
    @Test func leavingClosesUnlessSomeoneTypesInAPageThatHolds() {
        #expect(IslandHoldPolicy.closesOnPointerExit(held: false, hasKeyboard: false))
        #expect(IslandHoldPolicy.closesOnPointerExit(held: false, hasKeyboard: true))
        #expect(IslandHoldPolicy.closesOnPointerExit(held: true, hasKeyboard: false))
        #expect(!IslandHoldPolicy.closesOnPointerExit(held: true, hasKeyboard: true))
    }

    @Test func losingTheKeyboardClosesOnlyWhenThePointerIsAway() {
        #expect(IslandHoldPolicy.closesOnKeyboardLoss(isOpen: true, pointerInside: false))
        #expect(!IslandHoldPolicy.closesOnKeyboardLoss(isOpen: true, pointerInside: true))
        #expect(!IslandHoldPolicy.closesOnKeyboardLoss(isOpen: false, pointerInside: false))
    }
}
