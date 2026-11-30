-- A-Life NPC Overhaul pre-1.0: THE RADIO UPDATE - HEAR IT LIVE (docs/PLAN-RADIO.md).
-- Your people out on a run (a war party, a scout, a caravan) get hit: whoever of them carries a powered walkie keys
-- it - "Contact!", gunfire, a name going down, then how it ended; if the one on the radio dies, it cuts off.
-- Sent like every line of ours: from where they are, on their walkie's channel (your people's channel), with its
-- range (ZomboidRadio.SendTransmission through ALifeRadioBands' queue), so you hear it only if you're tuned to them
-- and in range. Nobody with a walkie: silence.
-- Sources (all real): Brain 2 fights on screen (BR.fightBegin / fightEnd for a run of yours or a road fight on one),
-- off-screen war arrivals of your runs (BR.warArrive), ambushes on your people on the road (BR.ambushSpring).
-- The base under attack keeps its own instant alert (ALifeWalkie). World side.
require "ALifeNPCOverhaul/AA_Side"
local Events, ALifeHealth = ALifeSide.hooks("world", "ALifeRadioLive")
require "ALifeLLMTalk/ALifeLLMTalk_Main"
require "ALifeNPCOverhaul/ALifeRadioBands"
local M = ALifeLLMTalk
local RB = ALifeRadioBands
if type(M) ~= "table" or type(RB) ~= "table" then return end
ALifeRadioLive = ALifeRadioLive or {}
local LV = ALifeRadioLive
LV.TAG = "[ALifeRadioLive]"
LV.stats = LV.stats or { contacts = 0, outcomes = 0, cut = 0, silent = 0 }

local function fn(t, k) return type(t) == "table" and type(t[k]) == "function" end
local function roll(n) if type(ZombRand) == "function" then return ZombRand(n) end return math.random(n) - 1 end
local function pick(l) return l[roll(#l) + 1] end
local function first(name) name = tostring(name or ""); return string.match(name, "^(%S+)") or name end
local function log(m) print(LV.TAG .. " " .. tostring(m)) end

RB.addDefaults({
    radioLive = true,           -- your people's fights out on a run come over the walkie as they happen
}, {
    { "radioLive", "Radio: hear your people's fights out on a run on your walkie (contact, who's down, how it ended)" },
})
function LV.on() return RB.flag("radioLive") and RB.on() end

local W = function() return ALifeWalkie end
local function nameOf(uid) local w = W(); local r = fn(w, "record") and w.record(tostring(uid)) or nil; return (r and fn(w, "nameOf")) and w.nameOf(r) or "Someone" end
local function alive(uid)
    local w = W()
    local r = fn(w, "record") and w.record(tostring(uid)) or nil
    if r == nil or r.lifecycle == "dead" then return false end
    if fn(M, "isFinalDead") then local ok, d = pcall(M.isFinalDead, tostring(uid)); if ok and d == true then return false end end
    return true
end
-- the one on the radio: a live crew member with a powered walkie ({ uid, f, range, x, y }) or nil
function LV.speaker(crew, x, y)
    local w = W()
    if type(w) ~= "table" or not fn(w, "store") then return nil end
    local st = w.store()
    for _, u in ipairs(crew or {}) do
        local uid = tostring(u)
        local row = st.npc[uid]
        if type(row) == "table" and (tonumber(row.p) or 0) > 0 and tonumber(row.c) and alive(uid) then
            local f = RB.typeFacts(row.t)
            local px, py = nil, nil
            if fn(w, "posOf") then px, py = w.posOf(uid) end
            return { uid = uid, f = math.floor(row.c), range = f and f.r or 750, x = px or x, y = py or y }
        end
    end
    return nil
end
local function place(x, y)
    local p = fn(M, "placeName") and x and M.placeName(x, y, 0) or ""
    if p ~= nil and p ~= "" then return p end
    local t = fn(M, "townAt") and x and M.townAt(x, y) or nil
    return t and ("near " .. t) or "out here"
end

LV.CONTACT = { "Contact! Contact! {place}!", "We're hit! {place}! Taking fire!", "Ambush! {place}! Get down!" }
LV.DOWN = { "{dead}'s down! {dead}'s down!", "They got {dead}! Oh God, {dead}...", "Man down - it's {dead}!" }
LV.WON = { "We're clear. We're clear.", "Got 'em. We're okay. Coming home.", "It's over. We held." }
LV.LOST = { "Pulling back! Pulling back!", "Falling back - we can't hold this!", "Too many of them, we're out!" }
LV.ROBBED = { "They took it all. We're coming home.", "Lost the load. We're alive. Coming home." }
LV.CUT = { "They're flanking, they're-", "I'm hit, I'm-", "Behind us! Beh-" }
local function line(sp, t, vars)
    t = string.gsub(t, "{(%w+)}", function(k) return tostring((vars or {})[k] or "") end)
    return first(nameOf(sp.uid)) .. ": " .. t
end
local function send(sp, lines, front)
    return RB.enqueue({ f = sp.f, x = sp.x, y = sp.y, range = sp.range, band = "camp" }, lines, front)
end

-- the fight starts: contact (remembers who was on the radio and who was there)
function LV.contact(key, crew, x, y, sp)
    if not LV.on() then return nil end
    sp = sp or LV.speaker(crew, x, y)
    if sp == nil then LV.stats.silent = LV.stats.silent + 1; return nil end
    LV.open = LV.open or {}
    LV.open[key] = { sp = sp, crew = crew, x = x, y = y }
    send(sp, { line(sp, pick(LV.CONTACT), { place = place(x, y) }), "<gunfire>" }, true)
    LV.stats.contacts = LV.stats.contacts + 1
    return sp
end
-- it ends: who went down, how it ended; the speaker dead = cut off
function LV.outcome(key, how)
    local o = LV.open and LV.open[key] or nil
    if o == nil then return false end
    LV.open[key] = nil
    local sp = o.sp
    if not alive(sp.uid) then
        send(sp, { line(sp, pick(LV.CUT)) })
        LV.stats.cut = LV.stats.cut + 1
        return true
    end
    local out = {}
    for _, u in ipairs(o.crew or {}) do
        if tostring(u) ~= sp.uid and not alive(u) then out[#out + 1] = line(sp, pick(LV.DOWN), { dead = first(nameOf(u)) }) end
    end
    local pool = how == "won" and LV.WON or (how == "robbed" and LV.ROBBED or LV.LOST)
    out[#out + 1] = line(sp, pick(pool))
    send(sp, out)
    LV.stats.outcomes = LV.stats.outcomes + 1
    return true
end

local function copy(t) local o = {}; for i, v in ipairs(t or {}) do o[i] = v end; return o end
local function runOf(id) local t = ALifeTrade; return fn(t, "store") and t.store().runs[id] or nil end
function LV.install()
    local BR = ALifeBrain
    if type(BR) ~= "table" or LV._done then return 0 end
    LV._done = true
    local n = 0
    -- on-screen fights: a run of yours, or a road fight on a run of yours
    if fn(BR, "fightBegin") then
        local orig = BR.fightBegin
        BR.fightBegin = function(run, b, h, ...)
            local r = orig(run, b, h, ...)
            pcall(function()
                if r and type(run) == "table" and type(run.fight) == "table" then
                    local victim = run.victim and runOf(run.victim) or nil
                    if run.from == "you" then LV.contact("fight:" .. tostring(run.id), copy(run.fight.att), run.x1, run.y1)
                    elseif victim and victim.from == "you" then LV.contact("fight:" .. tostring(run.id), copy(run.fight.def), run.x1, run.y1) end
                end
            end)
            return r
        end
        n = n + 1
    end
    if fn(BR, "fightEnd") then
        local orig = BR.fightEnd
        BR.fightEnd = function(run, b, h, how, ...)
            local r = orig(run, b, h, how, ...)
            pcall(function()
                if type(run) == "table" then
                    local ours = run.from == "you"
                    local won = how == "defBroke"
                    if not ours then won = not won end -- a road fight on yours: they "win" when the attackers break
                    LV.outcome("fight:" .. tostring(run.id), won and "won" or "lost")
                end
            end)
            return r
        end
        n = n + 1
    end
    -- off-screen war arrivals of your runs
    if fn(BR, "warArrive") then
        local orig = BR.warArrive
        BR.warArrive = function(run, b, h, ...)
            local mine = type(run) == "table" and type(b) == "table" and b.isCamp and run.target ~= "you" and run.fight == nil and LV.on()
            local key, crew, before, sp = nil, nil, nil, nil
            if mine then
                key, crew, before = "war:" .. tostring(run.id) .. ":" .. tostring(h), copy(run.crew), run.won
                sp = LV.speaker(crew, run.x1, run.y1) -- who keys the mic when it starts (before the outcome is known)
            end
            local r = orig(run, b, h, ...)
            if mine and before == nil and run.won ~= nil and run.fight == nil then -- the first outcome only (not every siege day)
                pcall(function()
                    if LV.contact(key, crew, run.x1, run.y1, sp) then LV.outcome(key, run.won and "won" or "lost") end
                end)
            end
            return r
        end
        n = n + 1
    end
    -- ambushes on your people on the road (off screen: settled at once; on screen: the fight hooks above)
    if fn(BR, "ambushSpring") then
        local orig = BR.ambushSpring
        BR.ambushSpring = function(a, b, run, h, ...)
            local mine = type(run) == "table" and run.from == "you" and LV.on()
            local crew, items, sp = nil, 0, nil
            if mine then crew = copy(run.crew); items = #(run.items or {}); sp = LV.speaker(crew, run.x1 or a.x1, run.y1 or a.y1) end
            local r = orig(a, b, run, h, ...)
            if mine and r == "offscreen" then
                pcall(function()
                    local key = "amb:" .. tostring(run.id) .. ":" .. tostring(h)
                    if LV.contact(key, crew, run.x1 or a.x1, run.y1 or a.y1, sp) then
                        local robbed = items > 0 and #(run.items or {}) == 0
                        LV.outcome(key, robbed and "robbed" or "won")
                    end
                end)
            end
            return r
        end
        n = n + 1
    end
    return n
end
if type(Events) == "table" and Events.OnGameStart then
    Events.OnGameStart.Add(function()
        RB.installRows()
        local n = LV.install()
        log("ready: hear it live " .. (LV.on() and "on" or "off") .. " (" .. tostring(n) .. "/4 hooks)")
    end)
end
return LV
