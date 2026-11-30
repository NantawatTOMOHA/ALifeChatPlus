-- A-Life NPC Overhaul pre-1.0: THE RADIO UPDATE - THE RADIO NOTEBOOK (docs/PLAN-RADIO.md).
--   * Frequencies you found: when your set actually receives a group's line (the engine's OnDeviceText on the client,
--     our guid on R1 lines), it goes in your notebook: the frequency, who (only once they've said their name on air),
--     when you last heard them, the last thing you caught.
--   * Auto-notes from what you learned: their tone once you've heard them a few times ("raiders", "traders", "keep to
--     themselves"...), "lie a lot" once your camp caught them lying (Brain 2 lies, your camp record). A group that says
--     its name on air becomes known to you "(radio)" on the Places page.
--   * Your own line per frequency (Radio tab: "Note this frequency": the one your radio is on).
--   * Dead air is never announced: "last heard" just gets older.
-- Shown on the Radio tab (no new window). MP: the client reports what its set heard ("radioHeard"), the server keeps
-- one notebook per player (username) and checks the group really talks on that frequency.
require "ALifeNPCOverhaul/AA_Side"
require "ALifeNPCOverhaul/ALifeCmd"
require "ALifeNPCOverhaul/ALifeRemote"
require "ALifeLLMTalk/ALifeLLMTalk_Main"
require "ALifeNPCOverhaul/ALifeRadioBands"
local M = ALifeLLMTalk
local RB = ALifeRadioBands
if type(M) ~= "table" or type(RB) ~= "table" then return end
ALifeRadioNotebook = ALifeRadioNotebook or {}
local NB = ALifeRadioNotebook
NB.VERSION = ALifeSide.MOD_VERSION
NB.TAG = "[ALifeRadioNotebook]"
NB.stats = NB.stats or { heard = 0, refused = 0, named = 0, notes = 0 }
NB.lastSent = NB.lastSent or {}
NB.signal = NB.signal or {}       -- client: freq -> { r, d, at, band } of the last line your set caught

local function fn(t, k) return type(t) == "table" and type(t[k]) == "function" end
local function hours() local h = 0; pcall(function() h = getGameTime():getWorldAgeHours() end); return tonumber(h) or 0 end
local function nowMs() local n = 0; pcall(function() n = getTimestampMs() end); return tonumber(n) or 0 end
local function log(m) print(NB.TAG .. " " .. tostring(m)) end

RB.addDefaults({
    radioNotebook = true,       -- the Radio tab keeps the frequencies you've found
    radioNotebookTone = 3,      -- times you hear a group before their tone goes in your notes
}, {
    { "radioNotebook", "Radio: the Radio tab keeps a notebook of the frequencies you've found" },
    { "radioNotebookTone", "Radio: times you hear a group before you note what they're like", { 1, 3, 5 } },
})
function NB.on() return RB.flag("radioNotebook") end

function NB.keyOf(player)
    if ALifeSide.mpServer() and player ~= nil then return tostring(ALifeSide.keyOf(player)) end
    return "local"
end
function NB.store(pk)
    local s = fn(M, "bucket") and M.bucket("radioNotebook") or nil
    if type(s) ~= "table" then NB._mem = NB._mem or {}; s = NB._mem end
    if pk == nil then return s end
    s[pk] = type(s[pk]) == "table" and s[pk] or {}
    return s[pk]
end
local function core(name) return string.lower((string.gsub(tostring(name or ""), "^the ", ""))) end
local function clip(t, n) t = tostring(t or ""); if #t > n then t = string.sub(t, 1, n) end return t end

-- server: the player's set heard a line from group `band` on `f`
function NB.heard(player, band, f, text)
    if not NB.on() then return false end
    f = tonumber(f)
    local b = fn(M, "nbOf") and M.nbOf(tostring(band)) or nil
    if b == nil or f == nil or type(b.radio) ~= "table" or tonumber(b.radio.f) ~= f then NB.stats.refused = NB.stats.refused + 1; return false end
    local book = NB.store(NB.keyOf(player))
    local key = tostring(math.floor(f))
    local e = type(book[key]) == "table" and book[key] or { f = math.floor(f), n = 0 }
    if e.band ~= nil and e.band ~= b.id then e.named, e.n = nil, 0 end -- someone else on this frequency now
    e.band, e.h, e.n = b.id, hours(), (tonumber(e.n) or 0) + 1
    text = clip(text, 160)
    if text ~= "" and text ~= "<distant gunfire>" then e.said = text end
    local c = core(b.name)
    if not e.named and #c >= 4 and string.find(string.lower(text), c, 1, true) then
        e.named = true
        NB.stats.named = NB.stats.named + 1
        if b.known == nil then
            b.known = "radio"
            if fn(M, "nbEvent") then pcall(M.nbEvent, b, "You heard them on the radio", "heard") end
        end
    end
    book[key] = e
    NB.stats.heard = NB.stats.heard + 1
    return true
end
-- server: your own line on a frequency (empty = delete)
function NB.note(player, f, text)
    f = tonumber(f)
    if f == nil then return false end
    local book = NB.store(NB.keyOf(player))
    local key = tostring(math.floor(f))
    text = clip(string.gsub(tostring(text or ""), "[\r\n]+", " "), 120)
    local e = type(book[key]) == "table" and book[key] or nil
    if string.gsub(text, "%s", "") == "" then
        if e then e.note = nil; if e.band == nil then book[key] = nil end end
        return true
    end
    e = e or { f = math.floor(f), n = 0 }
    e.note = text
    book[key] = e
    NB.stats.notes = NB.stats.notes + 1
    return true
end

-- what you've learned about them (words)
NB.TONE = { raiders = "raiders", traders = "traders", faithful = "religious", open = "friendly", closed = "keep to themselves" }
function NB.autoNotes(e)
    local out = {}
    local b = e.band and fn(M, "nbOf") and M.nbOf(e.band) or nil
    if b == nil then return "" end
    if (tonumber(e.n) or 0) >= RB.num("radioNotebookTone") then
        local t = NB.TONE[RB.creed(b)]
        if t then out[#out + 1] = t end
    end
    local BR = ALifeBrain
    if type(BR) == "table" and fn(BR, "youRec") then
        local ok, cb = pcall(BR.youRec)
        local liars = ok and type(cb) == "table" and type(cb.brain) == "table" and cb.brain.liars or nil
        if type(liars) == "table" and (tonumber(liars[tostring(b.id)]) or 0) > 0 then out[#out + 1] = "lie a lot" end
    end
    return table.concat(out, ", ")
end
local function ago(h)
    if h == nil then return "" end
    local d = hours() - h
    if d < 1 then return "just now" elseif d < 24 then return "today" elseif d < 48 then return "yesterday" end
    return tostring(math.floor(d / 24)) .. " days ago"
end
local function mhz(f) local v = math.floor((tonumber(f) or 0) / 100 + 0.5) / 10; local s = tostring(v); if not string.find(s, ".", 1, true) then s = s .. ".0" end return s end
-- the Radio tab: a flat list of rows { f, mhz, who, last, said, auto, note }, newest first (ALifeCmd: 3 levels deep)
function NB.view(player)
    local book = NB.store(NB.keyOf(player))
    local list = {}
    for _, e in pairs(book) do if type(e) == "table" then list[#list + 1] = e end end
    table.sort(list, function(a, c) return (tonumber(a.h) or -1) > (tonumber(c.h) or -1) end)
    local rows = {}
    for i = 1, math.min(#list, 20) do
        local e = list[i]
        local b = e.named and e.band and fn(M, "nbOf") and M.nbOf(e.band) or nil
        rows[#rows + 1] = { f = e.f, mhz = mhz(e.f), who = b and tostring(b.name) or (e.band and "unknown voices" or ""),
            last = ago(e.h), said = clip(e.said, 160), auto = NB.autoNotes(e), note = clip(e.note, 120) }
    end
    return rows
end
ALifeRemote.view("radioNotebook", NB.view, {})

-- network: client -> server
if fn(ALifeCmd, "onServer") then
    ALifeCmd.onServer("radioHeard", function(player, a)
        if type(a) == "table" then pcall(NB.heard, player, a.band, a.f, a.t) end
    end)
    ALifeCmd.onServer("radioNote", function(player, a)
        if type(a) == "table" then pcall(NB.note, player, a.f, a.t) end
    end)
end

-- client: the set heard one of our lines (vanilla OnDeviceText: guid, codes, x, y, z, line, device)
function NB.onDeviceText(guid, codes, x, y, z, line, device)
    if type(guid) ~= "string" or string.sub(guid, 1, #RB.GUID) ~= RB.GUID then return end
    local rest = string.sub(guid, #RB.GUID + 1)
    local band, range = string.match(rest, "^([^:]+):?(%d*)$")
    if band == nil then return end
    local f, dist = nil, -1
    pcall(function() local dd = device:getDeviceData(); f = dd:getChannel(); dist = dd:getLastRecordedDistance() end)
    if f == nil then return end
    -- signal strength for the radio window's bars: the engine's distance to the sender vs their radio's range
    NB.signal[math.floor(f)] = { r = tonumber(range) or 0, d = tonumber(dist) or -1, at = nowMs(), band = band }
    local text = type(line) == "string" and line or nil
    if text == nil then pcall(function() text = line:getText() end) end -- ChatMessage form (vanilla Radio.AddDeviceText)
    local player = ALifeSide.localPlayer()
    if player == nil then return end
    local k = band .. "#" .. tostring(f)
    local now = nowMs()
    -- every line carries news (who / what they said); a short gap only stops one line counting twice
    if NB.lastSent[k] ~= nil and NB.lastSent[k].t == text and now - NB.lastSent[k].at < 20000 then return end
    NB.lastSent[k] = { t = text, at = now }
    ALifeCmd.send(player, "radioHeard", { band = band, f = f, t = clip(text, 200) })
end
if ALifeSide.ui() and type(Events) == "table" and Events.OnDeviceText ~= nil then
    Events.OnDeviceText.Add(function(...) pcall(NB.onDeviceText, ...) end)
end

if type(Events) == "table" and Events.OnGameStart then
    Events.OnGameStart.Add(function()
        RB.installRows()
        log("ready v" .. tostring(NB.VERSION) .. ": notebook " .. (NB.on() and "on" or "off"))
    end)
end
return NB
