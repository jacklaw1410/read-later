// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "ReadLaterPacks",
    platforms: [.iOS(.v17), .macOS(.v14)],
    products: [
        .library(name: "ReadLaterPacks", targets: ["ReadLaterPacks"])
    ],
    dependencies: [
        .package(url: "https://github.com/apple/swift-crypto.git", from: "3.0.0")
    ],
    targets: [
        .target(
            name: "CGzip",
            linkerSettings: [.linkedLibrary("z")]
        ),
        .systemLibrary(
            name: "CSQLite3",
            path: "Sources/CSQLite3",
            pkgConfig: "sqlite3",
            providers: [.apt(["libsqlite3-dev"]), .brew(["sqlite3"])]
        ),
        .target(
            name: "ReadLaterPacks",
            dependencies: [
                "CGzip",
                "CSQLite3",
                .product(
                    name: "Crypto",
                    package: "swift-crypto",
                    condition: .when(platforms: [.linux])
                ),
            ]
        ),
        .testTarget(name: "ReadLaterPacksTests", dependencies: ["ReadLaterPacks"]),
        .executableTarget(
            name: "gloss-samples",
            dependencies: ["ReadLaterPacks"],
            path: "Tools/gloss-samples"
        ),
    ]
)
