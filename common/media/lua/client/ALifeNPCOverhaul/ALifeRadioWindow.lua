-- A-Life NPC Overhaul pre-1.0: THE RADIO UPDATE - OUR RADIO WINDOW (docs/PLAN-RADIO.md).
-- One window: vanilla's ISRadioWindow keeps its own modules (power, volume, mic, presets, tuning: player-to-player talk,
-- MP device sync, joypad, other mods' hooks all keep working); ours are appended through its own addModule:
--   * Scanner: the dial with a needle where you're tuned, signal bars (how far the voice is vs their radio's range, from
--     the last line your set caught), static that clears as the signal grows, and a real scan: step the 0.2 MHz grid
--     until the set picks up a signal (DeviceData:setChannel, the same call vanilla's SetChannel action makes).
--   * On this frequency: what your notebook says (who, last heard, your note), your people on this channel, Call / Note.
--     Other modules add lines here (dead man's walkie banner): ALifeRadioWindow.lineHooks.
-- Never our own ISRadioWindow.lua: wrap createChildren (call the original first). Neat Rocco's skin builds through
-- ISRadioWindow.createChildren too, so our modules show there; our light restyle is skipped under it.
-- Setting radioWindow off: vanilla window + Radio tab notebook only.
if ISRadioWindow == nil then pcall(require, "RadioCom/ISRadioWindow") end -- vanilla (loaded before mod client files)
if RWMPanel == nil then pcall(require, "RadioCom/RadioWindowModules/RWMPanel") end
require "ALifeNPCOverhaul/ALifeRadioBands"
require "ALifeNPCOverhaul/ALifeRadioNotebook"
local RB, NB = ALifeRadioBands, ALifeRadioNotebook
if type(RB) ~= "table" or type(ISRadioWindow) ~= "table" or type(RWMPanel) ~= "table" then return end
ALifeRadioWindow = ALifeRadioWindow or {}
local RW = ALifeRadioWindow
RW.TAG = "[ALifeRadioWindow]"
RW.lineHooks = RW.lineHooks or {} -- f(panel) -> { { text, r, g, b } } extra lines in "On this frequency"
RW.buttonHooks = RW.buttonHooks or {} -- f(panel) -> { { label, fn } } extra buttons there

RB.addDefaults({
    radioWindow = true,         -- our scanner + "on this frequency" inside the radio window
    radioScanMs = 300,          -- real milliseconds per scan step
}, {
    { "radioWindow", "Radio: the radio window gets a scanner and what you know about the frequency" },
    { "radioScanMs", "Radio: scan speed (milliseconds per step)", { 150, 300, 600 } },
})
function RW.on() return RB.flag("radioWindow") end

local FONT = UIFont.Small
local FH = getTextManager():getFontHeight(FONT)
local PAD = 10
local GOLD, DIM, POS = { 0.84, 0.70, 0.38 }, { 0.62, 0.62, 0.62 }, { 0.41, 0.66, 0.49 }
local function nowMs() local n = 0; pcall(function() n = getTimestampMs() end); return tonumber(n) or 0 end
local function mhz(f) local v = math.floor((tonumber(f) or 0) / 100 + 0.5) / 10; local s = tostring(v); if not string.find(s, ".", 1, true) then s = s .. ".0" end return s end

-- signal 0..1 on freq f from the last line caught (fades after 20 s)
function RW.signal(f)
    local s = type(NB) == "table" and NB.signal and NB.signal[math.floor(tonumber(f) or 0)] or nil
    if s == nil or nowMs() - (s.at or 0) > 20000 then return 0 end
    if (s.r or 0) <= 0 or (s.d or -1) < 0 then return 0.6 end
    return math.max(0.1, math.min(1, 1 - s.d / s.r))
end
-- static text: the worse the signal, the more noise
local NOISE = { "ksshh", "~", "...", "krrk", "fzzt", "~ ~" }
function RW.staticText(sig, seed)
    if sig >= 0.85 then return "clear" end
    local n = math.floor((1 - sig) * 6) + 1
    local out = {}
    for i = 1, n do out[#out + 1] = NOISE[((seed or 0) + i * 7) % #NOISE + 1] end
    return table.concat(out, " ")
end

----------------------------------------------------------------------------------------------------------------
-- the scanner
----------------------------------------------------------------------------------------------------------------
ALNORWMScanner = RWMPanel:derive("ALNORWMScanner")
function ALNORWMScanner:createChildren()
    local bw = math.floor((self:getWidth() - PAD * 4) / 3)
    local y = PAD + FH * 3 + 14
    local function btn(i, label, f)
        local b = ISButton:new(PAD + (i - 1) * (bw + PAD), y, bw, FH + 6, label, self, f)
        b:initialise()
        b.backgroundColor = { r = 0, g = 0, b = 0, a = 0 }
        b.borderColor = { r = GOLD[1], g = GOLD[2], b = GOLD[3], a = 0.5 }
        self:addChild(b)
        return b
    end
    self.downBtn = btn(1, "<< Scan", ALNORWMScanner.scanDown)
    self.stopBtn = btn(2, "Stop", ALNORWMScanner.stop)
    self.upBtn = btn(3, "Scan >>", ALNORWMScanner.scanUp)
    self:setHeight(y + FH + 6 + PAD)
end
function ALNORWMScanner:readFromObject(player, device, dd, kind)
    if not RW.on() or dd == nil or dd:getIsTelevision() then return false end
    self.scanDir = nil
    return RWMPanel.readFromObject(self, player, device, dd, kind)
end
function ALNORWMScanner:clear() self.scanDir = nil; RWMPanel.clear(self) end
function ALNORWMScanner:scanUp() self.scanDir = 1; self.found = nil end
function ALNORWMScanner:scanDown() self.scanDir = -1; self.found = nil end
function ALNORWMScanner:stop() self.scanDir = nil end
-- one scan step (also called by tests): returns "found" | "step" | "off" | nil
function ALNORWMScanner:step(now)
    local dd = self.deviceData
    if self.scanDir == nil or dd == nil then return nil end
    if not dd:getIsTurnedOn() or (dd:getIsBatteryPowered() and dd:getPower() <= 0) then self.scanDir = nil; return "off" end
    if now - (self.lastStep or 0) < math.max(50, RB.num("radioScanMs")) then return nil end
    self.lastStep = now
    if dd:isReceivingSignal() and self.moved then self.scanDir = nil; self.found = dd:getChannel(); self.moved = nil; return "found" end
    local lo, hi = dd:getMinChannelRange(), dd:getMaxChannelRange()
    local f = (math.floor(dd:getChannel() / 200) + self.scanDir) * 200
    if f > hi then f = math.ceil(lo / 200) * 200 elseif f < lo then f = math.floor(hi / 200) * 200 end
    dd:setChannel(f)
    self.moved = true
    return "step"
end
function ALNORWMScanner:update()
    RWMPanel.update(self)
    pcall(self.step, self, nowMs())
end
function ALNORWMScanner:render()
    RWMPanel.render(self)
    local dd = self.deviceData
    if dd == nil then return end
    local w = self:getWidth()
    local lo, hi, ch = dd:getMinChannelRange(), dd:getMaxChannelRange(), dd:getChannel()
    -- the dial
    local x0, x1, y = PAD, w - PAD, PAD + FH + 4
    self:drawRect(x0, y, x1 - x0, 2, 0.8, GOLD[1], GOLD[2], GOLD[3])
    for i = 0, 10 do self:drawRect(x0 + (x1 - x0) * i / 10, y - 3, 1, 8, 0.6, DIM[1], DIM[2], DIM[3]) end
    local t = (hi > lo) and (ch - lo) / (hi - lo) or 0
    self:drawRect(x0 + (x1 - x0) * t - 1, y - 8, 3, 18, 1, 0.95, 0.35, 0.25)
    self:drawText(mhz(lo), x0, PAD - 2, DIM[1], DIM[2], DIM[3], 1, FONT)
    self:drawTextRight(mhz(hi), x1, PAD - 2, DIM[1], DIM[2], DIM[3], 1, FONT)
    self:drawTextCentre(mhz(ch) .. " MHz", w / 2, PAD - 2, 1, 1, 1, 1, FONT)
    -- signal bars + static
    local on = dd:getIsTurnedOn()
    local sig = on and RW.signal(ch) or 0
    if on and sig == 0 and dd:isReceivingSignal() then sig = 0.5 end
    local by = y + 14
    for i = 1, 5 do
        local lit = sig >= i / 5 - 0.1
        local c = lit and POS or DIM
        self:drawRect(x0 + (i - 1) * 7, by + FH - i * 3, 5, i * 3, lit and 1 or 0.3, c[1], c[2], c[3])
    end
    local txt = not on and "off" or (self.scanDir and "scanning..." or (sig > 0 and RW.staticText(sig, math.floor(nowMs() / 400)) or "static"))
    if self.found and not self.scanDir and sig > 0 then txt = "signal on " .. mhz(self.found) end
    self:drawText(txt, x0 + 44, by, DIM[1], DIM[2], DIM[3], 1, FONT)
    self:drawText("Signal", x0, by + FH + 2, DIM[1], DIM[2], DIM[3], 0.7, FONT)
end
-- joypad (RB focus from the window): A scan up, X scan down, Y stop
function ALNORWMScanner:onJoypadDown(button)
    if button == Joypad.AButton then self:scanUp() elseif button == Joypad.XButton then self:scanDown() elseif button == Joypad.YButton then self:stop() end
end
function ALNORWMScanner:getAPrompt() return "Scan up" end
function ALNORWMScanner:getXPrompt() return "Scan down" end
function ALNORWMScanner:getYPrompt() return "Stop" end
function ALNORWMScanner:new(x, y, w, h)
    local o = RWMPanel:new(x, y, w, h)
    setmetatable(o, self)
    self.__index = self
    return o
end

----------------------------------------------------------------------------------------------------------------
-- on this frequency
----------------------------------------------------------------------------------------------------------------
ALNORWMWho = RWMPanel:derive("ALNORWMWho")
function ALNORWMWho:createChildren()
    self.callBtn = ISButton:new(PAD, 0, 80, FH + 6, "Call...", self, ALNORWMWho.onCall)
    self.noteBtn = ISButton:new(PAD + 90, 0, 80, FH + 6, "Note", self, ALNORWMWho.onNote)
    for _, b in ipairs({ self.callBtn, self.noteBtn }) do
        b:initialise()
        b.backgroundColor = { r = 0, g = 0, b = 0, a = 0 }
        b.borderColor = { r = GOLD[1], g = GOLD[2], b = GOLD[3], a = 0.5 }
        self:addChild(b)
    end
    self.extra = {}
end
function ALNORWMWho:readFromObject(player, device, dd, kind)
    if not RW.on() or dd == nil or dd:getIsTelevision() then return false end
    local ok = RWMPanel.readFromObject(self, player, device, dd, kind)
    self:layout()
    return ok
end
-- the lines to show: { { text, r, g, b } }
function ALNORWMWho:lines()
    local dd = self.deviceData
    local out = {}
    if dd == nil then return out end
    local f = math.floor(dd:getChannel())
    local row = nil
    local R = ALifeRemote
    local book = type(R) == "table" and type(R.get) == "function" and R.get("radioNotebook", self.player) or nil
    for _, r in ipairs(type(book) == "table" and book or {}) do if type(r) == "table" and tonumber(r.f) == f then row = r end end
    if row ~= nil then
        if row.who ~= nil and row.who ~= "" then out[#out + 1] = { row.who .. ((row.last ~= nil and row.last ~= "") and ("  (last heard " .. row.last .. ")") or ""), GOLD[1], GOLD[2], GOLD[3] } end
        if row.auto ~= nil and row.auto ~= "" then out[#out + 1] = { row.auto, 1, 1, 1 } end
        if row.note ~= nil and row.note ~= "" then out[#out + 1] = { "Your note: " .. row.note, 1, 1, 1 } end
    else
        out[#out + 1] = { "Nothing written down for " .. mhz(f) .. ".", DIM[1], DIM[2], DIM[3] }
    end
    local K = ALifeTalkWalkie
    self.here = {}
    for _, c in ipairs(type(K) == "table" and K.contacts or {}) do
        if type(c) == "table" and tonumber(c.ch) == f then
            self.here[#self.here + 1] = c
            out[#out + 1] = { tostring(c.name) .. (c.how == "own" and " (one of yours)" or " (swapped channels)"), POS[1], POS[2], POS[3] }
        end
    end
    for _, hk in ipairs(RW.lineHooks) do
        local ok, extra = pcall(hk, self)
        for _, l in ipairs(ok and type(extra) == "table" and extra or {}) do out[#out + 1] = l end
    end
    return out
end
function ALNORWMWho:layout()
    local ok, lines = pcall(self.lines, self)
    self.cached = ok and lines or {}
    local y = PAD + #self.cached * (FH + 2) + 4
    self.callBtn:setY(y); self.noteBtn:setY(y)
    self.callBtn:setVisible(type(self.here) == "table" and #self.here > 0)
    local specs, sig = {}, ""
    for _, hk in ipairs(RW.buttonHooks) do
        local okB, list = pcall(hk, self)
        for _, spec in ipairs(okB and type(list) == "table" and list or {}) do specs[#specs + 1] = spec; sig = sig .. tostring(spec.label) .. "|" end
    end
    self.specs = specs -- the current actions (a button calls the one at its index)
    if sig ~= self.extraSig then
        self.extraSig = sig
        for _, b in ipairs(self.extra or {}) do self:removeChild(b) end
        self.extra = {}
        local x = PAD
        for i, spec in ipairs(specs) do
            local b = ISButton:new(x, y + FH + 10, 90, FH + 6, spec.label, self, function() local s = self.specs and self.specs[i]; if s then pcall(s.fn, self) end end)
            b:initialise()
            b.backgroundColor = { r = 0, g = 0, b = 0, a = 0 }
            b.borderColor = { r = GOLD[1], g = GOLD[2], b = GOLD[3], a = 0.5 }
            self:addChild(b)
            self.extra[#self.extra + 1] = b
            x = x + 100
        end
    end
    for _, b in ipairs(self.extra or {}) do b:setY(y + FH + 10) end
    self:setHeight(y + FH + 6 + PAD + ((#(self.extra or {}) > 0) and (FH + 10) or 0))
end
function ALNORWMWho:update()
    RWMPanel.update(self)
    local now = nowMs()
    local ch = self.deviceData and self.deviceData:getChannel() or nil
    if ch ~= self.lastCh or now - (self.lastLayout or 0) > 1000 then
        self.lastCh, self.lastLayout = ch, now
        self:layout()
        if self.parent and self.parent.calculateHeights then self.parent:calculateHeights() end
    end
end
function ALNORWMWho:render()
    RWMPanel.render(self)
    local y = PAD
    for _, l in ipairs(self.cached or {}) do
        self:drawText(tostring(l[1]), PAD, y, l[2] or 1, l[3] or 1, l[4] or 1, 1, FONT)
        y = y + FH + 2
    end
end
function ALNORWMWho:onCall(button)
    local K = ALifeTalkWalkie
    if type(K) ~= "table" or type(K.callMenu) ~= "function" then return end
    local cm = ISContextMenu.get(self.player:getPlayerNum(), getMouseX(), getMouseY())
    local keep = K.contacts
    K.contacts = self.here or {}
    pcall(K.callMenu, cm, self.player)
    K.contacts = keep
end
function ALNORWMWho:onNote()
    local K = ALifeTalkWalkie
    if type(K) == "table" and type(K.noteFreq) == "function" then pcall(K.noteFreq, self.player) end
end
function ALNORWMWho:onJoypadDown(button)
    if button == Joypad.AButton and self.callBtn:isVisible() then self:onCall() elseif button == Joypad.XButton then self:onNote() end
end
function ALNORWMWho:getAPrompt() return self.callBtn and self.callBtn:isVisible() and "Call" or nil end
function ALNORWMWho:getXPrompt() return "Note" end
function ALNORWMWho:new(x, y, w, h)
    local o = RWMPanel:new(x, y, w, h)
    setmetatable(o, self)
    self.__index = self
    return o
end

----------------------------------------------------------------------------------------------------------------
-- into vanilla's window (wrap, never replace)
----------------------------------------------------------------------------------------------------------------
local function neatRocco(win) return type(NR_RadioWindow) == "table" and getmetatable(win) == NR_RadioWindow end
function RW.install()
    if RW.wrapped or type(ISRadioWindow.createChildren) ~= "function" then return RW.wrapped == true end
    RW.wrapped = true
    local origCreate = ISRadioWindow.createChildren
    ISRadioWindow.createChildren = function(self, ...)
        origCreate(self, ...)
        local ok, err = pcall(function()
            self:addModule(ALNORWMScanner:new(0, 0, self.width, 0), "Scanner", true)
            self:addModule(ALNORWMWho:new(0, 0, self.width, 0), "On this frequency", true)
        end)
        if not ok then print(RW.TAG .. " modules not added: " .. tostring(err)) end
    end
    local origRead = ISRadioWindow.readFromObject
    ISRadioWindow.readFromObject = function(self, ...)
        origRead(self, ...)
        if RW.on() and not neatRocco(self) then -- light restyle: our palette on vanilla's frame
            self.borderColor = { r = GOLD[1], g = GOLD[2], b = GOLD[3], a = 0.6 }
            self.backgroundColor = { r = 0.05, g = 0.05, b = 0.04, a = 0.9 }
        end
    end
    print(RW.TAG .. " ready: scanner + on this frequency in the radio window (" .. (RW.on() and "on" or "off") .. ")")
    return true
end
RW.install()
return RW
