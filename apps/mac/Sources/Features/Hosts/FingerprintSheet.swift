import AinkradUI
import SwiftUI

/// The fingerprint card: a first connect to a host the machine has never seen shows the host's keys to compare, with
/// Trust and Connect, instead of ssh's yes/no prompt in the terminal (2026-12-26). The machine saves only
/// the keys shown here.
struct FingerprintSheet: View {
    @Environment(HostsModel.self) private var model

    var body: some View {
        if let ask = model.fingerprints {
            CoreSheet(
                "Trust \(ask.name)?", symbol: "key.viewfinder",
                subtitle:
                    "\(ask.machineName) hasn't connected to it before. Compare these with the host's own keys."
            ) {
                VStack(alignment: .leading, spacing: Space.s2) {
                    ForEach(ask.keys) { key in
                        VStack(alignment: .leading, spacing: Space.half) {
                            Text(key.type).coreFont(size: MacTextSize.detail).foregroundStyle(GlassInk.tertiary)
                            Text(key.fingerprint).coreFont(size: MacTextSize.detail, design: .monospaced)
                                .foregroundStyle(GlassInk.primary).textSelection(.enabled)
                        }
                        .padding(Space.s3)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .coreWell(radius: Radius.control)
                    }
                    Text("On the host, `ssh-keygen -lf` on its key files prints the same lines.")
                        .coreFont(size: MacTextSize.detail).foregroundStyle(GlassInk.tertiary)
                }
            } footer: {
                CoreDialogFooter(
                    cancel: CoreAction("Cancel", key: .cancel) { model.fingerprints = nil },
                    primary: CoreAction("Trust and Connect", key: .primary) { model.trustAndConnect() })
            }
        }
    }
}
