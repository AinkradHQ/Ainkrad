import SwiftUI

/// A link between two things in a picture: dashes until `on`, then a live line drawn from the start, with a slow glint.
/// Reduce Motion: the line fades in, no glint. Horizontal, or `vertical` (top to bottom).
public struct CoreLinkLine: View {
    let on: Bool
    let vertical: Bool
    @Environment(\.accessibilityReduceMotion) private var reduce
    @State private var drawn: CGFloat = 0

    public init(on: Bool, vertical: Bool = false) {
        self.on = on
        self.vertical = vertical
    }

    public var body: some View {
        ZStack {
            Segment(vertical: vertical)
                .stroke(GlassInk.tertiary.opacity(0.6), style: StrokeStyle(lineWidth: 2, dash: [4, 5]))
            Segment(vertical: vertical).trim(from: 0, to: drawn)
                .stroke(GlassInk.live, style: StrokeStyle(lineWidth: 2.5, lineCap: .round))
                .opacity(reduce ? drawn : 1)
            if on && drawn == 1 && !reduce { Glint(vertical: vertical) }
        }
        .frame(width: vertical ? 3 : nil, height: vertical ? nil : 3)
        .onAppear { drawn = on ? 1 : 0 }
        .onChange(of: on) { _, on in
            withAnimation(reduce ? .easeOut(duration: Motion.hover) : .easeOut(duration: 0.9)) { drawn = on ? 1 : 0 }
        }
        .accessibilityHidden(true)
    }
}

private struct Segment: Shape {
    let vertical: Bool
    func path(in rect: CGRect) -> Path {
        Path {
            $0.move(to: vertical ? CGPoint(x: rect.midX, y: 0) : CGPoint(x: 0, y: rect.midY))
            $0.addLine(to: vertical ? CGPoint(x: rect.midX, y: rect.maxY) : CGPoint(x: rect.maxX, y: rect.midY))
        }
    }
}

/// A short bright stretch that runs along a linked line every few seconds.
private struct Glint: View {
    let vertical: Bool
    @State private var at: CGFloat = -0.2

    var body: some View {
        GeometryReader { g in
            LinearGradient(
                colors: [.clear, .white.opacity(0.85), .clear], startPoint: vertical ? .top : .leading,
                endPoint: vertical ? .bottom : .trailing
            )
            .frame(width: vertical ? g.size.width : 18, height: vertical ? 18 : g.size.height)
            .offset(x: vertical ? 0 : at * g.size.width, y: vertical ? at * g.size.height : 0)
        }
        .clipped()
        .allowsHitTesting(false)
        .onAppear { withAnimation(.easeInOut(duration: 2.4).repeatForever(autoreverses: false)) { at = 1.1 } }
    }
}
