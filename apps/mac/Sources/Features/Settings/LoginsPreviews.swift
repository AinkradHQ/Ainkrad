import AinkradKit
import AinkradUI
import SwiftUI

/// The Agents picture (the mockup's `fanPv`): each agent's mark at the left, a line from each into "Your Core". A
/// logged-in agent's line is solid green, the others dashed; the lines draw in once when the page opens. When an agent
/// logs in its line draws and a check pops on it; when its last account logs out the line fades to dashes. While its
/// sheet is open an agent keeps its old look (`holding`), so the change plays after the sheet closes. Reduce Motion:
/// the lines fade instead of drawing.
struct AgentFan: View {
    let holding: Set<String>
    @Environment(SettingsModel.self) private var model
    @Environment(\.accessibilityReduceMotion) private var reduce
    /// What each line shows now (it lags `holding` agents).
    @State private var shown: [String: Bool] = [:]
    /// How much of each solid line is drawn, 0 to 1.
    @State private var drawn: [String: CGFloat] = [:]
    @State private var pop: (agent: String, count: Int)?

    enum Size {
        static let box = CGSize(width: Space.s8 * 5 + Space.s4, height: Space.s8 * 2 + Space.s6)
        static let rows: [CGFloat] = [
            Space.s3, Space.s8 + Space.half, Space.s8 * 2 - Space.s2, Space.s8 * 2 + Space.s3h,
        ]
        static let tile = Space.s5
        static let start = Space.s5 + Space.half
        static let end = CGPoint(x: Space.s8 * 3 - Space.s1h, y: Space.s8 + Space.s3)
        static let check = Space.s3h
    }

    private var agents: [LoginAgent] { LoginAgent.all }

    private func isIn(_ id: String) -> Bool { model.logins.isLoggedIn(id) }

    var body: some View {
        let count = agents.filter { shown[$0.id] ?? isIn($0.id) }.count
        ZStack(alignment: .topLeading) {
            ForEach(Array(agents.enumerated()), id: \.element.id) { i, agent in
                line(agent, row: i)
                tile(agent, row: i)
            }
            if let pop, let row = agents.firstIndex(where: { $0.id == pop.agent }) {
                let mid = Self.midpoint(row: row)
                CheckPop()
                    .id(pop.count)
                    .position(x: mid.x, y: mid.y)  // grid: ok a mark on a drawn curve's middle
            }
            HStack(spacing: Space.s1h) {
                CorePreviewTile(symbol: "server.rack").frame(width: Size.tile, height: Size.tile)
                Text(verbatim: "Your Core").coreFont(size: MacTextSize.micro, weight: .semibold)
                    .foregroundStyle(GlassInk.secondary).fixedSize()
            }
            .padding(Space.s1)
            .padding(.trailing, Space.s1)
            .background(GlassInk.wellHover, in: coreShape(Radius.control))
            .frame(width: Size.box.width, height: Size.box.height, alignment: .trailing)
        }
        .frame(width: Size.box.width, height: Size.box.height)
        // The lines draw in once, when the picture itself appears.
        .onAppear(perform: enter)
        .onChange(of: agents.map { isIn($0.id) }) { update() }
        .onChange(of: holding) { update() }
        CorePreviewNote("\(count) of \(agents.count) logged in").fontWeight(.semibold)
        Text(verbatim: "Every machine uses them").coreFont(size: MacTextSize.meta).foregroundStyle(GlassInk.tertiary)
            .padding(.top, -Space.s2)
    }

    private func line(_ agent: LoginAgent, row: Int) -> some View {
        let on = shown[agent.id] ?? false
        let path = Self.curve(row: row)
        return ZStack {
            path.stroke(GlassInk.tertiary, style: StrokeStyle(lineWidth: 2, lineCap: .round, dash: [3, 3]))
                .opacity(on ? 0 : 0.8)
            path.trim(from: 0, to: reduce ? 1 : drawn[agent.id] ?? 0)
                .stroke(GlassInk.green, style: StrokeStyle(lineWidth: 2, lineCap: .round))
                .opacity(on ? (reduce ? (drawn[agent.id] ?? 0) : 1) : 0)
        }
        .frame(width: Size.box.width, height: Size.box.height)
        .animation(.easeOut(duration: Motion.ui), value: on)
    }

    private func tile(_ agent: LoginAgent, row: Int) -> some View {
        let accounts = model.logins.accounts(of: agent.id).count
        return CoreMarkTile(agent.id, size: Size.tile, lit: shown[agent.id] ?? false)
            .overlay(alignment: .topTrailing) {
                if accounts > 1 {
                    Text(verbatim: "\(accounts)").font(.system(size: MacTextSize.badge, weight: .bold)).foregroundStyle(
                        .white
                    )
                    .padding(.horizontal, Space.half + 1)
                    .frame(minWidth: Space.s3, minHeight: Space.s3)
                    .background(GlassInk.slate, in: coreShape(Space.half + 1))
                    .offset(x: Space.badgeOffset, y: -Space.badgeOffset)  // grid: ok a badge on the tile's corner
                }
            }
            .help(agent.name)
            .offset(y: Size.rows[row] - Size.tile / 2)  // grid: ok each tile on its line's start
    }

    /// The curve from a row's tile into Core.
    static func curve(row: Int) -> Path {
        let y = Size.rows[row]
        return Path {
            $0.move(to: CGPoint(x: Size.start, y: y))
            $0.addCurve(
                to: Size.end, control1: CGPoint(x: Space.s8 + Space.s5 + Space.half, y: y),
                control2: CGPoint(x: Space.s8 * 2 - Space.s1 + Space.half, y: Size.end.y))
        }
    }

    /// The curve's middle (t = ½ of the cubic), where a login's check pops.
    static func midpoint(row: Int) -> CGPoint {
        let y = Size.rows[row]
        let p0 = CGPoint(x: Size.start, y: y)
        let p1 = CGPoint(x: Space.s8 + Space.s5 + Space.half, y: y)
        let p2 = CGPoint(x: Space.s8 * 2 - Space.s1 + Space.half, y: Size.end.y)
        let p3 = Size.end
        return CGPoint(x: (p0.x + 3 * p1.x + 3 * p2.x + p3.x) / 8, y: (p0.y + 3 * p1.y + 3 * p2.y + p3.y) / 8)
    }

    /// The page opened: logged-in lines draw in one after another.
    private func enter() {
        guard shown.isEmpty else { return }
        for (i, agent) in agents.enumerated() {
            let on = isIn(agent.id)
            shown[agent.id] = on
            drawn[agent.id] = 0
            withAnimation(Motion.out(Motion.ui + 0.12).delay(0.12 + 0.06 * Double(i))) { drawn[agent.id] = 1 }
        }
    }

    /// A login changed: a line that came in draws again with the check; one that left fades to dashes.
    private func update() {
        for agent in agents where !holding.contains(agent.id) {
            let now = isIn(agent.id)
            guard shown[agent.id] != now else { continue }
            shown[agent.id] = now
            if now {
                drawn[agent.id] = 0
                withAnimation(Motion.out(Motion.ui)) { drawn[agent.id] = 1 }
                pop = (agent.id, (pop?.count ?? 0) + 1)
            }
        }
    }
}

/// The check that pops on a line as it finishes drawing, then fades.
private struct CheckPop: View {
    @State private var phase = 0.0
    @Environment(\.accessibilityReduceMotion) private var reduce

    var body: some View {
        let still = reduce
        return Image(systemName: "checkmark").font(.system(size: MacTextSize.badge, weight: .bold))
            .foregroundStyle(GlassInk.onGreen)
            .frame(width: AgentFan.Size.check, height: AgentFan.Size.check)
            .background(GlassInk.green, in: coreShape(Space.s1))
            .keyframeAnimator(initialValue: (opacity: 0.0, scale: 0.9), trigger: phase) { view, value in
                view.opacity(value.opacity).scaleEffect(still ? 1 : value.scale)
            } keyframes: { _ in
                KeyframeTrack(\.opacity) {
                    LinearKeyframe(0, duration: 0.16)
                    CubicKeyframe(1, duration: 0.2)
                    LinearKeyframe(1, duration: 0.6)
                    CubicKeyframe(0, duration: 0.3)
                }
                KeyframeTrack(\.scale) {
                    LinearKeyframe(0.9, duration: 0.16)
                    CubicKeyframe(1, duration: 0.2)
                }
            }
            .onAppear { phase += 1 }
            .allowsHitTesting(false)
    }
}

/// The GitHub picture (the mockup's `ghPv`): one connection over the login sheet's link into Core, or two or more as
/// chips that fan into one line; under it the connections and their repos.
struct GitHubPreview: View {
    let connections: [GitHubConnection]

    private enum Size {
        static let box = CGSize(width: Space.s8 * 5 + Space.s4, height: Space.s8 + Space.s6)
        static let chip = CGSize(width: Space.s8 * 3 - Space.s1, height: Space.s5)
        static let chipX = Space.s8
        static let tile = Space.s6
    }

    var body: some View {
        Group {
            if connections.count < 2 {
                HStack(spacing: 0) {
                    CoreMarkTile("github", size: Size.tile, lit: !connections.isEmpty)
                    CoreStepLink(state: connections.first?.ready == true ? .done : .idle).frame(width: Space.s8 * 2)
                    CorePreviewTile(symbol: "server.rack").frame(width: Size.tile, height: Size.tile)
                }
                .frame(height: Space.s8 + Space.s2)
            } else {
                many
            }
        }
        CorePreviewNote(GitHubConnection.summary(connections))
    }

    private var many: some View {
        let shown = Array(connections.prefix(2))
        let joinX = Size.chipX + Size.chip.width + Space.s3h
        return ZStack(alignment: .topLeading) {
            ForEach(Array(shown.enumerated()), id: \.element.id) { i, connection in
                let y = Space.s4 + CGFloat(i) * Space.s6
                Path {
                    $0.move(to: CGPoint(x: Size.chipX + Size.chip.width, y: y))
                    $0.addCurve(
                        to: CGPoint(x: joinX, y: Size.box.height / 2),
                        control1: CGPoint(x: Size.chipX + Size.chip.width + Space.s2, y: y),
                        control2: CGPoint(x: joinX - Space.s2, y: Size.box.height / 2))
                }
                .stroke(
                    connection.ready ? GlassInk.green : GlassInk.tertiary,
                    style: StrokeStyle(lineWidth: 2, lineCap: .round, dash: connection.ready ? [] : [3, 3]))
                HStack(spacing: Space.s1) {
                    StatusDot(color: connection.ready ? GlassInk.green : GlassInk.red, size: Space.s1h)
                    // Shrinks before it cuts: "@AhmedMEl…" hid whose it was (2026-12-25 walk); the full name on hover.
                    Text(verbatim: "@\(connection.login)").lineLimit(1).minimumScaleFactor(0.7)
                        .help("@\(connection.login)")
                }
                .coreFont(size: MacTextSize.micro, weight: .semibold)
                .foregroundStyle(GlassInk.secondary)
                .padding(.horizontal, Space.s1h)
                .frame(width: Size.chip.width, height: Size.chip.height, alignment: .leading)
                .background(GlassInk.wellHover, in: coreShape(Radius.chip))
                .opacity(connection.ready ? 1 : 0.6)
                .offset(x: Size.chipX, y: y - Size.chip.height / 2)  // grid: ok chips on their lines' starts
            }
            Path {
                $0.move(to: CGPoint(x: joinX, y: Size.box.height / 2))
                $0.addLine(to: CGPoint(x: joinX + Space.s1h, y: Size.box.height / 2))
            }
            .stroke(GlassInk.green, lineWidth: 2)
            CoreMarkTile("github", size: Size.tile)
                .overlay(alignment: .topTrailing) {
                    Text(verbatim: "\(connections.count)").font(.system(size: MacTextSize.badge, weight: .bold))
                        .foregroundStyle(.white)
                        .frame(minWidth: Space.s3, minHeight: Space.s3)
                        .background(GlassInk.slate, in: coreShape(Space.half + 1))
                        .offset(x: Space.badgeOffset, y: -Space.badgeOffset)  // grid: ok a badge on the tile's corner
                }
                .offset(y: (Size.box.height - Size.tile) / 2)  // grid: ok centred on the fan
            CorePreviewTile(symbol: "server.rack").frame(width: Size.tile, height: Size.tile)
                .frame(width: Size.box.width, alignment: .trailing)
                .offset(y: (Size.box.height - Size.tile) / 2)  // grid: ok centred on the fan
        }
        .frame(width: Size.box.width, height: Size.box.height, alignment: .topLeading)
    }
}

extension View {
    /// Names a Settings card, so the debug walk can scroll to it (`settings:scroll:<card>`).
    func settingsCard(_ name: String) -> some View { id("card-\(name)") }
}
