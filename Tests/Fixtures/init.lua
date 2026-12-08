require("hs.ipc")

hs.loadSpoon("MusicPlayerVolume")

spoon.MusicPlayerVolume:bindHotkeys({
    down = {{}, "f11"},
    up = {{}, "f12"},
})

spoon.MusicPlayerVolume:start()

-- Unrelated configuration must survive installation and removal.
hs.hotkey.bind({}, "f5", function() end)
