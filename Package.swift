// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "MacDLNAServer",
    platforms: [
        .macOS(.v13)
    ],
    products: [
        .executable(name: "MacDLNAServer", targets: ["MacDLNAServer"]),
        .library(name: "DLNACore", targets: ["DLNACore"])
    ],
    targets: [
        .target(
            name: "DLNACore",
            path: "Sources/DLNACore"
        ),
        .executableTarget(
            name: "MacDLNAServer",
            dependencies: ["DLNACore"],
            path: "Sources/MacDLNAServer"
        ),
        .executableTarget(
            name: "DLNACoreSmoke",
            dependencies: ["DLNACore"],
            path: "Tests/DLNACoreTests"
        )
    ]
)
