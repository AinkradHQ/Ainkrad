import SwiftUI
import Testing

@testable import AinkradUI

@MainActor
struct ControlTests {
    @Test(arguments: [(1, -1, 1), (8, 1, 8), (7, 5, 8), (3, -5, 1), (4, 1, 5)])
    func stepperClampsToItsRange(value: Int, delta: Int, moved: Int) {
        #expect(CoreNumberStepper.moved(value, by: delta, in: 1...8) == moved)
    }

    @Test func switchFlipsItsBinding() {
        var on = false
        let sw = CoreSwitch("Allow", isOn: Binding(get: { on }, set: { on = $0 }))
        sw.flip()
        #expect(on)
        sw.flip()
        #expect(!on)
    }

    @Test func switchKnobLandsOnTheSideItIsLetGoOn() {
        let track = SwitchTrack.Size.regular
        #expect(track.knobX(isOn: false, drag: -50) == track.pad && track.knobX(isOn: true, drag: 50) == track.maxX)
        #expect(track.landsOn(isOn: false, drag: 15) && !track.landsOn(isOn: false, drag: 5))
        #expect(!track.landsOn(isOn: true, drag: -15) && track.landsOn(isOn: true, drag: -5))
        #expect(SwitchTrack.Size.small.maxX == 14, "the tile's knob ends where its trailing padding did")
    }

    /// A click never makes buttons look focused: the focus look needs keyboard navigation (Ahmed, 2026-11-16).
    @Test(arguments: [false, true])
    func focusLookFollowsTheKeyboard(was: Bool) {
        #expect(CoreInputMode.navigating(after: .navigationKey, was: was))
        #expect(!CoreInputMode.navigating(after: .click, was: was))
        #expect(CoreInputMode.navigating(after: .otherKey, was: was) == was)
    }
}
