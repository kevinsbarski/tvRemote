// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "TVRemoteKit",
    platforms: [.iOS(.v17), .macOS(.v14)],
    products: [
        .library(name: "TVRemoteKit", targets: ["TVRemoteKit"]),
        .executable(name: "tvctl", targets: ["tvctl"]),
    ],
    targets: [
        .target(name: "TVRemoteKit"),
        .executableTarget(name: "tvctl", dependencies: ["TVRemoteKit"]),
        .testTarget(name: "TVRemoteKitTests", dependencies: ["TVRemoteKit"]),
    ]
)
