// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "PlainThings",
    platforms: [.macOS("27.0")],
    products: [.executable(name: "PlainThings", targets: ["PlainThings"])],
    targets: [
        .systemLibrary(name: "CZlib"),
        .target(name: "PlainThingsCore", dependencies: ["CZlib"]),
        .executableTarget(name: "PlainThings", dependencies: ["PlainThingsCore"], resources: [.copy("Resources/Fonts")]),
        .testTarget(name: "PlainThingsCoreTests", dependencies: ["PlainThingsCore"]),
        .testTarget(name: "PlainThingsAppTests", dependencies: ["PlainThings", "PlainThingsCore"])
    ]
)
