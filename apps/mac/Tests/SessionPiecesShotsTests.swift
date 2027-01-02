import AinkradKit
import AinkradUI
import AppKit
import SwiftUI
import Testing

@testable import AinkradMac

/// Pictures of the small session pieces that have no screen test of their own: the note on a session that works long,
/// what an agent without modes says in place of a mode menu, a filled island's list where it goes on, and the rows and
/// the note of sessions that need you (asks, blocked, failed) beside one that works and one that is ready; a
/// request to edit and to run a command beside the bell's panel; and what "always" covers on a command, a bundle of
/// commands and an edit; a plan to approve with how it begins, and the whole plan read in place; and a start that waits for the person's pick, with Ainkrad's shown and hidden. At 640, 900
/// and 1400, night and day, over the
/// wallpaper, written as PNGs to the `AINKRAD_SHOTS` folder. Without it the test is skipped.
@MainActor
struct SessionPiecesShotsTests {
    nonisolated static let folder = ProcessInfo.processInfo.environment["AINKRAD_SHOTS"]
    private static let height: CGFloat = 820

    private var working: Session {
        let now = Date()
        return Session(
            id: "s1", projectId: "p", runnerId: "m1", agent: "opencode", title: "Tidy the deploy scripts",
            state: .working, branch: "b", branches: [], mode: nil, pendingAsk: nil,
            usage: .init(input: 0, output: 0, costUsd: nil), error: nil, archived: false, createdAt: now,
            updatedAt: now)
    }

    /// `working` as it stands after it stopped: what it needs, or nil when it is ready.
    private func stopped(
        _ id: String, _ title: String, _ kind: Components.Schemas.Session.NeedsPayload.KindPayload?, _ text: String = ""
    ) -> Session {
        var session = working
        (session.id, session.title, session.state) = (id, title, .waiting)
        session.needs = kind.map { .init(kind: $0, text: text) }
        return session
    }

    private var states: some View {
        let limit = stopped(
            "s3", "Write the mobile release notes", .blocked,
            "Its account is at its usage limit. Send your message again on another account, or once the limit resets.")
        return VStack(alignment: .leading, spacing: Space.s2) {
            StateRows(needing: [
                stopped("s2", "Gate the Go tests in CI", .question, "Where does the deploy run from?"), limit,
                stopped("s4", "Audit the console’s forms", .failed, "agent executor error: model crashed: 0x7f"),
            ])
            StateRows(others: [working, stopped("s5", "Rewrite the agent guide", nil)])
            ThreadNoteView(
                note: .init(kind: .caution, text: "It stopped with an error.", detail: "429 RESOURCE_EXHAUSTED"),
                session: limit, last: true)
        }
    }

    /// A pull request with each thing its checks can say: none ran, running, hung, failed, passed.
    private var checked: [SessionPullRequest] {
        let states: [(Checks.StatePayload, Double)] = [
            (.none, 5), (.running, 5), (.running, 120), (.failed, 5), (.passed, 5),
        ]
        return states.enumerated().map { number, state in
            SessionPullRequest(
                repo: nil, number: number + 1,
                checks: Checks(state: state.0, since: Date().addingTimeInterval(-state.1 * 60)))
        }
    }

    private var pieces: some View {
        VStack(alignment: .leading, spacing: Space.s4) {
            SessionGuardNotice(note: "It has worked for 45 min without a pause.", session: working)
            HStack(spacing: Space.s2) {
                AskingLabel(asks: true)
                AskingLabel(asks: false)
                AskingLabel(asks: false, compact: true)
            }
            PullRequestChips(prs: checked, multi: false)
            CoreIsland("Repos", symbol: "shippingbox", count: 14, fill: true) {
                ForEach(1...14, id: \.self) { number in
                    Text("northwind/service-\(number)").coreFont(size: MacTextSize.body)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, Space.s2).padding(.vertical, Space.s2)
                }
            }
            .frame(height: 200)
            states
        }
        .padding(Space.s4)
        .frame(maxHeight: .infinity, alignment: .top)
    }

    /// A model that knows `working` and the report it ended with, so the pull request sheet opens filled.
    private func model() throws -> SessionsModel {
        let stores = CoreStores()
        stores.sessions.load([working])
        let report = "Moved the deploy steps into one script.\\n\\nChecked: the rehearsal passes on staging."
        let data = #"{"sessionUpdate":"agent_message_chunk","content":{"type":"text","text":"\#(report)"}}"#
        stores.histories.load("s1", rows: [try row("acp", data)])
        return SessionsModel(stores: stores, defaults: Scratch().defaults, remembers: false) { nil }
    }

    private func row(_ kind: String, _ data: String) throws -> SessionUpdateRow {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let row = #"{"seq":1,"at":"2027-01-01T00:00:00Z","kind":"\#(kind)","data":\#(data)}"#
        return try decoder.decode(SessionUpdateRow.self, from: Data(row.utf8))
    }

    /// The open request for `call` (an ACP tool call), with the three answers an agent offers; `more` is what the
    /// machine and Core add to it (`,"always":"…"`).
    private func ask(_ call: String, more: String = "") throws -> SessionTimeline.Ask {
        let options = [
            ("n", "Reject", "reject_once"), ("a", "Always allow", "allow_always"), ("y", "Allow", "allow_once"),
        ]
        .map { #"{"option_id":"\#($0.0)","name":"\#($0.1)","kind":"\#($0.2)"}"# }.joined(separator: ",")
        let data = #"{"ask_id":"a1","tool_call":\#(call),"options":[\#(options)]\#(more)}"#
        return try #require(SessionTimeline(rows: [try row("ask", data)]).openAsk)
    }

    /// An edit with a long line among more lines than the card shows, and a command longer than a row: nothing may
    /// be cut.
    private func requests() throws -> some View {
        let old = (1...12).map { "const step\($0) = load(\($0))" }.joined(separator: "\\n")
        let long =
            "const to = isLocalPath(next) && !next.startsWith('//') && allowed.includes(new URL(next, origin).pathname)"
            + " ? next : '/'"
        let new = (1...12).map { $0 == 2 ? long : "const step\($0) = load(\($0 > 9 ? $0 + 1 : $0))" }
            .joined(separator: "\\n")
        let path = "/work/s1/lanterna-api/src/auth/redirect.ts"
        let edit =
            #"{"toolCallId":"t1","title":"Edit \#(path)","kind":"edit","content":[{"type":"diff","path":"\#(path)","oldText":"\#(old)","newText":"\#(new)"}]}"#
        let command =
            "cd packages/app && pnpm install --frozen-lockfile && pnpm test --filter onboarding --reporter dot"
        let run = #"{"toolCallId":"t2","title":"\#(command)","kind":"execute","rawInput":{"command":"\#(command)"}}"#
        let shell = ShellModel(defaults: Scratch().defaults)
        shell.asks = [
            ShellItem(
                id: "s1", title: "Wants to run \(command)", detail: "Lanterna · Claude Code · studio-mac",
                request: "ask-1"),
            ShellItem(
                id: "s2", title: "Blocked: its account is at its usage limit", detail: "Lanterna · Codex · studio-mac"),
            ShellItem(
                id: "decision d1", title: "Which machine should “Fix the login redirect” run on?",
                detail: "Lanterna · claude", decision: "d1"),
        ]
        let (editing, running) = (try ask(edit), try ask(run))
        return VStack(alignment: .leading, spacing: Space.s4) {
            AskDock(ask: editing, project: "Lanterna")
            AskDock(ask: running, project: "Lanterna")
            BellGlance().environment(shell)
        }
        .padding(Space.s4)
        .frame(maxHeight: .infinity, alignment: .top)
    }

    /// What "always" covers: a command's kind as a rule of the project, nothing for a bundle (its parts are named
    /// instead), and the session's Accept edits mode for an edit.
    private func always() throws -> some View {
        let run = { (id: String, command: String) in
            #"{"toolCallId":"\#(id)","title":"\#(command)","kind":"execute","rawInput":{"command":"\#(command)"}}"#
        }
        let one = try ask(run("t1", "gh run rerun 4821 --failed"), more: #","always":"gh run rerun --failed""#)
        let parts = [
            ("git fetch origin", false), ("git switch -c chore/ci-cache", false), ("git status --short", true),
            ("git log --oneline -5", true),
        ]
        let bundle = try ask(
            run("t2", parts.map(\.0).joined(separator: " && ")),
            more: #","parts":["#
                + parts.map { #"{"command":"\#($0.0)","reads":\#($0.1)}"# }.joined(separator: ",") + "]")
        let path = "/work/s1/lanterna-api/src/auth/redirect.ts"
        let edit =
            #"{"toolCallId":"t3","title":"Edit \#(path)","kind":"edit","content":[{"type":"diff","path":"\#(path)","oldText":"const to = next","newText":"const to = isLocalPath(next) ? next : '/'"}]}"#
        let editing = try ask(edit)
        return VStack(alignment: .leading, spacing: Space.s4) {
            AskDock(ask: one, project: "Lanterna")
            AskDock(ask: bundle, project: "Lanterna")
            AskDock(ask: editing, project: "Lanterna", acceptEdits: "acceptEdits")
        }
        .padding(Space.s4)
        .frame(maxHeight: .infinity, alignment: .top)
    }

    /// A plan to approve: the card with how the plan begins and its answers (bypass under More), over the plan read
    /// whole in place of the conversation.
    private func plan() throws -> some View {
        let text =
            "## Fix the login redirect\\n\\n1. Add `isLocalPath` to src/auth/paths.ts\\n2. Use it in redirect.ts\\n"
            + "3. Read `next` from the query only\\n4. Cover both with tests\\n5. Run the auth suite\\n6. Note it in the changelog"
        let options =
            #"[{"option_id":"bypassPermissions","name":"Yes, and bypass permissions","kind":"allow_always"},{"option_id":"acceptEdits","name":"Yes, and auto-accept edits","kind":"allow_always"},{"option_id":"default","name":"Yes, and manually approve edits","kind":"allow_once"},{"option_id":"plan","name":"No, keep planning","kind":"reject_once"}]"#
        let data =
            #"{"ask_id":"q1","tool_call":{"toolCallId":"t1","title":"Approve Plan","kind":"switch_mode","rawInput":{"plan":"\#(text)"}},"options":\#(options)}"#
        let open = try #require(SessionTimeline(rows: [try row("ask", data)]).openAsk)
        return VStack(alignment: .leading, spacing: Space.s4) {
            AskDock(ask: open, project: "Lanterna")
            PlanReader(plan: open.plan ?? "", ask: open.id).frame(height: 300)
        }
        .padding(Space.s4)
        .frame(maxHeight: .infinity, alignment: .top)
    }

    /// A start held for a machine: Ainkrad's pick marked among two, and a blind check with more machines than fit,
    /// listed by name.
    private var held: some View {
        let machine = { (id: String, label: String, slots: Int64) in
            Components.Schemas.DecisionCandidate(
                id: id, label: label, scores: [.init(name: "free_slots", value: slots)])
        }
        let ask = {
            (id: String, asked: Components.Schemas.DecisionAsk, machines: [Components.Schemas.DecisionCandidate]) in
            CoreDecision(
                id: id, at: Date(), kind: DecisionWords.machine, subject: "s1", level: .suggest, decider: "rules",
                chosen: nil, blocked: nil, candidates: machines, pick: "m1", asked: asked, open: true, answer: nil,
                right: nil)
        }
        let two = [machine("m1", "build-box", 3), machine("m2", "studio-mac", 1)]
        let five = two + [machine("m3", "lab-pi", 2), machine("m4", "attic-mini", 4), machine("m5", "desk-air", 1)]
        return VStack(alignment: .leading, spacing: Space.s4) {
            HeldCard(decision: ask("d1", .suggest, two), title: "Fix the login redirect")
            HeldCard(decision: ask("d2", .blind, five), title: "Fix the login redirect")
        }
        .padding(Space.s4)
        .frame(maxHeight: .infinity, alignment: .top)
        .environment(DecisionsModel(stores: CoreStores()) { nil })
        .environment(ShellModel(defaults: Scratch().defaults))
    }

    private func draw(_ name: String, width: CGFloat, night: Bool, _ content: some View) async throws {
        // Over the wallpaper, as in the app: glass over nothing draws as a blank slab.
        let root = ZStack {
            WallpaperView(nil, theme: night ? .night : .day)
            content
        }
        .environment(try model())
        .environment(ProjectsModel(stores: CoreStores()) { nil })
        .coreTheme()
        .frame(width: width, height: Self.height)
        let window = NSWindow(
            contentRect: CGRect(x: -20_000, y: -20_000, width: width, height: Self.height), styleMask: [.borderless],
            backing: .buffered, defer: false)
        // Closed by the test, released by Swift: AppKit must not release it too.
        window.isReleasedWhenClosed = false
        window.appearance = NSAppearance(named: night ? .darkAqua : .aqua)
        let host = NSHostingView(rootView: root)
        window.contentView = host
        window.orderFrontRegardless()
        defer { window.close() }
        try await Task.sleep(for: .milliseconds(800))
        guard let folder = Self.folder, let png = try await WindowShot.png(host) else { return }
        try png.write(
            to: URL(fileURLWithPath: folder).appending(path: "\(name)-\(Int(width))-\(night ? "night" : "day").png"))
    }

    @Test(.enabled(if: folder != nil)) func thePiecesDrawAtEachWidth() async throws {
        for night in [true, false] {
            for width: CGFloat in [640, 900, 1400] {
                try await draw("session-pieces", width: width, night: night, pieces)
                try await draw("session-requests", width: width, night: night, try requests())
                try await draw("session-always", width: width, night: night, try always())
                try await draw("session-held", width: width, night: night, held)
                try await draw("session-plan", width: width, night: night, try plan())
                let sheet = PullRequestSheet(
                    session: working, ask: PullRequestAsk(session: "s1", branch: "chore/deploy"))
                try await draw("pull-request-sheet", width: width, night: night, sheet)
            }
        }
    }
}

/// Session rows as the sidebar draws them: under "Needs you", or under their project.
private struct StateRows: View {
    var needing: [Session] = []
    var others: [Session] = []
    @Namespace private var glide

    var body: some View {
        ForEach(needing + others) { session in
            SessionRow(
                session: session, inNeedsYou: needing.contains { $0.id == session.id }, projectName: "Lanterna",
                selected: false, glide: glide
            ) {}
        }
    }
}
