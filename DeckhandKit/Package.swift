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

var dependencies: [Package.Dependency] = []

#if !os(Linux)
// Yams (libyaml) validates compose files before saving (D20). Only the Apple-only
// DeckhandKit uses it, so the Linux build doesn't fetch it.
dependencies.append(.package(url: "https://github.com/jpsim/Yams.git", from: "6.2.0"))
products.append(.library(name: "DeckhandKit", targets: ["DeckhandKit"]))
targets += [
    .target(name: "DeckhandKit", dependencies: ["DockgeClient", "DockgeMock", .product(name: "Yams", package: "Yams")]),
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
    dependencies: dependencies,
    targets: targets
)
