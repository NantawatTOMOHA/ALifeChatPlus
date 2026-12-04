-- Regression test for the ALifeFxFight per-view paint cache.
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
getTextManager = function() return { getFontHeight = function() return 16 end } end

local F = dofile("common/media/lua/client/ALifeNPCOverhaul/ALifeFxFight.lua")
local originalLines = F.lines
local builds = 0
F.lines = function(...)
    builds = builds + 1
    return originalLines(...)
end

local draws = {}
local layer = {
    width = 1920,
    height = 1080,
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

draws = {}
F.paint(layer, 1016)
assert(builds == 1, "unchanged view must reuse cached layout")
assert(#draws == 2, "cached lines still draw every frame")

view.zage = 5500
draws = {}
F.paint(layer, 1032)
assert(builds == 1, "age-only update must not rebuild text layout")
assert(draws[2].alpha == 0, "zombie fade must continue updating while cached")

view.pwho = "Rae"
draws = {}
F.paint(layer, 1048)
assert(builds == 2, "changed person name must rebuild cached layout")
assert(draws[1].text == "Rae is falling back", "updated person line text")

print("PASS: ALifeFxFight paint-cache regression tests")
