// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "ReadLaterUI",
    platforms: [.iOS(.v17), .macOS(.v14)],
    products: [
        .library(name: "ReadLaterUI", targets: ["ReadLaterUI"])
    ],
    dependencies: [
        .package(url: "https://github.com/apple/swift-crypto.git", from: "3.0.0"),
        .package(path: "../ReadLaterCore"),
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
            // Generated token colours are SwiftUI values. Do not edit them;
            // leave the directory out on platforms without SwiftUI.
            exclude: {
                #if os(Linux)
                return ["Generated"]
                #else
                return []
                #endif
            }()
        ),
        .testTarget(
            name: "ReadLaterUITests",
            dependencies: ["ReadLaterUI", "ReadLaterCore"]
        )
    ]
)
