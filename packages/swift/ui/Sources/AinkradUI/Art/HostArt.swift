import SwiftUI

/// Where something runs, as a picture: a rack of servers with live lights, a computer showing `mark`, or a stack of
/// containers. Its parts rise in one after another.
public struct CoreHostArt: View {
    public enum Kind {
        case servers
        /// Use `.computer { … }`: any view as the screen's mark, drawn 32 pt square.
        case computer(mark: AnyView)

        /// A computer showing `mark`, fitted into a 32 pt square.
        public static func computer(@ViewBuilder mark: () -> some View) -> Kind { .computer(mark: AnyView(mark())) }
        case containers
    }

    let kind: Kind
    @State private var shown = false

    public init(_ kind: Kind) { self.kind = kind }

    public var body: some View {
        Group {
            switch kind {
            case .servers:
                VStack(spacing: Space.s2) {
                    ForEach(0..<3, id: \.self) { i in
                        HStack(spacing: Space.s2) {
                            Crate.light.frame(width: 6, height: 6)
                            coreShape(2).fill(GlassInk.tertiary.opacity(0.5)).frame(width: 52, height: 4)
                            Spacer(minLength: 0)
                        }
                        .padding(.horizontal, Space.s3)
                        .frame(width: 120, height: 36)
                        .coreArtWell()
                        .coreRise(shown, i)
                    }
                }
            case .computer(let mark):
                VStack(spacing: 0) {
                    mark.frame(width: 32, height: 32)
                        .frame(width: 140, height: 84)
                        .background(GlassInk.stage, in: coreShape(6))
                        .padding(Space.s2 + 2)
                        .coreArtWell(radius: Radius.cardMac)
                    Rectangle().fill(GlassInk.well).frame(width: 24, height: 16)
                    coreShape(3).fill(GlassInk.well).frame(width: 68, height: 8)
                }
                .coreRise(shown, 0)
            case .containers:
                VStack(spacing: Space.s1) {
                    Crate().coreRise(shown, 2)
                    HStack(spacing: Space.s2) {
                        Crate().coreRise(shown, 0)
                        Crate().coreRise(shown, 1)
                    }
                }
            }
        }
        .onAppear { shown = true }
        .accessibilityHidden(true)
    }
}

private struct Crate: View {
    var body: some View {
        VStack(spacing: 6) {
            ForEach(0..<3, id: \.self) { _ in coreShape(1).fill(GlassInk.tertiary.opacity(0.5)).frame(height: 2) }
        }
        .padding(.horizontal, 10)
        .frame(width: 48, height: 40)
        .coreArtWell()
    }

    /// A server's light, breathing on Core Animation (a clock-drawn breath re-rendered the window 15 times a second).
    @ViewBuilder fileprivate static var light: some View {
        #if os(macOS)
        BreathingDot(color: GlassInk.green, radius: 1.5, period: Motion.tick * 4, low: 0.6)
        #else
        coreShape(1.5).fill(GlassInk.green).coreBreathing()
        #endif
    }
}
