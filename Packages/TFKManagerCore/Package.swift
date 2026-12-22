// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "TFKManagerCore",
    platforms: [.iOS(.v17), .macOS(.v14)],
    products: [.library(name: "TFKManagerCore", targets: ["TFKManagerCore"])],
    targets: [
        .target(name: "TFKManagerCore"),
        .testTarget(name: "TFKManagerCoreTests", dependencies: ["TFKManagerCore"], resources: [.copy("Fixtures")])
    ]
)
