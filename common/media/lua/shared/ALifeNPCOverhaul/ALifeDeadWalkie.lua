-- A-Life NPC Overhaul pre-1.0: THE RADIO UPDATE - DEAD MAN'S WALKIE (docs/PLAN-RADIO.md).
--   * Someone dies carrying a walkie: the set keeps their channel (vanilla DeviceData saves it, 42.21 jar) and we mark
--     it as theirs (item modData, read at ProjectALife_NpcDied on the body's inventory). Loot it and the radio window
--     says "This set was Mark's".
--   * Their group doesn't know yet (they weren't there): they keep calling on that channel - "Mark, come in" - then
--     worried, then giving up, then saying goodbye on air (radioDeadCallH). Only if their group has a working radio.
--     Only for a final death (A-Life can bring people back; check first, death release rule).
--   * You can answer (radio window buttons when your set is on their channel): tell them the truth (grief on air, they
--     think better of you for it), pose as him or say he ran (a lie: it holds a while, then they work it out - he never
--     comes home - and they hold it against you), or stay quiet. Talk to them twice and they've placed you (where the
--     set is, Walkie overhear rule).
-- World side for the calls (server in MP); the answer comes from the client ("deadWalkieAnswer").
require "ALifeNPCOverhaul/AA_Side"
local RealEvents = Events -- the client window hook below needs the real events (this file is world side)
local Events, ALifeHealth = ALifeSide.hooks("world", "ALifeDeadWalkie")
require "ALifeNPCOverhaul/ALifeCmd"
require "ALifeNPCOverhaul/ALifeRemote"
require "ALifeLLMTalk/ALifeLLMTalk_Main"
require "ALifeNPCOverhaul/ALifeRadioBands"
local M = ALifeLLMTalk
local RB = ALifeRadioBands
if type(M) ~= "table" or type(RB) ~= "table" then return end
ALifeDeadWalkie = ALifeDeadWalkie or {}
local DW = ALifeDeadWalkie
DW.VERSION = ALifeSide.MOD_VERSION
DW.TAG = "[ALifeDeadWalkie]"
DW.stats = DW.stats or { tagged = 0, calls = 0, lines = 0, truth = 0, lies = 0, caught = 0, placed = 0, cancelled = 0 }

local function fn(t, k) return type(t) == "table" and type(t[k]) == "function" end
local function PA() return type(ProjectALife) == "table" and ProjectALife or {} end
local function hours() local h = 0; pcall(function() h = getGameTime():getWorldAgeHours() end); return tonumber(h) or 0 end
local function hash(s) local h = 5381; s = tostring(s); for i = 1, #s do h = (h * 33 + string.byte(s, i)) % 2147483647 end; return h end
local function roll(n) if type(ZombRand) == "function" then return ZombRand(n) end return math.random(n) - 1 end
local function pick(l) return l[roll(#l) + 1] end
local function first(name) name = tostring(name or ""); return string.match(name, "^(%S+)") or name end
local function log(m) print(DW.TAG .. " " .. tostring(m)) end
local function call(o, m, ...) if o == nil or type(o[m]) ~= "function" then return nil end local ok, v = pcall(o[m], o, ...); if ok then return v end return nil end

RB.addDefaults({
    radioDeadWalkie = true,     -- a dead man's walkie: their group keeps calling on its channel
    radioDeadCallH = 72,        -- game hours they keep calling before they say goodbye
    radioDeadEveryMin = 45,     -- game minutes between their calls
}, {
    { "radioDeadWalkie", "Radio: dead man's walkie (their group keeps calling the dead on their set's channel)" },
    { "radioDeadCallH", "Radio: game hours a group keeps calling someone who never answers", { 24, 48, 72, 120 } },
    { "radioDeadEveryMin", "Radio: game minutes between those calls", { 20, 45, 90 } },
})
function DW.on() return RB.flag("radioDeadWalkie") and RB.on() end

function DW.store()
    local s = fn(M, "bucket") and M.bucket("deadWalkie") or nil
    if type(s) ~= "table" then DW._mem = DW._mem or {}; s = DW._mem end
    s.calls = type(s.calls) == "table" and s.calls or {}
    return s
end
local function rec(uid) local w = ALifeWalkie; return fn(w, "record") and w.record(tostring(uid)) or nil end
local function nameOf(r) local w = ALifeWalkie; return (r and fn(w, "nameOf")) and w.nameOf(r) or "Someone" end
local function finalDead(uid)
    if fn(M, "isFinalDead") then local ok, d = pcall(M.isFinalDead, tostring(uid)); if ok then return d == true end end
    local r = rec(uid)
    return r ~= nil and r.lifecycle == "dead"
end

-- at the death: their two-way radios are marked theirs; their group's call starts
function DW.onDied(body, uid)
    if not DW.on() or body == nil or uid == nil then return 0 end
    uid = tostring(uid)
    local r = rec(uid)
    local who = nameOf(r)
    local m = r and type(r.memory) == "table" and r.memory or {}
    local n, ch = 0, nil
    local W = ALifeWalkie
    local function tag(it)
        local f = fn(W, "factsOf") and W.factsOf(it) or nil
        if f ~= nil then
            local md = call(it, "getModData")
            if type(md) == "table" then
                md.alnoOwner, md.alnoOwnerName, md.alnoBand, md.alnoCh, md.alnoDiedH = uid, who, m.havenId, f.c, hours()
                n = n + 1
                ch = ch or f.c
            end
        end
    end
    pcall(function()
        local inv = body:getInventory()
        local items = inv and inv:getItems() or nil
        for i = 0, (items and items:size() or 0) - 1 do
            local it = items:get(i)
            tag(it)
            if call(it, "getCategory") == "Container" or call(it, "IsInventoryContainer") == true then
                local sub = call(it, "getInventory")
                local si = sub and sub:getItems() or nil
                for j = 0, (si and si:size() or 0) - 1 do tag(si:get(j)) end
            end
        end
    end)
    pcall(function() local a = body:getPrimaryHandItem(); if a then tag(a) end end)
    pcall(function() local a = body:getSecondaryHandItem(); if a then tag(a) end end)
    -- the ledger knew their set even when the body's inventory doesn't show it (off-screen death)
    if ch == nil and fn(W, "store") then local row = W.store().npc[uid]; if type(row) == "table" and (tonumber(row.p) or 0) > 0 then ch = tonumber(row.c) end end
    DW.stats.tagged = DW.stats.tagged + n
    if ch ~= nil and m.havenId ~= nil then DW.start(uid, who, m.havenId, ch) end
    return n
end
function DW.start(uid, who, band, ch)
    local st = DW.store()
    if st.calls[uid] ~= nil then return st.calls[uid] end
    local c = { uid = uid, who = who, band = band, f = math.floor(ch), startH = hours(), lastH = hours() - 0.25, stage = "come", talks = 0 }
    st.calls[uid] = c
    DW.stats.calls = DW.stats.calls + 1
    return c
end

-- their group on air: come in -> worried -> giving up -> goodbye
DW.LINES = {
    come = { "{name}, come in. {name}, you there?", "{name}, check in. Over.", "{name}? Pick up, it's {caller}." },
    worried = { "{name}, please. Just key the mic if you can't talk.", "{name}, we're getting worried. Where are you?", "Anyone on this channel seen {name}? Please." },
    giving = { "{name}... if you can hear this, come home.", "We're leaving a light on, {name}.", "{caller} here. Still listening, {name}. Still listening." },
    goodbye = { "{name}. We're going to stop calling now. We love you. Goodbye.", "{name}, rest easy. We'll remember you. {caller}, out." },
}
DW.TRUTH = { "...Oh. Oh, God. Thank you for telling us.", "...I knew it. I knew it. Thank you. Where... never mind. Thank you." }
DW.POSE = { "{name}! Jesus, you scared us. Come home, okay?", "Oh thank God. Get back here, {name}." }
DW.RAN = { "Ran? That doesn't sound like {name}. Okay. Okay.", "Ran where? ...Fine. Thanks for telling us." }
DW.CAUGHT = { "That wasn't {name} on the radio. Whoever you are, we know.", "{name} never came home. You lied to us." }
local function fill(s, t) return (string.gsub(s, "{(%w+)}", function(k) local v = t[k]; if v == nil then return "" end return tostring(v) end)) end
function DW.say(c, b, radio, pool)
    local caller = first(b.leaderName or "one of them")
    local text = first(b.leaderName or "Someone") .. ": " .. fill(pick(pool), { name = first(c.who), caller = caller })
    RB.enqueue({ f = c.f, x = radio.x, y = radio.y, range = radio.r, band = b.id }, { text })
    DW.stats.lines = DW.stats.lines + 1
end
function DW.tick()
    if not DW.on() then return end
    local h = hours()
    local st = DW.store()
    local drop = {}
    for uid, c in pairs(st.calls) do
        local b = fn(M, "nbOf") and M.nbOf(c.band) or nil
        if not finalDead(uid) then
            drop[#drop + 1] = uid; DW.stats.cancelled = DW.stats.cancelled + 1 -- A-Life brought them back: no ghost calls
        elseif b == nil or b.status ~= "active" then
            drop[#drop + 1] = uid
        elseif c.lie ~= nil and h >= (tonumber(c.lie.catchH) or 1e9) then
            -- the lie runs out: he never came home
            local radio = RB.radioOf(b)
            if radio then DW.say(c, b, radio, DW.CAUGHT) end
            if fn(M, "nbRep") then pcall(M.nbRep, b, -15, "lied to them about " .. first(c.who)) end
            if type(ALifeBrain) == "table" and fn(ALifeBrain, "grudge") then pcall(ALifeBrain.grudge, b, "you", 20, "lied about " .. first(c.who)) end
            DW.stats.caught = DW.stats.caught + 1
            c.lie, c.done = nil, true
        elseif not c.done and not c.told then
            local age = h - c.startH
            local total = math.max(1, RB.num("radioDeadCallH"))
            c.stage = age >= total and "goodbye" or (age >= total * 0.6 and "giving" or (age >= total * 0.2 and "worried" or "come"))
            if (h - c.lastH) * 60 >= RB.num("radioDeadEveryMin") or c.stage == "goodbye" then
                local radio = RB.radioOf(b)
                if radio ~= nil then DW.say(c, b, radio, DW.LINES[c.stage]) end -- no set at home: nobody calls
                c.lastH = h
                if c.stage == "goodbye" then c.done = true end
            end
        end
        if c.done and c.lie == nil and h - c.startH > RB.num("radioDeadCallH") + 48 then drop[#drop + 1] = uid end
    end
    for _, uid in ipairs(drop) do st.calls[uid] = nil end
end

-- your answer (a transmission: twice and they've placed you)
function DW.answer(player, uid, how)
    local c = DW.store().calls[tostring(uid)]
    if c == nil or c.done or c.told then return false, "gone" end
    local b = fn(M, "nbOf") and M.nbOf(c.band) or nil
    if b == nil then return false, "gone" end
    local radio = RB.radioOf(b)
    if radio == nil then return false, "silent" end
    local h = hours()
    c.talks = (tonumber(c.talks) or 0) + 1
    if how == "truth" then
        DW.say(c, b, radio, DW.TRUTH)
        c.told = true
        DW.stats.truth = DW.stats.truth + 1
        if fn(M, "nbRep") then pcall(M.nbRep, b, 3, "told them the truth about " .. first(c.who)) end
        if fn(M, "nbEvent") then pcall(M.nbEvent, b, "A stranger on the radio told them " .. first(c.who) .. " is dead", "death") end
    elseif how == "pose" or how == "ran" then
        DW.say(c, b, radio, how == "pose" and DW.POSE or DW.RAN)
        c.lie = { how = how, h = h, catchH = h + (how == "pose" and 6 or 18) + hash(c.uid .. how) % 30 }
        DW.stats.lies = DW.stats.lies + 1
    else
        return false, "how"
    end
    if c.talks >= 2 and player ~= nil and type(ALifeBrain) == "table" and fn(ALifeBrain, "learn") then
        local px, py = nil, nil
        pcall(function() px, py = player:getX(), player:getY() end)
        if px then pcall(ALifeBrain.learn, b, "you", { x = px, y = py }, 0.6, "radio", h); DW.stats.placed = DW.stats.placed + 1 end
    end
    return true
end
if fn(ALifeCmd, "onServer") then
    ALifeCmd.onServer("deadWalkieAnswer", function(player, a) if type(a) == "table" then pcall(DW.answer, player, a.uid, a.how) end end)
end
-- the radio window: open calls (flat rows: uid, f, who, stage)
function DW.view(player)
    local out = {}
    for uid, c in pairs(DW.store().calls) do
        if type(c) == "table" and not c.done and not c.told then out[#out + 1] = { uid = uid, f = c.f, who = first(c.who), stage = c.stage, lie = c.lie ~= nil } end
    end
    table.sort(out, function(a, b) return tostring(a.uid) < tostring(b.uid) end)
    return out
end
ALifeRemote.view("deadWalkie", DW.view, {})

-- client: the radio window shows whose set it was, and the answer buttons when their group is calling this channel
local function rowsFor(panel, f)
    local R = ALifeRemote
    local rows = R.get("deadWalkie", panel.player) or {}
    local out = {}
    for _, r in ipairs(rows) do if type(r) == "table" and tonumber(r.f) == f and not r.lie then out[#out + 1] = r end end
    return out
end
function DW.installWindow()
    local RW = ALifeRadioWindow
    if type(RW) ~= "table" or DW._window then return false end
    DW._window = true
    RW.lineHooks[#RW.lineHooks + 1] = function(panel)
        local out = {}
        local md = panel.device and call(panel.device, "getModData") or nil
        if type(md) == "table" and md.alnoOwnerName then out[#out + 1] = { "This set was " .. first(md.alnoOwnerName) .. "'s.", 0.84, 0.47, 0.38 } end
        local f = panel.deviceData and panel.deviceData:getChannel() or nil
        for _, r in ipairs(f and rowsFor(panel, f) or {}) do out[#out + 1] = { "Someone keeps calling for " .. tostring(r.who) .. ".", 0.84, 0.70, 0.38 } end
        return out
    end
    RW.buttonHooks[#RW.buttonHooks + 1] = function(panel)
        local f = panel.deviceData and panel.deviceData:getChannel() or nil
        local r = f and rowsFor(panel, f)[1] or nil
        if r == nil then return {} end
        local function send(how) return function() ALifeCmd.send(panel.player, "deadWalkieAnswer", { uid = r.uid, how = how }) end end
        return { { label = "Tell them", fn = send("truth") }, { label = "Be " .. tostring(r.who), fn = send("pose") }, { label = "Say they ran", fn = send("ran") } }
    end
    return true
end

if type(Events) == "table" then
    if Events.EveryTenMinutes then ALifeHealth.add(Events.EveryTenMinutes, "ALifeDeadWalkie", function() local ok, e = pcall(DW.tick); if not ok then log("tick failed: " .. tostring(e)) end end) end
    if Events.ProjectALife_NpcDied then ALifeHealth.add(Events.ProjectALife_NpcDied, "ALifeDeadWalkie", function(body, uid) pcall(DW.onDied, body, uid) end) end
    if Events.OnGameStart then Events.OnGameStart.Add(function() RB.installRows(); log("ready v" .. tostring(DW.VERSION) .. ": dead man's walkie " .. (DW.on() and "on" or "off")) end) end
end
-- the window lives on the client (ui side): hook it in when both are there
if ALifeSide.ui() and type(RealEvents) == "table" and RealEvents.OnGameStart then
    RealEvents.OnGameStart.Add(function() pcall(DW.installWindow) end)
end
return DW
