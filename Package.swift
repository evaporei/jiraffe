// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "Jiraffe",
    platforms: [
        .macOS(.v14)
    ],
    products: [
        .library(name: "JiraffeCore", targets: ["JiraffeCore"]),
        .executable(name: "Jiraffe", targets: ["Jiraffe"])
    ],
    targets: [
        .target(
            name: "JiraffeCore",
            path: "Sources/JiraffeCore"
        ),
        .executableTarget(
            name: "Jiraffe",
            dependencies: ["JiraffeCore"],
            path: "Sources/Jiraffe",
            resources: [
                .copy("IssueTypeIcons")
            ]
        ),
        .testTarget(
            name: "JiraffeTests",
            dependencies: ["JiraffeCore"],
            path: "Tests/JiraffeTests"
        )
    ]
)
