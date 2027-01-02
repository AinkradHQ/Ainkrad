import AinkradKit
import AinkradUI
import Foundation
import Observation

/// Lore: the open note and its unsaved text, Back and Forward, the drawer, the slide-overs, All Notes and Trash, ⌘K,
/// the sheets, and every action on a note or a folder. Saving (base version, the pause before a save, merges, overlaps,
/// offline and retry) is in `LoreModel+Saving`.
@MainActor @Observable
final class LoreModel {
    let source: any LoreSource
    /// Every edit until Core has it (on disk too), one save in flight per note.
    let saver: NoteSaver
    @ObservationIgnored let defaults: UserDefaults
    @ObservationIgnored var showToast: (ToastItem) -> Void = { _ in }
    /// Tells the page's editor (the web view, once the page shows): focus, Rename, the Outline's jump.
    @ObservationIgnored var toEditor: (NoteEditorCommand) -> Void = { _ in }
    /// Opens an AI Session from its row in History.
    @ObservationIgnored var openSession: (String) -> Void = { _ in }
    /// Where unsaved text is kept for the Core paired now (nil: keep the store as it is). Asked before Lore opens
    /// today's note and sends what was left unsaved, so text typed for one Core never goes to another.
    @ObservationIgnored var currentPending: () -> PendingStore? = { nil }

    enum Place: Equatable { case page, all, trash }
    enum Slide: String, CaseIterable, Sendable { case outline, linked, history }
    /// All Notes' filter tiles.
    enum ShelfFilter: Hashable, Sendable {
        case all, today, pinned
        /// The notes in no folder (made with the default folder at the top level).
        case unfiled
        case folder(String)
    }
    /// The page's save state, beside the breadcrumb.
    enum SaveState: Equatable { case saved, saving, offline, failed }
    /// A sheet over Lore; each confirms one thing.
    enum Sheet: Identifiable, Equatable {
        case restoreVersion(Int)
        case deleteForever(String)
        case emptyTrash
        case deleteFolder(String)
        case conflict
        case shortcuts
        var id: String { "\(self)" }
    }

    var place = Place.page
    /// The note on the page.
    private(set) var currentID: String?
    /// What the page holds now: the note's body plus what was typed since.
    private(set) var text = ""
    /// The page's words, counted once per change (the save status says them).
    private(set) var wordCount = 0
    /// Core's version and text of the open note, as last loaded: where a new edit starts from.
    @ObservationIgnored var coreVersion = 0
    @ObservationIgnored var coreBody = ""
    /// The note asked for last: an older open that answers late doesn't take the page.
    @ObservationIgnored private(set) var requested: String?
    /// The open note as last loaded (with its body), so the page draws at once while lists change.
    var current: NoteItem?
    private(set) var backStack: [String] = []
    private(set) var forwardStack: [String] = []

    /// The open note's save state, beside the breadcrumb.
    var save: SaveState { currentID.flatMap { saver.states[$0] } ?? .saved }
    /// Core's words when it refused the open note's save.
    var problem: String? { currentID.flatMap { saver.problems[$0] } }
    /// When this Mac last changed the page's text (the overlap sheet's time for "This Mac").
    var lastEditAt = Date.now
    /// Core merged another device's change into the open note's last save: the quiet notice.
    var merged: SaveOutcome.Merge? { currentID.flatMap { saver.merges[$0] } }
    /// Both devices changed the same line of the open note: the sheet's two sides.
    var conflict: NoteConflict? { currentID.flatMap { saver.conflicts[$0] } }
    /// The merged notice's Dismiss.
    func dismissMerged() { if let currentID { saver.dismissMerge(currentID) } }

    /// Whether AI Sessions may use the notes (Settings → Apps → Lore); nil until Core said.
    var aiAccess: Bool?
    /// Core couldn't say how it is set: the switch says so, and it loads again when the page opens.
    var aiAccessFailed = false
    /// The last of the switch's changes on their way to Core, sent one at a time, in order.
    @ObservationIgnored var aiAccessChange: Task<Void, Never>?
    /// Counts the switch's changes: only the newest one's reply is shown.
    @ObservationIgnored var aiAccessChanges = 0

    var drawerShown = false
    var drawerPinned: Bool { didSet { defaults.set(drawerPinned, forKey: Prefs.loreDrawerPinned.key) } }
    /// The window is narrow (the screen says): there the drawer only ever lies over the page.
    var narrow = false { didSet { if drawerDocked { drawerShown = false } } }
    /// The drawer is beside the page: pinned, with room for it.
    var drawerDocked: Bool { drawerPinned && !narrow }
    /// Folders open in the drawer; they start closed, and the open note's folder opens.
    var openFolders: Set<String> = []
    /// The folder being renamed in the drawer, or `newFolderID` for a new one.
    var renamingFolder: String?
    /// The folder row a dragged note is over.
    var dropTarget: String?

    var slide: Slide?
    var versions: [NoteVersion] = []
    /// The version History shows, with its body.
    var historyPick: Int?
    /// The picked version's body, and the one before it (none for the first).
    var historyBody: String?
    var historyBefore: String?
    var linked: [Backlink] = []
    var mentions: [Backlink] = []

    /// ⌘K: nil while closed; the words typed.
    var paletteQuery: String?
    var paletteHits: [NoteHit] = []
    var paletteSearchedTrash = false
    /// Core hasn't answered the words typed yet: nothing may say "no match" (2027-01-01 walk).
    var paletteSearching = false

    var shelfFilter = ShelfFilter.all
    var shelfQuery = ""
    var shelfHits: [NoteHit] = []
    var shelfSearching = false
    var trashSelection: String?
    var sheet: Sheet?
    /// Notes and folders gone from the live lists at once, while Core is told (and until its lists catch up).
    var hidden: Set<String> = []
    /// Notes gone from Trash at once (restored, deleted forever), while Core is told.
    var leavingTrash: Set<String> = []
    /// The page has the keyboard: Esc is the page's then (its `/` menu, `[[` picker, an input method), not Lore's.
    @ObservationIgnored var editorFocused = false
    /// The editor page speaks another bridge version than this build: no edit is taken from it, and the page says so.
    var pageMismatch = false
    /// The note card (All Notes) or drawer row that has keyboard focus: what ⌘⌫ acts on there (`trashTarget`).
    var focusedNote: String?
    /// Rename's title selection, sent with this note's document once the page has it (`afterDocument`).
    @ObservationIgnored var selectTitleOf: String?
    /// The card that was clicked, while it presses and the page rises in.
    var opening: String?
    /// Bumped when a new filter shows: the cards rise once more.
    private(set) var rise = 0
    /// This Core is older than Lore (its Lore routes answer 404): Lore shows one state with Retry, and nothing is made,
    /// opened or saved until a retry finds them (Retry, reopening Lore, or Core coming back). Set in `LoreModel+Today`.
    var coreLacksLore = false
    /// Why today's note couldn't be opened while no note is on the page: Lore says so (unreachable: it opens once Core
    /// is back). Set in `LoreModel+Today`.
    var todayFailure: CoreError?
    var todayFailed: Bool { todayFailure != nil }
    /// The today note opened for the first time: the page shows its one hint line.
    var firstRun = false
    var todayID: String?

    /// The bodies of notes opened, to draw a card's checklist and to open a note again at once.
    var bodies: [String: String] = [:]
    /// The Core version each opened note's body (`bodies`) is from: the base of an edit that arrives for a note after
    /// the page moved on (`edit(id:markdown:)`).
    @ObservationIgnored var bases: [String: Int] = [:]
    /// The last few versions' texts this Mac saw, per note: the merge base of typing the page did on an older one.
    @ObservationIgnored var seen: [String: [Int: String]] = [:]
    @ObservationIgnored var searchTask: Task<Void, Never>?
    @ObservationIgnored var shelfSearchTask: Task<Void, Never>?
    static let newFolderID = "new-folder"

    init(source: any LoreSource, defaults: UserDefaults = .standard, pending: PendingStore) {
        self.source = source
        self.defaults = defaults
        saver = NoteSaver(source: source, store: pending)
        drawerPinned = Prefs.loreDrawerPinned.read(defaults)
        saver.landed = { [weak self] id, note, text in self?.landed(id, note: note, text: text) }
        saver.overlapped = { [weak self] id in if self?.currentID == id { self?.sheet = .conflict } }
        saver.unkept = { [weak self] _ in
            self?.showToast(
                ToastItem("Unable to keep your changes on this Mac. They're kept until Lore quits.", kind: .warn))
        }
    }

    // MARK: What shows

    var loaded: Bool { source.loaded }
    var notes: [NoteItem] { source.notes.filter { !hidden.contains($0.id) && !hidden.contains($0.folderID ?? "") } }
    var trash: [NoteItem] { source.trash.filter { !leavingTrash.contains($0.id) } }
    /// Daily first, Templates last, the others in their order between.
    var folders: [NoteFolder] {
        let live = source.folders.filter { !hidden.contains($0.id) }
        return live.filter(\.isDaily) + live.filter { $0.kind == nil } + live.filter(\.isTemplates)
    }
    /// Notes a person writes: everything but the templates.
    var writing: [NoteItem] {
        let templates = Set(folders.filter(\.isTemplates).map(\.id))
        return notes.filter { !templates.contains($0.folderID ?? "") }
    }
    /// The today note's template when the person picked one in Settings (by id; an older setting by title other than
    /// Daily); nil is Core's Daily template (its stored role), so `/today` is asked without one.
    var todayTemplate: NoteItem? {
        let chosen = Prefs.loreTodayTemplate.read(defaults)
        guard !chosen.isEmpty, chosen != LoreWords.daily else { return nil }
        return templates.first { $0.id == chosen } ?? templates.first { $0.title == chosen }
    }

    var templates: [NoteItem] {
        guard let folder = folders.first(where: \.isTemplates) else { return [] }
        return notes.filter { $0.folderID == folder.id }.sorted { $0.title < $1.title }
    }
    var pinned: [NoteItem] { writing.filter(\.pinned) }
    /// The last notes changed, newest first.
    var recent: [NoteItem] { Array(writing.prefix(5)) }

    func note(_ id: String?) -> NoteItem? {
        guard let id else { return nil }
        if id == currentID, let current, !hidden.contains(id) {
            return notes.first { $0.id == id }.map { merge($0, into: current) } ?? current
        }
        return notes.first { $0.id == id }
    }

    /// A list's newer counts on the note last opened, keeping its body.
    private func merge(_ listed: NoteItem, into opened: NoteItem) -> NoteItem {
        var note = listed
        note.body = opened.body
        return note
    }

    func folder(_ id: String?) -> NoteFolder? { id.flatMap { id in folders.first { $0.id == id } } }
    /// A folder's notes; the templates by name, the others newest first.
    func notes(in folder: String) -> [NoteItem] {
        let list = notes.filter { $0.folderID == folder }
        return self.folder(folder)?.isTemplates == true ? list.sorted { $0.title < $1.title } : list
    }

    /// Notes in no folder (or in one that is gone): their own shelf in All Notes and group in the drawer, so every
    /// note has a home and the counts add up.
    var unfiled: [NoteItem] {
        let live = Set(folders.map(\.id))
        return writing.filter { note in note.folderID.map { !live.contains($0) } ?? true }
    }

    /// The drawer's key for the unfiled group (it opens and closes like a folder).
    static let unfiledID = "unfiled"

    var dailyFolder: NoteFolder? { folders.first(where: \.isDaily) }

    /// The folder New Note uses: the open note's (Templates aside), else Settings' default.
    var newNoteFolder: String? {
        if place == .page, let folder = folder(note(currentID)?.folderID), !folder.isTemplates, !folder.isDaily {
            return folder.id
        }
        let chosen = Prefs.loreDefaultFolder.read(defaults)
        return folder(chosen)?.id
    }

    // MARK: Opening

    /// Opens a note on the page; `remember` puts the one before it on Back. `stays`: All Notes or Trash stays up.
    func open(_ id: String, remember: Bool = true, stays: Bool = false) {
        if id == currentID {
            place = .page
            closeDrawerUnlessPinned()
            return
        }
        requested = id
        if let listed = notes.first(where: { $0.id == id }), let body = bodies[id] {
            var note = listed
            note.body = body
            show(note, remember: remember, stays: stays)
        }
        Task {
            do throws(CoreError) {
                let note = try await source.note(id)
                // Only the note asked for last takes the page; a page with unsaved text keeps it.
                guard requested == id else { return }
                if currentID == id, saver.pending[id] != nil || saver.isSending(id) {
                    coreVersion = note.version
                    coreBody = note.body ?? ""
                    return
                }
                show(note, remember: remember && currentID != id, stays: stays)
            } catch {
                if requested == id, currentID == nil { requested = nil }
                showToast(ToastItem("Unable to open the note. \(error.line)", kind: .error))
            }
        }
    }

    /// Puts a note (with its body) on the page.
    func show(_ note: NoteItem, remember: Bool, stays: Bool = false) {
        requested = note.id
        if note.id != currentID {
            if let currentID { saver.flushWaiting(currentID) }
            if remember, let currentID {
                backStack.append(currentID)
                forwardStack.removeAll()
            }
            historyPick = nil
            historyBody = nil
            dismissMerged()
            firstRun = false
            if selectTitleOf != note.id { selectTitleOf = nil }
        }
        currentID = note.id
        current = note
        coreVersion = note.version
        coreBody = note.body ?? ""
        bodies[note.id] = coreBody
        bases[note.id] = note.version
        sawText(note.id, note.version, note.body)
        // Text this Mac hasn't got into Core yet wins over Core's.
        setText(saver.pending[note.id]?.body ?? coreBody)
        if saver.conflicts[note.id] != nil { sheet = .conflict }
        if !stays { place = .page }
        defaults.set(note.id, forKey: Prefs.loreLastNote.key)
        if let folder = note.folderID { openFolders.insert(folder) }
        closeDrawerUnlessPinned()
        refreshSlide()
    }

    /// Keeps a version's text (the newest four per note), for typing that arrives based on it.
    func sawText(_ id: String, _ version: Int, _ body: String?) {
        guard let body else { return }
        var texts = seen[id] ?? [:]
        texts[version] = body
        if texts.count > 4, let oldest = texts.keys.min() { texts[oldest] = nil }
        seen[id] = texts
    }

    /// The page's text, and its word count with it.
    func setText(_ new: String) {
        text = new
        wordCount = LoreMarkdown.wordCount(new)
    }

    /// Loads a note's body for a card that shows it (today's checklist), once.
    func loadBody(_ id: String) async {
        guard bodies[id] == nil, let note = try? await source.note(id) else { return }
        bodies[id] = note.body
    }

    func goBack() {
        guard let id = backStack.popLast() else { return }
        if let currentID { forwardStack.append(currentID) }
        open(id, remember: false)
    }

    func goForward() {
        guard let id = forwardStack.popLast() else { return }
        if let currentID { backStack.append(currentID) }
        open(id, remember: false)
    }

    /// The open note went to Trash (here, or on another device): the page shows the note before it in Back that still
    /// exists, else the most recent note, else (`today`) today's. Back and Forward forget it.
    func leave(_ id: String, today: Bool = true) {
        guard id == currentID else { return }
        backStack.removeAll { $0 == id }
        forwardStack.removeAll { $0 == id }
        if let back = backStack.lastIndex(where: { note($0) != nil }) {
            let target = backStack[back]
            backStack.removeSubrange(back...)
            open(target, remember: false)
        } else if let recent = writing.first(where: { $0.id != id }) {
            open(recent.id, remember: false)
        } else if today {
            openToday()
        }
    }

    var canGoBack: Bool { !backStack.isEmpty }
    var canGoForward: Bool { !forwardStack.isEmpty }

    // MARK: Places

    func showAll(_ filter: ShelfFilter? = nil) {
        flush()
        if let filter { pick(filter) }
        place = .all
        closeDrawerUnlessPinned()
    }

    func showTrash() {
        flush()
        place = .trash
        trashSelection = trash.first?.id
        closeDrawerUnlessPinned()
    }

    func pick(_ filter: ShelfFilter) {
        guard filter != shelfFilter else { return }
        shelfFilter = filter
        rise += 1
    }

    /// A card: it presses, then the page rises in with its note.
    func openCard(_ id: String) {
        opening = id
        Task {
            try? await Task.sleep(for: .milliseconds(160))
            opening = nil
            open(id)
        }
    }

    // MARK: Drawer and slide-overs

    func toggleDrawer() {
        if drawerDocked { return }
        drawerShown.toggle()
    }

    func togglePin() {
        drawerPinned.toggle()
        drawerShown = false
    }

    func closeDrawerUnlessPinned() { if !drawerDocked { drawerShown = false } }

    func toggleFolder(_ id: String) {
        if openFolders.contains(id) { openFolders.remove(id) } else { openFolders.insert(id) }
    }

    func toggle(_ slide: Slide) {
        self.slide = self.slide == slide ? nil : slide
        if self.slide != .history { historyPick = nil }
        refreshSlide()
    }

    func closeSlide() {
        slide = nil
        historyPick = nil
        historyBody = nil
    }

    /// Loads what the open slide-over lists, for the note on the page.
    func refreshSlide() {
        guard let id = currentID, let slide else { return }
        Task {
            switch slide {
            case .outline: break
            case .linked:
                if let links = try? await source.backlinks(of: id), currentID == id {
                    linked = links.linked
                    mentions = links.mentions
                }
            case .history:
                if let list = try? await source.versions(of: id), currentID == id { showVersions(list) }
            }
        }
    }

    /// Picks a version in History: its changes show in the page.
    func pickVersion(_ n: Int?) {
        historyPick = n
        historyBody = nil
        historyBefore = nil
        guard let n, let id = currentID else { return }
        let before = versions.first { $0.n < n }?.n
        Task {
            do throws(CoreError) {
                let body = try await source.body(of: id, version: n)
                var older: String?
                if let before { older = try await source.body(of: id, version: before) }
                if historyPick == n {
                    historyBefore = older ?? ""
                    historyBody = body
                }
            } catch {
                showToast(ToastItem("Unable to load that version. \(error.line)", kind: .error))
            }
        }
    }

    /// The picked version's lines against the page: green what it added, red what it removed.
    var historyLines: [DiffLine] {
        guard let historyBody, let historyBefore else { return [] }
        // Every line, not hunks: the page shows the whole note.
        return DiffLine.lines(old: historyBefore, new: historyBody, context: 1_000_000).filter { $0.kind != .hunk }
    }
}
