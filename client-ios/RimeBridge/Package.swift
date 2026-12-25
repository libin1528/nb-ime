// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "NBRime",
    platforms: [.iOS(.v17), .macOS(.v14)],
    products: [
        .library(name: "NBRime", targets: ["NBRime"]),
        .executable(name: "rime-builder", targets: ["RimeBuilder"])
    ],
    dependencies: [
        .package(url: "https://github.com/ghostflyby/librime-xcframework.git", exact: "1.18.0-pack.0.0.0")
    ],
    targets: [
        .target(
            name: "NBRime",
            dependencies: [
                .product(name: "Rime", package: "librime-xcframework"),
                .product(name: "RimeStatic", package: "librime-xcframework")
            ],
            linkerSettings: [
                .linkedLibrary("c++")
            ]
        ),
        .executableTarget(
            name: "RimeBuilder",
            dependencies: [
                "NBRime",
                .product(name: "Rime", package: "librime-xcframework"),
                .product(name: "RimeStatic", package: "librime-xcframework")
            ],
            linkerSettings: [
                .linkedLibrary("c++")
            ]
        )
    ]
)
