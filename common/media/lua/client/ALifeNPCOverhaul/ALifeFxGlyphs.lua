-- A-Life NPC Overhaul pre-1.0 (fancy UI U7, docs/PLAN-UI-FANCY.md): HEAD GLYPHS.
-- A tiny icon over your own people (with you, and at camp: Joe's default) saying the one thing that matters most:
--   bitten > breaking away > fighting > hurt > starving / parched > angry with you > asleep > on watch > working.
-- Nothing when all is well, nothing over strangers (the hover line still gives words). Cues, never numbers.
-- Hidden while the hover line is over that person. Vanilla moodle icons (media/ui/Moodles/32), ours as a fallback.
-- Data: the party rows (M.partyRows; MP client: the server's "party" view); position from the body when this client
-- has it, else the row's x / y / z.
require "ALifeNPCOverhaul/ALifeFx"
local K = ALifeFx
if type(K) ~= "table" then return end
ALifeFxGlyphs = ALifeFxGlyphs or {}
local G = ALifeFxGlyphs

K.setting("headGlyphs", 2, "Head icons: a small icon over your people for what matters most (hurt, fighting, asleep, on watch...)", { 0, 1, 2 },
    { "Off", "People with you", "With you + camp" })
K.setting("headGlyphRange", 25, "Head icons: only people this close (tiles)", { 12, 25, 40 })

local MOOD, OWN = "media/ui/Moodles/32/", "media/ui/ALifeTalk/"
G.ICONS = {
    bitten = { MOOD .. "Mood_Ill.png", OWN .. "heart.png" },
    breaking = { MOOD .. "Mood_Panicked.png", OWN .. "radio.png" },
    fight = { MOOD .. "Mood_Stressed.png", OWN .. "radio.png" },
    hurt = { MOOD .. "Status_InjuredMajor.png", OWN .. "heart.png" },
    hungry = { MOOD .. "Status_Hunger.png", OWN .. "gift.png" },
    thirsty = { MOOD .. "Status_Thirst.png", OWN .. "gift.png" },
    angry = { MOOD .. "Mood_Angry.png", OWN .. "talk.png" },
    asleep = { MOOD .. "Mood_Sleepy.png", OWN .. "talk.png" },
    watch = { MOOD .. "Mood_Concentrating.png", OWN .. "follow.png" },
    working = { OWN .. "gear.png" },
}
local function has(s, w) return type(s) == "string" and string.find(string.lower(s), w, 1, true) ~= nil end
-- pure: the one glyph for a row (nil = nothing to say)
function G.pick(row)
    if type(row) ~= "table" then return nil end
    local hurt = type(row.hurt) == "string" and row.hurt or ""
    if has(hurt, "bitten") then return "bitten" end
    if row.breaking then return "breaking" end
    if row.fight then return "fight" end
    if has(hurt, "bleeding") or has(hurt, "downed") or has(hurt, "fracture") or (tonumber(row.hp) or 100) < 50 then return "hurt" end
    local U = ALifeCues
    if type(U) == "table" and type(U.needWord) == "function" then
        local _, ht = U.needWord("hunger", row.hunger)
        local _, tt = U.needWord("thirst", row.thirst)
        if ht == "red" then return "hungry" end
        if tt == "red" then return "thirsty" end
    end
    if (tonumber(row.opinion) or 0) <= -30 then return "angry" end
    local act = tostring(row.activity or "")
    if has(act, "sleep") or has(act, "asleep") then return "asleep" end
    if has(act, "watch") or has(act, "guard") or has(act, "patrol") or row.order == "guard" then return "watch" end
    if row.atBase and act ~= "" and not has(act, "idle") and not has(act, "resting") and not has(act, "nothing") then return "working" end
    return nil
end
function G.wanted(rows, mode)
    local out = {}
    mode = tonumber(mode) or 0
    if mode <= 0 then return out end
    for _, r in ipairs(rows or {}) do
        if type(r) == "table" and (not r.atBase or mode >= 2) then out[#out + 1] = r end
    end
    return out
end

G.rows, G.rowsAt = {}, -1e12
local function you() local p = nil; pcall(function() p = ALifeSide.you() end); return p end
local function rows(now)
    if now - G.rowsAt < 500 then return G.rows end
    G.rowsAt = now
    local M = ALifeLLMTalk
    local get = type(M) == "table" and (M.partyRows or M.partyData) or nil
    if type(get) == "function" then
        local ok, list = pcall(get, you())
        if ok and type(list) == "table" then G.rows = list end
    end
    return G.rows
end
local function hoverOn(uid)
    local H = ALifeHover
    if type(H) ~= "table" then return false end
    return (H.shown and H.shown.uid == uid) or (H.pinned and H.pinned.uid == uid) or false
end
local function posOf(r)
    local sh = nil
    pcall(function() sh = ProjectALife.Talk.shellFor(tostring(r.uid)) end)
    if sh ~= nil then
        local x, y, z = nil, nil, nil
        pcall(function() x, y, z = sh:getX(), sh:getY(), sh:getZ() end)
        if x ~= nil then return x, y, z end
    end
    if tonumber(r.x) and tonumber(r.y) then return tonumber(r.x), tonumber(r.y), tonumber(r.z) or 0 end
    return nil
end

function G.paint(layer, now)
    local mode = K.num("headGlyphs", 2)
    if mode <= 0 then return end
    local p = you()
    if p == nil then return end
    local pn, px, py = 0, nil, nil
    pcall(function() pn = p:getPlayerNum(); px, py = p:getX(), p:getY() end)
    if px == nil then return end
    local range = K.num("headGlyphRange", 25)
    local head = 120
    local U = ALifeCues
    if type(U) == "table" and type(U.DEFAULTS) == "table" and tonumber(U.DEFAULTS.hoverHeadPx) then head = tonumber(U.DEFAULTS.hoverHeadPx) end
    local size = 20
    -- Iterate the cached party rows directly. G.wanted() remains available to callers, but
    -- allocating a filtered table on every render frame only feeds Lua's garbage collector.
    for _, r in ipairs(rows(now)) do
        if type(r) == "table" and (not r.atBase or mode >= 2) then
            local kind = G.pick(r)
            if kind ~= nil and not hoverOn(tostring(r.uid)) then
                local x, y, z = posOf(r)
                if x ~= nil and (x - px) ^ 2 + (y - py) ^ 2 <= range * range then
                    local sx, sy, zoom = K.toScreen(x, y, z, pn)
                    local tex = K.texAny(G.ICONS[kind])
                    if sx ~= nil and tex ~= nil and sx > -size and sy > -size and sx < layer.width + size and sy < layer.height + size then
                        local s = math.max(12, math.floor(size / math.max(0.5, zoom or 1)))
                        local gy = sy - head / (zoom or 1) - s - 2
                        layer:drawRect(sx - s / 2 - 2, gy - 2, s + 4, s + 4, 0.55, 0.05, 0.05, 0.05)
                        layer:drawTextureScaledAspect(tex, sx - s / 2, gy, s, s, 0.95, 1, 1, 1)
                    end
                end
            end
        end
    end
end
K.paint("headGlyphs", G.paint)
print("[ALifeFxGlyphs] ready " .. K.VERSION .. ": head icons over your people")
return G
