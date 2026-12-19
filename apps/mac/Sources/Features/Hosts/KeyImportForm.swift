import AinkradUI
import AppKit
import SwiftUI

/// Import Key's fields, in Keys and on Add or Edit Host's Import Key page: drop a key file or choose one (~/.ssh,
/// hidden files shown), or paste it instead; what the key says about itself (type, fingerprint, comment, read here,
/// never guessed) in one well before it is saved; and the name it is saved under. A key with a passphrase is stored as
/// is. The owner keeps the draft and its buttons, and drops the draft when it closes: the key text is never logged or
/// put in undo words.
struct KeyImportForm: View {
    @Binding var draft: KeyImportDraft
    @Environment(HostsModel.self) private var model

    var body: some View {
        VStack(alignment: .leading, spacing: Space.s3) {
            if draft.pasting {
                paste
                if let preview = draft.key?.preview { about(preview).padding(Space.s3).background(well) }
            } else if draft.file != nil {
                VStack(alignment: .leading, spacing: Space.s2) {
                    chosen
                    if let preview = draft.key?.preview { about(preview) }
                }
                .padding(Space.s3)
                .background(well)
            } else {
                dropZone
            }
            CoreTextField(
                "Key name", placeholder: "laptop-ed25519",
                text: Binding(get: { draft.name }, set: { name in draft.type(name) }), error: model.keyNameProblem
            )
            .onChange(of: draft.name) { model.keyNameProblem = nil }
        }
    }

    /// The key as one unit, apart from what is around it.
    private var well: some View { coreShape(Radius.cardMac).fill(GlassInk.well) }

    private var dropZone: some View {
        VStack(alignment: .leading, spacing: Space.s2) {
            CoreDropZone(
                symbol: "key", title: "Drop a key file here, or", targeted: $draft.targeted, choose: choose,
                drop: { urls in draft.drop(urls) })
            if let problem = draft.problem {
                CoreNotice(symbol: "exclamationmark.triangle", title: problem.words, tone: .caution)
            }
            Button("Paste instead") { draft.pasting = true }.buttonStyle(CoreButtonStyle(.plain, size: .small))
        }
    }

    /// The file chosen or dropped, with another one a click away.
    private var chosen: some View {
        HStack(spacing: Space.s3) {
            IconTile("key", hue: .slate)
            Text(draft.fileName).coreFont(size: MacTextSize.body, weight: .semibold).lineLimit(1)
                .truncationMode(.middle)
            Spacer(minLength: Space.s2)
            Button("Choose Another…") { choose() }.buttonStyle(CoreButtonStyle(.secondary, size: .small))
        }
    }

    private var paste: some View {
        VStack(alignment: .leading, spacing: Space.s2) {
            CoreTextArea(
                "Private key", placeholder: KeyFile.header,
                text: Binding(get: { draft.pasted }, set: { text in draft.paste(text) }), design: .monospaced,
                autocorrects: false)
            if let problem = draft.pasteProblem {
                CoreNotice(symbol: "exclamationmark.triangle", title: problem.words, tone: .caution)
            }
            Button("Choose a file instead") {
                draft.pasting = false
                draft.pasted = ""
            }
            .buttonStyle(CoreButtonStyle(.plain, size: .small))
        }
    }

    /// What the key says about itself; a passphrase is said in words, never asked for.
    private func about(_ preview: KeyPreview) -> some View {
        VStack(alignment: .leading, spacing: Space.half) {
            InfoRow("Type", preview.type)
            InfoRow("Fingerprint", preview.fingerprint)
            InfoRow("Comment", preview.encrypted ? "Inside the passphrase" : (preview.comment ?? "None"))
            if preview.encrypted {
                Text(
                    "This key has a passphrase. Ainkrad stores it as is, and ssh asks for the passphrase in the terminal when you connect."
                )
                .coreFont(size: MacTextSize.meta).foregroundStyle(GlassInk.tertiary)
                .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    /// Choose File…: this Mac's ~/.ssh, hidden files shown, any file (keys rarely have an extension).
    private func choose() {
        let panel = NSOpenPanel()
        panel.directoryURL = FileManager.default.homeDirectoryForCurrentUser.appending(path: ".ssh")
        panel.showsHiddenFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.prompt = "Choose"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        draft.load(url)
    }
}
