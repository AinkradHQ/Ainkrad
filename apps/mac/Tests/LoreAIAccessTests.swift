import AinkradKit
import AinkradUI
import Foundation
import Testing

@testable import AinkradMac

/// Settings → Apps → Lore → AI Sessions: the switch reads Core's setting, changes it at once, and goes back with a
/// toast when Core refuses.
@MainActor
struct LoreAIAccessTests {
    @Test func theSwitchReadsAndChangesCoresSetting() async {
        let source = FakeLoreSource()
        let model = LoreModel(source: source, defaults: Scratch().defaults, pending: .memory)
        #expect(model.aiAccess == nil)
        await model.loadAIAccess()
        #expect(model.aiAccess == true)

        model.setAIAccess(false)
        #expect(model.aiAccess == false, "shown at once")
        #expect(await until { source.data.aiAccessOn == false })
        #expect(source.asked.suffix(2) == ["ai access", "ai access false"])
    }

    @Test func aRefusedChangeGoesBackWithAToast() async {
        let source = FakeLoreSource()
        let model = LoreModel(source: source, defaults: Scratch().defaults, pending: .memory)
        var toasts: [String] = []
        model.showToast = { toasts.append($0.message) }
        await model.loadAIAccess()
        source.failNext = .unreachable
        model.setAIAccess(false)
        #expect(await until { !toasts.isEmpty })
        #expect(model.aiAccess == true && source.data.aiAccessOn)
        #expect(toasts.first?.hasPrefix("Unable to change notes for AI Sessions.") == true)
    }
}

extension LoreAIAccessTests {
    @Test func aLateReplyToAnEarlierChangeDoesNotUndoTheLaterOne() async {
        let source = FakeLoreSource()
        let model = LoreModel(source: source, defaults: Scratch().defaults, pending: .memory)
        await model.loadAIAccess()
        source.holdAIAccess = true
        model.setAIAccess(false)
        model.setAIAccess(true)
        #expect(await until { source.heldAIAccess == 2 })
        // The later change's reply comes first, then the earlier one's, late.
        source.releaseAIAccess(1)
        source.releaseAIAccess(0)
        #expect(await until { source.heldAIAccess == 0 })
        try? await Task.sleep(for: .milliseconds(50))
        #expect(model.aiAccess == true)
    }
}
