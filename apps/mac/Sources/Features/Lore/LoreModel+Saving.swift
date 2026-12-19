import AinkradEditor
import AinkradKit
import AinkradUI
import Foundation

/// Saving: every change goes to Core a moment after the typing pauses, against the version it was edited from. Core
/// merges another device's change on its own (the quiet notice), or both changed the same line (the sheet). Offline,
/// or when Core refuses, the text stays on this Mac and Lore tries again every 30 seconds.
extension LoreModel {
    /// The page's text changed (typing, a tool, a checkbox).
    func edit(_ new: String) {
        guard new != text, currentID != nil else { return }
        text = new
        lastEditAt = .now
        firstRun = false
        save = .saving
        retryTask?.cancel()
        saveTask?.cancel()
        saveTask = Task { [weak self] in
            try? await Task.sleep(for: Prefs.loreSaveSettle)
            guard !Task.isCancelled else { return }
            self?.flush()
        }
    }

    /// Sends what is unsaved now (leaving a note, Retry, the pause after typing).
    func flush() {
        saveTask?.cancel()
        guard let id = currentID, save != .saved else { return }
        let body = text
        let base = baseVersion
        Task { await send(id, body: body, base: base) }
    }

    /// One save. What it answers lands on the page only while that note is still open and nothing was typed since.
    func send(_ id: String, body: String, base: Int) async {
        do throws(CoreError) {
            let outcome = try await source.save(id, body: body, baseVersion: base)
            bodies[id] = body
            switch outcome {
            case .saved(let note): landed(note, sent: body)
            case .merged(let note, let merge):
                // Typed since: keep the old base, so the next save is merged with theirs again.
                guard currentID == id, text == body else { return }
                merged = merge
                landed(note, sent: body)
            case .conflict(let overlap):
                guard currentID == id else { return }
                conflict = overlap
                sheet = .conflict
            }
        } catch {
            guard currentID == id else { return }
            save = error == .unreachable ? .offline : .failed
            scheduleRetry()
        }
    }

    private func landed(_ note: NoteItem, sent: String) {
        guard currentID == note.id else { return }
        baseVersion = note.version
        current = note
        bodies[note.id] = note.body ?? sent
        // Core's text: the merged one, when another device's change came in.
        if text == sent {
            if let body = note.body, body != text { text = body }
            save = .saved
        }
        if slide == .history { refreshSlide() }
    }

    func scheduleRetry() {
        retryTask?.cancel()
        retryTask = Task { [weak self] in
            try? await Task.sleep(for: Prefs.loreRetryEvery)
            guard !Task.isCancelled else { return }
            self?.retry()
        }
    }

    /// Retry (the notice's button, and every 30 seconds while a save is failing).
    func retry() {
        guard save == .offline || save == .failed else { return }
        save = .saving
        flush()
    }

    /// Copy Note: the page's text, for when Core keeps refusing.
    func copyNote() {
        CoreClipboard.copy(text)
        showToast(ToastItem("Copied the note"))
    }

    // MARK: Overlap

    /// Keep Selected: this Mac's text (`mine`) or Core's, saved on top of Core's version.
    func keep(mine: Bool) {
        guard let conflict else { return }
        resolve(conflict, with: mine ? conflict.mine : conflict.theirs)
    }

    /// Keep Both: Core's text with this Mac's version of the line after it.
    func keepBoth() {
        guard let conflict else { return }
        resolve(conflict, with: conflict.both)
    }

    /// Decide Later: the text stays on this Mac, unsaved; Retry asks again.
    func decideLater() {
        sheet = nil
        save = .failed
    }

    private func resolve(_ overlap: NoteConflict, with body: String) {
        sheet = nil
        conflict = nil
        guard currentID == overlap.noteID else { return }
        text = body
        baseVersion = overlap.version
        save = .saving
        flush()
    }

    /// See Changes on the merged notice: History, on the version that came in.
    func seeMergedChanges() {
        guard let merge = merged else { return }
        merged = nil
        slide = .history
        Task {
            if let id = currentID, let list = try? await source.versions(of: id) { versions = list }
            pickVersion(merge.version)
        }
    }

    /// The open note changed in Core (another device): taken in at once while nothing here is unsaved.
    func heardChange() {
        guard let id = currentID, save == .saved, let listed = source.notes.first(where: { $0.id == id }),
            listed.version > baseVersion
        else { return }
        Task {
            guard let note = try? await source.note(id), currentID == id, save == .saved else { return }
            show(note, remember: false)
        }
    }
}
