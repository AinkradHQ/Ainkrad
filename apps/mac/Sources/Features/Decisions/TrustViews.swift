import AinkradKit
import AinkradUI
import SwiftUI

/// "Trust": one card per decision type, where the person sets how much it may do without them. Its other side is
/// the catalog of decision models.
struct TrustIsland: View {
    /// Its own "Trust | Models" switch; off where the screen's tabs already pick the side.
    var switcher = true
    @Environment(DecisionsModel.self) private var model

    var body: some View {
        let models = model.side == .models
        // No line under the title: beside the switch it was cut short in the column.
        CoreIsland(models ? "Models" : "Trust", fill: false) {
            if switcher {
                CoreSegmented(
                    "Trust or models", segments: [CoreSegment(.trust, "Trust"), CoreSegment(.models, "Models")],
                    selection: Bindable(model).side, small: true)
            }
        } content: {
            if models {
                ModelCatalog()
            } else if model.kinds.isEmpty {
                CoreIslandNote(model.stores.decisionKinds.loaded ? "No decision types yet." : "Loading…")
            } else {
                VStack(spacing: Space.s3) { ForEach(model.kinds) { TrustCard(kind: $0) } }
            }
        }
    }
}

/// A decision type: its level, what its checked decisions say, and what stands between it and acting.
private struct TrustCard: View {
    let kind: DecisionKind
    @Environment(DecisionsModel.self) private var model

    var body: some View {
        let evidence = kind.evidence
        let open = model.evidence == kind.id
        VStack(alignment: .leading, spacing: Space.s3) {
            HStack(spacing: Space.s3) {
                IconTile(DecisionWords.symbol(of: kind.id), hue: .accent)
                let name = DecisionWords.name(of: kind.id, in: model.kinds)
                VStack(alignment: .leading, spacing: Space.half) {
                    Text(name).coreFont(size: MacTextSize.body, weight: .semibold).foregroundStyle(GlassInk.primary)
                    if name != kind.title {
                        Text(kind.title).coreFont(size: MacTextSize.detail).foregroundStyle(GlassInk.tertiary)
                    }
                }
                .lineLimit(1)
            }
            CoreSegmented(
                "Level of \(DecisionWords.name(of: kind.id, in: model.kinds))",
                segments: Components.Schemas.DecisionLevel.allCases.map { CoreSegment($0, DecisionWords.title($0)) },
                selection: Binding(get: { kind.level }, set: { model.set($0, for: kind) }), fill: true, small: true
            )
            .help(DecisionWords.help(kind.level))
            // What the level does today, in view: three buttons alone left it to a guess. Act says it in its note.
            if kind.level != .act {
                Text("\(DecisionWords.help(kind.level)).").coreFont(size: MacTextSize.detail)
                    .foregroundStyle(GlassInk.secondary).fixedSize(horizontal: false, vertical: true)
            }
            VStack(alignment: .leading, spacing: Space.s1h) {
                HStack {
                    Text(DecisionWords.headline(evidence)).coreFont(size: MacTextSize.body, weight: .semibold)
                        .foregroundStyle(GlassInk.primary)
                    Spacer(minLength: Space.s2)
                    Text(DecisionWords.progress(evidence)).coreFont(size: MacTextSize.detail)
                        .foregroundStyle(GlassInk.tertiary).monospacedDigit()
                }
                CoreMeter(
                    Double(evidence.checked) / Double(max(evidence.needed, 1)),
                    label: "Checked decisions toward acting",
                    tint: evidence.ready ? GlassInk.green : GlassInk.secondary)
            }
            note
            if let state = kind.model { KindModelBox(kind: kind, state: state) }
            if open { EvidenceFacts(kind: kind) }
            HStack {
                Button(open ? "Hide Evidence" : "Evidence") { model.evidence = open ? nil : kind.id }
                    .buttonStyle(CoreButtonStyle(.plain, size: .small))
                Spacer(minLength: Space.s2)
                if kind.level != .act, evidence.ready, model.paused != true {
                    Button("Let It Act…") { model.promoting = kind }
                        .buttonStyle(CoreButtonStyle(.prominent, size: .medium))
                }
            }
        }
        .padding(Space.s3)
        .frame(maxWidth: .infinity, alignment: .leading)
        .coreWell()
    }

    /// The one line that says where the type stands.
    @ViewBuilder private var note: some View {
        if kind.level == .act, model.paused == true {
            TrustNote(symbol: "pause", text: "Paused: it asks you until you resume.", caution: true)
        } else if let back = kind.back {
            TrustNote(
                symbol: "exclamationmark.triangle",
                text: "Moved back from Act on \(back.at.formatted(.dateTime.day().month())). \(back.why)", caution: true
            )
        } else if kind.level == .act {
            TrustNote(
                symbol: "checkmark", text: "Acts by itself. 1 in \(kind.spotIn) still comes to you as a spot check.")
        } else if kind.evidence.ready {
            TrustNote(
                symbol: "checkmark",
                text: "Ready to act by itself. It would still ask you about 1 in \(kind.spotIn) as a spot check.")
        } else {
            TrustNote(
                symbol: "chart.bar",
                text: DecisionWords.notReady(
                    kind, pace: DecisionWords.pace(of: kind, in: model.stores.decisions.records)))
        }
    }
}

struct TrustNote: View {
    let symbol: String
    let text: String
    var caution = false

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: Space.s2) {
            Image(systemName: symbol).foregroundStyle(caution ? GlassInk.amberInk : GlassInk.tertiary)
                .accessibilityHidden(true)
            Text(text).foregroundStyle(GlassInk.secondary).fixedSize(horizontal: false, vertical: true)
        }
        .coreFont(size: MacTextSize.detail)
    }
}

/// Where a type's checked decisions came from, and what it takes before it may act.
struct EvidenceFacts: View {
    let kind: DecisionKind
    @Environment(ShellModel.self) private var shell

    var body: some View {
        let evidence = kind.evidence
        VStack(spacing: Space.half) {
            InfoRow(nil, "Blind checks", "\(evidence.blind)") { EmptyView() }
            InfoRow(nil, "Spot checks after it acted", "\(evidence.spot)") { EmptyView() }
            // A suggestion changed, and a machine asked for over Ainkrad's pick.
            InfoRow(nil, "Picks you changed", "\(evidence.checked - evidence.blind - evidence.spot)") { EmptyView() }
            InfoRow(nil, "Right", "\(evidence.right) of \(evidence.checked)") { EmptyView() }
            InfoRow(nil, "Before it may act", "\(evidence.needed) checked, at least \(evidence.target)% right") {
                // A session's requests keep the full bar, whatever Settings says.
                if kind.id != DecisionWords.permission {
                    Button("Change…") { shell.settings.open(.decisions) }
                        .buttonStyle(CoreButtonStyle(.plain, size: .small))
                        .help("How sure Ainkrad must be, in Settings › Decisions")
                }
            }
        }
    }
}

/// "Let It Act…": the evidence, and what changes, before the person confirms.
struct PromoteSheet: View {
    let kind: DecisionKind
    @Environment(DecisionsModel.self) private var model

    var body: some View {
        let evidence = kind.evidence
        CoreSheet(
            "Let “\(DecisionWords.name(of: kind.id, in: model.kinds))” act by itself?",
            symbol: DecisionWords.symbol(of: kind.id), subtitle: "\(kind.title). Today it asks you."
        ) {
            VStack(alignment: .leading, spacing: Space.s3) {
                HStack(alignment: .top, spacing: Space.s2) {
                    SheetFact(
                        figure: "At least \(evidence.atLeast)%",
                        words: "right, with 95% confidence. Not a guess from a few lucky answers.")
                    SheetFact(figure: "\(evidence.right) of \(evidence.checked)", words: DecisionWords.checked(kind))
                }
                VStack(alignment: .leading, spacing: Space.s1h) {
                    SheetPoint("It decides, and tells you in Recent with the reason.")
                    SheetPoint("About 1 in \(kind.spotIn) still comes to you as a spot check.")
                    SheetPoint(
                        "It moves back to Suggest by itself if its rules change or a check shows it wrong too often.")
                    SheetPoint("Pause Autonomy stops it at any time.")
                }
            }
        } footer: {
            CoreDialogFooter(
                cancel: CoreAction("Keep Suggesting", key: .cancel) { model.promoting = nil },
                primary: CoreAction("Let It Act", key: .primary) { model.promote() })
        }
    }
}
