-- A-Life NPC Overhaul pre-1.0 (fancy UI U12, docs/PLAN-UI-FANCY.md): THE FIGHT STRIP's data.
-- One flat row per player, built where the world runs (server in MP), read by the client strip through ALifeRemote:
--   zb / zout / zage : your companions against the dead (ALifeZedOdds.fightFor): holding / pressed / losing / breaking,
--                      who broke away, ms since the last threat.
--   pb / pwho        : a people fight at your place or with you (ALifeBrain.fightFor): standoff / even / winning /
--                      losing, and the other side's group name.
-- Words only, nothing new is worked out here.
require "ALifeNPCOverhaul/AA_Side"
require "ALifeNPCOverhaul/ALifeRemote"
ALifeFightStrip = ALifeFightStrip or {}
local FS = ALifeFightStrip
local function fn(t, k) return type(t) == "table" and type(t[k]) == "function" end

function FS.build(player)
    local out = { zb = "", zout = "", zage = 0, pb = "", pwho = "" }
    if player == nil then return out end
    local Z = ALifeZedOdds
    if fn(Z, "fightFor") then
        local ok, r = pcall(Z.fightFor, player)
        if ok and type(r) == "table" and r.band then out.zb, out.zout, out.zage = tostring(r.band), tostring(r.out or ""), tonumber(r.age) or 0 end
    end
    local BR = ALifeBrain
    if fn(BR, "fightFor") then
        local ok, r = pcall(BR.fightFor, player)
        if ok and type(r) == "table" and r.band then out.pb, out.pwho = tostring(r.band), tostring(r.who or "") end
    end
    return out
end
if fn(ALifeRemote, "view") then ALifeRemote.view("fxFight", FS.build, { zb = "", zout = "", zage = 0, pb = "", pwho = "" }) end
return FS
