import AinkradUI
import SwiftUI

/// Settings → Apps → Hosts: the machine ssh runs on when you connect, and whether hosts are checked when the shelf shows.
struct HostsSettings: View {
    @Environment(HostsModel.self) private var hosts
    @AppStorage(Prefs.hostsMachine) private var machine: String
    @AppStorage(Prefs.hostsCheckOnShow) private var checkOnShow: Bool

    var body: some View {
        VStack(spacing: Space.s4) {
            GlassSection(
                "Connecting", sub: "Where ssh runs when you connect to a host", symbol: Route.hosts.symbol,
                hue: .accent, index: 0
            ) {
                CoreSettingLine(
                    "Connect from",
                    sub: "A host’s page can pick another machine for one connection; the last pick stays"
                ) {
                    CoreSelect(
                        nil, selection: $machine,
                        options: [CoreSelectOption("", "The first machine online")]
                            + hosts.machines.map {
                                CoreSelectOption($0.id, $0.name, symbol: $0.symbol, note: $0.online ? nil : "Offline")
                            },
                        accessibilityLabel: "Connect from"
                    )
                    .frame(width: HostsLayout.settingsSelect)
                }
            }
            GlassSection(
                "Reachability", sub: "A machine tries each host’s port for at most 3 seconds",
                symbol: "dot.radiowaves.right",
                hue: .accent, index: 1
            ) {
                SwitchLine(
                    title: "Check hosts when Hosts shows",
                    sub: "At most once a minute per host, never in a loop. A host’s page checks it too.",
                    isOn: $checkOnShow)
            }
        }
    }
}
