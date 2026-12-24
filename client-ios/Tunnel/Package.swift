// swift-tools-version: 6.1
import PackageDescription

let package = Package(
    name: "NBTunnel",
    platforms: [.iOS(.v17), .macOS(.v14)],
    products: [.library(name: "NBTunnel", targets: ["NBTunnel"])],
    dependencies: [
        .package(url: "https://github.com/apple/swift-nio-ssh.git", exact: "0.15.5"),
        .package(url: "https://github.com/apple/swift-nio.git", from: "2.81.0")
    ],
    targets: [
        .target(name: "NBTunnel", dependencies: [
            .product(name: "NIOSSH", package: "swift-nio-ssh"),
            .product(name: "NIOCore", package: "swift-nio"),
            .product(name: "NIOPosix", package: "swift-nio")
        ])
    ],
    swiftLanguageModes: [.v5]
)
