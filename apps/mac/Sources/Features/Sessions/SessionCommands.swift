import AinkradKit
import AinkradUI
import SwiftUI

/// The menu bar's AI Session menu as the App passes it in: SwiftUI menus update only from what the App gives them.
/// This part follows at once and never reads a conversation.
struct SessionMenuState: Equatable {
    /// AI Sessions is in front: its items act and its keys show.
    let inFront: Bool
    /// The open session, when there is one to act on.
    let session: String?
    let over: Bool
    let working: Bool
    let canRetry: Bool
    let listShown: Bool
    let panelShown: Bool

    @MainActor init(_ sessions: SessionsModel, inFront: Bool) {
        self.inFront = inFront
        let open = inFront ? sessions.selected : nil
        session = open?.id
        over = open?.state.isOver == true
        working = open?.state == .working
        canRetry = open.map { $0.pendingAsk == nil && [.failed, .blocked].contains($0.phase) } == true
        listShown = sessions.narrow ? sessions.listOver : !sessions.sidebarHidden
        panelShown = sessions.panel != nil
    }
}

/// What the menu reads from the conversation and the list. A streaming conversation changes many times a second, so
/// `MenuMirror` reads this at most twice a second.
struct SessionMenuDetail: Equatable {
    struct Action: Equatable {
        let id: AnyHashable
        let title: String
        let enabled: Bool
    }

    /// What the open session's ••• menu offers now (`SessionActions`): the menu bar enables the same and nothing else.
    let actions: [Action]
    let modes: [MenuRow]
    let mode: String?
    let models: [MenuRow]
    let model: String?
    let modelSetting: String?
    /// The list has a session after, or before, the open one.
    let canNext: Bool
    let canPrevious: Bool

    /// The Auto row's id, as on the screen's model menu: it is ticked and picking it changes nothing.
    static let auto = "auto"

    @MainActor init(_ sessions: SessionsModel, inFront: Bool) {
        let open = inFront ? sessions.selected : nil
        let timeline = open.flatMap { sessions.stores.histories[$0.id] }
        let setting = timeline?.setting("model")
        let choices = open.map { sessions.stores.modes(of: $0, timeline) } ?? []
        actions =
            open.map {
                SessionActions.items($0, sessions).map { Action(id: $0.id, title: $0.title, enabled: $0.enabled) }
            } ?? []
        modes = ModeMenu.rows(choices)
        mode = timeline?.setting("mode")?.currentValue ?? open?.mode ?? choices.first?.id
        var rows = ModelMenu.rows(setting?.options.map(MenuChoice.init) ?? [], auto: false)
        let onAuto = open?.modelAuto == true
        if onAuto && !rows.isEmpty {
            rows.insert(
                MenuRow(id: Self.auto, title: ModelChoice.standard.title, note: ModelChoice.autoNote), at: 0)
        }
        models = rows
        model = onAuto ? Self.auto : setting?.currentValue
        modelSetting = setting?.id
        let order = inFront ? sessions.list().order.map(\.id) : []
        // Nothing open: both pick the first, as the keys do.
        let at = sessions.selection.flatMap(order.firstIndex(of:))
        canNext = !order.isEmpty && at.map { $0 < order.count - 1 } != false
        canPrevious = !order.isEmpty && at.map { $0 > 0 } != false
    }
}

/// The AI Session menu, and View's list and side panel. Every item calls what its button or key on the screen calls.
struct SessionCommands: Commands {
    let windows: AppWindows
    let state: SessionMenuState
    let detail: SessionMenuDetail

    /// The menu's fixed places, each with the titles its ••• item goes by.
    private static let work = [["Stop"], ["Rename…"], ["Review Changes"]]
    private static let pullRequest = [
        ["Open Pull Request…", "View Pull Request"], ["Edit Pull Request…"], ["Push New Changes"],
        ["Rename Branch…"], ["Copy Branch Name"],
    ]
    private static let keeping = [["Archive", "Unarchive"], ["End AI Session", "Delete"]]

    /// AI Sessions' keys show only while it is in front: the same keys do other things elsewhere.
    private func key(_ key: KeyEquivalent, _ modifiers: EventModifiers = .command) -> KeyboardShortcut? {
        state.inFront ? KeyboardShortcut(key, modifiers: modifiers) : nil
    }

    var body: some Commands {
        CommandGroup(before: .sidebar) {
            Button(state.listShown ? "Hide AI Session List" : "Show AI Session List") {
                windows.frontSessions.toggleSidebar()
            }
            .keyboardShortcut(key("s", [.command, .control])).disabled(!state.inFront)
            Button(state.panelShown ? "Hide Side Panel" : "Show Side Panel") { windows.frontSessions.togglePanel() }
                .keyboardShortcut(key("p", [.command, .option])).disabled(state.session == nil)
        }
        CommandMenu("AI Session") {
            Button("Next AI Session") { windows.frontSessions.move(1) }.disabled(!detail.canNext)
            Button("Previous AI Session") { windows.frontSessions.move(-1) }.disabled(!detail.canPrevious)
            Button("Write a Message") { windows.frontSessions.focusBox() }
                .keyboardShortcut(key("l")).disabled(!state.inFront)
            Divider()
            slots(Self.work)
            Button("Try Again") { Task { await windows.frontSessions.retry() } }.disabled(!state.canRetry)
            choice("Change Mode", detail.modes, current: detail.mode) { mode in
                Task { await windows.frontSessions.setMode(mode) }
            }
            choice("Change Model", detail.models, current: detail.model, pick: setModel)
            Divider()
            slots(Self.pullRequest)
            Divider()
            // What only some sessions offer: another branch's or repo's pull request, running it somewhere else.
            ForEach(others, id: \.id) { action in
                Button(action.title) { perform(action.id) }.disabled(!action.enabled)
            }
            if !others.isEmpty { Divider() }
            slots(Self.keeping)
        }
    }

    private var others: [SessionMenuDetail.Action] {
        let placed = Set((Self.work + Self.pullRequest + Self.keeping).flatMap { $0 })
        return detail.actions.filter { !placed.contains($0.title) }
    }

    @ViewBuilder private func slots(_ slots: [[String]]) -> some View {
        ForEach(slots, id: \.self) { titles in
            let found = detail.actions.first { titles.contains($0.title) }
            Button(found?.title ?? titles[0]) { if let found { perform(found.id) } }
                .disabled(found?.enabled != true)
        }
    }

    private func choice(
        _ title: String, _ rows: [MenuRow], current: String?, pick: @escaping @MainActor (String) -> Void
    ) -> some View {
        Menu(title) {
            ForEach(rows, id: \.id) { row in
                Toggle(row.title, isOn: Binding(get: { row.id == current }, set: { _ in pick(row.id) }))
            }
        }
        .disabled(rows.isEmpty || state.over)
    }

    private func setModel(_ id: String) {
        guard let setting = detail.modelSetting, id != SessionMenuDetail.auto else { return }
        // The agent takes a setting between steps: say so while it works, as the model menu does.
        let title = detail.models.first { $0.id == id }?.title ?? id
        let next = state.working ? "Model: \(title) from the next step" : nil
        Task { await windows.frontSessions.setConfig(setting, to: id, saying: next) }
    }

    /// The ••• menu's own item, made again now, so it acts on the session as it stands.
    private func perform(_ id: AnyHashable) {
        let sessions = windows.frontSessions
        guard let session = sessions.selected else { return }
        SessionActions.items(session, sessions).first { $0.id == id }?.run()
    }
}
