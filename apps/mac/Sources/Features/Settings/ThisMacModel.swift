import AinkradKit
import AinkradUI
import Foundation
import Observation

/// General → This Core: this Mac as Core lists it, renaming it, and leaving the Core (Disconnect or Forget).
@MainActor @Observable
final class ThisMacModel {
    /// This Mac as Core lists it.
    private(set) var me: Device?
    @ObservationIgnored private let context: SettingsContext
    @ObservationIgnored private let setup: SetupModel
    /// Everything that holds this Core's state lets go of it.
    @ObservationIgnored var onLeave: () -> Void = {}

    /// The row a rename lights.
    static let row = "mac"

    init(context: SettingsContext, setup: SetupModel) {
        self.context = context
        self.setup = setup
    }

    /// The line under this Mac's name. As a machine it goes by its host name, which Machines and AI Sessions show
    /// (2027-01-01 walk), so a different one is said here.
    static func line(name: String, machine: String?) -> String {
        guard let machine, machine != name else { return "This Mac, as Machines and Devices show it" }
        return "Shown as “\(machine)” in Machines and AI Sessions"
    }

    func load() async {
        guard let core = context.core, let me = try? await core.call({ try await $0.getMe().ok.body.json }) else {
            return
        }
        self.me = me.device
    }

    func heard(_ event: Event) {
        guard event.kind == "device.updated", event.subject == me?.id,
            let device = try? event.data(as: Device.self)
        else { return }
        me = device
    }

    /// Renames this Mac (`PATCH /devices/{id}`), with Undo in the toast.
    func rename(to name: String) async {
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let core = context.core, let device = me, !name.isEmpty, name != device.name else { return }
        do throws(CoreError) {
            me = try await core.call {
                try await $0.renameDevice(path: .init(id: device.id), body: .json(.init(name: name))).ok.body.json
            }
            context.flash.mark(Self.row)
            let was = device.name
            context.toast(
                ToastItem(
                    "Renamed this Mac to \(name)",
                    action: .undo { [weak self] in Task { await self?.rename(to: was) } }))
        } catch {
            context.toast(ToastItem("Unable to rename this Mac. \(error.line)", kind: .error))
        }
    }

    /// Disconnect this Mac…: Core revokes its token, then setup starts again.
    func disconnect() async {
        do {
            try await context.account.signOut(revoke: true)
            context.toast(ToastItem("Disconnected. Setup opens next.", kind: .info))
        } catch {
            context.toast(ToastItem("Unable to disconnect. \(error.line)", kind: .error))
        }
    }

    /// Forget This Core…: signs out here only; nothing on Core is deleted.
    func forget() async {
        try? await context.account.signOut(revoke: false)
    }

    /// This Mac left its Core, from here or not (`CoreAccount.onSignedOut`): Settings close and Setup starts over.
    func left() {
        onLeave()
        me = nil
        context.shell.settingsOpen = false
        setup.startOver()
    }
}
