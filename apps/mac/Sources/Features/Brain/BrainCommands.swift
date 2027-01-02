import AinkradKit
import SwiftUI

/// The menu bar's Brain menu as the App passes it in.
struct BrainMenuState: Equatable {
    let inFront: Bool
    /// The selected memory, which the memory items act on.
    let memory: String?
    /// It needs a recheck or was archived, so it can be confirmed.
    let canConfirm: Bool
    /// It was archived: confirming it brings it back, as its button says.
    let archived: Bool

    @MainActor init(_ model: BrainModel, inFront: Bool) {
        self.inFront = inFront
        let selected = inFront ? model.selection.flatMap { model.stores.memories[$0] } : nil
        memory = selected?.id
        canConfirm = selected?.standsToConfirm == true
        archived = selected?.archivedAt != nil
    }
}

/// The Brain menu: adding a memory and what can be done to the selected one.
struct BrainCommands: Commands {
    let brain: BrainModel
    let state: BrainMenuState

    var body: some Commands {
        CommandMenu("Brain") {
            Button("Add Memory…") {
                brain.adding = MemoryDraft(body: "", kind: brain.kind ?? .rule, project: brain.place)
            }
            .disabled(!state.inFront)
            Button("What Sessions Are Told") { brain.showTold() }.disabled(!state.inFront)
            Divider()
            Button("Edit Memory") { if let selected { brain.edit(selected) } }.disabled(state.memory == nil)
            Button(state.archived ? "Bring Back Memory" : "Confirm Memory") {
                if let selected { brain.stillHolds(selected) }
            }
            .disabled(!state.canConfirm)
            Button("Delete Memory") { if let selected { brain.delete(selected) } }.disabled(state.memory == nil)
        }
    }

    private var selected: BrainMemory? { state.memory.flatMap { brain.stores.memories[$0] } }
}
