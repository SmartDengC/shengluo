// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "Shengluo",
    platforms: [.macOS(.v15)],
    targets: [
        .executableTarget(
            name: "Shengluo", path: ".",
            exclude: ["dist", "ios", "Tests", "Scripts", "README.md", "IMPLEMENTATION.md", "V2_DEVELOPMENT_PLAN.md", "Resources/Info.plist", "Resources/AppIcon.icns"],
            sources: ["Sources"], resources: [.copy("Resources/Prompts")]
        ),
        .testTarget(name: "ShengluoTests", dependencies: ["Shengluo"], path: "Tests")
    ]
)
