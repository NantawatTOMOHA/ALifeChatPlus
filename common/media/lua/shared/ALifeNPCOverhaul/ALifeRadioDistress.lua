-- A-Life NPC Overhaul pre-1.0: THE RADIO UPDATE, R2 - DISTRESS CALLS (docs/PLAN-RADIO.md).
-- Real danger only (Joe Nov 28):
--   * siege: a group under a Brain 2 siege (BR.of(b).sieged: real war-party people camped outside, days long) calls from
--     home on its own radio.
--   * the dead: someone in a loaded cell with a powered walkie, more real zombies close than they can take (ZedOdds'
--     threat / capacity read), calls from where they stand.
-- On the caller's own frequency (Joe: their band freq; a loner's walkie channel), with a landmark (their place / the
-- room and town), repeating every radioDistressRepeatMin, worse as it goes. The caller dies: the call cuts mid-line.
-- Rescue (Joe: present + you fought): you were within radioRescueTiles while the call was on AND you hit one of the
-- dead or an attacker there; it ends with the caller alive -> their opinion of you jumps, their group's standing and
-- debt to you ("came when we called"), a witnessed "rescue" deed (news name: the angel sort), and a chance they ask to
-- come with you. Nobody fought: no credit.
-- Others hearing it (sieges): groups whose radio reaches the caller and who know them: friends send fighters (the
-- brain's own help bid, real people walking), enemies and raiders learn the caller is weak (a belief: they may come
-- to pick the bones). World side (server in MP); hits from OnHitZombie (unverified which side fires it in MP: guarded).
require "ALifeNPCOverhaul/AA_Side"
local Events, ALifeHealth = ALifeSide.hooks("world", "ALifeRadioDistress")
require "ALifeLLMTalk/ALifeLLMTalk_Main"
require "ALifeNPCOverhaul/ALifeRadioBands"
local M = ALifeLLMTalk
local RB = ALifeRadioBands
if type(M) ~= "table" or type(RB) ~= "table" then return end
ALifeRadioDistress = ALifeRadioDistress or {}
local RD = ALifeRadioDistress
RD.VERSION = ALifeSide.MOD_VERSION
RD.TAG = "[ALifeRadioDistress]"
RD.stats = RD.stats or { opened = 0, rescued = 0, died = 0, gaveUp = 0, safe = 0, helpSent = 0, vultures = 0, fought = 0 }

local function fn(t, k) return type(t) == "table" and type(t[k]) == "function" end
local function PA() return type(ProjectALife) == "table" and ProjectALife or {} end
local function hours() local h = 0; pcall(function() h = getGameTime():getWorldAgeHours() end); return tonumber(h) or 0 end
local function roll(n) if type(ZombRand) == "function" then return ZombRand(n) end return math.random(n) - 1 end
local function pick(l) return l[roll(#l) + 1] end
local function first(name) name = tostring(name or ""); return string.match(name, "^(%S+)") or name end
local function log(m) print(RD.TAG .. " " .. tostring(m)) end

RB.addDefaults({
    radioDistress = true,       -- people in real danger call for help on the radio
    radioDistressChance = 70,   -- percent: someone in danger with a radio calls (pride, panic, no time...)
    radioDistressRepeatMin = 15, -- game minutes between repeats
    radioDistressMax = 3,       -- most calls open at once
    radioDistressGiveUpH = 12,  -- game hours before they stop calling
    radioRescueTiles = 60,      -- you count as there within this many tiles
    radioRescueBond = 25,       -- the caller's opinion of you when you came and fought
    radioRescueRep = 15,        -- their group's standing with you
    radioRescueJoin = 30,       -- percent: the one you saved asks to come with you
}, {
    { "radioDistress", "Radio: people in real danger call for help (sieges, the dead closing in)" },
    { "radioDistressChance", "Radio: chance someone in danger calls (%)", { 30, 50, 70, 100 } },
    { "radioDistressRepeatMin", "Radio: game minutes between repeats of a distress call", { 5, 15, 30, 60 } },
    { "radioDistressMax", "Radio: most distress calls open at once", { 1, 2, 3, 5 } },
    { "radioDistressGiveUpH", "Radio: game hours before they stop calling", { 3, 6, 12, 24 } },
    { "radioRescueTiles", "Radio: how close counts as being there for a rescue (tiles)", { 30, 60, 100 } },
    { "radioRescueBond", "Radio: how much the person you saved likes you for it", { 10, 25, 40 } },
    { "radioRescueRep", "Radio: how much their group's standing with you rises", { 5, 15, 25 } },
    { "radioRescueJoin", "Radio: chance the one you saved asks to come with you (%)", { 0, 15, 30, 60 } },
})
function RD.on() return RB.flag("radioDistress") and RB.on() end

function RD.store()
    local s = fn(M, "bucket") and M.bucket("radioDistress") or nil
    if type(s) ~= "table" then RD._mem = RD._mem or {}; s = RD._mem end
    s.calls = type(s.calls) == "table" and s.calls or {}
    s.tried = type(s.tried) == "table" and s.tried or {}
    s.seq = tonumber(s.seq) or 0
    return s
end
function RD.open()
    local out = {}
    for _, c in pairs(RD.store().calls) do if type(c) == "table" and not c.done then out[#out + 1] = c end end
    table.sort(out, function(a, b) return tostring(a.id) < tostring(b.id) end)
    return out
end
local function W() return ALifeWalkie end
local function shellOf(uid) local w = W(); return fn(w, "shell") and w.shell(tostring(uid)) or nil end
local function recOf(uid) local w = W(); return fn(w, "record") and w.record(tostring(uid)) or nil end
local function nameOfUid(uid) local w = W(); local r = recOf(uid); return (r and fn(w, "nameOf")) and w.nameOf(r) or "Someone" end
local function keyOf(player) if ALifeSide.mpServer() and player ~= nil then return tostring(ALifeSide.keyOf(player)) end return "local" end

----------------------------------------------------------------------------------------------------------------
-- lines: kind x stage, a landmark, a name
----------------------------------------------------------------------------------------------------------------
RD.LINES = {
    siege = {
        [1] = { "Anyone on this channel - {place}. Armed people outside. We need help.", "This is {band}, {place}. They've got us boxed in. Anyone?" },
        [2] = { "Still here. Still surrounded. {place}. Please.", "{band} again. They're not leaving. We're running low. {place}." },
        [3] = { "If anyone's listening - {place} - we can't hold much longer.", "This is {band}. They're at the door. {place}. God, somebody..." },
    },
    zeds = {
        [1] = { "Anybody? I'm {place}, dead all around. I need help.", "This is {who}, {place}. Too many of them. Anyone close?" },
        [2] = { "They're getting closer. {place}. Please, anyone.", "{who} again. I'm stuck {place}. Can't get out." },
        [3] = { "I'm out of room - {place} - they're right on me -", "Please. {place}. Please. I can hear them on the stairs." },
    },
}
RD.CUT = { "They're coming thr-", "Oh God, they're in, they're-", "I can't- no, no-", "Tell them I-" }
RD.SAFE = { siege = { "They're gone. They pulled back. Thank you, whoever came.", "It's over. We held. Thank you." },
    zeds = { "I'm out. I'm okay. Thank you.", "Made it. Thanks, whoever that was." } }
RD.GIVEUP = { "Nobody's coming. Out.", "...nevermind. Out." }
function RD.landmark(c)
    if c.kind == "siege" then
        local b = fn(M, "nbOf") and M.nbOf(c.band) or nil
        local town = fn(M, "townAt") and M.townAt(c.x, c.y) or nil
        return "at " .. tostring(b and b.name or "our place") .. (town and (" near " .. town) or "")
    end
    local p = fn(M, "placeName") and M.placeName(c.x, c.y, 0) or ""
    if p == nil or p == "" then local town = fn(M, "townAt") and M.townAt(c.x, c.y) or nil; p = town and ("near " .. town) or "out here" end
    return "by the " .. p
end
local function say(c, text)
    local who = first(c.who or "Someone")
    return who .. ": " .. text
end
function RD.line(c)
    local b = fn(M, "nbOf") and M.nbOf(c.band) or nil
    local t = pick(RD.LINES[c.kind][math.max(1, math.min(3, c.stage or 1))])
    t = string.gsub(t, "{place}", RD.landmark(c))
    t = string.gsub(t, "{band}", tostring(b and b.name or "us"))
    t = string.gsub(t, "{who}", first(c.who or "me"))
    return say(c, t)
end
local function air(c, lines, front)
    return RB.enqueue({ f = c.f, x = c.x, y = c.y, range = c.range, band = c.band or ("solo-" .. tostring(c.uid)) }, lines, front)
end

----------------------------------------------------------------------------------------------------------------
-- open / end
----------------------------------------------------------------------------------------------------------------
function RD.newCall(spec)
    local st = RD.store()
    if #RD.open() >= RB.num("radioDistressMax") then return nil end
    st.seq = st.seq + 1
    local c = { id = "d" .. st.seq, kind = spec.kind, band = spec.band, uid = spec.uid, who = spec.who, x = spec.x, y = spec.y,
        f = spec.f, range = spec.range, startH = hours(), lastH = -1e9, stage = spec.stage or 1, players = {} }
    st.calls[c.id] = c
    RD.stats.opened = RD.stats.opened + 1
    RD.say(c)
    if c.kind == "siege" then pcall(RD.othersHear, c) end
    log(c.kind .. " call " .. c.id .. " on " .. tostring(c.f) .. " (" .. tostring(c.who) .. ")")
    return c
end
function RD.say(c)
    c.lastH = hours()
    air(c, { RD.line(c) })
end
function RD.finish(c, how)
    if c.done then return end
    c.done, c.how, c.endH = true, how, hours()
    local st = RD.store()
    if how == "dead" then
        RD.stats.died = RD.stats.died + 1
        -- mid-line: whatever's queued for this freq is dropped, the last words go out first and nothing after
        local q = RB.queue[c.f]
        if q then q.lines = {} end
        air(c, { say(c, pick(RD.CUT)) }, true)
    elseif how == "gaveup" then
        RD.stats.gaveUp = RD.stats.gaveUp + 1
        air(c, { say(c, pick(RD.GIVEUP)) })
    else
        RD.stats.safe = RD.stats.safe + 1
        air(c, { say(c, pick(RD.SAFE[c.kind])) })
        RD.credit(c)
    end
    st.calls[c.id] = nil
    st.done = type(st.done) == "table" and st.done or {}
    st.done[#st.done + 1] = { id = c.id, kind = c.kind, how = how, h = c.endH, band = c.band, who = c.who }
    while #st.done > 20 do table.remove(st.done, 1) end
end

-- the rescue: present + fought, caller alive
function RD.credit(c)
    for pk, p in pairs(c.players or {}) do
        if type(p) == "table" and p.near and p.fought then
            local player = ALifeSide.mpServer() and ALifeSide.byKey(pk) or (fn(M, "you") and M.you() or nil)
            RD.stats.rescued = RD.stats.rescued + 1
            local rec = c.uid and recOf(c.uid) or nil
            local b = c.band and fn(M, "nbOf") and M.nbOf(c.band) or nil
            local O = PA().NpcOpinion
            if rec ~= nil and player ~= nil and fn(O, "adjust") then pcall(O.adjust, rec, player, RB.num("radioRescueBond"), "Came when I called for help") end
            if b ~= nil then
                if fn(M, "nbRep") then pcall(M.nbRep, b, RB.num("radioRescueRep"), "You came when they called for help") end
                if type(ALifeBrain) == "table" and fn(ALifeBrain, "debt") then pcall(ALifeBrain.debt, b, "you", 40, "came when we called", hours()) end
                if fn(M, "nbEvent") then pcall(M.nbEvent, b, "A stranger came when they called for help on the radio", "defended") end
            end
            if fn(M, "addDeed") then
                local wit = {}
                if c.uid then wit[1] = tostring(c.uid) end
                for _, r in ipairs(b and fn(M, "nbScan") and (M.nbScan().crews or {})[b.id] or {}) do if #wit < 6 then wit[#wit + 1] = tostring(r.uid) end end
                local o = ALifeSide.cur
                ALifeSide.cur = player
                pcall(M.addDeed, "rescue", "a stranger came when " .. first(c.who or "someone") .. " called for help", 6, wit, c.x, c.y)
                ALifeSide.cur = o
            end
            if c.uid and roll(100) < RB.num("radioRescueJoin") and player ~= nil then pcall(RD.askToJoin, c, player) end
        end
    end
end
function RD.askToJoin(c, player)
    if not ALifeSide.canOutCard() then return false end
    local name = first(c.who or "They")
    return ALifeSide.outCard(player, { id = "rescueJoin:" .. tostring(c.uid), title = name .. " owes you", default = 2,
        text = name .. " got through because you came. \"I owe you. If you'll have me... I'd rather be with you out there.\"",
        choices = {
            { label = "Come with me", fn = function() if fn(M, "partyJoin") then pcall(M.partyJoin, tostring(c.uid), player, "you came when they called for help") end end },
            { label = "Go home, stay safe", fn = function() end },
        } })
end

----------------------------------------------------------------------------------------------------------------
-- others hearing a siege call: friends send fighters, enemies smell blood (real brain tools / beliefs)
----------------------------------------------------------------------------------------------------------------
function RD.othersHear(c)
    local BR = ALifeBrain
    local b = fn(M, "nbOf") and M.nbOf(c.band) or nil
    if type(BR) ~= "table" or b == nil or not fn(M, "nbActive") then return end
    local h = hours()
    for _, o in ipairs(M.nbActive()) do
        if o.id ~= b.id and tonumber(o.x) and (o.x - c.x) ^ 2 + (o.y - c.y) ^ 2 < (c.range or 0) ^ 2 and RB.radioOf(o) ~= nil then
            local s = fn(BR, "of") and BR.of(o) or nil
            local knows = s and type(s.know) == "table" and s.know[tostring(b.id)] ~= nil
            if knows then
                local tie = fn(BR, "tie") and BR.tie(o, b) or 0
                local state = fn(BR, "tieState") and BR.tieState(tie) or "neutral"
                if (state == "allied" or state == "friendly") and RB.creed(o) ~= "raiders" then
                    s.helpAsk = { by = b.id, h = h, against = type(BR.of(b).sieged) == "table" and BR.of(b).sieged.by or nil }
                    if fn(BR, "interrupt") then pcall(BR.interrupt, o, "allyAsks", { a = b.id }) end
                    RD.stats.helpSent = RD.stats.helpSent + 1
                elseif state == "war" or state == "rivals" or RB.creed(o) == "raiders" then
                    if fn(BR, "learn") then
                        local str = fn(BR, "str") and BR.str(b) or 0
                        pcall(BR.learn, o, b.id, { x = b.x, y = b.y, name = b.name, str = str * 0.6, hostile = true }, 0.7, "radio", h)
                    end
                    RD.stats.vultures = RD.stats.vultures + 1
                end
            end
        end
    end
end

----------------------------------------------------------------------------------------------------------------
-- danger: sieges (every 10 min) and the dead around a loaded person with a walkie (every minute)
----------------------------------------------------------------------------------------------------------------
local function sieged(b, h)
    local BR = ALifeBrain
    if type(BR) ~= "table" or not fn(BR, "of") or type(b.brain) ~= "table" then return false end
    local s = b.brain.sieged
    return type(s) == "table" and h < (tonumber(s.untilH) or -1)
end
function RD.callFor(kind, key)
    for _, c in ipairs(RD.open()) do if c.kind == kind and (c.band == key or c.uid == key) then return c end end
    return nil
end
function RD.sieges()
    local h = hours()
    local st = RD.store()
    for _, b in ipairs(fn(M, "nbActive") and M.nbActive() or {}) do
        if RB.eligible(b) and sieged(b, h) and RD.callFor("siege", b.id) == nil then
            local tryKey = "siege:" .. b.id .. ":" .. tostring(b.brain.sieged.by)
            if st.tried[tryKey] == nil then
                st.tried[tryKey] = h
                local radio = RB.radioOf(b)
                if radio ~= nil and roll(100) < RB.num("radioDistressChance") then
                    local f = RB.freqOf(b, radio)
                    -- the one on the radio: whoever carries it, else the leader on the base set
                    local uid = radio.who or (b.leader ~= nil and tostring(b.leader) or nil)
                    local who = uid and nameOfUid(uid) or b.leaderName
                    if who == "Someone" and b.leaderName then who = b.leaderName end
                    if f then RD.newCall({ kind = "siege", band = b.id, uid = uid, who = who, x = radio.x, y = radio.y, f = f, range = radio.r }) end
                end
            end
        end
    end
end
-- the dead around one loaded person: threat vs what they can take (ZedOdds' own read)
function RD.zedRead(uid, shell)
    local Z = ALifeZedOdds
    if type(Z) ~= "table" or not fn(Z, "deadNear") or not fn(Z, "threat") or not fn(Z, "capacity") then return nil end
    local x, y, z = shell:getX(), shell:getY(), shell:getZ()
    local zs = Z.deadNear(x, y, z, 9)
    if #zs == 0 then return 0, 1, x, y end
    local threat = Z.threat(x, y, zs)
    local hp = 100
    if fn(M, "woundState") then local ok, w = pcall(M.woundState, uid, shell, recOf(uid)); if ok and type(w) == "table" and tonumber(w.hp) then hp = tonumber(w.hp) end end
    local gear = nil
    if type(ALifeCues) == "table" and fn(ALifeCues, "gearOf") then local ok, g = pcall(ALifeCues.gearOf, shell); if ok then gear = g end end
    local cap = Z.capacity(gear, hp, 0, 100)
    return threat, cap, x, y
end
function RD.zeds()
    local w = W()
    if type(w) ~= "table" or not fn(w, "store") then return end
    local st = RD.store()
    local h = hours()
    for uid, row in pairs(w.store().npc) do
        if type(row) == "table" and (tonumber(row.p) or 0) > 0 then
            local shell = shellOf(uid)
            local rec = shell and recOf(uid) or nil
            local own = rec and fn(w, "isOwn") and ALifeSide.campPlayer() and w.isOwn(ALifeSide.campPlayer(), uid, rec) or false
            if shell ~= nil and rec ~= nil and rec.lifecycle ~= "dead" and not own then
                local threat, cap, x, y = RD.zedRead(uid, shell)
                local c = RD.callFor("zeds", uid)
                if threat ~= nil and c == nil and threat > cap * 1.2 and threat > 0 then
                    local tryKey = "zeds:" .. uid .. ":" .. tostring(math.floor(h))
                    if st.tried[tryKey] == nil then
                        st.tried[tryKey] = h
                        if roll(100) < RB.num("radioDistressChance") then
                            local f = tonumber(row.c)
                            local m = type(rec.memory) == "table" and rec.memory or {}
                            local ratio = threat / math.max(0.1, cap)
                            RD.newCall({ kind = "zeds", stage = ratio >= 2.5 and 3 or (ratio >= 1.6 and 2 or 1), band = m.havenId, uid = uid, who = fn(w, "nameOf") and w.nameOf(rec) or "Someone", x = x, y = y, f = f, range = RB.typeFacts(row.t) and RB.typeFacts(row.t).r or 750 })
                        end
                    end
                elseif c ~= nil and threat ~= nil then
                    c.x, c.y = x, y
                    local ratio = threat / math.max(0.1, cap)
                    c.stage = ratio >= 2.5 and 3 or (ratio >= 1.6 and 2 or 1)
                    if threat <= cap * 0.5 then c.calmN = (c.calmN or 0) + 1 else c.calmN = 0 end
                    if c.calmN >= 2 then RD.finish(c, "safe") end
                end
            end
        end
    end
end
-- open calls: repeat, worsen, end
function RD.follow()
    local h = hours()
    for _, c in ipairs(RD.open()) do
        if c.uid ~= nil then
            local rec = recOf(c.uid)
            local final = rec == nil or rec.lifecycle == "dead"
            if not final and fn(M, "isFinalDead") then local ok, d = pcall(M.isFinalDead, tostring(c.uid)); final = ok and d == true end
            if final then RD.finish(c, "dead") end
        end
        if not c.done and c.kind == "siege" then
            local b = fn(M, "nbOf") and M.nbOf(c.band) or nil
            if b == nil or b.status ~= "active" then RD.finish(c, "dead")
            elseif not sieged(b, h) then RD.finish(c, "safe")
            else
                local age = h - c.startH
                c.stage = (age >= 24 or (tonumber(b.morale) or 50) < 30) and 3 or (age >= 6 and 2 or 1)
            end
        end
        if not c.done and h - c.startH >= RB.num("radioDistressGiveUpH") then RD.finish(c, "gaveup") end
        if not c.done and (h - c.lastH) * 60 >= RB.num("radioDistressRepeatMin") then RD.say(c) end
        if not c.done then RD.presence(c) end
    end
end
-- who's there (per player)
function RD.presence(c)
    local r2 = RB.num("radioRescueTiles") ^ 2
    for _, p in ipairs(ALifeSide.online()) do
        local px, py = nil, nil
        pcall(function() px, py = p:getX(), p:getY() end)
        if px ~= nil and (px - c.x) ^ 2 + (py - c.y) ^ 2 <= r2 then
            local k = keyOf(p)
            c.players[k] = type(c.players[k]) == "table" and c.players[k] or {}
            c.players[k].near = true
        end
    end
end
-- a player hit one of the dead / an attacker near an open call (not one of the caller's own people)
function RD.onHit(target, attacker)
    if not RD.on() or attacker == nil or target == nil then return end
    if type(instanceof) == "function" and not instanceof(attacker, "IsoPlayer") then return end
    local open = RD.open()
    if #open == 0 then return end
    local tx, ty = nil, nil
    pcall(function() tx, ty = target:getX(), target:getY() end)
    if tx == nil then return end
    local actor = nil
    local P = PA().Perception
    if fn(P, "activeActorForShell") then local ok, a = pcall(P.activeActorForShell, target); if ok then actor = a end end
    local r2 = RB.num("radioRescueTiles") ^ 2
    for _, c in ipairs(open) do
        if (tx - c.x) ^ 2 + (ty - c.y) ^ 2 <= r2 then
            local mine = false
            if type(actor) == "table" then
                local rec = actor.record or actor
                local m = type(rec) == "table" and type(rec.memory) == "table" and rec.memory or {}
                mine = (c.band ~= nil and m.havenId == c.band) or (c.uid ~= nil and tostring(rec.uid) == tostring(c.uid))
            end
            if not mine then
                local k = keyOf(attacker)
                c.players[k] = type(c.players[k]) == "table" and c.players[k] or {}
                c.players[k].fought, c.players[k].near = true, true
                RD.stats.fought = RD.stats.fought + 1
            end
        end
    end
end

function RD.prune()
    local st, h = RD.store(), hours()
    local old = {}
    for k, v in pairs(st.tried) do if h - (tonumber(v) or 0) > 48 then old[#old + 1] = k end end
    for _, k in ipairs(old) do st.tried[k] = nil end
end
function RD.tick10() if RD.on() then pcall(RD.sieges); pcall(RD.prune) end end
function RD.tick1() if RD.on() then pcall(RD.zeds); pcall(RD.follow) end end
if type(Events) == "table" then
    if Events.EveryTenMinutes then ALifeHealth.add(Events.EveryTenMinutes, "ALifeRadioDistress", RD.tick10) end
    if Events.EveryOneMinute then ALifeHealth.add(Events.EveryOneMinute, "ALifeRadioDistress.follow", RD.tick1) end
    if Events.OnHitZombie then ALifeHealth.add(Events.OnHitZombie, "ALifeRadioDistress.hit", function(z, attacker) pcall(RD.onHit, z, attacker) end) end
    if Events.OnGameStart then Events.OnGameStart.Add(function()
        -- Reputation's titles: the rescue deed gets one of its own
        if type(M.titleRules) == "table" and not RD._title then
            RD._title = true
            M.titleRules[#M.titleRules + 1] = { kind = "rescue", title = "the one who comes when you call", w = 3 }
        end
        RB.installRows(); log("ready v" .. tostring(RD.VERSION) .. ": distress " .. (RD.on() and "on" or "off"))
    end) end
end
return RD
