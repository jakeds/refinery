// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "Refinery",
    platforms: [.macOS(.v26)],
    products: [.executable(name: "Refinery", targets: ["Refinery"])],
    dependencies: [
        .package(url: "https://github.com/FluidInference/FluidAudio.git", exact: "0.15.7", traits: []),
        .package(url: "https://github.com/sparkle-project/Sparkle", exact: "2.10.0")
    ],
    targets: [
        .executableTarget(
            name: "Refinery",
            dependencies: [
                .product(name: "FluidAudio", package: "FluidAudio"),
                .product(name: "Sparkle", package: "Sparkle")
            ],
            path: "Sources/Refinery",
            swiftSettings: [.swiftLanguageMode(.v5)]
        )
    ]
)
