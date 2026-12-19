import AinkradUI
import AppKit
import SwiftUI

/// Advanced: the `ainkrad` command (with the first release), logs and diagnostics, and resets (the mockup's
/// `advancedHTML`).
struct AdvancedSettings: View {
    @Environment(ShellModel.self) private var shell
    @Environment(SettingsModel.self) private var model
    @State private var forgetting = false
    /// The pointer is on Reset Window Layout: the strip picture shows what it would do.
    @State private var hoveringReset = false
    @State private var logged: [(time: String, text: String)] = []
    /// Reset Window Layout ran (until its Undo): the strip picture rests at its first places.
    @State private var layoutReset = false
    /// Copy Diagnostics just ran: the log picture says "No secrets" for `Motion.confirm`.
    @State private var copies = 0
    @State private var diagnosticsCopied = false
    @ObservedObject private var keys = ShortcutStore.shared

    var body: some View {
        VStack(spacing: Space.s4) {
            GlassSection("Command line", sub: "Ainkrad in Terminal", symbol: "terminal", hue: .accent, index: 0) {
                CorePreviewSplit {
                    CoreSettingLine(
                        "Install the ainkrad command",
                        sub: "Links it into /usr/local/bin. Comes with the first release."
                    ) {
                        Button("Install…") {
                            shell.toast = ToastItem("The ainkrad command comes with the first release", kind: .info)
                        }
                        .buttonStyle(CoreButtonStyle(.secondary))
                    }
                    CoreCommand("ainkrad status", layout: .scrolls).padding(.top, Space.s1)
                } preview: {
                    TerminalPreview(
                        lines: TerminalPreview.answer(
                            core: shell.coreName, link: shell.link.label, runners: model.stores.runners.records,
                            sessions: model.stores.sessions.records))
                }
            }
            .settingsCard("command")
            GlassSection("Logs and diagnostics", sub: "For a bug report", symbol: "doc.text", hue: .accent, index: 1) {
                CorePreviewSplit {
                    CoreSettingLine("Log folder") {
                        Text(verbatim: Diagnostics.logFolderShown).coreFont(
                            size: MacTextSize.detail, design: .monospaced)
                    } trailing: {
                        Button("Open Log Folder") { NSWorkspace.shared.open(Diagnostics.logFolder()) }
                            .buttonStyle(CoreButtonStyle(.secondary))
                    }
                    CoreSettingLine("Diagnostics", sub: "Versions and the Core address. No secrets.") {
                        Button("Copy Diagnostics") {
                            CoreClipboard.copy(Diagnostics.current(shell))
                            shell.toast = ToastItem("Copied: versions and Core address, no secrets")
                            copies += 1
                        }
                        .buttonStyle(CoreButtonStyle(.secondary))
                    }
                } preview: {
                    LogPreview(
                        lines: logged.isEmpty
                            ? LogPreview.lines(
                                runners: model.stores.runners.records, sessions: model.stores.sessions.records)
                            : logged,
                        copied: diagnosticsCopied)
                }
                // The newest lines of the app's own log, when it has any.
                .task { logged = await AppLog.shared.newest(4) }
                // A newer copy restarts the chip's time; leaving the page ends it.
                .task(id: copies) {
                    guard copies > 0 else { return }
                    diagnosticsCopied = true
                    try? await Task.sleep(for: .seconds(Motion.confirm))
                    if !Task.isCancelled { diagnosticsCopied = false }
                }
            }
            .settingsCard("logs")
            GlassSection("Reset", sub: "Start a part over", symbol: "arrow.counterclockwise", hue: .accent, index: 2) {
                CorePreviewSplit {
                    CoreSettingLine("Window layout", sub: "Where windows sit on the strip and their sizes") {
                        Button("Reset Window Layout", action: resetLayout).buttonStyle(CoreButtonStyle(.secondary))
                            .onHover { hoveringReset = $0 }
                    }
                    CoreSettingLine("Shortcuts", sub: "Every shortcut back to the one it came with") {
                        Button("Reset Shortcuts", action: resetShortcuts).buttonStyle(CoreButtonStyle(.secondary))
                            .disabled(!keys.anyChanged)
                    }
                    CoreSettingLine("This Core", sub: "Signs out and starts setup again. Nothing on Core is deleted.") {
                        Button("Forget This Core…") { forgetting = true }.buttonStyle(CoreButtonStyle(.quietDanger))
                            .disabled(!model.connected)
                    }
                } preview: {
                    ResetPreview(
                        settled: hoveringReset || layoutReset, keys: keys.combo(.newSession)?.display ?? "",
                        cut: forgetting)
                }
            }
            .settingsCard("reset")
        }
        .coreConfirm(
            "Forget this Core?", isPresented: $forgetting, message: "Ainkrad signs out and starts setup again.",
            confirmTitle: "Forget", destructive: true
        ) {
            Task { await model.thisMac.forget() }
        }
    }

    private func resetLayout() {
        let was = shell.strip
        shell.strip = was.reset()
        layoutReset = true
        let settled = $layoutReset
        shell.toast = ToastItem(
            "Reset the window layout",
            action: .undo { [weak shell] in
                shell?.strip = was
                settled.wrappedValue = false
            })
    }

    private func resetShortcuts() {
        let store = ShortcutStore.shared
        let was = store.changes
        store.resetAll()
        shell.toast = ToastItem("Reset every shortcut", action: .undo { store.restore(was) })
    }
}

/// What Copy Diagnostics puts on the clipboard: versions, the Core's address and name, the state of the link and
/// macOS. Never a token: what goes in is redacted on the way, whatever it holds.
enum Diagnostics {
    struct Facts: Sendable {
        var app: String
        var build: String
        var macOS: String
        var coreName: String?
        var coreVersion: String?
        var coreAddress: String?
        var link: String
    }

    static func text(_ facts: Facts) -> String {
        let lines = [
            "Ainkrad \(facts.app) (build \(facts.build))",
            "macOS \(facts.macOS)",
            "Core: \(facts.coreName ?? "none") \(facts.coreVersion.map { "(\($0))" } ?? "")",
            "Core address: \(facts.coreAddress ?? "none")",
            "Link: \(facts.link)",
        ]
        return redact(lines.map { $0.trimmingCharacters(in: .whitespaces) }.joined(separator: "\n"))
    }

    /// Takes out anything secret-shaped, as the app's log does.
    static func redact(_ text: String) -> String { AppLog.redact(text) }

    @MainActor static func current(_ shell: ShellModel) -> String {
        let os = ProcessInfo.processInfo.operatingSystemVersion
        return text(
            Facts(
                app: AppVersion.short, build: AppVersion.build,
                macOS: "\(os.majorVersion).\(os.minorVersion).\(os.patchVersion)",
                coreName: shell.coreName, coreVersion: shell.coreVersion, coreAddress: shell.coreAddress,
                link: shell.link.label))
    }

    static let logFolderShown = "~/Library/Logs/Ainkrad"

    /// Where the app's log is (`AppLog`), made when missing so Finder has something to open.
    static func logFolder() -> URL {
        try? FileManager.default.createDirectory(at: AppLog.folder, withIntermediateDirectories: true)
        return AppLog.folder
    }
}
