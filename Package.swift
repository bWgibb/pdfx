// swift-tools-version: 6.0

import PackageDescription

let package = Package(
    name: "PDFCustomApp",
    platforms: [
        .macOS(.v14)
    ],
    products: [
        .executable(name: "PDFCustomApp", targets: ["PDFCustomApp"]),
        .executable(name: "PDFCustomVerifier", targets: ["PDFCustomVerifier"]),
        .library(name: "PDFCustomCore", targets: ["PDFCustomCore"])
    ],
    targets: [
        .target(name: "PDFCustomCore"),
        .executableTarget(
            name: "PDFCustomApp",
            dependencies: ["PDFCustomCore"]
        ),
        .executableTarget(
            name: "PDFCustomVerifier",
            dependencies: ["PDFCustomCore"]
        ),
        .testTarget(
            name: "PDFCustomCoreTests",
            dependencies: ["PDFCustomCore"]
        )
    ]
)
