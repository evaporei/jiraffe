// swift-tools-version: 6.0
import Foundation
import PackageDescription

let packageRoot = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
let ffiLibPath = packageRoot.appendingPathComponent("Sources/CJiraffeFFI/lib").path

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
            name: "CJiraffeFFI",
            path: "Sources/CJiraffeFFI",
            exclude: ["lib"],
            publicHeadersPath: "include"
        ),
        .target(
            name: "JiraffeFFI",
            dependencies: ["CJiraffeFFI"],
            path: "Sources/JiraffeFFI",
            swiftSettings: [
                .swiftLanguageMode(.v5)
            ],
            linkerSettings: [
                .unsafeFlags(["-L", ffiLibPath, "-ljiraffe_ffi"]),
                .linkedFramework("Security"),
                .linkedFramework("SystemConfiguration"),
                .linkedFramework("CoreFoundation"),
                .linkedLibrary("iconv")
            ]
        ),
        .target(
            name: "JiraffeCore",
            dependencies: ["JiraffeFFI"],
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
