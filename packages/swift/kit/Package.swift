// swift-tools-version: 6.0
// AinkradKit: how every Ainkrad app talks to Core — endpoint, token, generated API client, event
// stream and the session timeline. No UI. The client is generated at build time from
// `contracts/openapi.yaml`; generated code is never committed.
import PackageDescription

let package = Package(
    name: "AinkradKit",
    platforms: [.macOS(.v14), .iOS(.v17)],
    products: [.library(name: "AinkradKit", targets: ["AinkradKit"])],
    dependencies: [
        .package(url: "https://github.com/apple/swift-http-types", from: "1.8.0"),
        .package(url: "https://github.com/apple/swift-openapi-generator", from: "1.14.4"),
        .package(url: "https://github.com/apple/swift-openapi-runtime", from: "1.13.4"),
        .package(url: "https://github.com/apple/swift-openapi-urlsession", from: "1.4.0"),
    ],
    targets: [
        .target(
            name: "AinkradKit",
            dependencies: [
                .product(name: "HTTPTypes", package: "swift-http-types"),
                .product(name: "OpenAPIRuntime", package: "swift-openapi-runtime"),
                .product(name: "OpenAPIURLSession", package: "swift-openapi-urlsession"),
            ],
            swiftSettings: [.swiftLanguageMode(.v6)],
            plugins: [.plugin(name: "OpenAPIGenerator", package: "swift-openapi-generator")]
        ),
        .testTarget(name: "AinkradKitTests", dependencies: ["AinkradKit"]),
    ]
)
