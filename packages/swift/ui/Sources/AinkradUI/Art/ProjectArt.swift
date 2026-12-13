import SwiftUI

/// A project's identity (Ahmed, 2026-12-12, the Projects mockup `art.js`): its own hue family and its own composition,
/// chosen from its id, so it reads at a glance like an app icon and never changes. The same mark is used on the card, in
/// the project's rail and header, and in New Project. Rounded rects and soft ridges only, calm tones, no glow, and no data
/// inside it: the data sits beside it as words.
public struct ProjectIdentity: Equatable, Sendable {
    /// The five compositions of the mockup.
    public enum Family: String, CaseIterable, Sendable {
        case ridges, blocks, nested, bands, tiles
    }

    /// Hues spread around the wheel, in degrees; gold and yellow (40 to 70) are skipped on purpose.
    static let hues: [Double] = [214, 168, 268, 14, 132, 326, 192, 238]

    /// Degrees on the colour wheel.
    public let hue: Double
    public let family: Family
    /// Seeds the composition's details (how many ridges, where the blocks sit).
    let seed: UInt32

    /// The identity of the project with this id. `slot`, its place among the projects (the mockup's rule), picks the hue,
    /// the composition and its details, so neighbours never share a colour and a preview made before the project has an
    /// id (New Project) draws the same picture; without a slot all of it comes from the id.
    public init(id: String, slot: Int? = nil) {
        let hash = Self.fnv(slot.map { "slot \($0)" } ?? id)
        seed = hash
        if let slot, slot >= 0 {
            hue = Self.hues[slot % Self.hues.count]
            family = Family.allCases[(slot + slot / Family.allCases.count) % Family.allCases.count]
        } else {
            hue = Self.hues[Int(hash % UInt32(Self.hues.count))]
            family = Family.allCases[Int(hash / UInt32(Self.hues.count) % UInt32(Family.allCases.count))]
        }
    }

    /// FNV-1a over the id's bytes: stable across launches, unlike `hashValue`.
    static func fnv(_ text: String) -> UInt32 {
        var hash: UInt32 = 2_166_136_261
        for byte in text.utf8 { hash = (hash ^ UInt32(byte)) &* 16_777_619 }
        return hash
    }

    /// The `k`th tone of the family, light (0) to deep (4): `hsl(h, 22+5k %, 72-11k %)`.
    func tone(_ k: Int) -> Color {
        Self.hsl(hue, saturation: 0.22 + 0.05 * Double(k), lightness: 0.72 - 0.11 * Double(k))
    }

    /// The stage under the shapes: deep at night, pale by day.
    var stage: Color {
        GlassInk.adaptive(
            Self.hsl(hue, saturation: 0.2, lightness: 0.2), day: Self.hsl(hue, saturation: 0.28, lightness: 0.86))
    }

    /// HSL as SwiftUI's HSB.
    static func hsl(_ hue: Double, saturation s: Double, lightness l: Double) -> Color {
        let brightness = l + s * min(l, 1 - l)
        let sat = brightness == 0 ? 0 : 2 * (1 - l / brightness)
        return Color(hue: hue / 360, saturation: sat, brightness: brightness)
    }
}

/// A project's picture: its identity drawn to fill the frame, cropped like the mockup's `slice`. It drifts a few points,
/// slowly, while `drifts`; under Reduce Motion it holds still.
public struct ProjectArt: View {
    let identity: ProjectIdentity
    let drifts: Bool

    public init(id: String, slot: Int? = nil, drifts: Bool = true) {
        identity = ProjectIdentity(id: id, slot: slot)
        self.drifts = drifts
    }

    public var body: some View {
        identity.stage
            .overlay {
                LoopPhase(on: drifts, leg: .easeInOut(duration: Art.driftSeconds), reverses: true) { far in
                    ArtShapes(identity: identity)
                        .offset(x: far ? Art.drift : 0, y: far ? -Art.drift / 2 : 0)
                        .scaleEffect(Art.overscan)
                }
            }
            .clipped()
            .accessibilityHidden(true)
    }
}

/// The numbers of the picture, in the mockup's own units: a 400 × 150 stage (150 × 150 for a square mark).
private enum Art {
    static let wide = CGSize(width: 400, height: 150)
    static let square = CGSize(width: 150, height: 150)
    /// Wider than 3:2 draws the wide stage.
    static let wideAspect: CGFloat = 1.5
    /// The drift: a few points over several seconds, there and back.
    static let drift: CGFloat = 4
    static let driftSeconds = 9.0
    /// Drawn a little larger, so the drift never shows the stage's edge.
    static let overscan: CGFloat = 1.06
    static let blockRadius: CGFloat = 10
    static let nestedRadius: CGFloat = 14
    static let bandRadius: CGFloat = 14
    static let tileGap: CGFloat = 6
}

/// A seeded generator: the mockup's `seed()` (FNV mixing), so each project keeps its composition.
private struct Seeded {
    var state: UInt32
    mutating func next() -> CGFloat {
        state = (state ^ (state >> 15)) &* 2_246_822_507
        return CGFloat(state) / 4_294_967_296
    }
}

private struct ArtShapes: View {
    let identity: ProjectIdentity

    var body: some View {
        Canvas { ctx, size in
            let stage = size.width / max(size.height, 1) > Art.wideAspect ? Art.wide : Art.square
            // Cover the frame (`xMidYMid slice`): scale to the larger ratio, centred.
            let scale = max(size.width / stage.width, size.height / stage.height)
            ctx.translateBy(x: (size.width - stage.width * scale) / 2, y: (size.height - stage.height * scale) / 2)
            ctx.scaleBy(x: scale, y: scale)
            draw(&ctx, stage)
        }
    }

    private func draw(_ ctx: inout GraphicsContext, _ stage: CGSize) {
        var rnd = Seeded(state: identity.seed)
        let w = stage.width
        let h = stage.height
        func rect(_ x: CGFloat, _ y: CGFloat, _ rw: CGFloat, _ rh: CGFloat, _ r: CGFloat, _ k: Int, _ op: Double) {
            let path = Path(roundedRect: CGRect(x: x, y: y, width: rw, height: rh), cornerRadius: r, style: .continuous)
            ctx.fill(path, with: .color(identity.tone(k).opacity(op)))
        }
        switch identity.family {
        case .ridges:
            for k in 0..<4 {
                let base = h * (0.32 + CGFloat(k) * 0.17)
                let n = 4 + Int(rnd.next() * 3)
                let step = w / CGFloat(n)
                var path = Path()
                path.move(to: CGPoint(x: 0, y: h))
                path.addLine(to: CGPoint(x: 0, y: base))
                for j in 0...n {
                    let x = CGFloat(j) * step
                    let y = base - (j % 2 == 1 ? 1 : 0.2) * h * (0.1 + rnd.next() * 0.16)
                    path.addQuadCurve(to: CGPoint(x: x, y: y), control: CGPoint(x: x - step / 2, y: y - 6))
                }
                path.addLine(to: CGPoint(x: w, y: h))
                path.closeSubpath()
                ctx.fill(path, with: .color(identity.tone(k + 1).opacity(0.92)))
            }
        case .blocks:
            let n = 4 + Int(rnd.next() * 2)
            for k in 0..<n {
                let x = w * 0.12 + CGFloat(k) * w * (0.07 + rnd.next() * 0.03)
                let bw = w * 0.5 * (0.7 + rnd.next() * 0.5)
                rect(x, h * 0.12 + CGFloat(k) * h * 0.15, bw, h * 0.26, Art.blockRadius, min(4, k), 0.95)
            }
        case .nested:
            let cx = w * (0.35 + rnd.next() * 0.3)
            let cy = h * 0.55
            for k in 0..<5 {
                let rw = w * (1.1 - CGFloat(k) * 0.2)
                let rh = h * (1.25 - CGFloat(k) * 0.22)
                rect(cx - rw / 2, cy - rh / 2, rw, rh, Art.nestedRadius + CGFloat(k) * 2, min(3, k), 0.7)
            }
        case .bands:
            let angle = Angle.degrees(Double(-22 - rnd.next() * 10))
            var turned = ctx
            turned.translateBy(x: w / 2, y: h / 2)
            turned.rotate(by: angle)
            turned.translateBy(x: -w / 2, y: -h / 2)
            for k in 0..<4 {
                let path = Path(
                    roundedRect: CGRect(x: -w * 0.3 + CGFloat(k) * w * 0.36, y: -h, width: w * 0.3, height: h * 3),
                    cornerRadius: Art.bandRadius, style: .continuous)
                turned.fill(path, with: .color(identity.tone(1 + k % 3).opacity(0.55)))
            }
        case .tiles:
            let columns = w > h * Art.wideAspect ? 6 : 3
            let side = w / CGFloat(columns)
            let gap = Art.tileGap
            for row in 0..<Int((h / side).rounded(.up)) {
                for column in 0..<columns where rnd.next() > 0.2 {
                    let tone = 1 + Int(rnd.next() * 3)
                    rect(
                        CGFloat(column) * side + gap / 2, CGFloat(row) * side + gap / 2, side - gap, side - gap,
                        Art.blockRadius, tone, 0.5)
                }
            }
        }
    }
}
