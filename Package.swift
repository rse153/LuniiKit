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
        // Pure-Swift archives, used on iOS where there is no bsdtar (zip: ZIPFoundation, 7z/tar/xz…: SWCompression).
        .package(url: "https://github.com/weichsel/ZIPFoundation", from: "0.9.19"),
        .package(url: "https://github.com/tsolomko/SWCompression", from: "4.8.6"),
    ],
    targets: [
        .target(
            name: "LuniiKit",
            dependencies: [
                "CLame",
                .product(name: "ZIPFoundation", package: "ZIPFoundation"),
                .product(name: "SWCompression", package: "SWCompression"),
            ]
        ),
        // LAME 3.100 (LGPL, see Sources/CLame/COPYING): MP3 encoder for iOS, where ffmpeg can't be shipped.
        .target(
            name: "CLame",
            path: "Sources/CLame",
            exclude: ["COPYING", "LICENSE", "config"],
            sources: ["libmp3lame"],
            publicHeadersPath: "include",
            cSettings: [
                .define("HAVE_CONFIG_H"),
                .headerSearchPath("config"),
                .headerSearchPath("libmp3lame"),
                .unsafeFlags(["-w"]),
            ]
        ),
        .executableTarget(
            name: "lunii",
            dependencies: ["LuniiKit", .product(name: "ArgumentParser", package: "swift-argument-parser")]
        ),
        .executableTarget(name: "LuniiApp", dependencies: ["LuniiKit"]),
        .testTarget(name: "LuniiKitTests", dependencies: ["LuniiKit", .product(name: "ZIPFoundation", package: "ZIPFoundation")], resources: [.copy("Fixtures")]),
    ]
)
