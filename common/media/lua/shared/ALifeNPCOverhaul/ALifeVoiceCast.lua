-- A-Life NPC Overhaul pre-1.0: NPC VOICES - who sounds like what, picked ONCE and locked (docs/PLAN-VOICE.md).
-- The bridge's Piper model has 904 speakers; ALifeVoiceTags.lua holds the usable ones (tools/voice-tag), each tagged
-- by sex, age band and five sound axes (pitch, rough, lively, bright, pace: percentiles within sex, 0-100).
-- Picking: a target sound from the NPC's sex, age (M.ageOf) and personality (M.traitChart + speech style, our persona
-- data built on A-Life's DialogueRoles), score every voice of that sex + age band, take the best few, uid-hash among
-- them (stable, not samey), small penalty for voices already used (no twins).
-- Locking: the result is saved in our global ModData bucket "voice" (M.store(), the server's in MP; logic runs on the
-- world side = SP or server, where the AI request is built). Saved per engine ("piper" slot): switching engines and
-- back gives the old voice. Tag table / weight / setting changes only affect NPCs that don't have a voice yet.
-- Only C.change (People tab "change voice") or C.reset (admin) overwrite it. Survives death (last words, walkie).
-- HD voices (docs/PLAN-VOICE-HD.md H5): second slot "hd" from ALifeVoiceTagsHD (Chatterbox clones of real readers),
-- same rules (picked once, no twins, change/reset). forRequest sends both: req.voice.id (piper) + req.voice.hd.
require "ALifeNPCOverhaul/AA_Side"
require "ALifeLLMTalk/ALifeLLMTalk_Main"
require "ALifeNPCOverhaul/ALifeVoiceTags"
require "ALifeNPCOverhaul/ALifeVoiceTagsHD"
local M = ALifeLLMTalk
ALifeVoiceCast = ALifeVoiceCast or {}
local C = ALifeVoiceCast
C.VERSION = ALifeSide.MOD_VERSION
C.ENGINE = "piper"
-- engine -> its tag table (read late: a replaced table is seen at once)
C.ENGINES = {
    piper = function() return ALifeVoiceTags end,
    hd = function() return ALifeVoiceTagsHD end,
}
local function eng(e) return e or C.ENGINE end
C.metrics = C.metrics or { picked = 0, reused = 0, changed = 0, standIn = 0 }
-- settings (rule 2: every number is a setting; registered at LOAD time)
C.DEFAULTS = {
    voiceCast = true,       -- pick + lock a voice per NPC (off: the bridge's stand-in voice by sex only)
    voiceAgeYoung = 30,     -- under this age = young voices
    voiceAgeOld = 52,       -- this age and up = old voices
    voicePick = 8,          -- choose among this many best-fitting voices (bigger = more variety, less fit)
    voiceTwinCost = 3000,    -- how hard to avoid a voice another NPC already has
    voiceNear = 4,          -- tiles: full volume this close
    voiceRange = 30,        -- tiles: silent from this far (desktop volume until the Java audio mod)
    voicePitchJitter = 3,   -- +- percent of small per-NPC pitch change
    voiceHdCast = true,     -- also pick + lock an HD voice (Chatterbox) per NPC; off = HD uses the stand-in by sex
    voiceHdLively = 10,     -- HD: +- hundredths of emotion strength from how lively the voice is (0 = same for all)
    voiceHdBandCost = 2500, -- HD: how much a voice from the wrong age band counts against it (vs voiceTwinCost)
}
-- personality -> sound. Each trait (M.traitChart keys, our persona data) pushes the target on the axes, scaled by
-- how strong the trait is. Plain table so a settings file / admin can replace it (ALifeVoiceCast.TRAITS = {...}).
C.TRAITS = {
    mean = { rough = 25, pitch = -8, lively = -5 }, volatile = { rough = 20, lively = 15, pace = 10 },
    brave = { pitch = -10, lively = -10 }, disciplined = { lively = -15, pace = 5, rough = 5 },
    calm = { pace = -15, lively = -10, rough = -10 }, kind = { lively = 15, bright = 10, rough = -15 },
    cheerful = { lively = 25, bright = 15, pitch = 5 }, romantic = { lively = 10, rough = -15, bright = 5 },
    fearful = { pace = 20, pitch = 10, lively = 10 }, paranoid = { pace = 15, lively = 5, bright = -5 },
    gloomy = { lively = -25, pace = -15, bright = -10 }, unhinged = { lively = 25, pace = 15 },
    sarcastic = { lively = -10 }, devout = { pace = -10, lively = 5 }, greedy = { bright = 10, pace = 5 },
    deceitful = { bright = 10, pace = 10, rough = -5 }, loyal = { lively = 0 }, curious = { lively = 10, bright = 5 },
}
C.SPEECH = { -- persona speech style (first word of the style) -> sound
    deadpan = { lively = -25 }, flat = { lively = -25, pace = -5 }, ["dry humor"] = { lively = -15 },
    nervous = { pace = 20, pitch = 8 }, rapid = { pace = 25 }, ["fast-talker"] = { pace = 25, bright = 5 },
    ranting = { lively = 20, rough = 10 }, clipped = { pace = 10, lively = -10 }, whispering = { rough = -5, lively = -10 },
    folksy = { pace = -10, lively = 10 }, preachy = { pace = -5, lively = 10 }, sermon = { pace = -10, lively = 15 },
    giggly = { lively = 25, pitch = 8 }, ["sweet-talker"] = { rough = -15, lively = 10 }, mean = { rough = 15 },
    ["cusses a lot"] = { rough = 15 }, polite = { rough = -10 },
}
local AXES = { "pitch", "rough", "lively", "bright", "pace" }
local SLOT = { pitch = 3, rough = 4, lively = 5, bright = 6, pace = 7 }

local function fn(t, k) return type(t) == "table" and type(t[k]) == "function" end
local function log(m) print("[ALifeVoiceCast] " .. tostring(m)) end
function C.setting(k)
    local v = nil
    if type(M) == "table" and type(M.settings) == "table" then v = M.settings[k] end -- (not a-and-b-or-c: false stays false)
    if v == nil then v = C.DEFAULTS[k] end
    return v
end
function C.registerSettings()
    if type(M) ~= "table" or type(M.settings) ~= "table" then return false end
    M.fileKeys = M.fileKeys or {}
    for k, v in pairs(C.DEFAULTS) do
        if M.settings[k] == nil then M.settings[k] = v end
        local have = false
        for _, x in ipairs(M.fileKeys) do if x == k then have = true end end
        if not have then M.fileKeys[#M.fileKeys + 1] = k end
    end
    return true
end
C.registerSettings()

local function hash(s)
    local h = 5381
    s = tostring(s)
    for i = 1, #s do h = (h * 33 + string.byte(s, i)) % 2147483647 end
    return h
end
local function num(v, d) v = tonumber(v); if v == nil then return d end return v end

-- the bucket of locked voices: uid -> { piper = { id, ls, ns, nw, pitch }, hd = { id, ex }, tried, triedhd }
function C.bucket()
    if type(M) ~= "table" or not fn(M, "store") then C._mem = C._mem or {}; return C._mem end
    local data = M.store()
    data.voice = type(data.voice) == "table" and data.voice or {}
    return data.voice
end
function C.get(uid, e)
    local row = C.bucket()[tostring(uid)]
    local v = type(row) == "table" and row[eng(e)] or nil
    if type(v) == "table" and tonumber(v.id) then return v end
    return nil
end

-- who they are, as numbers: sex, age band, target sound
function C.profile(uid)
    local p = { sex = nil, age = nil, band = "a", target = { pitch = 50, rough = 50, lively = 50, bright = 50, pace = 50 } }
    pcall(function()
        local row = fn(M, "personaOf") and M.personaOf(uid) or nil
        if type(row) == "table" then p.sex = row.sex end
    end)
    pcall(function() if fn(M, "ageOf") then p.age = tonumber(M.ageOf(uid)) end end)
    if p.age then
        if p.age < num(C.setting("voiceAgeYoung"), 30) then p.band = "y"
        elseif p.age >= num(C.setting("voiceAgeOld"), 52) then p.band = "o" end
    end
    local t = p.target
    local function push(d, w)
        if type(d) ~= "table" then return end
        for _, a in ipairs(AXES) do if d[a] then t[a] = t[a] + d[a] * w end end
    end
    pcall(function()
        if not fn(M, "traitChart") then return end
        for _, c in ipairs(M.traitChart(uid, 5) or {}) do push(C.TRAITS[c.key], (tonumber(c.pct) or 0) / 40) end
    end)
    pcall(function()
        local parts = fn(M, "partsOf") and M.partsOf(uid) or nil
        if parts and parts.speech then push(C.SPEECH[parts.speech[1]], 1) end
    end)
    if p.band == "o" then t.pace = t.pace - 10; t.rough = t.rough + 8 end
    if p.band == "y" then t.lively = t.lively + 5 end
    for _, a in ipairs(AXES) do t[a] = math.max(0, math.min(100, t[a])) end
    return p
end

-- how many NPCs already have each voice (no twins)
function C.used(e)
    local u = {}
    e = eng(e)
    for _, row in pairs(C.bucket()) do
        local v = type(row) == "table" and row[e] or nil
        if type(v) == "table" and tonumber(v.id) then u[v.id] = (u[v.id] or 0) + 1 end
    end
    return u
end

-- ranked candidates for a profile: { {id, score}, ... } best first
function C.rank(p, e)
    local f = C.ENGINES[eng(e)]
    local tags = f and f() or ALifeVoiceTags -- unknown engine: the Piper table (old behaviour)
    if type(tags) ~= "table" then return {} end
    local used = C.used(e)
    local twin = num(C.setting("voiceTwinCost"), 400)
    local function collect(bandOk)
        local out = {}
        for id, e in pairs(tags) do
            if (p.sex == nil or e[1] == p.sex) and bandOk(e[2]) then
                local s = 0
                for _, a in ipairs(AXES) do local d = e[SLOT[a]] - p.target[a]; s = s + d * d end
                s = s + (used[id] or 0) * twin
                out[#out + 1] = { id = id, score = s }
            end
        end
        return out
    end
    local out
    if eng(e) == "hd" then
        -- small real set (~20 a sex): a hard age filter leaves too few (twins). Wrong band = a cost instead, so an
        -- unused voice one band off beats a voice someone already has; young <-> old costs double.
        local bc = num(C.setting("voiceHdBandCost"), 2500)
        out = collect(function() return true end)
        for _, r in ipairs(out) do
            local b = tags[r.id][2]
            if b ~= p.band then r.score = r.score + ((b == "a" or p.band == "a") and bc or 2 * bc) end
        end
    else
        out = collect(function(b) return b == p.band end)
        if #out < num(C.setting("voicePick"), 8) then -- small pool: neighbours too (adult is next to both)
            out = collect(function(b) return b == p.band or b == "a" or p.band == "a" end)
        end
    end
    table.sort(out, function(a, b) if a.score == b.score then return a.id < b.id end return a.score < b.score end)
    return out
end

-- a fresh pick (not saved). skip = ids to leave out (change voice)
function C.pick(uid, skip, en)
    en = eng(en)
    local p = C.profile(uid)
    local ranked = C.rank(p, en)
    local pool = {}
    local n = math.max(1, math.floor(num(C.setting("voicePick"), 8)))
    for _, r in ipairs(ranked) do
        if not (skip and skip[r.id]) then pool[#pool + 1] = r.id end
        if #pool >= n then break end
    end
    if #pool == 0 then return nil end
    local id = pool[hash(tostring(uid) .. (en == "piper" and "#voice" or "#voice" .. en)) % #pool + 1]
    if en == "hd" then
        -- Chatterbox: the clone sample IS the voice; per NPC only a small emotion nudge (lively voices a bit more)
        local t = ALifeVoiceTagsHD[id]
        local k = num(C.setting("voiceHdLively"), 10)
        local ex = ((t and t[5] or 50) - 50) / 50 * k / 100
        return { id = id, ex = math.floor(ex * 1000 + 0.5) / 1000 }
    end
    local e = ALifeVoiceTags[id]
    local j = num(C.setting("voicePitchJitter"), 3)
    local pitch = 1 + ((hash(tostring(uid) .. "#pitch") % (2 * j + 1)) - j) / 100
    local lively = e and e[5] or 50
    local ls = 1.0 + (p.target.pace - (e and e[7] or 50)) * -0.002 -- nudge the pace toward who they are
    if p.band == "o" then ls = ls + 0.05 end
    return { id = id, pitch = math.floor(pitch * 1000 + 0.5) / 1000,
        ls = math.floor(math.max(0.85, math.min(1.2, ls)) * 1000 + 0.5) / 1000,
        ns = math.floor((0.55 + lively * 0.0025) * 1000 + 0.5) / 1000,
        nw = math.floor((0.65 + lively * 0.003) * 1000 + 0.5) / 1000 }
end

-- the NPC's voice: the locked one, or pick + lock now (world side only; elsewhere a pick that isn't saved)
function C.ensure(uid, e)
    e = eng(e)
    if uid == nil then return nil end
    if C.setting(e == "hd" and "voiceHdCast" or "voiceCast") == false then return nil end
    uid = tostring(uid)
    local v = C.get(uid, e)
    if v then C.metrics.reused = C.metrics.reused + 1; return v end
    v = C.pick(uid, nil, e)
    if v == nil then return nil end
    if ALifeSide.world() then
        local b = C.bucket()
        b[uid] = type(b[uid]) == "table" and b[uid] or {}
        b[uid][e] = v
        C.metrics.picked = C.metrics.picked + 1
    else
        C.metrics.standIn = C.metrics.standIn + 1
    end
    return v
end
-- People tab "change voice": the next best one that isn't this one (one engine)
function C.changeOne(uid, e)
    e = eng(e)
    uid = tostring(uid)
    local old = C.get(uid, e)
    local skip = {}
    local b = C.bucket()
    local row = type(b[uid]) == "table" and b[uid] or {}
    local tk = e == "piper" and "tried" or "tried" .. e
    for _, id in ipairs(row[tk] or {}) do skip[id] = true end
    if old then skip[old.id] = true end
    local v = C.pick(uid, skip, e)
    if v == nil then row[tk] = nil; v = C.pick(uid, old and { [old.id] = true } or nil, e) end
    if v == nil then return nil end
    row[tk] = row[tk] or {}
    if old then row[tk][#row[tk] + 1] = old.id end
    if #row[tk] > 20 then table.remove(row[tk], 1) end
    row[e] = v
    b[uid] = row
    return v
end
-- "change voice" changes every engine's voice (the player hears whichever engine is on: both must change).
-- Returns the piper pick (old callers), the hd pick second.
function C.change(uid)
    if not ALifeSide.world() then return nil end
    local v = C.changeOne(uid, "piper")
    local h = nil
    if C.setting("voiceHdCast") ~= false then h = C.changeOne(uid, "hd") end
    if v == nil and h == nil then return nil end
    C.metrics.changed = C.metrics.changed + 1
    return v, h
end
function C.reset(uid) if ALifeSide.world() then C.bucket()[tostring(uid)] = nil; return true end return false end

-- volume from distance (tiles): 1 near, 0 at voiceRange
function C.volume(d)
    d = tonumber(d)
    if d == nil then return 1 end
    local near, far = num(C.setting("voiceNear"), 4), num(C.setting("voiceRange"), 30)
    if d <= near then return 1 end
    if d >= far then return 0 end
    return math.floor((1 - (d - near) / (far - near)) * 100 + 0.5) / 100
end
-- what goes in req.voice for the bridge
function C.forRequest(uid, d)
    local v = C.ensure(uid)
    local out = { vol = C.volume(d) }
    if v then out.id, out.ls, out.ns, out.nw, out.pitch = v.id, v.ls, v.ns, v.nw, v.pitch end
    if type(ALifeVoiceTagsHD) == "table" then
        local h = C.ensure(uid, "hd")
        if h then out.hd = { id = h.id, ex = h.ex } end -- plain table (req.voice.hd: depth fits ALifeCmd's limit)
    end
    return out
end
log("ready v" .. C.VERSION .. ": NPC voices picked once and locked (" .. tostring(ALifeVoiceTagsCount) .. " voices, "
    .. tostring(ALifeVoiceTagsHDCount) .. " HD)")
