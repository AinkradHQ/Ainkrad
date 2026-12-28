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
        GSpec("coreGlass, corePanel", "A control on the Look's background, and the panel dialogs and pop-ups sit on.") {
            HStack(spacing: Space.s4) {
                Label("Glass control", systemImage: "sparkles").padding(Space.s3).coreGlass()
                Text("Panel. Content lives here.").corePanel()
            }
        }
        GSpec("CorePaneChrome", "An app's pane: the frame holding its content; title and actions live in its tab.") {
            CorePaneChrome(title: "Terminals", sub: "linux-01") {
                Text("Pane content").padding(Space.s4).frame(maxWidth: .infinity, alignment: .leading)
            }
            .frame(height: 180)
        }
        GSpec("CoreSheet", "A short form over the pane, with its footer.") {
            CoreSheet("Rename runner", symbol: "pencil") {
                CoreTextField("Name", placeholder: "Runner name", text: $fieldText)
            } footer: {
                CoreDialogFooter(
                    cancel: CoreAction("Cancel", key: .cancel) {}, primary: CoreAction("Save", key: .primary) {})
            }
            .frame(maxWidth: Space.s8 * 14)
        }
        GSpec("CoreFlow, CoreCheckMark", "Chips that wrap to the next line; the tick box of a row that is the control.")
        {
            HStack(alignment: .top, spacing: Space.s5) {
                CoreFlow {
                    ForEach(["orbit-studio/ledger-api", "orbit-studio/ledger-web", "kestrel-dev/fernweh"], id: \.self) {
                        CoreChip($0)
                    }
                }
                .frame(width: Space.s8 * 8)
                GVariant("off") { CoreCheckMark(on: false) }
                GVariant("on") { CoreCheckMark(on: true) }
            }
        }
        GSpec("coreConfirm", "Are you sure: one question, its answer, the way back.") {
            HStack(alignment: .top, spacing: Space.s4) {
                ConfirmCard(
                    title: "Close this session?", message: "The AI session stops and its work is kept.",
                    choices: [
                        ConfirmChoice("Cancel", symbol: "arrow.uturn.backward"),
                        ConfirmChoice("Close", symbol: "checkmark"),
                    ], cancel: {}
                )
                .clipShape(coreShape(Radius.pane))
                ConfirmCard(
                    title: "Delete this terminal?", message: "This cannot be undone from here.",
                    choices: [
                        ConfirmChoice("Cancel", symbol: "arrow.uturn.backward"),
                        ConfirmChoice("Delete", symbol: "trash", destructive: true),
                    ], cancel: {}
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
                    symbol: "rectangle.portrait.and.arrow.right", hue: .red,
                    choices: [
                        ConfirmChoice("Cancel", symbol: "xmark"),
                        ConfirmChoice(
                            "Sign out", symbol: "rectangle.portrait.and.arrow.right", destructive: true, primary: true),
                    ]
                )
                .frame(maxWidth: Space.s8 * 17)
            }
        }
        GSpec("CoreTwoPaneCard", "A dialog that explains while it asks: a picture on its stage, the content beside it.")
        {
            CoreTwoPaneCard(visualWidth: 220, minHeight: 200) {
                CoreArtTile("server.rack").coreFloat()
            } content: {
                VStack(alignment: .leading, spacing: Space.s3) {
                    Text("Connect to your Core").coreFont(size: MacTextSize.large, weight: .semibold)
                    Text("The content pane: a title, a short form, its buttons.").foregroundStyle(GlassInk.secondary)
                }
            }
            .frame(width: 560)
        }
        GSpec("CoreSuggestion, CoreSearching", "One thing to act on or wait for; a search in progress.") {
            VStack(spacing: Space.s2) {
                CoreSuggestion(
                    symbol: "doc.on.clipboard", title: "Use the link you copied", detail: "core.example:7420"
                ) {
                    Button("Connect") {}.buttonStyle(CoreButtonStyle(.prominent))
                }
                CoreSuggestion(
                    symbol: "cpu", title: "Waiting for the machine…", detail: "It shows here as soon as it joins.",
                    look: .waiting)
                CoreSuggestion(symbol: "checkmark", title: "build-box joined", detail: "2 agents ready", look: .done)
                CoreSearching("Looking for Cores on this network…")
            }
            .frame(maxWidth: Space.s8 * 14)
        }
        GSpec("CoreSheet, CoreDialogFooter", "The one modal, and the footer every modal shares.") {
            VStack(alignment: .leading, spacing: Space.s3) {
                CoreSheet("Modal title", symbol: "sparkles") {
                    Text("Modal content")
                } footer: {
                    EmptyView()
                }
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
                AppActionTile(title: "Sync now", symbol: "arrow.triangle.2.circlepath", key: "⌘R", hue: .slate) {}
                AppActionTile(title: "New room", symbol: "plus", key: "⌘N", hue: .accent, prominent: true) {}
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
            GlassSection("Wallpaper", sub: "Behind every window.", symbol: "photo", hue: .accent) {
                SectionAction("See all", symbol: "chevron.down") {}
            } content: {
                Text("Section content").foregroundStyle(GlassInk.secondary)
            }
            GlassSection("Danger zone", sub: "Cannot be undone.", symbol: "trash", hue: .red, index: 1) {
                SectionAction("Forget", symbol: "trash", danger: true) {}
            } content: {
                EmptyView()
            }
        }
        GSpec("SettingRow, InfoRow", "A setting with its control, and a fact with its value.") {
            VStack(spacing: Space.s2) {
                CoreSettingLine("Notify me", symbol: "bell") { CoreSwitch(isOn: $switchOn) }
                InfoRow("server.rack", "Runner", "linux-01")
                InfoRow("number", "Fingerprint", "SHA256:9f2c…", mono: true)
            }
            .frame(maxWidth: Space.s8 * 15)
        }
        GSpec("CoreRow", "A row in a list: icon, title, line, trailing state.") {
            VStack(spacing: Space.s2) {
                ForEach(galleryStates, id: \.self) { s in
                    CoreRow(
                        s.name, subtitle: "Leading icon, title, subtitle, trailing state", symbol: "terminal",
                        action: {}
                    ) {
                        StateBadge("Running", tone: .positive)
                    }
                    .environment(\.coreForcedInteraction, s.interaction)
                }
                CoreRow("Selected", subtitle: "The current row", symbol: "terminal", selected: true, action: {}) {
                    StateBadge("In review", tone: .accent)
                }
                CoreRow("Disabled", subtitle: "Not available", symbol: "terminal", action: {}) {
                    StateBadge("Exited", tone: .neutral)
                }
                .disabled(true)
            }
            .frame(maxWidth: Space.s8 * 17)
        }
    }
}
#endif
