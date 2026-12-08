import Foundation
import Darwin

public let allowedPlayers: [String: String] = [
    "music": "com.apple.Music",
    "spotify": "com.spotify.client",
]

private func stateError(_ operation: String, code: Int = Int(errno)) -> NSError {
    NSError(domain: "MusicPlayerControl.State", code: code,
            userInfo: [NSLocalizedDescriptionKey: operation])
}

public func validatePlayer(_ player: String, bundleID: String? = nil) throws {
    guard let expectedBundleID = allowedPlayers[player] else {
        throw stateError("invalid-player", code: 64)
    }
    if let bundleID, bundleID != expectedBundleID {
        throw stateError("invalid-player-bundle", code: 64)
    }
}

public func segmentStatePath(player: String, stateDirectory: String) throws -> String {
    try validatePlayer(player)
    let base = stateDirectory.hasSuffix("/") ? String(stateDirectory.dropLast()) : stateDirectory
    return base + "/segment-" + player
}

public func activePlayerStatePath(stateDirectory: String) -> String {
    let base = stateDirectory.hasSuffix("/") ? String(stateDirectory.dropLast()) : stateDirectory
    return base + "/active-player"
}

/// Atomic owner-only state replacement. Existing state survives every failure
/// before rename, including an attacker-created temporary symlink.
private func persistAtomically(_ text: String, path: String) throws {
    let temporary = path + ".tmp." + String(getpid())
    let fd = open(temporary, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW, mode_t(0o600))
    guard fd >= 0 else { throw stateError("state-open") }
    var closed = false
    defer { if !closed { close(fd) }; unlink(temporary) }
    let bytes = Array(text.utf8)
    var offset = 0
    while offset < bytes.count {
        let n = bytes.withUnsafeBytes { Darwin.write(fd, $0.baseAddress!.advanced(by: offset), bytes.count - offset) }
        if n < 0 && errno == EINTR { continue }
        guard n > 0 else { throw stateError("state-write") }
        offset += n
    }
    guard fchmod(fd, 0o600) == 0, fsync(fd) == 0 else { throw stateError("state-flush") }
    let result = close(fd)
    closed = true
    guard result == 0 else { throw stateError("state-close") }
    guard rename(temporary, path) == 0 else { throw stateError("state-rename") }
}

public func persistSegment(_ segment: Int, path: String) throws {
    guard (0...16).contains(segment) else {
        throw stateError("invalid-segment", code: 64)
    }
    try persistAtomically(String(segment), path: path)
}

public func persistSegment(_ segment: Int, player: String, stateDirectory: String) throws {
    let path = try segmentStatePath(player: player, stateDirectory: stateDirectory)
    try persistSegment(segment, path: path)
}

public func persistActivePlayer(_ player: String, stateDirectory: String) throws {
    try validatePlayer(player)
    try persistAtomically(player, path: activePlayerStatePath(stateDirectory: stateDirectory))
}
