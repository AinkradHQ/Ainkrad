#if os(macOS)
import AppKit

/// The system clipboard.
public enum CoreClipboard {
    /// Puts `text` on the clipboard, in place of what was there.
    @MainActor public static func copy(_ text: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }
}
#endif
