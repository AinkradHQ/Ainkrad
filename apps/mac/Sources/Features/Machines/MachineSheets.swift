import AinkradKit
import AinkradUI
import SwiftUI

/// Add Machine (the mockup's B sheet, `addSheet`): the small map, Core and the machine to come, which carries the
/// state (your machine, waiting to join, joined, the code expired); one install line with the code built in and Copy;
/// what to do with it. No Linux or macOS choice: the same line works on both.
struct AddMachineSheet: View {
    @Environment(MachinesModel.self) private var model

    var body: some View {
        let flow = model.join ?? JoinFlow(known: nil)
        CoreSheet(
            "Add Machine", symbol: nil, subtitle: "Run one line on the computer you want AI Sessions to run on.",
            width: Self.width
        ) {
            VStack(alignment: .leading, spacing: Space.s4) {
                // The small map carries the state; a change crossfades its far node and redraws the link.
                Self.clock(flow) { phase, now in
                    map(phase, flow: flow, now: now)
                        .id(Self.key(phase))
                        .transition(.opacity)
                        .coreAnimation(Motion.out(Motion.ui), value: Self.key(phase))
                }
                if let install = flow.install {
                    VStack(alignment: .leading, spacing: Space.s2) {
                        Self.clock(flow) { phase, _ in
                            CoreCommand(install, oneLine: true) { model.copied() }
                                .opacity(phase == .expired ? MapInk.expired : 1)
                                .coreAnimation(Motion.out(Motion.ui), value: phase == .expired)
                                .disabled(phase == .expired)
                        }
                        Text(
                            "Paste it in a terminal on that computer (Linux or Mac), or over SSH. It installs the runner and starts it as a service."
                        )
                        .coreFont(size: MacTextSize.detail).foregroundStyle(GlassInk.tertiary)
                        .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
        } footer: {
            Self.clock(flow) { phase, _ in footer(phase) }
        }
        // Joined, Esc is Done (the other states have Cancel on Esc already).
        .background {
            if case .joined = model.join?.phase() {
                Button("Done") { model.finishJoin(open: false) }.keyboardShortcut(.cancelAction)
                    .coreHiddenShortcuts(active: true)
            }
        }
        .onChange(of: model.stores.runners.records.map(\.id)) { model.noticeJoin() }
        .onChange(of: model.stores.runners.loaded) { model.noticeJoin() }
    }

    /// The mockup's sheet width.
    static let width: CGFloat = 560

    /// Only what depends on the phase reads the clock: the minutes left and the code running out need a tick every
    /// 5 s, the rest of the sheet doesn't redraw with it.
    private static func clock(
        _ flow: JoinFlow, @ViewBuilder _ content: @escaping (JoinFlow.Phase, Date) -> some View
    ) -> some View {
        TimelineView(.periodic(from: .now, by: 5)) { context in content(flow.phase(now: context.date), context.date) }
    }

    private static func key(_ phase: JoinFlow.Phase) -> String {
        switch phase {
        case .making, .ready: "ready"
        case .waiting: "waiting"
        case .joined: "joined"
        case .expired: "expired"
        case .failed: "failed"
        }
    }

    @ViewBuilder private func map(_ phase: JoinFlow.Phase, flow: JoinFlow, now: Date) -> some View {
        switch phase {
        case .joined(let id):
            let runner = model.stores.runners[id]
            let ready = runner.map { model.agents(of: $0).count(where: \.ready) } ?? 0
            MiniMap(link: .live) {
                MiniNode(
                    symbol: MachineKind(platform: runner?.platform ?? "").symbol, title: runner?.name ?? "Your machine",
                    detail: "Online · \(MachineFacts.plural(ready, "agent")) ready", online: true)
            }
        case .expired:
            MiniMap(link: .dead) {
                MiniNode(
                    symbol: "exclamationmark.triangle", title: "The code expired",
                    detail: "Make a new one, then run the new line", hue: .amber, ghost: true, amber: true)
            }
        case .failed(let why):
            MiniMap(link: .dead) {
                MiniNode(
                    symbol: "exclamationmark.triangle", title: "Unable to make a code", detail: why, hue: .amber,
                    ghost: true, amber: true)
            }
        case .waiting:
            MiniMap(link: .ghost(running: true)) {
                MiniNode(
                    symbol: "desktopcomputer", title: "Waiting to join…",
                    detail: "The code works for another \(flow.minutesLeft(now: now)) min", ghost: true)
            }
        case .ready, .making:
            MiniMap(link: .ghost(running: false)) {
                MiniNode(
                    symbol: "desktopcomputer", title: "Your machine",
                    detail: phase == .making ? "Making a code…" : "Shows up here when it joins · code works 10 min",
                    ghost: true)
            }
        }
    }

    @ViewBuilder private func footer(_ phase: JoinFlow.Phase) -> some View {
        switch phase {
        case .joined(let id):
            CoreDialogFooter(
                cancel: nil, primary: CoreAction("Done", key: .primary) { model.finishJoin(open: false) },
                alternate: CoreAction("Open \(model.stores.runners[id]?.name ?? "Machine")") {
                    model.finishJoin(open: true)
                })
        case .expired, .failed:
            CoreDialogFooter(
                cancel: CoreAction("Cancel", key: .cancel) { model.join = nil },
                primary: CoreAction("New Code", key: .primary) { Task { await model.makeCode() } })
        default:
            CoreDialogFooter(cancel: CoreAction("Cancel", key: .cancel) { model.join = nil }, primary: nil)
        }
    }
}

/// Remove Machine… and Revoke… (the mockup's `confirmHTML`): what happens, the small map with its link cut, Cancel and
/// the red action. A sheet of AinkradUI's own (`coreConfirm` holds no picture); the red action takes ⌘⏎, so Return is
/// never a trap.
struct CutConfirm<Target: View>: View {
    let title: String
    let message: String
    let action: String
    let cancel: () -> Void
    let confirm: () -> Void
    @ViewBuilder let target: Target

    var body: some View {
        CoreSheet(title, symbol: nil, subtitle: message) {
            MiniMap(link: .cut) { target }
        } footer: {
            CoreDialogFooter(
                cancel: CoreAction("Cancel", key: .cancel, run: cancel),
                primary: CoreAction(action, key: .command, run: confirm), danger: true)
        }
    }
}

/// Log In… for an agent that isn't ready: the CLI command that logs in, with Copy. Core keeps the login for every
/// machine. (Logging in from the app itself comes with E3-7.)
struct AgentLoginSheet: View {
    let agent: Components.Schemas.AgentInfo
    @Environment(MachinesModel.self) private var model

    var body: some View {
        CoreSheet(
            "Log In to \(agent.name)", symbol: "key",
            subtitle: "Run it on any computer with the Ainkrad CLI. Core keeps the login for every machine."
        ) {
            CoreCommand("ainkrad login \(agent.id)", oneLine: true)
        } footer: {
            CoreDialogFooter(cancel: nil, primary: CoreAction("Done", key: .primary) { model.loggingIn = nil })
        }
        // Esc closes it too: there is nothing to cancel.
        .background {
            Button("Close") { model.loggingIn = nil }.keyboardShortcut(.cancelAction).coreHiddenShortcuts(active: true)
        }
    }
}
