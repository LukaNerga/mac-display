// swift-tools-version:6.2
import Foundation
import PackageDescription

let root = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent().path

let package = Package(
    name: "MacDisplayHost",
    platforms: [.macOS(.v26)],
    targets: [
        // Objective-C shim around the undocumented CGVirtualDisplay classes.
        .target(name: "CVirtualDisplay", linkerSettings: [.linkedFramework("CoreGraphics")]),
        // libdatachannel's C API; built by scripts/build-host-deps.sh.
        .target(name: "CRtc", linkerSettings: [
            .unsafeFlags(["-L\(root)/third_party/build/macos"]), .linkedLibrary("mdrtc"), .linkedLibrary("c++"),
        ]),
        .target(name: "HostCore", dependencies: ["CVirtualDisplay", "CRtc"]),
        .executableTarget(name: "MacDisplayHost", dependencies: ["HostCore"]),
        .executableTarget(name: "mdtool", dependencies: ["HostCore"]),
        .testTarget(name: "HostCoreTests", dependencies: ["HostCore"]),
    ],
    swiftLanguageModes: [.v5]
)
