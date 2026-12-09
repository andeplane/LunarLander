// swift-tools-version: 5.10
// Swift 5 language mode on purpose: the engine is single-threaded on the
// render loop with explicit background work, and strict Swift 6 concurrency
// checking would add noise without catching real bugs here yet.
import PackageDescription

let package = Package(
    name: "QuietMoon",
    platforms: [.macOS(.v14), .visionOS(.v1)],
    products: [
        .library(name: "QuietMoonCore", targets: ["QuietMoonCore"]),
        .library(name: "QuietMoonRender", targets: ["QuietMoonRender"]),
        .library(name: "QuietMoonAssets", targets: ["QuietMoonAssets"]),
        .library(name: "QuietMoonVision", targets: ["QuietMoonVision"]),
        .executable(name: "QuietMoonMac", targets: ["QuietMoonMac"]),
    ],
    targets: [
        // Platform-free game logic: terrain, craters, lander flight model, scoring.
        .target(name: "QuietMoonCore"),
        // Metal renderer shared by the macOS and (later) visionOS hosts.
        .target(name: "QuietMoonRender", dependencies: ["QuietMoonCore"]),
        // Textures, baked meshes and maps shared by every host.
        .target(name: "QuietMoonAssets", resources: [.copy("GameData")]),
        // macOS host app.
        .executableTarget(
            name: "QuietMoonMac",
            dependencies: ["QuietMoonCore", "QuietMoonRender", "QuietMoonAssets"]
        ),
        // visionOS host (Compositor Services, full immersion); empty on other platforms.
        // The app shell that embeds it lives in Vision/ (an Xcode project).
        .target(
            name: "QuietMoonVision",
            dependencies: ["QuietMoonCore", "QuietMoonRender", "QuietMoonAssets"]
        ),
        .testTarget(
            name: "QuietMoonCoreTests",
            dependencies: ["QuietMoonCore", "QuietMoonAssets"],
            resources: [.copy("Fixtures")]
        ),
    ]
)
