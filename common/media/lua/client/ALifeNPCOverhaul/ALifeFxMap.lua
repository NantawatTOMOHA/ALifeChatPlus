-- A-Life NPC Overhaul pre-1.0 (fancy UI U2, docs/PLAN-UI-FANCY.md): MAP LAYERS.
-- A "Layers" button on the world map (under the War map one) with tick boxes. Only what you know, like the war map:
--   Roads       the roads between groups you know, coloured by how safe they are (the Trade tab's Roads view)
--   Runs        caravans and crews you've seen or heard of on the road: where they were, a line to where they head
--   Camps       the groups you know, by name (traders gold)
--   News        where the word you heard happened (the Chronicle's "Word came: ..." entries)
--   Your people the people with you and at camp, where they were last
-- Point at a mark: one or two lines. Wars stay on their own button (ALifeTalk_WarMap).
-- How: a wrap of ISWorldMap.render (after Jeem's / ours: each wrap calls the one before), mapAPI worldToUIX / Y,
-- the vanilla map's own javaObject:DrawLine. Culled to what's on the map, capped per frame. Client only; the rows come
-- from the views the Trade tab already uses (ALifeRemote: SP direct, MP the server's answer).
require "ALifeNPCOverhaul/ALifeFx"
local K = ALifeFx
if type(K) ~= "table" then return end
ALifeFxMap = ALifeFxMap or {}
local L = ALifeFxMap
local function fn(t, k) return type(t) == "table" and type(t[k]) == "function" end

K.setting("mapRoads", true, "Map layers: roads between groups you know (by how safe they are)")
K.setting("mapRuns", true, "Map layers: caravans and crews you've seen on the road")
K.setting("mapCamps", true, "Map layers: groups you know, by name")
K.setting("mapNews", true, "Map layers: where the news you heard happened")
K.setting("mapPeople", true, "Map layers: your people (with you and at camp)")
K.setting("mapMaxLines", 200, "Map layers: most lines drawn at once", { 100, 200, 400 })
L.LAYERS = { { "mapRoads", "Roads" }, { "mapRuns", "Runs on the road" }, { "mapCamps", "Camps you know" }, { "mapNews", "News you heard" }, { "mapPeople", "Your people" } }
L.on = L.on or false   -- the layers show while this is on (the button), each layer by its own setting

function L.safeRGB(safe)
    safe = tonumber(safe) or 50
    if safe >= 70 then return 0.5, 0.78, 0.45 elseif safe >= 45 then return 0.75, 0.75, 0.6 elseif safe >= 25 then return 0.88, 0.72, 0.32 end
    return 0.9, 0.38, 0.3
end

local function you() local p = nil; pcall(function() p = ALifeSide.you() end); return p end
local function view(name)
    local R = ALifeRemote
    if not fn(R, "get") then return {} end
    local ok, v = pcall(R.get, name, you())
    return ok and type(v) == "table" and v or {}
end
-- pure: everything to draw, from the rows. { lines = { ax, ay, bx, by, r, g, b, a, thick }, marks = { x, y, r, g, b, size, label, tip } }
function L.build(rows, layers)
    local out = { lines = {}, marks = {} }
    if layers.mapRoads then
        for _, r in ipairs(rows.routes or {}) do
            if tonumber(r.ax) and tonumber(r.bx) then
                local cr, cg, cb = L.safeRGB(r.safe)
                out.lines[#out.lines + 1] = { r.ax, r.ay, r.bx, r.by, cr, cg, cb, r.runs and 0.8 or 0.45, r.runs and 3 or 2 }
            end
        end
    end
    if layers.mapRuns then
        for _, r in ipairs(rows.runs or {}) do
            if tonumber(r.x) and tonumber(r.y) then
                local cr, cg, cb = 0.92, 0.88, 0.75
                if r.mine then cr, cg, cb = 0.5, 0.7, 0.95 elseif r.toYou then cr, cg, cb = 0.84, 0.7, 0.38 end
                if tonumber(r.tx) then out.lines[#out.lines + 1] = { r.x, r.y, r.tx, r.ty, cr, cg, cb, 0.3, 1 } end
                local tip = r.mine and "Your people on the road" or (r.toYou and "Coming your way" or "People on the road")
                if r.escorted then tip = tip .. ", with an armed escort" end
                out.marks[#out.marks + 1] = { r.x, r.y, cr, cg, cb, 6, nil, tip }
            end
        end
    end
    if layers.mapCamps then
        for _, g in ipairs(rows.groups or {}) do
            if g.k == "g" and tonumber(g.x) and tonumber(g.y) then
                local cr, cg, cb = 0.78, 0.78, 0.8
                if g.trader then cr, cg, cb = 0.84, 0.7, 0.38 end
                local tip = tostring(g.name) .. (g.trader and ": trades" or "") .. (g.emb and ". Won't trade with you." or "")
                out.marks[#out.marks + 1] = { g.x, g.y, cr, cg, cb, 9, tostring(g.name), tip }
            end
        end
    end
    if layers.mapNews then
        for _, e in ipairs(rows.news or {}) do
            if tonumber(e.gx) and tonumber(e.gy) then
                local text = tostring(e.what or "")
                text = string.gsub(text, "^Word came: ", "")
                out.marks[#out.marks + 1] = { e.gx, e.gy, 0.86, 0.55, 0.85, 7, nil, "Day " .. (math.floor((tonumber(e.h) or 0) / 24) + 1) .. ": " .. text }
            end
        end
    end
    if layers.mapPeople then
        for _, r in ipairs(rows.people or {}) do
            if tonumber(r.x) and tonumber(r.y) then
                local act = r.activity or r.where
                out.marks[#out.marks + 1] = { r.x, r.y, 0.47, 0.67, 0.75, 6, nil, tostring(r.name or "?") .. ((type(act) == "string" and act ~= "") and (": " .. act) or "") }
            end
        end
    end
    return out
end

L.cache, L.cacheAt = nil, -1e12
function L.rows()
    local people = {}
    local M = ALifeLLMTalk
    local get = type(M) == "table" and (M.partyRows or M.partyData) or nil
    if type(get) == "function" then local ok, r = pcall(get, you()); if ok and type(r) == "table" then people = r end end
    local news = {}
    local U = ALifeChronicleUI
    if fn(U, "refresh") then local ok, l = pcall(U.refresh); if ok and type(l) == "table" then news = l end end
    return { routes = view("trRoutes"), runs = view("trRuns"), groups = view("trGroups"), news = news, people = people }
end
function L.layers() local t = {}; for _, l in ipairs(L.LAYERS) do t[l[1]] = K.on(l[1]) end; return t end

function L.render(map)
    if not L.on then return end
    local api = map and map.mapAPI
    if api == nil then return end
    local now = K.nowMs()
    if L.cache == nil or now - L.cacheAt > 2000 then L.cacheAt = now; L.cache = L.build(L.rows(), L.layers()) end
    local D = L.cache
    local w, h = map.width, map.height
    local function ux(x, y) return api:worldToUIX(x, y) end
    local function uy(x, y) return api:worldToUIY(x, y) end
    local function seen(x, y) return x > -40 and y > -40 and x < w + 40 and y < h + 40 end
    local n, cap = 0, K.num("mapMaxLines", 200)
    for _, l in ipairs(D.lines) do
        if n >= cap then break end
        local x1, y1, x2, y2 = ux(l[1], l[2]), uy(l[1], l[2]), ux(l[3], l[4]), uy(l[3], l[4])
        if seen(x1, y1) or seen(x2, y2) then
            n = n + 1
            pcall(function() map.javaObject:DrawLine(nil, x1, y1, x2, y2, l[9] or 1, l[5], l[6], l[7], l[8]) end)
        end
    end
    local mx, my = map:getMouseX(), map:getMouseY()
    local tip = nil
    for _, m in ipairs(D.marks) do
        local x, y = ux(m[1], m[2]), uy(m[1], m[2])
        if seen(x, y) then
            local s = m[6] or 6
            map:drawRect(x - s / 2 - 1, y - s / 2 - 1, s + 2, s + 2, 0.8, 0, 0, 0)
            map:drawRect(x - s / 2, y - s / 2, s, s, 1, m[3], m[4], m[5])
            if m[7] then map:drawText(m[7], x + s, y - 8, m[3], m[4], m[5], 0.9, UIFont.Small) end
            if m[8] and math.abs(mx - x) <= s and math.abs(my - y) <= s then tip = { x = x, y = y, text = m[8], r = m[3], g = m[4], b = m[5] } end
        end
    end
    if tip then
        local tw = getTextManager():MeasureStringX(UIFont.Small, tip.text)
        local tx = math.min(w - tw - 16, tip.x + 12)
        map:drawRect(tx - 6, tip.y + 10, tw + 12, 20, 0.88, 0.07, 0.065, 0.06)
        map:drawText(tip.text, tx, tip.y + 12, tip.r, tip.g, tip.b, 1, UIFont.Small)
    end
end

function L.menu(map, x, y)
    local cm = ISContextMenu.get(0, x, y)
    cm:addOption((L.on and "* " or "") .. "Show layers", nil, function() L.on = not L.on; L.cache = nil end)
    for _, l in ipairs(L.LAYERS) do
        local key = l[1]
        cm:addOption((K.on(key) and "* " or "") .. l[2], nil, function()
            local M = ALifeLLMTalk
            if type(M) == "table" and type(M.settings) == "table" then M.settings[key] = not K.on(key) end
            L.on = true; L.cache = nil
        end)
    end
    return cm
end

local broken = false
function L.install()
    if ISWorldMap == nil or ISWorldMap._alcpLayers then return ISWorldMap ~= nil end
    ISWorldMap._alcpLayers = true
    local render = ISWorldMap.render
    ISWorldMap.render = function(self, ...)
        local r = render(self, ...)
        if L.on and not broken then
            local ok, err = pcall(L.render, self)
            if not ok then broken = true; print("[ALifeFxMap] drawing failed, map layers off for this session: " .. tostring(err)) end
        end
        return r
    end
    local create = ISWorldMap.createChildren
    ISWorldMap.createChildren = function(self, ...)
        local r = create(self, ...)
        pcall(function()
            local label = "Layers"
            local bw = getTextManager():MeasureStringX(UIFont.Small, label) + 20
            local by = 48 + (self.alcpWarButton and 28 or 0)
            local b = ISButton:new(self.width - bw - 12, by, bw, 22, label, self, function(owner, btn)
                L.menu(owner, btn:getAbsoluteX(), btn:getAbsoluteY() + btn:getHeight())
            end)
            b:initialise(); b:instantiate()
            self:addChild(b)
            self.alcpLayersButton = b
        end)
        return r
    end
    return true
end
-- at OnGameStart only: the war map (shared) installs on its own OnGameStart, registered earlier, so its button is
-- made first and ours goes under it
if Events and Events.OnGameStart then Events.OnGameStart.Add(function() pcall(L.install) end) end
print("[ALifeFxMap] ready " .. K.VERSION .. ": map layers (roads, runs, camps, news, your people)")
return L
