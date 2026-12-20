import AppKit
import Testing
import WebKit

@testable import AinkradUI

@MainActor
struct EscapeTests {
    @Test func newestCloserGoesFirstAndOnlyOneRuns() {
        let esc = CoreEscape()
        var log: [String] = []
        esc.push {
            log.append("shell")
            return true
        }
        esc.push {
            log.append("dropdown")
            return true
        }
        #expect(esc.handle())
        #expect(log == ["dropdown"])
    }

    @Test func aCloserWithNothingToCloseLetsTheNextOneRun() {
        let esc = CoreEscape()
        var log: [String] = []
        esc.push {
            log.append("shell")
            return true
        }
        esc.push {
            log.append("empty")
            return false
        }
        #expect(esc.handle())
        #expect(log == ["empty", "shell"])
    }

    @Test func escInOneWindowNeverClosesAnotherWindowsCard() {
        let esc = CoreEscape()
        var log: [String] = []
        esc.push(
            {
                log.append("main")
                return true
            }, window: 1)
        #expect(!esc.handle(in: 2))
        #expect(esc.handle(in: 1))
        #expect(log == ["main"])
    }

    @Test func nothingHandledLeavesEscForThePane() {
        let esc = CoreEscape()
        esc.push { false }
        #expect(!esc.handle())
        #expect(!CoreEscape().handle())
    }

    @Test func removedCloserIsSkipped() {
        let esc = CoreEscape()
        var log: [String] = []
        esc.push {
            log.append("a")
            return true
        }
        let b = esc.push {
            log.append("b")
            return true
        }
        esc.remove(b)
        #expect(esc.handle())
        #expect(log == ["a"])
    }

    /// A web page is a text editor too: ⌘Z there is its undo, and its input method keeps Esc while composing.
    @Test func aWebPageIsATextEditorAndItsCompositionKeepsEsc() {
        #expect(CoreEscape.isTextEditor(WKWebView()))
        #expect(CoreEscape.isTextEditor(NSTextView()))
        #expect(!CoreEscape.isTextEditor(NSView()))
        #expect(!CoreEscape.isTextEditor(nil))
        let text = NSTextView()
        #expect(!CoreEscape.composing(text))
        text.setMarkedText(
            "にほん", selectedRange: NSRange(location: 3, length: 0),
            replacementRange: NSRange(location: NSNotFound, length: 0))
        #expect(CoreEscape.composing(text))
    }
}
