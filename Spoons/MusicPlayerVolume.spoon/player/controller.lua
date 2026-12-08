local Controller = {}
Controller.__index = Controller
local module = {}

function module.clampSegment(v) return math.max(0, math.min(16, v)) end
function module.segmentToVolume(v) return math.floor(module.clampSegment(v) * 100 / 16 + 0.5) end
function module.volumeToSegment(v) return module.clampSegment(math.floor(v * 16 / 100 + 0.5)) end

local function sameTarget(a, b)
    return a ~= nil and b ~= nil
        and a.id == b.id
        and a.pid == b.pid
        and a.targetGeneration == b.targetGeneration
end

function module.new(o)
    local initialSegments = {}
    if o.store and o.store.read then
        if o.playerIDs then
            for _, id in ipairs(o.playerIDs) do
                local v = tonumber(o.store.read(id))
                if v then initialSegments[id] = module.clampSegment(math.floor(v + 0.5)) end
            end
        end
    end
    local activePlayer = o.initialActivePlayer
    local initialSegment = (activePlayer and initialSegments[activePlayer])
        or module.clampSegment(math.floor((tonumber(o.store and o.store.read and o.store.read(activePlayer)) or 8) + 0.5))
    return setmetatable({
        player = o.player,
        store = o.store,
        osd = o.osd,
        timerFactory = o.timerFactory,
        logger = o.logger,
        segments = initialSegments,
        currentSegment = initialSegment,
        activePlayer = activePlayer,
        activeTarget = nil,
        inFlightTarget = nil,
        syncingTarget = nil,
        synchronizedTarget = nil,
        synchronized = false,
        dirty = {},
        queue = {},
        gestureTargets = {},
        generation = 0,
        nextGesture = 0,
        failed = {},
        processing = false,
    }, Controller)
end

function Controller:_hasDirty()
    for _ in pairs(self.dirty) do return true end
    return false
end

function Controller:_stopWriteTimer()
    if self.writeTimer then self.writeTimer:stop(); self.writeTimer = nil end
end

function Controller:_persist(onlyPlayerID)
    if not self:_hasDirty() then
        self:_stopWriteTimer()
        return
    end
    local targets = {}
    if onlyPlayerID ~= nil then
        if not self.dirty[onlyPlayerID] then return end
        targets[1] = onlyPlayerID
    else
        self:_stopWriteTimer()
        for playerID in pairs(self.dirty) do
            targets[#targets + 1] = playerID
        end
        table.sort(targets)
    end
    local generation = self.generation
    for _, playerID in ipairs(targets) do
        local segment = self.segments[playerID]
        if segment ~= nil then
            self.store.write(playerID, segment, function(ok, err)
                if generation ~= self.generation then return end
                if ok then
                    if self.segments[playerID] == segment then self.dirty[playerID] = nil end
                else
                    self.lastError = err or "state-write-failed"
                end
            end)
        end
    end
end

function Controller:_schedulePersist()
    self:_stopWriteTimer()
    self.writeTimer = self.timerFactory(0.25, function()
        self.writeTimer = nil
        self:_persist()
    end)
end

function Controller:_enqueue(event)
    if #self.queue >= 4096 then
        self.lastError = "input-queue-overflow"
        self.failed[event.gesture] = true
        return false, self.lastError
    end
    self.queue[#self.queue + 1] = event
    self:_pump()
    return true
end

function Controller:pressed(delta)
    if not self.player.isRunning() then return false, "no-player-running" end
    self.nextGesture = self.nextGesture + 1
    self.activeGesture = self.nextGesture
    return self:_enqueue({kind = "press", delta = delta, gesture = self.activeGesture})
end

function Controller:repeated(delta)
    if not self.activeGesture then return false, "no-active-press" end
    return self:_enqueue({kind = "repeat", delta = delta, gesture = self.activeGesture})
end

function Controller:released()
    local gesture = self.activeGesture
    self.activeGesture = nil
    if gesture then return self:_enqueue({kind = "release", gesture = gesture}) end
end

function Controller:_pump()
    if self.processing then return end
    local event = table.remove(self.queue, 1)
    if not event then return end
    if event.kind == "release" then
        self.failed[event.gesture] = nil
        self.gestureTargets[event.gesture] = nil
        self:_persist()
        self:_pump()
        return
    end
    if self.failed[event.gesture] then self:_pump(); return end
    self.processing = true
    local generation = self.generation

    local function finish(ok, target, segment, changed, err)
        if generation ~= self.generation then return end
        self.processing = false
        self.inFlightTarget = nil
        if ok then
            self.segments[target.id] = segment
            self.currentSegment = segment
            self.activePlayer = target.id
            self.activeTarget = target
            self.synchronizedTarget = target
            self.synchronized = true
            self.lastError = nil
            if changed then
                self.dirty[target.id] = true
                self:_schedulePersist()
            end
            self.osd.show(segment)
        else
            self.failed[event.gesture] = true
            self.synchronized = false
            self.synchronizedTarget = nil
            self.lastError = err or "player-request-failed"
        end
        self:_pump()
    end

    local function step(target, oldSegment, readVolume)
        if generation ~= self.generation then return end
        local nextSegment = module.clampSegment(oldSegment + event.delta)
        local targetVolume = module.segmentToVolume(nextSegment)
        -- A fresh read can round to an endpoint before the player reaches it.
        if nextSegment == oldSegment and (readVolume == nil or readVolume == targetVolume) then
            finish(true, target, nextSegment, false)
            return
        end
        self.player.setVolume(target, targetVolume, function(ok, _, err)
            finish(ok, target, nextSegment, true, err)
        end)
    end

    if event.kind == "press" then
        self.player.resolveTarget(function(resolvedOK, target, resolveErr)
            if generation ~= self.generation then return end
            if not resolvedOK or not target then
                finish(false, nil, nil, false, resolveErr or "no-player-running")
                return
            end
            self.inFlightTarget = target
            self.gestureTargets[event.gesture] = target
            self.activeTarget = target
            self.activePlayer = target.id
            self.player.getVolume(target, function(ok, volume, err)
                if generation ~= self.generation then return end
                if not ok or type(volume) ~= "number" or volume < 0 or volume > 100 then
                    finish(false, target, nil, false, err or "invalid-volume")
                else
                    step(target, module.volumeToSegment(volume), volume)
                end
            end)
        end)
    else
        local target = self.gestureTargets[event.gesture]
        if target and self.synchronized and sameTarget(self.synchronizedTarget, target) then
            self.inFlightTarget = target
            step(target, self.segments[target.id] or self.currentSegment)
        else
            finish(false, target, nil, false, "not-synchronized")
        end
    end
end

function Controller:synchronize(target)
    if self.processing or #self.queue > 0 or not target then return end
    local generation, gesture = self.generation, self.nextGesture
    self.syncingTarget = target
    self.player.getVolume(target, function(ok, volume, err)
        if self.syncingTarget ~= target then return end
        self.syncingTarget = nil
        if generation ~= self.generation or gesture ~= self.nextGesture then return end
        if ok and type(volume) == "number" and volume >= 0 and volume <= 100 then
            local segment = module.volumeToSegment(volume)
            self.segments[target.id] = segment
            self.currentSegment = segment
            self.activePlayer = target.id
            self.activeTarget = target
            self.synchronizedTarget = target
            self.synchronized = true
            self.lastError = nil
        else
            self.lastError = err
        end
    end)
end

function Controller:_targetsGesture(playerID)
    if self.inFlightTarget and self.inFlightTarget.id == playerID then return true end
    for _, target in pairs(self.gestureTargets) do
        if target.id == playerID then return true end
    end
    return false
end

function Controller:playerStopped(playerID)
    if playerID ~= nil then
        if self.synchronizedTarget and self.synchronizedTarget.id == playerID then
            self.synchronized = false
            self.synchronizedTarget = nil
        end
        if self.syncingTarget and self.syncingTarget.id == playerID then
            self.syncingTarget = nil
        end
        if not self:_targetsGesture(playerID) then
            if self.activeTarget and self.activeTarget.id == playerID then
                self.activeTarget = nil
            end
            if self.dirty[playerID] then
                self:_persist(playerID)
            end
            return false
        end
    end
    self:_persist()
    self.generation = self.generation + 1
    self.queue = {}
    self.failed = {}
    self.gestureTargets = {}
    self.activeGesture = nil
    self.processing = false
    self.inFlightTarget = nil
    self.syncingTarget = nil
    self.synchronized = false
    self.synchronizedTarget = nil
    self.activeTarget = nil
    return true
end

function Controller:shutdown()
    self:playerStopped(nil)
end

function Controller:status()
    local segmentsCopy = {}
    for k, v in pairs(self.segments) do segmentsCopy[k] = v end
    return {
        segment = self.currentSegment,
        segments = segmentsCopy,
        activePlayer = self.activePlayer,
        persistencePending = self.writeTimer ~= nil or self:_hasDirty(),
        synchronized = self.synchronized,
        queued = #self.queue,
        processing = self.processing,
        lastError = self.lastError,
    }
end

return module
