// swift-tools-version:5.10
// EFMeshKit: everything in the EF Mesh iPhone app that isn't UI. Builds with the Command Line Tools
// alone (`swift build`, `swift run EFMeshKitSelfTest`); no XCTest.
import PackageDescription

let package = Package(
    name: "EFMeshKit",
    platforms: [.iOS(.v17), .macOS(.v14)],
    products: [
        .library(name: "EFMeshKit", targets: ["EFMeshKit"]),
        .library(name: "MeshtasticProtos", targets: ["MeshtasticProtos"]),
        .executable(name: "EFMeshKitSelfTest", targets: ["EFMeshKitSelfTest"]),
    ],
    dependencies: [
        // Same version as the protoc-gen-swift that generated Sources/EFMeshKit/Proto (scripts/gen-protos.sh).
        .package(url: "https://github.com/apple/swift-protobuf.git", exact: "1.44.0"),
    ],
    targets: [
        // Generated from meshtastic/protobufs (scripts/gen-protos.sh). Upstream sets swift_prefix "", so
        // names like Group or Map would clash with SwiftUI: they live in their own module.
        .target(
            name: "MeshtasticProtos",
            dependencies: [.product(name: "SwiftProtobuf", package: "swift-protobuf")],
            exclude: ["PROTOBUF_COMMIT"]
        ),
        .target(
            name: "EFMeshKit",
            dependencies: ["MeshtasticProtos", .product(name: "SwiftProtobuf", package: "swift-protobuf")]
        ),
        .executableTarget(name: "EFMeshKitSelfTest", dependencies: ["EFMeshKit", "MeshtasticProtos"]),
    ]
)
