import Testing

@testable import AinkradMac

/// The mode menu and the model menu list their rows one way, whatever order and names the agent gives.
@MainActor struct SessionMenusTests {
    @Test func modesGoBySafetyUnderOneName() {
        // Claude Code's own order and ids, as the new-session page listed them (2027-01-01 walk).
        let modes = [
            MenuChoice(id: "default", name: "Manual"), MenuChoice(id: "bypassPermissions", name: "Bypass permissions"),
            MenuChoice(id: "acceptEdits", name: "Accept edits"), MenuChoice(id: "plan", name: "Plan"),
            MenuChoice(id: "auto", name: "auto", note: "Claude handles permission decisions"),
        ]
        let rows = ModeMenu.rows(modes)
        #expect(rows.map(\.title) == ["Plan", "Manual", "Accept edits", "Auto", "Bypass permissions"])
        #expect(rows.map(\.apart) == [false, false, false, false, true], "Bypass sits apart")
        #expect(rows[3].note == "Decides for itself; asks only for risky steps", "our line, not the agent's")
        // A mode the session is in but the menu doesn't list still reads as its kind, not as a bare id.
        #expect(ModeMenu.title(MenuChoice(id: "auto", name: "auto")) == "Auto")
        // Two modes of one kind keep the agent's names, or the menu would say "Auto" twice.
        let gemini = [MenuChoice(id: "autoEdit", name: "auto edit"), MenuChoice(id: "auto", name: "auto")]
        #expect(ModeMenu.rows(gemini).map(\.title) == ["Auto edit", "Auto"])
    }

    @Test func modelsGoNewestAndStrongestFirst() {
        // The list as the walk saw it: no order, and a default beside Auto.
        let names = [
            "Opus 5.5", "Default (recommended)", "Fable 5.2", "Haiku 5.5", "Sonnet 5.5", "Fable 5.1", "Haiku 4.5",
            "Sonnet 5", "Opus 5",
        ]
        let models = names.map { MenuChoice(id: $0.lowercased(), name: $0) }
        let rows = ModelMenu.rows(models, auto: true)
        #expect(
            rows.map(\.title) == [
                "Fable 5.2", "Opus 5.5", "Sonnet 5.5", "Haiku 5.5", "Fable 5.1", "Opus 5", "Sonnet 5", "Haiku 4.5",
            ])
        #expect(rows.map(\.apart) == [false, false, false, false, true, false, false, false], "older ones apart")
        #expect(rows[2].note == "Balanced: everyday coding")
        // Without Auto the agent's default stays, first; and the one in use is never dropped.
        #expect(ModelMenu.rows(models, auto: false).first?.title == "Default (recommended)")
        #expect(ModelMenu.rows(models, auto: true, keeping: "default (recommended)").count == names.count)
        // A provider's prefix is not the model's name; families we don't know keep the agent's order.
        let open = [
            MenuChoice(id: "a", name: "opencode/Big Pickle"), MenuChoice(id: "b", name: "opencode/Crux-Alpha Free"),
        ]
        let other = ModelMenu.rows(open, auto: true)
        #expect(other.map(\.title) == ["Big Pickle", "Crux-Alpha Free"])
        #expect(other.map(\.note) == ["opencode", "opencode"])
    }

    /// The header says the model that answers, not the entry's name (2027-01-01 walk: "Default (recommended)").
    @Test func theDefaultEntryIsCalledByTheModelItRuns() {
        let entry = { (note: String?) in MenuChoice(id: "default", name: "Default (recommended)", note: note) }
        #expect(ModelMenu.running(entry("Opus 5.5 · Best for everyday, complex tasks")) == "Opus 5.5")
        #expect(ModelMenu.running(entry("Sonnet")) == "Sonnet")
        #expect(ModelMenu.running(entry(nil)) == "Default (recommended)")
        #expect(ModelMenu.running(entry("Use the model your account is set to")) == "Default (recommended)")
        #expect(ModelMenu.running(MenuChoice(id: "opus", name: "Opus 5.5", note: "Opus 5.5 · Best")) == "Opus 5.5")
    }
}
