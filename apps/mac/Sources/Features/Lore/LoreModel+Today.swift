import AinkradKit
import AinkradUI
import Foundation

/// Opening today's note, and getting back to it: the first show, a Core without Lore, a Core that can't be reached.
extension LoreModel {
    /// The first show: today's note, or the last one open when Settings says so. A Core found without Lore is asked
    /// again (the card says "Update Core, then reopen Lore"). Asked for All Notes or Trash first (the Note menu), the
    /// note loads behind it; a note asked for first (the launcher) is the one that opens.
    func start() {
        if coreLacksLore { return retryLore(quiet: true) }
        guard currentID == nil else { return }
        scopePending()
        guard requested == nil else { return }
        let last = Prefs.loreLastNote.read(defaults)
        if !Prefs.loreOpenOnToday.read(defaults), !last.isEmpty {
            open(last, remember: false, stays: place != .page)
        } else {
            openToday(stays: place != .page)
        }
    }

    /// Core is reachable again (or Lore came to the front): whatever couldn't open before opens now.
    func recover() {
        if coreLacksLore {
            retryLore(quiet: true)
        } else if currentID == nil {
            start()
        }
    }

    func openToday(stays: Bool = false) {
        if coreLacksLore { return retryLore() }
        scopePending()
        let template = todayTemplate?.id
        Task {
            do throws(CoreError) {
                let today = try await source.today(template: template)
                let fresh = todayID == nil && today.version == 1 && !Prefs.loreHintShown.read(defaults)
                todayID = today.id
                todayFailure = nil
                show(today, remember: currentID != nil, stays: stays)
                // Core has Lore: what a crash or a quit left unsaved goes to it now.
                saver.flushAll()
                firstRun = fresh
                // The hint is for the first run only, never again on a later launch or day.
                if fresh { defaults.set(true, forKey: Prefs.loreHintShown.key) }
            } catch {
                if Self.meansNoLore(error) {
                    coreLacksLore = true
                } else if currentID == nil {
                    // Nothing on the page: its state says it (offline, or Core's words), no toast on top.
                    todayFailure = error
                } else {
                    showToast(ToastItem("Unable to open today’s note. \(error.line)", kind: .error))
                }
            }
        }
    }

    /// Unsaved text goes to the folder of the Core paired now.
    func scopePending() {
        if let store = currentPending() { saver.use(store) }
    }

    /// A 404 from a Lore route that always exists (today, folders): the Core predates Lore.
    static func meansNoLore(_ error: CoreError) -> Bool {
        switch error {
        case .notFound, .unexpected(status: 404): true
        default: false
        }
    }

    /// Retry on the "doesn't have Lore yet" state (and on reopening Lore, or Core coming back, `quiet`): today's note
    /// again; the state stays until it answers.
    func retryLore(quiet: Bool = false) {
        guard coreLacksLore else { return }
        scopePending()
        let template = todayTemplate?.id
        Task {
            do throws(CoreError) {
                let today = try await source.today(template: template)
                coreLacksLore = false
                todayFailure = nil
                todayID = today.id
                show(today, remember: false)
                saver.flushAll()
            } catch {
                if !Self.meansNoLore(error), !quiet {
                    showToast(ToastItem("Still unable to reach Lore. \(error.line)", kind: .error))
                }
            }
        }
    }
}
