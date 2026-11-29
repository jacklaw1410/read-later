// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "ReadLaterStore",
    platforms: [.iOS(.v17), .macOS(.v14)],
    products: [
        .library(name: "ReadLaterStore", targets: ["ReadLaterStore"])
    ],
    dependencies: [
        .package(url: "https://github.com/groue/GRDB.swift.git", from: "6.0.0"),
        .package(url: "https://github.com/apple/swift-crypto.git", from: "3.0.0"),
        .package(path: "../ReadLaterCore"),
    ],
    targets: [
        .systemLibrary(
            name: "CZlib",
            path: "Sources/CZlib",
            pkgConfig: "zlib",
            providers: [.apt(["zlib1g-dev"]), .brew(["zlib"])]
        ),
        .target(
            name: "CSQLiteSnapshotShim",
            path: "Sources/CSQLiteSnapshotShim"
        ),
        .target(
            name: "ReadLaterStore",
            dependencies: [
                .product(name: "GRDB", package: "GRDB.swift"),
                "ReadLaterCore",
                "CZlib",
                "CSQLiteSnapshotShim",
                .product(
                    name: "Crypto",
                    package: "swift-crypto",
                    condition: .when(platforms: [.linux])
                ),
            ]
        ),
        .testTarget(
            name: "ReadLaterStoreTests",
            dependencies: [
                "ReadLaterStore", "ReadLaterCore", "CSQLiteSnapshotShim",
                .product(name: "GRDB", package: "GRDB.swift"),
                .product(
                    name: "Crypto",
                    package: "swift-crypto",
                    condition: .when(platforms: [.linux])
                ),
            ]
        ),
    ]
)
