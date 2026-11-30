-- A-Life NPC Overhaul pre-1.0 (fancy UI U3, docs/PLAN-UI-FANCY.md): "SHOW THE CAMP'S PLANS".
-- The camp's floor markings were already there (Camp > Show camp markings: patrol points, drop points, posts, the safe
-- room, the kitchen, sick bay...; Work zones had their own switch). Now:
--   * one switch for both (key in Options > Mods, unbound by default; the right-click options still work)
--   * on by itself while the Camp, Build or Work tab is open, back to how it was when you leave
--   * point at a marked tile: one line says what it is ("Patrol point", "Drop point: food", "Safe room"...)
-- Client only; the markings are drawn by the camp files as before (MP: from the camp copy the server sends).
require "ALifeNPCOverhaul/ALifeFx"
local K = ALifeFx
if type(K) ~= "table" then return end
ALifeFxCamp = ALifeFxCamp or {}
local C = ALifeFxCamp
local function M() return ALifeLLMTalk end
local function fn(t, k) return type(t) == "table" and type(t[k]) == "function" end

K.setting("campMarksAuto", true, "Camp markings show on their own while the Camp, Build or Work tab is open")
K.setting("campMarksLabels", true, "Camp markings: point at a marked tile to read what it is")
C.TABS = { camp = true, build = true, work = true }

function C.isOn() local m = M(); return type(m) == "table" and m.cpShow == true end
function C.set(on)
    local m = M()
    if type(m) ~= "table" then return end
    m.cpShow = on == true
    m.wzShow = on == true
end
function C.toggle() C.set(not C.isOn()); C.userOn = C.isOn(); return C.isOn() end

-- auto: while one of the tabs is open the markings are on; leaving puts back what you had
function C.autoStep()
    if not K.on("campMarksAuto") then return end
    local JT = ALifeJournalTabs
    local cur = type(JT) == "table" and JT.cur or nil
    local inTab = type(cur) == "table" and C.TABS[tostring(cur.id)] == true and (not fn(JT, "alive") or JT.alive(cur.page))
    if inTab and not C.auto then
        C.auto = true
        C.before = C.isOn()
        C.set(true)
    elseif not inTab and C.auto then
        C.auto = false
        C.set(C.before == true)
    end
end

-- what's marked where: { x1, y1, x2, y2, z, label } (inclusive tiles). Rebuilt at most once a second.
local function pt(list, p, label)
    if type(p) == "table" and tonumber(p.x) and tonumber(p.y) then
        local x, y = math.floor(p.x), math.floor(p.y)
        list[#list + 1] = { x, y, x, y, math.floor(tonumber(p.z) or 0), label }
    end
end
local function rect(list, a, label)
    if type(a) == "table" and tonumber(a.x1) and tonumber(a.y1) and tonumber(a.x2) and tonumber(a.y2) then
        list[#list + 1] = { math.min(a.x1, a.x2), math.min(a.y1, a.y2), math.max(a.x1, a.x2), math.max(a.y1, a.y2), math.floor(tonumber(a.z) or 0), label }
    end
end
local function data(name) local m = M(); if fn(m, name) then local ok, d = pcall(m[name]); if ok and type(d) == "table" then return d end end return nil end
function C.collect()
    local out = {}
    local d = data("cpData")
    if d then
        for _, p in ipairs(d.patrol or {}) do pt(out, p, "Patrol point") end
        if type(d.farm) == "table" then pt(out, d.farm.water, "Water for the farm") end
        if type(d.fort) == "table" then pt(out, d.fort.depot, "Stockpile for the walls") end
        for _, a in ipairs(d.areas or {}) do rect(out, a, "Collect area") end
        for kind, list in pairs(d.drops or {}) do
            for _, p in ipairs(type(list) == "table" and list or {}) do pt(out, p, "Drop point: " .. tostring(kind)) end
        end
    end
    local al = data("alData")
    if al then
        for _, p in ipairs(al.posts or {}) do pt(out, p, "Alarm post") end
        pt(out, al.safe, "Safe room (on the alarm)")
    end
    local one = { { "arData", "spot", "Armory" }, { "ckData", "kitchen", "Kitchen" }, { "evData", "fire", "Evening fire" },
        { "grData", "memorial", "Memorial" }, { "mdData", "bay", "Sick bay" }, { "cbData", "quarantine", "Quarantine" } }
    for _, o in ipairs(one) do local t = data(o[1]); if t then pt(out, t[o[2]], o[3]) end end
    local AR = ALifeAreas
    if fn(AR, "store") then
        local ok, s = pcall(AR.store)
        if ok and type(s) == "table" then for _, a in ipairs(s.rects or {}) do rect(out, a, "Inside (allowed area)") end end
    end
    local wz = data("wzData")
    if wz then
        for _, zn in pairs(wz.zones or {}) do
            if type(zn) == "table" then
                rect(out, zn, zn.active == false and "Work zone (paused)" or "Work zone: bodies cleared")
                if type(zn.drop) == "table" then pt(out, zn.drop, zn.drop.kind == "burn" and "Burn site" or "Body drop point") end
            end
        end
    end
    return out
end
-- pure: the label at a tile (the smallest marking that covers it wins: a post inside an area reads as the post)
function C.labelAt(list, x, y, z)
    local best, size = nil, 1e12
    for _, m in ipairs(list or {}) do
        if m[5] == z and x >= m[1] and x <= m[3] and y >= m[2] and y <= m[4] then
            local s = (m[3] - m[1] + 1) * (m[4] - m[2] + 1)
            if s < size then best, size = m[6], s end
        end
    end
    return best
end

C.list, C.listAt = {}, -1e12
function C.paint(layer, now)
    C.autoStep()
    if not C.isOn() or not K.on("campMarksLabels") then return end
    if now - C.listAt > 1000 then C.listAt = now; C.list = C.collect() end
    if #C.list == 0 then return end
    local p = nil
    pcall(function() p = ALifeSide.you() end)
    if p == nil then return end
    local pn, z = 0, 0
    pcall(function() pn = p:getPlayerNum(); z = math.floor(p:getZ()) end)
    local mx, my = 0, 0
    pcall(function() mx, my = getMouseX(), getMouseY() end)
    local wx, wy = nil, nil
    pcall(function() wx, wy = screenToIsoX(pn, mx, my, z), screenToIsoY(pn, mx, my, z) end)
    if wx == nil then return end
    local label = C.labelAt(C.list, math.floor(wx), math.floor(wy), z)
    if label == nil then return end
    local tm = getTextManager()
    local tw = tm:MeasureStringX(UIFont.Small, label)
    local x = math.min(layer.width - tw - 14, mx + 16)
    local y = my + 18
    layer:drawRect(x - 6, y - 2, tw + 12, 20, 0.82, 0.07, 0.065, 0.06)
    layer:drawRect(x - 6, y - 2, 3, 20, 0.9, 0.84, 0.70, 0.38)
    layer:drawText(label, x, y, 0.87, 0.88, 0.89, 1, UIFont.Small)
end
K.paint("campMarks", C.paint)

-- the key (Options > Mods > A-Life NPC Overhaul > "Camp markings show / hide")
local function typing()
    local ok, busy = pcall(function() return type(ISChat) == "table" and ISChat.instance ~= nil and ISChat.instance.focused == true end)
    return ok and busy
end
function C.keyPressed(key)
    local opt = type(ALifeRadial) == "table" and ALifeRadial.campMarksKeyOpt or nil
    local k = nil
    pcall(function() k = opt and opt:getValue() end)
    if not k or k == 0 or key ~= k or typing() then return false end
    local on = C.toggle()
    if fn(M(), "momToast") then pcall(M().momToast, on and "Camp markings on." or "Camp markings off.", 0.8, 0.8, 0.8, "camp") end
    return true
end
if Events and Events.OnKeyPressed and not C._keyHooked then
    C._keyHooked = true
    Events.OnKeyPressed.Add(function(key) pcall(C.keyPressed, key) end)
end
print("[ALifeFxCamp] ready " .. K.VERSION .. ": camp markings (one switch, auto in Camp / Build / Work, labels)")
return C
