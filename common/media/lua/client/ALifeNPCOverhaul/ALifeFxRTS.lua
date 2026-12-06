-- A-Life NPC Overhaul pre-1.0 (fancy UI U1, docs/PLAN-UI-FANCY.md): RTS SELECT + POINT ORDERS (step one of "god view").
--   * middle-drag on the world: a box; your people inside it are selected (companions with you and people at camp)
--   * middle-click someone: add / take them off the selection
--   * middle-click the ground with people selected: a small order menu right there, only the orders that fit the spot:
--     Go here, Hold here, Watch there, Attack that (one of the dead or a hostile there), Clear the building (inside one),
--     Stack up on / Breach the door (a door there), Take cover, Regroup on me, Clear selection
--   * selected: a coloured outline on the body (unverified on A-Life's bodies: guarded) and a floor tint under them,
--     names small over their heads
--   * Esc drops the selection; so do death, leaving the party, or walking out of range
-- Right-click stays vanilla's. Orders go one person at a time through M.rtsOrder (shared ALifeRTS; MP: the server
-- checks it, the sender is the player). Joypad: not used (mouse only).
require "ALifeNPCOverhaul/ALifeFx"
require "ALifeNPCOverhaul/ALifeRTS"
local K = ALifeFx
if type(K) ~= "table" then return end
ALifeFxRTS = ALifeFxRTS or {}
local X = ALifeFxRTS
local function fn(t, k) return type(t) == "table" and type(t[k]) == "function" end

K.setting("rtsOn", true, "RTS orders: middle-drag to select your people, middle-click a spot to give an order")
K.setting("rtsOutline", true, "RTS orders: outline selected people (else only a mark on the floor)")
K.setting("rtsMaxSel", 12, "RTS orders: most people selected at once", { 6, 12, 20 })
K.setting("rtsMaxTiles", 60, "RTS orders: how far away a spot can be (tiles)", { 30, 60, 100 })
K.setting("rtsResidentMin", 20, "RTS orders: people at camp hold a spot this long before going back to camp life (minutes)", { 10, 20, 60 })

X.sel = X.sel or {}       -- uid -> true
X.selN = X.selN or 0
X.drawCache, X.drawCacheAt = X.drawCache or nil, X.drawCacheAt or -1e12
X.drag = nil              -- { x0, y0, x1, y1 } screen
X.DRAG_PX = 6

local function you() local p = nil; pcall(function() p = ALifeSide.you() end); return p end
local function M() return ALifeLLMTalk end

-- rows of people you can order, with a screen position (body when this client has it, else the row's spot)
X.rows, X.rowsAt = {}, -1e12
function X.people(now)
    if now - X.rowsAt < 400 then return X.rows end
    X.rowsAt = now
    local m = M()
    local get = type(m) == "table" and (m.partyRows or m.partyData) or nil
    local out = {}
    if type(get) == "function" then
        local ok, rows = pcall(get, you())
        for _, r in ipairs(ok and type(rows) == "table" and rows or {}) do if type(r) == "table" and r.uid then out[#out + 1] = r end end
    end
    X.rows = out
    -- the selection loses anyone who's gone
    local live = {}
    for _, r in ipairs(out) do live[tostring(r.uid)] = true end
    local gone = {}
    for uid in pairs(X.sel) do if not live[uid] then gone[#gone + 1] = uid end end
    for _, uid in ipairs(gone) do X.select(uid, false) end
    return out
end
local function shellOf(uid) local s = nil; pcall(function() s = ProjectALife.Talk.shellFor(tostring(uid)) end); return s end
function X.posOf(r)
    local sh = shellOf(r.uid)
    if sh ~= nil then local x, y, z = nil, nil, nil; pcall(function() x, y, z = sh:getX(), sh:getY(), sh:getZ() end); if x then return x, y, z, sh end end
    if tonumber(r.x) and tonumber(r.y) then return tonumber(r.x), tonumber(r.y), tonumber(r.z) or 0, nil end
    return nil
end

-- pure: who's inside a screen box. pts = { { uid, sx, sy } }
function X.inBox(pts, x0, y0, x1, y1)
    local ax, bx = math.min(x0, x1), math.max(x0, x1)
    local ay, by = math.min(y0, y1), math.max(y0, y1)
    local out = {}
    for _, p in ipairs(pts) do if p.sx >= ax and p.sx <= bx and p.sy >= ay - 40 and p.sy <= by + 10 then out[#out + 1] = p.uid end end
    return out
end
-- pure: the nearest person to a screen point within px
function X.nearest(pts, mx, my, px)
    local best, bd = nil, (px or 24) ^ 2
    for _, p in ipairs(pts) do
        local d = (p.sx - mx) ^ 2 + (p.sy - 30 - my) ^ 2
        if d < bd then best, bd = p.uid, d end
    end
    return best
end
-- pure: which orders fit a spot. spot = { building, door, threat }; residentsOnly = every selected one lives at camp
function X.ordersFor(spot, residentsOnly)
    local list = { "go", "hold", "watch" }
    if not residentsOnly then
        if spot.threat then table.insert(list, 1, "attack") end
        if spot.door then list[#list + 1] = "stack"; list[#list + 1] = "breach" end
        if spot.building then list[#list + 1] = "clear" end
        list[#list + 1] = "cover"; list[#list + 1] = "regroup"
    end
    return list
end

function X.select(uid, on)
    uid = tostring(uid)
    if on and not X.sel[uid] then
        if X.selN >= K.num("rtsMaxSel", 12) then return false end
        X.sel[uid] = true; X.selN = X.selN + 1
    elseif not on and X.sel[uid] then
        X.sel[uid] = nil; X.selN = X.selN - 1
        local sh = shellOf(uid)
        if sh then pcall(function() sh:setOutlineHighlight(false) end) end
    end
    if (on and X.sel[uid]) or (not on) then X.drawCache = nil end
    return true
end
function X.clear()
    for uid in pairs(X.sel) do X.select(uid, false) end
    X.sel, X.selN = {}, 0
end

-- what's at a world spot (client view of the world): a building, a door, the dead / a hostile
function X.spotAt(x, y, z)
    local spot = { x = x, y = y, z = z }
    pcall(function()
        local sq = getCell():getGridSquare(math.floor(x), math.floor(y), math.floor(z))
        if sq == nil then return end
        spot.building = sq:getBuilding() ~= nil
        local objs = sq:getObjects()
        for i = 0, objs:size() - 1 do if instanceof(objs:get(i), "IsoDoor") then spot.door = true end end
    end)
    pcall(function()
        local list = getCell():getZombieList()
        for i = 0, list:size() - 1 do
            local zb = list:get(i)
            if zb and not zb:isDead() and math.abs(zb:getX() - x) <= 1.5 and math.abs(zb:getY() - y) <= 1.5 then spot.threat = true; break end
        end
    end)
    return spot
end

function X.send(orderId, spot)
    local m = M()
    if not fn(m, "rtsOrder") then return 0 end
    local n = 0
    for uid in pairs(X.sel) do
        local isRes = X.isResident(uid)
        local o = ALifeRTS and ALifeRTS.ORDERS[orderId]
        if o and (not isRes or o.res) then
            pcall(m.rtsOrder, uid, orderId, spot.x, spot.y, spot.z)
            n = n + 1
        end
    end
    X.mark = { x = spot.x, y = spot.y, z = spot.z, at = K.nowMs() }
    return n
end
function X.isResident(uid)
    for _, r in ipairs(X.rows) do if tostring(r.uid) == uid then return r.atBase == true end end
    return false
end
function X.menu(pn, mx, my, spot)
    local allRes = true
    for uid in pairs(X.sel) do if not X.isResident(uid) then allRes = false end end
    local cm = ISContextMenu.get(pn or 0, mx, my)
    local R = ALifeRTS
    for _, id in ipairs(X.ordersFor(spot, allRes)) do
        local o = R and R.ORDERS[id]
        if o then cm:addOption(o.label .. (X.selN > 1 and (" (" .. X.selN .. ")") or ""), nil, function() X.send(id, spot) end) end
    end
    cm:addOption("Clear selection", nil, function() X.clear() end)
    return cm
end

-- the mouse: polled each frame (vanilla has no middle-button event; isMouseButtonDown(2) is the middle button)
X.down = false
local function middle() local d = false; pcall(function() d = isMouseButtonDown(2) == true end); return d end
function X.step(layer, now)
    if not K.on("rtsOn") then if X.selN > 0 then X.clear() end; return end
    -- Idle RTS overlay: when nobody is selected and no drag/order mark is active, only poll
    -- the middle button. Do not query the player, mouse coordinates, or rebuild party rows.
    local isDown = middle()
    if not isDown and not X.down and X.selN <= 0 then
        if X.mark ~= nil and now - X.mark.at > 1500 then X.mark = nil end
        return
    end
    local p = you()
    if p == nil then return end
    local pn, pz = 0, 0
    pcall(function() pn = p:getPlayerNum(); pz = math.floor(p:getZ()) end)
    local mx, my = 0, 0
    pcall(function() mx, my = getMouseX(), getMouseY() end)
    local rows = X.people(now)
    if isDown and not X.down then
        X.down = true
        X.drag = { x0 = mx, y0 = my, x1 = mx, y1 = my, moved = false }
    elseif isDown and X.drag then
        X.drag.x1, X.drag.y1 = mx, my
        if math.abs(mx - X.drag.x0) + math.abs(my - X.drag.y0) > X.DRAG_PX then X.drag.moved = true end
    elseif not isDown and X.down then
        X.down = false
        local d = X.drag
        X.drag = nil
        local pts = {}
        for _, r in ipairs(rows) do
            local x, y, z = X.posOf(r)
            if x then local sx, sy = K.toScreen(x, y, z, pn); if sx then pts[#pts + 1] = { uid = tostring(r.uid), sx = sx, sy = sy } end end
        end
        if d and d.moved then
            local shift = false
            pcall(function() shift = isShiftKeyDown() == true end)
            if not shift then X.clear() end
            for _, uid in ipairs(X.inBox(pts, d.x0, d.y0, d.x1, d.y1)) do X.select(uid, true) end
        else
            local who = X.nearest(pts, mx, my, 24)
            if who then X.select(who, not X.sel[who])
            elseif X.selN > 0 then
                local wx, wy = nil, nil
                pcall(function() wx, wy = screenToIsoX(pn, mx, my, pz), screenToIsoY(pn, mx, my, pz) end)
                if wx then pcall(X.menu, pn, mx, my, X.spotAt(wx, wy, pz)) end
            end
        end
    end
end

function X.paint(layer, now)
    X.step(layer, now)
    -- the box
    local d = X.drag
    if d and d.moved then
        local x, y = math.min(d.x0, d.x1), math.min(d.y0, d.y1)
        local w, h = math.abs(d.x1 - d.x0), math.abs(d.y1 - d.y0)
        layer:drawRect(x, y, w, h, 0.12, 0.47, 0.67, 0.75)
        layer:drawRectBorder(x, y, w, h, 0.9, 0.47, 0.67, 0.75)
    end
    if X.selN <= 0 and X.mark == nil then return end
    local p = you()
    local pn = 0
    pcall(function() pn = p:getPlayerNum() end)
    local outline = K.on("rtsOutline")
    -- Selected actors move continuously, but resolving shells and projecting every selected
    -- actor on every render frame is redundant. Refresh draw inputs at 10 Hz; keep highlights
    -- and text drawing live each frame so the selection remains visible and interactive.
    if X.drawCache == nil or now - X.drawCacheAt >= 100 then
        X.drawCacheAt = now
        local cache = {}
        for _, r in ipairs(X.rows) do
            local uid = tostring(r.uid)
            if X.sel[uid] then
                local x, y, z, sh = X.posOf(r)
                if x then
                    local sx, sy, zoom = K.toScreen(x, y, z, pn)
                    local name = string.match(tostring(r.name or ""), "^(%S+)") or ""
                    cache[#cache + 1] = { x = x, y = y, z = z, shell = sh, sx = sx, sy = sy, zoom = zoom, name = name }
                end
            end
        end
        X.drawCache = cache
    end
    for _, item in ipairs(X.drawCache or {}) do
        local sh = item.shell
        if sh and outline then pcall(function() sh:setOutlineHighlight(true); sh:setOutlineHighlightCol(0.47, 0.67, 0.75, 1) end)
        elseif sh then pcall(function() sh:setOutlineHighlight(false) end) end
        if type(addAreaHighlightForPlayer) == "function" then
            pcall(addAreaHighlightForPlayer, pn, math.floor(item.x), math.floor(item.y), math.floor(item.x) + 1,
                math.floor(item.y) + 1, math.floor(item.z), 0.47, 0.67, 0.75, 0.55)
        end
        if item.sx then
            layer:drawTextCentre(item.name, item.sx, item.sy - 150 / (item.zoom or 1), 0.6, 0.8, 0.9, 0.95, UIFont.Small)
        end
    end
    -- where the last order went (a short floor mark)
    local mk = X.mark
    if mk then
        local age = now - mk.at
        if age > 1500 then X.mark = nil
        elseif type(addAreaHighlightForPlayer) == "function" then
            pcall(addAreaHighlightForPlayer, pn, math.floor(mk.x), math.floor(mk.y), math.floor(mk.x) + 1, math.floor(mk.y) + 1, math.floor(mk.z or 0), 0.84, 0.70, 0.38, 0.7 * (1 - age / 1500))
        end
    end
end
K.paint("rts", X.paint)

-- Esc drops the selection
if Events and Events.OnKeyPressed and not X._keyHooked then
    X._keyHooked = true
    Events.OnKeyPressed.Add(function(key)
        local esc = 1
        pcall(function() esc = Keyboard.KEY_ESCAPE end)
        if key == esc and X.selN > 0 then pcall(X.clear) end
    end)
end
print("[ALifeFxRTS] ready " .. K.VERSION .. ": middle-drag to select your people, middle-click a spot for orders")
return X
