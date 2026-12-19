import AinkradUI
import AppKit
import SwiftUI

/// Import Key, in Keys and in Add or Edit Host's key picker: drop a key file or choose one (~/.ssh, hidden files
/// shown), or paste it instead; what the key says about itself (type, fingerprint, comment, read here, never guessed)
/// before it is saved; and the name it is saved under. A key with a passphrase is stored as is. The key text lives
/// only in this form: it is never logged or put in undo words, and goes when the form closes.
struct KeyImportForm: View {
    @Environment(HostsModel.self) private var model
    @State private var draft: KeyImportDraft
    @State private var busy = false
    /// The key Core made (nil: cancelled).
    let done: (SshKeyItem?) -> Void

    init(_ draft: KeyImportDraft = KeyImportDraft(), done: @escaping (SshKeyItem?) -> Void) {
        _draft = State(initialValue: draft)
        self.done = done
    }

    var body: some View {
        VStack(alignment: .leading, spacing: Space.s3) {
            if draft.pasting { paste } else if draft.file != nil { chosen } else { dropZone }
            if let preview = draft.key?.preview { about(preview) }
            CoreTextField(
                "Key name", placeholder: "laptop-ed25519",
                text: Binding(get: { draft.name }, set: { name in draft.type(name) }))
            HStack(spacing: Space.s2) {
                Spacer()
                Button("Cancel") { done(nil) }.buttonStyle(CoreButtonStyle(.secondary))
                Button("Import Key") { save() }
                    .buttonStyle(CoreButtonStyle(.prominent, busy: busy))
                    .disabled(!draft.ready || busy)
            }
        }
    }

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

    private func save() {
        guard let key = draft.key else { return }
        let name = draft.name.trimmingCharacters(in: .whitespaces)
        busy = true
        Task {
            let made = await model.importKey(named: name, privateKey: key.text)
            busy = false
            if let made { done(made) }
        }
    }
}
