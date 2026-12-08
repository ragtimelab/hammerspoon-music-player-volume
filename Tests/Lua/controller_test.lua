local C = require("player.controller")
local function eq(a, b) assert(a == b, tostring(a) .. " ~= " .. tostring(b)) end

local function context()
    local x = {
        volumes = {spotify = 50, music = 25},
        targets = {
            spotify = {id = "spotify", bundleID = "com.spotify.client", pid = 100, targetGeneration = 1},
            music = {id = "music", bundleID = "com.apple.Music", pid = 200, targetGeneration = 2},
        },
        resolved = "spotify",
        running = true,
        requests = {},
        shows = {},
        writes = {},
        sets = {},
        timers = {},
    }
    x.c = C.new({
        player = {
            isRunning = function() return x.running end,
            resolveTarget = function(cb)
                if x.asyncResolve then
                    x.requests[#x.requests + 1] = {kind = "resolve", cb = cb}
                else
                    cb(true, x.targets[x.resolved])
                end
            end,
            getVolume = function(target, cb)
                x.requests[#x.requests + 1] = {kind = "get", target = target, cb = cb}
            end,
            setVolume = function(target, value, cb)
                x.requests[#x.requests + 1] = {kind = "set", target = target, value = value, cb = cb}
            end,
        },
        store = {
            read = function(id) return id == "music" and 4 or 8 end,
            write = function(id, v, cb)
                x.writes[#x.writes + 1] = {player = id, segment = v}
                cb(not x.failWrite, "disk-error")
            end,
        },
        osd = {show = function(v) x.shows[#x.shows + 1] = v end},
        timerFactory = function(delay, cb)
            local t = {delay = delay, cb = cb, stop = function(self) self.stopped = true end}
            x.timers[#x.timers + 1] = t
            return t
        end,
        playerIDs = {"music", "spotify"},
        initialActivePlayer = "spotify",
    })
    function x:reply(ok)
        local r = table.remove(self.requests, 1)
        assert(r, "no pending request")
        if ok == false then r.cb(false, nil, "failure"); return end
        if r.kind == "resolve" then
            r.cb(true, self.targets[self.resolved])
            return
        end
        if r.kind == "set" then
            self.volumes[r.target.id] = r.value
            self.sets[#self.sets + 1] = {player = r.target.id, value = r.value}
        end
        r.cb(true, self.volumes[r.target.id])
    end
    function x:drain() while #self.requests > 0 do self:reply() end end
    return x
end

return {
    name = "controller",
    tests = {
        {
            name = "all original segment mappings round trip",
            run = function()
                local expected = {0, 6, 13, 19, 25, 31, 38, 44, 50, 56, 63, 69, 75, 81, 88, 94, 100}
                for n = 0, 16 do
                    eq(C.segmentToVolume(n), expected[n + 1])
                    eq(C.volumeToSegment(expected[n + 1]), n)
                end
                eq(C.clampSegment(-1), 0)
                eq(C.clampSegment(17), 16)
            end,
        },
        {
            name = "press and repeats return before player replies and preserve FIFO after release",
            run = function()
                local x = context()
                x.c:pressed(1)
                for _ = 1, 4 do x.c:repeated(1) end
                x.c:released()
                eq(#x.requests, 1)
                eq(#x.shows, 0)
                x:drain()
                eq(x.volumes.spotify, 81)
                eq(#x.sets, 5)
                eq(x.writes[1].player, "spotify")
                eq(x.writes[1].segment, 13)
                for n = 1, 5 do eq(x.shows[n], 8 + n) end
                eq(x.c:repeated(1), false)
            end,
        },
        {
            name = "gesture stays locked to initial target across repeats even if active preference changes",
            run = function()
                local x = context()
                x.resolved = "spotify"
                x.c:pressed(1)
                x.resolved = "music"
                x.c:repeated(1)
                x.c:repeated(1)
                x.c:released()
                x:drain()
                eq(#x.sets, 3)
                for i = 1, 3 do eq(x.sets[i].player, "spotify") end
                eq(x.volumes.spotify, 69)
                eq(x.volumes.music, 25)
                -- Next fresh press picks up Music.app cleanly.
                x.c:pressed(1)
                x.c:released()
                x:drain()
                eq(x.volumes.music, 31)
                eq(x.c:status().activePlayer, "music")
                eq(x.c:status().segments.spotify, 11)
                eq(x.c:status().segments.music, 5)
            end,
        },
        {
            name = "press failure cannot apply stale cached repeats",
            run = function()
                local x = context()
                x.volumes.spotify = 90
                x.c:pressed(-1)
                x.c:repeated(-1)
                x.c:released()
                x:reply(false)
                eq(x.volumes.spotify, 90)
                eq(#x.sets, 0)
                eq(#x.shows, 0)
                x.c:pressed(-1)
                x:drain()
                eq(x.volumes.spotify, 81)
            end,
        },
        {
            name = "uncertain write is never retried and next press resynchronizes",
            run = function()
                local x = context()
                x.c:pressed(1)
                x.c:repeated(1)
                x:reply()
                x.volumes.spotify = 56
                x:reply(false)
                eq(#x.requests, 0)
                eq(#x.shows, 0)
                x.c:released()
                x.c:pressed(1)
                x:drain()
                eq(x.volumes.spotify, 63)
            end,
        },
        {
            name = "alternating input order and independent press resynchronization",
            run = function()
                local x = context()
                x.c:pressed(1)
                x.c:repeated(-1)
                x.c:released()
                x.c:pressed(-1)
                x:drain()
                eq(x.shows[1], 9)
                eq(x.shows[2], 8)
                eq(x.shows[3], 7)
            end,
        },
        {
            name = "boundaries retain HUD without redundant writes",
            run = function()
                for _, volume in ipairs({0, 100}) do
                    local x = context()
                    x.volumes.spotify = volume
                    local d = volume == 0 and -1 or 1
                    x.c:pressed(d)
                    x.c:repeated(d)
                    x:drain()
                    eq(#x.sets, 0)
                    eq(#x.shows, 2)
                end
            end,
        },
        {
            name = "near-boundary values reach the actual endpoint before updating HUD",
            run = function()
                for _, volume in ipairs({1, 2, 3, 97, 98, 99}) do
                    local x = context()
                    x.volumes.spotify = volume
                    local d = volume < 50 and -1 or 1
                    local endpoint = d < 0 and 0 or 100
                    local segment = d < 0 and 0 or 16
                    x.c:pressed(d)
                    x.c:repeated(d)
                    x.c:released()
                    x:reply()
                    eq(x.volumes.spotify, volume)
                    eq(#x.shows, 0)
                    eq(x.requests[1].kind, "set")
                    eq(x.requests[1].value, endpoint)
                    x:drain()
                    eq(x.volumes.spotify, endpoint)
                    eq(#x.sets, 1)
                    eq(#x.shows, 2)
                    eq(x.shows[1], segment)
                    eq(x.shows[2], segment)
                    eq(#x.writes, 1)
                    eq(x.writes[1].segment, segment)
                end
            end,
        },
        {
            name = "off-grid midrange presses retain the nearest-segment step",
            run = function()
                local x = context()
                x.volumes.spotify = 42
                x.c:pressed(1)
                x:drain()
                eq(x.volumes.spotify, 50)
                eq(x.shows[1], 8)
            end,
        },
        {
            name = "unrelated player exit does not interrupt active gesture while targeted exit invalidates it",
            run = function()
                local x = context()
                x.resolved = "spotify"
                x.c:pressed(1)
                x:reply() -- getVolume completes, setVolume in flight
                eq(x.c:playerStopped("music"), false)
                x:reply() -- setVolume commits despite music exiting
                eq(#x.shows, 1)
                eq(x.c:status().segment, 9)

                -- Now exit the targeted player mid-write
                x.c:pressed(1)
                x:reply()
                eq(x.c:playerStopped("spotify"), true)
                x:reply()
                eq(#x.shows, 1)
                eq(x.c:status().segment, 9)
            end,
        },
        {
            name = "previous synchronized player exiting during a switched gesture does not abort new gesture",
            run = function()
                local x = context()
                x.resolved = "spotify"
                x.c:pressed(1)
                x.c:released()
                x:drain()
                eq(x.c:status().activePlayer, "spotify")
                eq(x.c:status().synchronized, true)

                -- Switch to music; while music getVolume is in flight, spotify exits.
                x.resolved = "music"
                x.c:pressed(1)
                eq(x.c:playerStopped("spotify"), false)
                x:drain()
                x.c:released()
                eq(x.volumes.music, 31)
                eq(x.c:status().activePlayer, "music")
                eq(x.c:status().synchronized, true)
                eq(x.shows[#x.shows], 5)
            end,
        },
        {
            name = "previous active player exiting during async resolveTarget does not abort probe",
            run = function()
                local x = context()
                x.resolved = "spotify"
                x.c:pressed(1)
                x.c:released()
                x:drain()

                x.asyncResolve = true
                x.resolved = "music"
                x.c:pressed(1)
                -- Resolve is still in flight; old active player spotify exits.
                eq(x.c:playerStopped("spotify"), false)
                x:drain()
                x.c:released()
                eq(x.volumes.music, 31)
                eq(x.c:status().activePlayer, "music")
            end,
        },
        {
            name = "startup read cannot overwrite a later gesture",
            run = function()
                local x = context()
                x.c:synchronize(x.targets.spotify)
                x.c:pressed(1)
                x:drain()
                eq(x.c:status().segment, 9)
            end,
        },
        {
            name = "absence and storage errors are explicit",
            run = function()
                local x = context()
                x.running = false
                eq(x.c:pressed(1), false)
                eq(#x.requests, 0)
                x.running = true
                x.failWrite = true
                x.c:pressed(1)
                x:drain()
                x.c:released()
                eq(x.c:status().lastError, "disk-error")
                eq(x.c:status().persistencePending, true)
            end,
        },
        {
            name = "input overflow is bounded and visible",
            run = function()
                local x = context()
                x.c:pressed(1)
                for _ = 1, 4096 do x.c:repeated(1) end
                eq(x.c:repeated(1), false)
                eq(#x.c.queue, 4096)
                eq(x.c:status().lastError, "input-queue-overflow")
            end,
        },
    },
}
