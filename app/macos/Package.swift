// swift-tools-version: 6.0
import Foundation
import PackageDescription

// libscancore.dylib is built by native/build_scancore.sh into macos/.build/scancore.
let packageDirectory = URL(fileURLWithPath: #filePath)
    .deletingLastPathComponent()
    .path
let scancoreDir = packageDirectory + "/.build/scancore"
let testsDirectory = packageDirectory + "/Tests"

var targets: [Target] = [
    .target(
        name: "FilmScanCore",
        swiftSettings: [.swiftLanguageMode(.v5)]
    ),
    .target(
        name: "FilmScanUI",
        dependencies: ["FilmScanCore"],
        swiftSettings: [.swiftLanguageMode(.v5)]
    ),
    .executableTarget(
        name: "FilmScan",
        dependencies: ["FilmScanCore", "FilmScanUI"],
        swiftSettings: [.swiftLanguageMode(.v5)]
    ),
    .target(
        name: "CScanCore",
        path: "Sources/CScanCore",
        publicHeadersPath: "include",
        linkerSettings: [
            .unsafeFlags([
                "-L\(scancoreDir)",
                "-Xlinker", "-rpath", "-Xlinker", "@loader_path/../Frameworks",
                "-Xlinker", "-rpath", "-Xlinker", "@loader_path/../scancore",
                "-Xlinker", "-rpath", "-Xlinker", "@loader_path/../../scancore",
                "-Xlinker", "-rpath", "-Xlinker", "@loader_path/../../../../scancore",
                "-Xlinker", "-rpath", "-Xlinker", "@loader_path/../../../../../scancore",
            ]),
            .linkedLibrary("scancore"),
        ]
    ),
    .target(
        name: "FilmScanService",
        dependencies: ["CScanCore"],
        swiftSettings: [.swiftLanguageMode(.v5)]
    ),
    .executableTarget(
        name: "filmscan-service",
        dependencies: ["FilmScanService"],
        swiftSettings: [.swiftLanguageMode(.v5)]
    ),
]

// The published tree leaves the test folders out; declare a test target only
// when its folder exists.
if FileManager.default.fileExists(atPath: testsDirectory + "/FilmScanCoreTests") {
    targets.append(
        .testTarget(
            name: "FilmScanCoreTests",
            dependencies: ["FilmScanCore", "FilmScanUI"],
            swiftSettings: [.swiftLanguageMode(.v5)]
        )
    )
}
if FileManager.default.fileExists(atPath: testsDirectory + "/FilmScanServiceTests") {
    targets.append(
        .testTarget(
            name: "FilmScanServiceTests",
            dependencies: ["FilmScanService", "CScanCore"],
            swiftSettings: [.swiftLanguageMode(.v5)]
        )
    )
}

let package = Package(
    name: "FilmScan",
    platforms: [.macOS(.v15)],
    products: [
        .library(name: "FilmScanCore", targets: ["FilmScanCore"]),
        .library(name: "FilmScanUI", targets: ["FilmScanUI"]),
        .executable(name: "FilmScan", targets: ["FilmScan"]),
        .library(name: "FilmScanService", targets: ["FilmScanService"]),
        .executable(name: "filmscan-service", targets: ["filmscan-service"]),
    ],
    targets: targets
)
