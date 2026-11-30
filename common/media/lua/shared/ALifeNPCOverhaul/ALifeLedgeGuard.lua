-- A-Life NPC Overhaul pre-1.0: LEDGE GUARD ("my dudes keep falling off platforms, 30 broken legs").
-- Source read (42.21 jar): IsoGameCharacter.updateFalling drops anyone standing on a square with no floor, and DoLand
-- rolls the leg damage. zombie.pathfind never plans a drop, so the falls are NPCs leaving the planned path (straight
-- steer after a path failure, a repath, a position write) and stepping onto open air on an upper level.
-- This looks one stride ahead of every moving A-Life NPC above ground. If the square ahead has no floor (and is not
-- stairs), the move is cancelled the same way A-Life cancels its own (PathFindBehavior2 cancel + setPath2(nil) + not moving),
-- BEFORE the step off. A-Life then gives them a new order as usual. Deliberate climbs (isClimbing) are left alone.
-- Verified calls: IsoGridSquare:TreatAsSolidFloor / HasStairs (vanilla DebugChunkState + PolygonalMap2), getGridSquare,
-- IsoGameCharacter getForwardDirectionX/Y, isMoving, isClimbing, isDead, getPathFindBehavior2, setPath2, setMoving.
-- All numbers are player settings (ledgeGuard, ledgeLookTiles, ledgeCheckMs).
require "ALifeNPCOverhaul/AA_Side"
-- world logic (moves NPCs): the one side switch. Tick only where the world runs (SP / server), never on an MP client.
local Events, ALifeHealth = ALifeSide.hooks("world", "ALifeLedgeGuard")
ALifeLedgeGuard = ALifeLedgeGuard or {}
local L = ALifeLedgeGuard
local TAG = "[ALifeLedgeGuard]"
L.VERSION = ALifeSide.MOD_VERSION
L.DEFAULTS = {
    ledgeGuard = true,     -- stop NPCs before they step onto a square with no floor
    ledgeLookTiles = 1.0,  -- how far ahead (tiles) they look
    ledgeCheckMs = 150,    -- how often (ms) the guard looks
}
L.KEYS = { "ledgeGuard", "ledgeLookTiles", "ledgeCheckMs" }
L.metrics = L.metrics or { checks = 0, stops = 0, errors = 0 }
L.holdUntil = L.holdUntil or {}

local function log(msg) print(TAG .. " " .. tostring(msg)) end
local function num(v, d) v = tonumber(v); if v == nil or v ~= v then return d end return v end
local function nowMs() return type(getTimestampMs) == "function" and getTimestampMs() or 0 end

-- settings: keys go in fileKeys at LOAD time or they reset on restart
pcall(function() require "ALifeLLMTalk/ALifeLLMTalk_Main" end)
local function register()
    local m = ALifeLLMTalk
    if type(m) ~= "table" then return end
    m.settings = type(m.settings) == "table" and m.settings or {}
    m.fileKeys = type(m.fileKeys) == "table" and m.fileKeys or nil
    for _, k in ipairs(L.KEYS) do
        if m.settings[k] == nil then m.settings[k] = L.DEFAULTS[k] end
        if m.fileKeys ~= nil then
            local have = false
            for _, x in ipairs(m.fileKeys) do if x == k then have = true end end
            if not have then m.fileKeys[#m.fileKeys + 1] = k end
        end
    end
end
register()

function L.setting(key)
    local m = ALifeLLMTalk
    local v = nil
    if type(m) == "table" and type(m.settings) == "table" then v = m.settings[key] end
    if v == nil then v = L.DEFAULTS[key] end
    return v
end
function L.on() return L.setting("ledgeGuard") ~= false end

local function openAir(sq)
    if sq == nil then return false end
    if type(sq.TreatAsSolidFloor) ~= "function" then return false end
    if sq:TreatAsSolidFloor() then return false end
    if type(sq.HasStairs) == "function" and sq:HasStairs() then return false end
    return true
end

-- true when the square one stride ahead of the NPC (same level) is open air.
-- Looks along the way they FACE and along the way they really MOVED since the last look (dx, dy): a body steered
-- straight (no path) or turning at a corner moves a different way than it faces. A fast mover looks further.
function L.ledgeAhead(shell, dx, dy)
    local z = math.floor(num(shell:getZ(), 0) + 0.05)
    if z <= 0 then return false end
    local cell = getCell()
    if cell == nil then return false end
    local x, y = shell:getX(), shell:getY()
    local here = cell:getGridSquare(math.floor(x), math.floor(y), z)
    if here == nil or openAir(here) then return false end -- not on a floor: already falling or unloaded, not ours to stop
    local look = math.max(0.3, num(L.setting("ledgeLookTiles"), 1.0))
    local dirs = {}
    local fx, fy = num(shell:getForwardDirectionX(), 0), num(shell:getForwardDirectionY(), 0)
    local len = math.sqrt(fx * fx + fy * fy)
    if len >= 0.01 then dirs[#dirs + 1] = { fx / len, fy / len, look } end
    dx, dy = num(dx, 0), num(dy, 0)
    local moved = math.sqrt(dx * dx + dy * dy)
    if moved >= 0.02 then dirs[#dirs + 1] = { dx / moved, dy / moved, math.max(look, moved * 3) } end
    for _, d in ipairs(dirs) do
        for _, k in ipairs({ 0.5, 1.0 }) do
            local sq = cell:getGridSquare(math.floor(x + d[1] * d[3] * k), math.floor(y + d[2] * d[3] * k), z)
            if sq ~= nil and openAir(sq) then return true, sq end
        end
    end
    return false
end

-- what the NPC was doing when it went over (for the console + the video people send)
local function doing(shell, data)
    local t = {}
    pcall(function() t[#t + 1] = "moving=" .. tostring(shell:isMoving()) end)
    pcall(function() t[#t + 1] = "climbing=" .. tostring(shell:isClimbing()) end)
    pcall(function() t[#t + 1] = "pathActive=" .. tostring(data.ProjectALifePathActive) end)
    pcall(function() if data.ProjectALifeInjured ~= nil then t[#t + 1] = "injured=" .. tostring(data.ProjectALifeInjured) end end)
    pcall(function()
        local line = ALifeLLMTalk and ALifeLLMTalk.activityLine and ALifeLLMTalk.activityLine(data.ProjectALifeUID)
        if line then t[#t + 1] = "activity=" .. tostring(line) end
    end)
    pcall(function()
        local W = ProjectALife and ProjectALife.ActorRegistry
        local rec = W and W.read and W.read(data.ProjectALifeUID)
        if type(rec) == "table" then
            if rec.activity ~= nil then t[#t + 1] = "alife=" .. tostring(rec.activity) end
            if type(rec.memory) == "table" and rec.memory.orderedTo ~= nil then t[#t + 1] = "ordered" end
        end
    end)
    return table.concat(t, " ")
end

function L.stop(shell)
    pcall(function()
        local behavior = shell:getPathFindBehavior2()
        if behavior ~= nil then behavior:cancel() end
    end)
    pcall(function() shell:setPath2(nil) end)
    pcall(function() shell:setMoving(false) end)
    pcall(function() shell:setVariable("bMoving", false) end)
    pcall(function() shell:setVariable("bPathfind", false) end)
    pcall(function()
        local data = shell:getModData()
        if type(data) == "table" then data.ProjectALifePathActive = nil end
    end)
end

function L.tick()
    if not L.on() then return end
    if ALifeSide.client() then return end
    local now = nowMs()
    if now < num(L.nextMs, 0) then return end
    L.nextMs = now + math.max(50, num(L.setting("ledgeCheckMs"), 150))
    local cell = getCell()
    local list = cell ~= nil and cell.getZombieList ~= nil and cell:getZombieList() or nil
    if list == nil then return end
    L.gen = (L.gen or 0) + 1
    L.last = L.last or {}
    for i = 0, list:size() - 1 do
        local shell = list:get(i)
        local ok, err = pcall(function()
            if shell == nil or shell:isDead() then return end
            local data = shell:getModData()
            if type(data) ~= "table" or type(data.ProjectALifeUID) ~= "string" then return end -- A-Life people only
            local uid = data.ProjectALifeUID
            local x, y, z = shell:getX(), shell:getY(), shell:getZ()
            local prev = L.last[uid]
            L.last[uid] = { x = x, y = y, z = z, gen = L.gen, fellAt = prev and prev.fellAt or nil }
            local dx, dy = 0, 0
            if prev ~= nil and prev.gen == L.gen - 1 then
                dx, dy = x - prev.x, y - prev.y
                if dx * dx + dy * dy > 400 then dx, dy = 0, 0 end -- a teleport is not a step
                -- fell: lost height over a square that has no floor (stairs and ladders are not falls)
                if z < prev.z - 0.3 and prev.z >= 0.95 and (prev.fellAt == nil or now - prev.fellAt > 4000) then
                    local pz = math.floor(prev.z + 0.05)
                    local sq = cell:getGridSquare(math.floor(prev.x), math.floor(prev.y), pz)
                    local sq2 = cell:getGridSquare(math.floor(x), math.floor(y), pz)
                    if (sq ~= nil and openAir(sq)) or (sq2 ~= nil and openAir(sq2)) then
                        L.last[uid].fellAt = now
                        L.metrics.falls = (L.metrics.falls or 0) + 1
                        log(string.format("FELL %s from z%d at (%s,%s) to z%s: %s | falls so far %d, edge stops %d", uid, pz,
                            ALifeFmtDec(prev.x, 1), ALifeFmtDec(prev.y, 1), ALifeFmtDec(z, 1), doing(shell, data), L.metrics.falls, L.metrics.stops))
                    end
                end
            end
            if z < 0.95 then return end
            -- moving by the game's word, or by the position (a body steered straight is not always "moving")
            local stepped = dx * dx + dy * dy >= 0.0004
            if shell:isClimbing() or not (shell:isMoving() or stepped) then return end
            L.metrics.checks = L.metrics.checks + 1
            local ledge, sq = L.ledgeAhead(shell, dx, dy)
            if ledge then
                L.stop(shell)
                L.metrics.stops = L.metrics.stops + 1
                if L.metrics.stops <= 20 or L.metrics.stops % 50 == 0 then
                    log(string.format("stopped %s at the edge (%s,%s,z%d) #%d", uid, ALifeFmtDec(shell:getX(), 1), ALifeFmtDec(shell:getY(), 1), -- pre-1.0: no %.1f (Kahlua throws)
                        math.floor(shell:getZ() + 0.05), L.metrics.stops))
                end
            end
        end)
        if not ok then
            L.metrics.errors = L.metrics.errors + 1
            if not L.errLogged then L.errLogged = true; log("check error (once): " .. tostring(err)) end
        end
    end
    -- forget people not seen this look (unloaded, dead, gone)
    local gone = {}
    for uid, p in pairs(L.last) do if p.gen ~= L.gen then gone[#gone + 1] = uid end end
    for _, uid in ipairs(gone) do L.last[uid] = nil end
end

if type(Events) == "table" then
    ALifeHealth.tickAdd("ledgeGuard", L.tick) -- side switch: skipped on an MP client (was added there, then bailed each tick)
    local function start()
        register()
        if not L.said then
            L.said = true
            log("ready v" .. L.VERSION .. ": ledge guard (" .. (L.on() and "on" or "off") .. ")")
        end
    end
    if Events.OnGameStart ~= nil then Events.OnGameStart.Add(start) end -- world mode: OnServerStarted on a server
end
