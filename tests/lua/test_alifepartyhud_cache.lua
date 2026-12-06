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

-- Load the real UI class with deterministic engine/UI stubs and exercise two renders.
-- The 12 buttons must share one mouse sample and one font-height lookup per frame.
require = function() return true end
local uiPrefCalls, uiSetCalls, capCalls, youCalls = 0, 0, 0, 0
local trCalls, mouseXCalls, mouseYCalls = 0, 0, 0
local fontHeightCalls, measureCalls = 0, 0
local prefValues = {}
M.uiPref = function(key, default)
    uiPrefCalls = uiPrefCalls + 1
    if prefValues[key] ~= nil then return prefValues[key] end
    return default
end
M.uiSet = function(key, value)
    uiSetCalls = uiSetCalls + 1
    prefValues[key] = value
end
M.partyCapNow = function(player)
    assert(player ~= nil, "party cap lookup must receive the current player")
    capCalls = capCalls + 1
    return 8
end
M.settings.partyCap = 6
ALifeSide.you = function()
    youCalls = youCalls + 1
    return { id = "player" }
end
ALifeTr = function(key, default)
    trCalls = trCalls + 1
    return default
end
UIFont = { Small = { name = "Small" }, Medium = { name = "Medium" } }
local textManager = {
    getFontHeight = function(_, font)
        fontHeightCalls = fontHeightCalls + 1
        return 14
    end,
    MeasureStringX = function(_, font, text)
        measureCalls = measureCalls + 1
        return #text * 7
    end,
}
getTextManager = function() return textManager end
ISPanel = { derive = function() return {} end }
getCore = function() return {} end
nowMs = 2000

local UI = dofile("common/media/lua/client/ALifeNPCOverhaul/ALifePartyHUD.lua")
require = originalRequire
local panelClass = assert(ALifePartyHUD, "Party HUD UI class must initialize with an ISPanel")
local panel = {
    empty = false, open = true, fade = 1, width = 250, height = 200,
    font = UIFont.Medium, small = UIFont.Small, hits = {}, sel = nil, status = nil,
    rows = {{
        uid = "npc-render", name = "Rae", hp = 100, hunger = 10, thirst = 20,
        here = true, orderText = "Follow", stance = "defensive",
    }},
    getMouseX = function()
        mouseXCalls = mouseXCalls + 1
        return 50
    end,
    getMouseY = function()
        mouseYCalls = mouseYCalls + 1
        return 60
    end,
    drawRect = function() end,
    drawRectBorder = function() end,
    drawText = function() end,
    drawTextCentre = function() end,
}
setmetatable(panel, { __index = panelClass })

panelClass.render(panel)
local prefCallsAfterFirst, trCallsAfterFirst, measureCallsAfterFirst = uiPrefCalls, trCalls, measureCalls
assert(mouseXCalls == 1 and mouseYCalls == 1,
    "all Party HUD buttons must share one mouse-position sample per render")
assert(fontHeightCalls == 1, "all buttons and rows must share the cached font height")
assert(capCalls == 1 and youCalls == 1, "party cap/player lookup must be cached for 250 ms")
assert(prefCallsAfterFirst == 2, "render should read only autoHide and collapsed preferences once")
assert(trCallsAfterFirst > 0, "first render should resolve its static translations")
assert(measureCallsAfterFirst == 2, "first render should measure the two need labels once")

nowMs = 2100
panel.hits = {}
panelClass.render(panel)
assert(mouseXCalls == 2 and mouseYCalls == 2,
    "second render must still sample the mouse once, not once per button")
assert(fontHeightCalls == 1, "font-height cache must survive repeated renders")
assert(capCalls == 1 and youCalls == 1, "party cap/player lookup must reuse the 250 ms cache")
assert(uiPrefCalls == prefCallsAfterFirst, "preferences must reuse the 250 ms cache")
assert(trCalls == trCallsAfterFirst, "static translations must be cached")
assert(measureCalls == measureCallsAfterFirst, "existing text-width cache must remain active")

-- UI-originated preference changes update the cache immediately.
UI.partyHud.setPref("autoHide", true)
assert(UI.partyHud.pref("autoHide", false) == true, "setPref must update the local cache immediately")
assert(uiSetCalls == 1 and uiPrefCalls == prefCallsAfterFirst,
    "immediate preference read must not call uiPref again")

-- External preference changes become visible as soon as the 250 ms cache expires.
prefValues["phud.autoHide"] = false
nowMs = 2351
assert(UI.partyHud.pref("autoHide", true) == false, "expired preference cache must observe external changes")
assert(uiPrefCalls == prefCallsAfterFirst + 1, "expired preference must be fetched exactly once")

panel.hits = {}
panelClass.render(panel)
assert(capCalls == 2 and youCalls == 2, "party cap/player cache must refresh after 250 ms")
assert(fontHeightCalls == 1, "font-height remains cached after preference refresh")
assert(mouseXCalls == 3 and mouseYCalls == 3, "third render still samples mouse only once")

print("PASS: Party HUD need-state, preference, translation, font, mouse and party-cap caches")
