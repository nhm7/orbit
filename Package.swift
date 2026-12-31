// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "Orbit",
    platforms: [
        .macOS(.v14)
    ],
    products: [
        .library(name: "OrbitCore", targets: ["OrbitCore"]),
        .executable(name: "Orbit", targets: ["Orbit"])
    ],
    targets: [
        .target(
            name: "OrbitCore",
            path: "Sources/OrbitCore"
        ),
        .executableTarget(
            name: "Orbit",
            dependencies: ["OrbitCore"],
            path: "Sources/Orbit",
            exclude: [
                "Resources/Assets.xcassets"
            ],
            linkerSettings: [
                .linkedFramework("IOKit"),
                .linkedFramework("CoreServices"),
                .linkedFramework("UserNotifications"),
                .linkedFramework("ServiceManagement")
            ]
        ),
        .testTarget(
            name: "OrbitCoreTests",
            dependencies: ["OrbitCore"],
            path: "Tests/OrbitCoreTests"
        )
    ]
)
