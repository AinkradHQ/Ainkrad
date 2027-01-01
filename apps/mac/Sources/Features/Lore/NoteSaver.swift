import AinkradKit
import Foundation
import Observation

/// Lore's saving, per note, with nothing lost: every edit is kept on disk (`PendingStore`) until Core has it; each note
/// has at most one save in flight, against the version its text was edited from, and when it lands with more typed
/// since, the rest goes on top of the new version. A merge Core made is rebased into the newer typing here; an overlap
/// waits for the person (on whichever note it is, shown when that note is open). Offline and other passing failures
/// try again every 30 seconds; a refusal (in Trash, a bad text) stops and says Core's words.
@MainActor @Observable
final class NoteSaver {
    typealias Entry = PendingStore.Entry

    let source: any LoreSource
    private(set) var store: PendingStore
    /// Unsaved text per note, kept on disk too.
    private(set) var pending: [String: Entry]
    private(set) var states: [String: LoreModel.SaveState] = [:]
    /// Core's words for a save it refused.
    private(set) var problems: [String: String] = [:]
    private(set) var conflicts: [String: NoteConflict] = [:]
    /// The merged notice, per note, until dismissed.
    private(set) var merges: [String: SaveOutcome.Merge] = [:]

    /// A note's text in Core moved on (saved, merged, rebased): its note when Core answered with one, and the text the
    /// page should hold now (nil: keep the page as it is).
    @ObservationIgnored var landed: (String, NoteItem?, String?) -> Void = { _, _, _ in }
    /// An overlap arrived for a note.
    @ObservationIgnored var overlapped: (String) -> Void = { _ in }
    /// The disk refused a write: the text is only in memory.
    @ObservationIgnored var unkept: (String) -> Void = { _ in }
    @ObservationIgnored var settle: Duration = Prefs.loreSaveSettle
    @ObservationIgnored var retryEvery: Duration = Prefs.loreRetryEvery

    @ObservationIgnored private var inFlight: Set<String> = []
    /// Failures worth another try on their own (offline, a server hiccup).
    @ObservationIgnored private var retryable: Set<String> = []
    @ObservationIgnored private var timers: [String: Task<Void, Never>] = [:]
    @ObservationIgnored private var retryTask: Task<Void, Never>?
    /// Notes in Trash or deleted: nothing is sent for them (their text stays kept until Restore, or goes with them).
    @ObservationIgnored private var parked: Set<String> = []
    /// Per note, the versions this Mac's own saves made one after another with nothing from elsewhere between, and the
    /// last one's text: text typed on any of them was typed on the last.
    @ObservationIgnored private var own: [String: (from: Int, to: Int, body: String)] = [:]
    /// `flushAndWait`s, per note, until nothing of it is in flight.
    @ObservationIgnored private var idleWaiters: [String: [CheckedContinuation<Void, Never>]] = [:]

    init(source: any LoreSource, store: PendingStore) {
        self.source = source
        self.store = store
        pending = store.load()
        for id in pending.keys { states[id] = .saving }
    }

    func isSending(_ id: String) -> Bool { inFlight.contains(id) }

    /// Whether the note's text is waiting out the pause after typing, or on its way to Core.
    func isBusy(_ id: String) -> Bool { timers[id] != nil || inFlight.contains(id) }
    /// Any note's (quitting waits only then).
    var busy: Bool { !timers.isEmpty || !inFlight.isEmpty }

    /// Keeps text in `store` from now on (another Core's folder): what was kept for the old one stays in its folder,
    /// for when this Mac talks to it again, and is never sent here.
    func use(_ store: PendingStore) {
        guard store.folder != self.store.folder else { return }
        timers.values.forEach { $0.cancel() }
        timers = [:]
        retryable = []
        self.store = store
        pending = store.load()
        states = [:]
        problems = [:]
        conflicts = [:]
        merges = [:]
        own = [:]
        for id in pending.keys { states[id] = .saving }
    }
    /// A failed save of this note will be tried again on its own (offline, a server hiccup); a refusal or an overlap
    /// won't.
    func retries(_ id: String) -> Bool { retryable.contains(id) }

    // MARK: Editing

    /// A note's text changed on this Mac: kept on disk at once, sent a moment after the typing pauses. `base` and
    /// `baseBody` are Core's version and text as the page loaded them (used only when nothing was pending).
    /// `rebase`: the page said which version it typed on, so that is the base even over what was kept (the page took a
    /// newer text since). A page that hasn't heard yet that its last words became a new version still names the one
    /// before: its typing goes on the new one, or Core would take this Mac's next save for a second writer.
    func edit(_ id: String, body: String, base: Int, baseBody: String, rebase: Bool = false) {
        guard !parked.contains(id) else { return }
        var (base, baseBody) = (base, baseBody)
        if rebase, let mine = own[id], mine.from <= base, base < mine.to { (base, baseBody) = (mine.to, mine.body) }
        var entry = pending[id] ?? Entry(id: id, body: body, base: base, baseBody: baseBody, editedAt: .now)
        if rebase, entry.base != base, !inFlight.contains(id) {
            entry.base = base
            entry.baseBody = baseBody
        }
        guard entry.body != body || pending[id] == nil else { return }
        entry.body = body
        entry.editedAt = .now
        keep(entry)
        if conflicts[id] == nil {
            states[id] = .saving
            problems[id] = nil
        }
        timers[id]?.cancel()
        timers[id] = Task { [weak self, settle] in
            try? await Task.sleep(for: settle)
            guard !Task.isCancelled else { return }
            self?.flush(id)
        }
    }

    private func keep(_ entry: Entry) {
        pending[entry.id] = entry
        if !store.write(entry) { unkept(entry.id) }
    }

    private func forget(_ id: String) {
        pending[id] = nil
        store.remove(id)
    }

    // MARK: Sending

    /// Sends a note's pending text now (unless a save of it is in flight: that one's landing sends the rest).
    func flush(_ id: String) {
        timers[id]?.cancel()
        timers[id] = nil
        guard let entry = pending[id], conflicts[id] == nil, !inFlight.contains(id), !parked.contains(id) else {
            return
        }
        inFlight.insert(id)
        retryable.remove(id)
        if states[id] != .offline { states[id] = .saving }
        Task { await send(entry) }
    }

    /// Sends now what is waiting out the pause after typing (leaving a note); a stopped or failed save stays as it is.
    func flushWaiting(_ id: String) {
        if timers[id] != nil { flush(id) }
    }

    /// Every note with text pending (launch, coming back online).
    func flushAll() { for id in pending.keys { flush(id) } }

    /// Sends and waits until the note has nothing in flight (before moving it to Trash).
    func flushAndWait(_ id: String) async {
        flush(id)
        guard inFlight.contains(id) else { return }
        await withCheckedContinuation { idleWaiters[id, default: []].append($0) }
    }

    /// A save of `id` finished: whoever waits for the note to be idle goes on, unless another save of it went out.
    private func settled(_ id: String) {
        guard !inFlight.contains(id) else { return }
        idleWaiters.removeValue(forKey: id)?.forEach { $0.resume() }
    }

    // MARK: Trash

    /// The note went to Trash: nothing more is sent for it (no timer, no retry, no flush), its text kept for Restore.
    func park(_ id: String) {
        parked.insert(id)
        timers.removeValue(forKey: id)?.cancel()
        retryable.remove(id)
    }

    /// Restored: what it kept goes to Core again.
    func unpark(_ id: String) {
        guard parked.remove(id) != nil else { return }
        if pending[id] != nil { flush(id) }
    }

    /// Deleted for good: its kept text goes too, on disk and in memory.
    func discard(_ id: String) {
        park(id)
        forget(id)
        own[id] = nil
        states[id] = nil
        problems[id] = nil
        conflicts[id] = nil
        merges[id] = nil
    }

    private func send(_ sent: Entry) async {
        let id = sent.id
        let outcome: SaveOutcome
        do throws(CoreError) {
            outcome = try await source.save(id, body: sent.body, baseVersion: sent.base)
        } catch {
            inFlight.remove(id)
            // A note sent to Trash or deleted meanwhile: its answer (a 404, a 409) says nothing about this Core.
            if !parked.contains(id) { await failed(sent, error) }
            settled(id)
            return
        }
        inFlight.remove(id)
        defer { settled(id) }
        switch outcome {
        case .saved(let note): saved(sent, note, merge: nil)
        case .merged(let note, let merge): saved(sent, note, merge: merge)
        case .conflict(let overlap): hold(sent, overlap)
        }
    }

    private func saved(_ sent: Entry, _ note: NoteItem, merge: SaveOutcome.Merge?) {
        let id = sent.id
        let core = note.body ?? sent.body
        if let merge {
            merges[id] = merge
            own[id] = nil
        } else {
            own[id] = (own[id].flatMap { $0.to == sent.base ? $0.from : nil } ?? sent.base, note.version, core)
        }
        guard var now = pending[id], now.body != sent.body else {
            // Nothing typed since: Core has it all; the page shows Core's text (with another device's lines merged in).
            forget(id)
            states[id] = .saved
            problems[id] = nil
            landed(id, note, core)
            return
        }
        // Typed since: the rest goes on top of the version Core just made.
        if merge == nil {
            now.base = note.version
            now.baseBody = core
            landed(id, note, nil)
        } else if let rebased = LineMerge.text(LineMerge.merge(base: sent.body, ours: now.body, theirs: core)) {
            // Core merged another device's lines into what was sent: they go into the newer typing here too, so the
            // next save doesn't take them out again.
            now.body = rebased
            now.base = note.version
            now.baseBody = core
            landed(id, note, rebased)
        } else {
            // The newer typing overlaps the merged lines: keep the old base, so Core merges again (or asks).
            landed(id, note, nil)
        }
        keep(now)
        flush(id)
    }

    private func hold(_ sent: Entry, _ overlap: Overlap) {
        conflicts[sent.id] = NoteConflict(noteID: sent.id, base: sent.baseBody, overlap: overlap)
        states[sent.id] = .failed
        problems[sent.id] = nil
        overlapped(sent.id)
    }

    private func failed(_ sent: Entry, _ error: CoreError) async {
        let id = sent.id
        switch error {
        case .unreachable:
            states[id] = .offline
            retryLater(id)
        case .unexpected(status: 404):
            // A Core without this route (older than Lore): trying again changes nothing.
            stop(id, error.line)
        case .unexpected, .runnerOffline, .runnerTimeout, .rateLimited:
            states[id] = .failed
            retryLater(id)
        case .conflict(let message):
            // A plain 409: the note is in Trash, or Core's version is newer than this Mac thinks. Look, never loop.
            guard let head = try? await source.note(id) else {
                stop(id, message)
                return
            }
            if head.deletedAt != nil {
                stop(id, message)
            } else {
                hold(
                    sent,
                    Overlap(
                        theirs: head.body ?? "", version: head.version, device: "another device", at: head.updatedAt))
            }
        default:
            stop(id, error.line)
        }
    }

    /// Core refused: the text stays here, Core's words show, and nothing is tried again on its own.
    private func stop(_ id: String, _ words: String) {
        states[id] = .failed
        problems[id] = words
    }

    private func retryLater(_ id: String) {
        retryable.insert(id)
        guard retryTask == nil else { return }
        retryTask = Task { [weak self, retryEvery] in
            try? await Task.sleep(for: retryEvery)
            guard !Task.isCancelled, let self else { return }
            retryTask = nil
            for id in retryable { flush(id) }
        }
    }

    // MARK: The person

    /// Retry (the notice, the status): send now, whatever stopped it.
    func retry(_ id: String) {
        problems[id] = nil
        flush(id)
    }

    /// The overlap resolved against the page's text now: saved on top of Core's version.
    func resolve(_ id: String, current: String, keep choice: LineMerge.Keep) {
        guard let conflict = conflicts[id] else { return }
        let text = conflict.resolved(current, keep: choice)
        conflicts[id] = nil
        keep(
            Entry(id: id, body: text, base: conflict.overlap.version, baseBody: conflict.overlap.theirs, editedAt: .now)
        )
        states[id] = .saving
        landed(id, nil, text)
        flush(id)
    }

    func dismissMerge(_ id: String) { merges[id] = nil }
}
