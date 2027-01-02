import AinkradUI

extension ShellModel {
    /// Changes the windows' arrangement and, when one had to go to another screen, says so with Undo: they went without
    /// a word (2027-01-01 walk). Further changes to the same window while the toast shows keep its first Undo, so
    /// Change Width stepped twice still puts everything back; never back past that window's opening.
    func tiles(acting app: AppWindow, stays: Bool = false, _ change: (inout Strip) -> Void) {
        let offered = tileUndo.flatMap { undo in
            undo.app == app && undo.toast == toast?.id && undo.before.column(of: app) != nil ? undo.before : nil
        }
        let before = offered ?? strip
        let columns = strip.columns
        change(&strip)
        guard strip.columns != columns else { return }
        let moved = strip.pushed(from: before, acting: app, stays: stays)
        guard let first = moved.first, let column = strip.column(of: first) else { return }
        let message =
            moved.count == 1
            ? "\(title(first)) moved to screen \(strip.places[column].page + 1)"
            : "\(moved.count) windows moved to another screen"
        let item = ToastItem(message, kind: .info, action: .undo { [weak self] in self?.strip.restore(from: before) })
        tileUndo = (item.id, app, before)
        toast = item
    }
}
