local Players = require("player.players")
local Resolver = require("player.resolver")
local Controller = require("player.controller")
local OSDSupervisor = require("player.osd_supervisor")
local Transport = require("player.transport")

local Runtime = {}
Runtime.__index = Runtime
local module = {}

local function readTrimmed(path)
    local f = io.open(path, "r")
    if not f then return nil end
    local value = f:read("*a")
    f:close()
    if type(value) ~= "string" then return nil end
    return value:match("^%s*(.-)%s*$")
end

function module.start(o)
    local hs = assert(o.hs, "Hammerspoon API is required")
    local registry = o.players or Players
    local stateDirectory = o.stateDirectory or (o.statePath and o.statePath:match("^(.*)/[^/]+$")) or "."
    local self = setmetatable({
        hs = hs,
        players = registry,
        stateDirectory = stateDirectory,
        logger = o.logger or hs.logger.new("music-player-volume", "warning"),
        buildID = o.buildID or "development",
        shuttingDown = false,
        lastSentActivePlayer = nil,
        notificationWatchers = {},
    }, Runtime)
    self.injectedPlayer = o.player ~= nil

    local initialActive = o.initialActivePlayer
    if initialActive == nil and o.store == nil then
        initialActive = readTrimmed(stateDirectory .. "/active-player")
    end
    self.resolver = Resolver.new({
        players = registry,
        initialActivePlayer = initialActive,
    })

    local timerFactory = function(delay, callback) return hs.timer.doAfter(delay, callback) end
    self.supervisor = OSDSupervisor.new({
        executable = o.helperPath,
        taskFactory = function(...) return hs.task.new(...) end,
        timerFactory = timerFactory,
        logger = self.logger,
        protocolVersion = o.protocolVersion or 1,
        buildID = self.buildID,
        killTask = function(task)
            local killer
            killer = hs.task.new("/bin/kill", function() killer = nil end, {"-KILL", tostring(task:pid())})
            if killer then killer:start() end
        end,
    })

    self.transport = o.transport or Transport.new({
        hs = hs,
        executable = o.controlPath or o.helperPath:gsub("music%-player%-osd$", "music-player-control"),
        stateDirectory = stateDirectory,
        buildID = self.buildID,
    })

    local playerAdapter = o.player or {
        isRunning = function() return self.resolver:anyRunning() end,
        resolveTarget = function(callback) self:_resolveTarget(callback) end,
        getVolume = function(target, callback)
            self.transport:request({
                operation = "get",
                player = target.id,
                bundleID = target.bundleID,
                pid = target.pid,
                targetGeneration = target.targetGeneration,
            }, function(ok, volume, err)
                self.resolver:recordError(target.id, ok and nil or err)
                if ok then self.resolver:recordActive(target.id) end
                callback(ok, volume, err)
            end)
        end,
        setVolume = function(target, volume, callback)
            self.transport:request({
                operation = "set",
                player = target.id,
                bundleID = target.bundleID,
                pid = target.pid,
                targetGeneration = target.targetGeneration,
                value = volume,
            }, function(ok, value, err)
                self.resolver:recordError(target.id, ok and nil or err)
                if ok then
                    self.resolver:recordActive(target.id)
                    self.lastSentActivePlayer = target.id
                end
                callback(ok, value, err)
            end)
        end,
    }

    local store = o.store or {
        read = function(playerID)
            if not playerID then return nil end
            local raw = readTrimmed(stateDirectory .. "/segment-" .. playerID)
            return raw and tonumber(raw) or nil
        end,
        write = function(playerID, segment, callback)
            self.transport:request({
                operation = "write",
                player = playerID,
                value = segment,
            }, function(ok, _, err) callback(ok, err) end)
        end,
    }

    local playerIDs = {}
    for _, def in ipairs(registry.list) do
        playerIDs[#playerIDs + 1] = def.id
    end

    self.controller = Controller.new({
        player = playerAdapter,
        store = store,
        osd = {show = function(segment) self.supervisor:show(segment) end},
        timerFactory = timerFactory,
        logger = self.logger,
        playerIDs = playerIDs,
        initialActivePlayer = self.resolver.lastActivePlayer,
    })

    self.transport.onReady = function()
        self.lastSentActivePlayer = nil
        if not self.shuttingDown then self:_synchronizeActive() end
    end

    -- Start watchers before taking the initial process snapshot.
    self.watcher = hs.application.watcher.new(function(_, kind, application)
        if self.shuttingDown then return end
        local bundleID = application and application:bundleID()
        local def = bundleID and self.players.byBundleID[bundleID]
        if not def then return end
        if kind == hs.application.watcher.launched or kind == hs.application.watcher.terminated then
            self:_reconcilePlayers()
        elseif kind == hs.application.watcher.activated then
            self.resolver:recordActivation(def.id)
            self:_notifyActive(def.id)
        end
    end)
    self.watcher:start()

    if hs.distributednotifications and hs.distributednotifications.new then
        for _, def in ipairs(registry.list) do
            for _, notificationName in ipairs(def.notifications) do
                local watcher = hs.distributednotifications.new(function(_, _, userInfo)
                    if self.shuttingDown then return end
                    local promoted = self.resolver:recordPlaybackNotification(def.id, userInfo)
                    if promoted then
                        self:_notifyActive(def.id)
                    end
                end, notificationName)
                if watcher and watcher.start then watcher:start() end
                self.notificationWatchers[#self.notificationWatchers + 1] = watcher
            end
        end
    end

    self:_reconcilePlayers()
    return self
end

function Runtime:_notifyActive(playerID)
    if not playerID or not self.transport.ready then return end
    if self.lastSentActivePlayer == playerID then return end
    self.lastSentActivePlayer = playerID
    self.transport:request({operation = "set_active", player = playerID}, function(ok)
        if not ok and self.lastSentActivePlayer == playerID then
            self.lastSentActivePlayer = nil
        end
    end)
end

function Runtime:_resolveTarget(callback)
    local candidates = self.resolver:orderedCandidates()
    if #candidates == 0 then
        callback(false, nil, "no-player-running")
        return
    end
    if #candidates == 1 then
        callback(true, candidates[1])
        return
    end
    local targets = {}
    for _, target in ipairs(candidates) do
        targets[#targets + 1] = {
            player = target.id,
            bundleID = target.bundleID,
            pid = target.pid,
            targetGeneration = target.targetGeneration,
        }
    end
    self.transport:request({operation = "probe", targets = targets}, function(ok, states, err)
        if not ok or type(states) ~= "table" then
            callback(false, nil, err or "player-probe-failed")
            return
        end
        local winner = self.resolver:selectFromProbe(states)
        if winner then
            callback(true, winner)
        else
            callback(false, nil, "no-player-running")
        end
    end)
end

function Runtime:_synchronizeActive()
    if self.shuttingDown or not self.resolver:anyRunning() then return end
    if self.controller.processing or #self.controller.queue > 0 then return end
    if self.injectedPlayer then
        local candidates = self.resolver:orderedCandidates()
        if candidates[1] then self.controller:synchronize(candidates[1]) end
        return
    end
    self:_resolveTarget(function(ok, target)
        if not self.shuttingDown and ok and target then
            self.controller:synchronize(target)
        end
    end)
end

function Runtime:_reconcilePlayers()
    if self.shuttingDown then return false end
    local wasAnyRunning = self.resolver:anyRunning()
    local anyLaunched = false
    for _, def in ipairs(self.players.list) do
        local application = self.hs.application.get(def.bundleID)
        local pid = application and application:pid() or nil
        local changed, oldTarget, newTarget = self.resolver:setRunning(def.id, pid)
        if changed then
            if oldTarget then
                self.controller:playerStopped(def.id)
            end
            if newTarget then
                anyLaunched = true
            end
        end
    end
    local isAnyRunning = self.resolver:anyRunning()
    if isAnyRunning ~= wasAnyRunning then
        if not isAnyRunning then
            self.controller:playerStopped(nil)
        end
        self.transport:setDesiredRunning(isAnyRunning)
        -- A fresh running lifecycle also resets an exhausted HUD supervisor.
        self.supervisor:setDesiredRunning(false)
        self.supervisor:setDesiredRunning(isAnyRunning)
    end
    if anyLaunched and isAnyRunning and (self.injectedPlayer or self.transport.ready) then
        self:_synchronizeActive()
    end
    return isAnyRunning
end

function Runtime:pressed(delta)
    self:_reconcilePlayers()
    return self.controller:pressed(delta)
end

function Runtime:repeated(delta)
    self:_reconcilePlayers()
    return self.controller:repeated(delta)
end

function Runtime:released()
    return self.controller:released()
end

function Runtime:shutdown()
    if self.shuttingDown then return end
    self.shuttingDown = true
    self.watcher:stop()
    for _, watcher in ipairs(self.notificationWatchers) do
        if watcher and watcher.stop then watcher:stop() end
    end
    self.notificationWatchers = {}
    self.controller:shutdown()
    self.transport:shutdown()
    self.supervisor:shutdown()
end

function Runtime:status()
    local volume = self.controller:status()
    return {
        activePlayer = self.resolver:activePlayerID(),
        anyRunning = self.resolver:anyRunning(),
        players = self.resolver:status(volume.segments),
        helper = self.supervisor:status(),
        control = self.transport:status(),
        volume = volume,
        buildID = self.buildID,
        hammerspoonPID = self.hs.processInfo and self.hs.processInfo.processID or nil,
    }
end

return module
