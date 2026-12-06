-- ALifeTalk_PermanentNPCs.lua (v3 - performance fix)
-- Drop into the Talk mod.
-- Much lighter: no full registry scans every tick, heavy work only every few seconds.

require "ALifeNPCOverhaul/AA_Side"
local Events, ALifeHealth = ALifeSide.hooks("world", "ALifeTalk_PermanentNPCs") -- pre-1.0 MP: one side switch (docs/PLAN-MP.md)
local TAG = "ALifeTalk_NPCCopies"
local Copies = {
    data = nil,
    pendingRespawn = {},
    lastHeavy = 0,
    heavyIntervalMs = 4000,     -- start a refresh pass every 4s; process it over bounded ALifeTick slices
    captureIntervalMs = 15000,  -- nearby discovery is broader; do not rescan the whole registry every 4s
    lastCapture = 0,
    heavyQueue = nil,
    heavyCursor = 1,
    heavyScan = nil,
    heavyBudgetMs = 1,
    heavyMaxPerCall = 4,
    heavyScanMaxPerCall = 16,
    lastSaveMs = 0,
    saveIntervalMs = 5000,
    respawnCheckMs = 2500,
    respawnBudgetPerCall = 16,
    respawnBudgetMs = 2,
    respawnCursor = nil,
    respawnSeen = {},
    respawnPlayerX = nil,
    respawnPlayerY = nil,
    respawnIsMp = false,
    respawnLastSweepMs = 0,
    dirty = false,
    respawnRadius = 45,
    maxRespawnTries = 6,
}

local function nowMs()
    if type(getTimestampMs) == "function" then return getTimestampMs() end
    return math.floor(os.time() * 1000)
end

local function getData()
    if Copies.data then return Copies.data end
    local d
    pcall(function() d = ModData.getOrCreate(TAG) end)
    if type(d) ~= "table" then d = {} end
    if type(d.npcs) ~= "table" then d.npcs = {} end
    Copies.data = d
    return d
end

local function save()
    local ok = pcall(function()
        if ModData.add then ModData.add(TAG, getData()) end
    end)
    if ok then Copies.dirty = false end
end

local function deepCopy(t, seen)
    if type(t) ~= "table" then return t end
    seen = seen or {}
    if seen[t] then return seen[t] end
    local r = {}
    seen[t] = r
    for k, v in pairs(t) do
        r[deepCopy(k, seen)] = deepCopy(v, seen)
    end
    return r
end

local function snapshot(actor)
    if type(actor) ~= "table" or type(actor.uid) ~= "string" then return nil end
    return {
        uid = actor.uid,
        generation = actor.generation or 0,
        profileId = actor.profileId,
        factionId = actor.factionId,
        worldPosition = actor.worldPosition and {
            x = actor.worldPosition.x,
            y = actor.worldPosition.y,
            z = actor.worldPosition.z or 0,
        } or nil,
        memory = deepCopy(actor.memory or {}),
        lifecycle = actor.lifecycle,
        savedAtMs = nowMs(),
    }
end

local function store(actor)
    local snap = snapshot(actor)
    if not snap then return end
    local d = getData()
    local old = d.npcs[snap.uid]
    if old == nil or (snap.lifecycle ~= "dead" and (old.lifecycle == "dead" or snap.savedAtMs > (old.savedAtMs or 0))) then
        d.npcs[snap.uid] = snap
        Copies.dirty = true
    end
end

local function getStored(uid)
    return getData().npcs[tostring(uid)]
end

-- Relationship tab fallback (light)
local function wrapRelationshipData()
    local M = ALifeLLMTalk
    if type(M) ~= "table" or type(M.relationshipData) ~= "function" or M._permWrapped then return end
    local original = M.relationshipData
    M.relationshipData = function(uid, player)
        local result = original(uid, player)
        if result ~= nil then return result end
        local snap = getStored(uid)
        if not snap then return nil end
        local name = "Someone"
        pcall(function()
            local pa = ProjectALife
            if pa and pa.Names and type(pa.Names.of) == "function" then
                name = pa.Names.of(snap) or name
            end
        end)
        return {
            uid = uid,
            name = name,
            value = 0,
            label = "Away",
            band = "neutral",
            role = snap.profileId or "Survivor",
            rows = {},
            ties = {},
            dead = false,
            away = true,
            stored = true,
            lastPosition = snap.worldPosition,
        }
    end
    M._permWrapped = true
end

local function playerNear(pos, radius, isMp, playerX, playerY)
    if type(pos) ~= "table" then return false end
    if isMp then return ALifeSide.nearest(pos.x or 0, pos.y or 0, radius) ~= nil end -- MP: any player
    if playerX == nil or playerY == nil then return false end
    local dx = playerX - (pos.x or 0)
    local dy = playerY - (pos.y or 0)
    return (dx * dx + dy * dy) <= (radius * radius)
end

local function tryRespawn(uid, snap)
    local Registry = ProjectALife and ProjectALife.ActorRegistry
    local SpawnService = ProjectALife and ProjectALife.SpawnService
    if not Registry or not SpawnService or type(SpawnService.request) ~= "function" then return false end

    local current = Registry.read(uid)
    if current and (current.lifecycle == "active" or current.lifecycle == "spawning") then
        return true
    end

    local pos = snap.worldPosition
    if not pos then return false end

    pcall(function()
        if current then
            Registry.update(uid, current.revision, function(record)
                record.lifecycle = "dormant"
                record.activity = "idle"
                record.intent = "hold"
                record.worldPosition = { x = pos.x, y = pos.y, z = pos.z or 0 }
                record.memory = deepCopy(snap.memory or {})
                record.profileId = snap.profileId or record.profileId
                record.factionId = snap.factionId or record.factionId
            end)
        end
    end)

    local opId = "perm:" .. uid .. ":" .. tostring(nowMs())
    local fp = uid .. ":" .. tostring(snap.generation or 0)
    local ok, res = pcall(SpawnService.request, uid, opId, fp, 4000)
    return ok and res ~= nil
end

-- Heavy work only every few seconds
local function processHeavyItem(item, Registry, d)
    local uid = tostring(item.uid)
    local snap = d.npcs[uid]
    local actor = nil
    if Registry and type(Registry.read) == "function" then actor = Registry.read(uid) end

    if actor and actor.lifecycle == "dead" then
        -- Preserve the nearby-capture behavior before applying the dormant protection.
        if item.fallback and (snap == nil or snap.lifecycle == "dead") then
            store(item.fallback)
            snap = d.npcs[uid]
        end
        if snap and snap.lifecycle ~= "dead" and Registry and type(Registry.update) == "function" then
            pcall(function()
                Registry.update(uid, actor.revision, function(record)
                    record.lifecycle = "dormant"
                    record.activity = "idle"
                    record.intent = "hold"
                    record.worldPosition = snap.worldPosition or record.worldPosition
                    if type(snap.memory) == "table" then
                        record.memory = deepCopy(snap.memory)
                    end
                end)
            end)
        end
    elseif actor and actor.lifecycle ~= "dead" then
        store(actor)
    elseif item.fallback then
        store(item.fallback)
    end
end

local function capturePlayerPositions()
    local positions = {}
    local players = nil
    local okPlayers, result = pcall(function()
        return ALifeSide.mpServer() and ALifeSide.online() or { ALifeSide.you() }
    end)
    if okPlayers and type(result) == "table" then players = result end
    for _, player in ipairs(players or {}) do
        if player ~= nil then
            local ok, x, y, z = pcall(function()
                return player:getX(), player:getY(), player:getZ()
            end)
            if ok and type(x) == "number" and type(y) == "number" then
                positions[#positions + 1] = { x = x, y = y, z = tonumber(z) or 0 }
            end
        end
    end
    return positions
end

local function isNearCapturePlayer(record, positions, radius)
    local pos = type(record) == "table" and record.worldPosition or nil
    if type(pos) ~= "table" or type(pos.x) ~= "number" or type(pos.y) ~= "number" then return false end
    local r2 = radius * radius
    for _, player in ipairs(positions) do
        if math.abs(math.floor(player.z) - math.floor(tonumber(pos.z) or 0)) <= 1 then
            local dx, dy = player.x - pos.x, player.y - pos.y
            if dx * dx + dy * dy <= r2 then return true end
        end
    end
    return false
end

local function captureLiveFallback(uid, record)
    local pa = ProjectALife
    if type(record) ~= "table" or record.lifecycle ~= "active" then return nil end
    local shell = nil
    if pa and pa.Talk and type(pa.Talk.shellFor) == "function" then
        pcall(function() shell = pa.Talk.shellFor(uid) end)
    end
    if shell == nil and pa and pa.Speech and type(pa.Speech.findShell) == "function" then
        pcall(function() shell = pa.Speech.findShell(tostring(uid)) end)
    end
    if shell == nil then return nil end
    if pa and pa.Speech and type(pa.Speech.alive) == "function" then
        local ok, alive = pcall(pa.Speech.alive, shell)
        if not ok or alive ~= true then return nil end
    end
    return record
end

local function beginHeavyScan(now)
    local Registry = ProjectALife and ProjectALife.ActorRegistry
    local order = Registry and type(Registry.order) == "table" and Registry.order or nil
    local captureDue = (Copies.lastCapture == 0 or now - Copies.lastCapture >= Copies.captureIntervalMs)
    Copies.heavyScan = {
        queue = {},
        seen = {},
        registry = Registry,
        order = order,
        registryCursor = 1,
        -- Only scan the live registry on the 15-second capture pass. Otherwise this
        -- would walk the entire registry on every 4-second stored-copy refresh for no work.
        registryDone = order == nil or not captureDue,
        data = getData().npcs,
        dataKey = nil,
        dataDone = false,
        players = captureDue and capturePlayerPositions() or {},
        captureDue = captureDue,
        startedAt = now,
    }
    if captureDue then Copies.lastCapture = now end
    Copies.heavyQueue = Copies.heavyScan.queue
    Copies.heavyCursor = 1
    Copies.lastHeavy = now
end

-- Queue discovery itself is sliced. The previous implementation called nearbyNpcs() and
-- traversed every stored copy in one OnTick, before its supposedly bounded processing loop.
local function fillHeavyQueue(scan)
    local maxItems = math.max(1, math.floor(tonumber(Copies.heavyScanMaxPerCall) or 16))
    local processed = 0
    local started = nowMs()
    local budgetMs = math.max(0.5, tonumber(Copies.heavyBudgetMs) or 1)
    local function enqueue(uid, fallback)
        uid = tostring(uid)
        if scan.seen[uid] then return end
        scan.seen[uid] = true
        scan.queue[#scan.queue + 1] = { uid = uid, fallback = fallback }
    end

    while processed < maxItems and nowMs() - started < budgetMs do
        if not scan.registryDone then
            local uid = scan.order[scan.registryCursor]
            scan.registryCursor = scan.registryCursor + 1
            if uid == nil then
                scan.registryDone = true
            else
                processed = processed + 1
                local Registry = scan.registry
                local record = nil
                if Registry and type(Registry.peek) == "function" then
                    record = Registry.peek(uid)
                elseif Registry and type(Registry.read) == "function" then
                    record = Registry.read(uid)
                end
                if scan.captureDue and record ~= nil and isNearCapturePlayer(record, scan.players, 50) then
                    local fallback = captureLiveFallback(uid, record)
                    if fallback ~= nil then enqueue(uid, fallback) end
                end
            end
        elseif not scan.dataDone then
            local ok, key, snap = pcall(next, scan.data, scan.dataKey)
            if not ok then
                -- A key may have been removed while the sweep was in progress. Restarting is
                -- safe because scan.seen suppresses duplicate queue entries.
                scan.dataKey = nil
            elseif key == nil then
                scan.dataDone = true
            else
                scan.dataKey = key
                processed = processed + 1
                if type(snap) == "table" then enqueue(key, nil) end
            end
        else
            break
        end
    end
    return scan.registryDone and scan.dataDone
end

-- Refresh permanent copies in bounded discovery and processing slices. No full Registry or
-- ModData table traversal is allowed to run in a single ALifeTick callback.
local function heavyTick()
    local now = nowMs()
    if Copies.heavyScan == nil then
        if now - Copies.lastHeavy < Copies.heavyIntervalMs then return end
        beginHeavyScan(now)
    end

    local scan = Copies.heavyScan
    fillHeavyQueue(scan)

    local queue = scan.queue
    local cursor = tonumber(Copies.heavyCursor) or 1
    local Registry = scan.registry
    local d = getData()
    local started = nowMs()
    local processed = 0
    local maxItems = math.max(1, math.floor(tonumber(Copies.heavyMaxPerCall) or 4))
    local budgetMs = math.max(0.5, tonumber(Copies.heavyBudgetMs) or 1)

    while cursor <= #queue and processed < maxItems do
        local item = queue[cursor]
        cursor = cursor + 1
        processed = processed + 1
        pcall(processHeavyItem, item, Registry, d)
        if processed % 2 == 0 and nowMs() - started >= budgetMs then break end
    end
    Copies.heavyCursor = cursor

    local discoveryComplete = scan.registryDone and scan.dataDone
    local processingComplete = cursor > #queue
    if Copies.dirty and (processingComplete or now - Copies.lastSaveMs >= Copies.saveIntervalMs) then
        save()
        Copies.lastSaveMs = now
    end
    if discoveryComplete and processingComplete then
        Copies.heavyScan = nil
        Copies.heavyQueue = nil
        Copies.heavyCursor = 1
    end
end

local function respawnTick()
    local now = nowMs()
    if Copies.respawnCursor == nil and now - (Copies.respawnLastSweepMs or 0) < Copies.respawnCheckMs then return end
    local d = getData()
    local isMp = ALifeSide.mpServer()
    if Copies.respawnIsMp ~= isMp then
        Copies.respawnIsMp = isMp
        Copies.respawnCursor = nil
        Copies.respawnSeen = {}
    end

    if not isMp and Copies.respawnPlayerX == nil then
        local player = ALifeSide.you()
        if player ~= nil then
            pcall(function()
                Copies.respawnPlayerX, Copies.respawnPlayerY = player:getX(), player:getY()
            end)
        end
    end

    local maxItems = math.max(1, math.floor(tonumber(Copies.respawnBudgetPerCall) or 16))
    local started = nowMs()
    local budgetMs = math.max(0.5, tonumber(Copies.respawnBudgetMs) or 2)
    local processed = 0
    while processed < maxItems and nowMs() - started < budgetMs do
        local ok, uid, snap = pcall(next, d.npcs, Copies.respawnCursor)
        if not ok then
            -- Recover from a record being removed during a sweep; seen prevents duplicate work.
            Copies.respawnCursor = nil
        elseif uid == nil then
            Copies.respawnCursor = nil
            Copies.respawnSeen = {}
            Copies.respawnPlayerX, Copies.respawnPlayerY = nil, nil
            Copies.respawnLastSweepMs = now
            break
        else
            Copies.respawnCursor = uid
            processed = processed + 1
            uid = tostring(uid)
            if not Copies.respawnSeen[uid] then
                Copies.respawnSeen[uid] = true
                if type(snap) == "table" and snap.worldPosition
                        and playerNear(snap.worldPosition, Copies.respawnRadius, isMp,
                            Copies.respawnPlayerX, Copies.respawnPlayerY) then
                    local entry = Copies.pendingRespawn[uid] or { tries = 0, nextTryMs = 0 }
                    if now >= (entry.nextTryMs or 0) then
                        entry.tries = entry.tries + 1
                        entry.nextTryMs = now + Copies.respawnCheckMs
                        if entry.tries <= Copies.maxRespawnTries then
                            if tryRespawn(uid, snap) then
                                Copies.pendingRespawn[uid] = nil
                            else
                                Copies.pendingRespawn[uid] = entry
                            end
                        else
                            Copies.pendingRespawn[uid] = nil
                        end
                    end
                else
                    Copies.pendingRespawn[uid] = nil
                end
            end
        end
    end
end

local function hookDeath()
    local Lifecycle = ProjectALife and ProjectALife.Lifecycle
    if Lifecycle == nil or Lifecycle._permDeathHooked then return end
    local original = Lifecycle.onShellDeath
    Lifecycle.onShellDeath = function(shell)
        pcall(function()
            local data = shell and shell:getModData()
            local uid = type(data) == "table" and data.ProjectALifeUID
            if uid then
                local actor = ProjectALife.ActorRegistry and ProjectALife.ActorRegistry.read(uid)
                if actor then
                    store(actor)
                    if Copies.dirty then save() end -- death snapshots are rare and should persist immediately
                end
            end
        end)
        return original(shell)
    end
    Lifecycle._permDeathHooked = true
end

local installed = false
local function install()
    if installed then return end
    wrapRelationshipData()
    hookDeath()
    if type(Events) == "table" and Events.OnTick then
        local runHeavy = type(ALifeHealth) == "table" and type(ALifeHealth.wrap) == "function"
            and ALifeHealth.wrap("ALifeTalk_PermanentNPCs:heavy", heavyTick) or heavyTick
        local runRespawn = type(ALifeHealth) == "table" and type(ALifeHealth.wrap) == "function"
            and ALifeHealth.wrap("ALifeTalk_PermanentNPCs:respawn", respawnTick) or respawnTick
        ALifeHealth.tickAdd("ALifeTalk_PermanentNPCs", function()
            runHeavy()
            runRespawn()
        end)
    end
    installed = true
end

-- Single delayed install, no stacking listeners
if type(Events) == "table" and Events.OnTick then
    local function once()
        install()
        ALifeHealth.tickRemove(once)
    end
    ALifeHealth.tickAdd("ALifeTalk_PermanentNPCs", once)
else
    install()
end
