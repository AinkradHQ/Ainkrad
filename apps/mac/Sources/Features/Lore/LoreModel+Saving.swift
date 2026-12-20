import AinkradKit
import AinkradUI
import Foundation

/// The page and its saver (`NoteSaver`): typing hands the text over, the saver says when Core's text moved on, and the
/// overlap sheet resolves against the page's text now.
extension LoreModel {
    /// The open note's failed save will be tried again on its own ("Couldn't save"'s hover says which).
    var saveRetries: Bool { currentID.map(saver.retries) ?? false }

    /// The page's text changed (typing, a tool, a checkbox).
    func edit(_ new: String) {
        // A note on its way to Trash takes no more edits: the page's last words for it were saved before the trash.
        guard new != text, let id = currentID, !coreLacksLore, !pageMismatch, !hidden.contains(id) else { return }
        selectTitleOf = nil
        setText(new)
        lastEditAt = .now
        firstRun = false
        saver.edit(id, body: new, base: coreVersion, baseBody: coreBody)
    }

    /// The page's text for note `id`, which may no longer be the open one: the page holds typing a moment (250 ms)
    /// and sends it after a switch or a History pick, so it is kept by its note, from that note's base. A note on its
    /// way to Trash, or in it, takes nothing.
    func edit(id: String, markdown new: String) {
        guard id != currentID else { return edit(new) }
        guard !coreLacksLore, !pageMismatch, !hidden.contains(id), !source.trash.contains(where: { $0.id == id }),
            let base = bases[id] ?? notes.first(where: { $0.id == id })?.version
        else { return }
        let baseBody = saver.pending[id]?.baseBody ?? bodies[id] ?? ""
        saver.edit(id, body: new, base: base, baseBody: baseBody)
    }

    /// Before Ainkrad quits: the page's text as it is now (`page`, typing it still holds included) goes to the open
    /// note, and every note with text kept is sent, waiting until Core has answered.
    func saveBeforeQuit(page: @MainActor () async -> String?) async {
        if let id = currentID, let markdown = await page() { edit(id: id, markdown: markdown) }
        for id in saver.pending.keys { await saver.flushAndWait(id) }
    }

    /// Sends the open note's unsaved text now.
    func flush() {
        if let currentID { saver.flush(currentID) }
    }

    /// The saver's word that a note's text in Core moved on: the page takes it while that note is open.
    func landed(_ id: String, note: NoteItem?, text new: String?) {
        if let note {
            bodies[id] = note.body ?? bodies[id]
            bases[id] = note.version
            if id == currentID {
                current = note
                coreVersion = note.version
                coreBody = note.body ?? coreBody
            }
        }
        guard id == currentID else { return }
        if let new, new != text { setText(new) }
        if slide == .history { refreshSlide() }
    }

    /// Retry (the notice's button, the status): send now.
    func retry() {
        if let currentID { saver.retry(currentID) }
    }

    /// Copy Note: the page's text, for when Core keeps refusing.
    func copyNote() {
        CoreClipboard.copy(text)
        showToast(ToastItem("Copied the note"))
    }

    // MARK: Overlap

    /// Keep Selected: this Mac's lines (`mine`) or Core's where they overlap; everything else both changed is kept.
    func keep(mine: Bool) { resolve(mine ? .ours : .theirs) }

    /// Keep Both: Core's lines, then this Mac's, where they overlap.
    func keepBoth() { resolve(.both) }

    /// Decide Later: the text stays on this Mac, unsaved; the sheet shows again when the note is opened.
    func decideLater() { sheet = nil }

    private func resolve(_ keep: LineMerge.Keep) {
        sheet = nil
        guard let id = currentID else { return }
        // The page's text now, with whatever was typed after the save that overlapped.
        saver.resolve(id, current: text, keep: keep)
    }

    /// See Changes on the merged notice: History, on the version that came in.
    func seeMergedChanges() {
        guard let merge = merged else { return }
        dismissMerged()
        slide = .history
        Task {
            if let id = currentID, let list = try? await source.versions(of: id) { versions = list }
            pickVersion(merge.version)
        }
    }

    /// The open note changed in Core (another device): taken in at once while nothing here is unsaved.
    func heardChange() {
        guard let id = currentID, saver.pending[id] == nil, !saver.isSending(id),
            let listed = source.notes.first(where: { $0.id == id }), listed.version > coreVersion
        else { return }
        Task {
            guard let note = try? await source.note(id), currentID == id, saver.pending[id] == nil else { return }
            show(note, remember: false)
        }
    }
}
