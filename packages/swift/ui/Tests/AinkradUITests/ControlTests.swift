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

    /// An arrow's press carries numericPad and function (and Caps Lock its own flag): none of them is a held modifier.
    @Test func heldModifiersLeaveOutTheFlagsTheSystemAdds() {
        #expect(EventModifiers([.numericPad, .function, .capsLock]).held.isEmpty)
        #expect(EventModifiers([.command, .numericPad, .function]).held == .command)
        #expect(EventModifiers([.shift, .option]).held == [.shift, .option])
    }

    @Test func sendKeyDecidesWhatSends() {
        #expect(CoreSendKey.return.sends([]) && !CoreSendKey.return.sends(.shift))
        #expect(!CoreSendKey.return.sends(.option))
        #expect(CoreSendKey.commandReturn.sends(.command) && !CoreSendKey.commandReturn.sends([]))
        #expect(CoreSendKey.commandReturn.keys == "⌘↩")
    }

    /// The picture sits beside the rows from 600 pt offered, under them below (the mockup's container query).
    @Test func previewSplitStacksWhenNarrow() {
        #expect(PreviewSplitLayout.side(600) && PreviewSplitLayout.side(nil))
        #expect(!PreviewSplitLayout.side(599))
        #expect(PreviewSplitLayout.column == 200)
    }

    /// A link's packet fades in over its first 15 % and out over its last, and never leaves the line.
    @Test func linkPacketsStayOnTheLine() {
        let start = Date(timeIntervalSinceReferenceDate: 0)
        let first = CoreStepLink.packet(at: start, offset: 0, width: 72)
        #expect(first.x == 0 && first.opacity == 0)
        let middle = CoreStepLink.packet(at: start, offset: CoreStepLink.period / 2, width: 72)
        #expect(middle.opacity > 0.9 && middle.x > 0 && middle.x < 72 - CoreStepLink.packet.width)
    }

    /// A dragged row lands on the nearest place, held to the list's ends.
    @Test func priorityRowsLandOnTheNearestPlace() {
        let row = CorePriorityMetrics.rowHeight
        #expect(CorePriorityList<Item, EmptyView>.target(from: 0, offset: row * 0.6, count: 3) == 1)
        #expect(CorePriorityList<Item, EmptyView>.target(from: 2, offset: -row * 5, count: 3) == 0)
        #expect(CorePriorityList<Item, EmptyView>.target(from: 1, offset: row * 0.3, count: 3) == 1)
    }

    /// Every provider has its mark in the bundle, as a template image.
    @Test func providerMarksAreBundled() {
        for id in ["claude", "codex", "gemini", "opencode", "github"] {
            #expect(AgentMark.has(id))
            #expect(AgentMark.image(id) != nil)
        }
        #expect(!AgentMark.has("someone-else"))
    }

    private struct Item: Identifiable { let id: Int }
}
