-- A-Life NPC Overhaul pre-1.0: NPC VOICES - the speech bubble lasts as long as the voice (docs/PLAN-VOICE.md).
-- A-Life times a bubble by its text (Layout.holdMs: 600 ms + 60 ms a letter, 2.2 to 7 s). A spoken line has its own
-- length. The bridge (alifetalk_tts.py) pushes "spoke" = uid || start ms || length ms the moment both are known
-- (about 0.2 s after the line). Here: that NPC's bubble ends voiceBubbleLingerMs after the voice stops, never shorter
-- than voiceBubbleMinMs (time to read); multi-page bubbles turn pages along with the voice.
-- Client only (bubbles are drawn here; the voice plays on this PC). Reads Zomboid\Lua\alifetalk_push.txt itself, fast,
-- only while NPC voices are on - its own place in the file, so the slower persona reader is untouched.
require "ALifeNPCOverhaul/AA_Side"
local Events, ALifeHealth = ALifeSide.hooks("ui", "ALifeVoiceBubble") -- pre-1.0 MP: one side switch
require "ALifeLLMTalk/ALifeLLMTalk_Main"
local M = ALifeLLMTalk
ALifeVoiceBubble = ALifeVoiceBubble or {}
local V = ALifeVoiceBubble
V.VERSION = ALifeSide.MOD_VERSION
V.spoke = V.spoke or {}    -- uid -> { start, ms, at }
V.seq = V.seq or 0
V.metrics = V.metrics or { pushes = 0, fitted = 0 }
V.DEFAULTS = {
    voiceBubbleFit = true,      -- bubble time follows the voice
    voiceBubbleLingerMs = 1200, -- the bubble stays this long after the voice stops
    voiceBubbleMinMs = 2200,    -- never shorter than this (time to read it)
    voicePushPollMs = 400,      -- how often the voice news is read while NPC voices are on
    voiceBubbleWaitHd = true,   -- HD voices: a reply bubble shows when the voice starts (not before it)
    voiceBubbleWaitHdMaxMs = 1500, -- ...but never waits longer than this (voice slow, far away or off)
}
local function fn(t, k) return type(t) == "table" and type(t[k]) == "function" end
local function nowMs() local ok, v = pcall(getTimestampMs); return ok and type(v) == "number" and v or 0 end
function V.setting(k)
    local v = nil
    if type(M) == "table" and type(M.settings) == "table" then v = M.settings[k] end
    if v == nil then v = V.DEFAULTS[k] end
    return v
end
if type(M) == "table" and type(M.settings) == "table" then
    M.fileKeys = M.fileKeys or {}
    for k, v in pairs(V.DEFAULTS) do
        if M.settings[k] == nil then M.settings[k] = v end
        local have = false
        for _, x in ipairs(M.fileKeys) do if x == k then have = true end end
        if not have then M.fileKeys[#M.fileKeys + 1] = k end
    end
end

-- one bubble entry (A-Life's: startMs, endMs, totalMs, pageMs[], pageCount) -> fitted to the voice
function V.fit(e, s)
    if type(e) ~= "table" or type(s) ~= "table" or tonumber(e.startMs) == nil or tonumber(e.totalMs) == nil then return false end
    local want = (s.start - e.startMs) + s.ms + (tonumber(V.setting("voiceBubbleLingerMs")) or 1200)
    want = math.max(want, tonumber(V.setting("voiceBubbleMinMs")) or 2200)
    want = math.min(want, 60000)
    if math.abs(want - e.totalMs) < 50 then return false end
    if type(e.pageMs) == "table" and e.totalMs > 0 then
        local k = want / e.totalMs
        for i = 1, (e.pageCount or #e.pageMs) do if tonumber(e.pageMs[i]) then e.pageMs[i] = e.pageMs[i] * k end end
    end
    e.totalMs = want
    e.endMs = e.startMs + want
    V.metrics.fitted = V.metrics.fitted + 1
    return true
end
-- every live bubble of this NPC that belongs to this line (started within 10 s of the voice)
function V.fitAll(uid)
    local s = V.spoke[uid]
    local B = type(ProjectALife) == "table" and ProjectALife.SpeechBubbles or nil
    if s == nil or type(B) ~= "table" or type(B.layers) ~= "table" then return 0 end
    local n = 0
    for _, layer in pairs(B.layers) do
        if type(layer) == "table" and type(layer.entries) == "table" then
            for i = 1, (tonumber(layer.count) or 0) do
                local e = layer.entries[i]
                if type(e) == "table" and tostring(e.uid) == uid and math.abs((tonumber(e.startMs) or 0) - s.start) < 10000 then
                    if V.fit(e, s) then n = n + 1 end
                end
            end
        end
    end
    return n
end
-- HD voices (PLAN-VOICE-HD H6): a reply bubble waits for its voice. A-Life draws nothing while now < startMs
-- (Layout.fade returns 0), so the bubble is built as usual and its start moved to when the voice starts.
V.held = V.held or {} -- uid -> entry waiting for its voice
function V.hold(e, now)
    if type(e) ~= "table" or tonumber(e.startMs) == nil or tonumber(e.endMs) == nil then return false end
    if V.setting("voiceBubbleWaitHd") == false or not V.hdOn then return false end
    if e.kind ~= "directed" then return false end -- only lines aimed at the player get the HD voice right away
    local wait = tonumber(V.setting("voiceBubbleWaitHdMaxMs")) or 1500
    e.startMs, e.endMs = e.startMs + wait, e.endMs + wait
    e.heldAt = now
    V.held[tostring(e.uid)] = e
    return true
end
function V.release(uid, start)
    local e = V.held[uid]
    if e == nil then return false end
    V.held[uid] = nil
    local wait = tonumber(V.setting("voiceBubbleWaitHdMaxMs")) or 1500
    if nowMs() - (e.heldAt or 0) > wait + 2000 then return false end -- that bubble already showed on its own
    local d = tonumber(start) - e.startMs
    if math.abs(d) > 20000 then return false end
    e.startMs, e.endMs = e.startMs + d, e.endMs + d
    return true
end
-- a bubble made AFTER the voice news came in (slow reply poll): fit it as it's built
function V.wrapBuild()
    local B = type(ProjectALife) == "table" and ProjectALife.SpeechBubbles or nil
    if not fn(B, "build") or B.build == V._wrapped then return false end
    local orig = B.build
    V._wrapped = function(...)
        local e = orig(...)
        if type(e) == "table" and V.setting("voiceBubbleFit") ~= false then
            local s = V.spoke[tostring(e.uid)]
            if s and nowMs() - s.at < 8000 then pcall(V.fit, e, s)
            else pcall(V.hold, e, nowMs()) end -- no voice yet: HD waits for it
        end
        return e
    end
    B.build = V._wrapped
    return true
end
-- "seq|spoke|uid|start||ms" lines
function V.onPush(uid, rest)
    local st, ms = string.match(tostring(rest or ""), "^(%d+)||(%d+)")
    st, ms = tonumber(st), tonumber(ms)
    if uid == nil or uid == "" or st == nil or ms == nil then return false end
    if math.abs(nowMs() - st) > 30000 then return false end -- an old line from an earlier session
    V.spoke[uid] = { start = st, ms = ms, at = nowMs() }
    V.metrics.pushes = V.metrics.pushes + 1
    V.release(uid, st) -- a held bubble shows now, with its voice
    if V.setting("voiceBubbleFit") ~= false then V.fitAll(uid) end
    return true
end
function V.read()
    if type(getFileReader) ~= "function" then return end
    local ok, r = pcall(getFileReader, "alifetalk_push.txt", false)
    if not ok or r == nil then return end
    pcall(function()
        local line = r:readLine()
        while line ~= nil do
            local seq, kind, uid, rest = string.match(tostring(line), "^(%d+)|([%w_]+)|([^|]*)|(.*)$")
            seq = tonumber(seq)
            if seq and kind == "spoke" and seq > V.seq then V.seq = seq; V.onPush(uid, rest) end
            line = r:readLine()
        end
    end)
    pcall(function() r:close() end)
end
-- NPC voices on? (helper status: npc_voice=on). Checked every few seconds, not every poll.
V.onAt, V.on = 0, false
function V.voiceOn(now)
    if now - V.onAt < 5000 then return V.on end
    V.onAt = now
    V.on = false
    pcall(function()
        local r = getFileReader("alifeai_status.txt", false)
        if r == nil then return end
        local line = r:readLine()
        V.hdOn = false
        while line ~= nil do
            if tostring(line) == "npc_voice=on" then V.on = true end
            if tostring(line) == "hd_voice=on" then V.hdOn = true end
            line = r:readLine()
        end
        r:close()
    end)
    return V.on
end
V.lastAt = 0
function V.tick()
    local now = nowMs()
    if now - V.lastAt < (tonumber(V.setting("voicePushPollMs")) or 400) then return end
    V.lastAt = now
    if not V.voiceOn(now) then return end
    V.wrapBuild()
    V.read()
end
if type(Events) == "table" and Events.OnTick then ALifeHealth.add(Events.OnTick, "ALifeVoiceBubble", function() pcall(V.tick) end) end
print("[ALifeVoiceBubble] ready " .. tostring(V.VERSION) .. ": speech bubbles last as long as the NPC's voice")
