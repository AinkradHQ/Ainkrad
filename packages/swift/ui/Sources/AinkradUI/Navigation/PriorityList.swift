import SwiftUI

/// A priority row's size, and how far rows sit in from their group's edge (under the group's name).
public enum CorePriorityMetrics {
    public static let rowHeight = Space.s8 + Space.s3
    public static let indent = Space.s8 + Space.s2
}

/// Items kept in an order that matters, first used first (Settings → Logins: an agent's accounts, GitHub's
/// connections). Each row has its number, its name and lines, an optional "In use" marker, and a ••• menu (Move Up, Move
/// Down and the caller's items). With two or more rows a handle shows on hover: drag a row by it and it follows the
/// pointer, then lands in the nearest place. Rows glide to their new places when the order changes, and the "In use"
/// marker glides between rows. Reduce Motion: fades only.
public struct CorePriorityList<Item: Identifiable, Lines: View>: View {
    let items: [Item]
    let inUse: Item.ID?
    let title: (Item) -> String
    let kind: (Item) -> String?
    let spoken: (Item) -> String
    let menu: (Item, Int) -> [CoreDropdownItem]
    let move: (Item, Int) -> Void
    let words: Words
    let lines: (Item, Int) -> Lines
    @State private var dragging: (id: Item.ID, offset: CGFloat)?
    @Namespace private var marker
    @Environment(\.accessibilityReduceMotion) private var reduce

    /// The words the list shows of its own: the marker, and the help on the handle and the menu.
    public struct Words: Sendable {
        public var inUse: String
        public var handle: String
        public var menu: String
        public init(inUse: String = "In use", handle: String = "Drag to change the order", menu: String = "More") {
            self.inUse = inUse
            self.handle = handle
            self.menu = menu
        }
    }

    /// - Parameters:
    ///   - spoken: the row's state in words, for VoiceOver ("Ready", "Limit reached").
    ///   - menu: items after Move Up and Move Down (Rename…, Log Out…).
    ///   - move: the item asked for a new index (held to the list's ends).
    public init(
        _ items: [Item], inUse: Item.ID? = nil, title: @escaping (Item) -> String,
        kind: @escaping (Item) -> String? = { _ in nil }, spoken: @escaping (Item) -> String = { _ in "" },
        menu: @escaping (Item, Int) -> [CoreDropdownItem],
        move: @escaping (Item, Int) -> Void, words: Words = Words(),
        @ViewBuilder lines: @escaping (Item, Int) -> Lines
    ) {
        self.words = words
        self.items = items
        self.inUse = inUse
        self.title = title
        self.kind = kind
        self.spoken = spoken
        self.menu = menu
        self.move = move
        self.lines = lines
    }

    /// Where a row dragged by `offset` from `index` lands, among `count` rows.
    static func target(from index: Int, offset: CGFloat, count: Int) -> Int {
        min(max(index + Int((offset / CorePriorityMetrics.rowHeight).rounded()), 0), max(count - 1, 0))
    }

    public var body: some View {
        VStack(spacing: 0) {
            ForEach(Array(items.enumerated()), id: \.element.id) { index, item in
                row(item, index: index)
                    .offset(y: dragging?.id == item.id ? dragging?.offset ?? 0 : 0)
                    .zIndex(dragging?.id == item.id ? 1 : 0)
            }
        }
        .padding(.leading, CorePriorityMetrics.indent)
        .animation(reduce ? .easeOut(duration: Motion.hover) : Motion.out(Motion.ui), value: items.map(\.id))
        .animation(reduce ? .easeOut(duration: Motion.hover) : Motion.out(Motion.ui), value: inUse)
    }

    private func row(_ item: Item, index: Int) -> some View {
        PriorityRow(
            index: index, count: items.count, title: title(item), kind: kind(item), spoken: spoken(item),
            inUse: item.id == inUse, words: words,
            marker: marker, dragged: dragging?.id == item.id,
            menu: [
                CoreDropdownItem("Move Up", symbol: "arrow.up", enabled: index > 0) { move(item, index - 1) },
                CoreDropdownItem("Move Down", symbol: "arrow.down", enabled: index < items.count - 1) {
                    move(item, index + 1)
                },
            ] + menu(item, index),
            draggable: items.count > 1,
            onDrag: { dragging = (item.id, $0) },
            onDrop: { offset in
                let to = Self.target(from: index, offset: offset, count: items.count)
                dragging = nil
                if to != index { move(item, to) }
            }
        ) {
            lines(item, index)
        }
        .transaction { if dragging?.id == item.id { $0.animation = nil } }
    }
}

private struct PriorityRow<Item: Identifiable, Lines: View>: View {
    let index: Int
    let count: Int
    let title: String
    let kind: String?
    let spoken: String
    let inUse: Bool
    let words: CorePriorityList<Item, Lines>.Words
    let marker: Namespace.ID
    let dragged: Bool
    let menu: [CoreDropdownItem]
    let draggable: Bool
    let onDrag: (CGFloat) -> Void
    let onDrop: (CGFloat) -> Void
    @ViewBuilder let lines: Lines
    @State private var hover = false
    @State private var menuOpen = false

    var body: some View {
        HStack(spacing: Space.s2) {
            Image(systemName: "line.3.horizontal").coreFont(size: MacTextSize.meta, weight: .semibold)
                .foregroundStyle(GlassInk.tertiary)
                .frame(width: Space.s4, height: MacSize.controlMd)
                .contentShape(Rectangle())
                .opacity(draggable && (hover || dragged) ? 1 : 0)
                .gesture(
                    DragGesture(minimumDistance: 2)
                        .onChanged { onDrag($0.translation.height) }
                        .onEnded { onDrop($0.translation.height) },
                    including: draggable ? .all : .none
                )
                .help(words.handle)
                .accessibilityHidden(true)
                .padding(.leading, -Space.s1)
            Text(verbatim: "\(index + 1)").coreFont(size: MacTextSize.meta, weight: .semibold).monospacedDigit()
                .foregroundStyle(GlassInk.secondary)
                .frame(minWidth: Space.s5, minHeight: Space.s5)
                .background(GlassInk.well, in: coreShape(Radius.chip))
                .contentTransition(.numericText())
            VStack(alignment: .leading, spacing: 0) {
                HStack(spacing: Space.s1) {
                    Text(verbatim: title).coreFont(size: MacTextSize.body, weight: .medium).lineLimit(1)
                        .foregroundStyle(GlassInk.primary).help(title)
                    if let kind {
                        Text(verbatim: kind).coreFont(size: MacTextSize.meta, weight: .medium)
                            .foregroundStyle(GlassInk.tertiary)
                    }
                }
                lines.coreFont(size: MacTextSize.detail).foregroundStyle(GlassInk.tertiary)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            if inUse {
                CoreChip(words.inUse, tone: .positive, compact: true)
                    .matchedGeometryEffect(id: "in-use", in: marker)
            }
            CoreDropdown(items: menu, isPresented: $menuOpen) {
                Image(systemName: "ellipsis").coreFont(size: MacTextSize.body, weight: .semibold)
                    .foregroundStyle(GlassInk.tertiary)
                    .frame(width: MacSize.controlMd, height: MacSize.controlMd)
                    .contentShape(coreShape(Radius.control))
            }
            .help(words.menu)
            .accessibilityLabel("More for \(title)")
        }
        .padding(.vertical, Space.s1h)
        .padding(.horizontal, Space.s2)
        .frame(minHeight: CorePriorityMetrics.rowHeight)
        .background(dragged ? GlassInk.wellHover : hover ? GlassInk.well : .clear, in: coreShape(Radius.control))
        .shadow(color: dragged ? GlassInk.shade(0.28) : .clear, radius: Space.s3, y: Space.s2)
        .padding(.horizontal, -Space.s2)
        .onHover { hover = $0 }
        .animation(Motion.out(Motion.hover), value: hover)
        // One element for VoiceOver: "2, work@example.com, Ready, In use", with the menu's items as its actions.
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(
            ["\(index + 1)", title, kind, spoken.isEmpty ? nil : spoken, inUse ? words.inUse : nil].compactMap { $0 }
                .joined(separator: ", ")
        )
        .accessibilityActions {
            ForEach(menu.filter(\.enabled)) { item in Button(item.title) { item.run() } }
        }
    }
}
