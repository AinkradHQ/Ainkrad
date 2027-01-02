import Foundation

/// The desktop's strip of screens (approved mockup `Designs/rebuild/mac-shell/desktop.html`): the desktop first, then
/// the open windows in columns. Columns fill screen-wide pages (½ + ½, ⅓ + ⅔, full) and a page change moves one whole
/// screen, like switching workspaces. New windows share the screen they open on (E2-5b); one screen can go full screen
/// and the whole strip can zoom out (E2-5c); windows move and stack by drag (E2-5d).
struct Strip: Equatable, Sendable {
    struct Column: Equatable, Identifiable, Sendable {
        let id = UUID()
        var apps: [AppWindow]
        /// The share of a screen's width: 1 is the whole screen.
        var width: Double = 1
        /// It begins a screen even when the screen before has room: set when a width change leaves a screen part empty,
        /// so no window from the next screen slides in to fill it.
        var startsScreen = false
    }

    init() {}

    /// The widths ⌘R steps through.
    static let widths: [Double] = [1 / 3, 1 / 2, 2 / 3, 1]
    /// Windows in one column, at most.
    static let stackLimit = 2

    private(set) var columns: [Column] = []

    /// The same windows in the same order, placed as if each had just been opened, focus kept (Settings → Advanced →
    /// Reset Window Layout).
    func reset() -> Strip {
        var fresh = Strip()
        for app in columns.flatMap(\.apps) { fresh.open(app) }
        fresh.focus(focused)
        return fresh
    }
    /// The focused window; nil is the desktop.
    private(set) var focused: AppWindow?
    /// Full screen (⌘F): the window filling the screen. While set, every window on that screen takes turns.
    private(set) var zoomed: AppWindow?
    /// Overview (⌘O): the whole strip zoomed out to fit.
    private(set) var overview = false

    /// A run of Change Width on one window: the columns before it began and after its latest step, so the wrap to the
    /// narrowest width can put everything back.
    private struct WidthRun: Equatable, Sendable {
        let app: AppWindow
        let start: [Column]
        let last: [Column]
    }
    private var widthRun: WidthRun?

    // MARK: Pages

    /// Where each column sits: its page (the desktop is page 0) and where it starts on that page, as a share of the
    /// screen's width.
    var places: [(page: Int, start: Double)] {
        var page = 0
        var used = 1.0  // the desktop fills page 0
        return columns.map { column in
            if column.startsScreen || used + column.width > 1.0001 {
                page += 1
                used = 0
            }
            defer { used += column.width }
            return (page, used)
        }
    }

    var pageCount: Int { (places.last?.page ?? 0) + 1 }

    /// The page on screen: the focused window's, or the desktop's.
    var page: Int {
        guard let focused, let i = column(of: focused) else { return 0 }
        return places[i].page
    }

    /// The windows on the page on screen, in order: the top bar's tabs. The desktop has none.
    var tabs: [AppWindow] { columns(on: page).flatMap { columns[$0].apps } }

    var openApps: Set<AppWindow> { Set(columns.flatMap(\.apps)) }

    /// The window New Window opens for `app`: its first number not open now.
    func newWindow(of app: Route) -> AppWindow {
        let open = openApps
        return (1...).lazy.map { AppWindow(app, copy: $0) }.first { !open.contains($0) }!
    }

    func column(of app: AppWindow) -> Int? { columns.firstIndex { $0.apps.contains(app) } }

    private func columns(on page: Int) -> [Int] {
        guard page > 0 else { return [] }
        let places = places
        return columns.indices.filter { places[$0].page == page }
    }

    /// Whether `app`'s window has its screen to itself once it shows (opened if it isn't yet). Focus starts by itself
    /// only then: beside other windows it would hide the header and the way back (2027-01-01 walk).
    func isAlone(_ app: AppWindow) -> Bool {
        if zoomed == app { return true }
        var shown = self
        shown.open(app)
        return shown.tabs == [app]
    }

    // MARK: Opening and closing

    /// Shows `app`: the desktop for `.home`; an open window gets the focus; anything else opens on the screen in view
    /// (see `place`).
    mutating func open(_ app: AppWindow) {
        zoomed = nil
        overview = false
        guard app.app != .home else {
            focused = nil
            return
        }
        if column(of: app) == nil { place(app) }
        focused = app
    }

    /// Opens `app` from the window `source`: on a screen that has two windows side by side, under `source` in its
    /// column rather than as a third one beside it (Open AI Session from a project, 2026-12-26 his pick). Where
    /// `source`'s column is already full, `app` takes the other window's place there and that one moves to the next
    /// screen. Else as `open`.
    mutating func open(_ app: AppWindow, from source: AppWindow) {
        if column(of: app) == nil, let i = column(of: source), columns(on: page).count == 2, tabs.count == 2,
            canStack(app, onto: i)
        {
            zoomed = nil
            overview = false
            columns[i].apps.append(app)
            focused = app
            return
        }
        // Its column is already full: `app` swaps in under `source`, and the window it replaces moves to the next screen
        // (it opened under Machines instead, 2026-12-26 live pass).
        if column(of: app) == nil, let i = column(of: source), columns(on: page).count >= 2,
            columns[i].apps.count >= Self.stackLimit, (columns[i].apps + [app]).allSatisfy(\.stacks),
            let moved = columns[i].apps.last(where: { $0 != source })
        {
            zoomed = nil
            overview = false
            columns[i].apps = columns[i].apps.filter { $0 != moved } + [app]
            let after = (columns(on: page).last ?? i) + 1
            columns.insert(Column(apps: [moved], startsScreen: true), at: after)
            focused = app
            return
        }
        open(app)
    }

    /// Where a new window goes: split the screen evenly (2, then 3 side by side) while every window there can be that
    /// narrow; past that, a new screen at 100%, right after the one in view. Stacking is only by hand: on its own it
    /// left tiles too short to work in.
    private mutating func place(_ app: AppWindow) {
        let here = columns(on: page)
        let at = here.last.map { $0 + 1 } ?? 0
        let share = 1 / Double(here.count + 1)
        if !here.isEmpty, here.count < 3, fits([app], share), here.allSatisfy({ fits(columns[$0].apps, share) }) {
            for i in here { columns[i].width = share }
            columns.insert(Column(apps: [app], width: share), at: at)
            return
        }
        columns.insert(Column(apps: [app]), at: at)
    }

    /// Closes `app`'s window. Its room goes back to the windows on its screen; when it had the focus, a neighbour on
    /// the same screen takes it (else the window before, else the desktop). In full screen the next window on the
    /// screen fills it instead.
    mutating func close(_ app: AppWindow) {
        guard let i = column(of: app) else { return }
        if zoomed == app {
            let tabs = tabs
            let at = tabs.firstIndex(of: app) ?? 0
            zoomed = tabs.indices.contains(at + 1) ? tabs[at + 1] : at > 0 ? tabs[at - 1] : nil
        }
        let wasFocused = focused == app
        columns[i].apps.removeAll { $0 == app }
        if !columns[i].apps.isEmpty {
            if wasFocused { focused = zoomed ?? columns[i].apps.first }
            return
        }
        let rest = removeColumn(i)
        guard wasFocused else { return }
        if let zoomed {
            focused = zoomed
        } else if let j = rest.last(where: { $0 < i }) ?? rest.first {
            focused = columns[j].apps.first
        } else {
            focused = i > 0 ? columns[i - 1].apps.first : nil
        }
    }

    // MARK: Focus

    /// Focuses `app`'s window, or the desktop for nil: a tab, a click on a window, a pick in the overview (which closes
    /// it). A window that is not open is ignored. In full screen a window on the same screen takes the screen, as the
    /// mockup's tabs do; one on another screen leaves full screen.
    mutating func focus(_ app: AppWindow?) {
        overview = false
        guard let app else {
            focused = nil
            zoomed = nil
            return
        }
        guard column(of: app) != nil else { return }
        if zoomed != nil { zoomed = tabs.contains(app) ? app : nil }
        focused = app
    }

    /// ⌘← ⌘→: the window before or after, top to bottom through a stack (the desktop is before the first); in full
    /// screen, the window before or after on the screen.
    mutating func focusNext(_ delta: Int) {
        if let zoomed {
            let tabs = tabs
            guard let at = tabs.firstIndex(of: zoomed), tabs.indices.contains(at + delta) else { return }
            focus(tabs[at + delta])
            return
        }
        let order: [AppWindow?] = [nil] + columns.flatMap(\.apps)
        let at = order.firstIndex(of: focused) ?? 0
        let target = min(max(at + delta, 0), order.count - 1)
        guard target != at else { return }
        focused = order[target]
    }

    /// Moves a whole screen to the right (+1) or left (-1); the new page's first window takes the focus.
    mutating func step(_ delta: Int) {
        let target = min(max(page + delta, 0), pageCount - 1)
        guard target != page else { return }
        zoomed = nil
        overview = false
        focused = columns(on: target).first.flatMap { columns[$0].apps.first }
    }

    // MARK: Width, full screen, overview

    /// ⌘R: the focused column's next width, ⅓ → ½ → ⅔ → full → ⅓. Every other screen stays as it is. On its own
    /// screen the other windows share what is left, as many of them as still fit, in their order; the ones that no
    /// longer fit move to a screen of their own beside it, sharing it evenly. Wrapping back to the narrowest width puts
    /// back the arrangement the run of steps began with, while nothing else was arranged in between.
    // ponytail: any other arranging forgets the run, even one that leaves room on the screen left; remember the
    // screen's windows instead if that comes up.
    mutating func cycleWidth() {
        guard let app = focused, var i = column(of: app) else { return }
        zoomed = nil
        let run = widthRun.flatMap { $0.app == app && $0.last == columns ? $0 : nil }
        let start = run?.start ?? columns
        defer { widthRun = WidthRun(app: app, start: start, last: columns) }
        let now = Self.widths.firstIndex { abs($0 - columns[i].width) < 0.01 } ?? Self.widths.count - 1
        let width = Self.widths[(now + 1) % Self.widths.count]
        if run != nil, width == Self.widths[0] {
            columns = start
            i = column(of: app) ?? i
            if abs(columns[i].width - width) < 0.01 { return }
        }
        let places = places
        for j in columns.indices where places[j].start == 0 { columns[j].startsScreen = true }
        columns[i].width = width
        // The screen's windows as they were before the change: a window the change pushed over the edge is still a mate.
        let mates = columns.indices.filter { $0 != i && places[$0].page == places[i].page }
        let before = mates.filter { $0 < i }
        let after = mates.filter { $0 > i }
        let nearest = before.reversed() + after
        let room =
            (0...nearest.count).reversed().first { count in
                nearest.prefix(count).allSatisfy { fits(columns[$0].apps, (1 - width) / Double(count)) }
            } ?? 0
        let stay = nearest.prefix(room)
        for j in stay { columns[j].width = (1 - width) / Double(stay.count) }
        let leftBehind = before.filter { !stay.contains($0) }
        let movedOn = after.filter { !stay.contains($0) }
        for j in leftBehind { columns[j].width = 1 / Double(leftBehind.count) }
        for j in movedOn { columns[j].width = 1 / Double(movedOn.count) }
        if !leftBehind.isEmpty { columns[min(stay.min() ?? i, i)].startsScreen = true }
        if let first = movedOn.first { columns[first].startsScreen = true }
    }

    /// ⌘F: the focused window fills the screen, or comes back.
    mutating func toggleZoom() {
        if zoomed != nil {
            zoomed = nil
        } else if let focused {
            zoomed = focused
            overview = false
        }
    }

    /// ⌘O: zoom out to the whole strip, or back.
    mutating func toggleOverview() {
        overview.toggle()
        if overview { zoomed = nil }
    }

    /// Esc: leaves full screen, else the overview. False when neither was on.
    mutating func back() -> Bool {
        if zoomed != nil {
            zoomed = nil
        } else if overview {
            overview = false
        } else {
            return false
        }
        return true
    }

    // MARK: Moving

    /// The windows a change from `before` sent to another screen, so the shell can say so. `stays`: a width change or a
    /// window opened, else a move of `app`.
    func pushed(from before: Strip, acting app: AppWindow, stays: Bool) -> [AppWindow] {
        let was = before.columns.flatMap(\.apps)
        guard stays else {
            // A move: the windows that shared a screen, the moved one aside, still should.
            let rest = was.filter { $0 != app }
            return rest.filter { window in
                let first = rest.first { before.screen(of: $0) == before.screen(of: window) } ?? window
                return screen(of: window) != screen(of: first)
            }
        }
        // Already open: every window whose screen number changed, `app` included.
        guard before.column(of: app) == nil else { return was.filter { screen(of: $0) != before.screen(of: $0) } }
        let mates = before.tabs
        let gone = mates.filter { screen(of: $0) != screen(of: app) }
        // A new window that none of them share a screen with is the one that went elsewhere.
        return !mates.isEmpty && gone == mates ? [app] : gone
    }

    private func screen(of app: AppWindow) -> Int? { column(of: app).map { places[$0].page } }

    /// Undo of a moved window: the windows and the focus go back. The overview stays as it is now, and full screen ends
    /// only when its window changes screen.
    mutating func restore(from before: Strip) {
        let shown = zoomed.flatMap(screen(of:))
        columns = before.columns
        focused = before.focused
        guard let zoomed else { return }
        if screen(of: zoomed) == shown {
            focused = zoomed
        } else {
            self.zoomed = nil
        }
    }

    /// Moves `app` into a column of its own at `index` (an index among the columns before the move), on the screen it
    /// is dropped on: the one of the column it lands after, else before.
    mutating func move(_ app: AppWindow, to index: Int) {
        let at = min(max(index, 0), columns.count)
        let neighbour = at > 0 ? at - 1 : at
        move(app, to: at, joining: columns.indices.contains(neighbour) ? places[neighbour].page : nil)
    }

    /// Moves `app` to the screen `delta` screens away (⌃⌘← ⌃⌘→): after its windows going right, before them going left.
    /// Past the last screen, or before the first, it gets a new one.
    mutating func moveToScreen(_ app: AppWindow, by delta: Int) {
        guard let from = column(of: app), delta != 0 else { return }
        let target = places[from].page + delta
        let there = columns(on: target)
        if there.isEmpty {
            moveToNewScreen(app, at: target < 1 ? 0 : columns.count)
        } else {
            move(app, to: delta > 0 ? there.last! + 1 : there.first!, joining: target)
        }
    }

    /// One place left (-1) or right (+1). A window alone in its column swaps sides with the column beside it, on to the
    /// next screen past the edge of its own; a stacked one steps out of its stack into a column of its own on that side.
    mutating func shift(_ app: AppWindow, by delta: Int) {
        guard let c = column(of: app), delta != 0 else { return }
        guard columns[c].apps.count == 1 else { return move(app, to: delta > 0 ? c + 1 : c, joining: places[c].page) }
        let to = delta > 0 ? c + 2 : c - 1
        guard to >= 0, to <= columns.count else { return }
        move(app, to: to)
    }

    /// Stacks `app` under the windows of the column on its left, or on its right when it is the first.
    mutating func stackBeside(_ app: AppWindow) {
        guard let c = column(of: app) else { return }
        stack(app, onto: c > 0 ? c - 1 : c + 1)
    }

    /// Takes `app` out of its stack into a column of its own, just right of it. Alone in its column, nothing changes.
    mutating func unstack(_ app: AppWindow) {
        guard let c = column(of: app), columns[c].apps.count > 1 else { return }
        move(app, to: c + 1, joining: places[c].page)
    }

    /// Moves `app` onto a screen of its own, at full width: at the end of the strip, or at column `index`.
    mutating func moveToNewScreen(_ app: AppWindow, at index: Int? = nil) {
        guard let from = column(of: app) else { return }
        let source = columns[from].id
        columns.insert(Column(apps: [app]), at: index ?? columns.count)
        leave(source, app)
        settle(on: app)
    }

    /// Whether `app` can stack onto the column at `index`: another column, with room, and every window there stacks.
    func canStack(_ app: AppWindow, onto index: Int) -> Bool {
        guard columns.indices.contains(index), !columns[index].apps.contains(app) else { return false }
        return columns[index].apps.count < Self.stackLimit && (columns[index].apps + [app]).allSatisfy(\.stacks)
    }

    /// Stacks `app` under the windows of the column at `index`, when it can (`canStack`). A column it leaves empty gives
    /// its room back.
    mutating func stack(_ app: AppWindow, onto index: Int) {
        guard let from = column(of: app), canStack(app, onto: index) else { return }
        columns[index].apps.append(app)
        leave(columns[from].id, app)
        settle(on: app)
    }

    /// Puts `app` in a new column at `at`. It joins `page`, which its columns then share evenly as they do for a new
    /// window; when they would be too narrow it keeps its column's width.
    private mutating func move(_ app: AppWindow, to at: Int, joining page: Int?) {
        guard let from = column(of: app) else { return }
        let source = columns[from].id
        let leavesEmpty = columns[from].apps == [app]
        let mates = page.map { columns(on: $0).filter { !(leavesEmpty && $0 == from) }.map { columns[$0].id } } ?? []
        let share = 1 / Double(mates.count + 1)
        let joins =
            page != nil && mates.count < 3 && fits([app], share)
            && mates.allSatisfy { id in fits(columns.first { $0.id == id }!.apps, share) }
        var column = Column(apps: [app], width: joins ? share : columns[from].width)
        // Joining a screen at its front, the new column begins it instead of the one that did.
        if let page, let first = columns(on: page).first, first == at {
            column.startsScreen = columns[first].startsScreen
            columns[first].startsScreen = false
        }
        columns.insert(column, at: at)
        leave(source, app)
        if joins {
            for i in columns.indices where mates.contains(columns[i].id) || columns[i].id == column.id {
                columns[i].width = share
            }
        }
        settle(on: app)
    }

    /// Whether every one of `apps` still works at `share` of a screen.
    private func fits(_ apps: [AppWindow], _ share: Double) -> Bool { apps.allSatisfy { $0.minWidth <= share + 0.001 } }

    /// Takes `app` out of the column `source`; a column left empty gives its room back.
    private mutating func leave(_ source: Column.ID, _ app: AppWindow) {
        guard let i = columns.firstIndex(where: { $0.id == source }) else { return }
        columns[i].apps.removeAll { $0 == app }
        if columns[i].apps.isEmpty { removeColumn(i) }
    }

    /// Removes the column at `i`; the others on its screen share the room evenly. Returns their new indexes.
    @discardableResult private mutating func removeColumn(_ i: Int) -> [Int] {
        let mates = columns(on: places[i].page).filter { $0 != i }
        // The column after it on its screen begins the screen in its place.
        if columns[i].startsScreen, let next = mates.first(where: { $0 > i }) { columns[next].startsScreen = true }
        columns.remove(at: i)
        let rest = mates.map { $0 > i ? $0 - 1 : $0 }
        for j in rest { columns[j].width = 1 / Double(rest.count) }
        return rest
    }

    /// After a move the window has the focus. The overview stays open, so more windows can be sorted there.
    private mutating func settle(on app: AppWindow) {
        zoomed = nil
        focused = app
    }
}

extension AppWindow {
    /// The narrowest share of a screen the app still works in. A live AI Session (E3) will need the whole width.
    var minWidth: Double { 1 / 3 }
    /// Whether the app can share a column with another window, one above the other.
    var stacks: Bool { true }
}
