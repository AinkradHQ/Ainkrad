import AppKit
import Foundation

/// What goes with the next message of a box: a session's reply box, or the start screen's.
extension SessionsModel {
    /// The open box's.
    var attached: [Attachment] {
        get { self[box: selection] }
        set { self[box: selection] = newValue }
    }

    /// A box's: a session's reply box by its id, the start screen's for nil.
    private subscript(box id: String?) -> [Attachment] {
        get { id.map { attachments[$0] ?? [] } ?? draft.attachments }
        set { if let id { attachments[id] = newValue } else { draft.attachments = newValue } }
    }

    /// Adds images and files to the open box's next message: up to four, of up to 5 MB each and 10 MB together.
    /// What doesn't fit is left out, and the box says why.
    func attach(_ items: [Attachment]) { add(items, to: selection) }

    /// Attaches files from disk (picked in the open panel) to the open box.
    func attach(files: [URL]) { add(files.map(Attachment.file), to: selection) }

    func detach(_ item: Attachment) {
        attached.removeAll { $0 == item }
    }

    /// Attaches what a drop carries, each as it loads; true, so the drop is taken.
    func take(_ providers: [NSItemProvider]) -> Bool {
        // The box it was dropped on: a file can finish loading after another session is opened.
        let box = selection
        Attachment.load(providers) { [self] in add([$0], to: box) }
        return true
    }

    /// On ⌘V in the box: attaches the copied files or picture. False for anything else, which the box pastes as text.
    func paste() -> Bool {
        guard let found = Attachment.pasted(on: .general) else { return false }
        add(found, to: selection)
        return true
    }

    /// Attaches what was found to a box; nil is what was neither an image nor a file an agent reads.
    private func add(_ found: [Attachment?], to box: String?) {
        for item in found {
            guard let item else {
                problem = Attachment.unknown
                continue
            }
            if let refusal = item.refusal(beside: self[box: box]) {
                problem = refusal
            } else {
                self[box: box].append(item)
            }
        }
    }

    /// Whether a session's last message went out with images or files, which aren't kept: its thread says so, or,
    /// until it reaches the thread, the message this window sent (a start that failed never reaches it).
    // ponytail: after a relaunch, and from Pulse or another window, a failed start that had words is tried again
    // without its files. Telling it there needs Core to say a session's first prompt carried some.
    func lastCarriedAttachments(_ id: String) -> Bool {
        let sent = waiting(id).last { !$0.queued }
        return stores.lastPromptCarriedAttachments(of: id) || sent?.names.isEmpty == false
    }
}
