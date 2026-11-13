// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "ClashNodeSelector",
    platforms: [.macOS(.v14)],
    products: [
        .executable(name: "ClashNodeSelector", targets: ["ClashNodeSelector"])
    ],
    targets: [
        .executableTarget(name: "ClashNodeSelector")
    ],
    swiftLanguageModes: [.v5]
)
