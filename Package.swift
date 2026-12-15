// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "Lunii",
    defaultLocalization: "fr",
    platforms: [.macOS(.v14), .iOS(.v17)],
    products: [
        .library(name: "LuniiKit", targets: ["LuniiKit"]),
        .executable(name: "lunii", targets: ["lunii"]),
        .executable(name: "LuniiApp", targets: ["LuniiApp"]),
    ],
    dependencies: [
        .package(url: "https://github.com/apple/swift-argument-parser", from: "1.5.0"),
    ],
    targets: [
        .target(name: "LuniiKit"),
        .executableTarget(
            name: "lunii",
            dependencies: ["LuniiKit", .product(name: "ArgumentParser", package: "swift-argument-parser")]
        ),
        .executableTarget(name: "LuniiApp", dependencies: ["LuniiKit"]),
        .testTarget(name: "LuniiKitTests", dependencies: ["LuniiKit"], resources: [.copy("Fixtures")]),
    ]
)
