import AinkradKit
import AinkradUI
import Foundation
import Observation

/// One screen's link to one terminal: the attachment, the surface, and every rule between them. Size goes before
/// replay; a resize waits for 450 ms of quiet; the last device to type sets the size, so while another did this screen
/// shows the terminal at that size ("Sized by another device") until you type; an attach that carried on from a known
/// offset (a reconnect, a reopen, an app restart) says "Resumed. Nothing was lost." The views only read it.
@MainActor @Observable
final class TerminalLink {
    enum State: Equatable {
        case attaching, attached, reconnecting
        case ended(TerminalExit)
        case gone

        /// Ended or gone: nothing more comes.
        var isOver: Bool {
            switch self {
            case .ended, .gone: true
            default: false
            }
        }
    }

    /// What lies over the screen for a moment.
    enum Note: Equatable {
        /// A reconnect carried on from where it stood: this many bytes caught up.
        case resumed(bytes: Int)
    }

    let id: String
    let surface: any TerminalEngine
    private(set) var state = State.attaching
    /// Another device typed last: the terminal keeps its size, shown inside this screen.
    private(set) var letterbox: (cols: Int, rows: Int)?
    private(set) var note: Note?
    /// Core closed the link because the machine went offline (it reconnects when the machine is back).
    private(set) var machineOffline = false

    @ObservationIgnored var onBell: () -> Void = {}
    /// Typing while the link is down goes nowhere: said once per outage.
    @ObservationIgnored var onUnsent: () -> Void = {}
    @ObservationIgnored private var saidUnsent = false
    /// What `sendOnAttach` holds until the link is up.
    @ObservationIgnored private var pending: [Data] = []
    /// Out of view: the socket is closed, the screen and where it stood are kept.
    @ObservationIgnored private(set) var resting = false
    /// Coming back from rest: nothing dropped, so nothing is "Resumed".
    @ObservationIgnored private var waking = false
    /// Where the screen stands in the output, to keep for the next screen of this terminal (an app restart too).
    @ObservationIgnored var onOffset: (UInt64) -> Void = { _ in }
    @ObservationIgnored private let attachment: TerminalAttachment
    @ObservationIgnored private let sleep: @Sendable (Duration) async throws -> Void
    /// Output that arrived before the screen had its size: drawn once it has one (or after `layoutWait`).
    @ObservationIgnored private var held: [(Data, Bool)] = []
    @ObservationIgnored private var sizing: Task<Void, Never>?
    @ObservationIgnored private var settle: Task<Void, Never>?
    @ObservationIgnored private var noteTimer: Task<Void, Never>?
    @ObservationIgnored private var sentSize: (cols: Int, rows: Int)?
    /// The offset an attach resumes from (a reconnect's last byte, or the one kept from an earlier screen); cleared
    /// when the ring no longer holds it. At `live`, the note says how much caught up.
    @ObservationIgnored private var resumeFrom: UInt64?
    /// Kept from an earlier screen of this terminal, for its first attach.
    @ObservationIgnored private var knownOffset: UInt64?
    /// Output bytes that reached the engine: the Ended card says "the output above stays" only when there is some.
    @ObservationIgnored private(set) var fed = 0
    #if DEBUG
    /// Output bytes that arrived (the debug `termstat:` probe).
    @ObservationIgnored private(set) var received = 0
    /// Settles that ran to their end (tests wait on it instead of a clock).
    @ObservationIgnored private(set) var settles = 0
    /// The last `keptSizes` sizes sent Core, with the path that sent each ("172x58 fit").
    @ObservationIgnored private(set) var sentSizes: [String] = []
    static let keptSizes = 10

    struct Stats: Equatable {
        var received, fed, held: Int
        var sizing: Bool
    }

    var stats: Stats { Stats(received: received, fed: fed, held: held.count, sizing: sizing != nil) }
    #endif

    /// How long the first layout is waited for before history is drawn at whatever size the screen has.
    @ObservationIgnored var layoutWait = TerminalMetrics.layoutWait

    /// How long a resize waits for quiet, and how long the note stays.
    static let settleTime = TerminalMetrics.settleTime
    static let noteTime = Duration.seconds(Motion.note)

    init(
        id: String, open: @escaping TerminalAttachment.Opener, local: TerminalAttachment.Opener? = nil,
        engine: any TerminalEngine = TerminalSurface(),
        knownOffset: UInt64? = nil,
        sleep: @escaping @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) }
    ) {
        self.id = id
        self.knownOffset = knownOffset
        self.sleep = sleep
        surface = engine
        attachment = TerminalAttachment(open: open, local: local, sleep: sleep)
        attachment.onEvent = { [weak self] in self?.handle($0) }
        surface.onInput = { [weak self] bytes, typed in
            if typed { self?.typed(bytes) } else { self?.answer(bytes) }
        }
        surface.onFit = { [weak self] in self?.fit($0, $1) }
        surface.onBell = { [weak self] in self?.onBell() }
    }

    func start() { attachment.start() }

    /// Tries to open the socket so far, and why the last failed (the debug `termstat:` probe).
    var attachAttempts: Int { attachment.attempts }
    var attachError: String? { attachment.lastError }
    var nextOffset: UInt64 { attachment.cursor.next }

    /// Closes the link here; the terminal keeps running.
    func detach() {
        if attachment.cursor.next > 0 { onOffset(attachment.cursor.next) }
        attachment.detach()
        surface.stop()
        sizing?.cancel()
        settle?.cancel()
        noteTimer?.cancel()
    }

    /// Out of view: closes the socket (Core no longer counts this screen as watching) and keeps the screen.
    func rest() {
        guard !resting, !state.isOver else { return }
        resting = true
        if attachment.cursor.next > 0 { onOffset(attachment.cursor.next) }
        attachment.rest()
        sizing?.cancel()
        sizing = nil
        settle?.cancel()
        settle = nil
        state = .attaching
    }

    /// Back in view: carries on from where the screen stood.
    func wake() {
        guard resting else { return }
        resting = false
        waking = true
        attachment.start()
    }

    /// "Try Now" while reconnecting.
    func retry() { attachment.retryNow() }

    /// "Take It Back": this screen sets the size again, as typing would.
    func takeBack() {
        guard letterbox != nil else { return }
        letterbox = nil
        surface.layoutMode(.fill)
        surface.layoutNow()
        sendSize(force: true, why: "take back")
        attachment.claim()
    }

    /// Typed or pasted bytes (also from the Running command menu's ⌃C and ⌃Z).
    func send(_ bytes: Data) { typed(bytes) }

    /// Bytes typed for the person as soon as the link is up (Hosts' Install on Host… types its command); at once when
    /// it is up already.
    func sendOnAttach(_ bytes: Data) {
        if state == .attached { attachment.send(bytes) } else { pending.append(bytes) }
    }

    // MARK: Events

    func handle(_ event: TerminalEvent) {
        switch event {
        case .attached(let resumed):
            state = .attached
            machineOffline = false
            saidUnsent = false
            // A new socket may get a stale "sized by another device": this screen's size goes again.
            sentSize = nil
            resumeFrom = resumed ? (waking ? nil : attachment.cursor.next) : knownOffset
            waking = false
            knownOffset = nil
            sizeFirst()
            for bytes in pending { attachment.send(bytes) }
            pending = []
        case .output(let data, let history):
            #if DEBUG
            received += data.count
            #endif
            draw(data, history: history)
        case .reset(let offset):
            // The ring moved on: the screen starts over; past where this screen stood, something was lost.
            if let from = resumeFrom, offset > from { resumeFrom = nil }
            held.removeAll()
            surface.reset()
        case .live(let offset):
            if let from = resumeFrom { show(.resumed(bytes: Int(offset - min(from, offset)))) }
            resumeFrom = nil
            onOffset(offset)
        case .size(let cols, let rows, let mine):
            // Before showing another device's size, Core learns this screen's (it applies once that device leaves or
            // this one types or takes it back).
            if !mine, letterbox == nil, sentSize == nil { sendSize(force: true, why: "before letterbox") }
            showSize(cols: cols, rows: rows, other: !mine)
        case .reconnecting(_, let offline):
            state = .reconnecting
            if offline { machineOffline = true }
        case .exited(let how):
            state = .ended(how)
            // Nobody sizes an ended terminal: its screen fills the well again.
            showSize(cols: 0, rows: 0, other: false)
        case .gone:
            state = .gone
        }
    }

    private func showSize(cols: Int, rows: Int, other: Bool) {
        if other, cols > 0, rows > 0 {
            letterbox = (cols, rows)
            surface.layoutMode(.letterbox(cols: cols, rows: rows))
        } else if letterbox != nil {
            letterbox = nil
            surface.layoutMode(.fill)
        }
    }

    /// History must land in an emulator that already has the screen's size, and Core must know that size before the
    /// shell redraws: output waits until the well has a real frame and the size is sent. Without one yet, the first fit
    /// (the well laid out) carries on, or at most `layoutWait` passes; past the wait, history is drawn but no size goes:
    /// a window in the background isn't laid out yet, and its zero-width well read as 2 columns, which Core applied and
    /// zsh redrew at. The first real fit sends it instead.
    private func sizeFirst() {
        sizing?.cancel()
        if surface.hasRealFrame { return frameReady() }
        sizing = Task { [weak self, sleep, layoutWait] in
            try? await sleep(layoutWait)
            guard let self, !Task.isCancelled else { return }
            if self.surface.hasRealFrame { return self.frameReady() }
            self.sizing = nil
            self.flush()
        }
    }

    /// The well has a real frame: its size goes (unless a fit is still settling, as a split's second pane animating
    /// in does: its settle sends the size, once), then the held output.
    private func frameReady() {
        sizing?.cancel()
        sizing = nil
        if settle == nil {
            surface.layoutNow()
            sendSize(force: true, why: "attach")
        }
        flush()
    }

    private func draw(_ data: Data, history: Bool) {
        guard sizing == nil else {
            held.append((data, history))
            return
        }
        fed += data.count
        surface.feed(data, history: history)
    }

    private func flush() {
        let pending = held
        held.removeAll()
        for (data, history) in pending {
            fed += data.count
            surface.feed(data, history: history)
        }
    }

    private func show(_ note: Note) {
        self.note = note
        noteTimer?.cancel()
        noteTimer = Task { [weak self, sleep] in
            try? await sleep(Self.noteTime)
            guard !Task.isCancelled else { return }
            self?.note = nil
        }
    }

    // MARK: Typing and size

    /// The emulator answering live output: only the screen that sets the size answers (another device's screen
    /// would answer twice), and an answer never takes the size.
    private func answer(_ bytes: Data) {
        guard state == .attached, letterbox == nil else { return }
        attachment.send(bytes)
    }

    private func typed(_ bytes: Data) {
        guard state == .attached else {
            if !saidUnsent, !state.isOver {
                saidUnsent = true
                onUnsent()
            }
            return
        }
        // Typing here takes the size back: this screen fills its well and Core applies its size (the last typist).
        if letterbox != nil { takeBack() }
        attachment.send(bytes)
    }

    /// A well animating open, closed or into a split resizes every frame, and each resize makes the shell redraw its
    /// prompt: the size goes once it has settled.
    private func fit(_ cols: Int, _ rows: Int) {
        guard cols > 0, rows > 0 else { return }
        settle?.cancel()
        settle = Task { [weak self, sleep] in
            try? await sleep(Self.settleTime)
            guard !Task.isCancelled else { return }
            self?.settle = nil
            self?.sendSize(force: false, why: "fit")
            #if DEBUG
            self?.settles += 1
            #endif
        }
        // Waiting for the well's first real frame: this fit is it.
        if sizing != nil, surface.hasRealFrame { frameReady() }
    }

    /// The fewest columns and rows a size Core gets may have: anything less comes from a frame that isn't real.
    static let leastCols = 20
    static let leastRows = 5

    /// Sends this screen's size, only from a real frame; `why` names the path, for the probe.
    private func sendSize(force: Bool, why: String) {
        guard state == .attached, letterbox == nil, surface.hasRealFrame else { return }
        let size = surface.size
        guard size.cols >= Self.leastCols, size.rows >= Self.leastRows,
            force || sentSize.map({ $0 != size }) ?? true
        else { return }
        sentSize = size
        #if DEBUG
        sentSizes = Array((sentSizes + ["\(size.cols)x\(size.rows) \(why)"]).suffix(Self.keptSizes))
        #endif
        attachment.resize(cols: size.cols, rows: size.rows)
    }
}
