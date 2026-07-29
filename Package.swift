// swift-tools-version: 5.8
import PackageDescription

let package = Package(
    name: "MrMole",
    platforms: [.macOS(.v13)],
    products: [
        .executable(name: "MrMole", targets: ["MrMole"])
    ],
    targets: [
        .executableTarget(name: "MrMole")
    ]
)
