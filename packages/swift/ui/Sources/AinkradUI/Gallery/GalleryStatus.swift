#if DEBUG
import SwiftUI

extension AinkradGallery {
    // MARK: Status

    @ViewBuilder var status: some View {
        GSpec("StateBadge", "A state: a square in its tone's colour and the word. Never colour alone.") {
            HStack(spacing: Space.s4) {
                ForEach(Tone.allCases, id: \.self) { tone in
                    GVariant(tone.rawValue) { StateBadge(Self.sampleLabels[tone] ?? "", tone: tone) }
                }
            }
        }
        GSpec("CountBadge", "A count beside a title: accent, needs you (caution, amber) or quiet (neutral).") {
            HStack(spacing: Space.s4) {
                GVariant("accent") { CountBadge(3) }
                GVariant("caution") { CountBadge(2, tone: .caution) }
                GVariant("neutral") { CountBadge(12, tone: .neutral) }
                GVariant("large") { CountBadge(120) }
                GVariant("zero shown") { CountBadge(0, tone: .neutral, showsZero: true) }
            }
        }
        GSpec("CoreConnectionMap", "Things that link up: each tile lights as it comes in; a linked line draws itself.")
        {
            CoreConnectionMap([
                CoreMapNode(id: "a", symbol: "desktopcomputer", title: "This Mac", detail: "Ready", state: .ready),
                CoreMapNode(id: "b", symbol: "server.rack", title: "home", detail: "Connected", state: .done),
                CoreMapNode(id: "c", symbol: "cpu", title: "Machine", detail: "Waiting…", state: .waiting),
            ])
        }
        GSpec(
            "CoreArtTile, CoreArtStop, CoreArtSlot, CoreArtCard, CoreLinkLine",
            "Parts of a picture, with coreFloat and coreRipple."
        ) {
            HStack(alignment: .top, spacing: Space.s2) {
                CoreArtStop("This Mac") { CoreArtTile("desktopcomputer") }
                CoreLinkLine(on: true).frame(width: 50, height: 64)
                CoreArtStop("home") { CoreArtTile("server.rack", tone: .positive, badge: "checkmark") }
                CoreLinkLine(on: false, busy: true).frame(width: 50, height: 64)
                CoreArtStop("Your first machine", quiet: true) { CoreArtSlot() }
                CoreArtCard(symbol: "link", title: "Pairing link", detail: "ABCD-1234").coreFloat()
            }
            .padding(Space.s4)
        }
        GSpec("CoreSensorTile, CorePasswordField", "A lock screen's parts: the sensor listens, refuses, accepts.") {
            HStack(alignment: .center, spacing: Space.s8) {
                ForEach([CoreSensorState.listening, .refused, .accepted], id: \.self) { state in
                    GVariant("\(state)") {
                        CoreSensorTile(state, size: 88) { Image(systemName: "touchid").coreFont(size: 40) }
                    }
                }
                GVariant("password") { GalleryPassword() }
            }
            .padding(Space.s6)
        }
        GSpec("CoreHostArt", "Where something runs: servers, a computer, containers.") {
            HStack(alignment: .bottom, spacing: Space.s6) {
                CoreHostArt(.servers)
                CoreHostArt(.computer { Image(systemName: "a.square").resizable().scaledToFit() })
                CoreHostArt(.containers)
            }
            .padding(Space.s4)
        }
        GSpec("CoreTerminalArt", "A terminal in a picture: its lines appear one by one.") {
            CoreTerminalArt([
                .init("$ ainkrad-core pair"), .init("ABCD-1234", tone: .neutral), .init("✓ Ready", tone: .positive),
            ])
        }
        GSpec("CoreChip", "A neutral label: a fact, never a state.") {
            HStack(spacing: Space.s3) {
                CoreChip("Cloud")
                CoreChip("Needs a look", symbol: "exclamationmark.triangle")
                CoreChip("2\u{00A0}ms")
            }
        }
        GSpec("AppStatChip", "A footer count with its glyph.") {
            HStack(spacing: Space.s3) {
                AppStatChip("checkmark", "12 done", .green)
                AppStatChip("hand.raised", "3 waiting", .amber)
                AppStatChip("xmark", "1 failed", .red)
                AppStatChip("clock", "4 queued", .slate)
            }
        }
        GSpec("IconTile", "A glyph in its hue on a flat well: a subject's mark beside its title.") {
            HStack(alignment: .bottom, spacing: Space.s4) {
                ForEach(
                    Hue.allCases, id: \.self
                ) { hue in
                    GVariant("\(hue)") { IconTile("server.rack", hue: hue) }
                }
                GVariant("24") { IconTile("terminal", hue: .accent, size: 24) }
                GVariant("48") { IconTile("terminal", hue: .accent, size: 48) }
            }
        }
    }

    static let sampleLabels: [Tone: String] = [
        .positive: "Running", .accent: "In review", .caution: "Needs you", .critical: "Failed", .neutral: "Queued",
    ]

    // MARK: Feedback

    @ViewBuilder var feedback: some View {
        GSpec("CoreNotice", "A message inside content, in its tone, with an optional action.") {
            VStack(spacing: Space.s2) {
                CoreNotice(symbol: "info.circle", title: "Quiet", text: "Something worth knowing.", tone: .neutral)
                CoreNotice(
                    symbol: "checkmark.circle", title: "Running", text: "Two sessions are working.", tone: .positive)
                CoreNotice(symbol: "info.circle", title: "Done", text: "The import finished.", tone: .accent)
                CoreNotice(symbol: "hand.raised", title: "Needs you", text: "An approval waits.", tone: .caution) {
                    Button("Review") {}.buttonStyle(CoreButtonStyle(.secondary, size: .small))
                }
                CoreNotice(
                    symbol: "exclamationmark.triangle", title: "Failed", text: "The runner stopped.", tone: .critical
                ) {
                    Button("Retry") {}.buttonStyle(CoreButtonStyle(.secondary, size: .small))
                }
            }
        }
        GSpec("ConnectionBanner", "The link to the Core, across the top of a pane.") {
            VStack(spacing: Space.s2) {
                ConnectionBanner(.offline, retry: {})
                ConnectionBanner(.reconnecting)
                ConnectionBanner(.loading)
                ConnectionBanner(.error("The request timed out. Check the server and try again."), retry: {})
            }
        }
        GSpec("LinkBanner", "What the link is doing right now.") {
            VStack(spacing: Space.s2) {
                LinkBanner(.resuming(since: nil), retry: {})
                LinkBanner(.rateLimited(until: nil))
                LinkBanner(.renewing)
                LinkBanner(.restarted, dismiss: {})
            }
        }
        GSpec("CoreToast", "A short message at the top of the window, often with Undo.") {
            VStack(alignment: .leading, spacing: Space.s2) {
                CoreToast(ToastItem("Session closed", action: .undo {}))
                CoreToast(ToastItem("Settings saved", kind: .info))
                CoreToast(ToastItem("Backup is two days old", kind: .warn))
                CoreToast(ToastItem("Could not reach the runner", kind: .error, action: .custom("Retry") {}))
                Button("Show a live toast") { toast = ToastItem("Terminal moved", action: .undo {}) }
                    .buttonStyle(CoreButtonStyle(.secondary))
            }
        }
        GSpec("CoreBusyBar", "Something is happening; no promise of how long. The one working bar: give it a width.") {
            HStack(spacing: Space.s5) {
                GVariant("Wide") { CoreBusyBar().frame(width: Space.s8 * 7) }
                GVariant("Short") { CoreBusyBar().frame(width: Space.s8 + Space.s6) }
            }
        }
        GSpec("CoreSkeleton", "The shape of content that is still loading.") {
            HStack(spacing: Space.s3) {
                CoreSkeleton().frame(width: 160, height: 28)
                CoreSkeleton(coreShape(Radius.cardMac)).frame(width: 120, height: 48)
            }
        }
        GSpec("CoreStateCard", "An empty, done or failed state: what happened and the one next step.") {
            CoreStateCard(
                symbol: "tray", title: "Nothing here yet", line: "Sessions you start show up here.",
                secondary: CoreAction("Learn more") {}, primary: CoreAction("New session") {})
        }
    }

    // MARK: Data

    static let cardWidth: CGFloat = 240
    static let artWidth: CGFloat = 200
    static let artHeight: CGFloat = 76

    @ViewBuilder var data: some View {
        GSpec("CoreMeter", "Progress toward a real limit. Never decoration.") {
            VStack(alignment: .leading, spacing: Space.s3) {
                GVariant("30%") { CoreMeter(0.3, label: "Used").frame(width: Space.s8 * 8) }
                GVariant("77%") { CoreMeter(0.77, label: "Used").frame(width: Space.s8 * 8) }
                GVariant("Low: near the limit") { CoreMeter(0.95, low: true, label: "Used").frame(width: Space.s8 * 8) }
                GVariant("Tall") { CoreMeter(0.5, height: Space.s2, label: "Used").frame(width: Space.s8 * 8) }
            }
        }
        GSpec("CoreSpark", "A small trend in a row.") {
            HStack(spacing: Space.s5) {
                GVariant("accent") { CoreSpark([3, 5, 2, 7, 4, 6, 8]).frame(width: 120, height: 28) }
                GVariant("caution") {
                    CoreSpark([3, 5, 2, 7, 9, 10, 12], tone: .caution).frame(width: 120, height: 28)
                }
                GVariant("critical") {
                    CoreSpark([8, 6, 9, 3, 2, 1, 0], tone: .critical).frame(width: 120, height: 28)
                }
            }
        }
        GSpec("LanguageBar, Sparkline", "What a project is written in, and its commits per week, each with words.") {
            HStack(alignment: .bottom, spacing: Space.s5) {
                GVariant("three languages") {
                    LanguageBar([
                        .init("Go", 0.41), .init("TypeScript", 0.39), .init("CSS", 0.11), .init("Shell", 0.09),
                    ])
                    .frame(width: Self.cardWidth)
                }
                GVariant("no code yet") { LanguageBar([]).frame(width: Self.cardWidth) }
                GVariant("commits") {
                    Sparkline(weekly: [3, 5, 2, 7, 4, 6, 8, 5, 9, 12, 10, 14], caption: "45 commits this month")
                }
                GVariant("quiet") { Sparkline(weekly: Array(repeating: 0, count: 12), caption: "0 commits this month") }
            }
        }
        GSpec(
            "ProjectArt", "A project's identity: hue and shape from its id. Drifts slowly; still under Reduce Motion."
        ) {
            HStack(spacing: Space.s3) {
                ForEach(["northwind", "lanterna", "tidepool", "quill", "harbor", "ledger"], id: \.self) { id in
                    GVariant(ProjectIdentity(id: id).family.rawValue) {
                        ProjectArt(id: id).frame(width: Self.artWidth, height: Self.artHeight)
                            .clipShape(coreShape(Radius.cardMac))
                    }
                }
                GVariant("mark") {
                    ProjectArt(id: "ledger", drifts: false).frame(
                        width: Space.s8 + Space.s2, height: Space.s8 + Space.s2
                    )
                    .clipShape(coreShape(Radius.control))
                }
            }
        }
    }
}
/// The gallery's password field: holds its own text.
private struct GalleryPassword: View {
    @State private var text = ""
    @State private var refusals = 0
    var body: some View {
        CorePasswordField("Password", text: $text, refusals: refusals) {
            text = ""
            refusals += 1
        }
    }
}
#endif
