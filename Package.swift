// swift-tools-version: 6.2
import PackageDescription

var products: [Product] = [
    .library(name: "OrbitCore", targets: ["OrbitCore"])
]

var targets: [Target] = [
    .target(
        name: "OrbitCore",
        path: "Sources/OrbitCore"
    ),
    .testTarget(
        name: "OrbitCoreTests",
        dependencies: ["OrbitCore"],
        path: "Tests/OrbitCoreTests"
    )
]

#if os(macOS)
products.append(.executable(name: "Orbit", targets: ["Orbit"]))
targets.append(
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
            .linkedFramework("ServiceManagement"),
            .linkedFramework("Security"),
            .linkedFramework("Network")
        ]
    )
)
#endif

let package = Package(
    name: "Orbit",
    platforms: [
        .macOS(.v26)
    ],
    products: products,
    targets: targets,
    swiftLanguageModes: [.v5]
)
