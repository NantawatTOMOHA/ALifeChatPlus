-- A-Life NPC Overhaul pre-1.0: THE RADIO UPDATE - THE FIRST CALL (docs/PLAN-RADIO.md).
-- A new life, the first hours: the first time you have a radio on, the nearest real group with a working radio whose
-- range reaches you gets on the air - on its own frequency and, sweeping the channels the way people do when they're
-- looking for anyone, on the one you're tuned to. Their real name, their real place, their real state, their tone.
-- Closed groups don't call out. Nobody in range: no call, ever (it's never faked); you can still find them later.
-- The client says once "my radio is on, on this frequency" ("radioFirstCall"); the server checks the window
-- (radioFirstCallH game hours of this character's life) and picks the group. Once per character life (per player).
require "ALifeNPCOverhaul/AA_Side"
require "ALifeNPCOverhaul/ALifeCmd"
require "ALifeLLMTalk/ALifeLLMTalk_Main"
require "ALifeNPCOverhaul/ALifeRadioBands"
local M = ALifeLLMTalk
local RB = ALifeRadioBands
if type(M) ~= "table" or type(RB) ~= "table" then return end
ALifeRadioFirstCall = ALifeRadioFirstCall or {}
local FC = ALifeRadioFirstCall
FC.VERSION = ALifeSide.MOD_VERSION
FC.TAG = "[ALifeRadioFirstCall]"
FC.stats = FC.stats or { asked = 0, called = 0, noneInRange = 0, late = 0 }

local function fn(t, k) return type(t) == "table" and type(t[k]) == "function" end
local function hours() local h = 0; pcall(function() h = getGameTime():getWorldAgeHours() end); return tonumber(h) or 0 end
local function roll(n) if type(ZombRand) == "function" then return ZombRand(n) end return math.random(n) - 1 end
local function pick(l) return l[roll(#l) + 1] end
local function first(name) name = tostring(name or ""); return string.match(name, "^(%S+)") or name end
local function log(m) print(FC.TAG .. " " .. tostring(m)) end

RB.addDefaults({
    radioFirstCall = true,      -- a real group in range calls out in your first hours, the first time your radio is on
    radioFirstCallH = 3,        -- game hours of a new life the first call can happen in
}, {
    { "radioFirstCall", "Radio: the first call (a real group in range calls out in your first hours; never faked)" },
    { "radioFirstCallH", "Radio: game hours of a new life the first call can come in", { 1, 3, 6, 12 } },
})
function FC.on() return RB.flag("radioFirstCall") and RB.on() end

function FC.keyOf(player)
    if ALifeSide.mpServer() and player ~= nil then return tostring(ALifeSide.keyOf(player)) end
    return "local"
end
function FC.store()
    local s = fn(M, "bucket") and M.bucket("radioFirstCall") or nil
    if type(s) ~= "table" then FC._mem = FC._mem or {}; s = FC._mem end
    return s
end
local function lifeHours(player) local h = nil; pcall(function() h = player:getHoursSurvived() end); return tonumber(h) end
-- one life = the hours survived reset: key the record by the start of this life (world age - hours survived)
local function lifeId(player) local hs = lifeHours(player) or 0; return tostring(math.floor((hours() - hs) * 10 + 0.5)) end

FC.OPEN = {
    open = { "Anyone out there? This is {band}, near {place}. If you can hear this, you're not alone.", "Hello? Anybody? {band} here, we're near {place}. We're friendly." },
    wary = { "This is {band}, near {place}. Anyone alive out there, say who you are.", "{band}, near {place}. Calling anyone on this channel." },
    raiders = { "Anybody out there? We've got food near {place}. Come on by, we don't bite.", "Hey, anyone alive? We're near {place}. Plenty of room." },
    faithful = { "If anyone hears this, God bless you. {band} keeps the light on near {place}.", "This is {band}, near {place}. You're welcome here, whoever you are." },
    traders = { "{band} near {place}, calling anyone. We trade fair, come find us.", "Anybody out there? {band} here, near {place}. Got goods, want goods." },
}
FC.CLOSE = { "We'll keep listening.", "Same channel, every night.", "Over." }

-- the group that calls: nearest with a working radio reaching (x, y); closed groups never call out
function FC.caller(x, y)
    local best, bd = nil, nil
    for _, b in ipairs(fn(M, "nbActive") and M.nbActive() or {}) do
        if RB.eligible(b) and RB.creed(b) ~= "closed" then
            local radio = RB.radioOf(b)
            if radio ~= nil then
                local d2 = (radio.x - x) ^ 2 + (radio.y - y) ^ 2
                if d2 < radio.r ^ 2 and (bd == nil or d2 < bd) then best, bd = { b = b, radio = radio }, d2 end
            end
        end
    end
    return best
end
function FC.lines(b, h, speaker)
    local creed = RB.creed(b)
    local place = (fn(M, "townAt") and M.townAt(b.x, b.y)) or "here"
    local who = first(speaker or b.leaderName or "Someone")
    local pool = FC.OPEN[creed] or FC.OPEN.wary
    local out = { who .. ": " .. string.gsub(string.gsub(pick(pool), "{band}", tostring(b.name or "us")), "{place}", place) }
    local rest = RB.compose(b, h, speaker)
    for i = 2, #rest - 1 do out[#out + 1] = rest[i] end -- their news (the opener and sign-off are the first call's own)
    out[#out + 1] = who .. ": " .. pick(FC.CLOSE)
    return out
end
-- server: the player's radio is on, on freq f
function FC.ask(player, f)
    FC.stats.asked = FC.stats.asked + 1
    if not FC.on() or player == nil then return false, "off" end
    local st = FC.store()
    local key = FC.keyOf(player) .. "#" .. lifeId(player)
    if st[key] ~= nil then return false, "done" end
    local hs = lifeHours(player)
    if hs ~= nil and hs > RB.num("radioFirstCallH") then st[key] = "late"; FC.stats.late = FC.stats.late + 1; return false, "late" end
    local x, y = nil, nil
    pcall(function() x, y = player:getX(), player:getY() end)
    if x == nil then return false, "nowhere" end
    local c = FC.caller(x, y)
    if c == nil then FC.stats.noneInRange = FC.stats.noneInRange + 1; return false, "none" end -- try again later in the window
    local b, radio = c.b, c.radio
    local freq = RB.freqOf(b, radio)
    if freq == nil then return false, "nofreq" end
    local speaker = nil
    if radio.who and fn(ALifeWalkie, "record") and fn(ALifeWalkie, "nameOf") then local r = ALifeWalkie.record(radio.who); if r then speaker = ALifeWalkie.nameOf(r) end end
    local h = hours()
    local lines = FC.lines(b, h, speaker)
    local q = { f = freq, x = radio.x, y = radio.y, range = radio.r, band = b.id }
    RB.enqueue(q, lines, true)
    f = tonumber(f)
    if f ~= nil and math.floor(f) ~= freq and f >= radio.lo and f <= radio.hi then
        RB.enqueue({ f = math.floor(f), x = radio.x, y = radio.y, range = radio.r, band = b.id }, lines, true)
    end
    b.radio.lastH = h
    st[key] = b.id
    FC.stats.called = FC.stats.called + 1
    log(tostring(b.name) .. " made the first call to " .. FC.keyOf(player))
    return true, b.id
end
if fn(ALifeCmd, "onServer") then
    ALifeCmd.onServer("radioFirstCall", function(player, a) if type(a) == "table" then pcall(FC.ask, player, a.f) end end)
end

-- client: a radio on (two-way or a plain receiver in your hands / next to you) -> tell the server once per window
function FC.myChannel(player)
    local K = ALifeTalkWalkie
    if type(K) == "table" and fn(K, "myRadio") then
        local ok, r = pcall(K.myRadio, player)
        if ok and type(r) == "table" and r.on and (tonumber(r.p) or 0) > 0 then return tonumber(r.c) end
    end
    local ch = nil
    for _, getter in ipairs({ "getPrimaryHandItem", "getSecondaryHandItem" }) do
        pcall(function()
            local it = player[getter](player)
            local dd = it and it.getDeviceData and it:getDeviceData() or nil
            if dd ~= nil and ch == nil and dd:getIsTurnedOn() and not dd:getIsTelevision() and (not dd:getIsBatteryPowered() or dd:getPower() > 0) then ch = dd:getChannel() end
        end)
    end
    return ch
end
FC.sentLife = FC.sentLife or {}
function FC.clientTick()
    if not FC.on() then return end
    local player = ALifeSide.localPlayer()
    if player == nil then return end
    local hs = lifeHours(player)
    if hs == nil or hs > RB.num("radioFirstCallH") then return end
    local life = lifeId(player)
    local tries = FC.sentLife[life] or 0
    if tries >= 6 then return end -- the server answers "none in range" quietly; stop asking after a few tries
    local ch = FC.myChannel(player)
    if ch == nil then return end
    FC.sentLife[life] = tries + 1
    ALifeCmd.send(player, "radioFirstCall", { f = ch })
end
if ALifeSide.ui() and type(Events) == "table" and Events.EveryTenMinutes ~= nil then
    Events.EveryTenMinutes.Add(function() pcall(FC.clientTick) end)
end
if type(Events) == "table" and Events.OnGameStart then
    Events.OnGameStart.Add(function() RB.installRows(); log("ready v" .. tostring(FC.VERSION) .. ": first call " .. (FC.on() and "on" or "off")) end)
end
return FC
