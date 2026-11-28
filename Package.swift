// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "Threadboard",
    platforms: [.macOS(.v14)],
    products: [.executable(name: "Threadboard", targets: ["Threadboard"])],
    targets: [
        .systemLibrary(name: "CSQLite", pkgConfig: "sqlite3", providers: [.apt(["libsqlite3-dev"])]),
        .target(name: "ThreadboardCore", dependencies: ["CSQLite"]),
        .executableTarget(name: "Threadboard", dependencies: ["ThreadboardCore"]),
    ]
)
