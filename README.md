# MusicPlayerVolume

**Use your own global shortcuts to adjust the active music player's volume (Apple Music or Spotify) while you work in other apps.** macOS system volume and audio from other apps stay at their current levels. You can turn down the music while browsing or writing without switching apps.

## Supported environment

- macOS 15, Hammerspoon 1.1.1, and Apple Music (`Music.app`) and/or the Spotify desktop app
- Intel Macs (`x86_64`) are supported. Apple Silicon has passed automated native builds and files-only installation checks. Interactive testing with Hammerspoon, Music, and Spotify is pending.
- Apple Command Line Tools. Run `xcode-select --install` in Terminal for initial setup.

## Automatic player detection

When both Apple Music and Spotify are open, `MusicPlayerVolume` automatically picks the target player without background polling:

1. If only one supported player is running, it targets that player immediately.
2. If both are running and one is currently playing, it targets the playing app.
3. If both are paused/stopped (or both are playing), it targets the most recently played or visited (activated) app, falling back to the last active player.
4. While holding a volume key, key repeats stay locked to the player selected when the press began.

## Installation

Open `Install-v<version>.txt` for the version you want on the [official releases page](https://github.com/ragtimelab/hammerspoon-music-player-volume/releases). Paste the command block into Terminal once to download that version's source, verify its SHA-256 checksum, and build and install it on your Mac.

### Migrating from `SpotifyVolume`

If you previously installed `SpotifyVolume`, detach it before configuring `MusicPlayerVolume` so global shortcuts do not conflict:

1. Run `"$HOME/Library/Application Support/Hammerspoon/SpotifyVolume/spotify-volume" uninstall`
2. Choose **Reload Config** in Hammerspoon
3. Install `MusicPlayerVolume` and run `configure`

## Shortcut setup

Set up the shortcuts after installation or resume setup later with `configure`. Press your volume-down and volume-up shortcuts once each, review the proposed Hammerspoon configuration, and apply it. Choose **Reload Config** from the Hammerspoon menu, confirm activation with `status --after-reload`, and test both shortcuts.

There are no default shortcuts. One setup on an Apple Magic Keyboard with Numeric Keypad assigns `fn`+F11 and `fn`+F12 to music player volume and uses F11 and F12 alone for macOS system volume. The behavior depends on your keyboard and macOS function-key settings.

Player volume has 16 steps. Hold a shortcut to repeat the adjustment one step at a time. A volume HUD appears on supported setups. Grant Automation permission in macOS Privacy & Security → Automation for each player you use (Music and/or Spotify).

## Management

```sh
"$HOME/Library/Application Support/Hammerspoon/MusicPlayerVolume/music-player-volume" status
"$HOME/Library/Application Support/Hammerspoon/MusicPlayerVolume/music-player-volume" configure
"$HOME/Library/Application Support/Hammerspoon/MusicPlayerVolume/music-player-volume" rollback
"$HOME/Library/Application Support/Hammerspoon/MusicPlayerVolume/music-player-volume" uninstall
```

To update, run the installation command from the new release. Uninstalling retains state and verified releases. To delete state, use `uninstall --purge-state`.

## Development

Local development and CI verification require Command Line Tools, Lua or LuaJIT, and ripgrep. Run `make verify` to verify the project and `make package` to package committed source for distribution.

[Architecture](docs/architecture.md) · [Deployment](docs/deployment.md) · [Compatibility](docs/compatibility.md) · [Troubleshooting](docs/troubleshooting.md) · [MIT](LICENSE)
