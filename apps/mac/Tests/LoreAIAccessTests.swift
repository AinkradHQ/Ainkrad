import AinkradKit
import AinkradUI
import Foundation
import Testing

@testable import AinkradMac

/// Settings → Apps → Lore → AI Sessions: the switch reads Core's setting, sends changes one at a time, says when the
/// setting is unknown, and reloads it from Core when a change is refused.
@MainActor
struct LoreAIAccessTests {
    private func model() -> (LoreModel, FakeLoreSource) {
        let source = FakeLoreSource()
        return (LoreModel(source: source, defaults: Scratch().defaults, pending: .memory), source)
    }

    private func changes(_ source: FakeLoreSource) -> [String] {
        source.asked.filter { $0.hasPrefix("ai access ") }
    }

    @Test func theSwitchReadsAndChangesCoresSetting() async {
        let (model, source) = model()
        #expect(model.aiAccess == nil)
        await model.loadAIAccess()
        #expect(model.aiAccess == true)

        model.setAIAccess(false)
        #expect(model.aiAccess == false, "shown at once")
        #expect(await until { source.data.aiAccessOn == false })
        #expect(source.asked.suffix(2) == ["ai access", "ai access false"])
    }

    @Test func aRefusedChangeReloadsCoresSettingWithAToast() async {
        let (model, source) = model()
        var toasts: [String] = []
        model.showToast = { toasts.append($0.message) }
        await model.loadAIAccess()
        // Another Mac turned it off meanwhile.
        source.data.aiAccessOn = false
        source.failNext = .unreachable
        model.setAIAccess(false)
        #expect(await until { !toasts.isEmpty && source.asked.last == "ai access" })
        #expect(await until { model.aiAccess == false }, "Core's setting, not the one before")
        #expect(toasts.first?.hasPrefix("Unable to change notes for AI Sessions.") == true)
    }

    @Test func changesGoToCoreOneAtATimeAndTheLastOneStays() async {
        let (model, source) = model()
        await model.loadAIAccess()
        source.holdAIAccess = true
        model.setAIAccess(false)
        model.setAIAccess(true)
        #expect(await until { source.heldAIAccess == 1 })
        try? await Task.sleep(for: .milliseconds(50))
        #expect(changes(source) == ["ai access false"], "the second waits for the first")
        source.releaseAIAccess(0)
        #expect(await until { changes(source) == ["ai access false", "ai access true"] && source.heldAIAccess == 1 })
        #expect(model.aiAccess == true, "the first reply doesn't undo the second change")
        source.releaseAIAccess(0)
        #expect(await until { source.heldAIAccess == 0 })
        try? await Task.sleep(for: .milliseconds(50))
        #expect(model.aiAccess == true && source.data.aiAccessOn)
    }

    @Test func anUnloadedSettingSaysSoAndLoadsAgain() async {
        let (model, source) = model()
        source.failNext = .unreachable
        await model.loadAIAccess()
        #expect(model.aiAccess == nil && model.aiAccessFailed)
        await model.loadAIAccess()
        #expect(model.aiAccess == true && !model.aiAccessFailed)
    }
}
