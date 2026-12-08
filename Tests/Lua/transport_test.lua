local Transport = require("player.transport")
local function eq(a, b) assert(a == b, tostring(a) .. " ~= " .. tostring(b)) end

local function context()
    local c = {tasks = {}, timers = {}, messages = {}, results = {}, args = {}}
    local hs = {
        json = {
            encode = function(m) c.sent = m; return "request" end,
            decode = function(s) return assert(c.messages[s], "invalid JSON") end,
        },
        timer = {
            doAfter = function(delay, cb)
                local timer = {delay = delay, cb = cb, stop = function(t) t.stopped = true end}
                c.timers[#c.timers + 1] = timer
                return timer
            end,
        },
        task = {
            new = function(_, done, stream, args)
                c.args[#c.args + 1] = args
                local t = {
                    inputs = {},
                    running = false,
                    start = function(self) self.running = true; return true end,
                    closeInput = function(self) self.closed = true end,
                    terminate = function(self) self.terminated = true end,
                    isRunning = function(self) return self.running end,
                    pid = function() return 9001 end,
                    setInput = function(self, input) self.inputs[#self.inputs + 1] = input end,
                    emit = function(self, input) stream(self, input, "") end,
                    exit = function(self) self.running = false; done(0, "", "") end,
                    late = function() stream(nil, "late\n", "") end,
                }
                c.tasks[#c.tasks + 1] = t
                return t
            end,
        },
    }
    c.t = Transport.new({
        hs = hs,
        executable = "/test/music-player-control",
        stateDirectory = "/test/state",
        buildID = "test",
    })
    c.t:setDesiredRunning(true)
    function c:message(name, message)
        self.messages[name] = message
        self.tasks[#self.tasks]:emit(name .. "\n")
    end
    function c:ready() self:message("ready", {ready = 1, buildID = "test"}) end
    function c:request(payload)
        self.t:request(payload or {
            operation = "get",
            player = "spotify",
            bundleID = "com.spotify.client",
            pid = 100,
        }, function(ok, v, err)
            self.results[#self.results + 1] = {ok, v, err}
        end)
    end
    function c:timer(delay)
        for i = #self.timers, 1, -1 do
            local t = self.timers[i]
            if not t.stopped and t.delay == delay then t.cb(); return end
        end
        error("timer missing: " .. tostring(delay))
    end
    return c
end

return {
    name = "transport",
    tests = {
        {
            name = "one request in flight prevents setInput replacement and switches targets without restart",
            run = function()
                local c = context()
                eq(c.args[1][1], "--server")
                eq(c.args[1][2], "/test/state")
                eq(c.args[1][3], "test")
                c:request({operation = "get", player = "spotify", bundleID = "com.spotify.client", pid = 100})
                c:request({operation = "get", player = "music", bundleID = "com.apple.Music", pid = 200})
                eq(#c.tasks[1].inputs, 0)
                c:ready()
                eq(#c.tasks[1].inputs, 1)
                eq(c.sent.player, "spotify")
                c:message("reply1", {id = c.sent.id, generation = 1, ok = true, value = 50})
                eq(#c.tasks[1].inputs, 2)
                eq(c.sent.player, "music")
                eq(#c.tasks, 1)
                c:message("reply2", {id = c.sent.id, generation = 1, ok = true, value = 75})
                eq(#c.results, 2)
                eq(c.results[1][2], 50)
                eq(c.results[2][2], 75)
            end,
        },
        {
            name = "probe returns states array and uses shorter watchdog timeout",
            run = function()
                local c = context()
                c:ready()
                c:request({
                    operation = "probe",
                    targets = {
                        {player = "music", bundleID = "com.apple.Music", pid = 200},
                        {player = "spotify", bundleID = "com.spotify.client", pid = 100},
                    },
                })
                local states = {{player = "music", pid = 200, ok = true, state = "playing"}}
                c:message("probe", {id = c.sent.id, generation = 1, ok = true, states = states})
                eq(c.results[1][1], true)
                eq(c.results[1][2][1].player, "music")
                c:request({
                    operation = "probe",
                    targets = {{player = "music", bundleID = "com.apple.Music", pid = 200}},
                })
                c:timer(15)
                eq(c.results[2][1], false)
                eq(c.results[2][3], "control-response-timeout")
                eq(c.tasks[1].closed, true)
            end,
        },
        {
            name = "probe watchdog scales with more than two targets",
            run = function()
                local c = context()
                c:ready()
                c:request({
                    operation = "probe",
                    targets = {
                        {player = "music", bundleID = "com.apple.Music", pid = 200},
                        {player = "spotify", bundleID = "com.spotify.client", pid = 100},
                        {player = "third", bundleID = "com.example.third", pid = 300},
                    },
                })
                c:timer(20)
                eq(c.results[1][1], false)
                eq(c.results[1][3], "control-response-timeout")
                eq(c.tasks[1].closed, true)
            end,
        },
        {
            name = "fragmented frames wait for newline",
            run = function()
                local c = context()
                c.messages.ready = {ready = 1, buildID = "test"}
                c.tasks[1]:emit("rea")
                eq(c.t.ready, false)
                c.tasks[1]:emit("dy\n")
                eq(c.t.ready, true)
            end,
        },
        {
            name = "wrong identity fails without replay",
            run = function()
                local c = context()
                c:ready()
                c:request()
                c:message("wrong", {id = 999, generation = 1, ok = true, value = 50})
                eq(c.results[1][1], false)
                eq(c.tasks[1].closed, true)
                eq(#c.tasks[1].inputs, 1)
            end,
        },
        {
            name = "readiness failures use finite restart budget",
            run = function()
                local c = context()
                for n = 1, 4 do
                    c:timer(5)
                    c.tasks[n]:exit()
                    if n < 4 then c:timer(({0.25, 1, 4})[n]) end
                end
                eq(#c.tasks, 4)
                eq(c.t.failureCount, 4)
            end,
        },
        {
            name = "timeout fails queued requests without replay",
            run = function()
                local c = context()
                c:ready()
                c:request()
                c:request()
                c:timer(125)
                eq(#c.results, 2)
                eq(c.results[1][1], false)
                eq(c.tasks[1].closed, true)
            end,
        },
        {
            name = "generation change waits for old worker exit and ignores late callbacks",
            run = function()
                local c = context()
                c:ready()
                c:request()
                c.t:setDesiredRunning(false)
                c.t:setDesiredRunning(true)
                eq(#c.tasks, 1)
                eq(c.results[1][1], false)
                c.tasks[1]:exit()
                eq(#c.tasks, 2)
                c.tasks[1]:late()
                eq(c.t.lastError, "control-exited")
                c:ready()
                eq(c.t.ready, true)
            end,
        },
        {
            name = "frame overflow closes worker",
            run = function()
                local c = context()
                c.tasks[1]:emit(string.rep("x", 65537))
                eq(c.tasks[1].closed, true)
                eq(c.t.lastError, "control-buffer-overflow")
            end,
        },
    },
}
