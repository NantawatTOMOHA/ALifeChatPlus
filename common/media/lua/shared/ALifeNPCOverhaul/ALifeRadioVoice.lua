-- A-Life NPC Overhaul pre-1.0: THE RADIO UPDATE - THE VOICE (docs/PLAN-RADIO.md).
-- One real survivor per world (radioVoiceCount) on a real ham set: someone from a group with a working ham at its place
-- (Joe: ham only - ALifeRadioHam makes groups want one). Anyone can be the Voice; their persona's life before picks
-- the show (Joe: trucker, preacher, kid, DJ by default). Same frequency (their own, picked once, kept with the set),
-- same hour every night (radioVoiceHour), from their real place with the set's real range.
-- The show: their day (the group's real state), their people (real names, real news of them), the world's news (the
-- news bucket), you (your news name, if their group knows it), and now and then a hint to where they are (the town,
-- what they call the place). Templates by style; the AI voice when it's on.
-- They can die like anyone: the night they don't come on is the story (dead air, never announced). Someone else from
-- their group takes up the set after radioVoiceGapDays of silence; the set lost (group gone, no power) = the Voice ends.
-- World side (server in MP).
require "ALifeNPCOverhaul/AA_Side"
local Events, ALifeHealth = ALifeSide.hooks("world", "ALifeRadioVoice")
require "ALifeLLMTalk/ALifeLLMTalk_Main"
require "ALifeNPCOverhaul/ALifeRadioBands"
require "ALifeNPCOverhaul/ALifeRadioHam"
local M = ALifeLLMTalk
local RB, HM = ALifeRadioBands, ALifeRadioHam
if type(M) ~= "table" or type(RB) ~= "table" or type(HM) ~= "table" then return end
ALifeRadioVoice = ALifeRadioVoice or {}
local VO = ALifeRadioVoice
VO.VERSION = ALifeSide.MOD_VERSION
VO.TAG = "[ALifeRadioVoice]"
VO.stats = VO.stats or { shows = 0, silent = 0, picked = 0, successors = 0, ended = 0, hints = 0, ai = 0 }

local function fn(t, k) return type(t) == "table" and type(t[k]) == "function" end
local function PA() return type(ProjectALife) == "table" and ProjectALife or {} end
local function hours() local h = 0; pcall(function() h = getGameTime():getWorldAgeHours() end); return tonumber(h) or 0 end
local function hourOfDay() local h = 12; pcall(function() h = getGameTime():getHour() end); return tonumber(h) or 12 end
local function hash(s) local h = 5381; s = tostring(s); for i = 1, #s do h = (h * 33 + string.byte(s, i)) % 2147483647 end; return h end
local function roll(n) if type(ZombRand) == "function" then return ZombRand(n) end return math.random(n) - 1 end
local function pick(l) return l[roll(#l) + 1] end
local function first(name) name = tostring(name or ""); return string.match(name, "^(%S+)") or name end
local function log(m) print(VO.TAG .. " " .. tostring(m)) end
local function fill(s, t) return (string.gsub(s, "{(%w+)}", function(k) local v = t[k]; if v == nil then return "" end return tostring(v) end)) end

RB.addDefaults({
    radioVoice = true,          -- one real survivor runs a nightly show on a ham set
    radioVoiceCount = 1,        -- how many Voices a world can have
    radioVoiceHour = 21,        -- the hour the show starts, every night
    radioVoiceHint = 40,        -- percent: a show drops a hint to where they are
    radioVoiceGapDays = 3,      -- nights of silence before someone else in their group takes up the set
}, {
    { "radioVoice", "Radio: The Voice (one real survivor runs a nightly show on a ham set)" },
    { "radioVoiceCount", "Radio: how many Voices a world can have", { 1, 2, 3 } },
    { "radioVoiceHour", "Radio: the hour The Voice comes on", { 19, 20, 21, 22, 23 } },
    { "radioVoiceHint", "Radio: chance a show drops a hint to where they are (%)", { 10, 25, 40, 70 } },
    { "radioVoiceGapDays", "Radio: nights of silence before someone takes up their set", { 1, 3, 7 } },
})
function VO.on() return RB.flag("radioVoice") and RB.on() end

function VO.store()
    local s = fn(M, "bucket") and M.bucket("radioVoice") or nil
    if type(s) ~= "table" then VO._mem = VO._mem or {}; s = VO._mem end
    s.voices = type(s.voices) == "table" and s.voices or {}
    s.seq = tonumber(s.seq) or 0
    return s
end
function VO.list()
    local out = {}
    for _, v in pairs(VO.store().voices) do if type(v) == "table" and not v.ended then out[#out + 1] = v end end
    table.sort(out, function(a, b) return tostring(a.id) < tostring(b.id) end)
    return out
end
-- their frequency is theirs: nobody else picks it
RB.takenHooks[#RB.takenHooks + 1] = function(f, selfId)
    for _, v in pairs(VO.store().voices) do if type(v) == "table" and not v.ended and tonumber(v.f) == f and selfId ~= v.id then return true end end
    return false
end

local function rec(uid) local w = ALifeWalkie; return fn(w, "record") and w.record(tostring(uid)) or nil end
local function nameOf(uid) local w = ALifeWalkie; local r = rec(uid); return (r and fn(w, "nameOf")) and w.nameOf(r) or "Someone" end
local function dead(uid)
    local r = rec(uid)
    if r == nil or r.lifecycle == "dead" then return true end
    if fn(M, "isFinalDead") then local ok, d = pcall(M.isFinalDead, tostring(uid)); if ok and d == true then return true end end
    return false
end
local function crewOf(b)
    local out = {}
    if not fn(M, "nbScan") then return out end
    local ok, s = pcall(M.nbScan)
    for _, r in ipairs(ok and type(s) == "table" and (s.crews or {})[b.id] or {}) do
        if type(r) == "table" and r.lifecycle ~= "dead" and not r.virtual then out[#out + 1] = r end
    end
    table.sort(out, function(a, c) return tostring(a.uid) < tostring(c.uid) end)
    return out
end

-- persona -> show style (Joe: anyone, the persona flavours the show; DJ when nothing fits)
VO.STYLE_OF = { trucker = "trucker", grandpa = "trucker", mechanic = "trucker", lineman = "trucker", farmer = "trucker",
    pastor = "preacher", churchlady = "preacher", chaplain = "preacher", granny = "preacher",
    teen = "kid", student = "kid", drifter_bg = "kid",
    musician = "dj", bartender = "dj", salesman = "dj", waitress = "dj", hairdresser = "dj" }
function VO.styleOf(uid)
    local st = "dj"
    if fn(M, "personaOf") and fn(M, "personaParts") then
        pcall(function()
            local row = M.personaOf(tostring(uid), rec(uid))
            local p = row and M.personaParts(row) or nil
            local k = p and p.bg and p.bg.key or nil
            if k and VO.STYLE_OF[k] then st = VO.STYLE_OF[k] end
        end)
    end
    return st
end

-- a new Voice: a group with a working ham that hasn't got one; someone of theirs picked once (stable)
function VO.pick()
    local have = {}
    for _, v in ipairs(VO.list()) do have[v.band] = true end
    for _, b in ipairs(fn(M, "nbActive") and M.nbActive() or {}) do
        if not have[b.id] and RB.eligible(b) and HM.hasHam(b) then
            local crew = crewOf(b)
            if #crew > 0 then
                local r = crew[hash(tostring(b.id) .. "#voice") % #crew + 1]
                local radio = HM.ham(b)
                local st = VO.store()
                st.seq = st.seq + 1
                local id = "v" .. st.seq
                local f = RB.pickFreq({ id = id }, radio.lo, radio.hi)
                if f ~= nil then
                    local v = { id = id, band = b.id, uid = tostring(r.uid), style = VO.styleOf(r.uid), f = f, since = hours(), hints = 0, shows = 0 }
                    st.voices[id] = v
                    VO.stats.picked = VO.stats.picked + 1
                    log(nameOf(v.uid) .. " of " .. tostring(b.name) .. " is a Voice (" .. v.style .. ") on " .. tostring(f))
                    return v
                end
            end
        end
    end
    return nil
end

----------------------------------------------------------------------------------------------------------------
-- the show
----------------------------------------------------------------------------------------------------------------
VO.INTRO = {
    dj = { "Good evening, Knox County. {name} here, and you're listening to the only show still on the air.", "It's {name}, it's nine o'clock somewhere, and this is the night show." },
    preacher = { "Brothers and sisters, it's {name} again. Whoever's out there tonight, you are not forgotten.", "Evening, friends. {name} here. Let's keep the light on one more night." },
    kid = { "Um. Hi. It's {name}. I'm doing the show again. I hope somebody's listening.", "Hi, it's {name}. Is this on? Okay. Hi." },
    trucker = { "Breaker, breaker. {name} on the old set again. Anybody got their ears on?", "Evening, good buddies. {name} here, still rolling. Sort of." },
}
VO.OUTRO = {
    dj = { "That's the show. Lock your doors, keep your heads down. Same time tomorrow.", "{name}, signing off. Stay alive out there." },
    preacher = { "Go with God. Same time tomorrow, if He wills it.", "Keep faith. Keep your doors barred. Goodnight." },
    kid = { "Okay. That's all. Same time tomorrow? Please be there.", "Bye. Don't die, okay?" },
    trucker = { "This is {name}, ten-ten till we do it again. Keep the shiny side up.", "{name}, out. Keep your wheels turning." },
}
VO.DAY = { starving = "We're hungry here. Real hungry.", lowfood = "Food's getting thin at our place.", fed = "We ate tonight. Don't take that for granted.",
    hurt = "{n} of ours are laid up hurt.", dead = "We buried {name}. Say their name with me. {name}.", boss = "{name} runs things here now.",
    walls = "We've been working on the walls.", fight = "Rough day. {text}." }
VO.NEWS = { "Word on the air: {text}", "Heard tonight: {text}", "Here's what's going around: {text}" }
VO.YOU = { [1] = { "And to {name}, wherever you are: thank you. People are talking about you.", "Somebody out there they call {name}. Keep doing what you're doing." },
    [-1] = { "And {name}, if you're listening: we know what you did.", "There's someone they call {name}. If you see them, you run." } }
VO.HINT = { "Lights are out over {town} again tonight.", "Folks here call this place {place}.", "Same spot every night, the old set by the window, not far from {town}." }

-- the template show: { lines }, and the facts it used (for the AI)
function VO.compose(v, b, h)
    local name = first(nameOf(v.uid))
    local style = VO.INTRO[v.style] and v.style or "dj"
    local out, said = {}, {}
    local function say(t) if t and t ~= "" then out[#out + 1] = name .. ": " .. t end end
    say(fill(pick(VO.INTRO[style]), { name = name }))
    -- their day + their people (real facts)
    local facts = RB.facts(b, h)
    for i = 1, math.min(2, #facts) do
        local f = facts[i]
        local t = VO.DAY[f.k]
        if t then say(fill(t, f)); said[#said + 1] = f.k end
    end
    for i = #(b.events or {}), math.max(1, #(b.events or {}) - 4), -1 do
        local e = b.events[i]
        if type(e) == "table" and (e.k == "work" or e.k == "joined") and h - (tonumber(e.h) or -1e9) < 48 then say(e.t .. "."); break end
    end
    -- the world's news
    if fn(M, "newsPick") then
        local ok, ev = pcall(M.newsPick)
        local e = ok and type(ev) == "table" and ev[#ev] or nil
        if type(e) == "table" and type(e.x) == "string" and e.x ~= "" then say(fill(pick(VO.NEWS), { text = e.x })) end
    end
    -- you
    if type(b.newsNames) == "table" and type(ALifeNewsName) == "table" and fn(ALifeNewsName, "store") then
        local st = ALifeNewsName.store()
        local keys = {}
        for pk, n in pairs(b.newsNames) do if st[pk] and st[pk].name == n then keys[#keys + 1] = pk end end
        table.sort(keys)
        if #keys > 0 then
            local e = st[keys[roll(#keys) + 1]]
            say(fill(pick(VO.YOU[(e.sign or 0) < 0 and -1 or 1]), { name = e.name }))
        end
    end
    -- a hint (in order: the town, what they call the place, where the set sits)
    if roll(100) < RB.num("radioVoiceHint") then
        local town = fn(M, "townAt") and M.townAt(b.x, b.y) or nil
        local i = math.min(#VO.HINT, (tonumber(v.hints) or 0) + 1)
        if town ~= nil or i == 2 then
            say(fill(VO.HINT[i], { town = town or "here", place = tostring(b.name or "home") }))
            v.hints = i
            VO.stats.hints = VO.stats.hints + 1
        end
    end
    say(fill(pick(VO.OUTRO[style]), { name = name }))
    return out, facts
end
function VO.show(v, b, radio, h)
    local lines, facts = VO.compose(v, b, h)
    local q = { f = v.f, x = radio.x, y = radio.y, range = radio.r, band = b.id }
    local ai = ALifeChatAI
    if RB.flag("radioBandAI") and type(ai) == "table" and fn(ai, "alive") and ai.alive() and fn(ai, "request") then
        local name = first(nameOf(v.uid))
        local said = {}
        for _, f in ipairs(facts or {}) do said[#said + 1] = f.k .. (f.name and (" " .. f.name) or "") .. (f.text and (": " .. f.text) or "") end
        local fields = { "mode=radio", "group=" .. ai.clean(tostring(b.name or "survivors"), 60), "squad=" .. ai.clean(name, 40),
            "members=" .. tostring(b.crewN or 0), "task=" .. ai.clean("hosting a nightly radio show, as a " .. tostring(v.style) .. ", talking to whoever listens", 90),
            "needs=" .. ai.clean(fn(M, "nbFoodWord") and M.nbFoodWord(b) or "", 60), "morale=" .. tostring((tonumber(b.morale) or 50) / 100),
            "heard=" .. ai.clean(table.concat(said, " | "), 600), "day=" .. tostring(math.floor(h / 24) + 1) }
        local sent = ai.request(fields, function(got)
            local out = {}
            for _, l in ipairs(got or {}) do local t = string.match(l, "^line=(.*)$"); if t and t ~= "" then out[#out + 1] = name .. ": " .. t end end
            if #out > 0 then
                VO.stats.ai = VO.stats.ai + 1
                table.insert(out, 1, lines[1]); out[#out + 1] = lines[#lines] -- the show's own open and close
                RB.enqueue(q, out)
            else RB.enqueue(q, lines) end
        end, 12000, 7)
        if sent then return true end
    end
    RB.enqueue(q, lines)
    return true
end

-- every 10 minutes: pick, air at the hour, successors, endings
function VO.tick()
    if not VO.on() then return end
    local h = hours()
    local day = math.floor(h / 24)
    local hod = hourOfDay()
    for _, v in ipairs(VO.list()) do
        local b = fn(M, "nbOf") and M.nbOf(v.band) or nil
        if b == nil or b.status ~= "active" or not HM.hasHam(b) then
            -- the set is lost: no show tonight; it ends for good when the group is gone
            if b == nil or b.status ~= "active" then v.ended = true; v.endH = h; VO.stats.ended = VO.stats.ended + 1 end
        elseif dead(v.uid) then
            v.silentSince = v.silentSince or day
            if day - v.silentSince >= RB.num("radioVoiceGapDays") then
                local crew = crewOf(b)
                if #crew > 0 then
                    local r = crew[hash(tostring(v.id) .. "#heir" .. day) % #crew + 1]
                    v.prev = v.uid
                    v.uid, v.style, v.silentSince, v.hints = tostring(r.uid), VO.styleOf(r.uid), nil, 0
                    VO.stats.successors = VO.stats.successors + 1
                    log(nameOf(v.uid) .. " took up the set (" .. v.style .. ")")
                end
            end
        elseif hod == math.floor(RB.num("radioVoiceHour")) and v.lastDay ~= day then
            v.lastDay = day
            v.shows = (tonumber(v.shows) or 0) + 1
            VO.stats.shows = VO.stats.shows + 1
            VO.show(v, b, HM.ham(b), h)
        end
        if dead(v.uid) and hod == math.floor(RB.num("radioVoiceHour")) and v.lastSilent ~= day then v.lastSilent = day; VO.stats.silent = VO.stats.silent + 1 end
    end
    if #VO.list() < math.floor(RB.num("radioVoiceCount")) then VO.pick() end
end

if type(Events) == "table" then
    if Events.EveryTenMinutes then ALifeHealth.add(Events.EveryTenMinutes, "ALifeRadioVoice", function() local ok, e = pcall(VO.tick); if not ok then log("tick failed: " .. tostring(e)) end end) end
    if Events.OnGameStart then Events.OnGameStart.Add(function() RB.installRows(); log("ready v" .. tostring(VO.VERSION) .. ": The Voice " .. (VO.on() and "on" or "off") .. " (" .. #VO.list() .. " on air)") end) end
end
return VO
