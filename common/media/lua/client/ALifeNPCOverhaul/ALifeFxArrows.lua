-- A-Life NPC Overhaul pre-1.0 (fancy UI U6, docs/PLAN-UI-FANCY.md): OFF-SCREEN ARROWS.
-- Someone with you (or at camp while the alarm is up) is off the screen: a small arrow on the screen's edge points
-- at them. Colour = how they are: fine (blue), in a fight with the dead (gold), hurt (orange), bitten / downed (red).
-- Another floor: dimmed. Hover the arrow: their name and what they're doing. No numbers.
-- Data: the party rows (M.partyRows; on an MP client the server's "party" view), which carry x / y / z, fight and
-- alarm (M.partyPlace, shared). Drawn on the kit's click-through layer, so clicks still go to the world.
require "ALifeNPCOverhaul/ALifeFx"
local K = ALifeFx
if type(K) ~= "table" then return end
ALifeFxArrows = ALifeFxArrows or {}
local A = ALifeFxArrows

K.setting("edgeArrows", 2, "Off-screen arrows: point at your people when they're off the screen", { 0, 1, 2 },
    { "Off", "People with you", "With you + camp during an alarm" })
K.setting("edgeArrowMax", 6, "Off-screen arrows: most shown at once", { 3, 6, 10 })

A.COL = { fine = { 0.47, 0.67, 0.75 }, fight = { 0.84, 0.70, 0.38 }, hurt = { 0.90, 0.58, 0.30 }, bad = { 0.86, 0.36, 0.30 } }

-- pure: how they are, for the colour
function A.state(row)
    if type(row) ~= "table" then return "fine" end
    local h = type(row.hurt) == "string" and row.hurt or ""
    if string.find(h, "bitten", 1, true) or string.find(h, "downed", 1, true) then return "bad" end
    if row.fight then return "fight" end
    if string.find(h, "bleeding", 1, true) or (tonumber(row.hp) or 100) < 50 then return "hurt" end
    return "fine"
end
-- pure: which rows get an arrow (mode 1: people with you; 2: + camp when the alarm is up)
function A.wanted(rows, mode)
    local out = {}
    mode = tonumber(mode) or 0
    if mode <= 0 then return out end
    for _, r in ipairs(rows or {}) do
        if type(r) == "table" and tonumber(r.x) and tonumber(r.y) then
            if not r.atBase then out[#out + 1] = r
            elseif mode >= 2 and r.alarm then out[#out + 1] = r end
        end
    end
    return out
end
-- pure: where on the edge an arrow to (tx, ty) goes, seen from (px, py), screen w x h, margin m.
-- nil when the target is on screen; else x, y and the direction (unit dx, dy)
function A.edgePoint(px, py, tx, ty, w, h, m)
    m = m or 28
    if tx >= m and tx <= w - m and ty >= m and ty <= h - m then return nil end
    local dx, dy = tx - px, ty - py
    local l = math.sqrt(dx * dx + dy * dy)
    if l < 1 then return nil end
    dx, dy = dx / l, dy / l
    local best = 1e12
    if dx > 0 then best = math.min(best, (w - m - px) / dx) elseif dx < 0 then best = math.min(best, (m - px) / dx) end
    if dy > 0 then best = math.min(best, (h - m - py) / dy) elseif dy < 0 then best = math.min(best, (m - py) / dy) end
    if best >= 1e12 or best < 0 then best = 0 end
    local x = math.max(m, math.min(w - m, px + dx * best))
    local y = math.max(m, math.min(h - m, py + dy * best))
    return x, y, dx, dy
end

A.rows, A.rowsAt = {}, -1e12
local function you() local p = nil; pcall(function() p = ALifeSide.you() end); return p end
function A.refresh(now)
    if now - A.rowsAt < 500 then return A.rows end
    A.rowsAt = now
    local M = ALifeLLMTalk
    local get = type(M) == "table" and (M.partyRows or M.partyData) or nil
    if type(get) == "function" then
        local ok, rows = pcall(get, you())
        if ok and type(rows) == "table" then A.rows = rows end
    end
    return A.rows
end

local function arrow(layer, x, y, dx, dy, c, a)
    local s = 13
    local tipX, tipY = x + dx * s, y + dy * s
    local nx, ny = -dy, dx
    local bx, by = x - dx * s * 0.6, y - dy * s * 0.6
    local lx, ly = bx + nx * s * 0.8, by + ny * s * 0.8
    local rx, ry = bx - nx * s * 0.8, by - ny * s * 0.8
    local mx, my = x - dx * s * 0.1, y - dy * s * 0.1
    -- shadow, then the dart (tip, left, notch, right)
    layer:drawPolygon(nil, tipX + 1, tipY + 1, lx + 1, ly + 1, mx + 1, my + 1, rx + 1, ry + 1, 0, 0, 0, 0.5 * a)
    layer:drawPolygon(nil, tipX, tipY, lx, ly, mx, my, rx, ry, c[1], c[2], c[3], a)
end

-- Reuse world-to-screen projections for 100 ms. The arrows still redraw every frame and
-- edge placement / mouse hover remain live, but repeated Java projection calls are removed.
A.screenCache, A.screenAt, A.screenMode = A.screenCache or nil, A.screenAt or -1e12, A.screenMode
function A.paint(layer, now)
    local mode = K.num("edgeArrows", 2)
    if mode <= 0 then A.screenCache = nil; return end
    if A.screenCache == nil or now - A.screenAt >= 100 or A.screenMode ~= mode then
        A.screenAt, A.screenMode = now, mode
        local cache = { rows = {} }
        local p = you()
        if p ~= nil then
            local pn, px, py, pz = 0, nil, nil, 0
            pcall(function() pn = p:getPlayerNum(); px, py, pz = p:getX(), p:getY(), p:getZ() end)
            if px ~= nil then
                cache.sx, cache.sy = K.toScreen(px, py, pz, pn)
                cache.pz = pz
                if cache.sx ~= nil then
                    for _, r in ipairs(A.wanted(A.refresh(now), mode)) do
                        if type(r) == "table" and tonumber(r.x) and tonumber(r.y) then
                            local tx, ty = K.toScreen(r.x, r.y, tonumber(r.z) or 0, pn)
                            if tx ~= nil then
                                cache.rows[#cache.rows + 1] = {
                                    row = r, tx = tx, ty = ty, state = A.state(r), z = tonumber(r.z) or 0
                                }
                            end
                        end
                    end
                end
            end
        end
        A.screenCache = cache
    end
    local cache = A.screenCache
    if cache == nil or cache.sx == nil then return end
    local w, h = layer.width, layer.height
    local shown, max = 0, K.num("edgeArrowMax", 6)
    local mx, my = 0, 0
    pcall(function() mx, my = getMouseX(), getMouseY() end)
    local tm = getTextManager()
    for _, item in ipairs(cache.rows) do
        if shown >= max then break end
        local x, y, dx, dy = A.edgePoint(cache.sx, cache.sy, item.tx, item.ty, w, h, 28)
        if x ~= nil then
            shown = shown + 1
            local r = item.row
            local c = A.COL[item.state] or A.COL.fine
            local a = (math.floor(item.z) ~= math.floor(cache.pz)) and 0.45 or 0.92
            arrow(layer, x, y, dx, dy, c, a)
            if (mx - x) ^ 2 + (my - y) ^ 2 < 22 * 22 then
                local text = tostring(r.name or "?")
                local act = r.activity or r.where
                if type(act) == "string" and act ~= "" then text = text .. ": " .. act end
                local tw = tm:MeasureStringX(UIFont.Small, text)
                local lx = math.max(4, math.min(w - tw - 12, x - tw / 2))
                local ly = y + (dy > 0 and -36 or 18)
                layer:drawRect(lx - 6, ly - 2, tw + 12, 20, 0.8, 0.07, 0.065, 0.06)
                layer:drawText(text, lx, ly, c[1], c[2], c[3], 1, UIFont.Small)
            end
        end
    end
end
K.paint("edgeArrows", A.paint)
print("[ALifeFxArrows] ready " .. K.VERSION .. ": off-screen arrows to your people")
return A
