import AinkradKit
import Foundation
import Testing

@testable import AinkradMac

/// The bell lists everything that waits on the person: a waiting decision too, which only Decisions showed while its
/// AI Session sat in "Starting" (2027-01-01 walk).
@MainActor struct ShellFeedTests: DecisionFixtures {
    @Test func aWaitingDecisionIsOnTheBellAndOpensDecisionsOnItself() {
        let stores = stores(decisions: [
            decision("d1", subject: "s2", minutesAgo: 2, open: true),
            // A permission request is its session's own row; an answered decision waits for nobody.
            decision("d2", kind: DecisionWords.permission, open: true), decision("d3"),
            decision("d4", kind: DecisionWords.account, subject: "s1", minutesAgo: 9, open: true),
        ])
        let shell = ShellModel(defaults: Scratch().defaults)
        ShellFeed(shell: shell, stores: stores).start()
        #expect(shell.asks?.map(\.decision) == ["d4", "d1"], "the oldest first, as Decisions lists them")
        #expect(shell.asks?.last?.title == "Which machine should “Fix the login redirect” run on?")
        #expect(shell.asks?.allSatisfy { !$0.answerable } == true)
        #expect(Greeting.waits(needing: 2, ready: 1) == "2 need you · 1 AI Session ready to review")
        #expect(Greeting.waits(needing: 1, ready: 0) == "1 needs you" && Greeting.waits(needing: 0, ready: 0) == nil)

        // The session list puts the held start under "Needs you", and its notice opens Decisions on its question.
        #expect(stores.holding("s2")?.id == "d1" && stores.holding("s3") == nil)
        let sessions = SessionsModel(stores: stores, defaults: Scratch().defaults, remembers: false) { nil }
        let needing = sessions.list().groups.first { $0.kind == .needsYou }
        #expect(Set(needing?.buckets.flatMap(\.sessions).map(\.id) ?? []) == ["s1", "s2"])

        // Whatever Decisions showed last, the waiting one comes in view.
        let decisions = DecisionsModel(stores: stores) { nil }
        decisions.tab = .trust
        decisions.side = .models
        var opened = false
        shell.showDecision = { id in
            decisions.show(id)
            opened = true
        }
        shell.perform(.openDecision(id: "d1"))
        #expect(opened && decisions.tab == .forYou && decisions.side == .trust && decisions.current?.id == "d1")
    }

    /// Answered on the session's card: a hidden pick gives no hint by its place, and the answer says what it was.
    @Test func aStartsOptionsHideThePickUntilTheAnswer() {
        let shown = decision("d1", pick: "m2", asked: .suggest, open: true)
        #expect(DecisionWords.options(of: shown).first?.id == "m2", "Ainkrad's pick leads when it is shown")
        let blind = decision("d2", pick: "m2", asked: .blind, open: true)
        #expect(
            DecisionWords.options(of: blind).map(\.label) == ["build-box", "studio-mac"], "by name, none ruled out")
        #expect(
            DecisionWords.reveal(decision("d3", pick: "m2", asked: .blind, answer: "m2", right: true))
                == "Ainkrad picked the same.")
        #expect(
            DecisionWords.reveal(decision("d4", pick: "m2", asked: .blind, answer: "m1", right: false))
                == "Ainkrad picked studio-mac.")
    }
}
