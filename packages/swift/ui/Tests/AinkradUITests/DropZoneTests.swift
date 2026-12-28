import Foundation
import Testing

@testable import AinkradUI

@MainActor
struct DropZoneTests {
    /// A dropped file reaches the owner as its URL, once, on the main actor; a drop with no file hands nothing over.
    @Test func aDroppedFileArrivesAsItsURL() async {
        let file = URL(fileURLWithPath: "/tmp/id_ed25519")
        let got: [URL] = await withCheckedContinuation { done in
            CoreDropZone.urls(from: [NSItemProvider(object: file as NSURL)]) { done.resume(returning: $0) }
        }
        #expect(got == [file])
        var called = false
        CoreDropZone.urls(from: [NSItemProvider(object: "text" as NSString)]) { _ in called = true }
        await Task.yield()
        #expect(!called)
    }
}
