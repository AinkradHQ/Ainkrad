import AinkradKit
import AinkradUI
import SwiftUI

/// GitHub's symbol across Settings (SF Symbols has no GitHub mark; Projects signs in with the same one).
let githubSymbol = "person.badge.key"

/// Projects: what New Project fills in, how pull requests open, when a branch is stale, and the GitHub owners New
/// Project shows (the mockup's `projectsHTML`).
struct ProjectsSettings: View {
    @Environment(SettingsModel.self) private var model
    @Environment(ShellModel.self) private var shell
    @AppStorage(Prefs.projectMachine) private var machine: String
    @AppStorage(Prefs.baseBranch) private var base: String
    @AppStorage(Prefs.branchPrefix) private var prefix: String
    @AppStorage(Prefs.prDraft) private var draft: Bool
    @AppStorage(Prefs.reviewers) private var reviewers: String
    @AppStorage(Prefs.staleDays) private var stale: Int
    @AppStorage(Prefs.offerCleanup) private var cleanup: Bool
    /// Settings → Projects → Owners in New Project, as kept ("river-dev, harbor-labs").
    @AppStorage(Prefs.owners) private var ownersText: String
    @State private var adding: String?
    @FocusState private var ownerFocused: Bool
    @Environment(\.accessibilityReduceMotion) private var reduce

    var body: some View {
        VStack(spacing: Space.s4) {
            defaults
            pullRequests
            branches
            github
        }
    }

    private var defaults: some View {
        GlassSection(
            "New project defaults", sub: "What New Project fills in", symbol: Route.projects.symbol, hue: .accent,
            index: 0
        ) {
            CorePreviewSplit {
                CoreSettingLine("Machine") {
                    CoreSelect(
                        nil, selection: $machine,
                        options: [CoreSelectOption("", "Any free machine")]
                            + model.stores.runners.records.map {
                                CoreSelectOption($0.id, $0.name, note: $0.online ? nil : "Offline")
                            }, accessibilityLabel: "Machine"
                    )
                    .frame(width: SettingsControl.width)
                }
                CoreSettingLine("Base branch") {
                    CoreTextField("", placeholder: Prefs.baseBranch.initial, text: $base).frame(
                        width: SettingsControl.width
                    )
                    .accessibilityLabel("Base branch")
                }
                CoreSettingLine("Branch prefix", sub: "Every AI Session branch starts with it") {
                    CoreTextField("", placeholder: "ainkrad/", text: $prefix, error: Prefs.prefixProblem(prefix))
                        .frame(width: SettingsControl.width)
                        .accessibilityLabel("Branch prefix")
                }
            } preview: {
                HStack(spacing: Space.s1h) {
                    Image(systemName: "arrow.triangle.branch")
                    (Text(verbatim: prefix).fontWeight(.semibold).foregroundStyle(GlassInk.primary)
                        + Text(verbatim: "fix-login"))
                        .coreFont(size: MacTextSize.detail, design: .monospaced)
                        .lineLimit(1)
                }
                CorePreviewNote("from \(base.isEmpty ? Prefs.baseBranch.initial : base)")
            }
        }
    }

    private var pullRequests: some View {
        GlassSection(
            "Pull requests", sub: "When an AI Session opens one", symbol: "arrow.triangle.pull", hue: .accent, index: 1
        ) {
            CorePreviewSplit {
                SwitchLine(title: "Open as drafts", sub: "Mark them ready after you look", isOn: $draft)
                CoreSettingLine("Request review from") {
                    CoreTextField("", placeholder: "@team", text: $reviewers).frame(width: SettingsControl.width)
                        .accessibilityLabel("Request review from")
                }
            } preview: {
                HStack(spacing: Space.s2) {
                    Image(systemName: "arrow.triangle.pull")
                    VStack(alignment: .leading, spacing: 0) {
                        Text(verbatim: "#42 Fix the login redirect").fontWeight(.semibold)
                            .foregroundStyle(GlassInk.secondary)
                        Text(
                            verbatim:
                                "Review: \(reviewers.trimmingCharacters(in: .whitespaces).isEmpty ? "nobody" : reviewers)"
                        )
                        .coreFont(size: MacTextSize.micro)
                    }
                    .lineLimit(1)
                    Spacer(minLength: 0)
                    HStack(spacing: Space.s1) {
                        StatusDot(color: draft ? GlassInk.tertiary : GlassInk.green, size: Space.s1h)
                        CoreSwapText(draft ? "Draft" : "Ready")
                    }
                    .coreFont(size: MacTextSize.micro, weight: .medium)
                    .padding(.horizontal, Space.s1h)
                    .frame(height: MacSize.chip)
                    .background(GlassInk.well, in: coreShape(Radius.chip))
                }
            }
        }
    }

    private var branches: some View {
        GlassSection(
            "Stale branches", sub: "Branches nobody touched in a while", symbol: "arrow.triangle.branch", hue: .accent,
            index: 2
        ) {
            CorePreviewSplit {
                CoreSettingLine("Stale after") {
                    HStack(spacing: Space.s2) {
                        CoreNumberStepper(value: $stale, in: Prefs.staleRange, noun: "days")
                        Text(verbatim: "days").coreFont(size: MacTextSize.detail).foregroundStyle(GlassInk.tertiary)
                    }
                }
                SwitchLine(
                    title: "Offer cleanup", sub: "A quiet suggestion in Projects, never automatic", isOn: $cleanup)
            } preview: {
                VStack(spacing: Space.s1) {
                    ForEach(Self.sample, id: \.0) { name, days in
                        HStack {
                            Text(verbatim: name).coreFont(size: MacTextSize.meta, design: .monospaced)
                                .foregroundStyle(GlassInk.secondary)
                            Spacer()
                            Text(verbatim: "\(days) d")
                        }
                        .opacity(days > stale ? 0.32 : 1)
                        .animation(.easeOut(duration: PreviewSize.swap), value: stale)
                    }
                }
            }
        }
    }

    private static let sample = [("fix-login", 3), ("docs-pass", 9), ("old-auth", 16), ("spike-cache", 31)]

    private var github: some View {
        GlassSection(
            "GitHub", sub: "The account and the owners New Project shows", symbol: githubSymbol, mark: "github",
            hue: .accent, index: 3
        ) {
            VStack(spacing: 0) {
                // Every connection, first first: each repo uses the first one that can reach its owner.
                CoreSettingLine("Connections", mark: "github") {
                    let connections = model.gitHub.shownConnections
                    if model.gitHub.gitHubState == .unknown {
                        Text(verbatim: "Checking…")
                    } else if connections.isEmpty {
                        CoreStatusLine("Not logged in · Projects can’t open pull requests", color: GlassInk.tertiary)
                    } else {
                        Text(verbatim: connections.map { "@\($0.login)" }.joined(separator: ", "))
                            .lineLimit(2)
                    }
                } trailing: {
                    Button("Manage in Logins") { shell.settings.open(.logins) }.buttonStyle(CoreButtonStyle(.plain))
                }
                CoreSettingLine("Owners in New Project") {
                    ownersLine.padding(.top, Space.s2)
                } trailing: {
                    EmptyView()
                }
            }
        }
    }

    private var ownersLine: some View {
        CoreFlow(spacing: Space.s1h, lineSpacing: Space.s1h) { ownerChips }
            .animation(reduce ? .easeOut(duration: Motion.hover) : Motion.out(Motion.ui), value: owners)
            .animation(Motion.out(Motion.hover), value: adding == nil)
    }

    @ViewBuilder private var ownerChips: some View {
        if owners.isEmpty, adding == nil {
            Text(verbatim: "Every owner").foregroundStyle(GlassInk.tertiary)
        }
        ForEach(owners, id: \.self) { owner in
            CoreTokenChip(owner) { save(owners.filter { $0 != owner }) }
        }
        if let typed = adding {
            CoreTextField("", placeholder: "owner", text: Binding(get: { typed }, set: { adding = $0 }))
                .focused(by: $ownerFocused)
                .onSubmit(addTyped)
                // Esc cancels the new owner, ahead of the overlay's own Esc (which closes Settings).
                .coreEscape {
                    adding = nil
                    return true
                }
                .frame(width: Space.s8 * 4)
                .accessibilityLabel("GitHub owner")
                .onAppear { ownerFocused = true }
        } else {
            // The owners GitHub's connections reach (each once), then any other by name.
            let offered = model.stores.github.owners.filter { owner in
                !owners.contains { $0.lowercased() == owner.lowercased() }
            }
            CoreDropdown(
                items: offered.map { owner in CoreDropdownItem(owner, symbol: "person.2") { save(owners + [owner]) } }
                    + [CoreDropdownItem("Another Owner…", symbol: "character.cursor.ibeam") { adding = "" }]
            ) {
                CoreChip("Add…", symbol: "plus", compact: true)
            }
            .help("Show this owner's repos in New Project")
        }
    }

    private func addTyped() {
        guard let typed = adding else { return }
        adding = nil
        guard let owner = OwnerFilter.clean(typed),
            !owners.contains(where: { $0.lowercased() == owner.lowercased() })
        else { return }
        save(owners + [owner])
    }

    private var owners: [String] { OwnerFilter.parse(ownersText) }

    private func save(_ list: [String]) {
        ownersText = OwnerFilter.text(list)
    }
}
