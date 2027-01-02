import AinkradKit
import SwiftUI

/// The menu bar's Decisions menu as the App passes it in.
struct DecisionsMenuState: Equatable {
    let inFront: Bool
    /// Acting is paused everywhere; nil until Core said, or while nothing can be pressed.
    let paused: Bool?
    /// The decision in view has a suggestion to accept.
    let canAccept: Bool
    /// A decision waits after, or before, the one in view.
    let canNext: Bool
    let canPrevious: Bool
    /// Both columns show, so there is no Waiting and Recent to switch to.
    let wide: Bool

    @MainActor init(_ model: DecisionsModel, inFront: Bool, usable: Bool) {
        self.inFront = inFront
        paused = usable ? model.paused : nil
        wide = model.wide
        let shown = inFront && (model.wide || model.tab == .forYou)
        let current = shown ? model.current : nil
        canAccept =
            current?.open == true && current?.asked == .suggest && current?.pick != nil
            && current.flatMap(DecisionWords.sessionToAnswerIn) == nil
        let waiting = shown ? model.waiting : []
        let at = waiting.firstIndex { $0.id == current?.id }
        canNext = at.map { $0 < waiting.count - 1 } == true
        canPrevious = at.map { $0 > 0 } == true
    }
}

/// The Decisions menu. Pause Autonomy acts from anywhere, the others on the Decisions screen in front.
struct DecisionsCommands: Commands {
    let decisions: DecisionsModel
    let state: DecisionsMenuState

    var body: some Commands {
        CommandMenu("Decisions") {
            Button("Accept Suggestion") { decisions.acceptPick() }.disabled(!state.canAccept)
            Button("Next Decision") { decisions.move(1) }.disabled(!state.canNext)
            Button("Previous Decision") { decisions.move(-1) }.disabled(!state.canPrevious)
            Divider()
            Button("Show Waiting and Recent") { decisions.tab = .forYou }.disabled(!state.inFront || state.wide)
            Button("Show Trust") { (decisions.tab, decisions.side) = (.trust, .trust) }.disabled(!state.inFront)
            Button("Show Models") { (decisions.tab, decisions.side) = (.trust, .models) }.disabled(!state.inFront)
            Divider()
            Button(state.paused == true ? "Resume Autonomy" : "Pause Autonomy") { decisions.togglePause() }
                .keyboardShortcut(state.inFront ? DecisionKey.pause.shortcut : nil).disabled(state.paused == nil)
        }
    }
}
