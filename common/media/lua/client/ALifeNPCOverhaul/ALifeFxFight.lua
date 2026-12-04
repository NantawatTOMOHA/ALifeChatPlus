-- A-Life NPC Overhaul pre-1.0 (fancy UI U12, docs/PLAN-UI-FANCY.md): THE FIGHT STRIP.
-- A thin strip at the top centre while your people are in a fight: one line, words only.
--   against the dead (ALifeZedOdds): "Holding them off" / "Pressed hard" / "Losing ground" / "Breaking away: Tom, Rae"
--   a people fight at your place or with you (Brain 2 fights): "Stand-off with X" / "Trading shots with X" /
--   "X is falling back" / "X is pushing hard"
-- Fades out a few seconds after the last threat. Data: the "fxFight" view (shared/ALifeFightStrip.lua) through
-- ALifeRemote (SP: read straight away; MP: asked from the server at most once a second, only while it matters).
require "ALifeNPCOverhaul/ALifeFx"
require "ALifeNPCOverhaul/ALifeFightStrip"
local K = ALifeFx
if type(K) ~= "table" then return end
ALifeFxFight = ALifeFxFight or {}
local F = ALifeFxFight

K.setting("fightStrip", true, "Fight strip: one line at the top while your people fight (holding, pressed, losing ground...)")
K.setting("fightStripFade", 5, "Fight strip: seconds it stays after the last threat", { 3, 5, 10 })

local ZED = { holding = { "Holding them off", "pos" }, pressed = { "Pressed hard", "gold" }, losing = { "Losing ground", "neg" },
    breaking = { "Breaking away", "neg" } }
local PPL = { standoff = { "Stand-off with {1}", "gold" }, even = { "Trading shots with {1}", "gold" },
    winning = { "{1} is falling back", "pos" }, losing = { "{1} is pushing hard", "neg" } }
local COL = { pos = { 0.41, 0.66, 0.49 }, gold = { 0.84, 0.70, 0.38 }, neg = { 0.84, 0.47, 0.38 } }
F.COL = COL

-- pure: the view row -> list of { text, tone, alpha }
function F.lines(v, fadeMs)
    local out = {}
    if type(v) ~= "table" then return out end
    fadeMs = tonumber(fadeMs) or 5000
    if v.pb ~= nil and v.pb ~= "" and PPL[v.pb] then
        local who = (v.pwho ~= nil and v.pwho ~= "") and v.pwho or "them"
        local w = PPL[v.pb]
        local text = string.gsub(w[1], "{1}", function() return who end)
        if v.pb ~= "standoff" and v.pb ~= "even" and who == "them" then text = v.pb == "winning" and "They're falling back" or "They're pushing hard" end
        out[#out + 1] = { text = text, tone = w[2], alpha = 1 }
    end
    if v.zb ~= nil and v.zb ~= "" and ZED[v.zb] then
        local age = tonumber(v.zage) or 0
        if age < fadeMs then
            local a = 1
            if age > fadeMs * 0.5 then a = 1 - (age - fadeMs * 0.5) / (fadeMs * 0.5) end
            local w = ZED[v.zb]
            local text = w[1]
            if v.zb == "breaking" and v.zout ~= nil and v.zout ~= "" then text = text .. ": " .. v.zout end
            out[#out + 1] = { text = text, tone = w[2], alpha = math.max(0, math.min(1, a)) }
        end
    end
    return out
end

-- client poll: often while something is up or someone is with you, rarely otherwise
F.view, F.askAt, F.viewAt = nil, -1e12, -1e12
F.partyAt, F.partyPresent = -1e12, false
local function partyUp(now)
    -- This is only a poll-rate hint. The old code rebuilt/read partyRows on EVERY UI frame.
    -- Cache the answer for one second; fight state itself is still polled at 500 ms when busy.
    if now - F.partyAt < 1000 then return F.partyPresent end
    F.partyAt = now
    local M = ALifeLLMTalk
    local get = type(M) == "table" and (M.partyRows or M.partyData) or nil
    if type(get) ~= "function" then F.partyPresent = false; return false end
    local player = nil
    pcall(function() player = ALifeSide.you() end)
    local ok, rows = pcall(get, player)
    F.partyPresent = ok and type(rows) == "table" and #rows > 0
    return F.partyPresent
end
function F.poll(now)
    local busy = F.view ~= nil and ((F.view.zb or "") ~= "" or (F.view.pb or "") ~= "")
    local gap = (busy or partyUp(now)) and 500 or 3000
    if now - F.askAt < gap then return F.view end
    F.askAt = now
    local R = ALifeRemote
    if type(R) == "table" and type(R.get) == "function" then
        local ok, v = pcall(R.get, "fxFight")
        if ok and type(v) == "table" then
            -- MP: the cached copy's age stops at the server's; count on from when it arrived
            if v ~= F.view then F.view, F.viewAt = v, now end
        end
    end
    return F.view
end

function F.paint(layer, now)
    if not K.on("fightStrip") then return end
    local v = F.poll(now)
    if v == nil then return end
    local extra = 0
    if ALifeSide.mpClient and ALifeSide.mpClient() then extra = now - F.viewAt end
    local row = { zb = v.zb, zout = v.zout, zage = (tonumber(v.zage) or 0) + extra, pb = v.pb, pwho = v.pwho }
    local lines = F.lines(row, K.num("fightStripFade", 5) * 1000)
    if #lines == 0 then return end
    -- Text metrics are invariant for a given line and font. Avoid crossing the Java
    -- TextManager bridge and measuring the same fight label on every rendered frame.
    F.textManager = F.textManager or getTextManager()
    F.widthCache = F.widthCache or {}
    F.widthCacheCount = F.widthCacheCount or 0
    if F.fontHeight == nil then F.fontHeight = F.textManager:getFontHeight(UIFont.Medium) end
    local tm, fh = F.textManager, F.fontHeight
    local sw = layer.width
    local y = math.floor(layer.height * 0.07)
    for _, l in ipairs(lines) do
        local tw = F.widthCache[l.text]
        if tw == nil then
            tw = tm:MeasureStringX(UIFont.Medium, l.text)
            if F.widthCacheCount >= 128 then
                F.widthCache, F.widthCacheCount = {}, 0
            end
            F.widthCache[l.text] = tw
            F.widthCacheCount = F.widthCacheCount + 1
        end
        local w = tw + 48
        local x = math.floor((sw - w) / 2)
        local c = COL[l.tone] or COL.gold
        layer:drawRect(x, y, w, fh + 8, 0.72 * l.alpha, 0.07, 0.065, 0.06)
        -- Keep the background and coloured underline. The former left-edge accent
        -- was purely decorative and cost one additional Java UI draw call per line.
        layer:drawRect(x, y + fh + 6, w, 2, 0.9 * l.alpha, c[1], c[2], c[3])
        layer:drawTextCentre(l.text, x + w / 2, y + 4, c[1], c[2], c[3], l.alpha, UIFont.Medium)
        y = y + fh + 14
    end
end
K.paint("fightStrip", F.paint)
print("[ALifeFxFight] ready " .. K.VERSION .. ": fight strip (dead + people fights, words only)")
return F
