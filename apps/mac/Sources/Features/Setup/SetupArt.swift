import AinkradUI
import SwiftUI

/// The picture for each Setup step (mockup v2), made of AinkradUI's art pieces: tiles, cards, a terminal, link lines and
/// their calm loops. It changes with the page and with what Setup knows (a found Core, a copied link, a joined machine).
struct SetupArt: View {
    let coreName: String?
    @Environment(SetupModel.self) private var setup

    var body: some View {
        Group {
            switch setup.page {
            case .connect, .code, .manual: LinkArt(coreName: coreName)
            case .whereItRuns: PlaceArt(place: setup.place).id(setup.place)
            case .install: CoreTerminalArt(installLines).id(setup.place)
            case .pair: PairArt()
            case .firstMachine: MachineArt(coreName: coreName)
            }
        }
        .transition(.opacity)
        .id(setup.page == .code || setup.page == .manual ? .connect : setup.page)
    }

    private var installLines: [CoreTerminalArt.Line] {
        setup.place.commands.map { .init("$ " + $0) } + [.init("✓ Core is running on :7420", tone: .positive)]
    }
}

/// This Mac and the Core, a link card between them: it floats until there is a link, then moves to the Mac, and the
/// line draws itself on Connect.
private struct LinkArt: View {
    let coreName: String?
    @Environment(SetupModel.self) private var setup
    @Environment(\.accessibilityReduceMotion) private var reduce

    var body: some View {
        let have = setup.copied != nil || setup.picked != nil
        let searching = setup.page == .code || !setup.nearby.isEmpty
        VStack(spacing: Space.s5) {
            CoreArtCard(
                symbol: have ? "checkmark" : "link", title: cardTitle,
                detail: setup.copied?.code
                    ?? (setup.page == .connect ? "ainkrad://pair…" : setup.code.isEmpty ? "XXXX-XXXX" : setup.code),
                tone: have ? .positive : .accent
            )
            .coreFloat(!have)
            .offset(x: reduce ? 0 : cardX(have), y: reduce ? 0 : have ? 22 : 0)
            .scaleEffect(setup.connecting && !reduce ? 0.9 : 1)
            .opacity(setup.connected ? 0 : 1)
            .coreAnimation(.easeInOut(duration: 0.8), value: have)
            .coreAnimation(.easeInOut(duration: 0.9), value: setup.connecting)
            .coreAnimation(Motion.out(Motion.move), value: setup.connected)
            HStack(alignment: .top, spacing: 0) {
                Stop(name: "This Mac") { CoreArtTile("desktopcomputer") }
                CoreLinkLine(on: setup.connected, busy: setup.connecting).frame(width: 70, height: 64)
                Stop(name: have || setup.page == .manual ? coreName ?? "Your Core" : "Your Core") {
                    CoreArtTile("server.rack", tone: setup.connected ? .positive : nil)
                        .coreRipple(searching && !setup.connected)
                        .coreBreathing(setup.connecting)
                }
            }
        }
    }

    /// The card waits by this Mac once there is a link, and travels toward the Core while connecting.
    private func cardX(_ have: Bool) -> CGFloat { setup.connecting || setup.connected ? 12 : have ? -26 : 0 }

    private var cardTitle: String {
        switch setup.page {
        case .manual: "Address + code"
        case .code: "Pairing code"
        default: "Pairing link"
        }
    }
}

/// Where the Core will run: a rack of servers, a Mac, or containers.
private struct PlaceArt: View {
    let place: SetupModel.Place
    @State private var shown = false

    var body: some View {
        VStack(spacing: Space.s6) {
            Group {
                switch place {
                case .linux:
                    VStack(spacing: Space.s2) {
                        ForEach(0..<3, id: \.self) { i in
                            HStack(spacing: Space.s2) {
                                coreShape(1.5).fill(GlassInk.green).frame(width: 6, height: 6)
                                    .coreBreathing()
                                coreShape(2).fill(GlassInk.tertiary.opacity(0.5)).frame(width: 52, height: 4)
                                Spacer()
                            }
                            .padding(.horizontal, Space.s3)
                            .frame(width: 120, height: 36)
                            .background(GlassInk.well, in: coreShape(Radius.control))
                            .overlay { coreShape(Radius.control).strokeBorder(GlassInk.wellEdge.opacity(0.4)) }
                            .coreRise(shown, i)
                        }
                    }
                case .mac:
                    VStack(spacing: 0) {
                        Image("AinkradMark").resizable().scaledToFit().frame(width: 32, height: 32)
                            .frame(width: 140, height: 84)
                            .background(GlassInk.stage, in: coreShape(6))
                            .padding(Space.s2 + 2)
                            .background(GlassInk.well, in: coreShape(Radius.cardMac))
                            .overlay { coreShape(Radius.cardMac).strokeBorder(GlassInk.wellEdge.opacity(0.4)) }
                        Rectangle().fill(GlassInk.well).frame(width: 24, height: 16)
                        coreShape(3).fill(GlassInk.well).frame(width: 68, height: 8)
                    }
                    .coreRise(shown, 0)
                case .docker:
                    VStack(spacing: Space.s1) {
                        Crate().coreRise(shown, 2)
                        HStack(spacing: Space.s2) {
                            Crate().coreRise(shown, 0)
                            Crate().coreRise(shown, 1)
                        }
                    }
                }
            }
            .frame(height: 140)
            Text(place.title).coreFont(size: MacTextSize.detail, weight: .semibold).foregroundStyle(GlassInk.secondary)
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
        .background(GlassInk.well, in: coreShape(Radius.control))
        .overlay { coreShape(Radius.control).strokeBorder(GlassInk.wellEdge.opacity(0.4)) }
    }
}

/// The pair step: the Core's terminal prints the link; once it is copied, a "Copied" card comes to this Mac.
private struct PairArt: View {
    @Environment(SetupModel.self) private var setup
    @Environment(\.accessibilityReduceMotion) private var reduce

    var body: some View {
        VStack(spacing: Space.s5) {
            CoreTerminalArt([
                .init("$ ainkrad-core pair"), .init("K7QF-2M9X", tone: .neutral),
                .init("ainkrad://pair?core=…&code=K7QF-2M9X", tone: .accent),
            ])
            CoreArtCard(symbol: "checkmark", title: "Copied", detail: setup.copied?.code ?? "", tone: .positive)
                .opacity(setup.connecting || setup.connected ? 1 : 0)
                .offset(y: setup.connecting || setup.connected || reduce ? 0 : -12)
                .coreAnimation(Motion.out(Motion.move), value: setup.connecting || setup.connected)
        }
    }
}

/// The machine step: the Core above, the first machine below; it lands with a check once it joins.
private struct MachineArt: View {
    let coreName: String?
    @Environment(SetupModel.self) private var setup

    var body: some View {
        let joined = setup.joined
        VStack(spacing: Space.s2) {
            Stop(name: coreName ?? "Core") { CoreArtTile("server.rack", tone: .positive) }
            CoreLinkLine(on: joined != nil, vertical: true).frame(height: 30)
            Stop(name: joined?.name ?? "Your first machine", quiet: joined == nil) {
                if joined != nil {
                    CoreArtTile("cpu", tone: .positive)
                        .overlay(alignment: .topTrailing) {
                            Image(systemName: "checkmark").coreFont(size: 10, weight: .bold).foregroundStyle(.white)
                                .frame(width: 18, height: 18).background(GlassInk.green, in: coreShape(5))
                                .offset(x: 6, y: -6)
                        }
                        .transition(.scale(scale: 0.9).combined(with: .opacity))
                } else {
                    coreShape(15).strokeBorder(GlassInk.tertiary, style: StrokeStyle(lineWidth: 1.5, dash: [5, 6]))
                        .frame(width: 64, height: 64)
                        .coreRipple()
                }
            }
        }
        .coreAnimation(Motion.out(Motion.move), value: joined)
    }
}

/// A tile with its name under it.
private struct Stop<Tile: View>: View {
    let name: String
    var quiet = false
    @ViewBuilder let tile: Tile

    var body: some View {
        VStack(spacing: Space.s2) {
            tile
            Text(name).coreFont(size: MacTextSize.detail, weight: quiet ? .regular : .semibold)
                .foregroundStyle(quiet ? GlassInk.tertiary : GlassInk.secondary)
                .lineLimit(1)
        }
        .frame(width: 140)
    }
}
