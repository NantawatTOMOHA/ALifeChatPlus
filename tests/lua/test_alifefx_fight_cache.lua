-- Regression test for the ALifeFxFight per-view paint cache and preserved layout.
-- Run from repository root: lua5.1 tests/lua/test_alifefx_fight_cache.lua

local K = {
    VERSION = "test",
    setting = function() end,
    paint = function() end,
    on = function() return true end,
    num = function(_, default) return default end,
}
package.preload["ALifeNPCOverhaul/ALifeFx"] = function() return K end
package.preload["ALifeNPCOverhaul/ALifeFightStrip"] = function() return true end
ALifeFx = K

ALifeLLMTalk = {}
ALifeSide = { mpClient = function() return false end }
local view = { pb = "winning", pwho = "Bob", zb = "pressed", zout = nil, zage = 100 }
ALifeRemote = { get = function() return view end }
UIFont = { Medium = 1 }
local fontHeightCalls, widthCalls = 0, 0
getTextManager = function()
    return {
        getFontHeight = function() fontHeightCalls = fontHeightCalls + 1; return 16 end,
        MeasureStringX = function(_, _, text) widthCalls = widthCalls + 1; return #text * 8 end,
    }
end

local F = dofile("common/media/lua/client/ALifeNPCOverhaul/ALifeFxFight.lua")
local originalLines = F.lines
local builds = 0
F.lines = function(...)
    builds = builds + 1
    return originalLines(...)
end

local draws, rects = {}, 0
local layer = {
    width = 1920,
    height = 1080,
    drawRect = function() rects = rects + 1 end,
    drawTextCentre = function(_, text, x, y, r, g, b, alpha)
        draws[#draws + 1] = { text = text, alpha = alpha }
    end,
}

F.paint(layer, 1000)
assert(builds == 1, "first paint should build line layout once")
assert(#draws == 2, "people + zombie line should both draw")
assert(draws[1].text == "Bob is falling back", "people line text")
assert(draws[2].text == "Pressed hard", "zombie line text")
assert(draws[2].alpha == 1, "zombie line starts fully visible")
assert(rects == 6, "original background, accent and side stripe must remain for both lines")
assert(widthCalls == 2 and fontHeightCalls == 1, "font metrics are measured once per cached layout")

draws, rects = {}, 0
F.paint(layer, 1016)
assert(builds == 1, "unchanged view must reuse cached layout")
assert(#draws == 2, "cached lines still draw every frame")
assert(rects == 6, "original strip visuals remain on cached frames")
assert(widthCalls == 2 and fontHeightCalls == 1, "unchanged labels must not remeasure text or font")

view.zage = 5500
draws, rects = {}, 0
F.paint(layer, 1032)
assert(builds == 1, "age-only update must not rebuild text layout")
assert(draws[2].alpha == 0, "zombie fade must continue updating while cached")
assert(widthCalls == 2, "age-only changes must not remeasure text")

view.pwho = "Rae"
draws, rects = {}, 0
F.paint(layer, 1048)
assert(builds == 2, "changed person name must rebuild cached layout")
assert(draws[1].text == "Rae is falling back", "updated person line text")
assert(widthCalls == 4, "changed labels are measured once when their cache is rebuilt")
assert(fontHeightCalls == 1, "font height remains cached across label changes")

-- A cold cache must retain the zombie label even if the first sample is already faded;
-- the same row can become active again when a new fight refreshes zage.
view = { pb = "winning", pwho = "Rae", zb = "pressed", zout = nil, zage = 6000 }
draws, rects = {}, 0
F.paint(layer, 1600)
assert(builds == 3, "new view should build a fresh cache")
assert(#draws == 2 and draws[2].alpha == 0, "expired cached zombie line remains invisible")
assert(rects == 6, "cold cache preserves the original strip visuals")
view.zage = 100
draws, rects = {}, 0
F.paint(layer, 1616)
assert(builds == 3, "age refresh must reuse cached text")
assert(#draws == 2 and draws[2].alpha == 1, "refreshed fight must become visible again")
assert(widthCalls == 6 and fontHeightCalls == 1, "only new text layouts are measured")

-- partyRows() is only a poll-rate hint; it must be cached for one second while no fight is active.
local partyCalls = 0
ALifeLLMTalk.partyRows = function()
    partyCalls = partyCalls + 1
    return {}
end
F.view, F.askAt, F.partyAt, F.partyPresent = nil, -1e12, -1e12, false
view = nil
F.poll(2000)
assert(partyCalls == 1, "first idle poll samples party presence")
F.poll(2100)
assert(partyCalls == 1, "idle party presence is reused within one second")
F.poll(3001)
assert(partyCalls == 2, "idle party presence refreshes after one second")

print("PASS: ALifeFxFight paint-cache and party-poll regression tests")
