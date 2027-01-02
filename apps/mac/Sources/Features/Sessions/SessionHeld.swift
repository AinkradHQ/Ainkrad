import AinkradKit
import AinkradUI
import SwiftUI

/// Before it starts, while Ainkrad asks which machine, account or model it should get: the question with its options
/// as buttons, answered where the person is. The card used to say "Waiting for your decision" and send them to another
/// app to click one of two options (2027-01-01 walk). The whole why, and what was ruled out, stays in Decisions.
struct HeldCard: View {
    let decision: CoreDecision
    /// The session's title, as the question names it.
    let title: String
    @Environment(DecisionsModel.self) private var decisions
    @Environment(ShellModel.self) private var shell

    /// Options past this many go under "More…".
    private static let shown = 3

    var body: some View {
        let suggested = decision.asked == .suggest
        VStack(alignment: .leading, spacing: Space.s3) {
            HStack(alignment: .top, spacing: Space.s3) {
                IconTile(DecisionWords.symbol(of: decision.kind), hue: .accent, size: MacSize.controlMd)
                VStack(alignment: .leading, spacing: 2) {
                    Text(DecisionWords.question(decision, subject: title))
                        .coreFont(size: MacTextSize.body, weight: .semibold).foregroundStyle(GlassInk.primary)
                    Text(suggested ? DecisionWords.why(decision) : DecisionWords.unshown(decision))
                        .coreFont(size: MacTextSize.detail).foregroundStyle(GlassInk.secondary)
                }
                .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
            }
            ViewThatFits(in: .horizontal) {
                HStack(spacing: Space.s2) { options(suggested: suggested) }
                VStack(spacing: Space.s2) { options(suggested: suggested) }
            }
            HStack(spacing: Space.s2) {
                Text("It starts when you pick.").coreFont(size: MacTextSize.meta).foregroundStyle(GlassInk.tertiary)
                Spacer(minLength: Space.s2)
                Button("Open Decisions") { shell.perform(.openDecision(id: decision.id)) }
                    .buttonStyle(CoreButtonStyle(.plain, size: .small))
                    .help("See why, and every option, in Decisions")
            }
        }
        .padding(Space.s3)
        .frame(maxWidth: .infinity, alignment: .leading)
        .coreWell(active: true)
    }

    @ViewBuilder private func options(suggested: Bool) -> some View {
        let all = DecisionWords.options(of: decision)
        ForEach(all.prefix(Self.shown), id: \.id) { option in
            OptionButton(
                title: option.label, note: DecisionWords.note(option, kind: decision.kind),
                pick: suggested && option.id == decision.pick
            ) { answer(option.id) }
        }
        let rest = all.dropFirst(Self.shown)
        if !rest.isEmpty {
            CoreDropdown(
                items: rest.map { option in
                    CoreDropdownItem(option.label, id: option.id, note: DecisionWords.note(option, kind: decision.kind))
                    {
                        answer(option.id)
                    }
                }
            ) {
                CoreButtonLabel("More…", size: .large)
            }
            .help("The other \(rest.count) options")
        }
    }

    private func answer(_ option: String) { decisions.answer(decision, with: option, inPlace: true) }
}
