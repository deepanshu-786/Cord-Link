// swift-tools-version: 6.0
import PackageDescription
let package = Package(
    name: "CordLink",
    platforms: [.macOS(.v14)],
    products: [.executable(name: "CordLink", targets: ["CordLink"])],
    targets: [.executableTarget(name: "CordLink"), .testTarget(name:"CordLinkTests",dependencies:["CordLink"])],
    swiftLanguageModes: [.v5]
)
