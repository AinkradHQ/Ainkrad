import AppKit
import SwiftUI
import Testing

@testable import AinkradUI

/// ⌘V while writing in a prompt box asks the box's owner first, so a copied image can be attached.
@MainActor
struct PromptBoxPasteTests {
    private final class Asked { var times = 0 }

    /// The catcher behind a text editor, as a prompt box holds it, in a window off the screen with the cursor in the
    /// text. `writing` is whether the box has the cursor, as SwiftUI tells it; `takes` is what its owner answers.
    private func window(writing: Bool = true, takes: Bool, asked: Asked) throws -> NSWindow {
        let paste = {
            asked.times += 1
            return takes
        }
        let box = TextEditor(text: .constant(""))
            .background { PasteCatcher(writing: writing, paste: paste) }
            .frame(width: 400, height: 100)
        let window = NSWindow(
            contentRect: CGRect(x: -4000, y: -4000, width: 400, height: 100), styleMask: [.titled],
            backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        let host = NSHostingView(rootView: box)
        window.contentView = host
        host.layoutSubtreeIfNeeded()
        window.makeFirstResponder(try #require(textView(in: host) as NSTextView?))
        return window
    }

    private func textView(in view: NSView) -> NSTextView? {
        (view as? NSTextView) ?? view.subviews.lazy.compactMap(textView).first
    }

    /// A key down of the V key (code 9) typing `characters`, or of another key.
    private func key(
        _ characters: String, _ flags: NSEvent.ModifierFlags, code: UInt16 = 9, held: Bool = false, in window: NSWindow
    ) throws -> NSEvent {
        try #require(
            NSEvent.keyEvent(
                with: .keyDown, location: .zero, modifierFlags: flags, timestamp: 0, windowNumber: window.windowNumber,
                context: nil, characters: characters, charactersIgnoringModifiers: characters, isARepeat: held,
                keyCode: code))
    }

    @Test func commandVAsksTheOwnerAndStopsThereWhenItTookWhatWasCopied() throws {
        let asked = Asked()
        let window = try window(takes: true, asked: asked)
        defer { window.close() }
        #expect(window.performKeyEquivalent(with: try key("v", .command, in: window)))
        #expect(asked.times == 1)
        // An input source that types no Latin letter on the V key (Arabic types "ر") pastes by the key.
        #expect(window.performKeyEquivalent(with: try key("ر", .command, in: window)))
        #expect(asked.times == 2)
    }

    @Test func textIsLeftToTheTextAndOtherKeysAreNotAsked() throws {
        let asked = Asked()
        let window = try window(takes: false, asked: asked)
        defer { window.close() }
        // The owner has no use for what was copied: the key goes on to the menu's Paste.
        #expect(!window.performKeyEquivalent(with: try key("v", .command, in: window)))
        #expect(asked.times == 1)
        // ⇧⌘V, ⌘C, a held ⌘V and the V key where it types another Latin letter are not a paste.
        _ = window.performKeyEquivalent(with: try key("v", [.command, .shift], in: window))
        _ = window.performKeyEquivalent(with: try key("c", .command, code: 8, in: window))
        _ = window.performKeyEquivalent(with: try key("v", .command, held: true, in: window))
        _ = window.performKeyEquivalent(with: try key("k", .command, in: window))
        #expect(asked.times == 1)
    }

    @Test func aBoxThatIsNotBeingWrittenInIsNotAsked() throws {
        let asked = Asked()
        // Another field has the cursor, as far as the box knows: another screen under this one.
        let elsewhere = try window(writing: false, takes: true, asked: asked)
        defer { elsewhere.close() }
        #expect(!elsewhere.performKeyEquivalent(with: try key("v", .command, in: elsewhere)))
        // The cursor is in no text at all.
        let nowhere = try window(takes: true, asked: asked)
        defer { nowhere.close() }
        nowhere.makeFirstResponder(nil)
        #expect(!nowhere.performKeyEquivalent(with: try key("v", .command, in: nowhere)))
        #expect(asked.times == 0)
    }
}
