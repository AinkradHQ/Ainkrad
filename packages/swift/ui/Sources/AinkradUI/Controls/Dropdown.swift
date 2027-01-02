import SwiftUI

/// One row of a `CoreDropdown`.
public struct CoreDropdownItem: Identifiable {
    /// The same on every redraw: the title, unless the caller passes one (two rows with one title need their own).
    public let id: AnyHashable
    public let title: String
    public let symbol: String?
    public let destructive: Bool
    public let enabled: Bool
    /// The current value, in a `CoreSelect`: a check before the title and a faint accent row.
    public let checked: Bool
    /// Quiet words at the right of the row.
    public let note: String?
    /// Set off from the rows above it by a gap: the one choice that is not like the others.
    public let apart: Bool
    public let run: @MainActor () -> Void
    public init(
        _ title: String, id: AnyHashable? = nil, symbol: String? = nil, destructive: Bool = false,
        enabled: Bool = true, checked: Bool = false, note: String? = nil, apart: Bool = false,
        run: @escaping @MainActor () -> Void
    ) {
        self.id = id ?? AnyHashable(title)
        self.title = title
        self.symbol = symbol
        self.destructive = destructive
        self.enabled = enabled
        self.checked = checked
        self.note = note
        self.apart = apart
        self.run = run
    }
}

/// A glass dropdown (Ahmed, 2026-11-06: menus are glass, not the system's): a button that toggles a small panel under it,
/// the one frame, with a row per item. Hover tints a row; ↑ ↓ move the highlight, Return runs it, Esc or a click outside
/// closes. While open the button holds keyboard focus, so the keys reach the menu and nothing else. The panel fades in
/// and rises a few points. A right-click menu draws the same panel: `coreContextMenu`. A long list scrolls (at most
/// `mostRows` rows show) and gets a search field at its top that filters the rows as you type; ↑ ↓ and Return still work
/// from the field.
public struct CoreDropdown<Label: View>: View {
    @Environment(\.corePalette) private var palette
    let items: [CoreDropdownItem]
    let label: Label
    let isPresented: Binding<Bool>?
    @State private var ownOpen = false
    @State private var selected = 0
    @State private var hovered: AnyHashable?
    @State private var monitor: Any?
    @FocusState private var focused: Bool
    @State private var triggerFrame = CGRect.zero
    @State private var triggerWidth: CGFloat = 0
    @State private var panelFrame = CGRect.zero
    @State private var menuID = UUID()
    @State private var query = ""
    let searchable: Bool?
    @Environment(\.accessibilityReduceMotion) private var reduce
    @Environment(\.coreMenuHost) private var host

    /// `isPresented` lets the owner see (and set) whether the panel is open, e.g. to keep its trigger visible.
    /// `searchable` shows the search field; left out, a list longer than `searchFrom` rows gets one.
    public init(
        items: [CoreDropdownItem], isPresented: Binding<Bool>? = nil, searchable: Bool? = nil,
        @ViewBuilder label: () -> Label
    ) {
        self.items = items
        self.isPresented = isPresented
        self.searchable = searchable
        self.label = label()
    }

    /// The most rows a panel shows before it scrolls.
    static var mostRows: Int { 10 }
    /// A list longer than this gets a search field, unless the caller says otherwise.
    static var searchFrom: Int { 8 }

    private var searches: Bool { searchable ?? (items.count > Self.searchFrom) }

    /// The rows the search leaves: every row while it is empty.
    private var shown: [CoreDropdownItem] {
        let q = query.trimmingCharacters(in: .whitespaces)
        return q.isEmpty ? items : items.filter { $0.title.localizedCaseInsensitiveContains(q) }
    }

    private var rowStep: CGFloat { MacSize.controlMd + Space.s1 + Space.s1 }

    private var open: Bool {
        get { isPresented?.wrappedValue ?? ownOpen }
        nonmutating set {
            if let isPresented { isPresented.wrappedValue = newValue } else { ownOpen = newValue }
        }
    }

    public var body: some View {
        Button {
            open.toggle()
        } label: {
            label
        }
        .buttonStyle(.plain)
        .focusable().focused($focused).focusEffectDisabled()
        .onKeyPress(keys: [.upArrow, .downArrow, .return, .keypadEnter]) { press in key(press) }
        .coreWindowFrame($triggerFrame, active: open)
        // The width always (a menu is never narrower than its button): it changes with layout, not with every frame of
        // the strip's glide.
        .onGeometryChange(for: CGFloat.self, of: { $0.size.width }) { triggerWidth = $0 }
        // The window's menu layer draws the panel above everything, below or above this button, wherever it fits. Only
        // an open menu hands its anchor up: a closed one's moved on every frame of a glide too.
        .background {
            if open && host {
                Color.clear.anchorPreference(key: MenuRequestKey.self, value: .bounds) { a in
                    [MenuRequest(id: menuID, anchor: a, height: estimatedHeight, panel: AnyView(panel))]
                }
            }
        }
        // No menu layer above (a view outside coreTheme): the panel opens in place, under the button.
        .overlay(alignment: .bottomTrailing) {
            if open && !host {
                panel
                    .alignmentGuide(.bottom) { d in d[.top] - Space.s1 }
                    .transition(.opacity.combined(with: .offset(y: coreMove(reduce, -Space.s1))))
            }
        }
        .animation(Motion.out(Motion.ui), value: open)
        .onChange(of: open) { _, now in
            if now {
                query = ""
                selected = items.firstIndex { $0.checked && $0.enabled } ?? items.firstIndex { $0.enabled } ?? 0
                // With a search field, the field takes the keys (it focuses itself); otherwise the button holds them.
                if !searches { focused = true }
                watchClicks()
            } else {
                stop()
            }
        }
        .onChange(of: query) { _, _ in selected = shown.firstIndex { $0.enabled } ?? 0 }
        .onDisappear { stop() }
        .coreEscape(active: open) {
            open = false
            return true
        }
    }

    private var panel: some View {
        VStack(alignment: .leading, spacing: Space.s1) {
            if searches {
                MenuSearch(text: $query) { press in key(press) }
            }
            if shown.isEmpty {
                Text("No matches").coreFont(size: MacTextSize.body).foregroundStyle(GlassInk.tertiary)
                    .padding(.horizontal, Space.s3)
                    .frame(height: MacSize.controlMd + Space.s1)
            } else if items.count > Self.mostRows {
                ScrollViewReader { proxy in
                    ScrollView {
                        rows
                    }
                    .scrollIndicators(.automatic)
                    .modifier(
                        MenuListHeight(
                            rows: CGFloat(min(shown.count, Self.mostRows)) * rowStep - Space.s1,
                            chrome: Space.s1 * 2 + 2 + (searches ? MacSize.controlMd + Space.s1 : 0))
                    )
                    .onChange(of: selected) { _, i in
                        if shown.indices.contains(i) { proxy.scrollTo(shown[i].id) }
                    }
                }
            } else {
                rows
            }
        }
        .padding(Space.s1)
        .modifier(MenuWidth(least: max(Space.s8 * 6, triggerWidth)))
        .coreMenuPanel()
        .coreWindowFrame($panelFrame)
        .accessibilityElement(children: .contain)
    }

    private var rows: some View {
        VStack(alignment: .leading, spacing: Space.s1) {
            ForEach(Array(shown.enumerated()), id: \.element.id) { i, item in
                // A search brings rows together: the gap is the whole list's.
                choice(item, on: i == selected).id(item.id).padding(.top, item.apart && i > 0 ? Space.s2 : 0)
            }
        }
    }

    /// ↑ ↓ move the highlight and Return runs it, from the button or the search field.
    private func key(_ press: KeyPress) -> KeyPress.Result {
        guard open else { return .ignored }
        switch press.key {
        case .upArrow: move(-1)
        case .downArrow: move(1)
        default: if shown.indices.contains(selected), shown[selected].enabled { choose(shown[selected]) }
        }
        return .handled
    }

    private func choice(_ item: CoreDropdownItem, on: Bool) -> some View {
        Button {
            choose(item)
        } label: {
            HStack(spacing: Space.s2) {
                if checks {
                    Image(systemName: "checkmark").coreFont(size: MacTextSize.meta, weight: .bold)
                        .foregroundStyle(palette.accent.ink).frame(width: Space.s3).opacity(
                            item.checked ? 1 : 0
                        )
                        .accessibilityHidden(true)
                }
                if let symbol = item.symbol {
                    Image(systemName: symbol).coreFont(size: MacTextSize.body, weight: .medium)
                        .frame(width: Space.s4).accessibilityHidden(true)
                }
                Text(item.title).coreFont(size: MacTextSize.body).lineLimit(1).layoutPriority(1)
                Spacer(minLength: Space.s3)
                if let note = item.note {
                    // Cut short where the window has no room for all of it; the pointer still reads it whole.
                    Text(note).coreFont(size: MacTextSize.meta).foregroundStyle(GlassInk.secondary)
                        .lineLimit(1).help(note)
                }
            }
            .foregroundStyle(item.destructive ? GlassInk.red : GlassInk.primary)
            .padding(.horizontal, Space.s3)
            .frame(height: MacSize.controlMd + Space.s1)
            .background(
                on || hovered == item.id
                    ? GlassInk.wellHover : item.checked ? palette.accent.fill.opacity(0.22) : .clear,
                in: coreShape(Radius.control)
            )
            .contentShape(coreShape(Radius.control))
        }
        .buttonStyle(.plain)
        .coreDimWhenDisabled(item.enabled)
        .disabled(!item.enabled)
        .onHover { inside in hovered = inside ? item.id : (hovered == item.id ? nil : hovered) }
        .animation(Motion.out(Motion.hover), value: hovered)
        .accessibilityAddTraits(on || item.checked ? .isSelected : [])
    }

    private var checks: Bool { items.contains { $0.checked } }

    /// The panel's height before it is drawn: search field, rows, gaps, padding and rim. Decides whether it opens below
    /// or above.
    private var estimatedHeight: CGFloat {
        let n = CGFloat(min(max(items.count, 1), Self.mostRows))
        let search = searches ? MacSize.controlMd + Space.s1 : 0
        let gaps = CGFloat(items.dropFirst().count(where: \.apart)) * Space.s2
        return search + n * (MacSize.controlMd + Space.s1) + max(n - 1, 0) * Space.s1 + Space.s1 * 4 + gaps
    }

    private func choose(_ item: CoreDropdownItem) {
        open = false
        item.run()
    }

    private func move(_ step: Int) {
        let list = shown
        guard !list.isEmpty else { return }
        var i = selected
        for _ in list.indices {
            i = (i + step + list.count) % list.count
            if list[i].enabled { break }
        }
        selected = i
    }

    /// Closes on a click outside the button and the panel, or a scroll outside the panel (`OutsideClicks`).
    private func watchClicks() {
        guard monitor == nil else { return }
        monitor = OutsideClicks.watch(trigger: { triggerFrame }, panel: { panelFrame }) { open = false }
    }

    private func stop() {
        OutsideClicks.stop(monitor)
        monitor = nil
    }
}

/// The search field at the top of a long menu: it focuses itself when the menu opens, so typing filters at once, and
/// hands ↑ ↓ and Return to the menu.
private struct MenuSearch: View {
    @Binding var text: String
    let key: (KeyPress) -> KeyPress.Result
    @FocusState private var focused: Bool

    var body: some View {
        CoreSearchField("Find", text: $text, focus: $focused)
            .onKeyPress(keys: [.upArrow, .downArrow, .return, .keypadEnter]) { press in key(press) }
            .onAppear { focused = true }
    }
}

/// A menu a dropdown asks the window's menu layer to draw (Ahmed, 2026-11-15: open below or above, wherever it fits).
struct MenuRequest: Identifiable {
    let id: UUID
    let anchor: Anchor<CGRect>
    let height: CGFloat
    let panel: AnyView
}

struct MenuRequestKey: PreferenceKey {
    static var defaultValue: [MenuRequest] { [] }
    static func reduce(value: inout [MenuRequest], nextValue: () -> [MenuRequest]) { value += nextValue() }
}

extension EnvironmentValues {
    /// Set by the window's menu layer (`coreTheme`): dropdowns below it hand it their panel.
    @Entry var coreMenuHost = false
    /// The height a menu has where the layer placed it: a long list shows fewer rows rather than run off the window.
    @Entry var coreMenuRoom: CGFloat = .infinity
    /// The room beside a menu's button, which its width stays inside.
    @Entry var coreMenuWidth: CGFloat = .infinity
}

/// A long menu's list: its rows' height, or less when the room the menu layer gave it is shorter (the list scrolls).
private struct MenuListHeight: ViewModifier {
    let rows: CGFloat
    /// What else the panel needs: padding, rim and the search field.
    let chrome: CGFloat
    @Environment(\.coreMenuRoom) private var room

    func body(content: Content) -> some View {
        content.frame(height: max(min(rows, room - chrome), MacSize.controlMd + Space.s1))
    }
}

extension View {
    /// The window's menu layer: every open dropdown drawn above all content, so no card or scroll view clips or covers it.
    func coreMenuLayer() -> some View {
        environment(\.coreMenuHost, true)
            .overlayPreferenceValue(MenuRequestKey.self) { requests in
                GeometryReader { g in
                    ForEach(requests) { r in
                        MenuPlacement(rect: g[r.anchor], bounds: g.size, height: r.height, panel: r.panel)
                            .transition(.opacity)
                    }
                }
            }
    }
}

/// A menu as wide as its longest row: never narrower than `least` (its button), never wider than the room beside the
/// button. A third-of-the-screen window cut a long note at its edge (2027-01-01 walk); now the note is cut short.
private struct MenuWidth: ViewModifier {
    let least: CGFloat
    @Environment(\.coreMenuWidth) private var room

    func body(content: Content) -> some View {
        content.frame(minWidth: least, maxWidth: max(least, room), alignment: .leading).fixedSize()
    }
}

/// Puts a menu under its button when it fits (or when there is more room below), else above it; lined up with the
/// button's leading edge, or its trailing edge when the leading side has no room.
struct MenuPlacement: View {
    let rect: CGRect
    let bounds: CGSize
    let height: CGFloat
    let panel: AnyView
    var body: some View {
        let gap = Space.s1
        let roomBelow = bounds.height - rect.maxY - gap
        let roomAbove = rect.minY - gap
        let below = roomBelow >= height + Space.s2 || roomBelow >= roomAbove
        let leading = bounds.width - rect.minX >= Space.s8 * 10
        panel
            .environment(\.coreMenuRoom, (below ? roomBelow : roomAbove) - Space.s2)
            .environment(\.coreMenuWidth, (leading ? bounds.width - rect.minX : rect.maxX) - Space.s2)
            .frame(
                width: max(leading ? bounds.width - rect.minX : rect.maxX, 1), alignment: leading ? .leading : .trailing
            )
            .frame(height: max(below ? roomBelow : roomAbove, 1), alignment: below ? .top : .bottom)
            .offset(x: leading ? rect.minX : 0, y: below ? rect.maxY + gap : 0)
    }
}
