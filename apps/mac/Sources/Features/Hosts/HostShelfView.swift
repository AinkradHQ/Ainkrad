import AinkradUI
import SwiftUI

/// The shelf: the header (title and counts, Find, Add Host and its menu), the project filter on its glass strip, a
/// glass shelf of tiles per group, and the key hints. A click opens the quick view beside it (over its bottom at 640).
struct HostShelfView: View {
    let width: TerminalWidth
    let morph: Namespace.ID?
    var findFocused: FocusState<Bool>.Binding
    @Environment(HostsModel.self) private var model
    @Environment(\.accessibilityReduceMotion) private var reduce
    @Namespace private var glide

    /// The whole width, shelf and quick view together: it doesn't change when the quick view opens.
    @State private var fullWidth: CGFloat = 0
    /// The filter strip's own width, and the room it has: wider, it fades at its cut edge.
    @State private var stripWidth: CGFloat = 0
    @State private var stripRoom: CGFloat = 0
    @Environment(\.coreMotionProbe) private var probe

    var body: some View {
        let quick = model.host(model.quickID)
        HStack(alignment: .top, spacing: Space.s4) {
            VStack(alignment: .leading, spacing: 0) {
                ScrollViewReader { proxy in
                    ScrollView {
                        VStack(alignment: .leading, spacing: Space.s5) {
                            header
                            if !model.hosts.isEmpty { filters }
                            content
                        }
                        .padding(Space.s6)
                        // A click on the shelf's empty space closes the quick view (tiles and controls take theirs).
                        .background {
                            Color.clear.contentShape(Rectangle()).onTapGesture { model.closeQuickView() }
                        }
                    }
                    .scrollIndicators(.automatic)
                    // ← → keep the selected tile in view.
                    .onChange(of: model.selection) { _, id in if let id { proxy.scrollTo(id) } }
                }
                // Hints only with tiles to act on, and only when they fit on one line.
                if width != .narrow, !model.order.isEmpty {
                    ViewThatFits(in: .horizontal) {
                        keyHints
                        Color.clear.frame(height: 0)
                    }
                }
            }
            if let quick, width != .narrow {
                panel(quick).frame(width: width == .wide ? HostsLayout.quickView : HostsLayout.quickViewMedium)
                    .padding([.top, .trailing, .bottom], Space.s4)
                    .transition(.coreSlideOver(from: .trailing, reduce: reduce))
            }
        }
        .overlay(alignment: .bottom) {
            if let quick, width == .narrow {
                panel(quick).padding(Space.s4).transition(.coreSlideOver(from: .bottom, reduce: reduce))
            }
        }
        // One motion for opening and closing: the panel slides and fades in on transform and opacity, and the shelf
        // narrows (or widens) once, on the same curve; its tiles move once, straight to their rows (`columns`). An open
        // panel that switches host isn't part of it: its content crossfades in place (`panel`).
        .animation(Motion.calm(Motion.out(Motion.ui), reduce), value: model.quickID == nil)
        .onGeometryChange(for: CGFloat.self) {
            $0.size.width
        } action: {
            fullWidth = $0
        }
        .onChange(of: columns) { _, now in probe?.report("shelf.columns", Double(now)) }
        .onChange(of: model.checkKey, initial: true) { model.checkOnShow() }
    }

    /// The quick view's island, which stays while the host in it changes; the content crossfades in place.
    private func panel(_ host: HostItem) -> some View {
        ZStack {
            HostQuickView(host: host, width: width).id(host.id).transition(.opacity)
        }
        .animation(Motion.calm(Motion.out(Motion.ui), reduce), value: host.id)
        .coreIsland()
    }

    /// The quick view's width beside the shelf, with its gap and margin; none at 640, where it lies over the shelf.
    private var panelRoom: CGFloat {
        guard model.quickID != nil, width != .narrow else { return 0 }
        return (width == .wide ? HostsLayout.quickView : HostsLayout.quickViewMedium) + Space.s4 * 2
    }

    /// The tiles' columns, worked out from the width the shelf ends at (not the one it has mid-motion), in the same
    /// update as the click that opens or closes the quick view: they change once, inside that one motion.
    private var columns: Int {
        CoreTileGrid<EmptyView>.columns(fitting: fullWidth - panelRoom - Space.s6 * 2, minimum: HostsLayout.tileMin)
    }

    // MARK: Header

    private var header: some View {
        CoreGalleryHeader("Hosts", subtitle: HostWords.summary(model.hosts)) {
            CoreSearchField(
                "Find a host", text: Bindable(model).query, keys: HostKey.find.keys, focus: findFocused,
                height: MacSize.controlLg
            )
            .help("Find a host by name, address or group" + HostKey.find.help)
        } action: {
            AddHostButton()
        }
    }

    /// All · each project · Not in a project, on a glass strip; the last one picked is kept.
    private var filters: some View {
        // Wider than the window (640, many projects): the strip scrolls sideways.
        ScrollView(.horizontal) {
            HStack(spacing: Space.half) {
                ForEach(model.filters, id: \.filter) { item in
                    AppFilterTile(
                        title: item.title, count: HostShelf.count(model.hosts, item.filter),
                        on: model.filter == item.filter,
                        key: ""
                    ) { model.pick(item.filter) }
                }
            }
            .padding(Space.s1)
            .coreIsland(radius: Radius.cardMac)
            .onGeometryChange(for: CGFloat.self) {
                $0.size.width
            } action: {
                stripWidth = $0
            }
        }
        .scrollIndicators(.never)
        .scrollClipDisabled()
        .onGeometryChange(for: CGFloat.self) {
            $0.size.width
        } action: {
            stripRoom = $0
        }
        // Cut at the window's edge, the strip fades there, a cue that it scrolls.
        .coreTrailingFade(stripWidth > stripRoom + 1)
    }

    // MARK: Content

    @ViewBuilder private var content: some View {
        let shelves = model.shelves
        if !model.loaded {
            Text("Loading hosts…").coreFont(size: MacTextSize.body).foregroundStyle(GlassInk.tertiary)
                .frame(maxWidth: .infinity).padding(.vertical, Space.s8)
        } else if model.hosts.isEmpty {
            CoreStateCard(
                symbol: Route.hosts.symbol, title: "No hosts yet",
                line: "A host is a place you SSH into. Type user@host once, then connect with Return.",
                secondary: CoreAction("Import from ~/.ssh/config…") { model.startImport() },
                primary: CoreAction("Add Host…") { model.add() }
            )
            .frame(maxWidth: .infinity).padding(.top, Space.s8)
        } else if shelves.isEmpty, !model.query.isEmpty {
            CoreStateCard(
                symbol: "magnifyingglass", title: "No host matches",
                line: "Nothing named or at “\(model.query)”.", primary: CoreAction("Clear Find") { model.query = "" }
            )
            .frame(maxWidth: .infinity)
        } else if shelves.isEmpty {
            projectEmpty
        } else {
            let index = Dictionary(
                HostShelf.order(shelves).enumerated().map { ($1.id, $0) }, uniquingKeysWith: { first, _ in first })
            VStack(alignment: .leading, spacing: Space.s5) {
                ForEach(shelves) { shelf in
                    VStack(alignment: .leading, spacing: Space.s2) {
                        shelfHead(shelf)
                        CoreTileGrid(minimum: HostsLayout.tileMin, columns: columns) {
                            ForEach(shelf.hosts) { host in
                                HostTile(host: host, index: index[host.id] ?? 0, morph: morph, glide: glide).id(host.id)
                            }
                        }
                    }
                }
            }
            // A new filter: the tiles rise once more (new views, so each rises from its start).
            .id(model.rise)
        }
    }

    /// A project with no hosts: one line, and Add Host with that project picked.
    @ViewBuilder private var projectEmpty: some View {
        let name = model.title(of: model.filter)
        CoreNotice(
            symbol: Route.projects.symbol,
            title: model.filter == .none ? "Every host is in a project." : "No hosts in \(name) yet."
        ) {
            if case .project = model.filter {
                Button("Add Host to \(name)", systemImage: "plus") { model.add() }
                    .buttonStyle(CoreButtonStyle(.secondary, size: .small))
            }
        }
        .fixedSize()
    }

    /// A group's heading: its name, how many, and + for one more in it.
    private func shelfHead(_ shelf: HostShelf.Shelf) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: Space.s2) {
            Text(shelf.group).coreFont(size: MacTextSize.title, weight: .semibold).accessibilityAddTraits(.isHeader)
            Text(HostWords.hosts(shelf.hosts.count)).coreFont(size: MacTextSize.meta).foregroundStyle(GlassInk.tertiary)
            Spacer(minLength: 0)
            CoreIconButton(symbol: "plus", label: "Add a host to \(shelf.group)") { model.add(group: shelf.group) }
        }
        .padding(.horizontal, Space.s1)
    }

    private var keyHints: some View {
        HStack(spacing: Space.s5) {
            hint(["←", "→"], "Move")
            hint([HostKey.connect.keys], "Connect")
            hint([HostKey.openPage.keys], "Open Page")
            hint([HostKey.add.keys], "Add Host")
            hint([HostKey.edit.keys], "Edit")
        }
        .coreFont(size: MacTextSize.detail)
        .foregroundStyle(GlassInk.tertiary)
        .padding(.horizontal, Space.s6)
        .padding(.vertical, Space.s3)
    }

    private func hint(_ keys: [String], _ words: String) -> some View {
        HStack(spacing: Space.s1) {
            ForEach(keys.filter { !$0.isEmpty }, id: \.self) { CoreKeycap($0) }
            Text(words)
        }
    }
}

/// "+ Add Host ⌘N | ⌄": the header's split button, as Terminals' New Terminal; its menu has the other ways in.
struct AddHostButton: View {
    @Environment(HostsModel.self) private var model
    @Environment(ShellModel.self) private var shell

    var body: some View {
        CoreSplitButton(
            "Add Host", symbol: "plus", kind: .prominent, size: .large, menu: menu, menuLabel: "More ways to add hosts"
        ) { model.add() }
        .environment(\.coreKeycap, HostKey.add.keys)
        .help("Add a place you SSH into" + HostKey.add.help)
    }

    private var menu: [CoreDropdownItem] {
        [
            CoreDropdownItem("Add Host…", symbol: "plus", note: HostKey.add.keys) { model.add() },
            CoreDropdownItem("Import from ~/.ssh/config…", symbol: "square.and.arrow.down") { model.startImport() },
            CoreDropdownItem("Keys…", symbol: "key") { model.keysShown = true },
            CoreDropdownItem("Hosts Settings…", symbol: "gearshape", note: ShellShortcut.settings.keys) {
                shell.settings.open(.hosts)
                shell.go(.settings)
            },
        ]
    }
}
