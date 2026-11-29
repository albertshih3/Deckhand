// swift-tools-version: 6.2
import PackageDescription

// DockgeClient and DockgeMock are Foundation-only so they build and test on Linux
// (CI integration job, and the future optional companion service). DeckhandKit uses
// Apple-only frameworks, so it is only declared when building on Apple platforms.
var products: [Product] = [
    .library(name: "DockgeClient", targets: ["DockgeClient"]),
    .library(name: "DockgeMock", targets: ["DockgeMock"]),
]

var targets: [Target] = [
    .target(name: "DockgeClient"),
    // In-memory Dockge for tests, previews, UI tests and the app's mock mode.
    .target(name: "DockgeMock", dependencies: ["DockgeClient"]),
    .testTarget(name: "DockgeClientTests", dependencies: ["DockgeClient"]),
    .testTarget(name: "DockgeMockTests", dependencies: ["DockgeMock", "DockgeClient"]),
    // Runs against a real Dockge. Skipped unless DECKHAND_IT_URL is set.
    .testTarget(name: "DockgeIntegrationTests", dependencies: ["DockgeClient"]),
]

#if !os(Linux)
products.append(.library(name: "DeckhandKit", targets: ["DeckhandKit"]))
targets += [
    .target(name: "DeckhandKit", dependencies: ["DockgeClient", "DockgeMock"]),
    .testTarget(name: "DeckhandKitTests", dependencies: ["DeckhandKit", "DockgeMock"]),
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
