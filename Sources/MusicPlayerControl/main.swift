import AppKit
import Foundation
import Darwin
import MusicPlayerControlCore

// A separate process owns synchronous Apple events. Never run these on the
// Hammerspoon Lua thread. No application launch API is used here.
struct Target: Decodable {
    let player: String
    let bundleID: String
    let pid: Int32
    let targetGeneration: Int?
}

struct Request: Decodable {
    let id: Int
    let generation: Int
    let operation: String
    let player: String?
    let bundleID: String?
    let pid: Int32?
    let targetGeneration: Int?
    let targets: [Target]?
    let value: Int?
}

func code(_ string: String) -> UInt32 {
    string.utf8.reduce(0) { ($0 << 8) | UInt32($1) }
}

func fail(_ message: String, _ number: Int = 1) -> NSError {
    NSError(domain: "MusicPlayerControl", code: number,
            userInfo: [NSLocalizedDescriptionKey: message])
}

func output(_ object: [String: Any]) {
    do {
        let data = try JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])
        try FileHandle.standardOutput.write(contentsOf: data + Data([10]))
    } catch { exit(74) }
}

struct LaunchRecord {
    let pid: Int32
    let bundleID: String
    let launchDate: Date?
}

var knownGenerations: [Int: LaunchRecord] = [:]
var knownPIDs: [Int32: LaunchRecord] = [:]

func verifiedApplication(player: String, bundleID: String, pid: Int32, targetGeneration: Int?) throws -> NSRunningApplication {
    try validatePlayer(player, bundleID: bundleID)
    guard let app = NSRunningApplication(processIdentifier: pid),
          app.bundleIdentifier == bundleID, !app.isTerminated else {
        throw fail("player-not-running")
    }
    if let targetGeneration {
        if let known = knownGenerations[targetGeneration] {
            guard known.pid == pid && known.bundleID == bundleID && known.launchDate == app.launchDate else {
                throw fail("player-generation-changed")
            }
        } else {
            if knownGenerations.count > 64 { knownGenerations.removeAll(keepingCapacity: true) }
            knownGenerations[targetGeneration] = LaunchRecord(pid: pid, bundleID: bundleID, launchDate: app.launchDate)
        }
    } else if let known = knownPIDs[pid] {
        guard known.bundleID == bundleID && known.launchDate == app.launchDate else {
            throw fail("player-generation-changed")
        }
    } else {
        if knownPIDs.count > 64 { knownPIDs.removeAll(keepingCapacity: true) }
        knownPIDs[pid] = LaunchRecord(pid: pid, bundleID: bundleID, launchDate: app.launchDate)
    }
    return app
}

func propertySpecifier(_ propCode: String) throws -> NSAppleEventDescriptor {
    let property = NSAppleEventDescriptor.record()
    property.setDescriptor(NSAppleEventDescriptor(typeCode: code("prop")), forKeyword: code("want"))
    property.setDescriptor(NSAppleEventDescriptor(enumCode: code("prop")), forKeyword: code("form"))
    property.setDescriptor(NSAppleEventDescriptor(typeCode: code(propCode)), forKeyword: code("seld"))
    property.setDescriptor(NSAppleEventDescriptor.null(), forKeyword: code("from"))
    guard let specifier = property.coerce(toDescriptorType: code("obj ")) else {
        throw fail("property-specifier")
    }
    return specifier
}

func volumeEvent(player: String, bundleID: String, pid: Int32, targetGeneration: Int?, value: Int?) throws -> Int {
    _ = try verifiedApplication(player: player, bundleID: bundleID, pid: pid, targetGeneration: targetGeneration)
    let specifier = try propertySpecifier("pVol")
    let event = NSAppleEventDescriptor(eventClass: code("core"),
        eventID: code(value == nil ? "getd" : "setd"),
        targetDescriptor: NSAppleEventDescriptor(processIdentifier: pid),
        returnID: -1, transactionID: 0)
    event.setParam(specifier, forKeyword: code("----"))
    if let value {
        guard (0...100).contains(value) else { throw fail("invalid-volume") }
        event.setParam(NSAppleEventDescriptor(int32: Int32(value)), forKeyword: code("data"))
    }
    let reply = try event.sendEvent(options: [.waitForReply, .neverInteract], timeout: 120)
    if let error = reply.paramDescriptor(forKeyword: code("errn")), error.int32Value != 0 {
        throw fail(reply.paramDescriptor(forKeyword: code("errs"))?.stringValue ?? "apple-event-error", Int(error.int32Value))
    }
    if let value { return value }
    guard let result = reply.paramDescriptor(forKeyword: code("----")),
          let integer = result.coerce(toDescriptorType: code("long")) else { throw fail("invalid-volume-reply") }
    let volume = Int(integer.int32Value)
    guard (0...100).contains(volume) else { throw fail("invalid-volume-reply") }
    return volume
}

func playerStateEvent(player: String, bundleID: String, pid: Int32, targetGeneration: Int?) throws -> String {
    _ = try verifiedApplication(player: player, bundleID: bundleID, pid: pid, targetGeneration: targetGeneration)
    let specifier = try propertySpecifier("pPlS")
    let event = NSAppleEventDescriptor(eventClass: code("core"),
        eventID: code("getd"),
        targetDescriptor: NSAppleEventDescriptor(processIdentifier: pid),
        returnID: -1, transactionID: 0)
    event.setParam(specifier, forKeyword: code("----"))
    let reply = try event.sendEvent(options: [.waitForReply, .neverInteract], timeout: 5)
    if let error = reply.paramDescriptor(forKeyword: code("errn")), error.int32Value != 0 {
        throw fail(reply.paramDescriptor(forKeyword: code("errs"))?.stringValue ?? "apple-event-error", Int(error.int32Value))
    }
    guard let result = reply.paramDescriptor(forKeyword: code("----")) else {
        throw fail("invalid-state-reply")
    }
    switch result.enumCodeValue {
    case code("kPSP"): return "playing"
    case code("kPSp"): return "paused"
    case code("kPSS"): return "stopped"
    case code("kPSF"): return "fast_forwarding"
    case code("kPSR"): return "rewinding"
    default: return "unknown"
    }
}

let args = CommandLine.arguments
if args.count == 2 && args[1] == "--version" {
    output(["buildID": compiledBuildID, "protocolVersion": 1]); exit(0)
}
guard args.count == 4, args[1] == "--server" else { exit(64) }
let stateDirectory = args[2]
var isDirectory: ObjCBool = false
guard FileManager.default.fileExists(atPath: stateDirectory, isDirectory: &isDirectory),
      isDirectory.boolValue else { exit(64) }
guard args[3] == compiledBuildID else { exit(65) }
let buildID = compiledBuildID

var singletonContext = CFMessagePortContext(version: 0, info: nil, retain: nil, release: nil, copyDescription: nil)
let singletonCallback: CFMessagePortCallBack = { _, _, _, _ in nil }
guard let singletonPort = CFMessagePortCreateLocal(kCFAllocatorDefault,
    "io.github.ragtimelab.hammerspoon-music-player-volume.control" as CFString,
    singletonCallback, &singletonContext, nil) else {
    output(["busy": true]); exit(75)
}

let stateQueue = DispatchQueue(label: "music-player-control.state")
var pendingSave: DispatchWorkItem?
var dirtySegments: [String: Int] = [:]
var dirtyActivePlayer: String?

func flushState() throws {
    pendingSave?.cancel()
    pendingSave = nil
    let segments = dirtySegments
    for (player, segment) in segments {
        try persistSegment(segment, player: player, stateDirectory: stateDirectory)
        dirtySegments.removeValue(forKey: player)
    }
    if let active = dirtyActivePlayer {
        try persistActivePlayer(active, stateDirectory: stateDirectory)
        dirtyActivePlayer = nil
    }
}

func scheduleSave() {
    pendingSave?.cancel()
    let work = DispatchWorkItem {
        do { try flushState() }
        catch {
            let message = "state-save-failed: \(error)\n"
            try? FileHandle.standardError.write(contentsOf: Data(message.utf8))
        }
    }
    pendingSave = work
    stateQueue.asyncAfter(deadline: .now() + 0.25, execute: work)
}

signal(SIGTERM, SIG_IGN)
let termination = DispatchSource.makeSignalSource(signal: SIGTERM, queue: stateQueue)
termination.setEventHandler {
    do { try flushState(); exit(0) }
    catch { exit(74) }
}
termination.resume()
signal(SIGPIPE, SIG_IGN)

output(["ready": 1, "buildID": buildID, "pid": Int(getpid())])
var buffer = Data()
var lastID = 0
var expectedGeneration: Int?

do {
    while true {
        let chunk = try readPipeChunk(STDIN_FILENO)
        if chunk.isEmpty {
            // Parent reload/exit closes stdin. Persist successful writes even
            // when Lua was torn down before it could send the release barrier.
            try stateQueue.sync { try flushState() }
            break
        }
        buffer.append(chunk)
        guard buffer.count <= 65536 else { throw fail("frame-too-large") }
        while let end = buffer.firstIndex(of: 10) {
            let line = Data(buffer[..<end])
            buffer.removeSubrange(...end)
            let request = try JSONDecoder().decode(Request.self, from: line)
            guard request.id > lastID else { throw fail("invalid-request-identity") }
            if let expectedGeneration {
                guard expectedGeneration == request.generation else { throw fail("invalid-generation") }
            } else { expectedGeneration = request.generation }
            lastID = request.id
            var response: [String: Any] = ["id": request.id, "generation": request.generation]
            do {
                switch request.operation {
                case "write":
                    guard let player = request.player else { throw fail("missing-player") }
                    guard let segment = request.value else { throw fail("missing-segment") }
                    try validatePlayer(player)
                    try stateQueue.sync {
                        dirtySegments[player] = segment
                        dirtyActivePlayer = player
                        try flushState()
                    }
                case "set_active":
                    guard let player = request.player else { throw fail("missing-player") }
                    try validatePlayer(player)
                    try stateQueue.sync {
                        dirtyActivePlayer = player
                        try flushState()
                    }
                case "probe":
                    guard let targets = request.targets, !targets.isEmpty else {
                        throw fail("missing-targets")
                    }
                    var states: [[String: Any]] = []
                    for target in targets {
                        var entry: [String: Any] = [
                            "player": target.player,
                            "bundleID": target.bundleID,
                            "pid": Int(target.pid),
                        ]
                        do {
                            let state = try playerStateEvent(
                                player: target.player,
                                bundleID: target.bundleID,
                                pid: target.pid,
                                targetGeneration: target.targetGeneration
                            )
                            entry["ok"] = true
                            entry["state"] = state
                        } catch {
                            let nsError = error as NSError
                            entry["ok"] = false
                            entry["error"] = nsError.localizedDescription
                            entry["code"] = nsError.code
                        }
                        states.append(entry)
                    }
                    response["states"] = states
                case "get":
                    guard let player = request.player,
                          let bundleID = request.bundleID,
                          let pid = request.pid else {
                        throw fail("missing-target")
                    }
                    response["value"] = try volumeEvent(
                        player: player,
                        bundleID: bundleID,
                        pid: pid,
                        targetGeneration: request.targetGeneration,
                        value: nil
                    )
                case "set":
                    guard let player = request.player,
                          let bundleID = request.bundleID,
                          let pid = request.pid else {
                        throw fail("missing-target")
                    }
                    guard let value = request.value else { throw fail("missing-volume") }
                    response["value"] = try volumeEvent(
                        player: player,
                        bundleID: bundleID,
                        pid: pid,
                        targetGeneration: request.targetGeneration,
                        value: value
                    )
                    let segment = (value * 16 + 50) / 100
                    stateQueue.sync {
                        dirtySegments[player] = segment
                        dirtyActivePlayer = player
                        scheduleSave()
                    }
                default:
                    throw fail("invalid-operation")
                }
                response["ok"] = true
            } catch {
                response["ok"] = false
                response["error"] = (error as NSError).localizedDescription
                response["code"] = (error as NSError).code
            }
            output(response)
        }
    }
} catch {
    try? stateQueue.sync { try flushState() }
    output(["fatal": (error as NSError).localizedDescription]); exit(65)
}
