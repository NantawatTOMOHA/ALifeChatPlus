-- A-Life NPC Overhaul pre-1.0 (fancy UI U5, docs/PLAN-UI-FANCY.md): THE CHRONICLE AS A TIMELINE.
-- Chronicle tab > "Timeline": the same history laid out left (first day) to right (today).
--   * chapters (season / who led) as soft bands behind it, titled
--   * your camp: the main strand, one dot per entry (bigger for the big ones; red deaths, green arrivals, gold
--     leadership, grey the rest)
--   * other groups: a thinner strand each, only from the day word of them first reached you (the Chronicle's
--     "Word came: ..." entries, Brain 4's world chronicle): a split forks a new strand off, a group coming back joins
--     it again, a new leader is a knot. Nothing you didn't hear about is drawn.
-- Point at a dot: the entry, told as the Chronicle tells it. Wheel: scroll in time; + / -: zoom.
-- Data: ALifeChronicleUI.refresh() (SP: straight from the store; MP: the server's list). Client only.
require "ALifeNPCOverhaul/ALifeFx"
local K = ALifeFx
if type(K) ~= "table" then return end
ALifeFxTimeline = ALifeFxTimeline or {}
local TL = ALifeFxTimeline
local function fn(t, k) return type(t) == "table" and type(t[k]) == "function" end

K.setting("chronStrands", true, "Chronicle timeline: strands for other groups you've heard of (splits, leaders, coming back)")

TL.KCOL = { death = { 0.84, 0.36, 0.30 }, funeral = { 0.84, 0.36, 0.30 }, nofuneral = { 0.84, 0.36, 0.30 }, exile = { 0.84, 0.47, 0.38 },
    captured = { 0.84, 0.47, 0.38 }, join = { 0.41, 0.66, 0.49 }, freed = { 0.41, 0.66, 0.49 }, feast = { 0.41, 0.66, 0.49 },
    lead = { 0.84, 0.70, 0.38 }, leader = { 0.84, 0.70, 0.38 }, legacy = { 0.84, 0.70, 0.38 }, tradition = { 0.84, 0.70, 0.38 },
    war = { 0.84, 0.36, 0.30 }, backed = { 0.84, 0.70, 0.38 } }
TL.GREY = { 0.62, 0.64, 0.68 }

-- pure: chapter bands from the entries (a new one when the season or the leader changes): { h1, h2, title }
function TL.bands(list, nowH)
    local out, cur, year, lastSeason = {}, nil, 1, nil
    for _, e in ipairs(list or {}) do
        if lastSeason == "Winter" and e.season == "Spring" then year = year + 1 end
        local key = tostring(e.season) .. "|" .. year .. "|" .. tostring(e.lead)
        if cur == nil or cur.key ~= key then
            if cur then cur.h2 = tonumber(e.h) or cur.h1 end
            local title = tostring(e.season or "") .. ", year " .. year
            if e.lead then title = title .. " - " .. tostring(e.lead) end
            cur = { key = key, h1 = tonumber(e.h) or 0, h2 = nowH, title = title }
            out[#out + 1] = cur
        end
        lastSeason = e.season
    end
    if cur then cur.h2 = math.max(cur.h1, nowH or cur.h1) end
    return out
end
-- pure: the other groups' strands from what you heard: { name = { from, to, parent, parentAt, joins, joinAt, knots = {h} } }, order
function TL.strands(list, nowH)
    local S, order = {}, {}
    local function get(name, h)
        if S[name] == nil then S[name] = { name = name, from = h, to = nowH, knots = {} }; order[#order + 1] = name end
        return S[name]
    end
    for _, e in ipairs(list or {}) do
        local h = tonumber(e.h) or 0
        if e.grp and e.grp ~= "" then
            local a = get(e.grp, h)
            if e.gk == "split" and e.grp2 and e.grp2 ~= "" then
                local b = get(e.grp2, h)
                b.parent, b.parentAt = e.grp, h
                b.from = math.min(b.from, h)
            elseif e.gk == "rejoin" and e.grp2 and e.grp2 ~= "" then
                local b = get(e.grp2, h)
                b.joins, b.joinAt, b.to = e.grp, h, h
            elseif e.gk == "leader" then
                a.knots[#a.knots + 1] = h
            end
        end
    end
    return S, order
end

----------------------------------------------------------------------------------------------------------------
-- the window
----------------------------------------------------------------------------------------------------------------
local function hours() local h = 0; pcall(function() h = getGameTime():getWorldAgeHours() end); return tonumber(h) or 0 end
local function list()
    local U = ALifeChronicleUI
    if fn(U, "refresh") then local ok, l = pcall(U.refresh); if ok and type(l) == "table" then return l end end
    return {}
end
local function telling(e)
    local C = ALifeChronicle
    if fn(C, "telling") then local ok, t = pcall(C.telling, e); if ok and t then return tostring(t) end end
    return tostring(e.what or "")
end

function TL.ensureClass()
    if ALifeTimelineWindow ~= nil or type(ISPanel) ~= "table" then return ALifeTimelineWindow ~= nil end
    ALifeTimelineWindow = ISPanel:derive("ALifeTimelineWindow")
    local Win = ALifeTimelineWindow
    function Win:new(x, y, w, h)
        local o = ISPanel.new(self, x, y, w, h)
        o.moveWithMouse = true
        o.background = false
        o.dayPx = 60   -- pixels a day
        o.scroll = 0   -- pixels scrolled left from "today at the right edge"
        return o
    end
    -- hours -> x
    function Win:xOf(h)
        local right = self.width - 30
        return right - (self.nowH - h) / 24 * self.dayPx + self.scroll
    end
    function Win:prerender()
        local now = K.nowMs()
        if self.data == nil or now - (self.dataAt or 0) > 3000 then
            self.dataAt = now
            self.nowH = hours()
            local l = list()
            self.data = { list = l, bands = TL.bands(l, self.nowH) }
            if K.on("chronStrands") then self.data.strands, self.data.order = TL.strands(l, self.nowH) else self.data.strands, self.data.order = {}, {} end
        end
        local d = self.data
        self:drawRect(0, 0, self.width, self.height, 0.96, 0.086, 0.094, 0.106)
        self:drawRectBorder(0, 0, self.width, self.height, 0.8, 0.34, 0.28, 0.12)
        self:drawText("The camp's story", 14, 8, 0.84, 0.70, 0.38, 1, UIFont.Medium)
        self:drawTextRight("X", self.width - 12, 8, 0.49, 0.5, 0.52, 1, UIFont.Medium)
        self:drawTextRight("-   +", self.width - 44, 8, 0.7, 0.7, 0.7, 1, UIFont.Medium)
        if #d.list == 0 then
            self:drawTextCentre("Nothing written yet.", self.width / 2, self.height / 2, 0.49, 0.5, 0.52, 1, UIFont.Small)
            return
        end
        local top, bottom = 40, self.height - 40
        self:setStencilRect(1, top, self.width - 2, bottom - top)
        -- chapter bands
        for i, b in ipairs(d.bands) do
            local x1, x2 = self:xOf(b.h1), self:xOf(b.h2)
            if x2 > 0 and x1 < self.width then
                local shade = (i % 2 == 0) and 0.03 or 0.0
                self:drawRect(x1, top, math.max(1, x2 - x1), bottom - top, 0.5, 0.12 + shade, 0.12 + shade, 0.13 + shade)
                self:drawRect(x1, top, 1, bottom - top, 0.4, 0.84, 0.70, 0.38)
                self:drawText(b.title, x1 + 6, top + 4, 0.84, 0.70, 0.38, 0.9, UIFont.Small)
            end
        end
        -- your camp's strand
        local campY = top + 40
        local x0 = self:xOf(tonumber(d.list[1].h) or self.nowH)
        self:drawRect(x0, campY - 1, self:xOf(self.nowH) - x0, 3, 0.9, 0.84, 0.70, 0.38)
        self:drawText("Your camp", math.max(6, x0 - 80), campY - 8, 0.84, 0.70, 0.38, 1, UIFont.Small)
        -- other groups
        local rowY, gap = {}, 26
        for i, name in ipairs(d.order) do rowY[name] = campY + 30 + i * gap end
        for _, name in ipairs(d.order) do
            local s = d.strands[name]
            local y = rowY[name]
            local a, b = self:xOf(s.from), self:xOf(s.to)
            self:drawRect(a, y, math.max(1, b - a), 2, 0.8, 0.47, 0.67, 0.75)
            self:drawText(name, math.max(6, a - 6 - getTextManager():MeasureStringX(UIFont.Small, name)), y - 8, 0.47, 0.67, 0.75, 1, UIFont.Small)
            if s.parent and rowY[s.parent] then -- the fork
                local px, py = self:xOf(s.parentAt), rowY[s.parent]
                self:drawPolygon(nil, px - 1, py, px + 1, py, a + 1, y, a - 1, y, 0.47, 0.67, 0.75, 0.8)
            end
            if s.joins and rowY[s.joins] then -- coming back
                local jx, jy = self:xOf(s.joinAt), rowY[s.joins]
                self:drawPolygon(nil, b - 1, y, b + 1, y, jx + 1, jy, jx - 1, jy, 0.41, 0.66, 0.49, 0.8)
            end
            for _, kh in ipairs(s.knots) do
                local kx = self:xOf(kh)
                self:drawPolygon(nil, kx, y - 5, kx + 5, y + 1, kx, y + 6, kx - 5, y + 1, 0.84, 0.70, 0.38, 0.95)
            end
        end
        -- the camp's dots
        local mx, my = self:getMouseX(), self:getMouseY()
        local over = self:isMouseOver()
        local tip = nil
        for _, e in ipairs(d.list) do
            local x = self:xOf(tonumber(e.h) or 0)
            if x > -10 and x < self.width + 10 then
                local y = campY
                if e.grp and rowY[e.grp] then y = rowY[e.grp] end
                local c = TL.KCOL[e.k] or TL.GREY
                local r = e.big and 5 or 3
                self:drawRect(x - r, y - r + 1, r * 2, r * 2, 1, c[1], c[2], c[3])
                if over and math.abs(mx - x) <= r + 3 and math.abs(my - y) <= r + 4 then tip = { e = e, x = x, y = y } end
            end
        end
        -- today
        local tx = self:xOf(self.nowH)
        self:drawRect(tx, top, 1, bottom - top, 0.6, 0.9, 0.9, 0.9)
        self:drawText("Today", tx - 36, bottom - 18, 0.8, 0.8, 0.8, 1, UIFont.Small)
        self:clearStencilRect()
        -- the entry under the mouse
        if tip then
            local text = "Day " .. (math.floor((tonumber(tip.e.h) or 0) / 24) + 1) .. ": " .. telling(tip.e)
            self:drawText(text, 14, self.height - 26, 0.88, 0.88, 0.88, 1, UIFont.Small)
        else
            self:drawText("Point at a dot to read it. Wheel to move through time.", 14, self.height - 26, 0.49, 0.5, 0.52, 1, UIFont.Small)
        end
    end
    function Win:onMouseWheel(del)
        self.scroll = math.max(0, self.scroll + (tonumber(del) or 0) * 80)
        return true
    end
    function Win:onMouseUp(x, y)
        if ISPanel.onMouseUp then ISPanel.onMouseUp(self, x, y) end
        if y <= 30 then
            if x >= self.width - 28 then self:close(); return true end
            local plusX, minusX = self.width - 48, self.width - 74
            if math.abs(x - plusX) < 10 then self.dayPx = math.min(400, self.dayPx * 1.5); return true end
            if math.abs(x - minusX) < 10 then self.dayPx = math.max(4, self.dayPx / 1.5); return true end
        end
        return true
    end
    function Win:close()
        self:setVisible(false)
        self:removeFromUIManager()
        TL.win = nil
    end
    return true
end

function TL.open()
    if TL.win then TL.win:close(); return nil end
    if not TL.ensureClass() then return nil end
    local sw, sh = 1280, 720
    pcall(function() sw, sh = getCore():getScreenWidth(), getCore():getScreenHeight() end)
    local w, h = math.min(1000, sw - 80), math.min(460, sh - 80)
    local win = ALifeTimelineWindow:new((sw - w) / 2, (sh - h) / 2, w, h)
    win:initialise()
    win:addToUIManager()
    TL.win = win
    return win
end

-- the Chronicle tab's button (ALifeTalkChroniclePage, ALifeTalk_Chronicle.lua)
function TL.addButton()
    local P = ALifeTalkChroniclePage
    if type(P) ~= "table" or type(P.actions) ~= "function" or P._alcpTimeline then return P ~= nil and P._alcpTimeline == true end
    local orig = P.actions
    P._alcpTimeline = true
    P.actions = function(self, ...)
        local out = orig(self, ...)
        if type(out) == "table" then table.insert(out, 1, { label = "Timeline", fn = function() TL.open() end }) end
        return out
    end
    return true
end
-- the page class is made at OnGameStart (U.install); add the button after it
if Events and Events.OnGameStart then Events.OnGameStart.Add(function() pcall(TL.addButton) end) end
print("[ALifeFxTimeline] ready " .. K.VERSION .. ": Chronicle timeline (chapters, your camp, groups you heard of)")
return TL
