// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "Conform",
    platforms: [.macOS(.v13)],
    targets: [
        .executableTarget(
            name: "conform",
            path: "Sources/conform",
            linkerSettings: [
                .linkedFramework("AppKit"),
                .linkedFramework("PDFKit"),
                .linkedFramework("Quartz"),
                .linkedFramework("WebKit"),
                .linkedFramework("ImageIO"),
            ]
        )
    ]
)
