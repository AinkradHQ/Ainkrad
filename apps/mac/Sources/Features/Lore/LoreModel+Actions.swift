import AinkradKit
import AinkradUI
import Foundation

/// What a person does to notes and folders: New Note (blank or from a template), Trash with Undo, Restore and Delete
/// Forever, Move, Pin, Duplicate, Copy Link, folders, restoring a version, and searching.
extension LoreModel {
    // MARK: New

    /// New Note: blank (⌘N) or from a template, in `folder` (`topLevel` for no folder) or where New Note puts it.
    /// Daily holds only day notes: a note asked for there goes where New Note puts it.
    func newNote(template: String? = nil, in folder: String? = nil, title: String? = nil) {
        guard !coreLacksLore else { return }
        let asked = folder == Self.topLevel ? nil : folder ?? newNoteFolder
        let place = self.folder(asked)?.isDaily == true ? newNoteFolder : asked
        let name = title ?? templateTitle(template)
        Task {
            do throws(CoreError) {
                let note = try await source.create(title: name, folder: place, template: template)
                show(note, remember: true)
                toEditor(.focus)
            } catch {
                showToast(ToastItem("Unable to make the note. \(error.line)", kind: .error))
            }
        }
    }

    /// `newNote(in:)`'s word for no folder.
    static let topLevel = ""

    /// A template note's title, which Core puts in its `{{title}}`: today as Today's Note writes it and the template's
    /// name ("Saturday 19 December Meeting"), so the heading reads as a note, never "Untitled".
    func templateTitle(_ template: String?, now: Date = .now) -> String {
        guard let template, let name = note(template)?.title else { return "Untitled" }
        return "\(LoreWords.todayTitle(now)) \(name)"
    }

    /// The `[[` picker's and the missing-link popover's Create: the note is made in the open note's folder while the
    /// page stays on the note being written; the link turns solid once it exists.
    func createLinked(_ title: String) {
        guard !coreLacksLore else { return }
        let clean = LoreModel.cleanTitle(title)
        guard !clean.isEmpty else { return }
        let place = newNoteFolder
        Task {
            do throws(CoreError) {
                let note = try await source.create(title: clean, folder: place, template: nil)
                showToast(ToastItem("Made “\(note.title)” in \(folder(place)?.name ?? LoreWords.topLevel)"))
            } catch {
                showToast(ToastItem("Unable to make “\(clean)”. \(error.line)", kind: .error))
            }
        }
    }

    /// ⌘K's Create: a note titled `title`, in the open note's folder, opened.
    func create(titled title: String) {
        let clean = LoreModel.cleanTitle(title)
        guard !clean.isEmpty else { return }
        paletteQuery = nil
        newNote(in: newNoteFolder, title: clean)
    }

    /// A title Core takes: one line, at most 200 characters, without `[[`, `]]` or `|`.
    static func cleanTitle(_ title: String) -> String {
        let flat = title.replacingOccurrences(of: "[[", with: "").replacingOccurrences(of: "]]", with: "")
            .replacingOccurrences(of: "|", with: " ")
            .unicodeScalars.filter { !CharacterSet.controlCharacters.contains($0) }
        let words = String(String.UnicodeScalarView(flat)).split(whereSeparator: \.isWhitespace)
        return String(words.joined(separator: " ").prefix(200))
    }

    /// Edit Templates…: All Notes on the Templates folder.
    func editTemplates() {
        guard let folder = folders.first(where: \.isTemplates) else { return }
        showAll(.folder(folder.id))
    }

    // MARK: Links

    /// "Daily / Today", or the folder and the title.
    var crumb: (symbol: String, folder: String, title: String) {
        guard let note = note(currentID) else { return ("folder", "", "") }
        if note.id == todayID { return (LoreSymbol.today, folder(note.folderID)?.name ?? LoreWords.daily, "Today") }
        let folder = folder(note.folderID)
        return (folder?.symbol ?? "folder", folder?.name ?? "Notes", note.title)
    }

    /// A wikilink: the note of that title (the newest changed), or nil when it isn't a note yet.
    func noteTitled(_ title: String) -> NoteItem? {
        let key = title.lowercased()
        return writing.first { $0.title.lowercased() == key }
    }

    /// The notes the page links to, each once, itself aside: the Linked panel's other direction.
    var linksTo: [NoteItem] {
        var seen: Set<String> = []
        return LoreMarkdown.linkTitles(text).compactMap(noteTitled)
            .filter { $0.id != currentID && seen.insert($0.id).inserted }
    }

    func openLink(_ title: String) {
        guard let note = noteTitled(title) else { return }
        open(note.id)
    }

    /// The notes a `[[` link can reach, with their folders: the page ranks them itself, and a link to a title not
    /// among them shows as missing. The open note is among them (a note may link to itself); the page leaves it out of
    /// its pickers.
    var linkNotes: [NoteEditorNote] {
        writing.map { note in
            NoteEditorNote(title: note.title, folder: folder(note.folderID)?.name)
        }
    }

    // MARK: Trash

    /// What ⌘⌫ moves to Trash: the focused card or drawer row; else, on the page, its note. In All Notes or Trash with
    /// nothing focused, nothing: the open note isn't on screen there.
    var trashTarget: String? {
        if place == .trash { return nil }
        if let focusedNote, note(focusedNote) != nil { return focusedNote }
        return place == .page ? currentID : nil
    }

    /// A card or a drawer row took or lost keyboard focus.
    func focus(_ id: String, _ focused: Bool) {
        if focused {
            focusedNote = id
        } else if focusedNote == id {
            focusedNote = nil
        }
    }

    /// Move to Trash (⌘⌫, the Note menu, the drawer's and All Notes' right-click): gone at once, with Undo. The open
    /// note leaves the page at once too (`leave`).
    func trashNote(_ id: String? = nil) {
        guard let note = note(id ?? currentID) else { return }
        hidden.insert(note.id)
        leavingTrash.remove(note.id)
        // Today's note is the last resort, asked only once Core has the note in Trash: asked now, Core would answer
        // with this very note (it is still today's), and the page would keep it.
        if note.id == currentID { leave(note.id, today: false) }
        Task {
            do throws(CoreError) {
                // Its last words reach Core first: a note in Trash takes no saves.
                await saver.flushAndWait(note.id)
                try await source.trash(note.id)
                saver.park(note.id)
                if currentID == note.id { openToday() }
                undoToast("Moved “\(note.title)” to Trash") { $0.restore(note.id, open: true) }
            } catch {
                hidden.remove(note.id)
                showToast(ToastItem("Unable to move “\(note.title)” to Trash. \(error.line)", kind: .error))
            }
        }
    }

    func restore(_ id: String, open: Bool = false) {
        let title = source.trash.first { $0.id == id }?.title ?? note(id)?.title ?? "the note"
        leavingTrash.insert(id)
        Task {
            do throws(CoreError) {
                let note = try await source.restore(id)
                saver.unpark(id)
                hidden.remove(id)
                if open { self.open(note.id) } else { showToast(ToastItem("Restored “\(note.title)”")) }
            } catch {
                leavingTrash.remove(id)
                showToast(ToastItem("Unable to restore \(title). \(error.line)", kind: .error))
            }
        }
    }

    func deleteForever(_ id: String) {
        sheet = nil
        leavingTrash.insert(id)
        Task {
            do throws(CoreError) {
                try await source.deleteForever(id)
                saver.discard(id)
            } catch {
                leavingTrash.remove(id)
                showToast(ToastItem("Unable to delete the note. \(error.line)", kind: .error))
            }
            if trashSelection == id { trashSelection = trash.first?.id }
        }
    }

    func emptyTrash() {
        sheet = nil
        let ids = trash.map(\.id)
        leavingTrash.formUnion(ids)
        Task {
            do throws(CoreError) {
                try await source.emptyTrash()
                ids.forEach(saver.discard)
            } catch {
                leavingTrash.subtract(ids)
                showToast(ToastItem("Unable to empty Trash. \(error.line)", kind: .error))
            }
        }
    }

    // MARK: A note

    func duplicate(_ id: String) {
        Task {
            do throws(CoreError) {
                let copy = try await source.duplicate(id)
                showToast(ToastItem("Made “\(copy.title)”"))
            } catch {
                showToast(ToastItem("Unable to duplicate the note. \(error.line)", kind: .error))
            }
        }
    }

    /// Move to Folder, or a note dropped on a folder (nil: out of every folder, into Notes): with Undo.
    func move(_ id: String, to folder: String?) {
        guard let note = note(id), note.folderID != folder else { return }
        let from = note.folderID
        Task {
            do throws(CoreError) {
                _ = try await source.move(id, to: folder)
                openFolders.insert(folder ?? Self.unfiledID)
                let name = folder.map { self.folder($0)?.name ?? "the folder" } ?? "Notes"
                undoToast("Moved “\(note.title)” to \(name)") { model in
                    model.undo("Unable to move “\(note.title)” back") { source throws(CoreError) in
                        _ = try await source.move(id, to: from)
                    }
                }
            } catch {
                showToast(ToastItem("Unable to move the note. \(error.line)", kind: .error))
            }
        }
    }

    func togglePin(_ id: String) {
        guard let note = note(id) else { return }
        Task {
            do throws(CoreError) {
                _ = try await source.pin(id, !note.pinned)
            } catch {
                showToast(ToastItem("Unable to pin the note. \(error.line)", kind: .error))
            }
        }
    }

    /// Copy Link: `[[title]]`, to paste in another note.
    func copyLink(_ id: String) {
        guard let note = note(id) else { return }
        CoreClipboard.copy("[[\(note.title)]]")
        showToast(ToastItem("Copied [[\(note.title)]]"))
    }

    /// Rename: the title is the note's first heading, so the page opens with its words selected to type over.
    func rename(_ id: String) {
        if id == currentID, place == .page {
            toEditor(.selectTitle)
            return
        }
        // Sent right behind the note's document (`afterDocument`), however long it takes to load.
        selectTitleOf = id
        open(id)
    }

    /// What the page sends right after a note's document: Rename's title selection, until the person types.
    func afterDocument(_ id: String) -> [NoteEditorCommand] {
        selectTitleOf == id ? [.selectTitle] : []
    }

    /// Link on an unlinked mention: the mentioning note gets `[[title]]` where it said the title.
    func linkMention(_ mention: Backlink) {
        guard let title = note(currentID)?.title else { return }
        Task {
            do throws(CoreError) {
                let other = try await source.note(mention.note.id)
                guard let body = other.body, let range = body.range(of: title, options: .caseInsensitive) else {
                    return
                }
                let linked = body.replacingCharacters(in: range, with: "[[\(body[range])]]")
                _ = try await source.save(other.id, body: linked, baseVersion: other.version)
                refreshSlide()
            } catch {
                showToast(ToastItem("Unable to link “\(mention.note.title)”. \(error.line)", kind: .error))
            }
        }
    }

    // MARK: Versions

    /// Restore (confirmed): the version comes back as a new one; Undo puts back the one before.
    func restoreVersion(_ n: Int) {
        sheet = nil
        guard let id = currentID else { return }
        let before = coreVersion
        Task {
            do throws(CoreError) {
                // Unsaved text reaches Core first, so it stays in History behind the restored version.
                await saver.flushAndWait(id)
                let note = try await source.restore(id, version: n)
                show(note, remember: false)
                closeSlide()
                let when = versions.first { $0.n == n }.map { LoreWords.versionTime($0.at) } ?? "then"
                undoToast("Restored the version from \(when)") { model in
                    model.undo("Unable to put back the version before") { source throws(CoreError) in
                        let back = try await source.restore(id, version: before)
                        model.show(back, remember: false)
                    }
                }
            } catch {
                showToast(ToastItem("Unable to restore that version. \(error.line)", kind: .error))
            }
        }
    }

    // MARK: Folders

    func startNewFolder() {
        renamingFolder = Self.newFolderID
        // Docked, it shows already; left set, it would float open once the window narrows.
        if !drawerDocked { drawerShown = true }
    }

    /// Return in the inline field: a new folder, or the new name.
    func commitFolderName(_ name: String) {
        let clean = String(name.trimmingCharacters(in: .whitespaces).prefix(100))
        let id = renamingFolder
        renamingFolder = nil
        guard !clean.isEmpty, let id else { return }
        Task {
            do throws(CoreError) {
                if id == Self.newFolderID {
                    let folder = try await source.createFolder(named: clean)
                    openFolders.insert(folder.id)
                } else if let old = folder(id)?.name, old != clean {
                    try await source.renameFolder(id, to: clean)
                    undoToast("Renamed “\(old)” to “\(clean)”") { model in
                        model.undo("Unable to rename “\(clean)” back") { source throws(CoreError) in
                            try await source.renameFolder(id, to: old)
                        }
                    }
                }
            } catch {
                showToast(ToastItem("Unable to name the folder. \(error.line)", kind: .error))
            }
        }
    }

    /// Delete Folder (confirmed): its notes go to Trash; Undo brings both back.
    func deleteFolder(_ id: String) {
        sheet = nil
        guard let folder = folder(id) else { return }
        hidden.insert(id)
        if let open = note(currentID), open.folderID == id { leave(open.id, today: false) }
        Task {
            do throws(CoreError) {
                try await source.deleteFolder(id)
                if let open = current, open.folderID == id, currentID == open.id { openToday() }
                undoToast("Deleted the folder “\(folder.name)”") { model in
                    model.undo("Unable to bring “\(folder.name)” back") { source throws(CoreError) in
                        try await source.restoreFolder(id)
                        model.hidden.remove(id)
                    }
                }
            } catch {
                hidden.remove(id)
                showToast(ToastItem("Unable to delete “\(folder.name)”. \(error.line)", kind: .error))
            }
        }
    }

    // MARK: Search

    /// ⌘K: open, with what was typed last cleared.
    func openPalette() {
        paletteQuery = ""
        paletteHits = []
        paletteSearchedTrash = false
        paletteSearching = false
    }

    /// ⌘K's words changed: Core's full-text search, a moment after the typing pauses.
    func searchPalette(_ query: String, trash: Bool = false) {
        paletteQuery = query
        paletteSearchedTrash = trash
        searchTask?.cancel()
        let words = query.trimmingCharacters(in: .whitespaces)
        paletteSearching = !words.isEmpty
        guard !words.isEmpty else {
            paletteHits = []
            return
        }
        searchTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(120))
            guard !Task.isCancelled, let self else { return }
            let hits = (try? await source.search(words, titles: false, trash: trash)) ?? []
            guard !Task.isCancelled, paletteQuery == query else { return }
            paletteHits = hits
            paletteSearching = false
        }
    }

    /// All Notes' search field.
    func searchShelf(_ query: String) {
        shelfQuery = query
        shelfSearchTask?.cancel()
        let words = query.trimmingCharacters(in: .whitespaces)
        shelfSearching = !words.isEmpty
        guard !words.isEmpty else {
            shelfHits = []
            return
        }
        shelfSearchTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(120))
            guard !Task.isCancelled, let self else { return }
            let hits = (try? await source.search(words, titles: false, trash: false)) ?? []
            guard !Task.isCancelled, shelfQuery == query else { return }
            shelfHits = hits
            shelfSearching = false
        }
    }
}

extension LoreModel {
    /// A toast with Undo; `undo` gets this model (held weakly while the toast shows).
    func undoToast(_ message: String, undo: @escaping @MainActor (LoreModel) -> Void) {
        showToast(ToastItem(message, action: .undo { [weak self] in if let self { undo(self) } }))
    }
}

extension LoreModel {
    /// An Undo that asks Core: its failure says so in a toast, never silently.
    func undo(_ failure: String, _ run: @escaping @MainActor (any LoreSource) async throws(CoreError) -> Void) {
        Task {
            do throws(CoreError) {
                try await run(source)
            } catch {
                showToast(ToastItem("\(failure). \(error.line)", kind: .error))
            }
        }
    }

    /// Drops what is hidden locally once Core's lists agree: a trashed note gone from the live list, a restored or
    /// deleted one gone from Trash, a deleted folder gone from the folders.
    func reconcile() {
        let live = Set(source.notes.map(\.id)).union(source.folders.map(\.id))
        let trashed = Set(source.trash.map(\.id))
        // The open note went to Trash on another device (this Mac's own trash hid it, and has left it already).
        if let id = currentID, trashed.contains(id), !live.contains(id), !hidden.contains(id) {
            let title = current?.title ?? "The note"
            leave(id)
            showToast(ToastItem("“\(title)” was moved to Trash on another device"))
        }
        hidden = hidden.filter { live.contains($0) }
        leavingTrash = leavingTrash.filter { trashed.contains($0) }
        // In Trash (from any device) nothing is sent for a note; back out of it (restored anywhere), its text goes again.
        trashed.forEach(saver.park)
        for id in live where !trashed.contains(id) && !hidden.contains(id) { saver.unpark(id) }
    }
}
