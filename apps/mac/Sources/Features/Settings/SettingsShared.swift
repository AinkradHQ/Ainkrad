import AinkradKit
import AinkradUI
import Foundation
import Observation

/// What every Settings model needs: the Core account (its connection and live stores), the shell (toasts), and the row
/// that just changed.
@MainActor
struct SettingsContext {
    let account: CoreAccount
    let shell: ShellModel
    let flash: RowFlash

    var core: CoreConnection? { account.connection }
    var stores: CoreStores { account.stores }

    func toast(_ item: ToastItem) { shell.toast = item }

    /// A quiet message in the toast.
    func say(_ text: String) { toast(ToastItem(text, kind: .info)) }
}

/// The row that just changed: its words swap in and it lights once for `Motion.flash`. A newer one replaces the last.
@MainActor @Observable
final class RowFlash {
    private(set) var flashingRow: String?
    @ObservationIgnored private var timer: Task<Void, Never>?

    func mark(_ row: String) {
        flashingRow = row
        timer?.cancel()
        timer = Task { [weak self] in
            try? await Task.sleep(for: .seconds(Motion.flash))
            guard !Task.isCancelled, self?.flashingRow == row else { return }
            self?.flashingRow = nil
        }
    }

    func stop() {
        timer?.cancel()
        flashingRow = nil
    }
}

/// Logging out with Undo (accounts and GitHub connections): the row goes at once and the toast offers Undo; Core is
/// told only when the toast's time is up.
@MainActor @Observable
final class PendingRemovals {
    /// Ids logged out here, hidden while their Undo lasts.
    private(set) var leaving: Set<String> = []
    @ObservationIgnored private var tasks: [String: Task<Void, Never>] = [:]
    @ObservationIgnored private let context: SettingsContext

    init(context: SettingsContext) { self.context = context }

    func remove(
        _ id: String, words: String, delete: @escaping (CoreConnection) async throws(CoreError) -> Void
    ) {
        leaving.insert(id)
        context.flash.mark(id)
        let item = ToastItem(words, action: .undo { [weak self] in self?.keep(id) })
        context.toast(item)
        tasks[id]?.cancel()
        let context = context
        tasks[id] = Task { [weak self] in
            try? await Task.sleep(for: .seconds(item.lifetime))
            guard !Task.isCancelled, let self, let core = context.core else { return }
            do throws(CoreError) {
                try await delete(core)
            } catch .notFound {
                // Gone already.
            } catch {
                context.toast(ToastItem("Unable to log out. \(error.line)", kind: .error))
            }
            leaving.remove(id)
            tasks[id] = nil
        }
    }

    /// Undo: nothing was sent yet.
    func keep(_ id: String) {
        tasks[id]?.cancel()
        tasks[id] = nil
        leaving.remove(id)
        context.flash.mark(id)
    }

    /// Leaving the Core: nothing waits to be sent to it any more.
    func cancelAll() {
        for task in tasks.values { task.cancel() }
        tasks = [:]
        leaving = []
    }
}

/// Move Up, Move Down or a drag in a priority list (agent accounts, GitHub connections): the list shows the new order at
/// once, Core is asked to move the item (`patch` with its new priority, 1 first), and the store reloads to pick up the
/// others Core numbered again around it.
@MainActor
func movePriority<Record: Identifiable & Decodable & Sendable & Equatable>(
    _ item: Record, to index: Int, in list: [Record], store: LiveStore<Record>, context: SettingsContext,
    priority: WritableKeyPath<Record, Int>,
    patch: @escaping @Sendable (Client, Int) async throws -> Record
) where Record.ID == String {
    guard let from = list.firstIndex(where: { $0.id == item.id }),
        let moved = PriorityList.move(list, from: from, to: index), let core = context.core
    else { return }
    for (i, record) in moved.enumerated() { store.edit(record.id) { $0[keyPath: priority] = i + 1 } }
    let target = min(max(index, 0), list.count - 1) + 1
    Task {
        do throws(CoreError) {
            store.upsert(try await core.call { try await patch($0, target) })
        } catch {
            context.say("Unable to change the order. \(error.line)")
        }
        try? await store.reload(using: core)
    }
}

/// The width of a dropdown or a field at a setting row's right (the mockup's 184 pt).
enum SettingsControl {
    static let width = Space.s8 * 5 + Space.s6
    /// A text field that holds a name, an address or a key.
    static let field = Space.s8 * 9
}
