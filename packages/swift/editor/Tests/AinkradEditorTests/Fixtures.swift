import AppKit
import Foundation

@testable import AinkradEditor

/// The mockup's made-up notes (`Designs/rebuild/lore/js/data.js`): a fictional Harbor project.
@MainActor
enum Fixtures {
    static let release = """
        # Release 2.4 checklist
        Harbor 2.4 ships on **Monday 21 Dec**. Follow [[Harbor deploy]] step by step; this note only lists what is \
        different this time.

        ## Before the window
        - [x] Release notes merged into `main`
        - [x] Staging green for 30 minutes
        - [ ] Tell the ops channel the window
        - [ ] Check [[Rollback runbook]] still matches the new schema

        ## What is new
        - The queue worker moves to its own host
        - Postgres 16, with the migration below

        ```sh
        harbor migrate --env prod --plan
        harbor deploy --env prod --tag v2.4.0
        ```

        > If p95 latency stays above 400 ms for five minutes, stop and roll back.

        ## Who does what
        | Step | Who | When |
        | Migration plan | Mira | 09:00 |
        | Deploy | Jonas | 09:30 |
        | Watch the dashboards | Ana | until 18:00 |

        ---

        ![p95 latency during the 2.3 release](\(chart))

        ## Open questions
        Who watches the dashboards after 18:00? Ask at the [[2026-12-17 Harbor standup]]. The numbers go in \
        [[Load test results]].
        """

    static let queueWorker = """
        # Queue worker split
        Why the worker moves to its own host, and what it costs.

        ## Rollout plan
        - Copy the worker config
        - Start it beside the old one
        Rollout follows [[har

        ## Cost
        The new host is **€38 a month**; the old box keeps serving the API.
        """

    static let notes: [LoreLinkCandidate] = [
        .init(id: "dep", title: "Harbor deploy", folder: "Harbor"),
        .init(id: "su", title: "2026-12-17 Harbor standup", folder: "Meetings"),
        .init(id: "oc", title: "On-call handbook", folder: "Harbor"),
        .init(id: "rel", title: "Release 2.4 checklist", folder: "Harbor"),
        .init(id: "rb", title: "Rollback runbook", folder: "Harbor"),
        .init(id: "soup", title: "Lentil soup", folder: "Recipes"),
    ]

    static let links = LoreEditorLinks(
        candidates: { _ in notes }, exists: { title in notes.contains { $0.title == title } }, open: { _ in },
        create: { _ in }, folder: "Harbor")

    /// The mockup's p95 chart, drawn as a PNG in a data URL ("an image from a URL").
    static let chart: String = {
        let size = NSSize(width: 680, height: 200)
        let image = NSImage(size: size, flipped: true) { _ in
            NSColor(srgbRed: 0.08, green: 0.09, blue: 0.13, alpha: 1).setFill()
            NSBezierPath(rect: NSRect(origin: .zero, size: size)).fill()
            NSColor(srgbRed: 0.16, green: 0.19, blue: 0.23, alpha: 1).setStroke()
            for y in [40.0, 90, 140] {
                let p = NSBezierPath()
                p.move(to: NSPoint(x: 40, y: y))
                p.line(to: NSPoint(x: 660, y: y))
                p.stroke()
            }
            let curve = NSBezierPath()
            curve.move(to: NSPoint(x: 40, y: 150))
            curve.curve(
                to: NSPoint(x: 200, y: 135), controlPoint1: NSPoint(x: 120, y: 148),
                controlPoint2: NSPoint(x: 160, y: 140))
            curve.curve(
                to: NSPoint(x: 320, y: 70), controlPoint1: NSPoint(x: 240, y: 130),
                controlPoint2: NSPoint(x: 280, y: 60))
            curve.curve(
                to: NSPoint(x: 460, y: 138), controlPoint1: NSPoint(x: 360, y: 80),
                controlPoint2: NSPoint(x: 400, y: 140))
            curve.curve(
                to: NSPoint(x: 660, y: 128), controlPoint1: NSPoint(x: 520, y: 136),
                controlPoint2: NSPoint(x: 600, y: 132))
            curve.lineWidth = 2.5
            NSColor(srgbRed: 0.56, green: 0.77, blue: 1, alpha: 1).setStroke()
            curve.stroke()
            let dash = NSBezierPath()
            dash.move(to: NSPoint(x: 40, y: 90))
            dash.line(to: NSPoint(x: 660, y: 90))
            dash.setLineDash([6, 6], count: 2, phase: 0)
            dash.lineWidth = 1.5
            NSColor(srgbRed: 1, green: 0.7, blue: 0.3, alpha: 1).setStroke()
            dash.stroke()
            let label: [NSAttributedString.Key: Any] = [
                .font: NSFont.systemFont(ofSize: 12), .foregroundColor: NSColor(white: 0.55, alpha: 1),
            ]
            ("400 ms" as NSString).draw(at: NSPoint(x: 44, y: 70), withAttributes: label)
            ("09:30" as NSString).draw(at: NSPoint(x: 44, y: 172), withAttributes: label)
            ("10:15" as NSString).draw(at: NSPoint(x: 320, y: 172), withAttributes: label)
            ("11:00" as NSString).draw(at: NSPoint(x: 610, y: 172), withAttributes: label)
            return true
        }
        let tiff = image.tiffRepresentation ?? Data()
        let png = NSBitmapImageRep(data: tiff)?.representation(using: .png, properties: [:]) ?? Data()
        return "data:image/png;base64," + png.base64EncodedString()
    }()
}
