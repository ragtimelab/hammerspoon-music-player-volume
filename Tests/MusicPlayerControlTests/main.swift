import Foundation
import Darwin
import MusicPlayerControlCore

var descriptors: [Int32] = [0, 0]
guard pipe(&descriptors) == 0 else { exit(1) }
let frame = Array("{}\n".utf8)
_ = frame.withUnsafeBytes { Darwin.write(descriptors[1], $0.baseAddress!, $0.count) }
// Keep the writing end OPEN. A fill-to-length reader would hang until alarm.
alarm(2)
let shortFrame = try readPipeChunk(descriptors[0])
alarm(0)
guard shortFrame == Data(frame) else { exit(1) }
close(descriptors[1])
guard try readPipeChunk(descriptors[0]).isEmpty else { exit(1) }
close(descriptors[0])

let root = FileManager.default.temporaryDirectory.appendingPathComponent("music-player-state-tests-" + UUID().uuidString)
try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
defer { try? FileManager.default.removeItem(at: root) }
let path = root.appendingPathComponent("segment").path
var checks = 2
func check(_ condition: Bool, _ message: String) {
    guard condition else { print("FAIL \(message)"); exit(1) }
    checks += 1
}

// Allowed player registry and bundle validation
try validatePlayer("music", bundleID: "com.apple.Music")
try validatePlayer("spotify", bundleID: "com.spotify.client")
checks += 2
do { try validatePlayer("unknown"); check(false, "unknown player accepted") }
catch { check(true, "unknown player rejected") }
do { try validatePlayer("music", bundleID: "com.spotify.client"); check(false, "mismatched bundle accepted") }
catch { check(true, "mismatched bundle rejected") }
do { try validatePlayer("../escape"); check(false, "path traversal player accepted") }
catch { check(true, "path traversal player rejected") }

for segment in 0...16 {
    try persistSegment(segment, path: path)
    check(try String(contentsOfFile: path, encoding: .utf8) == String(segment), "roundtrip \(segment)")
    let attributes = try FileManager.default.attributesOfItem(atPath: path)
    check((attributes[.posixPermissions] as? NSNumber)?.intValue == 0o600, "permissions")
}

// Per-player segment and active-player persistence
try persistSegment(12, player: "music", stateDirectory: root.path)
try persistSegment(5, player: "spotify", stateDirectory: root.path)
try persistActivePlayer("music", stateDirectory: root.path)
check(try String(contentsOfFile: segmentStatePath(player: "music", stateDirectory: root.path), encoding: .utf8) == "12", "music segment")
check(try String(contentsOfFile: segmentStatePath(player: "spotify", stateDirectory: root.path), encoding: .utf8) == "5", "spotify segment")
check(try String(contentsOfFile: activePlayerStatePath(stateDirectory: root.path), encoding: .utf8) == "music", "active player")
do { try persistActivePlayer("../evil", stateDirectory: root.path); check(false, "invalid active player accepted") }
catch { check(try String(contentsOfFile: activePlayerStatePath(stateDirectory: root.path), encoding: .utf8) == "music", "invalid active player preserves state") }

do { try persistSegment(17, path: path); check(false, "invalid segment accepted") }
catch { check(try String(contentsOfFile: path, encoding: .utf8) == "16", "invalid preserves state") }
let temporary = path + ".tmp." + String(getpid())
try FileManager.default.createSymbolicLink(atPath: temporary, withDestinationPath: path)
do { try persistSegment(3, path: path); check(false, "temporary symlink accepted") }
catch { check(try String(contentsOfFile: path, encoding: .utf8) == "16", "symlink preserves state") }
try FileManager.default.removeItem(atPath: temporary)
let directory = root.appendingPathComponent("directory").path
try FileManager.default.createDirectory(atPath: directory, withIntermediateDirectories: false)
do { try persistSegment(3, path: directory); check(false, "rename failure ignored") }
catch { check(!FileManager.default.fileExists(atPath: directory + ".tmp." + String(getpid())), "failed rename cleans temporary") }

// PendingState coordinator: write preserves active-player and set_active deduplicates
let stateDir = root.appendingPathComponent("pending-state")
try FileManager.default.createDirectory(at: stateDir, withIntermediateDirectories: false)
var pending = PendingState()
try pending.recordSet(player: "spotify", segment: 6)
try pending.recordSet(player: "music", segment: 11)
// Flushing older player's segment via write must not clobber active-player ("music").
try pending.recordWrite(player: "spotify", segment: 6)
try pending.flush(stateDirectory: stateDir.path)
check(try String(contentsOfFile: segmentStatePath(player: "spotify", stateDirectory: stateDir.path), encoding: .utf8) == "6", "pending spotify segment")
check(try String(contentsOfFile: segmentStatePath(player: "music", stateDirectory: stateDir.path), encoding: .utf8) == "11", "pending music segment")
check(try String(contentsOfFile: activePlayerStatePath(stateDirectory: stateDir.path), encoding: .utf8) == "music", "write preserves latest active player")
// Redundant set_active for already-persisted active player is a no-op.
check(try pending.recordActive("music") == false, "duplicate set_active skipped")
check(try pending.recordActive("spotify") == true, "changed set_active scheduled")
try pending.flush(stateDirectory: stateDir.path)
check(try String(contentsOfFile: activePlayerStatePath(stateDirectory: stateDir.path), encoding: .utf8) == "spotify", "changed active player persisted")
check(try pending.recordActive("spotify") == false, "post-flush duplicate set_active skipped")
// Explicit activePlayer on write updates active-player when requested.
try pending.recordWrite(player: "music", segment: 14, activePlayer: "music")
try pending.flush(stateDirectory: stateDir.path)
check(try String(contentsOfFile: activePlayerStatePath(stateDirectory: stateDir.path), encoding: .utf8) == "music", "explicit activePlayer on write persisted")

print("RESULT state-store passed=\(checks) failed=0")
