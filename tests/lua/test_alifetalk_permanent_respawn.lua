-- Runtime regression test for sliced PermanentNPC respawn maintenance.
-- Run from repository root: lua5.1 tests/lua/test_alifetalk_permanent_respawn.lua

local clock = 10000
getTimestampMs = function()
    clock = clock + 1
    return clock
end

local spawnRequests, registryPeekCalls = 0, 0
local player = {
    getX = function() return 0 end,
    getY = function() return 0 end,
    getZ = function() return 0 end,
}
local data = { npcs = {} }
for index = 1, 10 do
    local uid = string.format("npc-%02d", index)
    data.npcs[uid] = {
        uid = uid,
        generation = 1,
        lifecycle = "dormant",
        worldPosition = { x = 0, y = 0, z = 0 },
    }
end

ModData = {
    getOrCreate = function() return data end,
    add = function() end,
}
ProjectALife = {
    ActorRegistry = {
        order = { "live-nearby" },
        peek = function()
            registryPeekCalls = registryPeekCalls + 1
            return { lifecycle = "active", worldPosition = { x = 0, y = 0, z = 0 } }
        end,
        read = function() return nil end,
    },
    SpawnService = {
        request = function()
            spawnRequests = spawnRequests + 1
            return {}
        end,
    },
}
ALifeLLMTalk = {}

local callbacks = {}
Events = { OnTick = {} }
ALifeHealth = {
    wrap = function(_, fn) return fn end,
    tickAdd = function(_, fn) callbacks[#callbacks + 1] = fn end,
    tickRemove = function() end,
}
ALifeSide = {
    hooks = function() return Events, ALifeHealth end,
    mpServer = function() return false end,
    you = function() return player end,
}

local originalRequire = require
require = function() return true end
dofile("common/media/lua/shared/ALifeLLMTalk/ALifeTalk_PermanentNPCs.lua")
require = originalRequire

assert(type(callbacks[1]) == "function", "delayed install callback must be registered")
callbacks[1]() -- install() registers the actual combined tick callback
assert(type(callbacks[2]) == "function", "combined PermanentNPCs tick must be installed")
local tick = callbacks[2]

-- Each callback is time-bounded. The fake monotonic clock advances on every read,
-- so a 2 ms budget should process only a small slice rather than all 10 stored NPCs.
local before = spawnRequests
tick()
local firstSlice = spawnRequests - before
assert(registryPeekCalls > 0,
    "heavy registry discovery must make progress with a millisecond-resolution clock")
assert(firstSlice > 0 and firstSlice <= 2,
    "respawn sweep must process a small time-bounded slice; got " .. tostring(firstSlice))
assert(spawnRequests < 10, "first callback must not process the complete stored-NPC table")

-- The cursor must continue across callbacks until the entire sweep is completed.
local calls = 0
while spawnRequests < 10 and calls < 20 do
    before = spawnRequests
    tick()
    local slice = spawnRequests - before
    assert(slice <= 2, "each respawn tick must stay within its bounded slice")
    calls = calls + 1
end
assert(spawnRequests == 10, "all nearby stored NPCs must eventually be considered")
tick() -- observe end-of-table and commit the 2.5 second sweep timestamp
local completedAt = clock

-- The next sweep must not begin before the preserved 2.5 second interval.
clock = completedAt + 1000
before = spawnRequests
tick()
assert(spawnRequests == before, "respawn sweep must respect the 2.5 second interval")

clock = completedAt + 3000
tick()
assert(spawnRequests == before + 1, "respawn sweep must resume after its configured interval")

print("PASS: PermanentNPC respawn interval, cursor continuation, and per-tick time budget")
