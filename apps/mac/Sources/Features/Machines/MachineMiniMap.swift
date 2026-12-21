import AinkradKit
import AinkradUI
import SwiftUI

/// The small map the sheets and confirms open with (the mockup's `.mmap`): Core, a link, and the machine or app the
/// sheet is about, on one plain well. The link says what happens: dashes while it waits, a live line once joined, amber
/// dashes when the code ran out, a red line cut by an × when it is about to be removed.
struct MiniMap<Target: View>: View {
    let link: MiniLink.Tone
    @ViewBuilder let target: Target

    var body: some View {
        HStack(spacing: 0) {
            CoreNode(compact: true).fixedSize()
            MiniLink(tone: link).frame(width: MapSize.miniLink)
            target.frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(Space.s3)
        .background(GlassInk.well, in: coreShape(Radius.cardMac))
    }
}

/// The node at the far end of a `MiniMap`: a tile, a name and a quiet line. `ghost` is a machine not there yet (no
/// fill, a faint rim); `amber` names a problem.
struct MiniNode: View {
    let symbol: String
    let title: String
    let detail: String
    var hue: Hue = .slate
    var ghost = false
    var amber = false
    var online = false

    var body: some View {
        HStack(spacing: Space.s2h) {
            IconTile(symbol, hue: hue, size: MacSize.controlMd)
            VStack(alignment: .leading, spacing: Space.half) {
                Text(title).coreFont(size: MacTextSize.body, weight: .semibold)
                    .foregroundStyle(amber ? GlassInk.amberInk : ghost ? GlassInk.secondary : GlassInk.primary)
                    .lineLimit(1)
                HStack(spacing: Space.s1h) {
                    if online { StatusDot(color: GlassInk.green, size: StatusDot.small) }
                    Text(detail).lineLimit(2).fixedSize(horizontal: false, vertical: true)
                }
                .coreFont(size: MacTextSize.detail).foregroundStyle(GlassInk.tertiary)
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, Space.s3).padding(.vertical, Space.s2h)
        .background(ghost ? Color.clear : GlassInk.wellHover, in: coreShape(Radius.cardMac))
        .overlay {
            if ghost {
                coreShape(Radius.cardMac).strokeBorder(GlassInk.tertiary.opacity(MapInk.ghostRim), lineWidth: 1)
            }
        }
        .accessibilityElement(children: .combine)
    }
}

/// The link of a `MiniMap`.
struct MiniLink: View {
    enum Tone: Equatable {
        /// Joined: a live line with pulses.
        case live
        /// Not there yet: dashes; `running` while it waits, with pulses.
        case ghost(running: Bool)
        /// The code ran out: amber dashes.
        case dead
        /// About to be removed: a red line with a gap and an ×.
        case cut
    }

    let tone: Tone

    var body: some View {
        GeometryReader { g in
            let y = g.size.height / 2
            let from = CGPoint(x: Space.s1, y: y)
            let to = CGPoint(x: g.size.width - Space.s1, y: y)
            switch tone {
            case .live:
                // Joined: the line draws itself solid, with a check where the dashes were.
                MapLine(from: from, to: to, look: .live, packets: 2)
                Image(systemName: "checkmark").coreFont(size: MacTextSize.meta, weight: .bold)
                    .foregroundStyle(GlassInk.green).padding(Space.half)
                    .background(GlassInk.well, in: coreShape(Radius.chip))
                    .position(x: g.size.width / 2, y: y)
            case .ghost(let running):
                if running {
                    // Waiting: the dashes march toward the machine, read from the clock; they stand still under
                    // Reduce Motion.
                    MarchingDashes { phase in dashes(from, to, color: MapInk.line(.ghost), phase: phase) }
                    MapLine(from: from, to: to, look: .clear, packets: 1)
                } else {
                    dashes(from, to, color: MapInk.line(.ghost))
                }
            case .dead:
                dashes(from, to, color: MapInk.line(.dead))
            case .cut:
                let gap = MapSize.cutGap
                MapLine(from: from, to: CGPoint(x: g.size.width / 2 - gap, y: y), look: .cut)
                MapLine(from: CGPoint(x: g.size.width / 2 + gap, y: y), to: to, look: .cut)
                Image(systemName: "xmark").coreFont(size: MacTextSize.detail, weight: .bold)
                    .foregroundStyle(GlassInk.red).position(x: g.size.width / 2, y: y)
            }
        }
        .frame(height: Space.s4)
        .accessibilityHidden(true)
    }

    private func dashes(_ from: CGPoint, _ to: CGPoint, color: Color, phase: CGFloat = 0) -> some View {
        LineSegment(from: from, to: to)
            .stroke(
                color,
                style: StrokeStyle(
                    lineWidth: MapSize.line, lineCap: .round, dash: [MapMotion.dash, MapMotion.dash], dashPhase: phase))
    }
}

/// Dashes that march, their phase taken from the clock rather than an animation (see `MapLine.Packets`).
private struct MarchingDashes<Content: View>: View {
    @ViewBuilder let content: (CGFloat) -> Content
    @Environment(\.accessibilityReduceMotion) private var reduce
    @Environment(\.coreLoopsPaused) private var paused

    var body: some View {
        if reduce {
            content(0)
        } else {
            TimelineView(.animation(minimumInterval: MapMotion.frame, paused: paused)) { time in
                let t =
                    time.date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: MapMotion.dashPeriod)
                    / MapMotion.dashPeriod
                content(-2 * MapMotion.dash * t)
            }
        }
    }
}
