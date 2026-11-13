// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "ClashNodeSelector",
    platforms: [.macOS(.v14)],
    products: [
        .executable(name: "ClashNodeSelector", targets: ["ClashNodeSelector"])
    ],
    targets: [
        .target(
            name: "ClashNodeSelectorCore"
        ),
        .executableTarget(
            name: "ClashNodeSelector",
            dependencies: ["ClashNodeSelectorCore"]
        ),
        .testTarget(
            name: "ClashNodeSelectorTests",
            dependencies: ["ClashNodeSelectorCore"]
        )
    ],
    swiftLanguageModes: [.v5]
)
