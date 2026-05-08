// swift-tools-version: 6.0

import PackageDescription

let package = Package(
    name: "ChronicleLogger",
    platforms: [
        .iOS(.v16),
        .macOS(.v13)
    ],
    products: [
        .library(
            name: "ChronicleLogger",
            targets: ["ChronicleLogger"]
        )
    ],
    dependencies: [
        .package(url: "https://github.com/groue/GRDB.swift.git", from: "6.0.0")
    ],
    targets: [
        .target(
            name: "ChronicleLogger",
            dependencies: [
                .product(name: "GRDB", package: "GRDB.swift")
            ],
            path: "Sources/ChronicleLogger"
        ),
        .testTarget(
            name: "ChronicleLoggerTests",
            dependencies: ["ChronicleLogger"],
            path: "Tests/ChronicleLoggerTests"
        )
    ]
)
