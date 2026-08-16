// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "Copiador",
    platforms: [.macOS(.v26)],
    targets: [
        .executableTarget(
            name: "Copiador",
            path: "Sources/Copiador",
            swiftSettings: [.swiftLanguageMode(.v5)]
        )
    ]
)
