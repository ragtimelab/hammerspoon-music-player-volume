local Players = require("player.players")
local Resolver = require("player.resolver")

local function eq(a, b, label)
    assert(a == b, (label and (label .. ": ") or "") .. tostring(a) .. " ~= " .. tostring(b))
end

return {
    name = "resolver",
    tests = {
        {
            name = "single running player is returned directly",
            run = function()
                local r = Resolver.new({players = Players})
                r:setRunning("spotify", 200)
                local candidates = r:orderedCandidates()
                eq(#candidates, 1, "candidate count")
                eq(candidates[1].id, "spotify", "only running player")
                eq(candidates[1].pid, 200, "pid")
            end,
        },
        {
            name = "playing player wins over paused recently visited player",
            run = function()
                local r = Resolver.new({players = Players})
                r:setRunning("spotify", 200)
                r:setRunning("music", 100)
                r:recordActivation("music")
                local winner = r:selectFromProbe({
                    {player = "music", pid = 100, ok = true, state = "paused"},
                    {player = "spotify", pid = 200, ok = true, state = "playing"},
                })
                eq(winner.id, "spotify", "playing wins over visited paused")
            end,
        },
        {
            name = "when both are paused most recently visited or played wins",
            run = function()
                local r = Resolver.new({players = Players})
                r:setRunning("spotify", 200)
                r:setRunning("music", 100)
                r:recordPlaybackNotification("spotify", {["Player State"] = "Playing"})
                r:recordPlaybackNotification("spotify", {["Player State"] = "Paused"})
                local first = r:selectFromProbe({
                    {player = "spotify", pid = 200, ok = true, state = "paused"},
                    {player = "music", pid = 100, ok = true, state = "paused"},
                })
                eq(first.id, "spotify", "last played wins while music untouched")
                r:recordActivation("music")
                local second = r:selectFromProbe({
                    {player = "music", pid = 100, ok = true, state = "paused"},
                    {player = "spotify", pid = 200, ok = true, state = "paused"},
                })
                eq(second.id, "music", "recently visited app wins when both paused")
            end,
        },
        {
            name = "when both are playing most recent playback event wins",
            run = function()
                local r = Resolver.new({players = Players})
                r:setRunning("music", 100)
                r:setRunning("spotify", 200)
                r:recordPlaybackNotification("music", {["Player State"] = "Playing"})
                r:recordPlaybackNotification("spotify", {["Player State"] = "Playing"})
                local winner = r:selectFromProbe({
                    {player = "music", pid = 100, ok = true, state = "playing"},
                    {player = "spotify", pid = 200, ok = true, state = "playing"},
                })
                eq(winner.id, "spotify", "most recent playback start wins")
            end,
        },
        {
            name = "persisted initialActivePlayer breaks ties before any session events",
            run = function()
                local r = Resolver.new({players = Players, initialActivePlayer = "spotify"})
                r:setRunning("music", 100)
                r:setRunning("spotify", 200)
                local winner = r:selectFromProbe({
                    {player = "spotify", pid = 200, ok = true, state = "paused"},
                    {player = "music", pid = 100, ok = true, state = "stopped"},
                })
                eq(winner.id, "spotify", "persisted active player wins tie")
            end,
        },
        {
            name = "partial probe error does not block healthy playing or preferred player",
            run = function()
                local r = Resolver.new({players = Players, initialActivePlayer = "spotify"})
                r:setRunning("music", 100)
                r:setRunning("spotify", 200)
                local winner = r:selectFromProbe({
                    {player = "spotify", pid = 200, ok = true, state = "paused"},
                    {player = "music", pid = 100, ok = false, error = "not-authorized", code = -1743},
                })
                eq(winner.id, "spotify", "healthy preferred spotify selected")
                eq(r:status().music.lastError, "not-authorized", "music error recorded")
                eq(r:status().spotify.lastError, nil, "spotify error cleared")
            end,
        },
        {
            name = "explicitly visited unauthorized player stays preferred when none are playing",
            run = function()
                local r = Resolver.new({players = Players})
                r:setRunning("music", 100)
                r:setRunning("spotify", 200)
                r:recordActivation("music")
                local winner = r:selectFromProbe({
                    {player = "music", pid = 100, ok = false, error = "not-authorized", code = -1743},
                    {player = "spotify", pid = 200, ok = true, state = "paused"},
                })
                eq(winner.id, "music", "visited music stays selected so its error is surfaced")
            end,
        },
        {
            name = "probe-confirmed playing player retains recency after pausing over previously activated app",
            run = function()
                local r = Resolver.new({players = Players})
                r:setRunning("music", 100)
                r:setRunning("spotify", 200)
                r:recordActivation("music")
                local playingWinner = r:selectFromProbe({
                    {player = "music", pid = 100, ok = true, state = "paused"},
                    {player = "spotify", pid = 200, ok = true, state = "playing"},
                })
                eq(playingWinner.id, "spotify", "playing spotify wins")
                local pausedWinner = r:selectFromProbe({
                    {player = "music", pid = 100, ok = true, state = "paused"},
                    {player = "spotify", pid = 200, ok = true, state = "paused"},
                })
                eq(pausedWinner.id, "spotify", "recently playing spotify stays preferred after pausing")
            end,
        },
        {
            name = "PID replacement increments targetGeneration and clears stale state",
            run = function()
                local r = Resolver.new({players = Players})
                local changed1, _, t1 = r:setRunning("music", 100)
                eq(changed1, true)
                r:recordError("music", "timeout")
                local changedSame = r:setRunning("music", 100)
                eq(changedSame, false)
                local changed2, old2, t2 = r:setRunning("music", 101)
                eq(changed2, true)
                eq(old2.pid, 100)
                eq(t2.pid, 101)
                assert(t2.targetGeneration > t1.targetGeneration, "targetGeneration incremented")
                eq(r:status().music.lastError, nil, "error cleared on relaunch")
            end,
        },
    },
}
