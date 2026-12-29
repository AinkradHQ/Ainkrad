import AinkradKit
import AinkradUI
import SwiftUI

/// "Trust": one card per decision type, where the person sets how much it may do without them.
struct TrustIsland: View {
    @Environment(DecisionsModel.self) private var model

    var body: some View {
        CoreIsland("Trust", subtitle: "How much each type may do without you", fill: false) {
            if model.kinds.isEmpty {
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
            if open { EvidenceFacts(evidence: evidence) }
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
            TrustNote(symbol: "chart.bar", text: DecisionWords.notReady(kind))
        }
    }
}

private struct TrustNote: View {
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

/// Where a type's checked decisions came from.
struct EvidenceFacts: View {
    let evidence: Components.Schemas.DecisionEvidence

    var body: some View {
        VStack(spacing: Space.half) {
            InfoRow(nil, "Blind checks", "\(evidence.blind)") { EmptyView() }
            InfoRow(nil, "Spot checks after it acted", "\(evidence.spot)") { EmptyView() }
            InfoRow(nil, "Suggestions you changed", "\(evidence.checked - evidence.blind - evidence.spot)") {
                EmptyView()
            }
            InfoRow(nil, "Right", "\(evidence.right) of \(evidence.checked)") { EmptyView() }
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
                    fact(
                        "At least \(evidence.atLeast)%",
                        "right, with 95% confidence. Not a guess from a few lucky answers.")
                    fact(
                        "\(evidence.right) of \(evidence.checked)",
                        "checked decisions were right. Agreeing with a pick you were shown never counts.")
                }
                VStack(alignment: .leading, spacing: Space.s1h) {
                    point("It decides, and tells you in Recent with the reason.")
                    point("About 1 in \(kind.spotIn) still comes to you as a spot check.")
                    point("It moves back to Suggest by itself if its rules change or a check shows it wrong too often.")
                    point("Pause Autonomy stops it at any time.")
                }
            }
        } footer: {
            CoreDialogFooter(
                cancel: CoreAction("Keep Suggesting", key: .cancel) { model.promoting = nil },
                primary: CoreAction("Let It Act", key: .primary) { model.promote() })
        }
    }

    private func fact(_ figure: String, _ words: String) -> some View {
        VStack(alignment: .leading, spacing: Space.s1) {
            Text(figure).coreFont(size: MacTextSize.large, weight: .semibold).foregroundStyle(GlassInk.primary)
            Text(words).coreFont(size: MacTextSize.detail).foregroundStyle(GlassInk.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(Space.s3)
        .frame(maxWidth: .infinity, alignment: .topLeading)
        .background(GlassInk.well, in: coreShape(Radius.cardMac))
    }

    private func point(_ text: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: Space.s2) {
            Image(systemName: "checkmark").coreFont(size: MacTextSize.meta, weight: .semibold)
                .foregroundStyle(GlassInk.tertiary).accessibilityHidden(true)
            Text(text).fixedSize(horizontal: false, vertical: true)
        }
    }
}
