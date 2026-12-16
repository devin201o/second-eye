// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "SecondEye",
    platforms: [.macOS(.v15), .iOS(.v18)],
    products: [.library(name: "SecondEyeCore", targets: ["SecondEyeCore"])],
    targets: [
        .target(name: "SecondEyeCore"),
        .executableTarget(name: "score-photos", dependencies: ["SecondEyeCore"]),
        .testTarget(name: "SecondEyeCoreTests", dependencies: ["SecondEyeCore"]),
    ]
)
