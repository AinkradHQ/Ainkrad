import AinkradKit
import AinkradUI
import SwiftUI

/// Setup over the whole window, as the Settings overlay: the screen goes dark behind the card, and nothing behind it
/// answers until this Mac has a Core. While it shows, it looks for Cores on the network and for a copied pairing link.
struct SetupOverlay: View {
    @Environment(SetupModel.self) private var setup
    @Environment(ShellModel.self) private var shell

    var body: some View {
        ZStack {
            Scrim(opacity: 0.55) {}
            SetupCard().coreModalEntrance()
        }
        // In full screen the lights live in the top bar, under the dark screen: a second set sits on top, so close and
        // leave full screen stay as bright as ever (in a window the system's own lights are above it already).
        .overlay(alignment: .topLeading) {
            if shell.fullScreen {
                FullScreenLights { _ in }.frame(width: MainWindow.lightsInset, height: TopBar.height)
            }
        }
        .ignoresSafeArea()
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Setup")
        .task { await setup.watchNearby() }
        .task { await setup.watchClipboard() }
    }
}

/// The Setup card (mockup `Designs/rebuild/setup/index.html`, v2): the step's picture and the connection map on the
/// left, the form on the right, its page changing in place. Return connects, Esc goes back.
struct SetupCard: View {
    @Environment(SetupModel.self) private var setup
    @Environment(ShellModel.self) private var shell
    @Environment(\.accessibilityReduceMotion) private var reduce

    static let width: CGFloat = 880

    var body: some View {
        CoreTwoPaneCard(visualWidth: 360, minHeight: 470) {
            VStack(spacing: 0) {
                SetupArt(coreName: coreName)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                CoreConnectionMap(nodes).padding(.bottom, Space.s5)
            }
        } content: {
            VStack(alignment: .leading, spacing: Space.s4) { page }
                .id(setup.page)
                .transition(
                    reduce
                        ? .opacity
                        : .asymmetric(
                            insertion: .opacity.combined(with: .offset(x: setup.back ? -12 : 12)), removal: .opacity))
        }
        .frame(width: Self.width)
        .coreAnimation(Motion.out(Motion.move), value: setup.page)
        .coreAnimation(Motion.out(Motion.ui), value: setup.problem)
        .coreAnimation(Motion.out(Motion.ui), value: setup.copied)
        .coreAnimation(Motion.out(Motion.ui), value: setup.nearby)
        .coreAnimation(Motion.out(Motion.move), value: setup.connected)
        .coreEscape {
            guard let back = setup.page.backPage else { return false }
            setup.go(back)
            return true
        }
    }

    @ViewBuilder private var page: some View {
        switch setup.page {
        case .connect: ConnectPage()
        case .code: CodePage()
        case .manual: ManualPage()
        case .whereItRuns: WherePage()
        case .install: InstallPage()
        case .pair: PairPage()
        case .firstMachine: MachinePage(coreName: coreName)
        }
    }

    /// The Core's name once there is one: paired, picked, or the host of a copied link.
    private var coreName: String? {
        setup.picked?.name ?? shell.coreName ?? (setup.copied ?? setup.link).map(\.endpoint.shortName)
    }

    private var nodes: [CoreMapNode] {
        let core: CoreMapNode.State =
            if setup.connected || setup.page == .firstMachine { .done } else if setup.connecting {
                .waiting
            } else if setup.copied != nil || setup.picked != nil { .ready } else { .idle }
        let machine: CoreMapNode.State =
            setup.joined != nil ? .done : setup.page == .firstMachine ? .waiting : .idle
        let coreDetail = ["Not yet", "Found", "Connecting…", "Connected"][core.rank]
        return [
            CoreMapNode(id: "mac", symbol: "desktopcomputer", title: "This Mac", detail: "Ready", state: .ready),
            CoreMapNode(
                id: "core", symbol: "server.rack", title: core == .idle ? "Core" : coreName ?? "Core",
                detail: coreDetail, state: core),
            CoreMapNode(
                id: "machine", symbol: "cpu", title: setup.joined?.name ?? "Machine",
                detail: machine == .done ? "Joined" : machine == .waiting ? "Waiting…" : "Later", state: machine),
        ]
    }
}

extension CoreMapNode.State {
    fileprivate var rank: Int {
        switch self {
        case .idle: 0
        case .ready: 1
        case .waiting: 2
        case .done: 3
        }
    }
}

extension CoreEndpoint {
    /// The first part of the host, for a Core whose name isn't known yet: `home-core` for home-core.local.
    var shortName: String { url.host()?.split(separator: ".").first.map(String.init) ?? display }
}

extension SetupModel.Page {
    /// Where the back button and Esc go.
    var backPage: Self? {
        switch self {
        case .code, .manual, .whereItRuns: .connect
        case .install: .whereItRuns
        case .pair: .install
        default: nil
        }
    }
}
