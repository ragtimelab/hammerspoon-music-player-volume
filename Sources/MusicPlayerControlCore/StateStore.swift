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

/// Tracks pending segment and active-player writes so `write` flushes never
/// overwrite `active-player` with an older player and redundant `set_active`
/// requests skip unnecessary disk fsyncs.
public struct PendingState {
    public private(set) var dirtySegments: [String: Int] = [:]
    public private(set) var dirtyActivePlayer: String?
    public private(set) var lastPersistedActivePlayer: String?

    public init() {}

    public mutating func recordSet(player: String, segment: Int) throws {
        try validatePlayer(player)
        guard (0...16).contains(segment) else {
            throw stateError("invalid-segment", code: 64)
        }
        dirtySegments[player] = segment
        dirtyActivePlayer = player
    }

    public mutating func recordWrite(player: String, segment: Int, activePlayer: String? = nil) throws {
        try validatePlayer(player)
        guard (0...16).contains(segment) else {
            throw stateError("invalid-segment", code: 64)
        }
        if let activePlayer {
            try validatePlayer(activePlayer)
            dirtyActivePlayer = activePlayer
        }
        dirtySegments[player] = segment
    }

    /// Returns true when a debounced flush should be scheduled.
    public mutating func recordActive(_ player: String) throws -> Bool {
        try validatePlayer(player)
        if dirtyActivePlayer == nil && lastPersistedActivePlayer == player {
            return false
        }
        dirtyActivePlayer = player
        return true
    }

    public mutating func flush(stateDirectory: String) throws {
        for player in dirtySegments.keys.sorted() {
            if let segment = dirtySegments[player] {
                try persistSegment(segment, player: player, stateDirectory: stateDirectory)
                dirtySegments.removeValue(forKey: player)
            }
        }
        if let active = dirtyActivePlayer {
            try persistActivePlayer(active, stateDirectory: stateDirectory)
            lastPersistedActivePlayer = active
            dirtyActivePlayer = nil
        }
    }
}
