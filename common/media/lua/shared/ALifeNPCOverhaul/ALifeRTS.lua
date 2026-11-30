-- A-Life NPC Overhaul pre-1.0 (fancy UI U1, docs/PLAN-UI-FANCY.md): RTS ORDERS, the world side.
-- The client (ALifeFxRTS: middle-drag to select, middle-click a spot) sends one call per person:
--   M.rtsOrder(uid, orderId, x, y, z, player)   (MP: ALifeRemote "mcall", the sender is the player)
-- Here it is checked and carried out with what already exists, nothing new is invented:
--   * your A-Life companions: A-Life's own point orders (ALifeCommands.order -> Companions.order): go_to, hold_there,
--     watch_there, attack_target, clear_building, stack_door, breach, take_cover, regroup. A-Life itself refuses
--     people who aren't yours and spots with no footing.
--   * people who live at your camp (Jeem residents / settlers): the patch's hold order (ALifeTalkPatch.order "hold",
--     the same one Brain 2 fights use) at that spot for rtsResidentMin minutes, then back to camp life. Only go / hold /
--     watch for them (they're not a fire team).
--   * the leader gate first (ALifeLeaderGate.mayOrder): only whoever leads gives orders.
--   * the spot must be within rtsMaxTiles of you.
-- Answer: a toast to the one who gave it ("Tom: on it." / "Rae can't: no footing there.").
require "ALifeNPCOverhaul/AA_Side"
require "ALifeNPCOverhaul/ALifeRemote"
ALifeRTS = ALifeRTS or {}
local RT = ALifeRTS
local function fn(t, k) return type(t) == "table" and type(t[k]) == "function" end
local function M() return ALifeLLMTalk end

RT.DEFAULTS = { rtsOn = true, rtsMaxTiles = 60, rtsResidentMin = 20, rtsMaxSel = 12 }
do
    local m = M()
    if type(m) == "table" and type(m.settings) == "table" then
        m.fileKeys = m.fileKeys or {}
        local have = {}
        for _, k in ipairs(m.fileKeys) do have[k] = true end
        for k, v in pairs(RT.DEFAULTS) do
            if m.settings[k] == nil then m.settings[k] = v end
            if not have[k] then m.fileKeys[#m.fileKeys + 1] = k end
        end
    end
end
function RT.set(k)
    local m, v = M(), nil
    if type(m) == "table" and type(m.settings) == "table" then v = m.settings[k] end
    if v == nil then v = RT.DEFAULTS[k] end
    return v
end
function RT.num(k) return tonumber(RT.set(k)) or tonumber(RT.DEFAULTS[k]) or 0 end

-- the orders: id -> { label, a = A-Life order (companions), res = true when residents can take it, point }
RT.ORDERS = {
    go = { label = "Go here", a = "go_to", res = true },
    hold = { label = "Hold here", a = "hold_there", res = true },
    watch = { label = "Watch there", a = "watch_there", res = true },
    attack = { label = "Attack that", a = "attack_target" },
    clear = { label = "Clear the building", a = "clear_building" },
    stack = { label = "Stack up on the door", a = "stack_door" },
    breach = { label = "Breach the door", a = "breach" },
    cover = { label = "Take cover", a = "take_cover", nopoint = true },
    regroup = { label = "Regroup on me", a = "regroup", nopoint = true },
}
RT.WHY = { no_footing = "can't stand there", not_yours = "isn't yours to order", no_companions = "isn't with you", refused = "won't",
    unknown_order = "doesn't know that order", far = "that's too far away", stranger = "doesn't take orders from you",
    member = "only takes orders from whoever leads", resident = "isn't one for that kind of work", unknown = "isn't one of yours", error = "couldn't" }

local function PA() return type(ProjectALife) == "table" and ProjectALife or {} end
local function nameOf(uid)
    local m = M()
    if fn(m, "qolName") then local ok, n = pcall(m.qolName, uid); if ok and n then return string.match(tostring(n), "^(%S+)") or tostring(n) end end
    return "They"
end
function RT.isCompanion(player, uid)
    local C = PA().Companions
    if not (fn(C, "playerKey") and fn(C, "roster")) then return false end
    local ok, list = pcall(function() return C.roster(C.playerKey(player)) end)
    for _, u in ipairs(ok and type(list) == "table" and list or {}) do if tostring(u) == uid then return true end end
    return false
end
function RT.isResident(uid)
    local m = M()
    if not fn(m, "settlersHome") then return false end
    local ok, _, list = pcall(m.settlersHome, nil)
    for _, u in ipairs(ok and type(list) == "table" and list or {}) do if tostring(u) == uid then return true end end
    return false
end
-- the call: true or false + a reason key
function RT.order(player, uid, orderId, x, y, z)
    if RT.set("rtsOn") == false then return false, "refused" end
    if player == nil or uid == nil then return false, "error" end
    uid = tostring(uid)
    local o = RT.ORDERS[tostring(orderId)]
    if o == nil then return false, "unknown_order" end
    x, y, z = tonumber(x), tonumber(y), tonumber(z) or 0
    if not o.nopoint then
        if x == nil or y == nil then return false, "error" end
        local px, py = nil, nil
        pcall(function() px, py = player:getX(), player:getY() end)
        local far = RT.num("rtsMaxTiles")
        if px == nil or (px - x) ^ 2 + (py - y) ^ 2 > far * far then return false, "far" end
    end
    local LG = ALifeLeaderGate
    if fn(LG, "mayOrder") then
        local ok, may, why = pcall(LG.mayOrder, player, uid, RT.isResident)
        if ok and may == false then return false, why or "refused" end
    end
    local pt = (not o.nopoint) and { x = math.floor(x), y = math.floor(y), z = math.floor(z) } or nil
    if RT.isCompanion(player, uid) then
        local L = ALifeCommands
        if not fn(L, "order") then return false, "error" end
        local ok, done, why = pcall(L.order, player, uid, o.a, pt)
        if not ok then return false, "error" end
        return done == true, why
    end
    if RT.isResident(uid) then
        if not o.res then return false, "resident" end
        local P = ALifeTalkPatch
        if not fn(P, "order") then return false, "error" end
        local ok, done, why = pcall(P.order, uid, "hold", pt, RT.num("rtsResidentMin") * 60000, "rts", player)
        if not ok then return false, "error" end
        return done == true, why
    end
    return false, "unknown"
end
-- exposed: the client calls M.rtsOrder(uid, orderId, x, y, z) (player last; on an MP client the sender)
function RT.exposed(uid, orderId, x, y, z, player)
    player = player or ALifeSide.you()
    local ok, why = RT.order(player, uid, orderId, x, y, z)
    local who = nameOf(tostring(uid))
    local text = ok and (who .. ": on it.") or (who .. " " .. (RT.WHY[tostring(why)] or RT.WHY.refused) .. ".")
    if ALifeSide.mpServer() then pcall(ALifeSide.outToast, player, text, ok and 200 or 240, ok and 220 or 170, ok and 200 or 130)
    else
        local m = M()
        if fn(m, "momToast") then pcall(m.momToast, text, ok and 0.78 or 0.94, ok and 0.86 or 0.67, ok and 0.78 or 0.51, ok and "camp" or "news") end
    end
    return ok
end
do
    local m = M()
    if type(m) == "table" then m.rtsOrder = RT.exposed end
    if fn(ALifeRemote, "expose") then ALifeRemote.expose("rtsOrder", 5, 6) end
end
print("[ALifeRTS] ready " .. tostring(ALifeSide.MOD_VERSION) .. ": point orders from the RTS select (companions: A-Life orders; residents: hold there)")
return RT
