// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "Voxtype",
    platforms: [
        .macOS(.v15)
    ],
    products: [
        .executable(name: "Voxtype", targets: ["Voxtype"])
    ],
    dependencies: [
        .package(
            url: "https://github.com/ontypehq/mlx-swift-asr",
            revision: "f8ea5e6e76824eae903580fcfab0ef15e207b479"
        ),
        // Pin swift-collections before 1.7.x (which uses Swift 6.4 BorrowingIteratorProtocol
        // incompatible with Xcode 27.0 Beta 3).
        .package(
            url: "https://github.com/apple/swift-collections.git",
            exact: "1.2.1"
        )
    ],
    targets: [
        .executableTarget(
            name: "Voxtype",
            dependencies: [
                .product(name: "MLXASR", package: "mlx-swift-asr")
            ],
            path: "Sources"
        )
    ],
    swiftLanguageModes: [.v5]
)
