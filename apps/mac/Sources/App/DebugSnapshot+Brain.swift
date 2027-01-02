#if DEBUG
import AinkradKit
import AinkradUI

extension DebugSnapshot {
    /// The Brain walk: a place, a kind, add, open, edit, confirm, delete, undo, search, save or open a past-session line,
    /// the told page.
    /// Rows are counted from 1, as they show.
    @MainActor static func walk(_ brain: BrainModel, key: String, value: String, shell: ShellModel) {
        shell.go(.brain)
        let row = { (text: String) in
            Int(text).flatMap { brain.visible.indices.contains($0 - 1) ? brain.visible[$0 - 1] : nil }
        }
        switch key {
        case "brain": brain.show(brain.projects.first { $0.name == value }?.id)
        case "brainkind": brain.kind = MemoryKind(rawValue: value)
        case "brainadd":
            brain.quick = value
            brain.quickAdd()
        case "brainrow": if let memory = row(value) { brain.toggle(memory.id) }
        case "brainedit":
            let parts = value.split(separator: "=", maxSplits: 1).map(String.init)
            guard parts.count == 2, let memory = row(parts[0]) else { return }
            brain.edit(memory)
            brain.draft = parts[1]
            brain.saveEdit()
        case "braindelete": if let memory = row(value) { brain.delete(memory) }
        case "brainholds": if let memory = row(value) { brain.stillHolds(memory) }
        case "brainundo": if case .undo(let undo) = shell.toast?.action { undo() }
        case "brainsearch": brain.query = value
        case "brainpick":
            if let index = Int(value), brain.hits.indices.contains(index - 1) { brain.pick(brain.hits[index - 1]) }
        case "brainconfirm": if let draft = brain.adding { brain.confirm(draft) }
        case "brainopen":
            if let index = Int(value), brain.hits.indices.contains(index - 1) {
                brain.openSession(brain.hits[index - 1].sessionId, Int(brain.hits[index - 1].seq))
            }
        case "braintold": brain.showTold()
        default: break
        }
    }
}
#endif
