import AinkradKit
import AinkradUI
import SwiftUI

/// Where Machines changes its layout, from the width the window offers (the mockup's `directions.js` and
/// `machineB.js`): the map with its panel beside it, and a machine's column beside its slots, from `wide`; below it the
/// tree with a pop-up panel, and the page's column under the slots. Below `narrow` the page's strip shows Core as its
/// tile alone.
enum MachinesLayout {
    static let wide: CGFloat = 1100
    static let narrow: CGFloat = 760
}

/// The sizes the map, the panel and a machine's page share (the mockup's B nodes, strip and sheets).
enum MapSize {
    static let machine = CGSize(width: 300, height: 168)
    static let core = CGSize(width: 300, height: 72)
    static let add = CGSize(width: 236, height: 72)
    static let device = CGSize(width: 320, height: 64)
    static let panel: CGFloat = 336
    /// Ready sessions the panel lists before "+N more on its page".
    static let panelReady = 5
    static let light = CGSize(width: 22, height: 8)
    static let lightRadius: CGFloat = 3
    /// The machine's node in a page's strip: never narrower, so its name and state stay whole; never wider.
    static let headerMin: CGFloat = 360
    static let headerMax: CGFloat = 480
    /// The projects fanned out of a strip.
    static let fan: ClosedRange<CGFloat> = 160...260
    /// The "+N more" line under the fan, which the fan's bus stops above.
    static let moreLine: CGFloat = 20
    /// The link between Core and the machine in a page's strip.
    static let stripLink: CGFloat = Space.s8 * 2
    /// A slot's row on a machine's page.
    static let slotRow: CGFloat = 56
    /// A branch off a tree's trunk: the map's narrow tree, and a page's slots; where a page's trunk stops short of its
    /// last row.
    static let treeBranch: CGFloat = Space.s5 - 1
    static let pageBranch: CGFloat = Space.s4 + 1
    static let pageTail: CGFloat = Space.s6 + Space.half
    /// The link of a sheet's small map.
    static let miniLink: CGFloat = 88
    /// The inline rename field.
    static let renameField: CGFloat = 260
    /// A pulse on a line.
    static let packet = CGSize(width: 10, height: 4)
    /// The gap a cut line leaves either side of its ×.
    static let cutGap: CGFloat = Space.s3h
    /// A line's width: a machine's, and an app's thinner one.
    static let line: CGFloat = 2
    static let deviceLine: CGFloat = 1.5
}

/// How much things dim (the mockup's opacities).
enum MapInk {
    /// An offline machine's last-known rows.
    static let offline = 0.55
    /// The install line once its code expired.
    static let expired = 0.45
    /// The Add Machine node: quieter than a machine.
    static let addNode = 0.85
    /// A machine not there yet, in a sheet's small map: a faint rim instead of a fill.
    static let ghostRim = 0.45
    /// A working slot light at the bottom of its breath.
    static let breathLow = 0.62
    static func line(_ look: MapLine.Look) -> Color {
        switch look {
        case .live: GlassInk.live.opacity(0.6)
        case .idle: GlassInk.secondary.opacity(0.4)
        case .off: GlassInk.tertiary.opacity(0.3)
        case .device: GlassInk.secondary.opacity(0.3)
        case .oldDevice: GlassInk.secondary.opacity(0.16)
        case .cut: GlassInk.red.opacity(0.85)
        case .ghost: GlassInk.tertiary.opacity(0.7)
        case .dead: GlassInk.amber.opacity(0.7)
        // Pulses only, over a line drawn by someone else (a sheet's dashes).
        case .clear: .clear
        }
    }
}

/// The map's motion: clock-driven loops at a gentle frame rate (every frame re-lays out the window) and the timings of
/// its entrance and changes.
enum MapMotion {
    static let frame = Motion.loopFrame
    /// One pulse's trip along a line.
    static let packetLap = 3.6
    /// One step of the marching dashes, and the dash pattern it moves through.
    static let dashPeriod = 0.6
    static let dash: CGFloat = 6
    /// A working slot light's breath, and how far behind its left neighbour each light runs.
    static let breath = 3.2
    static let lightStagger = 0.7
    /// An app not seen for this long has a fainter line.
    static let oldDevice: TimeInterval = 3600
    /// When lines start drawing in, after the nodes start rising: machines and Add, Core's trunk, buses, apps.
    static let machineLine = 0.15
    static let trunkLine = 0.2
    static let busLine = 0.3
    static let appLine = 0.35
    /// From a machine's page back to the map before its node leaves.
    static let backToMap = Motion.move + 0.1
    /// The map making room for the panel.
    static let reflow = Motion.ui + 0.06
}
