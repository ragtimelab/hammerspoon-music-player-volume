local Players = require("player.players")

local Resolver = {}
Resolver.__index = Resolver
local module = {}

local function normalizeState(raw)
    if type(raw) ~= "string" then return nil end
    local lowered = raw:lower()
    if lowered == "playing" then return "playing"
    elseif lowered == "paused" then return "paused"
    elseif lowered == "stopped" then return "stopped"
    elseif lowered == "fast_forwarding" or lowered == "fast forwarding" then return "fast_forwarding"
    elseif lowered == "rewinding" then return "rewinding"
    end
    return nil
end

function module.new(options)
    options = options or {}
    local registry = options.players or Players
    local initialActive = options.initialActivePlayer
    if not (initialActive and registry.byID[initialActive]) then
        initialActive = nil
    end
    return setmetatable({
        players = registry,
        running = {},
        nextTargetGeneration = 0,
        seq = 0,
        lastPlayingSeq = {},
        lastActivatedSeq = {},
        lastState = {},
        lastError = {},
        lastActivePlayer = initialActive,
    }, Resolver)
end

function Resolver:setRunning(playerID, pid)
    local def = self.players.byID[playerID]
    if not def then return false, nil, nil end
    local existing = self.running[playerID]
    if not pid then
        if not existing then return false, nil, nil end
        self.running[playerID] = nil
        self.lastState[playerID] = nil
        self.lastError[playerID] = nil
        return true, existing, nil
    end
    if existing and existing.pid == pid then
        return false, existing, existing
    end
    self.nextTargetGeneration = self.nextTargetGeneration + 1
    local target = {
        id = def.id,
        name = def.name,
        bundleID = def.bundleID,
        pid = pid,
        targetGeneration = self.nextTargetGeneration,
    }
    self.running[playerID] = target
    self.lastState[playerID] = nil
    self.lastError[playerID] = nil
    return true, existing, target
end

function Resolver:getRunning(playerID)
    return self.running[playerID]
end

function Resolver:anyRunning()
    for _ in pairs(self.running) do
        return true
    end
    return false
end

function Resolver:runningCount()
    local count = 0
    for _ in pairs(self.running) do
        count = count + 1
    end
    return count
end

function Resolver:recordPlaybackNotification(playerID, userInfo)
    if not self.players.byID[playerID] then return false end
    local state = normalizeState(userInfo and (userInfo["Player State"] or userInfo.playerState))
    if state then
        self.lastState[playerID] = state
    end
    if state == "playing" then
        self.seq = self.seq + 1
        self.lastPlayingSeq[playerID] = self.seq
        self.lastActivePlayer = playerID
        return true
    end
    return false
end

function Resolver:recordActivation(playerID)
    if not self.players.byID[playerID] then return false end
    self.seq = self.seq + 1
    self.lastActivatedSeq[playerID] = self.seq
    self.lastActivePlayer = playerID
    return true
end

function Resolver:recordActive(playerID)
    if not self.players.byID[playerID] then return false end
    self.lastActivePlayer = playerID
    return true
end

function Resolver:recordError(playerID, err)
    if not self.players.byID[playerID] then return end
    self.lastError[playerID] = err
end

function Resolver:_recency(playerID)
    local playing = self.lastPlayingSeq[playerID] or 0
    local activated = self.lastActivatedSeq[playerID] or 0
    return playing > activated and playing or activated
end

function Resolver:_order(playerID)
    local def = self.players.byID[playerID]
    return def and def.order or 999
end

function Resolver:_comparePreferred(a, b)
    local ra, rb = self:_recency(a.id), self:_recency(b.id)
    if ra ~= rb then return ra > rb end
    local aActive = (a.id == self.lastActivePlayer) and 1 or 0
    local bActive = (b.id == self.lastActivePlayer) and 1 or 0
    if aActive ~= bActive then return aActive > bActive end
    return self:_order(a.id) < self:_order(b.id)
end

function Resolver:orderedCandidates()
    local candidates = {}
    for _, def in ipairs(self.players.list) do
        local target = self.running[def.id]
        if target then
            candidates[#candidates + 1] = target
        end
    end
    table.sort(candidates, function(a, b) return self:_comparePreferred(a, b) end)
    return candidates
end

function Resolver:selectFromProbe(probeResults)
    local playing = {}
    if type(probeResults) == "table" then
        for _, entry in ipairs(probeResults) do
            local target = entry.player and self.running[entry.player]
            if target and target.pid == entry.pid then
                if entry.ok then
                    local state = normalizeState(entry.state) or entry.state
                    self.lastState[target.id] = state
                    self.lastError[target.id] = nil
                    if state == "playing" then
                        playing[#playing + 1] = target
                    end
                else
                    self.lastError[target.id] = entry.error or "player-state-failed"
                end
            end
        end
    end
    if #playing > 0 then
        table.sort(playing, function(a, b)
            local pa, pb = self.lastPlayingSeq[a.id] or 0, self.lastPlayingSeq[b.id] or 0
            if pa ~= pb then return pa > pb end
            return self:_comparePreferred(a, b)
        end)
        local winner = playing[1]
        self.seq = self.seq + 1
        self.lastPlayingSeq[winner.id] = self.seq
        self.lastActivePlayer = winner.id
        return winner
    end
    local candidates = self:orderedCandidates()
    return candidates[1]
end

function Resolver:activePlayerID()
    if self.lastActivePlayer and self.running[self.lastActivePlayer] then
        return self.lastActivePlayer
    end
    local candidates = self:orderedCandidates()
    return candidates[1] and candidates[1].id or self.lastActivePlayer
end

function Resolver:status(segments)
    local playersStatus = {}
    for _, def in ipairs(self.players.list) do
        local target = self.running[def.id]
        playersStatus[def.id] = {
            name = def.name,
            bundleID = def.bundleID,
            running = target ~= nil,
            pid = target and target.pid or nil,
            state = self.lastState[def.id],
            segment = segments and segments[def.id] or nil,
            lastError = self.lastError[def.id],
        }
    end
    return playersStatus
end

return module
