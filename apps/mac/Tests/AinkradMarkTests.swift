import SwiftUI
import Testing

@testable import AinkradMac

/// The mark is mirrored on its axis: each shaded half is its lit half flipped, and the whole sits centred in its box.
@Suite struct AinkradMarkTests {
    private func mirrored(_ rect: CGRect) -> CGRect {
        CGRect(x: 2 * MarkGeometry.axis - rect.maxX, y: rect.minY, width: rect.width, height: rect.height)
    }

    private func close(_ a: CGRect, _ b: CGRect) -> Bool {
        abs(a.minX - b.minX) < 0.75 && abs(a.maxX - b.maxX) < 0.75 && abs(a.minY - b.minY) < 0.75
            && abs(a.maxY - b.maxY) < 0.75
    }

    @Test func eachShadedHalfMirrorsItsLitHalf() {
        #expect(close(mirrored(MarkGeometry.leftFace.boundingRect), MarkGeometry.rightFace.boundingRect))
        #expect(close(mirrored(MarkGeometry.leftKeystone.boundingRect), MarkGeometry.rightKeystone.boundingRect))
    }

    @Test func theMarkIsCentredInItsBox() {
        let whole = MarkGeometry.leftFace.boundingRect.union(MarkGeometry.rightFace.boundingRect)
        #expect(abs(whole.midX - MarkGeometry.box.midX) < 0.5)
        #expect(MarkGeometry.box.contains(whole))
    }

    @Test func theCoreAndTheGapAreCutOut() {
        #expect(!MarkGeometry.leftKeystone.contains(CGPoint(x: 120, y: 168)), "the core")
        #expect(MarkGeometry.leftKeystone.contains(CGPoint(x: 100, y: 190)))
        #expect(!MarkGeometry.leftFace.contains(CGPoint(x: 96, y: 140)), "the gap beside the keystone")
        #expect(MarkGeometry.leftFace.contains(CGPoint(x: 60, y: 160)))
    }
}
