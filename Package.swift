// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "Quarry",
    platforms: [.macOS(.v14)],
    targets: [
        .target(name: "Core", path: "Sources/Core",
                swiftSettings: [.unsafeFlags(["-Ounchecked", "-wmo"])]),
        .executableTarget(name: "Quarry", dependencies: ["Core"], path: "Sources/Quarry",
                          linkerSettings: [.linkedFramework("Carbon"), .linkedFramework("Quartz")]),
        .executableTarget(name: "Bench", dependencies: ["Core"], path: "Sources/Bench"),
    ]
)
