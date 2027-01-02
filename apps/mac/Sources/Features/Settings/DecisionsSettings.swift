import AinkradKit
import AinkradUI
import SwiftUI

/// Settings → Apps → Decisions: how much decision models may be asked in a day, and what Ainkrad answers while the
/// person is away. Core holds both, so every Mac shows the same; each choice is saved as it is made.
struct DecisionsSettings: View {
    @Environment(DecisionsModel.self) private var model

    /// The choices on offer; a value Core holds that isn't among them is offered too.
    private static let questions = [0, 100, 250, 500, 1000, 2500, 5000]
    private static let dollars = [0.25, 0.5, 1, 2, 5, 10, 25]
    private static let idle = [5, 15, 30, 60, 0]
    private static let refusals = [2, 3, 5]
    private static let targets = [95, 90, 80]

    var body: some View {
        let autonomy = model.autonomy
        Group {
            GlassSection(
                "Decision models", sub: Self.used(autonomy), symbol: "sparkles", hue: .accent, index: 0
            ) {
                CoreSettingLine(
                    "Questions a day", sub: "Past this, no model is asked until tomorrow. The rules decide alone."
                ) {
                    select(
                        "Questions a day", autonomy?.daily, among: Self.questions,
                        title: { $0 == 0 ? "None" : "\($0)" }
                    ) { model.update(.init(daily: $0)) }
                }
                CoreSettingLine("Dollars a day", sub: "Counted from what each model reports as its cost.") {
                    select("Dollars a day", autonomy?.budgetUsd, among: Self.dollars, title: ModelWords.money) {
                        model.update(.init(budgetUsd: $0))
                    }
                }
            }
            .settingsCard("models")
            GlassSection(
                "Trust", sub: "What a decision type must show before it may act by itself", symbol: "checkmark.seal",
                hue: .accent, index: 1
            ) {
                CoreSettingLine(
                    "How sure Ainkrad must be",
                    sub: "From your checked decisions, counted with care: 95% takes 59 of them, 90% takes 29, 80% "
                        + "takes 14. Raising it moves a type that acts on less back to Suggest. Permission requests "
                        + "always need 95%."
                ) {
                    select(
                        "How sure Ainkrad must be", autonomy?.target, among: Self.targets,
                        title: { "At least \($0)% right" }
                    ) { model.update(.init(target: $0)) }
                }
            }
            .settingsCard("trust")
            GlassSection(
                "Away", sub: "What Ainkrad answers when you are not there", symbol: "figure.walk.departure",
                hue: .accent, index: 2
            ) {
                CoreSettingLine(
                    "Turn Away on when I’m idle",
                    sub: "No key or pointer on this Mac. You can also press \(ShellShortcut.away.keys)."
                ) {
                    select(
                        "Turn Away on when I’m idle", autonomy?.awayAfter, among: Self.idle,
                        title: { $0 == 0 ? "Never" : "After \($0) minutes" }
                    ) { model.update(.init(awayAfter: $0)) }
                }
                CoreSettingLine("Reading inside a session’s folder", sub: "Never asked, away or not.") {
                    CoreChip("Always", symbol: "checkmark", compact: true)
                }
                SwitchLine(
                    title: "Editing inside a session’s folder",
                    sub: "Answered for you while away, once Permission requests acts. Each one is in Recent with its "
                        + "reason; Rewind in the session takes it back.",
                    isOn: Binding(
                        get: { autonomy?.awayEdits ?? true }, set: { model.update(.init(awayEdits: $0)) }))
                CoreSettingLine(
                    "Commands",
                    sub: "Only shown with Ainkrad’s pick. A command that ran can’t be undone, and nothing fences it "
                        + "in yet."
                ) { CoreChip("Waits for you", symbol: "lock", compact: true) }
                CoreSettingLine(
                    "Anything outside the folder, and the network", sub: "Never answered for you."
                ) { CoreChip("Waits for you", symbol: "lock", compact: true) }
                CoreSettingLine(
                    "Stop answering a session", sub: "Refusals in a row. Its requests then all wait for you."
                ) {
                    select(
                        "Stop answering a session", autonomy?.awayStop, among: Self.refusals,
                        title: { "After \($0) refusals" }
                    ) { model.update(.init(awayStop: $0)) }
                }
            }
            .settingsCard("away")
        }
        // Until Core says how it is set.
        .disabled(autonomy == nil)
    }

    /// "37 questions today · $0.01", once Core said.
    private static func used(_ autonomy: Autonomy?) -> String {
        guard let autonomy else { return "How much they may be asked in a day" }
        let questions = autonomy.asked == 1 ? "1 question" : "\(autonomy.asked) questions"
        return "\(questions) today · \(ModelWords.money(autonomy.spentUsd))"
    }

    /// One of Core's values as a choice among `values`, saved when picked.
    private func select<Value: Hashable & Comparable>(
        _ label: String, _ current: Value?, among values: [Value], title: @escaping (Value) -> String,
        save: @escaping @MainActor (Value) -> Void
    ) -> some View {
        let offered = current.map { values.contains($0) ? values : (values + [$0]).sorted() } ?? values
        return CoreSelect(
            nil, selection: Binding(get: { current ?? values[0] }, set: { save($0) }),
            options: offered.map { CoreSelectOption($0, title($0)) }, accessibilityLabel: label
        )
        .frame(width: SettingsControl.width)
    }
}
