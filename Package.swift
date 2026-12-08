// swift-tools-version: 5.9

import PackageDescription

let package = Package(
    name: "HammerspoonMusicPlayerVolume",
    platforms: [
        .macOS(.v13),
    ],
    products: [
        .executable(name: "music-player-control", targets: ["MusicPlayerControl"]),
        .executable(name: "music-player-control-tests", targets: ["MusicPlayerControlTests"]),
        .executable(name: "music-player-osd", targets: ["MusicPlayerOSD"]),
        .executable(name: "music-player-volume-keys", targets: ["MusicPlayerVolumeKeys"]),
        .executable(
            name: "music-player-osd-protocol-tests",
            targets: ["MusicPlayerOSDProtocolTests"]
        ),
    ],
    targets: [
        .target(name: "BuildIdentity"),
        .target(name: "MusicPlayerControlCore"),
        .executableTarget(name: "MusicPlayerControl", dependencies: ["BuildIdentity", "MusicPlayerControlCore"]),
        .executableTarget(name: "MusicPlayerControlTests", dependencies: ["MusicPlayerControlCore"], path: "Tests/MusicPlayerControlTests"),
        .target(name: "MusicPlayerOSDCore", dependencies: ["BuildIdentity"]),
        .executableTarget(name: "MusicPlayerVolumeKeys"),
        .executableTarget(name: "MusicPlayerOSD", dependencies: ["MusicPlayerOSDCore"]),
        .executableTarget(
            name: "MusicPlayerOSDProtocolTests",
            dependencies: ["MusicPlayerOSDCore"],
            path: "Tests/MusicPlayerOSDTests"
        ),
    ]
)
