import AinkradKit
import AinkradUI
import SwiftUI

extension View {
    /// Update Now… on a machine that runs AI Sessions: asks first, because they stop.
    func updateNowConfirm(_ name: String, isPresented: Binding<Bool>, run: @escaping () -> Void) -> some View {
        coreConfirm(
            "Update \(name) now?", isPresented: isPresented,
            message: "Its AI Sessions stop. You can continue them once the machine is back.",
            confirmTitle: "Update Now",
            onConfirm: run)
    }
}

/// A machine's update in a word, for its node's last line on the Machines map (the approved mockup's `upd*.png`); none
/// when it is on Core's version.
struct MachineUpdateLine: View {
    let runner: Runner
    @Environment(UpdatesModel.self) private var updates
    @Environment(\.corePalette) private var palette

    var body: some View {
        if let (text, color) = look {
            HStack(spacing: Space.s1h) {
                StatusDot(color: color, size: StatusDot.small)
                Text(text).lineLimit(1)
            }
            .coreFont(size: MacTextSize.detail)
            .foregroundStyle(GlassInk.secondary)
        }
    }

    private var look: (String, Color)? {
        let part = updates.part(runner.id)
        let target = part?.next ?? ""
        switch part?.state {
        case .ready: return ("Update \(target) ready", GlassInk.primary)
        case .waiting: return ("\(target) waits for its AI Sessions", palette.tone(.caution))
        case .running: return ("Installing \(target)…", palette.tone(.caution))
        case .failed: return ("The update didn't finish", palette.tone(.critical))
        case .offline where updates.behind(runner): return ("Needs an update · when it's back", palette.tone(.caution))
        default: return nil
        }
    }
}

/// The Update block of a machine's panel and page: what its update is doing and its one action.
struct MachineUpdateSection: View {
    let runner: Runner
    @Environment(UpdatesModel.self) private var updates
    @State private var confirming = false

    var body: some View {
        if let part = updates.part(runner.id), let (title, line) = words(part) {
            VStack(alignment: .leading, spacing: Space.s1) {
                Text("Update").coreFont(size: MacTextSize.body, weight: .semibold)
                Text(title).coreFont(size: MacTextSize.body, weight: .medium)
                Text(line).coreFont(size: MacTextSize.detail).foregroundStyle(GlassInk.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                HStack {
                    Spacer(minLength: 0)
                    action(part)
                }
            }
            .updateNowConfirm(runner.name, isPresented: $confirming) {
                Task { await updates.updateMachine(runner.id, now: true) }
            }
        }
    }

    private func words(_ part: UpdatesModel.Part) -> (String, String)? {
        let target = part.next ?? ""
        switch part.state {
        case .ready: return ("Ainkrad \(target) is ready", "Installs at a quiet moment, when nothing runs here.")
        case .waiting: return ("\(target) waits for its AI Sessions", "It installs when they finish, or now.")
        case .running(let step): return ("Updating to \(target)", step)
        case .failed(let why): return ("The update didn't finish", why)
        case .offline where updates.behind(runner): return ("Needs \(target)", "It updates when it's back.")
        default: return nil
        }
    }

    @ViewBuilder private func action(_ part: UpdatesModel.Part) -> some View {
        switch part.state {
        case .ready:
            Button("Update") { Task { await updates.updateMachine(runner.id, now: false) } }
                .buttonStyle(CoreButtonStyle(.secondary))
        case .waiting:
            Button("Update Now…") { confirming = true }.buttonStyle(CoreButtonStyle(.secondary))
        case .failed:
            Button("Try Again") { Task { await updates.retry(part) } }.buttonStyle(CoreButtonStyle(.secondary))
        case .running:
            CoreBusyBar().frame(maxWidth: .infinity)
        default:
            EmptyView()
        }
    }
}
