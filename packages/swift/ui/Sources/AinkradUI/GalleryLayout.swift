#if DEBUG
import SwiftUI

extension AinkradGallery {
    // MARK: Surfaces

    @ViewBuilder var surfaces: some View {
        GSpec("coreWell", "A card inside content: a plain well, lit when active. No edge.") {
            HStack(spacing: Space.s3) {
                GVariant("Rest") { Text("A card").padding(Space.s4).frame(width: 160, alignment: .leading).coreWell() }
                GVariant("Active") {
                    Text("A card").padding(Space.s4).frame(width: 160, alignment: .leading).coreWell(active: true)
                }
            }
        }
        GSpec("coreFrame", "The frame of outer surfaces only: panes, dialogs, pop-ups, menus. Holds the Look.") {
            HStack(spacing: Space.s4) {
                GVariant("Pane") {
                    Text("Pane content").padding(Space.s5).frame(width: 220, height: 100, alignment: .topLeading)
                        .coreFrame()
                }
                GVariant("Menu, card radius") {
                    Text("Menu or card").padding(Space.s4).frame(width: 220, height: 100, alignment: .topLeading)
                        .coreFrame(radius: Radius.cardMac)
                }
            }
        }
        GSpec("coreGlass, corePanel", "A clear glass control, and a material panel for content.") {
            HStack(spacing: Space.s4) {
                Label("Glass control", systemImage: "sparkles").padding(Space.s3).coreGlass()
                Text("Material panel. Content lives here.").corePanel()
            }
        }
        GSpec("CorePaneChrome", "An app's pane: the frame holding its content; title and actions live in its tab.") {
            CorePaneChrome(title: "Terminals", sub: "linux-01") {
                Text("Pane content").padding(Space.s4).frame(maxWidth: .infinity, alignment: .leading)
            }
            .frame(height: 180)
        }
        GSpec("CoreSheet", "A short form over the pane, with its footer.") {
            CoreSheet("Rename runner") {
                CoreTextField("Name", placeholder: "Runner name", text: $fieldText)
            } footer: {
                CoreDialogFooter(
                    cancel: CoreAction("Cancel", key: .cancel) {}, primary: CoreAction("Save", key: .primary) {})
            }
            .frame(maxWidth: Space.s8 * 14)
        }
        GSpec("CoreConfirmDialog", "Are you sure: one question, its answer, the way back.") {
            HStack(alignment: .top, spacing: Space.s4) {
                CoreConfirmDialog(
                    "Close this session?", message: "The AI session stops and its work is kept.", confirmTitle: "Close",
                    onConfirm: {}, onCancel: {}
                )
                .clipShape(coreShape(Radius.pane))
                CoreConfirmDialog(
                    "Delete this terminal?", message: "This cannot be undone from here.", confirmTitle: "Delete",
                    destructive: true, onConfirm: {}, onCancel: {}
                )
                .clipShape(coreShape(Radius.pane))
            }
            HStack(spacing: Space.s3) {
                Button("Open live") { confirm = true }.buttonStyle(CoreButtonStyle(.secondary))
                Button("Open destructive") { destructive = true }.buttonStyle(CoreButtonStyle(.secondary))
            }
        }
        GSpec("ConfirmCard", "A decision with several answers, each on a number key.") {
            ConfirmCard(
                title: "Where should this go?", message: "Two rooms could hold it.", symbol: "tray.2",
                choices: [
                    ConfirmChoice("Acme Shop", symbol: "folder"), ConfirmChoice("Personal", symbol: "folder"),
                    ConfirmChoice("Drop it", symbol: "trash", destructive: true),
                ], cancel: {}
            )
            .frame(maxWidth: Space.s8 * 17)
        }
        GSpec("ModalCard, ModalHeader", "A modal's card with its header and choices.") {
            VStack(alignment: .leading, spacing: Space.s3) {
                ModalHeader("Add a device", symbol: "plus.rectangle.on.rectangle", close: {})
                ModalCard(
                    title: "Sign out of this Core?", message: "This Mac forgets its keys.",
                    note: "You can pair again later.",
                    symbol: "rectangle.portrait.and.arrow.right", hue: GlassInk.red,
                    choices: [
                        (ConfirmChoice("Cancel", symbol: "xmark"), false),
                        (
                            ConfirmChoice("Sign out", symbol: "rectangle.portrait.and.arrow.right", destructive: true),
                            true
                        ),
                    ]
                )
                .frame(maxWidth: Space.s8 * 17)
            }
        }
        GSpec("CoreDialogPanel, CoreDialogFooter", "A titled panel, and the footer every dialog shares.") {
            VStack(alignment: .leading, spacing: Space.s3) {
                CoreDialogPanel("Panel title") { Text("Panel content").foregroundStyle(GlassInk.secondary) }
                CoreDialogFooter(
                    cancel: CoreAction("Cancel", key: .cancel) {}, primary: CoreAction("Delete", key: .command) {},
                    alternate: CoreAction("Keep a copy") {}, danger: true)
                CoreDialogFooter(cancel: CoreAction("Cancel") {}, primary: CoreAction("Saving") {}, busy: true)
            }
        }
    }

    // MARK: Navigation

    @ViewBuilder var navigation: some View {
        GSpec("AppHeader", "A pane's header: filters at the left, actions at the right.") {
            AppHeader {
                AppFilterTile(title: "Overview", count: -1, on: true, key: "⌘1") {}
                AppFilterTile(title: "Inbox", count: 10, on: false, key: "⌘2") {}
            } actions: {
                AppActionTile(title: "Sync now", symbol: "arrow.triangle.2.circlepath", key: "⌘R", hue: GlassInk.slate)
                {}
                AppActionTile(title: "New room", symbol: "plus", key: "⌘N", hue: GlassInk.blue, prominent: true) {}
            }
        }
        GSpec("StepTrack, CoreStepper", "Where a flow is: done, current, still to come.") {
            VStack(alignment: .leading, spacing: Space.s3) {
                StepTrack(["Sources", "Collect", "Review", "Import", "Done"], at: 2)
                CoreStepper(["Provider", "Key", "Name", "Where it goes"], at: 2, showsCount: true)
                    .frame(maxWidth: Space.s8 * 15)
            }
        }
        GSpec("GlassSection, SectionAction", "A titled settings card: icon, title, one line, an action, then content.")
        {
            GlassSection("Wallpaper", sub: "Behind every window.", symbol: "photo", hue: GlassInk.blue) {
                SectionAction("See all", symbol: "chevron.down") {}
            } content: {
                Text("Section content").foregroundStyle(GlassInk.secondary)
            }
            GlassSection("Danger zone", sub: "Cannot be undone.", symbol: "trash", hue: GlassInk.red, index: 1) {
                SectionAction("Forget", symbol: "trash", danger: true) {}
            } content: {
                EmptyView()
            }
        }
        GSpec("SettingRow, InfoRow", "A setting with its control, and a fact with its value.") {
            VStack(spacing: Space.s2) {
                SettingRow("Notify me", symbol: "bell") { CoreSwitch(isOn: $switchOn) }
                InfoRow("server.rack", "Runner", "linux-01")
                InfoRow("number", "Fingerprint", "SHA256:9f2c…", mono: true)
            }
            .frame(maxWidth: Space.s8 * 15)
        }
        GSpec("CoreRow", "A row in a list: icon, title, line, trailing state.") {
            VStack(spacing: Space.s2) {
                CoreRow(
                    "Rest", subtitle: "Leading icon, title, subtitle, trailing state", symbol: "terminal", action: {}
                ) {
                    StateBadge("Running", tone: .run)
                }
                CoreRow("Hover", subtitle: "Pointer over the row", symbol: "terminal", action: {}) {
                    StateBadge("Queued", tone: .queue)
                }
                .environment(\.coreForcedInteraction, .hover)
                CoreRow("Selected", subtitle: "The current row", symbol: "terminal", selected: true, action: {}) {
                    StateBadge("In review", tone: .done)
                }
                CoreRow("Disabled", subtitle: "Not available", symbol: "terminal", action: {}) {
                    StateBadge("Exited", tone: .queue)
                }
                .disabled(true)
            }
            .frame(maxWidth: Space.s8 * 17)
        }
    }
}
#endif
