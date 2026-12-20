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
        aiAccessChange?.cancel()
        aiAccessChange = Task {
            do throws(CoreError) {
                let answer = try await source.setAIAccess(on)
                if !Task.isCancelled { aiAccess = answer }
            } catch {
                guard !Task.isCancelled else { return }
                aiAccess = before
                showToast(ToastItem("Unable to change notes for AI Sessions. \(error.line)", kind: .error))
            }
        }
    }
}
