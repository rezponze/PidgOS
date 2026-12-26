// swift-tools-version:5.10
import PackageDescription

let package = Package(
    name: "PidgOS",
    platforms: [.macOS(.v14)],
    targets: [
        .executableTarget(
            name: "PidgOS",
            path: "Sources/PidgOS",
            linkerSettings: [
                .linkedFramework("WebKit"),
                .linkedFramework("Security"),
            ]
        )
    ]
)
