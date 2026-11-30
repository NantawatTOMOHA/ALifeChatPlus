-- A-Life NPC Overhaul pre-1.0 (fancy UI U11, docs/PLAN-UI-FANCY.md): THE TRADE CUE.
-- Jeem's trade window (ProjectALifeJimmy GiftWindow) already says fair / not fair, why, and shows their face. On top
-- of its deal box we add a small balance that tips toward whoever is getting the better of it, and one line in their
-- voice ("You're robbing me." ... "That's fair." ... "Are you sure? That's a lot."). Jeem's own text is left as is.
-- How: a wrap of J.GiftWindow.drawDeal (Jeem calls it as G.drawDeal, so the wrap is picked up); it calls Jeem's
-- first, then draws in the free corner of the same box. Reads Jeem's own G.deal() (what your side is worth to them
-- against what they ask). Trade mode only (not equip, not refused / closed). Nothing is changed in Jeem's files.
require "ALifeNPCOverhaul/ALifeFx"
local K = ALifeFx
if type(K) ~= "table" then return end
ALifeFxTrade = ALifeFxTrade or {}
local TC = ALifeFxTrade

K.setting("tradeCue", true, "Trade window: a small balance and one line from them on how the deal looks to them")

-- pure: offer (what yours is worth to them) vs ask (what they want for theirs) -> tilt -1 (they lose out) .. +1
-- (you lose out), and their line
function TC.read(d)
    if type(d) ~= "table" or d.refused then return nil end
    if d.mode == "gift" then return { tilt = 1, line = "For me? Thank you.", tone = "good" } end
    if d.mode ~= "trade" then return nil end
    local offer, ask = tonumber(d.offer) or 0, tonumber(d.ask) or 0
    if ask <= 0 and offer <= 0 then return nil end
    if ask <= 0 then return { tilt = 1, line = "For me? Thank you.", tone = "good" } end
    local r = offer / ask
    local tilt = math.max(-1, math.min(1, (r - 1) * 1.5))
    local line, tone
    if r < 0.6 then line, tone = "You're robbing me.", "bad"
    elseif r < 0.97 then line, tone = "Not quite. A bit more.", "warn"
    elseif r < 1.25 then line, tone = "That's fair.", "good"
    elseif r < 1.7 then line, tone = "Generous of you.", "good"
    else line, tone = "Are you sure? That's a lot.", "info" end
    return { tilt = tilt, line = line, tone = tone }
end

local TONE = { good = { 0.41, 0.66, 0.49 }, warn = { 0.84, 0.70, 0.38 }, bad = { 0.84, 0.47, 0.38 }, info = { 0.47, 0.67, 0.75 } }
TC.TONE = TONE
-- the balance: a post, a beam turned by tilt (+ = down on THEIR side, the right), two pans
function TC.drawScale(el, cx, cy, tilt, c)
    local half = 16
    local dy = tilt * 6
    local lx, ly, rx, ry = cx - half, cy - dy, cx + half, cy + dy
    el:drawRect(cx - 1, cy, 2, 12, 0.9, 0.7, 0.7, 0.7)
    el:drawRect(cx - 6, cy + 12, 12, 2, 0.9, 0.7, 0.7, 0.7)
    el:drawPolygon(nil, lx, ly - 1, rx, ry - 1, rx, ry + 1, lx, ly + 1, c[1], c[2], c[3], 0.95)
    el:drawRect(lx - 5, ly + 3, 10, 3, 0.9, c[1], c[2], c[3])
    el:drawRect(rx - 5, ry + 3, 10, 3, 0.9, c[1], c[2], c[3])
end

function TC.wrap()
    local J = ProjectALifeJimmy
    local G = type(J) == "table" and J.GiftWindow or nil
    if type(G) ~= "table" or type(G.drawDeal) ~= "function" or G._alcpTradeCue then return G ~= nil and G._alcpTradeCue == true end
    local orig = G.drawDeal
    G._alcpTradeCue = true
    G.drawDeal = function(el, lay, ...)
        local r = orig(el, lay, ...)
        if K.on("tradeCue") and G.mode ~= "equip" and type(lay) == "table" and type(lay.deal) == "table" and type(G.deal) == "function" then
            local okD, d = pcall(G.deal)
            local cue = okD and TC.read(d) or nil
            if cue then
                pcall(function()
                    local b = lay.deal
                    local c = TONE[cue.tone] or TONE.info
                    local cx, cy = b.x + b.w - 30, b.y + b.h - 26
                    TC.drawScale(el, cx, cy, cue.tilt, c)
                    -- their line, bottom right, when Jeem's lines leave the room
                    local used = type(G.lastDeal) == "table" and type(G.lastDeal.drawn) == "table" and #G.lastDeal.drawn or 0
                    if used < (tonumber(G.dealLines) or 3) then
                        local tw = getTextManager():MeasureStringX(UIFont.Small, cue.line)
                        el:drawText(cue.line, cx - 26 - tw, b.y + b.h - 22, c[1], c[2], c[3], 1, UIFont.Small)
                    end
                end)
            end
        end
        return r
    end
    return true
end

if Events and Events.OnGameStart then Events.OnGameStart.Add(function() pcall(TC.wrap) end) end
pcall(TC.wrap)
print("[ALifeFxTrade] ready " .. K.VERSION .. ": trade cue on Jeem's trade window (balance + their line)")
return TC
