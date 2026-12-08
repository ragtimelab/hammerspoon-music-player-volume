local scriptPath = debug.getinfo(1, "S").source:sub(2)
local testsDirectory = scriptPath:match("^(.*)/[^/]+$")
local repositoryDirectory = testsDirectory:match("^(.*)/Tests/Lua$") or "."
local spoonDirectory = repositoryDirectory .. "/Spoons/MusicPlayerVolume.spoon"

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

return {
    name = "spoon",
    tests = {
        {
            name = "resolves modules and helper from the Spoon root",
            run = function()
                local originalHs = rawget(_G, "hs")
                local originalPackagePath = package.path
                local originalLoadfile = loadfile
                local scriptPathCalls = 0
                local resourcePathCalls = 0

                local ok, err = xpcall(function()
                    -- LuaJIT exposes the Lua 5.1 loadfile API.
                    if setfenv then
                        _G.loadfile = function(path, _, environment)
                            return setfenv(assert(originalLoadfile(path)), environment)
                        end
                    end
                    _G.hs = {
                        fs = {pathToAbsolute = function(path) return path end},
                        spoons = {
                            scriptPath = function()
                                scriptPathCalls = scriptPathCalls + 1
                                return spoonDirectory .. "/"
                            end,
                            resourcePath = function()
                                resourcePathCalls = resourcePathCalls + 1
                                error("resourcePath must not be used to resolve the Spoon root")
                            end,
                        },
                        logger = {
                            new = function() return {} end,
                        },
                    }

                    local spoon = dofile(spoonDirectory .. "/init.lua")
                    spoon:init()

                    equal(scriptPathCalls, 1, "scriptPath call count")
                    equal(resourcePathCalls, 0, "resourcePath call count")
                    equal(spoon.helperPath, spoonDirectory .. "/bin/music-player-osd", "helper path")
                    equal(spoon.controlPath, spoonDirectory .. "/bin/music-player-control", "control path")
                    equal(package.path, originalPackagePath, "shared module search path")
                    equal(#spoon._hotkeys, 0, "no registered hotkeys")
                    equal(pcall(function() spoon:start() end), false, "start requires chosen hotkeys")

                end, debug.traceback)

                _G.loadfile = originalLoadfile
                package.path = originalPackagePath
                _G.hs = originalHs
                if not ok then
                    error(err, 0)
                end
            end,
        },
        {
            name = "manual bindHotkeys and start publishes runtime status and cleans timer on stop",
            run = function()
                local originalHs = rawget(_G, "hs")
                local originalPackagePath = package.path
                local originalLoadfile = loadfile
                local tempDir = os.tmpname()
                os.remove(tempDir)
                assert(os.execute(string.format("mkdir -p %q", tempDir)) == 0, "create temp state dir")

                local ok, err = xpcall(function()
                    if setfenv then
                        _G.loadfile = function(path, _, environment)
                            return setfenv(assert(originalLoadfile(path)), environment)
                        end
                    end
                    local statusTimers = {}
                    local encodedPayloads = {}
                    _G.hs = {
                        fs = {
                            pathToAbsolute = function(path) return path end,
                            attributes = function(path, attr)
                                if attr == "mode" and path == tempDir then return "directory" end
                                return nil
                            end,
                            mkdir = function() return true end,
                        },
                        spoons = {
                            scriptPath = function() return spoonDirectory .. "/" end,
                        },
                        logger = {new = function() return {ef = function() end} end},
                        processInfo = {processID = 4242},
                        json = {
                            encode = function(value)
                                encodedPayloads[#encodedPayloads + 1] = value
                                return string.format('{"started":%s,"hammerspoonPID":%d}', tostring(value.started), value.hammerspoonPID)
                            end,
                        },
                        timer = {
                            secondsSinceEpoch = function() return 1700000000 end,
                            doAfter = function(_, _) return {stop = function() end} end,
                            new = function(_, cb)
                                local timer = {
                                    started = false,
                                    stopped = false,
                                    cb = cb,
                                    start = function(self) self.started = true; return self end,
                                    stop = function(self) self.stopped = true; return self end,
                                }
                                statusTimers[#statusTimers + 1] = timer
                                return timer
                            end,
                        },
                        hotkey = {
                            new = function()
                                return {
                                    enable = function() return true end,
                                    disable = function() end,
                                    delete = function() end,
                                }
                            end,
                        },
                        application = {
                            get = function() return nil end,
                            watcher = {
                                launched = 1,
                                terminated = 2,
                                activated = 3,
                                new = function()
                                    return {start = function() end, stop = function() end}
                                end,
                            },
                        },
                        distributednotifications = {
                            new = function()
                                return {start = function() end, stop = function() end}
                            end,
                        },
                        task = {new = function() return nil end},
                    }

                    local spoon = dofile(spoonDirectory .. "/init.lua")
                    spoon:init()
                    spoon.stateDirectory = tempDir
                    spoon:bindHotkeys({down = {{}, "f11"}, up = {{}, "f12"}}):start()

                    local f = assert(io.open(tempDir .. "/runtime.json", "r"), "runtime.json published on start()")
                    local content = f:read("*a")
                    f:close()
                    equal(content, '{"started":true,"hammerspoonPID":4242}', "published runtime status")
                    equal(#statusTimers, 1, "status timer created")
                    equal(statusTimers[1].started, true, "status timer started")
                    equal(encodedPayloads[1].loadedAt, 1700000000, "loadedAt populated")

                    spoon:stop()
                    equal(statusTimers[1].stopped, true, "status timer stopped on stop()")
                end, debug.traceback)

                os.execute(string.format("rm -rf %q", tempDir))
                _G.loadfile = originalLoadfile
                package.path = originalPackagePath
                _G.hs = originalHs
                if not ok then
                    error(err, 0)
                end
            end,
        },
    },
}
