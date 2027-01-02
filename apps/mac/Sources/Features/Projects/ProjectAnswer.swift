import AinkradKit
import AinkradUI
import SwiftUI

/// What the project page may answer a waiting request with: Allow once and Deny, under the whole of what it would do.
/// Nil for anything else (a question with choices, a plan, a request that can't be shown whole): it is opened.
struct QuickAnswer: Equatable {
    struct Choice: Equatable {
        let name: String
        let option: String
    }

    let askID: String
    let whole: String
    let choices: [Choice]

    init?(_ session: Session) {
        guard let whole = session.askOnTheBell, let ask = session.pendingAsk,
            let allow = session.answerOption(allow: true), let deny = session.answerOption(allow: false)
        else { return nil }
        askID = ask.askId
        self.whole = whole
        choices = [Choice(name: "Allow once", option: allow), Choice(name: "Deny", option: deny)]
    }
}

/// Answer… under a waiting session's row in Now or Pulse (the mockup's `.ans`): all of what it asks, then Allow once
/// and Deny. In Now each choice wears its number, and 1, 2 pick it while the choices are open; Now also offers Open AI
/// Session.
struct AnswerChoices: View {
    let session: Session
    /// Now's choices: numbered, with the number keys, and Open AI Session.
    let numbered: Bool
    @Environment(ProjectsModel.self) private var model
    @Environment(SessionsModel.self) private var sessions
    @Environment(ShellModel.self) private var shell
    @FocusState private var focused: Bool
    /// When the choices appeared: a number key pressed for what stood there before doesn't answer.
    @State private var shownAt = Date.now

    var body: some View {
        if let quick = QuickAnswer(session) {
            VStack(alignment: .leading, spacing: Space.s2) {
                Text(quick.whole)
                    .coreFont(size: MacTextSize.detail).foregroundStyle(GlassInk.primary)
                    .fixedSize(horizontal: false, vertical: true)
                ForEach(quick.choices.indices, id: \.self) { i in
                    Button(quick.choices[i].name) { answer(quick, i) }
                        .buttonStyle(CoreButtonStyle(.secondary, size: .small))
                        .environment(\.coreKeycap, AnswerKeys.label(i, numbered: numbered))
                        .help("Answer “\(quick.choices[i].name)”")
                }
                if numbered {
                    Button("Open AI Session") { model.openSession(session.id) }
                        .buttonStyle(CoreButtonStyle(.plain, size: .small))
                        .help("Open it to see what led to this")
                }
            }
            .padding(.vertical, Space.s2)
            .focusable(numbered).focused($focused).focusEffectDisabled()
            .onKeyPress(characters: .decimalDigits) { press in
                guard numbered,
                    let i = AnswerKeys.pressed(
                        press.characters, of: quick.choices.count, takesKeys: shell.answersKeys(Route.projects),
                        shownAt: shownAt)
                else {
                    return .ignored
                }
                answer(quick, i)
                return .handled
            }
            .onAppear {
                shownAt = .now
                if numbered { focused = true }
            }
        }
    }

    private func answer(_ quick: QuickAnswer, _ i: Int) {
        let option = quick.choices[i].option
        let title = session.title
        let id = session.id
        model.page.answering = nil
        Task {
            // The result, not `sessions.problem`: a call already on its way skips this one and leaves no problem.
            if await sessions.answer(quick.askID, option: option, of: id) {
                model.showToast(ToastItem("Answered “\(title)”. It carries on."))
            } else {
                model.showToast(ToastItem(sessions.problem ?? "Unable to answer just now. Try again.", kind: .error))
            }
        }
    }
}

/// The number keys of Now's choices.
enum AnswerKeys {
    /// "1"…"9" on the first nine choices in Now; none in Pulse.
    static func label(_ index: Int, numbered: Bool) -> String? {
        numbered && index < 9 ? "\(index + 1)" : nil
    }

    /// The choice a key answers with now: none while something lies over the window, or just after they appeared.
    static func pressed(_ key: String, of count: Int, takesKeys: Bool, shownAt: Date, now: Date = .now) -> Int? {
        takesKeys && Settle.passed(since: shownAt, now: now) ? choice(key, of: count) : nil
    }

    /// The choice a typed key picks: "1" is the first; nil for other keys or past the last.
    static func choice(_ key: String, of count: Int) -> Int? {
        guard let n = Int(key), n >= 1, n <= min(count, 9) else { return nil }
        return n - 1
    }
}

/// Answer… / Hide: opens the choices under one row at a time.
struct AnswerToggle: View {
    let key: String
    @Environment(ProjectsModel.self) private var model

    init(_ session: Session, _ place: String) { key = Self.key(session, place) }

    /// Choices are opened for one request in one place: a later request of the same session finds them closed, so it
    /// never takes the number keys by itself.
    static func key(_ session: Session, _ place: String) -> String {
        "\(session.id) \(session.pendingAsk?.askId ?? "") \(place)"
    }

    var body: some View {
        let open = model.page.answering == key
        Button(open ? "Hide" : "Answer…") { model.page.answering = open ? nil : key }
            .buttonStyle(CoreButtonStyle(.secondary, size: .small))
            .help(open ? "Hide its choices" : "Allow or deny its request here")
    }
}

/// One of Pulse's done rows (the mockup's `doneRows`): a check, what happened, and Undo when it can be taken back.
struct PulseDoneRow: View {
    let done: PulseDone
    @Environment(ProjectsModel.self) private var model

    var body: some View {
        PulseCard(symbol: "checkmark", hue: .faint, fill: GlassInk.dim) {
            Text(done.text).coreFont(size: MacTextSize.detail).foregroundStyle(GlassInk.secondary)
                .fixedSize(horizontal: false, vertical: true)
            if done.undo != nil {
                Button("Undo") { model.undoDone(done.id) }
                    .buttonStyle(CoreButtonStyle(.plain, size: .small))
                    .help("Take it back")
            }
        }
    }
}
