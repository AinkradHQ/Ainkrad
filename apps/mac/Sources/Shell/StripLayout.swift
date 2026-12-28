import AinkradUI
import CoreGraphics

/// Where everything on the strip sits for a window of `size`: each window's frame, the full-screen frame, the overview's
/// scale, and what a dragged window would do if dropped at a point. Frames are in strip coordinates (page 0 starts at
/// x 0; page n at n × the window's width) unless a name says otherwise.
struct StripLayout {
    /// A page's columns sit between 16 pt edges, 12 pt apart.
    static let edge = Space.s4
    static let gap = Space.s3

    let size: CGSize
    let strip: Strip

    /// What a drop at a point does: a new column at `index` (between two columns), a stack onto the column at `index`,
    /// or a screen of its own. `hint` is where to show it, in view coordinates.
    struct DropTarget: Equatable {
        enum Action: Equatable {
            case move(to: Int)
            case stack(onto: Int)
            /// Onto the overview's new-screen tile: a screen of its own.
            case newScreen
        }
        let action: Action
        let hint: CGRect
    }

    private var unit: CGFloat { size.width - 2 * Self.edge + Self.gap }
    /// Windows sit one window gap under the tab group (the bar keeps room below the group), not a whole margin.
    private var top: CGFloat { TopBar.height + Self.gap - (TopBar.height - MacSize.controlMd - 2 * Space.s1) / 2 }

    /// How far the strip is moved left to show the page in view.
    var pageOffset: CGFloat { CGFloat(strip.page) * size.width }

    /// Each column's frame, in order.
    var columnFrames: [CGRect] {
        let places = strip.places
        return strip.columns.indices.map { i in
            CGRect(
                x: CGFloat(places[i].page) * size.width + Self.edge + places[i].start * unit, y: top,
                width: strip.columns[i].width * unit - Self.gap, height: size.height - top - Self.edge)
        }
    }

    /// Each window's frame: its column's, shared top to bottom when windows stack.
    var windows: [(app: AppWindow, frame: CGRect)] {
        zip(strip.columns, columnFrames).flatMap { column, frame in
            let n = CGFloat(column.apps.count)
            let height = (frame.height - Self.gap * (n - 1)) / n
            return column.apps.enumerated().map { k, app in
                (
                    app,
                    CGRect(
                        x: frame.minX, y: frame.minY + CGFloat(k) * (height + Self.gap), width: frame.width,
                        height: height)
                )
            }
        }
    }

    /// The desktop as a tile of the overview: page 0, framed like a full-width column.
    var desktop: CGRect {
        CGRect(x: Self.edge, y: top, width: size.width - 2 * Self.edge, height: size.height - top - Self.edge)
    }

    /// Full screen: the whole page in view under the top bar.
    var fullScreen: CGRect {
        CGRect(
            x: pageOffset + Self.edge, y: TopBar.height, width: size.width - 2 * Self.edge,
            height: size.height - TopBar.height - Self.edge)
    }

    /// The strip's whole length: at least the desktop's page.
    var length: CGFloat { max(size.width, (columnFrames.last?.maxX ?? 0) + Self.edge) }

    /// The overview's last tile, after the last screen: drop a window there and it gets a screen of its own.
    var newScreen: CGRect {
        CGRect(
            x: CGFloat(strip.pageCount) * size.width + Self.edge, y: top, width: size.width - 2 * Self.edge,
            height: size.height - top - Self.edge)
    }

    /// The overview's zoom: the whole strip and the new-screen tile fit with room on both sides, never above 62%.
    var overviewScale: CGFloat { min(0.62, (size.width - 96) / overviewLength) }

    /// How far the overview moves the strip, before zooming, to centre it.
    var overviewShift: CGFloat { (size.width - overviewLength) / 2 }

    private var overviewLength: CGFloat { newScreen.maxX + Self.edge }

    /// A rect in strip coordinates as it shows in the view: the page in view, or in the overview the whole strip zoomed
    /// about the view's centre (as `StripView` draws it).
    func viewRect(_ r: CGRect) -> CGRect {
        guard strip.overview else { return r.offsetBy(dx: -pageOffset, dy: 0) }
        let s = overviewScale
        return CGRect(
            x: size.width / 2 + (r.minX + overviewShift - size.width / 2) * s,
            y: size.height / 2 + (r.minY - size.height / 2) * s, width: r.width * s, height: r.height * s)
    }

    /// A view point in strip coordinates: the reverse of `viewRect`.
    func stripPoint(_ p: CGPoint) -> CGPoint {
        guard strip.overview else { return CGPoint(x: p.x + pageOffset, y: p.y) }
        let s = overviewScale
        return CGPoint(
            x: (p.x - size.width / 2) / s + size.width / 2 - overviewShift,
            y: (p.y - size.height / 2) / s + size.height / 2)
    }

    /// What dropping `app` at `point` (view coordinates) would do. Over a window's middle it stacks; near a column's
    /// edge it goes in between; in the overview, over the new-screen tile, it gets a screen of its own; elsewhere
    /// nothing, and the window floats back. Only x counts, as in the mockup: a tab dragged along the top bar lands on
    /// the window under it.
    func target(at point: CGPoint, dragging app: AppWindow) -> DropTarget? {
        let x = stripPoint(point).x
        if strip.overview, x >= newScreen.minX - Self.gap, x <= newScreen.maxX + Self.gap {
            return DropTarget(action: .newScreen, hint: viewRect(newScreen))
        }
        for (i, frame) in columnFrames.enumerated() {
            guard x >= frame.minX - Self.gap, x <= frame.maxX + Self.gap else { continue }
            let edge = min(80, frame.width * 0.22)
            if strip.canStack(app, onto: i), x > frame.minX + edge, x < frame.maxX - edge {
                return DropTarget(action: .stack(onto: i), hint: viewRect(frame))
            }
            let after = x > frame.midX
            let barX = after ? frame.maxX + Self.gap / 2 : frame.minX - Self.gap / 2
            return DropTarget(
                action: .move(to: after ? i + 1 : i),
                hint: viewRect(CGRect(x: barX - 2, y: frame.minY, width: 4, height: frame.height)))
        }
        return nil
    }
}
