-- A-Life NPC Overhaul pre-1.0: THE RADIO UPDATE - YOU MAKE THE NEWS (docs/PLAN-RADIO.md).
--   * Your witnessed deeds (the rumor deeds of ALifeLLMTalk_Social: kills, fights, robbery, help, healing, jobs done,
--     promises, the dead you put down) add up. Enough of one sort and the world names you: place + deed ("the Muldraugh
--     Ghost", "the Butcher of Rosewood"). Unwitnessed deeds count for nothing: nobody saw, nobody talks.
--   * The name only travels with real carriers: gossip (a group learns it when one of its people heard of such a deed)
--     and radio (a group that knows it says it on air, R1; groups in that radio's range with a radio of their own pick
--     it up). Knox County Radio mentions it once when it sticks.
--   * Groups that know it treat you by it: their standing with you moves once (good name up, bad name down), their
--     people greet you by it on first meeting (Reputation heardOf).
--   * It changes if you change: another sort overtaking the old one gives a new name (the old one is remembered).
--   * Shown on the Radio tab as words (who's heard it: a vague cue), never a number. MP: per player (username key).
require "ALifeNPCOverhaul/AA_Side"
local Events, ALifeHealth = ALifeSide.hooks("world", "ALifeNewsName")
require "ALifeLLMTalk/ALifeLLMTalk_Main"
require "ALifeNPCOverhaul/ALifeRadioBands"
require "ALifeNPCOverhaul/ALifeRemote"
local M = ALifeLLMTalk
local RB = ALifeRadioBands
if type(M) ~= "table" or type(RB) ~= "table" then return end
ALifeNewsName = ALifeNewsName or {}
local NN = ALifeNewsName
NN.VERSION = ALifeSide.MOD_VERSION
NN.TAG = "[ALifeNewsName]"
NN.stats = NN.stats or { coined = 0, changed = 0, gossip = 0, radio = 0 }

local function fn(t, k) return type(t) == "table" and type(t[k]) == "function" end
local function PA() return type(ProjectALife) == "table" and ProjectALife or {} end
local function hours() local h = 0; pcall(function() h = getGameTime():getWorldAgeHours() end); return tonumber(h) or 0 end
local function hash(s) local h = 5381; s = tostring(s); for i = 1, #s do h = (h * 33 + string.byte(s, i)) % 2147483647 end; return h end
local function roll(n) if type(ZombRand) == "function" then return ZombRand(n) end return math.random(n) - 1 end
local function log(m) print(NN.TAG .. " " .. tostring(m)) end

RB.addDefaults({
    newsName = true,            -- the world names you after what you're known for
    newsNameDeeds = 3,          -- witnessed deeds of one sort before the name sticks
    newsNameAir = 50,           -- percent: a group that knows your name says it in a broadcast
    newsNameGossip = true,      -- groups learn it by word of mouth (their people heard of such a deed)
    newsNameRep = 5,            -- how much a group's standing with you moves when it learns the name
}, {
    { "newsName", "Radio: the world names you after what you're known for (\"the Muldraugh Ghost\")" },
    { "newsNameDeeds", "Radio: witnessed deeds of one sort before a name sticks", { 2, 3, 5, 8 } },
    { "newsNameAir", "Radio: chance a group that knows your name says it on air (%)", { 25, 50, 75, 100 } },
    { "newsNameGossip", "Radio: your name also spreads by word of mouth" },
    { "newsNameRep", "Radio: how much a group's standing with you moves when it hears your name", { 0, 3, 5, 10 } },
})
function NN.on() return RB.flag("newsName") and M.settings.rumors ~= false end

-- deed sorts: rumor kinds (Social / Reputation titleRules) -> a name; sign = how it sounds
NN.SORTS = {
    { id = "butcher", sign = -1, kinds = { kill = true }, names = { "the Butcher of {town}", "the {town} Butcher" } },
    { id = "wolf", sign = -1, kinds = { attack = true, threat = true }, names = { "the Wolf of {town}", "the {town} Wolf" } },
    { id = "snake", sign = -1, kinds = { trespass = true }, match = { promise = "broke" }, names = { "the {town} Snake", "the Snake of {town}" } },
    { id = "angel", sign = 1, kinds = { medic = true, gift = true, rescue = true }, names = { "the Angel of {town}", "the {town} Samaritan" } },
    { id = "ranger", sign = 1, kinds = { quest = true }, match = { promise = "kept" }, names = { "the {town} Ranger", "the Good Neighbor of {town}" } },
    { id = "ghost", sign = 1, kinds = { tally = true, mercy = true }, names = { "the {town} Ghost", "the Reaper of {town}" } },
}
function NN.sortOf(r)
    if type(r) ~= "table" then return nil end
    for _, s in ipairs(NN.SORTS) do
        if s.kinds[r.k] then return s end
        local m = s.match and s.match[r.k] or nil
        if m and string.find(string.lower(tostring(r.t or "")), m, 1, true) then return s end
    end
    return nil
end
function NN.sortById(id) for _, s in ipairs(NN.SORTS) do if s.id == id then return s end end return nil end

-- player key: SP "local"; MP server the username (the rumor's pk)
function NN.keyOf(player)
    if ALifeSide.mpServer() and player ~= nil then return tostring(ALifeSide.keyOf(player)) end
    return "local"
end
local function rumors() return fn(M, "bucket") and M.bucket("rumors") or {} end
function NN.store()
    local s = fn(M, "bucket") and M.bucket("newsName") or nil
    if type(s) ~= "table" then NN._mem = NN._mem or {}; s = NN._mem end
    return s
end
local function deedsOf(pk)
    local out = {}
    for _, r in ipairs(rumors()) do
        local k = r.pk ~= nil and tostring(r.pk) or "local"
        if k == pk then out[#out + 1] = r end
    end
    return out
end
-- the name the deeds give, or nil: { sort, name, sign, count }
function NN.compute(pk)
    local by = {}
    for _, r in ipairs(deedsOf(pk)) do
        local s = NN.sortOf(r)
        if s then
            local e = by[s.id] or { s = s, n = 0, h = 0, towns = {} }
            e.n = e.n + 1
            e.h = math.max(e.h, tonumber(r.h) or 0)
            if r.town then e.towns[r.town] = (e.towns[r.town] or 0) + 1 end
            by[s.id] = e
        end
    end
    local top = nil
    for _, s in ipairs(NN.SORTS) do
        local e = by[s.id]
        if e and (top == nil or e.n > top.n or (e.n == top.n and e.h > top.h)) then top = e end
    end
    return top, by
end
function NN.nameFor(pk, s, towns)
    local town, best = nil, 0
    local keys = {}
    for t in pairs(towns or {}) do keys[#keys + 1] = t end
    table.sort(keys)
    for _, t in ipairs(keys) do if towns[t] > best then town, best = t, towns[t] end end
    town = town or "Knox"
    local pat = s.names[hash(tostring(pk) .. "#" .. s.id) % #s.names + 1]
    return (string.gsub(pat, "{town}", town)), town
end
-- re-check one player's name; returns the entry
function NN.update(pk)
    local st = NN.store()
    local cur = st[pk]
    local top, by = NN.compute(pk)
    local need = math.max(1, RB.num("newsNameDeeds"))
    if top == nil or top.n < need then return cur end
    if cur ~= nil and cur.sort == top.s.id then return cur end
    if cur ~= nil then
        local held = by[cur.sort]
        if held ~= nil and held.n >= top.n then return cur end -- names stick: it takes more of the new sort to replace it
    end
    local name, town = NN.nameFor(pk, top.s, top.towns)
    local e = { sort = top.s.id, name = name, sign = top.s.sign, h = hours(), town = town, known = {} }
    if cur ~= nil then e.prev = cur.name; NN.stats.changed = NN.stats.changed + 1 else NN.stats.coined = NN.stats.coined + 1 end
    st[pk] = e
    if fn(M, "newsNote") then pcall(M.newsNote, "name", "People on the radio are calling someone " .. name .. ".") end
    log("player " .. tostring(pk) .. " is now known as " .. name .. (e.prev and (" (was " .. e.prev .. ")") or ""))
    return e
end

-- a group learns a name (once per name): standing moves, it goes in their history
function NN.learn(b, pk, how)
    local e = NN.store()[pk]
    if e == nil or type(b) ~= "table" or b.id == nil then return false end
    e.known = type(e.known) == "table" and e.known or {}
    if e.known[b.id] ~= nil then return false end
    e.known[b.id] = hours()
    b.newsNames = type(b.newsNames) == "table" and b.newsNames or {}
    b.newsNames[pk] = e.name
    local d = (tonumber(e.sign) or 0) * RB.num("newsNameRep")
    if d ~= 0 and fn(M, "nbRep") then pcall(M.nbRep, b, d, "heard of you as " .. e.name) end
    if fn(M, "nbEvent") then pcall(M.nbEvent, b, (how == "radio" and "Heard on the radio about " or "Heard talk about ") .. e.name, "heard") end
    if how == "radio" then NN.stats.radio = NN.stats.radio + 1 else NN.stats.gossip = NN.stats.gossip + 1 end
    return true
end
function NN.knows(b, pk) local e = NN.store()[pk]; return e ~= nil and type(e.known) == "table" and b ~= nil and e.known[b.id] ~= nil end

-- gossip: a group whose people heard of a deed of that sort knows the name
function NN.gossip(pk)
    if not RB.flag("newsNameGossip") or not fn(M, "nbActive") or not fn(M, "nbScan") then return end
    local e = NN.store()[pk]
    if e == nil then return end
    local okS, scan = pcall(M.nbScan)
    local crews = okS and type(scan) == "table" and scan.crews or {}
    local deeds = {}
    for _, r in ipairs(deedsOf(pk)) do local s = NN.sortOf(r); if s and s.id == e.sort then deeds[#deeds + 1] = r end end
    for _, b in ipairs(M.nbActive()) do
        if not NN.knows(b, pk) then
            local heard = false
            for _, rec in ipairs(crews[b.id] or {}) do
                local uid = tostring(rec.uid)
                for _, r in ipairs(deeds) do if type(r.known) == "table" and r.known[uid] ~= nil then heard = true; break end end
                if heard then break end
            end
            if heard then NN.learn(b, pk, "gossip") end
        end
    end
end
function NN.tick()
    if not NN.on() then return end
    local seen = { ["local"] = true }
    local keys = { "local" }
    for _, r in ipairs(rumors()) do
        local k = r.pk ~= nil and tostring(r.pk) or "local"
        if not seen[k] then seen[k] = true; keys[#keys + 1] = k end
    end
    for _, pk in ipairs(keys) do
        local e = NN.update(pk)
        if e ~= nil then NN.gossip(pk) end
    end
end

-- on air (R1): a group that knows a name may say it; groups in range with a radio pick it up
NN.LINES = {
    [1] = { "Heard about {name}? Good to know someone out there still gives a damn.", "Word is {name} is around. Friendly, they say.", "Somebody's calling them {name}. Hope it's true." },
    [-1] = { "Watch out for {name}. You hear me? Watch out.", "{name} is out there. Lock your doors.", "If you see {name}, you run." },
}
function NN.fact(b, h)
    if not NN.on() or type(b.newsNames) ~= "table" then return nil end
    local st = NN.store()
    local keys = {}
    for pk in pairs(b.newsNames) do if st[pk] ~= nil and st[pk].name == b.newsNames[pk] then keys[#keys + 1] = pk end end
    if #keys == 0 or roll(100) >= RB.num("newsNameAir") then return nil end
    table.sort(keys)
    local pk = keys[roll(#keys) + 1]
    local e = st[pk]
    return { k = "name", pk = pk, name = e.name, order = 3.5, lines = NN.LINES[e.sign < 0 and -1 or 1] }
end
function NN.aired(b, q, facts)
    local pk = nil
    for _, f in ipairs(facts or {}) do if f.k == "name" then pk = f.pk end end
    if pk == nil or not fn(M, "nbActive") then return end
    local r2 = (tonumber(q.range) or 0) ^ 2
    for _, o in ipairs(M.nbActive()) do
        if o.id ~= b.id and not NN.knows(o, pk) and tonumber(o.x) and (o.x - q.x) ^ 2 + (o.y - q.y) ^ 2 < r2 and RB.radioOf(o) ~= nil then
            NN.learn(o, pk, "radio")
        end
    end
end
RB.factHooks[#RB.factHooks + 1] = NN.fact
RB.airedHooks[#RB.airedHooks + 1] = NN.aired

-- people greet you by it: Reputation's heardOf(uid) (first meetings, "you're X, aren't you?")
function NN.knownByPerson(uid, player)
    if not NN.on() then return nil end
    local pk = NN.keyOf(player or (fn(M, "you") and M.you() or nil))
    local e = NN.store()[pk]
    if e == nil or not fn(M, "nbOfMember") then return nil end
    local ok, b = pcall(M.nbOfMember, tostring(uid))
    if ok and type(b) == "table" and NN.knows(b, pk) then return e end
    return nil
end
function NN.wrapHeardOf()
    if NN._heard or not fn(M, "heardOf") then return false end
    NN._heard = true
    local orig = M.heardOf
    M.heardOf = function(uid, ...)
        local titles, how = orig(uid, ...)
        local ok, e = pcall(NN.knownByPerson, uid, ALifeSide.cur)
        if ok and e ~= nil then
            titles = type(titles) == "table" and titles or {}
            table.insert(titles, 1, { title = e.name, w = (e.sign or 0) * 3, n = 2 })
            how = how or "name" -- not "fame": their group's standing already moved (no second nudge)
        end
        return titles, how
    end
    return true
end

-- the Radio tab: words only
NN.SPREAD = { "Nobody's saying it on the air yet.", "A few people have heard it.", "Word is getting around.", "Everyone on the air knows it." }
function NN.view(player)
    local e = NN.store()[NN.keyOf(player)]
    if e == nil then return { name = "" } end
    local n, k = 0, 0
    for _, b in ipairs(fn(M, "nbActive") and M.nbActive() or {}) do n = n + 1; if NN.knows(b, NN.keyOf(player)) then k = k + 1 end end
    local frac = n > 0 and k / n or 0
    local i = (k == 0 and 1) or (frac < 0.25 and 2) or (frac < 0.6 and 3) or 4
    return { name = e.name, prev = e.prev or "", spread = NN.SPREAD[i], good = (e.sign or 0) >= 0 }
end
if type(ALifeRemote) == "table" and fn(ALifeRemote, "view") then ALifeRemote.view("newsName", NN.view, { name = "" }) end

if type(Events) == "table" and Events.OnGameStart then
    Events.OnGameStart.Add(function()
        RB.installRows()
        pcall(NN.wrapHeardOf)
        log("ready v" .. tostring(NN.VERSION) .. ": news names " .. (NN.on() and "on" or "off") .. ", greet by name " .. (NN._heard and "on" or "OFF"))
    end)
end
if type(Events) == "table" and Events.EveryHours then
    ALifeHealth.add(Events.EveryHours, "ALifeNewsName", function()
        local ok, err = pcall(NN.tick)
        if not ok then log("tick failed: " .. tostring(err)) end
    end)
end
return NN
