import AinkradKit
import AinkradUI
import Foundation

/// Settings → Apps → Lore → AI Sessions: whether their notes tools may search, read and write notes. Core keeps it, so
/// every Mac shows the same switch; a change shows at once and goes back, with a toast, when Core refuses it.
extension LoreModel {
    func loadAIAccess() async {
        do throws(CoreError) {
            aiAccess = try await source.aiAccess()
        } catch {
            // Unknown: the switch shows Core's default until Core answers.
        }
    }

    func setAIAccess(_ on: Bool) {
        let before = aiAccess
        aiAccess = on
        Task {
            do throws(CoreError) {
                aiAccess = try await source.setAIAccess(on)
            } catch {
                aiAccess = before
                showToast(ToastItem("Unable to change notes for AI Sessions. \(error.line)", kind: .error))
            }
        }
    }
}
