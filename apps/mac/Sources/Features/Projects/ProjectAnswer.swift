import AinkradKit
import AinkradUI
import SwiftUI

/// Answer… under a waiting session's row in Now or Pulse (the mockup's `.ans`): what it asks, then one button per choice.
/// In Now each choice wears its number, and 1, 2… pick it while the choices are open; Now also offers Open AI Session.
struct AnswerChoices: View {
    let session: Session
    /// Now's choices: numbered, with the number keys, and Open AI Session.
    let numbered: Bool
    @Environment(ProjectsModel.self) private var model
    @Environment(SessionsModel.self) private var sessions
    @FocusState private var focused: Bool

    var body: some View {
        if let ask = session.pendingAsk {
            VStack(alignment: .leading, spacing: Space.s2) {
                Text(session.askSummary ?? "It asks you something.")
                    .coreFont(size: MacTextSize.detail).foregroundStyle(GlassInk.primary)
                    .fixedSize(horizontal: false, vertical: true)
                ForEach(ask.options.indices, id: \.self) { i in
                    Button(ask.options[i].name) { answer(ask, i) }
                        .buttonStyle(CoreButtonStyle(.secondary, size: .small))
                        .environment(\.coreKeycap, AnswerKeys.label(i, numbered: numbered))
                        .help("Answer “\(ask.options[i].name)”")
                }
                if numbered {
                    Button("Open AI Session") { model.openSession(session.id) }
                        .buttonStyle(CoreButtonStyle(.plain, size: .small))
                        .help("Open it to see the whole question")
                }
            }
            .padding(.vertical, Space.s2)
            .focusable(numbered).focused($focused).focusEffectDisabled()
            .onKeyPress(characters: .decimalDigits) { press in
                guard numbered, let i = AnswerKeys.choice(press.characters, of: ask.options.count) else {
                    return .ignored
                }
                answer(ask, i)
                return .handled
            }
            .onAppear { if numbered { focused = true } }
        }
    }

    private func answer(_ ask: Components.Schemas.Ask, _ i: Int) {
        let option = ask.options[i]
        let title = session.title
        let id = session.id
        model.page.answering = nil
        Task {
            await sessions.answer(ask.askId, option: option.optionId, of: id)
            if let problem = sessions.problem {
                model.showToast(ToastItem(problem, kind: .error))
            } else {
                model.showToast(ToastItem("Answered “\(title)”. It carries on."))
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

    var body: some View {
        let open = model.page.answering == key
        Button(open ? "Hide" : "Answer…") { model.page.answering = open ? nil : key }
            .buttonStyle(CoreButtonStyle(.secondary, size: .small))
            .help(open ? "Hide its choices" : "Answer its question here")
    }
}

/// One of Pulse's done rows (the mockup's `doneRows`): a check, what happened, and Undo when it can be taken back.
struct PulseDoneRow: View {
    let done: PulseDone
    @Environment(ProjectsModel.self) private var model

    var body: some View {
        HStack(alignment: .top, spacing: Space.s3) {
            IconTile("checkmark", hue: .faint, size: MacSize.controlMd)
            VStack(alignment: .leading, spacing: Space.s2) {
                Text(done.text).coreFont(size: MacTextSize.detail).foregroundStyle(GlassInk.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                if done.undo != nil {
                    Button("Undo") { model.undoDone(done.id) }
                        .buttonStyle(CoreButtonStyle(.plain, size: .small))
                        .help("Take it back")
                }
            }
            Spacer(minLength: 0)
        }
        .padding(Space.s3)
        .background(GlassInk.dim, in: coreShape(Radius.cardMac))
    }
}
