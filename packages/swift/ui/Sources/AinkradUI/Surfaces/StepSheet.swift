import SwiftUI

/// One end of a `CoreStepSheet`'s picture: a tile, a name and a quiet line.
public struct CoreStepNode: Equatable, Sendable {
    public let symbol: String
    /// A provider's mark (`AgentMark`) drawn in place of `symbol`, when it has one.
    public let mark: String?
    public let title: String
    public let line: String
    public let failed: Bool

    public init(symbol: String, mark: String? = nil, title: String, line: String, failed: Bool = false) {
        self.symbol = symbol
        self.mark = mark
        self.title = title
        self.line = line
        self.failed = failed
    }
}

/// The link between a `CoreStepSheet`'s two nodes: dashes, then a line that travels, links (a check) or breaks (a ×).
public enum CoreStepLinkState: Sendable, Equatable {
    case idle, running, done, cut
}

/// A sheet that walks one task through a few steps (Settings → Logins, Ahmed 2026-12-14): a title, a picture of what is
/// being linked (a node, the link, a node), one step under it, and the footer. Optional, each off by default: `steps`
/// puts a step track (`CoreStepper`) under the title, `via` puts nodes between the two ends (a jump host), each with its
/// own link, `pictured: false` leaves the picture out (a last step that shows the result instead), and `width`. Steps change in place: the old step fades
/// up and out as the new one rises in, the sheet's height follows, and the link moves between its states. Reduce Motion:
/// fades only.
public struct CoreStepSheet<Step: Hashable, Content: View, Footer: View>: View {
    let title: String
    let from: CoreStepNode
    let to: CoreStepNode
    let link: CoreStepLinkState
    let step: Step
    let steps: [String]
    let at: Int
    let via: [CoreStepNode]
    let pictured: Bool
    let width: CGFloat
    let content: Content
    let footer: Footer
    @Environment(\.accessibilityReduceMotion) private var reduce

    public static var width: CGFloat { Space.s8 * 15 }

    public init(
        _ title: String, from: CoreStepNode, to: CoreStepNode, link: CoreStepLinkState, step: Step,
        steps: [String] = [], at: Int = 0, via: [CoreStepNode] = [], pictured: Bool = true, width: CGFloat? = nil,
        @ViewBuilder content: () -> Content, @ViewBuilder footer: () -> Footer
    ) {
        self.title = title
        self.steps = steps
        self.at = at
        self.via = via
        self.pictured = pictured
        self.width = width ?? Self.width
        self.from = from
        self.to = to
        self.link = link
        self.step = step
        self.content = content()
        self.footer = footer()
    }

    public var body: some View {
        VStack(spacing: 0) {
            Text(verbatim: title).coreFont(size: MacTextSize.large, weight: .semibold)
                .foregroundStyle(GlassInk.primary).multilineTextAlignment(.center)
                .accessibilityAddTraits(.isHeader)
            if !steps.isEmpty { CoreStepper(steps, at: at).padding(.top, Space.s4) }
            if pictured { picture }
            ZStack {
                content.id(step).transition(stepChange)
            }
            .frame(maxWidth: .infinity)
            .clipped()
            // Without the picture, the step keeps the gap the picture would have left under the track.
            .padding(.top, pictured ? 0 : Space.s6)
            HStack(spacing: Space.s2) { footer }
                .frame(maxWidth: .infinity, minHeight: MacSize.controlLg)
                .padding(.top, Space.s6)
        }
        .padding(Space.s6)
        .frame(width: width)
        .coreAnimation(Motion.out(Motion.ui - 0.02), value: step)
        .coreFrame(radius: Radius.pane)
        .coreModalEntrance()
        .presentationBackground(.clear)
        .coreMenuLayer()
        .accessibilityElement(children: .contain)
    }

    /// The nodes and their links: with a node between the ends, shorter links and compact nodes, so three names fit.
    private var picture: some View {
        let compact = !via.isEmpty
        let linkWidth = compact ? Space.s5 : Space.s8 * 2 + Space.s2
        return HStack(spacing: compact ? Space.half : Space.s1) {
            StepNodeView(node: from, breathe: link == .running, compact: compact)
            ForEach(via.indices, id: \.self) { i in
                CoreStepLink(state: link).frame(width: linkWidth)
                StepNodeView(node: via[i], breathe: false, compact: compact)
            }
            CoreStepLink(state: link).frame(width: linkWidth)
            StepNodeView(node: to, breathe: false, compact: compact)
                .keyframeAnimator(initialValue: 1.0, trigger: link == .done) { node, scale in
                    node.scaleEffect(scale)
                } keyframes: { _ in
                    // The Core node settles as the line arrives.
                    KeyframeTrack {
                        LinearKeyframe(1, duration: 0.2)
                        CubicKeyframe(link == .done && !reduce ? 1.03 : 1, duration: 0.13)
                        CubicKeyframe(1, duration: 0.19)
                    }
                }
        }
        .padding(Space.s3)
        .background(GlassInk.well, in: coreShape(Radius.cardMac))
        .padding(.vertical, Space.s6)
        .accessibilityElement(children: .combine)
        .animation(Motion.out(Motion.ui), value: via.count)
    }

    /// The step rises 6 pt as it fades in, 40 ms after the old one starts fading up 4 pt; exits are shorter.
    private var stepChange: AnyTransition {
        if reduce { return .opacity }
        return .asymmetric(
            insertion: .opacity.combined(with: .offset(y: Space.s1h)).animation(Motion.out(0.22).delay(0.04)),
            removal: .opacity.combined(with: .offset(y: -Space.s1)).animation(.easeOut(duration: 0.12)))
    }
}

private struct StepNodeView: View {
    let node: CoreStepNode
    let breathe: Bool
    var compact = false

    var body: some View {
        HStack(spacing: compact ? Space.s2 : Space.s3) {
            IconTile(node.symbol, hue: .slate, size: compact ? Space.s6 : Space.s8, mark: node.mark)
                .coreBreathing(breathe)
            VStack(alignment: .leading, spacing: 0) {
                Text(verbatim: node.title).coreFont(size: MacTextSize.body, weight: .semibold)
                    .foregroundStyle(GlassInk.primary)
                Text(verbatim: node.line).coreFont(size: MacTextSize.detail)
                    .foregroundStyle(node.failed ? GlassInk.redInk : GlassInk.tertiary)
                    .contentTransition(.opacity)
                    .id(node.line)
                    .transition(.opacity)
            }
            .lineLimit(1)
            Spacer(minLength: 0)
        }
        .padding(.vertical, Space.s2)
        .padding(.leading, compact ? Space.s1h : Space.s2)
        .padding(.trailing, compact ? Space.s2 : Space.s3)
        .frame(maxWidth: .infinity)
        .background(GlassInk.wellHover, in: coreShape(Radius.cardMac))
        .animation(Motion.out(Motion.hover), value: node.line)
    }
}

/// The link's layers: dashes while idle or running (two short packets travel along it while running), a green line drawn
/// from the start with a check when done, a red line broken in the middle with a × when cut. The packets are drawn from
/// the clock at `Motion.loopFrame` and stop when the link isn't running; Reduce Motion shows no packets and the line
/// fades in instead of drawing.
public struct CoreStepLink: View {
    let state: CoreStepLinkState
    @Environment(\.accessibilityReduceMotion) private var reduce

    static let packet = CGSize(width: Space.s2h, height: Space.s1)
    static let period: Double = 2.8

    public init(state: CoreStepLinkState) { self.state = state }

    public var body: some View {
        let done = state == .done
        let cut = state == .cut
        ZStack {
            Line()
                .stroke(GlassInk.tertiary, style: StrokeStyle(lineWidth: 2, dash: [6, 6]))
                .opacity(done || cut ? 0 : 0.8)
            if state == .running && !reduce {
                TimelineView(.animation(minimumInterval: Motion.loopFrame, paused: false)) { time in
                    Canvas { context, size in
                        for start in [0, Self.period / 2] {
                            let (x, opacity) = Self.packet(at: time.date, offset: start, width: size.width)
                            context.opacity = opacity
                            context.fill(
                                coreShape(Self.packet.height / 2).path(
                                    in: CGRect(
                                        x: x, y: (size.height - Self.packet.height) / 2, width: Self.packet.width,
                                        height: Self.packet.height)),
                                with: .color(GlassInk.live))
                        }
                    }
                }
            }
            Line().trim(from: 0, to: done || cut ? 1 : 0)
                .stroke(cut ? GlassInk.red : GlassInk.green, style: StrokeStyle(lineWidth: 2, lineCap: .round))
                .opacity(reduce ? (done || cut ? 1 : 0) : 1)
                .mask { if cut { BrokenMask() } else { Rectangle() } }
            mark(symbol: "checkmark", fill: GlassInk.green, ink: GlassInk.onGreen, shown: done)
                .animation(Motion.out(Motion.hover).delay(done ? 0.16 : 0), value: done)
            mark(symbol: "xmark", fill: .clear, ink: GlassInk.red, shown: cut)
        }
        .frame(height: Space.s5)
        .animation(reduce ? .easeOut(duration: Motion.hover) : Motion.out(Motion.ui), value: state)
        .accessibilityHidden(true)
    }

    private func mark(symbol: String, fill: Color, ink: Color, shown: Bool) -> some View {
        Image(systemName: symbol).coreFont(size: MacTextSize.meta, weight: .bold).foregroundStyle(ink)
            .frame(width: Space.s5, height: Space.s5)
            .background(fill, in: coreShape(Radius.chip))
            .opacity(shown ? 1 : 0)
            .scaleEffect(shown || reduce ? 1 : 0.9)
    }

    /// Where a packet is and how visible, `offset` seconds into its trip: it fades in over the first 15% and out over
    /// the last.
    static func packet(at date: Date, offset: Double, width: CGFloat) -> (x: CGFloat, opacity: Double) {
        let t = (date.timeIntervalSinceReferenceDate + offset).truncatingRemainder(dividingBy: period) / period
        let opacity = min(1, min(t, 1 - t) / 0.15) * 0.95
        return (CGFloat(t) * max(0, width - packet.width), opacity)
    }
}

private struct Line: Shape {
    func path(in rect: CGRect) -> Path {
        Path {
            $0.move(to: CGPoint(x: 0, y: rect.midY))
            $0.addLine(to: CGPoint(x: rect.maxX, y: rect.midY))
        }
    }
}

/// Hides the middle of a cut line, where its × sits.
private struct BrokenMask: View {
    var body: some View {
        HStack(spacing: Space.s6) {
            Rectangle()
            Rectangle()
        }
    }
}

/// A step's words: a headline, an optional control under it, then at most one quiet line; centred.
public struct CoreStepText<Extra: View>: View {
    let headline: String
    let line: String?
    let extra: Extra

    public init(_ headline: String, line: String? = nil, @ViewBuilder extra: () -> Extra) {
        self.headline = headline
        self.line = line
        self.extra = extra()
    }

    public var body: some View {
        VStack(spacing: Space.s1) {
            Text(verbatim: headline).coreFont(size: MacTextSize.title, weight: .semibold)
                .foregroundStyle(GlassInk.primary)
            extra
            if let line {
                Text(verbatim: line).coreFont(size: MacTextSize.body).foregroundStyle(GlassInk.secondary)
            }
        }
        .multilineTextAlignment(.center)
        .frame(maxWidth: .infinity)
    }
}

extension CoreStepText where Extra == EmptyView {
    public init(_ headline: String, line: String? = nil) { self.init(headline, line: line) { EmptyView() } }
}

/// One big field for a code or a key, its action inside the trailing edge: typed (`text`), secure, or read-only (a code
/// to copy).
public struct CoreCodeField<Action: View>: View {
    public enum Kind: Sendable { case code, secret, readOnly }

    let placeholder: String
    @Binding var text: String
    let kind: Kind
    let focus: FocusState<Bool>.Binding?
    let submit: () -> Void
    let action: Action
    @State private var hover = false

    static var height: CGFloat { Space.s8 + Space.s6 }
    /// A code's type, and a secret's dots (smaller, spaced).
    static var codeSize: CGFloat { MacTextSize.large + Space.half }
    static var secretSize: CGFloat { Space.s4 }

    public init(
        _ placeholder: String, text: Binding<String>, kind: Kind = .code, focus: FocusState<Bool>.Binding? = nil,
        submit: @escaping () -> Void = {}, @ViewBuilder action: () -> Action
    ) {
        self.placeholder = placeholder
        self._text = text
        self.kind = kind
        self.focus = focus
        self.submit = submit
        self.action = action()
    }

    public var body: some View {
        ZStack(alignment: .trailing) {
            field
                .multilineTextAlignment(.center)
                .padding(.horizontal, Space.s8 * 2 + Space.s4)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            action.padding(.trailing, Space.s3)
        }
        .frame(height: Self.height)
        .background(hover ? GlassInk.wellHover : GlassInk.well, in: coreShape(Radius.cardMac))
        .onHover { hover = $0 }
        .animation(Motion.out(Motion.hover), value: hover)
        .padding(.top, Space.s3)
    }

    @ViewBuilder private var field: some View {
        let look = Font.system(
            size: kind == .secret ? Self.secretSize : Self.codeSize, weight: .semibold, design: .monospaced)
        switch kind {
        case .readOnly:
            Text(verbatim: text).font(look).kerning(2).foregroundStyle(GlassInk.primary).textSelection(.enabled)
        case .secret:
            withFocus(SecureField(placeholder, text: $text).onSubmit(submit))
                .textFieldStyle(.plain).font(look).kerning(2)
        case .code:
            withFocus(TextField(placeholder, text: $text).onSubmit(submit))
                .textFieldStyle(.plain).font(look).kerning(2).autocorrectionDisabled()
        }
    }

    @ViewBuilder private func withFocus(_ view: some View) -> some View {
        if let focus { view.focused(focus).focusEffectDisabled() } else { view.focusEffectDisabled() }
    }
}
