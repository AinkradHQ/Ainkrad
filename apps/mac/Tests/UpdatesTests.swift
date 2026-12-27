import AinkradKit
import Foundation
import Testing

@testable import AinkradMac

/// Updates' rules: which version is older, what each part shows, and the one thing the Updates card asks for.
@MainActor
struct UpdatesTests {
    @Test func versionsCompareByTheirNumbers() {
        #expect(UpdatesModel.older("0.1.0", than: "0.1.1"))
        #expect(UpdatesModel.older("0.9.0", than: "0.10.0"))
        #expect(!UpdatesModel.older("0.10.0-dev", than: "0.10.0"))
        #expect(!UpdatesModel.older("0.2.0", than: "0.1.9"))
    }

    @Test func machinesFollowTheVersionCoreInstalls() {
        let (model, stores) = made()
        stores.runners.load([
            runner("lab", version: "0.1.0"), runner("pi", version: "0.1.0", online: false),
            runner("mac", version: "0.1.0", update: .init(state: .withApp, version: "0.1.1")),
        ])
        model.remember(updates(available: "0.1.1"))
        #expect(model.target == "0.1.1")
        #expect(model.part("core")?.state == .ready)
        #expect(model.part("lab")?.state == .ready)
        #expect(model.part("pi")?.state == .offline)
        #expect(model.part("mac")?.state == .withApp)
        #expect(model.readyCount == 2)
        #expect(UpdatesModel.names(model.ready) == "Core and lab")
        #expect(model.versionLine(runner("pi", version: "0.1.0")) == "0.1.0 → 0.1.1")
    }

    @Test func aRunningCoreShowsItsStepAndAFailedOneItsReason() {
        let (model, _) = made()
        model.remember(
            updates(available: "0.1.1", run: .init(state: .running, version: "0.1.1", step: "Backing up", at: .now)))
        #expect(model.part("core")?.state == .running(step: "Backing up"))
        #expect(model.updating)
        model.remember(
            updates(available: "0.1.1", run: .init(state: .failed, version: "0.1.1", error: "No answer", at: .now)))
        #expect(model.failed?.id == "core")
        #expect(model.details(model.failed!) == "Core 0.1.0 → 0.1.1: No answer")
    }

    @Test func theCoreIconSaysAnUpdateIsReadyOnlyWhileConnected() {
        let (model, _) = made()
        model.remember(updates(available: "0.1.1"))
        let shell = ShellModel()
        shell.link = .connected
        #expect(StatusLook(.core, shell, model).label.hasSuffix("0.1.1 is ready"))
        #expect(StatusLook(.core, shell, model).mark != nil)
        shell.link = .reconnecting
        #expect(StatusLook(.core, shell, model).label.hasSuffix("Reconnecting…"))
    }

    @Test func aMachineOnCoresVersionIsCurrent() {
        let (model, stores) = made()
        stores.runners.load([runner("lab", version: "0.1.0")])
        model.remember(updates(available: nil))
        #expect(model.part("lab")?.state == .current)
        #expect(model.readyCount == 0 && !model.updating)
    }

    // MARK: Helpers

    private func made() -> (UpdatesModel, CoreStores) {
        let stores = CoreStores()
        return (UpdatesModel(stores: stores) { nil }, stores)
    }

    private func updates(available: String?, run: UpdateRun? = nil) -> Updates {
        Updates(
            current: "0.1.0", available: available.map { Release(version: $0, notes: "Fixes") }, auto: true,
            installable: true, run: run)
    }

    private func runner(_ name: String, version: String, online: Bool = true, update: MachineUpdate? = nil) -> Runner {
        Runner(
            id: name, name: name, platform: "linux-x86_64", online: online, agents: [], version: version,
            lastSeenAt: nil,
            update: update)
    }
}
