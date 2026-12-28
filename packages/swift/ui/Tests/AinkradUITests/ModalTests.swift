import SwiftUI
import Testing

@testable import AinkradUI

/// Modal keys: each label is the shortcut that runs it, and ids survive a redraw.
@MainActor
struct ModalTests {
    /// Closing clears what the action needs (Log Out's account), so the action runs first.
    @Test func theConfirmRunsItsActionBeforeItCloses() {
        final class Page {
            var leaving: String? = "lgn_1"
            var loggedOut: [String] = []
        }
        let page = Page()
        let shown = Binding(get: { page.leaving != nil }, set: { if !$0 { page.leaving = nil } })
        let choices = ConfirmChoice.cancelAndConfirm("Log Out", destructive: true, isPresented: shown) {
            if let id = page.leaving { page.loggedOut.append(id) }
        }
        choices[1].run()
        #expect(page.loggedOut == ["lgn_1"])
        #expect(!shown.wrappedValue)
        choices[0].run()
        #expect(page.loggedOut == ["lgn_1"], "Cancel runs nothing")
    }

    @Test func numberKeysFollowTheNumberRow() {
        #expect(ModalKey.choice(1)?.label == "⌘1" && ModalKey.choice(9)?.label == "⌘9")
        #expect(ModalKey.choice(10)?.label == "⌘0", "the tenth is ⌘0, the key after 9")
        #expect(ModalKey.choice(10)?.shortcut.key == KeyEquivalent("0"))
        #expect(ModalKey.choice(11) == nil && ModalKey.choice(0) == nil)
    }

    @Test func modalCardLeadAnswersReturnTheOthersCountFromOne() {
        #expect(ModalCard.key(0, lead: 1) == .number(1))
        #expect(ModalCard.key(1, lead: 1) == .primary)
        #expect(ModalCard.key(2, lead: 1) == .number(2))
        #expect(ModalCard.key(10, lead: 0) == .number(10) && ModalCard.key(11, lead: 0) == nil)
    }

    /// Return runs the highlighted choice (the first, at start), so no tile shows a bare ⏎: the confirm is ⌘⏎.
    @Test func confirmCardShowsEscFirstAndTheConfirmLast() {
        let safe = [ConfirmChoice("Cancel", symbol: "xmark"), ConfirmChoice("Move", symbol: "arrow.right")]
        #expect(ConfirmCard.key(0, of: safe) == .cancel && ConfirmCard.key(1, of: safe) == .command)
        let three = safe + [ConfirmChoice("Delete", symbol: "trash", destructive: true)]
        #expect(ConfirmCard.key(1, of: three) == nil && ConfirmCard.key(2, of: three) == .command)
    }

    @Test func idsAreStableAcrossRedraws() {
        #expect(ConfirmChoice("Keep", symbol: "tray").id == ConfirmChoice("Keep", symbol: "tray").id)
        #expect(CoreDropdownItem("Rename") {}.id == CoreDropdownItem("Rename") {}.id)
        #expect(CoreDropdownItem("Rename", id: 2) {}.id != CoreDropdownItem("Rename", id: 3) {}.id)
    }
}
