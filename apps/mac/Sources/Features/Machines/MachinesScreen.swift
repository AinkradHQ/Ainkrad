import AinkradKit
import AinkradUI
import SwiftUI

/// Machines (Ahmed, 2026-12-13, the approved mockup `Designs/rebuild/machines`, "B · Network map"): Core in the middle,
/// its machines and apps around it, a details panel for the one picked, and a machine's page once opened. Below
/// `MachinesLayout.wide` offered, the map becomes a tree and the panel pops up over it. ⌃⌘M adds a machine (from
/// anywhere); ⌥⌘F finds one and ⌘[ goes back only while this window has focus.
struct MachinesScreen: View {
    @Environment(MachinesModel.self) private var model
    @Environment(ShellModel.self) private var shell
    @FocusState private var searchFocused: Bool
    @Environment(\.accessibilityReduceMotion) private var reduce
    /// Shared by a machine's node on the map and in its page's strip: opening it moves the node up into the strip.
    @Namespace private var space

    /// Machines' own Esc closer (ahead of the shell's, which leaves full screen): cancels a rename, closes the panel,
    /// clears the search. Off while the search field has the cursor: its own Esc clears it first.
    @State private var escape: Int?
    /// Settings → Machines → Open Machines as: the map, or the list (the tree the map becomes when narrow).
    @AppStorage(Prefs.machinesView) private var layout: MachinesView

    var body: some View {
        // "last seen 2 min ago" and the like tick once a minute.
        TimelineView(.everyMinute) { _ in
            // Pulses and lights move only while Machines is in front (and, as every loop, while it can be seen).
            content.corePausesLoops(shell.route != .machines || !shell.stripInFront)
        }
        .onAppear {
            escape = CoreEscape.shared.push { [model, shell] in
                guard shell.takesKeys(.machines), !model.searching else { return false }
                if model.renaming != nil {
                    model.renaming = nil
                } else if model.selected != nil {
                    model.selected = nil
                } else if !model.query.isEmpty {
                    model.query = ""
                } else {
                    return false
                }
                return true
            }
        }
        .onChange(of: searchFocused) { model.searching = searchFocused }
        .onDisappear {
            if let escape { CoreEscape.shared.remove(escape) }
            escape = nil
        }
    }

    private var content: some View {
        // The layout follows the width the window or tile offers, never its own (see ProjectPage).
        // Pulses and marching dashes run only while Machines is the focused window: each frame re-lays out the window.
        GeometryReader { proxy in
            Group {
                if let id = model.open, let runner = model.stores.runners[id] {
                    MachinePlace(runner: runner, width: proxy.size.width).transition(.opacity)
                } else {
                    overview(proxy.size).transition(.opacity)
                }
            }
            .frame(width: proxy.size.width, height: proxy.size.height, alignment: .topLeading)
            .clipped()
            // Reduce Motion: the node doesn't fly into the strip; the screens crossfade.
            .environment(\.machineSpace, reduce ? nil : space)
            .animation(Motion.calm(Motion.out(Motion.move), reduce), value: model.open)
        }
        .background { keys }
        // Devices load with each connection (launch, reconnect, a new pairing), not once before one exists.
        .task(id: model.connectionID) { await model.loadDevices() }
        // A machine removed elsewhere can't stay open.
        .onChange(of: model.stores.runners.records.map(\.id)) { model.dropStale() }
        .onChange(of: shell.addMachineRequest, initial: true) { model.answerAddMachine(shell.addMachineRequest) }
        .coreModal(isPresented: shown(\.join)) { AddMachineSheet() }
        .coreModal(isPresented: shown(\.removing)) { if let runner = model.removing { removeConfirm(runner) } }
        .coreModal(isPresented: shown(\.revoking)) { if let device = model.revoking { revokeConfirm(device) } }
    }

    private func removeConfirm(_ runner: Runner) -> some View {
        let slots = model.slots(runner)
        return CutConfirm(
            title: "Remove \(runner.name)?", message: removeMessage, action: "Remove Machine",
            cancel: { model.removing = nil },
            confirm: {
                model.removing = nil
                Task { await model.remove(runner) }
            }
        ) {
            MiniNode(
                symbol: MachineKind(platform: runner.platform, memoryMb: runner.memoryMb).symbol, title: runner.name,
                detail: runner.online ? MachineFacts.busyLine(runner, slots: slots, short: true) : "Offline")
        }
    }

    private func revokeConfirm(_ device: Device) -> some View {
        CutConfirm(
            title: "Revoke \(device.name)?", message: "It signs out and needs a new code to connect again.",
            action: "Revoke", cancel: { model.revoking = nil },
            confirm: {
                model.revoking = nil
                Task { await model.revoke(device) }
            }
        ) {
            MiniNode(symbol: DeviceNode.symbol(device), title: device.name, detail: DeviceNode.seen(device))
        }
    }

    // MARK: The map

    private func overview(_ size: CGSize) -> some View {
        let width = size.width
        let inner = width - Space.s6 * 2
        let narrow = width < MachinesLayout.wide || layout == .list
        let side = !narrow && model.selected != nil
        return ScrollView {
            VStack(alignment: .leading, spacing: Space.s5) {
                header
                if !model.query.isEmpty && model.shown.isEmpty {
                    Text("No machine matches “\(model.query)”").coreFont(size: MacTextSize.detail)
                        .foregroundStyle(GlassInk.tertiary).frame(maxWidth: .infinity)
                }
                if narrow {
                    // Narrower than the map plus the panel: the panel pops up over the tree's right side, under the
                    // header (which wraps to two rows here), so it never covers Find or Add Machine.
                    MachineTree()
                        .overlay(alignment: .topTrailing) {
                            if let id = model.selected { MachinePanel(id: id).transition(panelIn) }
                        }
                        .zIndex(1)
                } else {
                    // The map sits in the middle of the height left under the header, not at its top.
                    Spacer(minLength: 0)
                    // The panel slides in from the right and the map re-flows to make room, both on one ease.
                    HStack(alignment: .top, spacing: Space.s4) {
                        MachineMap(width: side ? inner - MapSize.panel - Space.s4 : inner)
                        if side, let id = model.selected { MachinePanel(id: id).transition(panelIn) }
                    }
                    // Reduce Motion: the map doesn't slide aside, it is simply re-laid out (the panel still fades).
                    .animation(reduce ? nil : Motion.out(MapMotion.reflow), value: side)
                    Spacer(minLength: 0)
                }
            }
            .padding(Space.s6)
            .frame(minHeight: size.height, alignment: .top)
        }
        .scrollIndicators(.automatic)
        .animation(Motion.calm(Motion.out(Motion.ui), reduce), value: model.selected)
    }

    /// The details panel comes in from the right edge and leaves the same way; Reduce Motion fades it.
    private var panelIn: AnyTransition {
        reduce ? .opacity : .move(edge: .trailing).combined(with: .opacity)
    }

    private var header: some View {
        CoreGalleryHeader("Machines", subtitle: subtitle) {
            search
        } action: {
            addButton
        }
    }

    /// "3 machines · 2 online · 4 AI Sessions running", or "No machines yet".
    private var subtitle: String {
        let all = model.stores.runners.records
        guard !all.isEmpty else { return model.stores.runners.loaded ? "No machines yet" : "" }
        let running = all.reduce(0) { $0 + model.slots($1).busy }
        return [
            MachineFacts.plural(all.count, "machine"), "\(all.count(where: \.online)) online",
            running > 0 ? "\(MachineFacts.plural(running, "AI Session")) running" : "nothing running",
        ].joined(separator: " · ")
    }

    private var search: some View {
        CoreSearchField(
            "Find a machine", text: Bindable(model).query, keys: "⌥⌘F", focus: $searchFocused, height: MacSize.controlLg
        )
        .help("Find a machine by name, system or agent (⌥⌘F)")
    }

    private var addButton: some View {
        Button {
            shell.run(.addMachine)
        } label: {
            Label("Add Machine…", systemImage: "plus")
        }
        .buttonStyle(CoreButtonStyle(.prominent, size: .large))
        .environment(\.coreKeycap, ShellShortcut.addMachine.keys)
        .fixedSize()
        .help("Add a computer for AI Sessions to run on (\(ShellShortcut.addMachine.keys))")
    }

    private var removeMessage: String {
        guard let runner = model.removing else { return "" }
        let busy = model.slots(runner).busy
        let stops =
            busy == 0 ? "" : " Its \(MachineFacts.plural(busy, "running AI Session")) stop\(busy == 1 ? "s" : "")."
        return
            "It stops taking AI Sessions and needs a new code to join again.\(stops) Their worktrees stay on it; new AI Sessions run on other machines."
    }

    // MARK: Keys

    /// Shows a modal while the model holds its value; closing it clears the value.
    private func shown<Value>(_ path: ReferenceWritableKeyPath<MachinesModel, Value?>) -> Binding<Bool> {
        Binding {
            model[keyPath: path] != nil
        } set: {
            if !$0 { model[keyPath: path] = nil }
        }
    }

    /// ⌥⌘F, ⌘[ and Esc (closes the panel) as hidden buttons: they act only while this window is the focused one.
    private var keys: some View {
        ZStack {
            Button("Find a Machine") {
                model.open = nil
                searchFocused = true
            }
            .keyboardShortcut("f", modifiers: [.command, .option])
            Button("Back to Machines") { model.open = nil }.keyboardShortcut("[", modifiers: .command)
                .disabled(model.open == nil)
        }
        .coreHiddenShortcuts(active: shell.takesKeys(.machines))
    }
}
