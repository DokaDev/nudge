// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "Nudge",
    platforms: [
        .macOS(.v26)
    ],
    products: [
        .executable(name: "Nudge", targets: ["Nudge"]),
        .library(name: "NotifierCore", targets: ["NotifierCore"]),
    ],
    targets: [
        .target(
            name: "NotifierCore"
        ),
        .executableTarget(
            name: "Nudge",
            dependencies: ["NotifierCore"]
        ),
        .testTarget(
            name: "NotifierCoreTests",
            dependencies: ["NotifierCore"]
        ),
    ],
    swiftLanguageModes: [.v6]
)
