// swift-tools-version: 6.0
// AinkradUI: the design system every Ainkrad app uses. `Tokens.swift` is generated: `make tokens`.
import PackageDescription

let package = Package(
    name: "AinkradUI",
    defaultLocalization: "en",
    platforms: [.macOS(.v14), .iOS(.v17)],
    products: [.library(name: "AinkradUI", targets: ["AinkradUI"])],
    targets: [
        .target(
            name: "AinkradUI",
            exclude: ["Marks/README.md"],
            resources: [.process("Resources")],
            swiftSettings: [.swiftLanguageMode(.v6)]
        ),
        .testTarget(name: "AinkradUITests", dependencies: ["AinkradUI"]),
    ]
)
