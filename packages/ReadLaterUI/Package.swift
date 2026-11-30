// swift-tools-version: 6.0
import PackageDescription

// The SwiftUI views live in Views/ and the generated colour tokens import
// SwiftUI. Leave both out where SwiftUI does not exist, so the pure logic and
// its tests still compile. One manifest gate; no per-file canImport wrappers.
#if canImport(SwiftUI)
let uiExcludedSources: [String] = []
#else
let uiExcludedSources = ["Generated", "Views"]
#endif

let package = Package(
    name: "ReadLaterUI",
    platforms: [.iOS(.v17), .macOS(.v14)],
    products: [
        .library(name: "ReadLaterUI", targets: ["ReadLaterUI"])
    ],
    dependencies: [
        .package(url: "https://github.com/apple/swift-crypto.git", from: "3.0.0"),
        .package(path: "../ReadLaterCore"),
        // The stage probe times a stored document, so the test target needs
        // the store. The UI target itself does not depend on it.
        .package(path: "../ReadLaterStore"),
    ],
    targets: [
        .target(
            name: "ReadLaterUI",
            dependencies: [
                "ReadLaterCore",
                .product(
                    name: "Crypto",
                    package: "swift-crypto",
                    condition: .when(platforms: [.linux])
                ),
            ],
            exclude: uiExcludedSources
        ),
        .testTarget(
            name: "ReadLaterUITests",
            dependencies: ["ReadLaterUI", "ReadLaterCore", "ReadLaterStore"]
        )
    ]
)
