local Runtime = require("player.runtime")

local function equal(actual, expected, message)
    if actual ~= expected then
        error(string.format(
            "%s: expected %s, got %s",
            message or "values differ",
            tostring(expected),
            tostring(actual)
        ), 2)
    end
end

local function makeApplication(bundleID, pid)
    return {
        pid = function() return pid end,
        bundleID = function() return bundleID end,
    }
end

local function makeContext(initialApps)
    local context = {
        order = {},
        applications = {},
        tasks = {},
        timers = {},
        writes = {},
        watcherStops = 0,
        notificationWatchers = {},
        notificationStops = 0,
        transportDesired = {},
        transportRequests = {},
    }
    if initialApps then
        for bundleID, pid in pairs(initialApps) do
            context.applications[bundleID] = makeApplication(bundleID, pid)
        end
    end

    local watcherConstants = {
        launched = 1,
        terminated = 2,
        activated = 3,
    }

    local hs = {
        inspect = tostring,
        logger = {
            new = function()
                return {ef = function() end}
            end,
        },
        application = {
            get = function(bundleID)
                context.order[#context.order + 1] = "application-get:" .. tostring(bundleID)
                return context.applications[bundleID]
            end,
            watcher = watcherConstants,
        },
        distributednotifications = {
            new = function(callback, name)
                context.order[#context.order + 1] = "dnotif-new:" .. tostring(name)
                local watcher = {
                    name = name,
                    callback = callback,
                    started = false,
                    start = function(self)
                        self.started = true
                        return self
                    end,
                    stop = function(self)
                        if self.started then
                            context.notificationStops = context.notificationStops + 1
                        end
                        self.started = false
                    end,
                    emit = function(self, userInfo)
                        callback(name, nil, userInfo)
                    end,
                }
                context.notificationWatchers[name] = watcher
                return watcher
            end,
        },
        timer = {
            doAfter = function(delay, callback)
                local timer = {
                    delay = delay,
                    stopped = false,
                    stop = function(self) self.stopped = true end,
                    fire = function(self)
                        if not self.stopped then
                            self.stopped = true
                            callback()
                        end
                    end,
                }
                context.timers[#context.timers + 1] = timer
                return timer
            end,
        },
        task = {
            new = function(_, terminationCallback, streamCallback)
                local task = {
                    running = false,
                    closed = false,
                    terminated = false,
                    inputs = {},
                    start = function(self)
                        self.running = true
                        context.order[#context.order + 1] = "task-start"
                        return true
                    end,
                    closeInput = function(self)
                        self.closed = true
                        return self
                    end,
                    terminate = function(self)
                        self.running = false
                        self.terminated = true
                        return self
                    end,
                    isRunning = function(self) return self.running end,
                    setInput = function(self, input)
                        self.inputs[#self.inputs + 1] = input
                        return self
                    end,
                    pid = function() return 9000 + #context.tasks end,
                    exit = function(self, code)
                        self.running = false
                        terminationCallback(code or 0, "", "")
                    end,
                    emit = function(self, output)
                        streamCallback(self, output, "")
                    end,
                }
                context.tasks[#context.tasks + 1] = task
                return task
            end,
        },
    }

    hs.application.watcher.new = function(callback)
        context.order[#context.order + 1] = "watcher-new"
        local watcher = {
            callback = callback,
            started = false,
            start = function(self)
                self.started = true
                context.order[#context.order + 1] = "watcher-start"
                return self
            end,
            stop = function(self)
                if self.started then
                    context.watcherStops = context.watcherStops + 1
                end
                self.started = false
            end,
            emit = function(self, eventType, application)
                callback(nil, eventType, application)
            end,
        }
        context.watcher = watcher
        return watcher
    end

    local transport = {
        ready = true,
        setDesiredRunning = function(_, desired)
            context.transportDesired[#context.transportDesired + 1] = desired
        end,
        request = function(_, payload, cb)
            context.transportRequests[#context.transportRequests + 1] = payload
            if context.deferRequests then
                context.deferred = context.deferred or {}
                context.deferred[#context.deferred + 1] = {payload = payload, cb = cb}
                return
            end
            if payload.operation == "probe" then
                cb(true, context.probeResponse or {
                    {player = "music", pid = 200, ok = true, state = "paused"},
                    {player = "spotify", pid = 100, ok = true, state = "playing"},
                })
            elseif payload.operation == "get" then
                cb(true, 50)
            elseif payload.operation == "set" then
                cb(true, payload.value)
            else
                cb(true)
            end
        end,
        shutdown = function(self)
            self:setDesiredRunning(false)
        end,
        status = function() return {ready = true} end,
    }

    context.runtime = Runtime.start({
        hs = hs,
        helperPath = "/test/music-player-osd",
        stateDirectory = "/test/state",
        transport = transport,
        store = {
            read = function() return 8 end,
            write = function(playerID, segment, cb)
                context.writes[#context.writes + 1] = {player = playerID, segment = segment}
                cb(true)
            end,
        },
    })
    context.hs = hs
    context.transport = transport
    return context
end

return {
    name = "runtime",
    tests = {
        {
            name = "watchers start before initial process snapshot",
            run = function()
                local context = makeContext({["com.spotify.client"] = 100})
                equal(context.order[1], "watcher-new", "first operation")
                equal(context.order[2], "watcher-start", "second operation")
                assert(context.notificationWatchers["com.apple.Music.playerInfo"].started, "music notif started")
                assert(context.notificationWatchers["com.apple.iTunes.playerInfo"].started, "itunes notif started")
                assert(context.notificationWatchers["com.spotify.client.PlaybackStateChanged"].started, "spotify notif started")
                equal(#context.tasks, 1, "eager helper count")
                equal(context.runtime:status().players.spotify.pid, 100, "initial Spotify PID")
                equal(context.runtime:status().players.music.running, false, "Music not running")
            end,
        },
        {
            name = "helper and control worker stay alive while at least one player runs",
            run = function()
                local context = makeContext({
                    ["com.spotify.client"] = 100,
                    ["com.apple.Music"] = 200,
                })
                equal(#context.tasks, 1, "single shared OSD helper")
                local spotifyApp = context.applications["com.spotify.client"]
                context.applications["com.spotify.client"] = nil
                context.watcher:emit(context.hs.application.watcher.terminated, spotifyApp)
                equal(context.runtime:status().anyRunning, true, "music still running")
                equal(context.runtime:status().helper.desiredRunning, true, "helper stays up")
                equal(context.tasks[1].closed, false, "helper not closed while music runs")

                local musicApp = context.applications["com.apple.Music"]
                context.applications["com.apple.Music"] = nil
                context.watcher:emit(context.hs.application.watcher.terminated, musicApp)
                equal(context.runtime:status().anyRunning, false, "no players running")
                equal(context.runtime:status().helper.desiredRunning, false, "helper stopped")
                equal(context.tasks[1].closed, true, "helper stdin closed")
            end,
        },
        {
            name = "auto-detects playing app via probe when both Spotify and Music run",
            run = function()
                local context = makeContext({
                    ["com.spotify.client"] = 100,
                    ["com.apple.Music"] = 200,
                })
                context.probeResponse = {
                    {player = "music", pid = 200, ok = true, state = "playing"},
                    {player = "spotify", pid = 100, ok = true, state = "paused"},
                }
                context.runtime:pressed(1)
                context.runtime:released()
                local lastSet
                for _, req in ipairs(context.transportRequests) do
                    if req.operation == "set" then lastSet = req end
                end
                assert(lastSet ~= nil, "set request sent")
                equal(lastSet.player, "music", "music targeted because playing")
                equal(lastSet.bundleID, "com.apple.Music", "music bundleID")
                equal(lastSet.pid, 200, "music pid")
            end,
        },
        {
            name = "activation and playback notifications update active target when both are paused",
            run = function()
                local context = makeContext({
                    ["com.spotify.client"] = 100,
                    ["com.apple.Music"] = 200,
                })
                context.probeResponse = {
                    {player = "music", pid = 200, ok = true, state = "paused"},
                    {player = "spotify", pid = 100, ok = true, state = "paused"},
                }
                context.notificationWatchers["com.spotify.client.PlaybackStateChanged"]:emit({["Player State"] = "Playing"})
                context.notificationWatchers["com.spotify.client.PlaybackStateChanged"]:emit({["Player State"] = "Paused"})
                context.runtime:pressed(1)
                context.runtime:released()
                local sets = {}
                for _, req in ipairs(context.transportRequests) do
                    if req.operation == "set" then sets[#sets + 1] = req end
                end
                equal(sets[#sets].player, "spotify", "spotify targeted after playback notification")

                -- Now user visits Music.app while both are paused
                context.watcher:emit(context.hs.application.watcher.activated, context.applications["com.apple.Music"])
                context.runtime:pressed(-1)
                context.runtime:released()
                sets = {}
                for _, req in ipairs(context.transportRequests) do
                    if req.operation == "set" then sets[#sets + 1] = req end
                end
                equal(sets[#sets].player, "music", "music targeted after activation")
            end,
        },
        {
            name = "late termination for an old PID is ignored",
            run = function()
                local context = makeContext({["com.spotify.client"] = 100})
                local oldApp = context.applications["com.spotify.client"]
                local newApp = makeApplication("com.spotify.client", 200)
                context.applications["com.spotify.client"] = newApp
                context.watcher:emit(context.hs.application.watcher.launched, newApp)
                context.watcher:emit(context.hs.application.watcher.terminated, oldApp)
                equal(context.runtime:status().players.spotify.pid, 200, "replacement PID")
                equal(context.runtime:status().helper.desiredRunning, true, "helper desired state")
                equal(#context.tasks, 1, "helper was not duplicated")
            end,
        },
        {
            name = "background player launch during active hold does not queue blocking probe",
            run = function()
                local context = makeContext({["com.spotify.client"] = 100})
                context.transportRequests = {}
                context.deferRequests = true
                context.runtime:pressed(1)
                equal(#context.transportRequests, 1, "initial getVolume request")
                equal(context.transportRequests[1].operation, "get", "get request in flight")

                -- Launch Apple Music while Spotify gesture is in flight.
                local musicApp = makeApplication("com.apple.Music", 200)
                context.applications["com.apple.Music"] = musicApp
                context.watcher:emit(context.hs.application.watcher.launched, musicApp)
                for _, req in ipairs(context.transportRequests) do
                    assert(req.operation ~= "probe", "probe must not be queued during active gesture")
                end
            end,
        },
        {
            name = "duplicate activation and dual Music notifications deduplicate set_active",
            run = function()
                local context = makeContext({
                    ["com.spotify.client"] = 100,
                    ["com.apple.Music"] = 200,
                })
                context.transportRequests = {}
                local musicApp = context.applications["com.apple.Music"]
                local spotifyApp = context.applications["com.spotify.client"]
                context.watcher:emit(context.hs.application.watcher.activated, musicApp)
                context.watcher:emit(context.hs.application.watcher.activated, musicApp)
                context.notificationWatchers["com.apple.Music.playerInfo"]:emit({["Player State"] = "Playing"})
                context.notificationWatchers["com.apple.iTunes.playerInfo"]:emit({["Player State"] = "Playing"})
                local activeWrites = {}
                for _, req in ipairs(context.transportRequests) do
                    if req.operation == "set_active" then activeWrites[#activeWrites + 1] = req.player end
                end
                equal(#activeWrites, 1, "deduplicated set_active count for music")
                equal(activeWrites[1], "music", "music set_active sent once")

                -- Switching to Spotify sends one new set_active.
                context.watcher:emit(context.hs.application.watcher.activated, spotifyApp)
                context.notificationWatchers["com.spotify.client.PlaybackStateChanged"]:emit({["Player State"] = "Playing"})
                activeWrites = {}
                for _, req in ipairs(context.transportRequests) do
                    if req.operation == "set_active" then activeWrites[#activeWrites + 1] = req.player end
                end
                equal(#activeWrites, 2, "set_active sent once after switch to spotify")
                equal(activeWrites[2], "spotify", "spotify set_active sent")
            end,
        },
        {
            name = "shutdown is idempotent and stops all watchers once",
            run = function()
                local context = makeContext({["com.spotify.client"] = 100})
                context.runtime:shutdown()
                context.runtime:shutdown()
                equal(context.watcherStops, 1, "app watcher stop count")
                equal(context.notificationStops, 3, "distributed notification stop count")
                equal(context.tasks[1].closed, true, "helper stdin closed")
                equal(#context.writes, 0, "unchanged shutdown state")
            end,
        },
    },
}
