// swift-tools-version:6.2
import PackageDescription

let package = Package(
    name: "PorttyKit",
    platforms: [.iOS(.v26), .macOS(.v26)],
    products: [.library(name: "PorttyKit", targets: ["PorttyKit"])],
    targets: [
        .target(name: "PorttyKit"),
        .testTarget(
            name: "PorttyKitTests",
            dependencies: ["PorttyKit"],
            resources: [.copy("Fixtures")]
        ),
    ],
    swiftLanguageModes: [.v6]
)
