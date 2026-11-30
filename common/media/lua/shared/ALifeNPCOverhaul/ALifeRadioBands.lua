-- A-Life NPC Overhaul pre-1.0: THE RADIO UPDATE, R1 - bands on the real dial (docs/PLAN-RADIO.md).
--   * A group with a working two-way radio (a member's walkie we've seen, or one in their stash with a battery / a ham
--     set with power) talks on its own frequency, from its real place, with its radio's real range: the engine's
--     ZomboidRadio.SendTransmission(x, y, freq, text, guid, codes, r, g, b, range, isTV) (42.21 jar, Nov 28). The engine
--     cuts it off past the range, garbles the last 10%, adds weather static and makes your set loud enough to draw zeds.
--   * The frequency: the group picks a free one on the 0.2 MHz grid inside its radio's band (skips named channels,
--     A-Life's reserved ones, camp channels and other groups); members' real walkies are retuned to it.
--     No name on the dial: you find them by scanning (Joe Nov 28).
--   * What they say: their real state (food, hurt, dead, a new boss, walls, fights), in the group's tone (creed).
--     Templates first; the AI rewrites when it's on. Night is busier and lonelier. Fights nearby: <distant gunfire>.
--   * Dead air: group gone or radio lost = nothing. Never announced.
--   * Airtime: one line per frequency every radioLineGapMin, at most radioLinesPerHour of ours across the dial.
-- MP: world side only (server); lines reach clients through the engine (GameServer.sendIsoWaveSignal).
require "ALifeNPCOverhaul/AA_Side"
local Events, ALifeHealth = ALifeSide.hooks("world", "ALifeRadioBands")
require "ALifeLLMTalk/ALifeLLMTalk_Main"
local M = ALifeLLMTalk
if type(M) ~= "table" then return end
ALifeRadioBands = ALifeRadioBands or {}
local RB = ALifeRadioBands
RB.VERSION = ALifeSide.MOD_VERSION
RB.TAG = "[ALifeRadioBands]"
RB.GUID = "ALNO:"           -- guid on our lines = "ALNO:<band>:<range>" (OnDeviceText on the client: notebook, signal bars)
RB.stats = RB.stats or { aired = 0, lines = 0, capped = 0, fallback = 0, failed = 0, retuned = 0, noRadio = 0, ai = 0 }
RB.queue = RB.queue or {}   -- freq -> { lines = { text }, x, y, range, band, nextAt }
RB.hourCount = RB.hourCount or { h = -1, n = 0 }

local function fn(t, k) return type(t) == "table" and type(t[k]) == "function" end
local function PA() return type(ProjectALife) == "table" and ProjectALife or {} end
local function hours() local h = 0; pcall(function() h = getGameTime():getWorldAgeHours() end); return tonumber(h) or 0 end
local function hourOfDay() local h = 12; pcall(function() h = getGameTime():getHour() end); return tonumber(h) or 12 end
local function hash(s) local h = 5381; s = tostring(s); for i = 1, #s do h = (h * 33 + string.byte(s, i)) % 2147483647 end; return h end
local function roll(n) if type(ZombRand) == "function" then return ZombRand(n) end return math.random(n) - 1 end
local function pick(l) if type(l) ~= "table" or #l == 0 then return nil end return l[roll(#l) + 1] end
local function log(m) print(RB.TAG .. " " .. tostring(m)) end
local function first(name) name = tostring(name or ""); return string.match(name, "^(%S+)") or name end

----------------------------------------------------------------------------------------------------------------
-- settings (rule 2: keys into fileKeys at LOAD)
----------------------------------------------------------------------------------------------------------------
RB.DEFAULTS = {
    radioBands = true,          -- groups with a working radio talk on their own frequency
    radioBandsMax = 12,         -- most groups on the air at once (the ones nearest a player first)
    radioBandEveryMin = 120,    -- game minutes between one group's broadcasts (day)
    radioBandMinSize = 2,       -- smallest group that keeps a radio watch
    radioNightMult = 2,         -- at night groups talk this many times as often (lonely hours)
    radioLinesPerHour = 30,     -- most of our lines per game hour across the whole dial
    radioLineGapMin = 2,        -- game minutes between two lines on one frequency
    radioBandAI = true,         -- the AI rewrites what groups say (when the AI is on)
}
RB.ROWS = {
    { "radioBands", "Radio: groups with a working radio talk on their own frequency (find them by scanning)" },
    { "radioBandsMax", "Radio: most groups on the air at once", { 4, 8, 12, 20 } },
    { "radioBandEveryMin", "Radio: game minutes between one group's broadcasts", { 60, 120, 240, 480 } },
    { "radioBandMinSize", "Radio: smallest group that keeps a radio watch", { 1, 2, 3, 5 } },
    { "radioNightMult", "Radio: how much more groups talk at night (x)", { 1, 2, 3 } },
    { "radioLinesPerHour", "Radio: most lines per game hour across the whole dial", { 10, 20, 30, 60 } },
    { "radioLineGapMin", "Radio: game minutes between lines on one frequency", { 1, 2, 3, 5 } },
    { "radioBandAI", "Radio: the AI rewrites what groups say (when the AI is on)" },
}
function RB.addDefaults(defs, rows)
    for k, v in pairs(defs) do RB.DEFAULTS[k] = v end
    if rows then for _, r in ipairs(rows) do RB.ROWS[#RB.ROWS + 1] = r end end
    if type(M.settings) ~= "table" then return end
    M.fileKeys = M.fileKeys or {}
    local have = {}
    for _, k in ipairs(M.fileKeys) do have[k] = true end
    for k, v in pairs(defs) do
        if M.settings[k] == nil then M.settings[k] = v end
        if not have[k] then M.fileKeys[#M.fileKeys + 1] = k; have[k] = true end
    end
end
RB.addDefaults(RB.DEFAULTS) -- load time
function RB.setting(k)
    local v = nil
    if type(M.settings) == "table" then v = M.settings[k] end
    if v == nil then v = RB.DEFAULTS[k] end
    return v
end
function RB.num(k) local v = tonumber(RB.setting(k)); if v == nil then v = tonumber(RB.DEFAULTS[k]) end return v or 0 end
function RB.flag(k) return RB.setting(k) ~= false end
function RB.on() return RB.flag("radioBands") and M.settings.enabled ~= false end
function RB.installRows()
    if type(M.settingRows) ~= "table" then return false end
    local have = {}
    for _, r in ipairs(M.settingRows) do have[r[1]] = true end
    for _, r in ipairs(RB.ROWS) do
        if not have[r[1]] then M.settingRows[#M.settingRows + 1] = r; have[r[1]] = true end
        if type(M.settingCatOf) == "table" then M.settingCatOf[r[1]] = "Radio and news" end
    end
    return true
end

----------------------------------------------------------------------------------------------------------------
-- radios on paper: item type -> facts (vanilla scripts via instanceItem, cached)
----------------------------------------------------------------------------------------------------------------
RB.typeCache = RB.typeCache or {}
function RB.typeFacts(t)
    t = tostring(t or "")
    local c = RB.typeCache[t]
    if c ~= nil then return c end
    c = false
    if string.find(t, "WalkieTalkie", 1, true) or string.find(t, "HamRadio", 1, true) or string.find(t, "ManPackRadio", 1, true) then
        pcall(function()
            local it = instanceItem(t)
            local dd = it and it:getDeviceData() or nil
            if dd ~= nil and dd:getIsTwoWay() == true and (tonumber(dd:getTransmitRange()) or 0) > 0 then
                c = { t = t, r = tonumber(dd:getTransmitRange()), lo = tonumber(dd:getMinChannelRange()) or 200,
                    hi = tonumber(dd:getMaxChannelRange()) or 1000000, battery = dd:getIsBatteryPowered() == true,
                    ham = string.find(t, "HamRadio", 1, true) ~= nil }
            end
        end)
    end
    RB.typeCache[t] = c
    return c
end

-- grid power: a loaded depot square answers for itself (haveElectricity: grid or generator), else vanilla's own rule
function RB.gridOn(b)
    local sq = nil
    pcall(function() sq = getCell():getGridSquare(math.floor(b.x), math.floor(b.y), 0) end)
    if sq ~= nil then
        local ok, v = pcall(function() return sq:haveElectricity() end)
        if ok then return v == true end
    end
    -- vanilla ISButtonPrompt (42.21): ElecShutModifier > -1 and world age days + (TimeSinceApo - 1) * 30 < ElecShutModifier
    local d = tonumber(SandboxVars and SandboxVars.ElecShutModifier) or -1
    local apo = 1
    pcall(function() apo = tonumber(getSandboxOptions():getTimeSinceApo()) or 1 end)
    return d > -1 and hours() / 24 + (apo - 1) * 30 < d
end

-- the group's best working radio: { r, lo, hi, x, y, kind, who } or nil + why (wantKind "ham" / "walkie": only that kind)
function RB.radioOf(b, wantKind)
    local best = nil
    local function offer(f, x, y, who, kind)
        if f == nil or (wantKind ~= nil and kind ~= wantKind) then return end
        if best == nil or f.r > best.r then best = { r = f.r, lo = f.lo, hi = f.hi, x = x, y = y, who = who, kind = kind } end
    end
    local W = ALifeWalkie
    local crew = {}
    if fn(M, "nbScan") then local ok, s = pcall(M.nbScan); if ok and type(s) == "table" then crew = (s.crews or {})[b.id] or {} end end
    -- 1. members' walkies we've seen (real items while loaded, on paper since)
    if type(W) == "table" and fn(W, "store") then
        local st = W.store()
        for _, r in ipairs(crew) do
            if type(r) == "table" and r.lifecycle ~= "dead" then
                local uid = tostring(r.uid)
                if fn(W, "shell") and W.shell(uid) ~= nil and fn(W, "npcRow") then pcall(W.npcRow, uid) end
                local row = st.npc[uid]
                if type(row) == "table" and (tonumber(row.p) or 0) > 0 then
                    local f = RB.typeFacts(row.t)
                    local x, y = nil, nil
                    if fn(W, "posOf") then x, y = W.posOf(uid, r) end
                    if f then offer(f, x or b.x, y or b.y, uid, "walkie") end
                end
            end
        end
    end
    -- 2. their stash on paper + the depot box: a walkie with a battery to put in it, a ham with power
    local types = {}
    local haven = fn(M, "nbHavenOf") and M.nbHavenOf(b) or nil
    if fn(M, "nbStashList") then
        local ok, l = pcall(M.nbStashList, haven)
        for _, e in ipairs(ok and type(l) == "table" and l or {}) do types[#types + 1] = tostring(type(e) == "table" and e.type or e) end
    end
    local batteries, generator = 0, false
    for _, t in ipairs(types) do
        if t == "Base.Battery" then batteries = batteries + 1 end
        if string.find(t, "Generator", 1, true) then generator = true end
    end
    for _, t in ipairs(types) do
        local f = RB.typeFacts(t)
        if f then
            local works = false
            if f.ham or not f.battery then works = generator or RB.gridOn(b) else works = batteries > 0 end
            if works then offer(f, b.x, b.y, nil, f.ham and "ham" or "walkie") end
        end
    end
    if best == nil then return nil, "no_radio" end
    return best
end

----------------------------------------------------------------------------------------------------------------
-- frequencies: a free one on the 0.2 MHz grid inside the radio's band, kept per group
----------------------------------------------------------------------------------------------------------------
RB.STEP = 200
function RB.taken(f, selfId)
    local radio = nil
    pcall(function() radio = getZomboidRadio() end)
    if radio ~= nil then
        local ok, n = pcall(function() return radio:getChannelName(f) end)
        if ok and n ~= nil then return true end
    end
    local Res = PA().RadioReserved
    for _, row in ipairs(Res and Res.entries or {}) do
        if tonumber(row.frequency) == f then return true end
        for _, a in ipairs(row.alternates or {}) do if tonumber(a) == f then return true end end
    end
    local Fq = PA().RadioFreq
    if Fq ~= nil and fn(Fq, "get") then
        for _, k in ipairs({ "knox", "field" }) do local ok, g = pcall(Fq.get, k); if ok and tonumber(g) == f then return true end end
    end
    local W = ALifeWalkie
    if type(W) == "table" and fn(W, "store") then
        for _, c in pairs(W.store().base) do if tonumber(c) == f then return true end end
    end
    if fn(M, "nbActive") then
        for _, o in ipairs(M.nbActive()) do
            if o.id ~= selfId and type(o.radio) == "table" and tonumber(o.radio.f) == f then return true end
        end
    end
    for _, hk in ipairs(RB.takenHooks) do local ok, t = pcall(hk, f, selfId); if ok and t == true then return true end end
    return false
end
RB.takenHooks = RB.takenHooks or {} -- other users of frequencies (The Voice): f(freq, selfId) -> true when taken
function RB.pickFreq(b, lo, hi)
    lo = math.max(tonumber(lo) or 200, 200)
    hi = math.max(lo, tonumber(hi) or 1000000)
    local f0 = math.ceil(lo / RB.STEP)
    local slots = math.floor(hi / RB.STEP) - f0 + 1
    if slots <= 0 then return nil end
    local start = hash(tostring(b.id) .. "#freq") % slots
    for i = 0, math.min(slots, 4000) - 1 do
        local f = (f0 + (start + i) % slots) * RB.STEP
        if not RB.taken(f, b.id) then return f end
    end
    return nil
end
-- the group's frequency for this radio (kept while it fits the radio)
function RB.freqOf(b, radio)
    local r = type(b.radio) == "table" and b.radio or {}
    local f = tonumber(r.f)
    if f == nil or f < radio.lo or f > radio.hi then
        f = RB.pickFreq(b, radio.lo, radio.hi)
        if f == nil then return nil end
        r.f, r.since = f, hours()
    end
    b.radio = r
    return f
end
-- members' real walkies follow the group's frequency (loaded ones; the ledger follows on paper)
function RB.retune(b, f)
    local W = ALifeWalkie
    if type(W) ~= "table" or not fn(W, "store") then return end
    local crew = {}
    if fn(M, "nbScan") then local ok, s = pcall(M.nbScan); if ok and type(s) == "table" then crew = (s.crews or {})[b.id] or {} end end
    for _, r in ipairs(crew) do
        local uid = tostring(r.uid)
        if fn(W, "shell") and W.shell(uid) ~= nil and fn(W, "npcRow") and fn(W, "retune") then
            local ok, row, best = pcall(W.npcRow, uid)
            if ok and row ~= nil and best ~= nil and W.retune(uid, best, f) then RB.stats.retuned = RB.stats.retuned + 1 end
        else
            local row = W.store().npc[uid]
            if type(row) == "table" then row.c = f end
        end
    end
end

----------------------------------------------------------------------------------------------------------------
-- what they say: facts from their real state, said in their tone
----------------------------------------------------------------------------------------------------------------
RB.FIGHT_KINDS = { war = true, raided = true, defended = true, attack = true }
function RB.facts(b, h)
    local out = {}
    local ev = type(b.events) == "table" and b.events or {}
    local fd = (tonumber(b.food) or 0) / math.max(1, tonumber(b.crewN) or 1)
    if fd < 1 then out[#out + 1] = { k = "starving" } elseif fd < 3 then out[#out + 1] = { k = "lowfood" }
    elseif fd >= 7 then out[#out + 1] = { k = "fed" } end
    local hurt = 0
    if type(ALifeBrain) == "table" and fn(ALifeBrain, "people") then
        local ok, people = pcall(ALifeBrain.people, b)
        for _, p in ipairs(ok and type(people) == "table" and people or {}) do if p.hurt then hurt = hurt + 1 end end
    end
    if hurt > 0 then out[#out + 1] = { k = "hurt", n = hurt } end
    for _, d in ipairs(type(b.dead) == "table" and b.dead or {}) do
        if h - (tonumber(d.h) or -1e9) < 48 and d.n then out[#out + 1] = { k = "dead", name = first(d.n) } end
    end
    local fight = false
    for i = #ev, math.max(1, #ev - 8), -1 do
        local e = ev[i]
        local age = h - (tonumber(type(e) == "table" and e.h) or h)
        if type(e) == "table" and type(e.t) == "string" then
            if e.k == "leader" and age < 72 and b.leaderName then out[#out + 1] = { k = "boss", name = first(b.leaderName) }
            elseif e.k == "stage" and age < 72 then out[#out + 1] = { k = "walls", text = e.t }
            elseif RB.FIGHT_KINDS[e.k] and age < 48 then
                out[#out + 1] = { k = "fight", text = e.t }
                if age < 3 then fight = true end
            end
        end
    end
    for _, hk in ipairs(RB.factHooks) do
        local ok, f = pcall(hk, b, h)
        if ok and type(f) == "table" and f.k then out[#out + 1] = f end
    end
    return out, fight
end
-- other modules add what a group has to say: f(b, h) -> { k, lines = { templates }, order, ... } or nil
RB.factHooks = RB.factHooks or {}
-- and hear about it going out: f(b, q, facts) after a broadcast is queued (q = { f, x, y, range, band })
RB.airedHooks = RB.airedHooks or {}

-- tone by creed (Directive): open | wary | closed | raiders | faithful | traders
RB.OPEN = {
    open = { "This is {band}. Anybody out there, we're still here.", "{band} on the air. Hope someone's listening.", "Evening, whoever's out there. {band} here." },
    wary = { "{band}. Checking in.", "This is {band}. Radio check.", "{band} here. Keep it short." },
    closed = { "Radio check.", "Still here. Stay off this channel.", "Check." },
    raiders = { "You hear us? Good.", "Anybody listening, we see a lot from up here.", "Still breathing out there? Not for long." },
    faithful = { "Peace to whoever hears this. {band} keeps the watch.", "{band} here. We pray for you, whoever you are.", "The Lord keeps {band}. Anyone out there?" },
    traders = { "{band} open for business. We trade fair.", "This is {band}. Got goods, want goods.", "{band} here, anyone looking to trade?" },
}
RB.LINES = {
    starving = { "We're out of food. Anything helps.", "Nothing left to eat here. Nothing.", "Kids are hungry. We're hungry." },
    lowfood = { "Food's getting thin.", "Down to the last of the cans.", "Rationing again this week." },
    fed = { "Pantry's full for once.", "We ate well tonight.", "Good haul. We're set for a while." },
    hurt = { "We've got {n} hurt. Need meds if anyone has them.", "{n} of ours laid up. Can't spare anyone.", "Got {n} wounded, keeping them warm." },
    dead = { "We lost {name}.", "{name} didn't make it.", "Buried {name} today." },
    boss = { "{name} runs things here now.", "We follow {name} now.", "New boss. {name}." },
    walls = { "{text}.", "Been working on the walls. {text}." },
    fight = { "{text}.", "Rough day. {text}.", "Heads up. {text}." },
}
RB.TONE_FOOD = { raiders = { starving = { "We're hungry. Hungry people go looking.", "Out of food. Guess who's next." } },
    traders = { fed = { "Plenty of food to trade if you've got ammo.", "Stocked up. Prices are fair." } } }
RB.NIGHT = { "Can't sleep. Anyone else up?", "Quiet tonight. Too quiet.", "Hear them out there, scratching.", "If anyone's out there... just say something.",
    "Dark again. Lights off, everyone." }
RB.CLOSE = { open = { "Stay safe.", "Over.", "We'll be here." }, wary = { "Out.", "Over." }, closed = { "Out." },
    raiders = { "Sleep tight.", "Out." }, faithful = { "God keep you.", "Amen. Out." }, traders = { "Come by if you're buying.", "Out." } }

local function fill(s, t)
    return (string.gsub(s, "{(%w+)}", function(k) local v = t[k]; if v == nil then return "" end return tostring(v) end))
end
function RB.creed(b) local d = type(b.dir) == "table" and b.dir or {}; local c = tostring(d.creed or "wary"); if RB.OPEN[c] == nil then c = "wary" end return c end
-- template broadcast: { "Name: text", ... }
function RB.compose(b, h, speaker)
    local creed = RB.creed(b)
    local facts, fight = RB.facts(b, h)
    local out = {}
    local who = first(speaker or b.leaderName or "Someone")
    local function say(s) if s and s ~= "" then out[#out + 1] = who .. ": " .. s end end
    local band = tostring(b.name or "us")
    say(fill(pick(RB.OPEN[creed]), { band = band }))
    -- up to two facts, news first (dead, boss, fight), then needs
    local order = { dead = 1, boss = 2, fight = 3, hurt = 4, starving = 5, walls = 6, lowfood = 7, fed = 8 }
    table.sort(facts, function(a, c) return (a.order or order[a.k] or 9) < (c.order or order[c.k] or 9) end)
    for i = 1, math.min(2, #facts) do
        local f = facts[i]
        local pool = f.lines or (RB.TONE_FOOD[creed] and RB.TONE_FOOD[creed][f.k]) or RB.LINES[f.k]
        say(fill(pick(pool), f))
    end
    local hod = hourOfDay()
    local night = hod >= 21 or hod < 6
    if night and roll(100) < 40 then say(pick(RB.NIGHT)) end
    if fight then out[#out + 1] = "<distant gunfire>" end
    say(pick(RB.CLOSE[creed]))
    return out, facts
end

----------------------------------------------------------------------------------------------------------------
-- airing: one line per frequency at a time, a cap across the dial
----------------------------------------------------------------------------------------------------------------
RB.COLOR = { 0.75, 0.85, 0.95 }
-- the engine call (pcall'd: unverified from Lua; channel fallback below)
function RB.send(q, text)
    if RB.sendBroken then return RB.sendChannel(q, text) end
    local ok, err = pcall(function()
        getZomboidRadio():SendTransmission(math.floor(q.x), math.floor(q.y), math.floor(q.f), tostring(text), RB.GUID .. tostring(q.band) .. ":" .. tostring(math.floor(q.range or 0)), "",
            RB.COLOR[1], RB.COLOR[2], RB.COLOR[3], math.floor(q.range), false)
    end)
    if ok then return true end
    RB.sendBroken = true
    log("SendTransmission from Lua failed (" .. tostring(err) .. "), falling back to channels (no range)")
    return RB.sendChannel(q, text)
end
-- fallback: a dynamic channel on the frequency (heard everywhere; Field Band pattern)
RB.channels = RB.channels or {}
function RB.sendChannel(q, text)
    RB.stats.fallback = RB.stats.fallback + 1
    local ok = pcall(function()
        local ch = RB.channels[q.f]
        if ch == nil then
            local mgr = getZomboidRadio():getScriptManager()
            local uuid = "ALNO-BAND-" .. tostring(q.f)
            ch = mgr:getRadioChannel(uuid)
            if ch == nil then
                mgr:AddChannel(DynamicRadioChannel.new("?", q.f, ChannelCategory.Amateur, uuid), false)
                ch = mgr:getRadioChannel(uuid)
            end
            RB.channels[q.f] = ch
        end
        local bc = RadioBroadCast.new("ALNO-" .. tostring(q.f) .. "-" .. tostring(RB.stats.lines), -1, -1)
        bc:AddRadioLine(RadioLine.new(tostring(text), RB.COLOR[1], RB.COLOR[2], RB.COLOR[3]))
        ch:setAiringBroadcast(bc)
    end)
    if not ok then RB.stats.failed = RB.stats.failed + 1 end
    return ok
end
function RB.capLeft()
    local h = math.floor(hours())
    if RB.hourCount.h ~= h then RB.hourCount = { h = h, n = 0 } end
    return RB.num("radioLinesPerHour") - RB.hourCount.n
end
-- other modules put lines on air through here: q = { f, x, y, range, band }
function RB.enqueue(q, lines, front)
    if type(q) ~= "table" or tonumber(q.f) == nil or type(lines) ~= "table" or #lines == 0 then return false end
    local cur = RB.queue[q.f]
    if cur == nil then
        cur = { f = q.f, lines = {}, nextAt = 0 }
        RB.queue[q.f] = cur
    end
    cur.x, cur.y, cur.range, cur.band = q.x, q.y, q.range, q.band
    if front then for i = #lines, 1, -1 do table.insert(cur.lines, 1, lines[i]) end
    else for _, l in ipairs(lines) do cur.lines[#cur.lines + 1] = l end end
    while #cur.lines > 12 do table.remove(cur.lines) end
    return true
end
function RB.drain()
    local now = hours() * 60
    local gap = math.max(0.5, RB.num("radioLineGapMin"))
    for f, q in pairs(RB.queue) do
        if #q.lines == 0 then RB.queue[f] = nil
        elseif now >= (q.nextAt or 0) then
            if RB.capLeft() <= 0 then RB.stats.capped = RB.stats.capped + 1; return end
            local text = table.remove(q.lines, 1)
            if RB.send(q, text) then
                RB.hourCount.n = RB.hourCount.n + 1
                RB.stats.lines = RB.stats.lines + 1
            end
            q.nextAt = now + gap
        end
    end
end

----------------------------------------------------------------------------------------------------------------
-- the band tick: who's due, what they say
----------------------------------------------------------------------------------------------------------------
local function nearestPlayerD2(x, y)
    local best = nil
    for _, p in ipairs(ALifeSide.online()) do
        local px, py = nil, nil
        pcall(function() px, py = p:getX(), p:getY() end)
        if px ~= nil then local d = (px - x) ^ 2 + (py - y) ^ 2; if best == nil or d < best then best = d end end
    end
    return best
end
function RB.eligible(b)
    if type(b) ~= "table" or b.status ~= "active" or b.airport or b.road or b.outpostOf then return false end
    if (tonumber(b.crewN) or 0) < RB.num("radioBandMinSize") then return false end
    return tonumber(b.x) ~= nil and tonumber(b.y) ~= nil
end
function RB.interval(b)
    local every = math.max(10, RB.num("radioBandEveryMin")) / 60
    local hod = hourOfDay()
    if hod >= 21 or hod < 6 then every = every / math.max(1, RB.num("radioNightMult")) end
    return every * (0.75 + (hash(tostring(b.id) .. "#jit") % 50) / 100)
end
-- their broadcast now (templates; the AI rewrite replaces it when it answers in time)
function RB.broadcast(b, h, radio)
    local f = RB.freqOf(b, radio)
    if f == nil then return false end
    RB.retune(b, f)
    local speaker = nil
    if radio.who and fn(ALifeWalkie, "record") then
        local r = ALifeWalkie.record(radio.who)
        if r and fn(ALifeWalkie, "nameOf") then speaker = ALifeWalkie.nameOf(r) end
    end
    local lines, facts = RB.compose(b, h, speaker)
    local q = { f = f, x = radio.x or b.x, y = radio.y or b.y, range = radio.r, band = b.id }
    b.radio.lastH, b.radio.r, b.radio.kind = h, radio.r, radio.kind
    RB.stats.aired = RB.stats.aired + 1
    for _, hk in ipairs(RB.airedHooks) do pcall(hk, b, q, facts) end
    local ai = ALifeChatAI
    if RB.flag("radioBandAI") and type(ai) == "table" and fn(ai, "alive") and ai.alive() and fn(ai, "request") then
        local sent = RB.askAI(b, facts, speaker, function(out)
            if type(out) == "table" and #out > 0 then
                RB.stats.ai = RB.stats.ai + 1
                local w = first(speaker or b.leaderName or "Someone")
                local said = {}
                for _, l in ipairs(out) do said[#said + 1] = w .. ": " .. l end
                RB.enqueue(q, said)
            else
                RB.enqueue(q, lines)
            end
        end)
        if sent then return true end
    end
    RB.enqueue(q, lines)
    return true
end
function RB.askAI(b, facts, speaker, done)
    local ai = ALifeChatAI
    local said = {}
    for _, f in ipairs(facts or {}) do said[#said + 1] = f.k .. (f.name and (" " .. f.name) or "") .. (f.n and (" " .. f.n) or "") .. (f.text and (": " .. f.text) or "") end
    local hod = hourOfDay()
    local fields = { "mode=radio", "group=" .. ai.clean(tostring(b.name or "survivors"), 60), "squad=" .. ai.clean(first(speaker or b.leaderName or "one of them"), 40),
        "members=" .. tostring(b.crewN or 0), "task=" .. ai.clean("on their own radio, " .. ((hod >= 21 or hod < 6) and "at night" or "by day") .. ", tone " .. RB.creed(b), 80),
        "needs=" .. ai.clean(fn(M, "nbFoodWord") and M.nbFoodWord(b) or "", 60), "morale=" .. tostring((tonumber(b.morale) or 50) / 100),
        "heard=" .. ai.clean(table.concat(said, " | "), 600), "day=" .. tostring(math.floor(hours() / 24) + 1) }
    return ai.request(fields, function(lines)
        local out = {}
        for _, l in ipairs(lines or {}) do
            local t = string.match(l, "^line=(.*)$")
            if t ~= nil and t ~= "" then out[#out + 1] = t end
        end
        done(out)
    end, 10000, 8)
end
function RB.tick()
    if not RB.on() or not fn(M, "nbActive") then return end
    local h = hours()
    local due = {}
    for _, b in ipairs(M.nbActive()) do
        if RB.eligible(b) then
            local d2 = nearestPlayerD2(b.x, b.y)
            if d2 ~= nil then due[#due + 1] = { b = b, d2 = d2 } end
        end
    end
    table.sort(due, function(a, c) return a.d2 < c.d2 end)
    local onAir = 0
    for _, e in ipairs(due) do
        if onAir >= RB.num("radioBandsMax") then break end
        local b = e.b
        local radio = RB.radioOf(b)
        if radio == nil then
            RB.stats.noRadio = RB.stats.noRadio + 1
        else
            onAir = onAir + 1
            local last = type(b.radio) == "table" and tonumber(b.radio.lastH) or nil
            if last == nil or h - last >= RB.interval(b) then RB.broadcast(b, h, radio) end
        end
    end
end

----------------------------------------------------------------------------------------------------------------
-- install
----------------------------------------------------------------------------------------------------------------
if type(Events) == "table" and Events.OnGameStart then
    Events.OnGameStart.Add(function()
        RB.addDefaults({})
        RB.installRows()
        log("ready v" .. tostring(RB.VERSION) .. ": bands on the dial " .. (RB.on() and "on" or "off") .. " (real spot + range, "
            .. RB.num("radioLinesPerHour") .. " lines/h cap)")
    end)
end
local failed = {}
local function safe(name, f)
    return function()
        if failed[name] then return end
        local ok, err = pcall(f)
        if not ok then failed[name] = true; log(name .. " failed, off for this session: " .. tostring(err)) end
    end
end
if type(Events) == "table" and Events.EveryTenMinutes then ALifeHealth.add(Events.EveryTenMinutes, "ALifeRadioBands", safe("tick", RB.tick)) end
if type(Events) == "table" and Events.EveryOneMinute then ALifeHealth.add(Events.EveryOneMinute, "ALifeRadioBands.drain", safe("drain", RB.drain)) end
return RB
