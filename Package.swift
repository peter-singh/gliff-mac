// swift-tools-version: 5.10
import PackageDescription

let package = Package(
    name: "GliffMac",
    platforms: [.macOS(.v14)],
    products: [
        .executable(name: "gliff-mac", targets: ["GliffMac"]),
    ],
    targets: [
        .target(
            name: "GliffKit",
            linkerSettings: [
                .linkedFramework("VideoToolbox"),
                .linkedFramework("CoreMedia"),
                .linkedFramework("CoreVideo"),
                .linkedFramework("Metal"),
            ]
        ),
        .executableTarget(
            name: "GliffMac",
            dependencies: ["GliffKit"],
            linkerSettings: [
                .linkedFramework("AppKit"),
                .linkedFramework("MetalKit"),
                .linkedFramework("Carbon"),
                .linkedFramework("ImageIO"),
            ]
        ),
        .testTarget(name: "GliffKitTests", dependencies: ["GliffKit"]),
    ]
)
