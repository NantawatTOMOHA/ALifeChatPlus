-- A-Life NPC Overhaul pre-1.0: THE RADIO UPDATE - A HAM SET MAKES A COLONY (Joe Nov 28, with The Voice).
-- Groups know a set-up radio is what keeps a settlement in the world:
--   * radio talk needs radios: the brain's "heard it on the radio" (BR.hear with src "radio") only reaches a group that
--     has a working radio, from a group that has one too; calling a friend for help on the radio (BR.askHelp) needs a
--     set at both ends. No radio = deaf to the air (envoys and sight still work).
--   * they want one: a group with no working ham values ham radios at radioHamWant x in trade (ALifeWorth.to), so a
--     trader pays for yours and they hold on to the one they get.
--   * a ham in their stash with power (grid on, or a generator) counts as set up at their place (on paper off-screen).
-- The Voice (ALifeRadioVoice) only comes from a group with a working ham. World side.
require "ALifeNPCOverhaul/AA_Side"
local Events, ALifeHealth = ALifeSide.hooks("world", "ALifeRadioHam")
require "ALifeLLMTalk/ALifeLLMTalk_Main"
require "ALifeNPCOverhaul/ALifeRadioBands"
local M = ALifeLLMTalk
local RB = ALifeRadioBands
if type(M) ~= "table" or type(RB) ~= "table" then return end
ALifeRadioHam = ALifeRadioHam or {}
local HM = ALifeRadioHam
HM.TAG = "[ALifeRadioHam]"
HM.stats = HM.stats or { deaf = 0, noHelp = 0, wanted = 0 }
HM.cache = HM.cache or {} -- band id -> { h, radio = facts | false }

local function fn(t, k) return type(t) == "table" and type(t[k]) == "function" end
local function hours() local h = 0; pcall(function() h = getGameTime():getWorldAgeHours() end); return tonumber(h) or 0 end

RB.addDefaults({
    radioBrainNeedsSet = true,  -- groups only hear (and call friends) on the radio if they have a working radio
    radioHamWant = 3,           -- how much more a group without a working ham values a ham radio in trade (x)
}, {
    { "radioBrainNeedsSet", "Radio: groups only hear radio talk and call friends for help if they have a working radio" },
    { "radioHamWant", "Radio: how much more a group without a ham set values one in trade (x)", { 1, 2, 3, 5 } },
})

-- a group's radio, cached an hour (RB.radioOf reads stash + walkie ledger)
function HM.radio(b)
    if type(b) ~= "table" or b.id == nil then return nil end
    if b.isCamp then return { r = 1e9, kind = "camp" } end -- your camp: your own radios are yours to use
    local h = hours()
    local c = HM.cache[b.id]
    if c ~= nil and h - c.h < 1 then return c.radio or nil end
    local r = RB.radioOf(b)
    HM.cache[b.id] = { h = h, radio = r or false }
    return r
end
-- their working ham set (not just any radio), cached an hour
HM.hamCache = HM.hamCache or {}
function HM.ham(b)
    if type(b) ~= "table" or b.id == nil or b.isCamp then return nil end
    local h = hours()
    local c = HM.hamCache[b.id]
    if c ~= nil and h - c.h < 1 then return c.radio or nil end
    local r = RB.radioOf(b, "ham")
    HM.hamCache[b.id] = { h = h, radio = r or false }
    return r
end
function HM.hasHam(b) return HM.ham(b) ~= nil end

function HM.install()
    local BR = ALifeBrain
    local done = 0
    if type(BR) == "table" and fn(BR, "hear") and not HM._hear then
        HM._hear = true
        local orig = BR.hear
        BR.hear = function(b, id, fields, conf, src, ...)
            if src == "radio" and RB.flag("radioBrainNeedsSet") and RB.on() then
                local from = fn(BR, "home") and BR.home(id) or nil
                if HM.radio(b) == nil or (from ~= nil and HM.radio(from) == nil) then HM.stats.deaf = HM.stats.deaf + 1; return nil end
            end
            return orig(b, id, fields, conf, src, ...)
        end
        done = done + 1
    end
    if type(BR) == "table" and fn(BR, "askHelp") and not HM._help then
        HM._help = true
        local orig = BR.askHelp
        BR.askHelp = function(b, ally, ...)
            if RB.flag("radioBrainNeedsSet") and RB.on() and (HM.radio(b) == nil or HM.radio(ally) == nil) then HM.stats.noHelp = HM.stats.noHelp + 1; return false end
            return orig(b, ally, ...)
        end
        done = done + 1
    end
    local W = ALifeWorth
    if type(W) == "table" and fn(W, "to") and not HM._worth then
        HM._worth = true
        local orig = W.to
        W.to = function(b, fullType, ...)
            local v, kind = orig(b, fullType, ...)
            if type(fullType) == "string" and string.find(fullType, "HamRadio", 1, true) and type(b) == "table" and not b.isCamp and not HM.hasHam(b) then
                HM.stats.wanted = HM.stats.wanted + 1
                v = (tonumber(v) or 0) * math.max(1, RB.num("radioHamWant"))
            end
            return v, kind
        end
        done = done + 1
    end
    return done
end
if type(Events) == "table" and Events.OnGameStart then
    Events.OnGameStart.Add(function()
        RB.installRows()
        local n = HM.install()
        print(HM.TAG .. " ready: " .. tostring(n) .. "/3 hooks (radio talk needs a set, help calls need a set, groups want a ham)")
    end)
end
return HM
