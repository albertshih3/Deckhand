// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "DeckhandKit",
    platforms: [
        .iOS(.v26),
        .macOS(.v26),
        .watchOS(.v26),
    ],
    products: [
        .library(name: "DeckhandKit", targets: ["DeckhandKit"]),
    ],
    dependencies: [
        .package(url: "https://github.com/socketio/socket.io-client-swift", from: "16.1.1"),
    ],
    targets: [
        .target(
            name: "DeckhandKit",
            dependencies: [.product(name: "SocketIO", package: "socket.io-client-swift")]
        ),
        .testTarget(name: "DeckhandKitTests", dependencies: ["DeckhandKit"]),
    ]
)
