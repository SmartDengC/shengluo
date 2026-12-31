// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "Shengluo",
    platforms: [.macOS(.v15)],
    targets: [
        .executableTarget(
            name: "Shengluo", path: ".",
            exclude: [
                "dist", "ios", "Tests", "Scripts", "README.md",
                "BOT_QUICKSTART.md", "BOT_USAGE.md", "COLLABORATION.md", "Coordinator.md",
                "sonar-project.properties",
                "Resources/Info.plist", "Resources/AppIcon.icns"
            ],
            sources: ["Sources"], resources: [.copy("Resources/Prompts")]
        ),
        .testTarget(name: "ShengluoTests", dependencies: ["Shengluo"], path: "Tests")
    ]
)
