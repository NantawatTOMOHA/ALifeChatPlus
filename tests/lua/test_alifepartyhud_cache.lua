-- Regression coverage for the Party HUD need-status cache.
-- Run from repository root: lua5.1 tests/lua/test_alifepartyhud_cache.lua

local originalRequire = require
require = function() return true end

local nowMs = 1000
local calls = { hunger = 0, thirst = 0 }
ALifeLLMTalk = { settings = {}, fileKeys = {}, partyStances = { "aggressive", "defensive", "passive" } }
ALifeSide = { you = function() return {} end }
ALifeCues = {
    needWord = function(kind, value)
        calls[kind] = calls[kind] + 1
        if kind == "hunger" then return "Hungry", value >= 80 and "red" or "green" end
        return "Thirsty", value >= 80 and "red" or "green"
    end,
}
getTimestampMs = function() return nowMs end
ISPanel, getCore = nil, nil

local M = dofile("common/media/lua/client/ALifeNPCOverhaul/ALifePartyHUD.lua")
require = originalRequire
local H = assert(M.partyHud, "Party HUD helpers must be exposed")

local row = { uid = "npc-1", hp = 100, hunger = 10, thirst = 20 }
assert(H.alert(row) == false, "healthy needs must not trigger an alert")
assert(calls.hunger == 1 and calls.thirst == 1, "first alert check should resolve both needs")

nowMs = 1100
assert(H.alert(row) == false, "cached healthy needs must preserve the alert result")
assert(calls.hunger == 1 and calls.thirst == 1,
    "repeated checks inside 250 ms must not call needWord again")

-- HP and injury alerts remain live and bypass the cached need status.
row.hp = 20
assert(H.alert(row) == true, "critical HP must alert immediately")
row.hp, row.hurt = 100, "bitten"
assert(H.alert(row) == true, "injury text must alert immediately")
row.hurt = nil

-- The need cache must expire and refresh from the same row object.
row.hunger = 95
nowMs = 1251
assert(H.alert(row) == true, "expired need cache must observe newly critical hunger")
assert(calls.hunger == 2 and calls.thirst == 2,
    "cache expiry must refresh both need values exactly once")

-- Auto-hide's alert scan and the visible HUD can share the same cached row result.
nowMs = 1300
assert(H.wantOpen(true, false, -100000, nowMs, 6, { row }) == true,
    "critical needs must keep the HUD open")
assert(calls.hunger == 2 and calls.thirst == 2,
    "auto-hide check must reuse the valid need cache")

print("PASS: Party HUD need-state cache and live alert regression")
