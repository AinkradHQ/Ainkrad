// swift-tools-version: 6.0
// AinkradEditor: Lore's live-preview Markdown editor (AppKit text view in SwiftUI). Colours and fonts come from
// AinkradUI; the note store and links come from the app through closures.
import PackageDescription

let package = Package(
    name: "AinkradEditor",
    platforms: [.macOS(.v14)],
    products: [.library(name: "AinkradEditor", targets: ["AinkradEditor"])],
    dependencies: [.package(path: "../ui")],
    targets: [
        .target(
            name: "AinkradEditor",
            dependencies: [.product(name: "AinkradUI", package: "ui")],
            swiftSettings: [.swiftLanguageMode(.v6)]
        ),
        .testTarget(name: "AinkradEditorTests", dependencies: ["AinkradEditor"]),
    ]
)
