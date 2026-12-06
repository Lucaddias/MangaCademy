// swift-tools-version: 5.9

import PackageDescription

let package = Package(
    name: "MihonReaderDatabaseClient",
    platforms: [
        .iOS(.v17),
        .macOS(.v14)
    ],
    products: [
        .library(
            name: "MihonReaderDatabaseClient",
            targets: ["MihonReaderDatabaseClient"]
        )
    ],
    targets: [
        .target(name: "MihonReaderDatabaseClient")
    ]
)
