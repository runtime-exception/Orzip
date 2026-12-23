// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "Orzip",
    platforms: [
        .macOS(.v14)
    ],
    products: [
        .library(name: "OrzipKit", targets: ["OrzipKit"]),
        .executable(name: "orzip", targets: ["orzip"]),
        .executable(name: "OrzipGUI", targets: ["OrzipGUI"]),
    ],
    targets: [
        .target(name: "OrzipKit"),
        .executableTarget(name: "orzip", dependencies: ["OrzipKit"]),
        .executableTarget(name: "OrzipGUI", dependencies: ["OrzipKit"]),
        .testTarget(name: "OrzipKitTests", dependencies: ["OrzipKit"]),
        .testTarget(name: "OrzipGUITests", dependencies: ["OrzipGUI"]),
    ],
    swiftLanguageModes: [.v5]
)
