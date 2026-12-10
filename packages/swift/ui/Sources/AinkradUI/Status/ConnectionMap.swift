import SwiftUI

/// One stop on a `CoreConnectionMap`: a tile, its name and a quiet state line.
public struct CoreMapNode: Identifiable, Equatable, Sendable {
    public enum State: Sendable, Equatable {
        /// Not there yet: a quiet tile.
        case idle
        /// Known and ready: a lit tile.
        case ready
        /// On its way: the tile breathes.
        case waiting
        /// Linked: a green tile, and the line to it draws itself.
        case done
    }

    public let id: String
    public let symbol: String
    public let title: String
    public let detail: String
    public let state: State

    public init(id: String, symbol: String, title: String, detail: String, state: State) {
        self.id = id
        self.symbol = symbol
        self.title = title
        self.detail = detail
        self.state = state
    }
}

/// Things that link up, left to right (This Mac → Core → Machine): each tile lights as it comes in, and the line into a
/// `done` node draws itself, then carries a slow glint. Reduce Motion: the line fades in, no glint.
public struct CoreConnectionMap: View {
    let nodes: [CoreMapNode]
    static let tile: CGFloat = 40
    static let column: CGFloat = 76

    public init(_ nodes: [CoreMapNode]) { self.nodes = nodes }

    public var body: some View {
        HStack(alignment: .top, spacing: 0) {
            ForEach(Array(nodes.enumerated()), id: \.element.id) { i, node in
                if i > 0 {
                    CoreLinkLine(on: node.state == .done, busy: node.state == .waiting)
                        .frame(height: Self.tile)
                        .padding(.horizontal, -(Self.column - Self.tile) / 2 + Space.s1)
                }
                MapStop(node: node).frame(width: Self.column)
            }
        }
        .accessibilityElement(children: .combine)
    }
}

private struct MapStop: View {
    let node: CoreMapNode
    @Environment(\.corePalette) private var palette

    var body: some View {
        VStack(spacing: Space.s1 + 2) {
            Image(systemName: node.symbol)
                .coreFont(size: MacTextSize.title)
                .foregroundStyle(ink)
                .frame(width: CoreConnectionMap.tile, height: CoreConnectionMap.tile)
                .background(fill, in: coreShape(Radius.control + 2))
                .overlay {
                    if node.state == .ready {
                        coreShape(Radius.control + 2).strokeBorder(GlassInk.wellEdge, lineWidth: 1)
                    }
                }
                .coreBreathing(node.state == .waiting)
            VStack(spacing: 0) {
                Text(node.title).coreFont(size: MacTextSize.meta, weight: .semibold)
                    .foregroundStyle(node.state == .idle ? GlassInk.tertiary : GlassInk.primary)
                Text(node.detail).coreFont(size: MacTextSize.meta - 1).foregroundStyle(GlassInk.tertiary)
            }
            .lineLimit(1)
        }
        .coreAnimation(Motion.out(Motion.move), value: node.state)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(node.title), \(node.detail)")
    }

    private var ink: Color {
        switch node.state {
        case .idle, .waiting: GlassInk.tertiary
        case .ready: GlassInk.primary
        case .done: GlassInk.green
        }
    }

    private var fill: Color {
        switch node.state {
        case .idle, .waiting: GlassInk.well
        case .ready: GlassInk.selection
        case .done: GlassInk.green.opacity(0.16)
        }
    }
}
