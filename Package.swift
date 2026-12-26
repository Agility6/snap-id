// swift-tools-version: 6.0
import PackageDescription

// Swift Build in the Swift 6.4 Command Line Tools omits the Testing macro search path.
let commandLineTools = "/Library/Developer/CommandLineTools"
let usesCommandLineTools = Context.environment["SDKROOT"]?.hasPrefix("\(commandLineTools)/") == true

let package = Package(
    name: "SnapID",
    platforms: [.macOS(.v14)],
    products: [
        .library(name: "SnapIDCore", targets: ["SnapIDCore"]),
        .executable(name: "SnapID", targets: ["SnapID"]),
        .executable(name: "snapid-bench", targets: ["snapid-bench"]),
    ],
    targets: [
        .target(name: "CSnapIDRust"),
        .target(name: "SnapIDCore", dependencies: ["CSnapIDRust"], linkerSettings: [
            .linkedLibrary("expat"),
        ]),
        .executableTarget(name: "SnapID", dependencies: ["SnapIDCore"]),
        .executableTarget(name: "snapid-bench", dependencies: ["SnapIDCore"]),
        .testTarget(
            name: "SnapIDCoreTests",
            dependencies: ["SnapIDCore"],
            swiftSettings: usesCommandLineTools ? [
                .unsafeFlags(["-plugin-path", "\(commandLineTools)/usr/lib/swift/host/plugins/testing"])
            ] : []
        ),
    ]
)
