import AinkradKit
import AinkradUI
import SwiftUI

/// "Models": the person's catalog of decision models, and how much they were asked today.
struct ModelCatalog: View {
    @Environment(DecisionsModel.self) private var model
    @Environment(ShellModel.self) private var shell

    var body: some View {
        if !model.stores.decisionModels.loaded {
            CoreIslandNote("Loading…")
        } else if model.models.isEmpty {
            CoreStateCard(
                symbol: "sparkles", title: "No models yet",
                line: "Ainkrad’s rules decide alone. A decision model can take the calls that rules are bad at, like "
                    + "what is worth keeping. It is only recorded until you let it decide.",
                primary: CoreAction("Add Model…") { model.editing = ModelDraft() }, framed: false
            )
            .environment(\.coreKeycap, ShellShortcut.newSession.keys)
        } else {
            VStack(alignment: .leading, spacing: Space.s3) {
                VStack(spacing: Space.half) { ForEach(model.models) { ModelRow(decider: $0) } }
                HStack {
                    Spacer(minLength: Space.s2)
                    Button {
                        model.editing = ModelDraft()
                    } label: {
                        Label("Add Model…", systemImage: "plus")
                    }
                    .buttonStyle(CoreButtonStyle(.secondary, size: .small))
                    .environment(\.coreKeycap, ShellShortcut.newSession.keys)
                }
                if let autonomy = model.autonomy { use(autonomy) }
            }
        }
    }

    /// How much of the day's limits is used: the fuller of questions and dollars.
    private func use(_ autonomy: Autonomy) -> some View {
        let full = max(
            Double(autonomy.asked) / Double(max(autonomy.daily, 1)), autonomy.spentUsd / max(autonomy.budgetUsd, 0.01))
        return VStack(alignment: .leading, spacing: Space.s1h) {
            HStack {
                Text("\(autonomy.asked) of \(autonomy.daily) questions today")
                    .coreFont(size: MacTextSize.body, weight: .semibold).foregroundStyle(GlassInk.primary)
                Spacer(minLength: Space.s2)
                Text("\(ModelWords.money(autonomy.spentUsd)) of \(ModelWords.money(autonomy.budgetUsd))")
                    .coreFont(size: MacTextSize.detail).foregroundStyle(GlassInk.tertiary).monospacedDigit()
            }
            CoreMeter(full, low: model.atLimit, label: "The day’s limit for models used")
            HStack(alignment: .firstTextBaseline) {
                Text(
                    model.atLimit
                        ? "No model is asked until tomorrow. The rules decide alone."
                        : "Past the day’s limit no model is asked: the rules decide alone."
                )
                .coreFont(size: MacTextSize.detail).foregroundStyle(GlassInk.secondary)
                .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: Space.s2)
                Button("Limits…") { shell.settings.open(.decisions) }
                    .buttonStyle(CoreButtonStyle(.plain, size: .small))
                    .help("Set the day’s limits in Settings")
            }
        }
        .padding(Space.s3)
        .frame(maxWidth: .infinity, alignment: .leading)
        .coreWell()
    }
}

/// One model of the catalog: its name, where it is asked, and the types it is given. Opens it to change.
private struct ModelRow: View {
    let decider: DecisionModel
    @Environment(DecisionsModel.self) private var model

    var body: some View {
        Button {
            model.editing = ModelDraft(decider)
        } label: {
            HStack(alignment: .top, spacing: Space.s3) {
                IconTile("sparkles", hue: decider.failed == nil ? .accent : .amber)
                // The types it has go under its name: beside it they cut the name short in the Trust column.
                VStack(alignment: .leading, spacing: Space.half) {
                    Text(decider.name).coreFont(size: MacTextSize.body, weight: .semibold)
                        .foregroundStyle(GlassInk.primary)
                    Text(decider.failed ?? "\(decider.model) · \(ModelWords.host(decider.address))")
                        .coreFont(size: MacTextSize.detail).foregroundStyle(GlassInk.tertiary)
                    ForEach(model.kinds.filter { $0.model?.decider == decider.id }) { kind in
                        CoreChip(
                            "\(kind.model?.live == true ? "Decides" : "Beside") "
                                + DecisionWords.name(of: kind.id, in: model.kinds), compact: true
                        )
                        .padding(.top, Space.half)
                    }
                }
                .lineLimit(1)
                Spacer(minLength: 0)
            }
            .padding(Space.s2)
            .contentShape(coreShape(Radius.row))
        }
        .buttonStyle(CoreQuietPressStyle(hoverFill: true))
        .accessibilityHint("Changes the model")
    }
}

/// A type's model, on its Trust card: which one its question is put to, what it does there, and the step that lets
/// it decide. Only types whose question can be put to a model have one.
struct KindModelBox: View {
    let kind: DecisionKind
    let state: DecisionKind.ModelPayload
    @Environment(DecisionsModel.self) private var model

    var body: some View {
        let decider = model.model(of: kind)
        let trouble = decider != nil && (decider?.failed != nil || model.atLimit)
        VStack(alignment: .leading, spacing: Space.s2) {
            HStack(spacing: Space.s2) {
                Text("Model").coreFont(size: MacTextSize.body, weight: .semibold).foregroundStyle(GlassInk.primary)
                if state.live { CoreChip("Decides", compact: true) }
                Spacer(minLength: Space.s2)
                if model.models.isEmpty {
                    Button("Add Model…") {
                        model.side = .models
                        model.editing = ModelDraft()
                    }
                    .buttonStyle(CoreButtonStyle(.plain, size: .small))
                } else {
                    CoreSelect(
                        nil,
                        selection: Binding(
                            get: { decider?.id ?? "" },
                            set: { id in model.give(model.models.first { $0.id == id }, to: kind) }),
                        options: model.models.map { CoreSelectOption($0.id, $0.name, note: $0.model) } + [
                            CoreSelectOption("", "No Model", note: "The rules decide alone")
                        ],
                        accessibilityLabel: "Model for \(DecisionWords.name(of: kind.id, in: model.kinds))"
                    )
                    .frame(width: DecisionsLayout.modelSelect)
                }
            }
            TrustNote(
                symbol: trouble ? "exclamationmark.triangle" : "sparkles",
                text: ModelWords.line(state, decider: decider, atLimit: model.atLimit), caution: trouble)
            if let decider {
                HStack {
                    Spacer(minLength: Space.s2)
                    if state.live {
                        Button("Only Record") { model.onlyRecord(kind) }
                            .buttonStyle(CoreButtonStyle(.secondary, size: .small))
                            .help("Its answers are recorded again, and the rules decide")
                    } else {
                        Button("Let It Decide…") {
                            model.decideFailed = nil
                            model.deciding = kind
                        }
                        .buttonStyle(CoreButtonStyle(.secondary, size: .small))
                        .disabled(decider.failed != nil || model.atLimit)
                        .help("Ainkrad tries it on this type’s test cases first")
                    }
                }
            }
        }
        .padding(Space.s3)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(GlassInk.well, in: coreShape(Radius.control))
    }
}

/// Add or change a decision model. Test saves it first (Core asks a model as it holds it), and the sheet still adds
/// it: Cancel takes a model that was only tried away again.
struct ModelSheet: View {
    @Binding var draft: ModelDraft
    @Environment(DecisionsModel.self) private var model
    @State private var deleting = false

    var body: some View {
        CoreSheet(
            draft.adds ? "Add a Model" : "Change the Model", symbol: "sparkles",
            subtitle: "A decision model answers a yes-or-no question with how sure it is. Any model that can be "
                + "asked one of these ways works."
        ) {
            VStack(alignment: .leading, spacing: Space.s3) {
                CoreTextField("Name", placeholder: "What you call it", text: $draft.name)
                CoreSelect(
                    "How it’s asked", selection: $draft.shape,
                    options: Components.Schemas.DeciderShape.allCases.map {
                        CoreSelectOption($0, ModelWords.title($0), note: ModelWords.note($0))
                    })
                CoreTextField("Address", placeholder: "https://…", text: $draft.address)
                field(
                    CoreTextField("Model", placeholder: "One version, like liquid/d1.3", text: $draft.version),
                    hint: "Name one version. A name that ends in “latest” is refused: a model that changes under "
                        + "you would be trusted for answers it never gave.")
                field(
                    CoreSecureField(
                        "Key",
                        placeholder: draft.keyKept
                            ? "Saved. Type a new one to replace it" : "Leave empty if it needs none", text: $draft.key),
                    hint: "Kept encrypted on your Core and never shown again. A key is saved for one address: "
                        + "change the address and it is asked for again.")
                if let problem = draft.problem {
                    CoreFieldError(problem)
                } else if let test = draft.test {
                    CoreNotice(
                        symbol: test.ok ? "checkmark" : "exclamationmark.triangle",
                        title: test.ok
                            ? "It answered a test question right, in \(test.ms) ms."
                            : test.failed ?? "It didn’t answer the test question right.",
                        tone: test.ok ? .positive : .caution)
                }
            }
            // Not while it is saved or tested: the answer would be about a model the fields no longer show.
            .disabled(model.asking)
        } footer: {
            if !draft.adds {
                // Short: four buttons share the row, and the confirmation names the model.
                Button("Delete…") { deleting = true }.buttonStyle(CoreButtonStyle(.danger))
            }
            CoreDialogFooter(
                cancel: CoreAction("Cancel", key: .cancel) { model.cancelModel() },
                primary: CoreAction(draft.adds ? "Add Model" : "Save", key: .primary, enabled: draft.complete) {
                    model.saveModel(test: false)
                },
                // The answer can take ten seconds: the button says what the greyed fields wait for.
                alternate: CoreAction(model.testing ? "Testing…" : "Test", key: .command, enabled: draft.complete) {
                    model.saveModel(test: true)
                },
                busy: model.asking)
        }
        .coreConfirm(
            "Delete “\(draft.name)”?", isPresented: $deleting,
            message: "Every type that has it goes back to its rules alone, and its key is deleted from your Core.",
            confirmTitle: "Delete Model", destructive: true
        ) { model.deleteModel() }
    }

    private func field(_ control: some View, hint: String) -> some View {
        VStack(alignment: .leading, spacing: Space.s1) {
            control
            Text(hint).coreFont(size: MacTextSize.meta).foregroundStyle(GlassInk.tertiary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

/// "Let It Decide…": what changes, before Core tries the model on the type's test cases. A model that gets too few
/// right stays beside the rules, and the sheet says why.
struct DecideSheet: View {
    let kind: DecisionKind
    @Environment(DecisionsModel.self) private var model

    var body: some View {
        let name = model.model(of: kind)?.name ?? "the model"
        let type = DecisionWords.name(of: kind.id, in: model.kinds)
        let failed = model.decideFailed
        CoreSheet(
            failed == nil ? "Let “\(name)” decide for “\(type)”?" : "“\(name)” can’t decide yet",
            symbol: DecisionWords.symbol(of: kind.id),
            subtitle: "\(kind.title). Today its answer is only recorded beside the rules."
        ) {
            VStack(alignment: .leading, spacing: Space.s3) {
                if let failed {
                    CoreNotice(
                        symbol: "exclamationmark.triangle", title: failed,
                        text: "It stays beside the rules, and its answers are still recorded. Try another model, "
                            + "or this one again after its maker changes it.", tone: .caution)
                } else {
                    HStack(alignment: .top, spacing: Space.s2) {
                        SheetFact(
                            figure: "\(kind.model?.pass ?? 95)%",
                            words: "of this type’s test cases it has to get right. Ainkrad asks it them now, one "
                                + "after another.")
                        SheetFact(figure: ModelWords.agreed(kind.model?.agreed), words: ModelWords.agreedWords)
                    }
                    VStack(alignment: .leading, spacing: Space.s1h) {
                        SheetPoint("Its yes or no replaces Ainkrad’s own score. The rules still come first.")
                        SheetPoint("\(type) starts its checks over: they were checks of other answers.")
                        SheetPoint("If it fails, or the day’s limit is reached, the rules decide alone.")
                        SheetPoint("The test cases count toward today’s questions.")
                    }
                }
            }
        } footer: {
            if failed == nil {
                CoreDialogFooter(
                    cancel: CoreAction("Keep Recording", key: .cancel, enabled: !model.asking) { model.deciding = nil },
                    primary: CoreAction("Try It and Let It Decide", key: .primary) { model.letDecide() },
                    busy: model.asking)
            } else {
                CoreDialogFooter(cancel: nil, primary: CoreAction("Done", key: .primary) { model.deciding = nil })
            }
        }
    }
}

/// A figure with the words that say what it counts, in a sheet about a type.
struct SheetFact: View {
    let figure: String
    let words: String

    var body: some View {
        VStack(alignment: .leading, spacing: Space.s1) {
            Text(figure).coreFont(size: MacTextSize.large, weight: .semibold).foregroundStyle(GlassInk.primary)
            Text(words).coreFont(size: MacTextSize.detail).foregroundStyle(GlassInk.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(Space.s3)
        .frame(maxWidth: .infinity, alignment: .topLeading)
        .background(GlassInk.well, in: coreShape(Radius.cardMac))
    }
}

/// One thing that changes, in a sheet about a type.
struct SheetPoint: View {
    let text: String
    init(_ text: String) { self.text = text }

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: Space.s2) {
            Image(systemName: "checkmark").coreFont(size: MacTextSize.meta, weight: .semibold)
                .foregroundStyle(GlassInk.tertiary).accessibilityHidden(true)
            Text(text).fixedSize(horizontal: false, vertical: true)
        }
    }
}

/// Words about decision models.
enum ModelWords {
    static func title(_ shape: Components.Schemas.DeciderShape) -> String {
        switch shape {
        case .state: "A decision API"
        case .input: "A decision API, state as text"
        case .chat: "A chat API"
        }
    }

    static func note(_ shape: Components.Schemas.DeciderShape) -> String {
        switch shape {
        case .state: "Sent the state and the question; answers with how sure it is"
        case .input: "The same, with the state as text and the key in x-goog-api-key"
        case .chat: "An OpenAI chat API, told to answer yes or no"
        }
    }

    /// "openrouter.ai" of "https://openrouter.ai/api/v1/decisions".
    static func host(_ address: String) -> String { URL(string: address)?.host() ?? address }

    /// "$0.0004" under a cent, else "$0.42".
    static func money(_ dollars: Double) -> String {
        dollars.formatted(.currency(code: "USD").precision(.fractionLength(dollars > 0 && dollars < 0.01 ? 4 : 2)))
    }

    static func agreed(_ tally: Components.Schemas.Tally?) -> String {
        guard let tally, tally.of > 0 else { return "None yet" }
        return "\(tally.right) of \(tally.of)"
    }

    static let agreedWords = "of its recorded answers agreed with what you then chose."

    /// The one line that says what a type's model does there.
    static func line(_ state: DecisionKind.ModelPayload, decider: DecisionModel?, atLimit: Bool) -> String {
        guard let decider else { return "No model. Its rules decide alone." }
        if atLimit { return "Not asked for the rest of today: the day’s limit is reached. The rules decide alone." }
        if let failed = decider.failed { return "Its last call failed. \(failed) The rules decide alone." }
        let said =
            state.agreed.of > 0
            ? "Agreed with you on \(state.agreed.right) of \(state.agreed.of)." : "Nothing to compare yet."
        guard state.live else { return "Asked beside the rules; its answer is only recorded. \(said)" }
        let tried = state.tried.map { " \($0.right) of \($0.of) test cases right." } ?? ""
        return "Its yes or no decides in place of Ainkrad’s own score.\(tried) \(said)"
    }
}
