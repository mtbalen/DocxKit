// swift-tools-version: 6.1
import PackageDescription

let package = Package(
    name: "DocxKit",
    platforms: [.macOS(.v14), .iOS(.v16)],
    products: [
        .library(name: "DocxKit", targets: ["DocxKit"]),
    ],
    targets: [
        .target(name: "DocxKit"),
        .testTarget(name: "DocxKitTests", dependencies: ["DocxKit"], resources: [.copy("Fixtures/Sample.docx")]),
    ],
    swiftLanguageModes: [.v5]
)
