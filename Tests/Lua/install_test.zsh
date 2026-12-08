#!/bin/zsh
set -euo pipefail
repository_root=${0:A:h:h:h}
test_root=$(mktemp -d "${TMPDIR:-/tmp}/music-player-volume-install-test.XXXXXX")
trap 'find "$test_root" -depth -delete' EXIT
mkdir -p "$test_root/source/scripts" "$test_root/config"
cp "$repository_root/scripts/lifecycle.rb" "$test_root/source/scripts/"
printf '%s\n' 'hs.hotkey.bind({}, "f5", function() end)' > "$test_root/original.lua"
cp "$test_root/original.lua" "$test_root/config/init.lua"
cat > "$test_root/source/scripts/build" <<'BUILD'
#!/bin/zsh
set -euo pipefail
/usr/bin/ditto "$TEST_ARTIFACT" "$1"
BUILD
chmod +x "$test_root/source/scripts/build"
export TEST_ARTIFACT="$repository_root/.build/artifacts"
export HMPV_INSTALL_ROOT="$test_root/install"
export HMPV_HAMMERSPOON_DIR="$test_root/config"
manager="$test_root/source/scripts/lifecycle.rb"
run() { /usr/bin/ruby "$manager" "$@"; }
link="$HMPV_HAMMERSPOON_DIR/Spoons/MusicPlayerVolume.spoon"

run install --files-only
active=$(readlink "$link")
cmp "$test_root/original.lua" "$test_root/config/init.lua"
[[ "$(run status)" == *'installed, inactive'* ]]
[[ -x "$HMPV_INSTALL_ROOT/music-player-volume" ]]
run install --files-only
[[ "$(readlink "$link")" == "$active" ]]

# The actual configure and recovery path, with a synthetic keyboard selection.
/usr/bin/ruby - "$manager" <<'RUBY'
require ARGV.fetch(0)
class TestLifecycle < Lifecycle
  def interactive?; true; end
  def yes?(_prompt); true; end
  def capture_selection(_target, _arguments)
    JSON.generate({
      "down" => {"modifiers" => ["ctrl"], "keyCode" => 34, "label" => "Ctrl + I"},
      "up" => {"modifiers" => ["ctrl"], "keyCode" => 31, "label" => "Ctrl + O"},
    })
  end
end
config = File.join(ENV.fetch("HMPV_HAMMERSPOON_DIR"), "init.lua")
root = ENV.fetch("HMPV_INSTALL_ROOT")
original = File.binread(config)
TestLifecycle.new.run("configure", [])
raise "Managed loader missing" unless File.read(config).include?(Lifecycle::MANAGED)
backup = Dir.glob(File.join(root, "state/init-backup-*.lua")).fetch(0)
raise "Incorrect backup" unless File.binread(backup) == original
raise "Unsafe backup mode" unless (File.stat(backup).mode & 0o777) == 0o600
TestLifecycle.new.run("rollback", [])
raise "Configuration was not restored" unless File.binread(config) == original
raise "New keys were not removed" if File.exist?(File.join(root, "state/hotkeys.json"))
referent = "#{config}.managed"
File.rename(config, referent)
File.symlink(referent, config)
TestLifecycle.new.run("configure", [])
raise "Symlink was replaced" unless File.symlink?(config)
raise "Referent was edited" unless File.binread(referent) == original
TestLifecycle.new.run("rollback", [])
File.unlink(config)
File.rename(referent, config)

RUBY

# A release must be rejected before reuse when local verification fails.
printf '\n-- harmless integrity test edit\n' >> "$active/init.lua"
if run install --files-only; then
    print -u2 "Damaged release accepted"
    exit 1
fi
cp "$TEST_ARTIFACT/MusicPlayerVolume.spoon/init.lua" "$active/init.lua"
touch "$active/extra.log"
if run status; then
    print -u2 "Unexpected release file accepted"
    exit 1
fi
unlink "$active/extra.log"
run uninstall
[[ ! -e "$link" && ! -L "$link" ]]
cmp "$test_root/original.lua" "$test_root/config/init.lua"
run install --files-only
mkdir -p "$HMPV_INSTALL_ROOT/state"

# Multi-player status output branches (waiting, ready, partial player error, sync failure).
/usr/bin/ruby - "$manager" "$active" <<'RUBY'
require ARGV.fetch(0)
require "stringio"

active_bundle = ARGV.fetch(1)
build_id = File.basename(File.dirname(active_bundle))
state_dir = File.join(ENV.fetch("HMPV_INSTALL_ROOT"), "state")
runtime_path = File.join(state_dir, "runtime.json")

class StatusTestLifecycle < Lifecycle
  def live_process?(pid, name, _parent = nil, _path = nil)
    (pid == 4000 && name == "Hammerspoon") || (pid == 4001 && name == "music-player-control")
  end
end

def capture_status(runtime_path, payload)
  File.write(runtime_path, JSON.generate(payload))
  out = StringIO.new
  previous = $stdout
  $stdout = out
  begin
    StatusTestLifecycle.new.run("status", [])
  ensure
    $stdout = previous
  end
  out.string
end

base = {
  "buildID" => build_id,
  "hammerspoonPID" => 4000,
  "started" => true,
  "control" => {"ready" => true, "pid" => 4001},
  "volume" => {"synchronized" => true},
}

waiting = capture_status(runtime_path, base.merge("anyRunning" => false, "players" => {}))
raise "Waiting status mismatch: #{waiting}" unless waiting.include?("waiting for a supported music player (Music or Spotify)")

ready = capture_status(runtime_path, base.merge(
  "anyRunning" => true,
  "activePlayer" => "music",
  "players" => {
    "music" => {"name" => "Music", "running" => true, "state" => "playing"},
    "spotify" => {"name" => "Spotify", "running" => true, "state" => "paused"},
  }
))
raise "Ready status mismatch: #{ready}" unless
  ready.include?("Volume control ready (target: Music; running: Music (playing), Spotify (paused)).")

partial_err = capture_status(runtime_path, base.merge(
  "anyRunning" => true,
  "activePlayer" => "music",
  "players" => {
    "music" => {"name" => "Music", "running" => true, "state" => "playing"},
    "spotify" => {"name" => "Spotify", "running" => true, "lastError" => "not-authorized"},
  }
))
raise "Partial error status mismatch: #{partial_err}" unless
  partial_err.include?("Volume control ready (target: Music") &&
  partial_err.include?("  Spotify: not-authorized")

sync_fail = capture_status(runtime_path, base.merge(
  "anyRunning" => true,
  "activePlayer" => "spotify",
  "volume" => {"synchronized" => false, "lastError" => "apple-event-error"},
  "players" => {
    "spotify" => {"name" => "Spotify", "running" => true, "lastError" => "apple-event-error"},
  }
))
raise "Sync failure status mismatch: #{sync_fail}" unless
  sync_fail.include?("Player synchronization pending or failed (target: Spotify).") &&
  sync_fail.include?("Player Automation or worker error: apple-event-error")
RUBY

printf '10' > "$HMPV_INSTALL_ROOT/state/segment-music"
printf '6' > "$HMPV_INSTALL_ROOT/state/segment-spotify"
printf 'music' > "$HMPV_INSTALL_ROOT/state/active-player"
run uninstall --purge-state
[[ ! -e "$HMPV_INSTALL_ROOT/state/segment-music" ]]
[[ ! -e "$HMPV_INSTALL_ROOT/state/segment-spotify" ]]
[[ ! -e "$HMPV_INSTALL_ROOT/state/active-player" ]]
print "PASS files-only install, release reuse checks, integrity failure and uninstall"
