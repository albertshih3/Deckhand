// swift-tools-version: 6.2
import PackageDescription

// DockgeClient is Foundation-only so it builds and tests on Linux (CI integration
// job, and the future optional companion service). DeckhandKit uses Apple-only
// frameworks, so it is only declared when building for Apple platforms' host.
var products: [Product] = [
    .library(name: "DockgeClient", targets: ["DockgeClient"]),
]

var targets: [Target] = [
    .target(name: "DockgeClient"),
    .testTarget(name: "DockgeClientTests", dependencies: ["DockgeClient"]),
    // Runs against a real Dockge. Skipped unless DECKHAND_IT_URL is set.
    .testTarget(name: "DockgeIntegrationTests", dependencies: ["DockgeClient"]),
]

#if !os(Linux)
products.append(.library(name: "DeckhandKit", targets: ["DeckhandKit"]))
targets += [
    .target(name: "DeckhandKit", dependencies: ["DockgeClient"]),
    .testTarget(name: "DeckhandKitTests", dependencies: ["DeckhandKit"]),
]
#endif

let package = Package(
    name: "DeckhandKit",
    platforms: [
        .iOS(.v26),
        .macOS(.v26),
        .watchOS(.v26),
    ],
    products: products,
    targets: targets
)
