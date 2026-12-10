import AinkradUI
import SwiftUI

/// The picture for each Setup step (mockup v2), composed of AinkradUI's art parts. It changes with the page and with
/// what Setup knows (a found Core, a copied link, a joined machine).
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
        // The three connect pages share one picture, so it stays put while they change.
        .id(setup.page == .code || setup.page == .manual ? .connect : setup.page)
    }

    private var installLines: [CoreTerminalArt.Line] {
        setup.place.commands.map { .init("$ " + $0) } + [.init("✓ Core is running", tone: .positive)]
    }
}

/// This Mac and the Core, a link card between them: it floats until there is a link, waits by the Mac, travels toward
/// the Core while connecting, and fades once the line has drawn itself.
private struct LinkArt: View {
    let coreName: String?
    @Environment(SetupModel.self) private var setup
    @Environment(\.accessibilityReduceMotion) private var reduce

    var body: some View {
        let have = setup.copied != nil || setup.picked != nil
        let searching = setup.page == .code || !setup.nearby.isEmpty
        VStack(spacing: Space.s5) {
            CoreArtCard(
                symbol: have ? "checkmark" : "link", title: cardTitle, detail: cardDetail,
                tone: have ? .positive : .accent
            )
            .coreFloat(!have)
            .offset(x: reduce ? 0 : cardX(have), y: reduce || !have ? 0 : 22)
            .scaleEffect(setup.connecting && !reduce ? 0.9 : 1)
            .opacity(setup.connected ? 0 : 1)
            .coreAnimation(.easeInOut(duration: 0.8), value: have)
            .coreAnimation(.easeInOut(duration: 0.9), value: setup.connecting)
            .coreAnimation(Motion.out(Motion.move), value: setup.connected)
            HStack(alignment: .top, spacing: 0) {
                CoreArtStop("This Mac") { CoreArtTile("desktopcomputer") }
                CoreLinkLine(on: setup.connected, busy: setup.connecting).frame(width: 70, height: 64)
                    .padding(.horizontal, -Space.s8)
                CoreArtStop(have || setup.page == .manual ? coreName ?? "Your Core" : "Your Core") {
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

    private var cardDetail: String {
        if let copied = setup.copied { return copied.code }
        if setup.page == .connect { return "ainkrad://pair…" }
        return setup.code.isEmpty ? "XXXX-XXXX" : setup.code
    }
}

/// Where the new Core will run.
private struct PlaceArt: View {
    let place: SetupModel.Place

    var body: some View {
        VStack(spacing: Space.s6) {
            CoreHostArt(place.host).frame(height: 140)
            Text(place.title).coreFont(size: MacTextSize.detail, weight: .semibold).foregroundStyle(GlassInk.secondary)
        }
    }
}

/// The pair step: the Core's terminal prints the link; once it is copied, a "Copied" card comes to this Mac.
private struct PairArt: View {
    @Environment(SetupModel.self) private var setup
    @Environment(\.accessibilityReduceMotion) private var reduce

    var body: some View {
        let code = setup.copied?.code ?? "XXXX-XXXX"
        let found = setup.connecting || setup.connected
        VStack(spacing: Space.s5) {
            CoreTerminalArt([
                .init("$ ainkrad-core pair"), .init(code, tone: .neutral),
                .init("ainkrad://pair?core=…&code=\(code)", tone: .accent),
            ])
            CoreArtCard(symbol: "checkmark", title: "Copied", detail: code, tone: .positive)
                .opacity(found ? 1 : 0)
                .offset(y: found || reduce ? 0 : -12)
                .coreAnimation(Motion.out(Motion.move), value: found)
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
            CoreArtStop(coreName ?? "Core") { CoreArtTile("server.rack", tone: .positive) }
            CoreLinkLine(on: joined != nil, vertical: true).frame(height: 30)
            CoreArtStop(joined?.name ?? "Your first machine", quiet: joined == nil) {
                if joined != nil {
                    CoreArtTile("cpu", tone: .positive, badge: "checkmark")
                        .transition(.scale(scale: 0.9).combined(with: .opacity))
                } else {
                    CoreArtSlot()
                }
            }
        }
        .coreAnimation(Motion.out(Motion.move), value: joined)
    }
}

extension SetupModel.Place {
    /// The place as a picture.
    fileprivate var host: CoreHostArt.Kind {
        switch self {
        case .linux: .servers
        case .mac: .computer(mark: Image("AinkradMark"))
        case .docker: .containers
        }
    }
}
