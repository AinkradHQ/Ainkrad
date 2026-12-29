import AinkradKit
import AinkradUI
import SwiftUI

/// A decision's route in a row: four marks, lit up to the stage that settled it.
struct RouteDots: View {
    let decision: CoreDecision

    var body: some View {
        let settled = DecisionWords.stage(decision)
        HStack(spacing: Space.half) {
            ForEach(DecisionWords.Stage.allCases, id: \.self) { stage in
                coreShape(DecisionsLayout.dot.height / 2)
                    .fill(
                        stage == settled
                            ? GlassInk.primary : stage.rawValue < settled.rawValue ? GlassInk.tertiary : GlassInk.well
                    )
                    .frame(width: DecisionsLayout.dot.width, height: DecisionsLayout.dot.height)
            }
        }
        .accessibilityElement()
        .accessibilityLabel("Decided by \(settled.title)")
        .help("Decided by \(settled.title)")
    }
}

/// A decision's route opened: what each stage did, the one that settled it lit.
struct RouteStages: View {
    let decision: CoreDecision

    var body: some View {
        let settled = DecisionWords.stage(decision)
        let notes = DecisionWords.notes(decision)
        Grid(horizontalSpacing: Space.s2, verticalSpacing: Space.s2) {
            GridRow {
                ForEach(DecisionWords.Stage.allCases, id: \.self) { stage in
                    let reached = stage.rawValue <= settled.rawValue
                    VStack(alignment: .leading, spacing: Space.s1) {
                        Label(stage.title, systemImage: stage.symbol)
                            .coreFont(size: MacTextSize.detail, weight: .semibold)
                            .foregroundStyle(reached ? GlassInk.primary : GlassInk.tertiary)
                        Text(notes[stage.rawValue]).coreFont(size: MacTextSize.meta)
                            .foregroundStyle(reached ? GlassInk.secondary : GlassInk.tertiary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .padding(Space.s2)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                    .background(stage == settled ? GlassInk.selection : GlassInk.well, in: coreShape(Radius.control))
                    .accessibilityElement(children: .combine)
                }
            }
        }
    }
}

/// The one sentence that says why, with the route beside it.
struct WhyLine: View {
    let decision: CoreDecision

    var body: some View {
        HStack(spacing: Space.s2) {
            RouteDots(decision: decision)
            Text(DecisionWords.why(decision)).coreFont(size: MacTextSize.detail).foregroundStyle(GlassInk.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

/// Every option of a decision: the one chosen, the ones that lost, and the ones ruled out with the reason.
struct OptionList: View {
    let decision: CoreDecision

    var body: some View {
        VStack(spacing: Space.half) {
            ForEach(decision.candidates, id: \.id) { candidate in
                let chosen = candidate.id == decision.chosen
                let out = candidate.rejected != nil
                HStack(spacing: Space.s2) {
                    Image(systemName: chosen ? "checkmark" : out ? "xmark" : "chevron.right")
                        .coreFont(size: MacTextSize.meta, weight: .semibold).frame(width: Space.s4)
                        .accessibilityLabel(chosen ? "Chosen" : out ? "Ruled out" : "Not chosen")
                    Text(candidate.label).coreFont(size: MacTextSize.body, weight: chosen ? .semibold : .regular)
                    Spacer(minLength: Space.s2)
                    Text(DecisionWords.note(candidate, kind: decision.kind)).coreFont(size: MacTextSize.detail)
                        .foregroundStyle(GlassInk.tertiary)
                }
                .lineLimit(1)
                .foregroundStyle(out ? GlassInk.tertiary : chosen ? GlassInk.primary : GlassInk.secondary)
                .padding(.horizontal, Space.s2).frame(minHeight: MacSize.controlMd)
                .background(chosen ? GlassInk.well : .clear, in: coreShape(Radius.chip))
            }
        }
    }
}
