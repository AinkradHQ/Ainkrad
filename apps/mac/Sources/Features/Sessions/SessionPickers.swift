import AinkradKit
import AinkradUI
import SwiftUI

// The choices a new AI Session starts with, shared by the start screen and a project's start box.

/// The agent and model the next session uses, from what its machine can run.
struct AgentPicker: View {
    @Binding var draft: SessionDraft
    let stores: CoreStores

    var body: some View {
        let agents = draft.agents(in: stores)
        let current = draft.agent(in: stores)
        let name = agents.first(where: { $0.id == current })?.name ?? "No agent ready"
        CoreQuietPicker(symbol: "sparkle", mark: current, label: "Agent", title: name, help: "Pick the agent") {
            agents.map { agent in
                CoreDropdownItem(
                    agent.name, id: agent.id, checked: agent.id == current,
                    note: agent.asks == false ? "Runs without asking" : nil
                ) {
                    draft.agent = agent.id
                }
            }
        }
    }
}

/// How much it may do before it asks: the chosen agent's own modes. One without modes says whether it asks
/// (`AskingLabel`).
struct ModePicker: View {
    @Binding var draft: SessionDraft
    let stores: CoreStores

    var body: some View {
        let modes = draft.modes(in: stores).map { MenuChoice(id: $0.id, name: $0.name) }
        if let first = modes.first {
            let current = modes.first { $0.id == draft.startMode(in: stores) } ?? first
            CoreQuietPicker(
                symbol: ModeSymbol.of(current.id), label: "Mode", title: ModeMenu.title(current, among: modes),
                help: "Pick how much it may do before it asks"
            ) {
                ModeMenu.items(modes, current: current.id) { draft.mode = $0 }
            }
        } else {
            let agent = draft.agent(in: stores)
            AskingLabel(asks: draft.agents(in: stores).first { $0.id == agent }?.asks)
        }
    }
}

/// The machine it runs on, or any machine and Core picks.
struct MachinePicker: View {
    @Binding var draft: SessionDraft
    let stores: CoreStores

    var body: some View {
        let pinned = draft.pinned(in: stores)
        let none = draft.runner(in: stores) == nil
        CoreQuietPicker(
            symbol: "server.rack", title: pinned?.name ?? (none ? "No machine" : "Any machine"),
            help: "Pick the machine, or let Core pick one that's free"
        ) {
            [
                CoreDropdownItem(
                    "Any machine", id: "", symbol: "server.rack", checked: pinned == nil, note: "Core picks"
                ) { draft.runner = "" }
            ]
                + stores.runners.records.map { item in
                    CoreDropdownItem(
                        item.name, id: item.id, symbol: "server.rack", enabled: item.online,
                        checked: item.id == pinned?.id, note: Self.note(item, in: stores)
                    ) { draft.runner = item.id }
                }
        }
    }

    /// A machine's note in the menu: offline, no agent ready there, or its free slots. Picking a machine without the
    /// agent gave no hint before (2026-12-25 walk).
    static func note(_ runner: Runner, in stores: CoreStores) -> String? {
        guard runner.online else { return "Offline" }
        let accounts = stores.logins.records.map(LoginAccount.init)
        let ready = MachineFacts.agents(runner, accounts: accounts).filter(\.ready)
        return ready.isEmpty ? "No agent ready" : stores.slots(of: [runner])
    }
}
