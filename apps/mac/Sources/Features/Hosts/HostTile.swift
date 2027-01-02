import AinkradUI
import AppKit
import SwiftUI

/// One host on its shelf (the mockup's `tileA`): its mark, its state, the name large, the address you'd type, how it
/// signs in, "via" its jump host and when you last connected. On hover or the keyboard selection, Connect takes the
/// state word's place, so nothing shifts. A click opens the quick view, a double click connects. A local view because
/// the tile is Hosts' own look; every part of it is shared (IconTile, StateBadge, CoreChip, the island, buttons).
struct HostTile: View {
    let host: HostItem
    let index: Int
    let morph: Namespace.ID?
    /// The shelf's: the selection glides from tile to tile.
    let glide: Namespace.ID
    @Environment(HostsModel.self) private var model
    @Environment(\.accessibilityReduceMotion) private var reduce
    @State private var hover = false
    @State private var shown = false

    var body: some View {
        let selected = model.selection == host.id
        let state = HostWords.reach(host.reach)
        VStack(alignment: .leading, spacing: Space.s1) {
            HStack(alignment: .top) {
                IconTile(HostWords.symbol(os: host.os), hue: .slate, size: HostsLayout.tileIcon)
                Spacer(minLength: Space.s2)
                // The state word and Connect share one place: both keep their whole width (the row gives the wider
                // one its room), so Connect never shows cut, and swapping them shifts nothing.
                if model.connecting.contains(host.id) {
                    HStack(spacing: Space.s2) {
                        Text("Connecting…").coreFont(size: MacTextSize.detail).foregroundStyle(GlassInk.secondary)
                        Button("Cancel") { model.cancelConnect(host.id) }
                            .buttonStyle(CoreButtonStyle(.secondary, size: .small))
                            .help("Stop connecting to \(host.name)")
                    }
                    .lineLimit(1)
                    .fixedSize()
                    .layoutPriority(1)
                } else {
                    ZStack(alignment: .trailing) {
                        StateBadge(state.word, tone: state.tone).opacity(hover || selected ? 0 : 1)
                        Button("Connect", systemImage: Route.terminals.symbol) { model.connect(host.id) }
                            .buttonStyle(CoreButtonStyle(.secondary, size: .small))
                            .environment(\.coreKeycap, HostKey.connect.keys)
                            .fixedSize()
                            .help("Open an SSH terminal to \(host.name)" + HostKey.connect.help)
                            .opacity(hover || selected ? 1 : 0)
                            .allowsHitTesting(hover || selected)
                    }
                    .fixedSize()
                    .layoutPriority(1)
                }
            }
            Text(host.name).coreFont(size: MacTextSize.large, weight: .semibold).foregroundStyle(GlassInk.primary)
                .lineLimit(1).help(host.name).padding(.top, Space.s3)
            Text(HostWords.target(host.fields)).coreFont(size: MacTextSize.detail, design: .monospaced)
                .foregroundStyle(GlassInk.secondary).lineLimit(1).truncationMode(.middle)
            HStack(spacing: Space.s1h) {
                CoreChip(
                    HostWords.keyChip(host.fields.auth, keys: model.keys, savedPassword: host.hasPassword),
                    compact: true)
                if let jump = model.jumpHost(of: host) {
                    CoreChip("via \(jump.name)", symbol: "arrow.turn.up.right", compact: true)
                }
                Spacer(minLength: Space.s2)
                TimelineView(.everyMinute) { context in
                    // Its own words on the tile, where no label says what "Never" was about (2026-12-25 walk).
                    Text(
                        host.lastConnectedAt == nil
                            ? "Never connected" : HostWords.lastConnected(host.lastConnectedAt, now: context.date)
                    )
                    .coreFont(size: MacTextSize.meta).foregroundStyle(GlassInk.tertiary).lineLimit(1)
                }
            }
            .padding(.top, Space.s3)
        }
        .padding(Space.s4)
        .background {
            CoreSelectionFill(selected: selected, hover: hover, id: "hosts.tile", glide: glide, radius: Radius.pane)
        }
        .coreIsland(matching: host.id, in: morph)
        .contentShape(coreShape(Radius.pane))
        // Lifts 2 pt under the pointer; Reduce Motion keeps it still.
        .offset(y: hover ? coreMove(reduce, -Space.half) : 0)  // grid: ok hover lift, motion only
        .animation(Motion.out(Motion.hover), value: hover)
        .onHover { hover = $0 }
        // One tap gesture, answered at once: a second tap gesture for double clicks would hold every single click
        // until the double-click time had passed, so the quick view came late. The click's own count tells them apart:
        // the first opens (or closes) the quick view, the second of a double click connects.
        .onTapGesture {
            if (NSApp.currentEvent?.clickCount ?? 1) >= 2 { model.connect(host.id) } else { model.glance(host.id) }
        }
        .coreContextMenu { HostMenus.row(host, model: model) }
        .coreRise(shown, index)
        .onAppear { shown = true }
        .help("\(host.name) · \(state.word). Click for a quick look, double-click to connect.")
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isButton)
        .accessibilityLabel("\(host.name), \(HostWords.target(host.fields)), \(state.word)")
        .accessibilityAction { model.glance(host.id) }
        .accessibilityAction(named: "Connect") { model.connect(host.id) }
        .accessibilityAction(named: "Open Page") { model.openPage(host.id) }
    }
}

/// A host's glass menus: a tile's right-click and the page's •••.
@MainActor
enum HostMenus {
    static func row(_ host: HostItem, model: HostsModel) -> [CoreDropdownItem] {
        [
            CoreDropdownItem("Connect", symbol: Route.terminals.symbol, note: HostKey.connect.keys) {
                model.connect(host.id)
            },
            CoreDropdownItem("Open Page", symbol: "arrow.up.right", note: HostKey.openPage.keys) {
                model.openPage(host.id)
            },
        ] + more(host, model: model)
    }

    static func more(_ host: HostItem, model: HostsModel) -> [CoreDropdownItem] {
        let groups = model.groups.filter { $0 != host.group }
        return [
            CoreDropdownItem("Copy Command", symbol: "doc.on.doc") { model.copyCommand(host.id) },
            CoreDropdownItem("Edit…", symbol: "pencil", note: HostKey.edit.keys) { model.edit(host.id) },
            CoreDropdownItem("Duplicate", symbol: "plus.square.on.square") { model.duplicate(host.id) },
        ]
            + groups.map { group in
                CoreDropdownItem("Move to \(group)", id: "move.\(group)", symbol: "folder") {
                    model.move(host.id, toGroup: group)
                }
            }
            + [
                CoreDropdownItem("Delete", symbol: "trash", destructive: true, note: HostKey.delete.keys) {
                    model.delete(host.id)
                }
            ]
    }
}
