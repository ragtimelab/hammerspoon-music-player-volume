# Architecture

## Component boundaries

`MusicPlayerVolume.spoon` integrates with Hammerspoon and handles global shortcut events at runtime across supported desktop music players (Apple Music `com.apple.Music` and Spotify `com.spotify.client`, defined in `player/players.lua`). Three Swift executables provide native integration.

- `music-player-control` stays alive while any supported player is running and sends serial Apple events targeting each player's validated PID (`pPlS` for playback state probing and `pVol` for 0–100 volume reads/writes).
- `music-player-osd` presents the volume HUD and plays its feedback sound.
- `music-player-volume-keys` captures the user's chosen shortcuts during configuration.

```text
Configured shortcut (for example, F11/F12)
  → hs.hotkey pressed/repeat/released callback
  → player.runtime (app watcher + distributed notifications + resolver)
  → player.controller (16-step FIFO + gesture target lock)
  → player.transport (persistent JSON-Lines worker)
  → music-player-control (serial Apple events targeting validated player PID)
  → Apple Music / Spotify sound volume

controller
  → OSD supervisor
  → persistent music-player-osd --server
  → com.apple.OSDUIHelper
```

The controller commits its per-player volume state and requests a HUD update only after a confirmed player write. The OSD supervisor handles HUD helper failures with bounded restarts while player volume control continues independently.

## Automatic target selection

- Supported players are defined in `player/players.lua` (Lua runtime metadata and distributed notification names) and enforced by the compiled allowlist in `Sources/MusicPlayerControlCore/StateStore.swift` (`allowedPlayers`).
- Watchers (`hs.application.watcher` for launch/terminate/activate and `hs.distributednotifications` for `com.apple.Music.playerInfo`, `com.apple.iTunes.playerInfo`, and `com.spotify.client.PlaybackStateChanged`) start before taking the initial running-app snapshot. No periodic polling timer (`hs.timer.doEvery`) is used.
- When only one supported player is running, `pressed` targets it directly without probing.
- When multiple supported players are running, `pressed` sends a single read-only `probe` request (`pPlS`, 5-second Apple event timeout per target) so a stalled or unauthorized background player cannot block the active player:
  1. Confirmed `playing` (`kPSP`) wins (ties broken by most recent playback notification / activation).
  2. Otherwise, the most recently played or visited (activated) running player wins, falling back to the persisted `active-player` and registry order.
- Once resolved on `pressed`, the target stays locked for all `repeated` callbacks of that gesture.

## HUD helper lifecycle

- Start watchers before taking the initial process snapshot.
- The helper's desired state is running while at least one supported player PID exists.
- When all supported players exit, request a graceful shutdown through stdin EOF and terminate the helper if it is still running after 250 ms.
- After helper crashes, retry with backoffs of 0.25, 1, and 4 seconds, then enter the fault state if the retries are exhausted.
- `BUSY` conflicts use the same retry budget, and `READY` must arrive within 5 seconds.
- Reset the failure count after 30 seconds of stable operation.
- A `CFMessagePort` singleton prevents two servers from running simultaneously during a reload race.

## HUD protocol

```text
READY 1 <buildID>
SHOW 0
OK 0
BUSY
ERR <code> <message>
```

`OK <segment>` acknowledges that the helper accepted the HUD request. The XPC display request is asynchronous, so rendering remains unconfirmed.

If Lua and the helper use different protocol versions, the supervisor stops the helper and follows its restart policy.

## Player control worker and state

`music-player-control` handles `probe`, `get`, `set`, `write`, and `set_active` over JSON Lines.
It validates each request's `id`, `generation`, and `operation`, verifies that `player` and `bundleID` match the allowed player registry, and checks `NSRunningApplication(processIdentifier:)` liveness, bundle identifier, and per-generation `launchDate` before sending any Apple event. Responses echo `id` and `generation` and include `ok` with `value`, `states`, or `error` and `code`. Lua waits for a response before sending the next frame, because `hs.task:setInput` replaces input that has yet to be sent. The input FIFO holds up to 4096 entries and the receive buffer holds up to 64 KiB.

Each `get`/`set` command has a 120-second Apple event timeout (125-second parent watchdog); read-only `probe` commands use a 5-second Apple event timeout per target with a parent watchdog scaled to the target count (`max(15, targets * 5 + 5)` seconds). A player may still complete a timed-out write, so the controller avoids resending writes, blocks repeats from the failed press, and reads actual volume on the next fresh press. Exiting or replacing the targeted player's PID invalidates the controller generation so stale responses cannot commit state, while unrelated background player launches/exits do not interrupt an active gesture or enqueue a blocking `probe` during a hold.

The worker persists confirmed per-player segments (`segment-music`, `segment-spotify`) and `active-player` inside the state directory on a separate queue with a 250 ms debounce and deduplication for unchanged `active-player` updates. A release-triggered `write` flushes pending segments without clobbering a newer `active-player`; EOF or SIGTERM flushes all dirty state. Files are created with `O_EXCL`, `O_NOFOLLOW`, and mode `0600`, checking `fsync`, `close`, and `rename`.

## References

- [Apple NSEvent keyRepeatDelay](https://developer.apple.com/documentation/appkit/nsevent/keyrepeatdelay)
- [Hammerspoon 1.1.1 hotkey implementation](https://github.com/Hammerspoon/hammerspoon/blob/1.1.1/extensions/hotkey/libhotkey.m)
- [hs.task input and streaming callbacks](https://www.hammerspoon.org/docs/hs.task.html)
- [Apple PID descriptor](https://developer.apple.com/documentation/foundation/nsappleeventdescriptor/init(processidentifier:))
- [Sending Apple events](https://developer.apple.com/documentation/foundation/nsappleeventdescriptor/sendevent(options:timeout:))
- [AppleScript timeouts and cancellation](https://developer.apple.com/library/archive/documentation/AppleScript/Conceptual/AppleScriptLangGuide/reference/ASLR_control_statements.html)
