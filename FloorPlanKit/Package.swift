// swift-tools-version: 6.0
import PackageDescription
let package = Package(
    name: "FloorPlanKit",
    platforms: [.macOS(.v14), .iOS(.v17)],
    products: [.library(name: "FloorPlanKit", targets: ["FloorPlanKit"])],
    targets: [
        .target(name: "FloorPlanKit"),
        .testTarget(name: "FloorPlanKitTests", dependencies: ["FloorPlanKit"]),
    ]
)
