import AinkradKit
import AinkradUI
import SwiftUI

/// One terminal's screen with what lies over it: Reconnecting, Resumed, Sized by another device, Ended and Machine
/// offline. Overlays fade (Reduce Motion too); the output under them dims but stays. Used by Terminals and by an AI
/// Session's Terminal tab.
struct TerminalWell: View {
    let item: TerminalItem
    var place: TerminalPlace = .app
    /// The other pane of a split: its text dims.
    var dimmed = false
    @Environment(TerminalsModel.self) private var model
    @Environment(ShellModel.self) private var shell
    @Environment(\.accessibilityReduceMotion) private var reduce
    @AppStorage(Prefs.terminalTheme) private var theme: TerminalTheme
    @AppStorage(Prefs.terminalFont) private var font: TerminalFont
    @AppStorage(Prefs.terminalSize) private var size: Int
    @AppStorage(Prefs.terminalCursor) private var cursor: CursorShape
    @AppStorage(Prefs.terminalBlink) private var blink: Bool
    /// Its screen's link: asked for when the well appears (or shows another terminal), never while drawing.
    @State private var held: TerminalLink?

    /// Only this terminal's own link: a well reused for another terminal never shows the last one's screen.
    private var link: TerminalLink? { held?.id == item.id ? held : nil }

    private var style: TerminalStyle {
        TerminalStyle(
            theme: theme, font: font,
            size: min(max(size, Prefs.terminalSizes.lowerBound), Prefs.terminalSizes.upperBound),
            cursor: cursor, blink: blink && !reduce)
    }

    var body: some View {
        let cover = Cover(item: item, link: link, machineOnline: model.machine(item.machineID)?.online ?? true)
        ZStack {
            if let link {
                TerminalScreen(engine: link.surface, style: style)
                    .opacity(cover.dims ?? (dimmed ? TerminalMetrics.otherPane : 1))
                    .onAppear { if place == .app, model.paneID == item.id { link.surface.focus() } }
                    .onChange(of: model.paneID) { _, id in if id == item.id { link.surface.focus() } }
            } else {
                TerminalColors.color(style.colors.background)
            }
            overlay(cover, link: link)
            if let closes = item.closesAt, cover == .none {
                TimelineView(.everyMinute) { context in
                    CoreNotice(
                        symbol: "clock", title: TerminalIdle.words(closes, now: context.date), tone: .caution,
                        floating: true
                    ) {
                        Button("Keep Open") { model.keepOpen(item.id) }
                            .buttonStyle(CoreButtonStyle(.secondary, size: .small))
                    }
                }
                .padding(Space.s3)
                .frame(maxHeight: .infinity, alignment: .top)
                .transition(.opacity)
            }
        }
        .background(TerminalColors.color(style.colors.background), in: coreShape(Radius.cardMac))
        // The bell on the screen you're looking at: one soft wash, never a loop.
        .coreFlash(model.flashes[item.id], radius: Radius.cardMac)
        .clipShape(coreShape(Radius.cardMac))
        .coreAnimation(Motion.out(Motion.ui), value: cover)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Terminal \(item.title)")
        .task(id: item.id) { held = model.link(item.id, in: place) }
    }

    /// What lies over the screen, as the notices every app uses (`CoreNotice`), on glass so they read over the text:
    /// a passing note at the top, what needs an answer in the middle, the Ended bar along the bottom.
    @ViewBuilder private func overlay(_ cover: Cover, link: TerminalLink?) -> some View {
        let machine = model.machine(item.machineID)
        switch cover {
        case .none: EmptyView()
        case .resumed(let bytes):
            CoreNotice(
                symbol: "checkmark.circle", title: "Resumed. Nothing was lost.",
                text: bytes > 0
                    ? "\(ByteCountFormatter.string(fromByteCount: Int64(bytes), countStyle: .file)) caught up" : "",
                tone: .positive, floating: true
            )
            .fixedSize()
            .padding(Space.s3)
            .frame(maxHeight: .infinity, alignment: .top)
            .transition(.opacity)
        case .reconnecting:
            CoreNotice(
                symbol: "arrow.triangle.2.circlepath", title: "Reconnecting to \(machine?.name ?? "the machine")…",
                text: "It keeps running on the machine. Output catches up when the link is back.", tone: .caution,
                floating: true
            ) {
                Button("Try Now") { link?.retry() }.buttonStyle(CoreButtonStyle(.secondary, size: .small))
            }
            .frame(maxWidth: TerminalMetrics.overlayCard)
            .padding(Space.s6)
            .transition(.opacity)
        case .letterbox(let cols, let rows):
            CoreNotice(
                symbol: "rectangle.on.rectangle", title: "Sized by another device",
                text: "Another device typed last, so the terminal is \(cols)×\(rows). Type here to take it back.",
                floating: true
            ) {
                Button("Take It Back") { link?.takeBack() }.buttonStyle(CoreButtonStyle(.secondary, size: .small))
            }
            .padding(Space.s3)
            .frame(maxHeight: .infinity, alignment: .bottom)
            .transition(.opacity)
        case .offline:
            CoreNotice(
                symbol: "wifi.slash", title: "\(machine?.name ?? "The machine") is offline",
                text:
                    "Last seen \(machine?.lastSeen.map { RelativeAge.ago($0, now: .now) } ?? "just now"). The terminal "
                    + "comes back as it was if the machine reconnects without restarting.",
                tone: .caution, floating: true
            ) {
                Button("Show in Machines") { model.showMachine(item.machineID) }
                    .buttonStyle(CoreButtonStyle(.secondary, size: .small))
            }
            .frame(maxWidth: TerminalMetrics.overlayCard)
            .padding(Space.s6)
            .transition(.opacity)
        case .ended(let how):
            let look = TerminalLook.ended(how)
            let shown = (link?.stats.fed ?? 0) > 0
            let line = Self.endedLine(how, machine: machine?.name, error: how.error ?? item.error, outputShown: shown)
            let last = shown || item.lastLine.isEmpty ? "" : "\nLast line: \(item.lastLine)"
            CoreNotice(
                symbol: look.tone == .amber ? "exclamationmark.triangle" : Route.terminals.symbol, title: look.word,
                text: line + last, tone: look.tone == .amber ? .caution : .neutral, floating: true
            ) {
                Button {
                    if place == .app { model.restart(item.id) } else { model.restartInPanel(item.id) }
                } label: {
                    Label("Restart in Same Folder", systemImage: "arrow.clockwise")
                }
                .buttonStyle(CoreButtonStyle(.prominent, size: .small, busy: model.creating))
                if place == .app {
                    Button("Close") { model.remove(item.id, undo: true) }.buttonStyle(CoreButtonStyle(size: .small))
                }
            }
            .padding(Space.s3)
            .frame(maxHeight: .infinity, alignment: .bottom)
            .transition(.opacity)
        }
    }

    /// The Ended bar's line: what is next. Core keeps no output, so it promises only what is on screen already.
    static func endedLine(_ how: TerminalExit, machine: String?, error: String?, outputShown: Bool) -> String {
        let next =
            outputShown
            ? "The output above stays until you close it."
            : "The shell is gone. Restart in the same folder, or close it."
        switch how.reason {
        case "machine_restarted":
            return "\(machine ?? "Its machine") restarted, and its terminals ended with it. \(next)"
        case "failed": return error ?? "It couldn't start on the machine. Restart in the same folder, or close it."
        default: return next
        }
    }
}

/// What covers a screen, most important first.
enum Cover: Equatable {
    case none
    case resumed(bytes: Int)
    case reconnecting
    case letterbox(cols: Int, rows: Int)
    case offline
    case ended(TerminalExit)

    /// `machineOnline`: what Machines says. A refused attach right after Core restarts reads as an offline machine
    /// while its machine is linking again; it is Reconnecting until Machines agrees the machine is offline.
    @MainActor init(item: TerminalItem, link: TerminalLink?, machineOnline: Bool = false) {
        if case .ended(let how) = item.state {
            self = .ended(how)
        } else if case .ended(let how) = link?.state {
            self = .ended(how)
        } else if item.state == .machineOffline
            || link?.machineOffline == true && link?.state == .reconnecting && !machineOnline
        {
            self = .offline
        } else if link?.state == .gone {
            self = .ended(TerminalExit(reason: "ended"))
        } else if link?.state == .reconnecting {
            self = .reconnecting
        } else if let box = link?.letterbox {
            self = .letterbox(cols: box.cols, rows: box.rows)
        } else if case .resumed(let bytes) = link?.note {
            self = .resumed(bytes: bytes)
        } else {
            self = .none
        }
    }

    /// How much the output under it dims, or nil when it doesn't.
    var dims: Double? {
        switch self {
        case .reconnecting, .offline: TerminalMetrics.dimCovered
        case .ended: TerminalMetrics.dimEnded
        default: nil
        }
    }
}
