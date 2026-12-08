import Foundation
import MusicPlayerOSDCore

let arguments = CommandLine.arguments

guard arguments.count == 2 else {
    writeLine("Usage: music-player-osd <0-16> | --server | --version", to: .standardError)
    exit(64)
}

switch arguments[1] {
case "--version":
    writeLine("music-player-osd \(musicPlayerOSDVersion) protocol=\(musicPlayerOSDProtocolVersion) build=\(musicPlayerOSDBuildID)")
    exit(EXIT_SUCCESS)
case "--server":
    guard let server = HUDServer() else {
        writeLine("BUSY")
        exit(75)
    }
    server.run()
default:
    guard let segment = parseSegment(arguments[1]) else {
        writeLine("Usage: music-player-osd <0-16> | --server | --version", to: .standardError)
        exit(64)
    }
    runOneShot(segment: segment)
}
