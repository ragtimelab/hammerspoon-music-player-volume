# Compatibility

Public releases support native Intel Macs with macOS 15 and Hammerspoon 1.1.1
with Apple Music (`Music.app`) and/or Spotify Desktop. Apple Silicon source
builds and files-only lifecycle checks run in CI. Interactive Hammerspoon,
Music, and Spotify acceptance on Apple Silicon is pending.

Install Hammerspoon and Apple Command Line Tools before running the published
installation command, along with Apple Music and/or Spotify Desktop. The
installer builds its Swift helpers directly on the host.

The system-like HUD uses a private Apple XPC service and can change across OS
updates. Volume control has a separate helper and remains usable when HUD
display fails. Automation permissions for Apple Music and Spotify are granted
separately by the user in macOS Privacy & Security → Automation.
