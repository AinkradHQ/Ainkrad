import AinkradKit
import AinkradUI
import SwiftUI

/// The sheet a pull request opens from: its title and description (from the session's own report), the branch it
/// goes into, and whether it is a draft. Nothing is pushed until Push and Open.
struct PullRequestSheet: View {
    let session: Session
    let ask: PullRequestAsk
    @Environment(SessionsModel.self) private var model
    @State private var words = PullRequestWords()
    @State private var start = PullRequestWords()

    var body: some View {
        let all = ask.kind == .openAll
        CoreSheet(
            all ? "Open Pull Requests" : "Open Pull Request", symbol: "arrow.triangle.pull", subtitle: subtitle,
            width: CoreModalWidth.wide
        ) {
            VStack(alignment: .leading, spacing: Space.s3) {
                CoreTextField("Title", placeholder: "Left empty, it is the branch’s last commit", text: $words.title)
                CoreTextArea(
                    "Description", placeholder: "Left empty, Core writes it from the commits and the task",
                    text: $words.body)
                HStack(spacing: Space.s2) {
                    Text(start.body.isEmpty ? "You can edit both later." : "From this session’s last report.")
                        .coreFont(size: MacTextSize.detail).foregroundStyle(GlassInk.tertiary)
                    if !start.body.isEmpty, words.body != start.body {
                        Button("Use the Report Again") { words.body = start.body }
                            .buttonStyle(CoreButtonStyle(.plain, size: .small))
                            .help("Put the session’s last report back as the description")
                    }
                }
                if !all {
                    // The branch it comes from is named above; only where it goes can change.
                    CoreTextField("Into", placeholder: "The repo’s default branch", text: $words.base, mono: true)
                }
                CoreSwitch("Open as a draft", isOn: $words.draft)
                    .help("A draft asks nobody for a review until you mark it ready")
                if let problem = model.problem {
                    CoreNotice(symbol: "exclamationmark.triangle", title: problem, tone: .critical)
                }
            }
        } footer: {
            CoreDialogFooter(
                cancel: CoreAction("Cancel", key: .cancel) { model.pullRequestAsk = nil },
                primary: CoreAction("Push and Open", key: .primary) {
                    Task { await model.openPullRequest(from: ask, words) }
                },
                busy: model.sending)
        }
        .onAppear {
            start = model.pullRequestStart(ask)
            words = start
        }
    }

    private var branch: String { ask.branch ?? session.branch ?? session.suggestedBranch }

    private var subtitle: String {
        if ask.kind == .openAll {
            return
                "Pushes each repo’s branch, then opens one in each: \(session.repoHeads.compactMap(\.repo).joined(separator: ", "))."
        }
        return "Pushes \(branch)\(ask.repo.map { " in \($0)" } ?? ""), then opens it on GitHub."
    }
}

/// The sheet that fixes an open pull request: its title and description as GitHub has them, and Mark Ready for Review
/// while it is a draft.
struct PullRequestEditSheet: View {
    let ask: PullRequestAsk
    @Environment(SessionsModel.self) private var model
    @State private var text: PullRequestText?
    @State private var title = ""
    @State private var description = ""
    @State private var failed = false
    @State private var saving = false

    var body: some View {
        CoreSheet(
            text.map { "Edit Pull Request #\($0.number)" } ?? "Edit Pull Request", symbol: "pencil",
            subtitle: text.map { $0.draft ? "A draft: nobody is asked for a review yet." : "Open for review." },
            width: CoreModalWidth.wide
        ) {
            VStack(alignment: .leading, spacing: Space.s3) {
                if text != nil {
                    CoreTextField("Title", placeholder: "What this change does", text: $title)
                    CoreTextArea("Description", placeholder: "What changed, and what was checked", text: $description)
                    if let problem = model.problem {
                        CoreNotice(symbol: "exclamationmark.triangle", title: problem, tone: .critical)
                    }
                } else if failed {
                    CoreNotice(
                        symbol: "exclamationmark.triangle", title: "GitHub didn’t send the pull request",
                        text: "Close this and try again.", tone: .caution)
                } else {
                    ForEach(0..<3, id: \.self) { _ in CoreSkeleton().frame(height: Space.s8) }
                        .accessibilityLabel("Reading the pull request from GitHub")
                }
            }
        } footer: {
            CoreDialogFooter(
                cancel: CoreAction("Cancel", key: .cancel) { model.pullRequestAsk = nil },
                primary: CoreAction("Save", key: .primary, enabled: text != nil && !blank) { save(ready: false) },
                alternate: text?.draft == true
                    ? CoreAction("Mark Ready for Review", enabled: !blank) { save(ready: true) } : nil,
                busy: saving)
        }
        .task {
            text = await model.pullRequestText(ask)
            failed = text == nil
            (title, description) = (text?.title ?? "", text?.body ?? "")
        }
    }

    private var blank: Bool { title.trimmingCharacters(in: .whitespaces).isEmpty }

    private func save(ready: Bool) {
        saving = true
        Task {
            let saved = await model.savePullRequest(ask, title: title, body: description, ready: ready)
            saving = false
            if saved != nil { model.pullRequestAsk = nil }
        }
    }
}
