import AinkradUI
import SwiftUI

/// The Ainkrad mark (the Spire) inside the app, in one colour: the brand's one-colour cut (a gap around the keystone,
/// the core cut out) in the main ink, white at night and dark by day. The shaded right halves are a little see-through
/// so the facets still read. The app icon keeps the brand colours.
struct AinkradMark: View {
    /// How strong the shaded halves are.
    private static let shade = 0.7

    var body: some View {
        ZStack {
            MarkPart(path: MarkGeometry.leftFace)
            MarkPart(path: MarkGeometry.rightFace).opacity(Self.shade)
            MarkPart(path: MarkGeometry.leftKeystone)
            MarkPart(path: MarkGeometry.rightKeystone).opacity(Self.shade)
        }
        .foregroundStyle(GlassInk.primary)
        .aspectRatio(1, contentMode: .fit)
        .accessibilityHidden(true)
    }
}

/// One part, scaled from the mark's grid into the space it is given.
private struct MarkPart: Shape {
    let path: Path

    func path(in rect: CGRect) -> Path {
        let box = MarkGeometry.box
        let scale = min(rect.width, rect.height) / box.width
        return path.applying(
            CGAffineTransform(translationX: rect.midX - box.midX * scale, y: rect.midY - box.midY * scale)
                .scaledBy(x: scale, y: scale))
    }
}

/// The mark's parts on the brand master's 256 grid (Designs/brand-keystone/make.py), mirrored on the axis x = 128.
/// Built and cut once.
enum MarkGeometry {
    /// The padded square the mark sits in, as the brand's square export: the old image's size and margins.
    static let box = CGRect(x: -8, y: -4, width: 272, height: 272)
    static let axis: CGFloat = 128

    static let leftFace = path("M128 27 Q128 21.5 124.6 25.3 L21.8 193.1 Q17.8 199.2 24.1 197.6 L128 178.5 Z")
        .subtracting(gap)
    static let rightFace = path("M128 27 Q128 21.5 131.4 25.3 L234.2 193.1 Q238.2 199.2 231.9 197.6 L128 178.5 Z")
        .subtracting(gap)
    static let leftKeystone = path(
        "M128.6 92.9 L128 92 L69.3 188.6 Q67.2 191.6 70.3 193.4 C92.5 208.4 110.5 223.5 126.6 239.6 Q127.4 240.6 128.6 240.4 Z"
    ).subtracting(path("M128.6 128.2 L128 127 L107.5 168 L128 211 L128.6 209.8 Z"))
    static let rightKeystone = path(
        "M128 92 L186.7 188.6 Q188.8 191.6 185.7 193.4 C163.5 208.4 145.5 223.5 129.4 239.6 Q128.6 240.6 128 240.9 Z"
    ).subtracting(path("M128 127 L148.5 168 L128 211 Z"))

    /// The whole keystone grown by the gap that parts it from the faces: 6 units a side, about 1 pt in the launcher.
    private static let gap: Path = {
        let keystone = path(
            "M128 92 L67.5 191.5 C92 208 110.5 223.5 126.6 239.6 Q128 241.4 129.4 239.6 C145.5 223.5 164 208 188.5 191.5 Z"
        )
        return keystone.union(keystone.strokedPath(StrokeStyle(lineWidth: 12, lineJoin: .round)))
    }()

    /// An SVG path of absolute M, L, Q, C and Z commands, as the brand master writes them. The data are constants here,
    /// so anything else is a programming error.
    static func path(_ d: String) -> Path {
        var numbers: [CGFloat] = []
        var path = Path()
        var command: Character = "M"
        func take(_ count: Int) -> [CGPoint]? {
            guard numbers.count == count * 2 else { return nil }
            defer { numbers.removeAll() }
            return stride(from: 0, to: numbers.count, by: 2).map { CGPoint(x: numbers[$0], y: numbers[$0 + 1]) }
        }
        for token in d.split(separator: " ") {
            if let letter = token.first, letter.isLetter {
                command = letter
                if letter == "Z" { path.closeSubpath() }
                guard token.count > 1 else { continue }
            }
            guard let value = Double(token.drop { $0.isLetter }) else { preconditionFailure("bad mark path: \(d)") }
            numbers.append(value)
            switch command {
            case "M": if let p = take(1) { path.move(to: p[0]) }
            case "L": if let p = take(1) { path.addLine(to: p[0]) }
            case "Q": if let p = take(2) { path.addQuadCurve(to: p[1], control: p[0]) }
            case "C": if let p = take(3) { path.addCurve(to: p[2], control1: p[0], control2: p[1]) }
            default: preconditionFailure("unsupported mark path command \(command)")
            }
        }
        return path
    }
}
