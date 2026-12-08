# Troubleshooting

Use the installed `music-player-volume status` command from the path in the README.
It reports the active target player, running players, and any per-player
Automation or worker errors. If it reports that activation is pending, select
**Reload Config** in Hammerspoon and run `status --after-reload`. Shortcut setup
can be resumed with `configure`.

If an enabled macOS or Hammerspoon shortcut conflicts, the installer keeps the
other chosen key available for retry. If migrating from `SpotifyVolume`, detach
the old Spoon first (`spotify-volume uninstall` followed by **Reload Config**).
Test both new keys while another app is frontmost. The system volume should stay
unchanged.

If Apple Music or Spotify is open but volume synchronization fails, make sure
Hammerspoon has Accessibility access and check macOS Privacy & Security →
Automation for both Music and Spotify control requests. If the HUD shows an
error but volume still changes, the macOS HUD service may be unavailable. The
HUD is independent of player volume control.

Use the version-specific install command to update. Use `rollback` to cancel a
pending change or select the previous verified release, then reload Hammerspoon.
