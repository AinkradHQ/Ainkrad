import AinkradKit
import Foundation

extension MachinesModel {
    /// How many AI Sessions a machine runs at once (`PATCH /runners/{id}`, contracts C5), from Settings → Machines: Core
    /// tells the machine, which says hello again with the new count (`runner.online`, before the reply). Why it failed,
    /// in words for the machine's row, or nil.
    func setSlots(_ runner: Runner, to count: Int) async -> String? {
        guard let core = connectionNow else { return "This Mac isn't connected to a Core." }
        do throws(CoreError) {
            let updated = try await core.call {
                try await $0.updateRunner(path: .init(id: runner.id), body: .json(.init(slots: count))).ok.body.json
            }
            stores.runners.upsert(updated)
            return nil
        } catch .runnerTimeout {
            return "\(runner.name) didn't answer. Try again."
        } catch .runnerOffline {
            return "\(runner.name) is offline. Slots change once it's back."
        } catch .conflict {
            return "\(runner.name) couldn't save the new count. Try again."
        } catch .notFound {
            return "\(runner.name) is no longer on this Core."
        } catch {
            return error.line
        }
    }
}
