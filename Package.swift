// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "PhoneUse",
    platforms: [.iOS(.v17), .macOS(.v14)],
    products: [
        .library(name: "PhoneUseCore", targets: ["PhoneUseCore"]),
    ],
    targets: [
        .target(name: "PhoneUseCore"),
        .executableTarget(name: "phoneuse-probe", dependencies: ["PhoneUseCore"]),
        .executableTarget(name: "phoneuse-host", dependencies: ["PhoneUseCore"]),
        .executableTarget(name: "phoneuse-run", dependencies: ["PhoneUseCore"]),
        .target(name: "SimBridge", linkerSettings: [.linkedFramework("AppKit")]),
        .executableTarget(name: "phoneuse-treehost", dependencies: ["PhoneUseCore", "SimBridge"]),
    ]
)
