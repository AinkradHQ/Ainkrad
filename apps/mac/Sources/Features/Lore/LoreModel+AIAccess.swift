import AinkradKit
import AinkradUI
import Foundation

/// Settings → Apps → Lore → AI Sessions: whether their notes tools may search, read and write notes. Core keeps it, so
/// every Mac shows the same switch. A change shows at once and goes to Core after the ones before it, so Core ends on
/// the last; when Core refuses one, a toast says so and the switch shows Core's setting again.
extension LoreModel {
    func loadAIAccess() async {
        do throws(CoreError) {
            aiAccess = try await source.aiAccess()
            aiAccessFailed = false
        } catch {
            aiAccess = nil
            aiAccessFailed = true
        }
    }

    func setAIAccess(_ on: Bool) {
        aiAccess = on
        aiAccessChanges += 1
        let change = aiAccessChanges
        let before = aiAccessChange
        aiAccessChange = Task {
            await before?.value
            do throws(CoreError) {
                let answer = try await source.setAIAccess(on)
                if change == aiAccessChanges { aiAccess = answer }
            } catch {
                showToast(ToastItem("Unable to change notes for AI Sessions. \(error.line)", kind: .error))
                // A newer change is on its way after this one: it says how it ends.
                if change == aiAccessChanges { await loadAIAccess() }
            }
        }
    }
}
