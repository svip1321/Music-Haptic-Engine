// swift-tools-version: 6.1
import Foundation
import PackageDescription

let package = Package(
    name: "HapticEngine",
    defaultLocalization: "zh-Hans",
    platforms: [.iOS("16.0")],
    products: [
        .library(name: "HapticEngineCore", targets: ["HapticEngineCore"]),
    ],
    dependencies: [],
    targets: [
        .target(
            name: "HapticEngineCore",
            dependencies: [

                .target(name: "HapticEngineORT", condition: .when(platforms: [.iOS])),
            ],
            path: "Sources/HapticEngineCore",
            exclude: ["Resources"],

            swiftSettings: [
                .swiftLanguageMode(.v5),
            ]
        ),
        .binaryTarget(name: "onnxruntime", path: "Vendor/onnxruntime.xcframework"),
        .target(name: "HapticEngineORT", dependencies: ["onnxruntime"], path: "Sources/HapticEngineORT",
                linkerSettings: [
                    .linkedFramework("Foundation"), .linkedFramework("CoreML"),
                    .linkedFramework("Accelerate"), .linkedLibrary("c++"), .linkedLibrary("objc"),
                ]),
        .testTarget(
            name: "HapticEngineCoreTests",
            dependencies: [
                "HapticEngineCore",

            ],
            path: "Tests/HapticEngineCoreTests",
            swiftSettings: [
                .swiftLanguageMode(.v5),
            ]
        ),
    ]
)
