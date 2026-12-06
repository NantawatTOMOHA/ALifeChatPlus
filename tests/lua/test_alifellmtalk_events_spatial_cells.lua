-- Regression test for the ambient horde counter's Perception spatial-cell path.
-- Run from repository root: lua5.1 tests/lua/test_alifellmtalk_events_spatial_cells.lua

local originalRequire = require
local health = { tickAdd = function() end, tickRemove = function() end, add = function() end }
ALifeSide = { hooks = function() return {}, health end }
ALifeLLMTalk = {
    metrics = {}, eventModes = {}, requestExtras = {}, settings = {},
    queue = {}, pending = nil,
}
require = function() return true end
local ok, M = pcall(dofile, "common/media/lua/shared/ALifeLLMTalk/ALifeLLMTalk_Events.lua")
require = originalRequire
if not ok then error(M) end

local function body(x, y, dead, uid)
    return {
        uid = uid,
        isDead = function() return dead == true end,
        getX = function() return x end,
        getY = function() return y end,
    }
end
M.uidOf = function(z) return z.uid end

local b1 = body(1, 1, false, nil)
local b2 = body(30, 0, false, nil)
local b3 = body(31, 0, false, nil)
local b4 = body(4, 4, true, nil)
local b5 = body(5, 5, false, "alife-owned")
local snapshot = { complete = true, bodies = {
    { body = b1, x = 1, y = 1 },
    { body = b2, x = 30, y = 0 },
    { body = b3, x = 31, y = 0 },
    { body = b4, x = 4, y = 4 },
    { body = b5, x = 5, y = 5 },
} }

local cellFallbackCalls = 0
local cell = {
    getZombieList = function()
        cellFallbackCalls = cellFallbackCalls + 1
        error("valid spatial result must not call the full-list fallback")
    end,
}
local indexedCalls = 0
local perception = {
    cellOrder = function(gotSnapshot, x, y, z, range)
        indexedCalls = indexedCalls + 1
        assert(gotSnapshot == snapshot, "spatial lookup must use the same snapshot")
        assert(x == 0 and y == 0 and z == 0, "spatial lookup origin")
        assert(range == 30, "ambient event range must remain 30 tiles")
        return { { indices = { 1, 2, 3, 4, 5 } } }
    end,
}
local count, sumX, sumY, usedIndex = M.ev.nearbyZombieCount(snapshot, perception, cell, 0, 0, 0)
assert(usedIndex == true and indexedCalls == 1, "valid Perception cell order must be used")
assert(cellFallbackCalls == 0, "valid spatial results must not trigger a second full scan")
assert(count == 2 and sumX == 31 and sumY == 1,
    "exact distance, dead-body, and A-Life-owned exclusions must match the legacy policy")

-- A valid empty result must not fall back to a full cell scan.
perception.cellOrder = function() return {} end
count, sumX, sumY, usedIndex = M.ev.nearbyZombieCount(snapshot, perception, cell, 0, 0, 0)
assert(usedIndex == true and count == 0 and sumX == 0 and sumY == 0,
    "empty spatial results must be treated as a valid empty neighborhood")
assert(cellFallbackCalls == 0, "empty spatial results must not trigger a full scan")

-- An unavailable/throwing spatial index must preserve the old getZombieList path.
local fallbackBodies = {
    body(2, 0, false, nil),
    body(40, 0, false, nil),
    body(3, 0, true, nil),
    body(4, 0, false, "other-npc"),
}
local fallbackCell = {
    getZombieList = function()
        cellFallbackCalls = cellFallbackCalls + 1
        return {
            size = function() return #fallbackBodies end,
            get = function(_, index) return fallbackBodies[index + 1] end,
        }
    end,
}
perception.cellOrder = function() error("spatial index unavailable") end
count, sumX, sumY, usedIndex = M.ev.nearbyZombieCount(snapshot, perception, fallbackCell, 0, 0, 0)
assert(usedIndex == false and count == 1 and sumX == 2 and sumY == 0,
    "legacy fallback must preserve exact alive/range/ownership filtering")
assert(cellFallbackCalls == 1, "unavailable index must use the legacy list exactly once")

-- A partial ProjectALife snapshot must not be trusted even if the cellOrder function exists.
local incomplete = { complete = false, bodies = snapshot.bodies }
perception.cellOrder = function() error("must not be called for incomplete snapshots") end
count, sumX, sumY, usedIndex = M.ev.nearbyZombieCount(incomplete, perception, fallbackCell, 0, 0, 0)
assert(usedIndex == false and count == 1 and sumX == 2,
    "incomplete perception snapshots must use the complete legacy cell list")

-- Missing cellOrder is also a supported old-version compatibility path.
perception.cellOrder = nil
count, sumX, sumY, usedIndex = M.ev.nearbyZombieCount(snapshot, perception, fallbackCell, 0, 0, 0)
assert(usedIndex == false and count == 1, "older Perception APIs must keep the legacy fallback")

print("PASS: ALifeLLMTalk ambient horde spatial-cell parity and fallback")
