// swift-tools-version: 6.1
import PackageDescription

let package = Package(
    name: "DocxKit",
    platforms: [.macOS(.v14)],
    products: [
        .library(name: "DocxKit", targets: ["DocxKit"]),
    ],
    targets: [
        .target(name: "DocxKit"),
        .testTarget(name: "DocxKitTests", dependencies: ["DocxKit"], exclude: ["Fixtures"]),
    ],
    swiftLanguageModes: [.v5]
)
