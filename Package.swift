// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "Quarix",
    platforms: [.macOS(.v14)],
    targets: [
        .target(name: "Core", path: "Sources/Core",
                swiftSettings: [.unsafeFlags(["-Ounchecked", "-wmo"])]),
        .executableTarget(name: "Quarix", dependencies: ["Core"], path: "Sources/Quarix",
                          linkerSettings: [.linkedFramework("Carbon"), .linkedFramework("Quartz")]),
        .executableTarget(name: "Bench", dependencies: ["Core"], path: "Sources/Bench"),
    ]
)
