-- A-Life NPC Overhaul pre-1.0 (fancy UI U4, docs/PLAN-UI-FANCY.md): "HOW THEY GET ON" - the whole camp as a web.
-- The Relationships window already has one person's web (ALifeLLMTalk_UIWeb). This is everyone at your camp at once:
-- a name pill per person, a line between two people who are tied (same colours as the person web: partner pink,
-- family green, friends blue, rivals / enemies red; thicker = stronger; no numbers). Friends pull together, people who
-- can't stand each other push apart, so the camp's cliques show by themselves. Point at a name: only their lines,
-- and one line saying who they're close to and who they can't stand. Click a name: their Relationship window.
-- Open: Camp tab > "How they get on". Data: the party rows (who lives at camp) and M.tiesOf (on an MP client the
-- server's answer, ALifeRemote_UI). Client only.
require "ALifeNPCOverhaul/ALifeFx"
local K = ALifeFx
if type(K) ~= "table" then return end
ALifeFxWeb = ALifeFxWeb or {}
local W = ALifeFxWeb
local function M() return ALifeLLMTalk end
local function fn(t, k) return type(t) == "table" and type(t[k]) == "function" end

K.setting("campWebMinTie", 10, "Camp web: how strong a tie must be to get a line (partners, family and nemeses always do)", { 5, 10, 25 })
K.setting("campWebMaxLines", 4, "Camp web: most lines per person (the strongest)", { 3, 4, 6 })

local ALWAYS = { partner = true, sibling = true, parent = true, child = true, nemesis = true }
local FRIENDLY = { partner = true, sibling = true, parent = true, child = true, friend = true, buddy = true, ["best friend"] = true,
    crush = true, admirer = true, comrade = true, ally = true, respect = true }
local HOSTILE = { rival = true, enemy = true, nemesis = true, distrust = true, ex = true }
W.FRIENDLY, W.HOSTILE = FRIENDLY, HOSTILE

-- pure: members { { uid, name } }, tiesOf(uid) -> list -> edges { a, b, type, word, score } (one per pair, strongest)
function W.edges(members, tiesOf, minTie, maxPer)
    local inCamp = {}
    for _, m in ipairs(members) do inCamp[tostring(m.uid)] = true end
    local best = {}
    for _, m in ipairs(members) do
        local a = tostring(m.uid)
        local ok, ties = pcall(tiesOf, a)
        for _, t in ipairs(ok and type(ties) == "table" and ties or {}) do
            local b = tostring(t.uid)
            local s = tonumber(t.score) or 0
            if b ~= a and inCamp[b] and not t.dead and (math.abs(s) >= (minTie or 10) or ALWAYS[t.type]) then
                local key = a < b and (a .. "|" .. b) or (b .. "|" .. a)
                local old = best[key]
                local rank = (ALWAYS[t.type] and 1000 or 0) + math.abs(s)
                if old == nil or rank > old.rank then
                    best[key] = { a = a < b and a or b, b = a < b and b or a, type = t.type, word = tostring(t.word or t.type or ""), score = s, rank = rank }
                end
            end
        end
    end
    local list = {}
    for _, e in pairs(best) do list[#list + 1] = e end
    table.sort(list, function(x, y) if x.rank ~= y.rank then return x.rank > y.rank end return x.a .. x.b < y.a .. y.b end)
    -- at most maxPer lines per person, strongest first
    local per, out = {}, {}
    for _, e in ipairs(list) do
        if (per[e.a] or 0) < (maxPer or 4) and (per[e.b] or 0) < (maxPer or 4) then
            per[e.a] = (per[e.a] or 0) + 1; per[e.b] = (per[e.b] or 0) + 1
            out[#out + 1] = e
        end
    end
    return out
end

-- pure: positions in a w x h box. Start on a circle (stable order), then a few spring passes: every pair pushes
-- apart, friendly ties pull together, hostile ties push a little more. Deterministic.
function W.layout(members, edges, w, h, passes)
    local n = #members
    local pos, idx = {}, {}
    local cx, cy = w / 2, h / 2
    local r = math.min(w, h) * 0.36
    for i, m in ipairs(members) do
        local a = (i - 1) / math.max(1, n) * 2 * math.pi - math.pi / 2
        pos[i] = { x = cx + math.cos(a) * r, y = cy + math.sin(a) * r }
        idx[tostring(m.uid)] = i
    end
    if n <= 1 then if n == 1 then pos[1] = { x = cx, y = cy } end return pos, idx end
    local ideal = math.max(60, math.min(w, h) / math.sqrt(n) * 0.9)
    for _ = 1, passes or 40 do
        local dx, dy = {}, {}
        for i = 1, n do dx[i], dy[i] = 0, 0 end
        for i = 1, n do
            for j = i + 1, n do
                local ex, ey = pos[i].x - pos[j].x, pos[i].y - pos[j].y
                local d = math.max(1, math.sqrt(ex * ex + ey * ey))
                local f = ideal * ideal / d / d * 2
                dx[i], dy[i] = dx[i] + ex / d * f, dy[i] + ey / d * f
                dx[j], dy[j] = dx[j] - ex / d * f, dy[j] - ey / d * f
            end
        end
        for _, e in ipairs(edges) do
            local i, j = idx[e.a], idx[e.b]
            if i and j then
                local ex, ey = pos[j].x - pos[i].x, pos[j].y - pos[i].y
                local d = math.max(1, math.sqrt(ex * ex + ey * ey))
                local k = FRIENDLY[e.type] and (d - ideal) / ideal * 3 or (HOSTILE[e.type] and -1.5 or 0)
                dx[i], dy[i] = dx[i] + ex / d * k, dy[i] + ey / d * k
                dx[j], dy[j] = dx[j] - ex / d * k, dy[j] - ey / d * k
            end
        end
        for i = 1, n do
            pos[i].x = math.max(50, math.min(w - 50, pos[i].x + math.max(-8, math.min(8, dx[i]))))
            pos[i].y = math.max(20, math.min(h - 20, pos[i].y + math.max(-8, math.min(8, dy[i]))))
        end
    end
    return pos, idx
end

-- pure: one line for a person ("Close to Rae and Tom. Can't stand Vic.")
function W.summary(uid, members, edges)
    local names = {}
    for _, m in ipairs(members) do names[tostring(m.uid)] = tostring(m.name) end
    local close, bad = {}, {}
    for _, e in ipairs(edges) do
        local other = e.a == uid and e.b or (e.b == uid and e.a or nil)
        if other then
            local nm = string.match(names[other] or "?", "^(%S+)") or "?"
            if FRIENDLY[e.type] then close[#close + 1] = nm elseif HOSTILE[e.type] then bad[#bad + 1] = nm end
        end
    end
    local function list(t) if #t <= 1 then return t[1] or "" end return table.concat(t, ", ", 1, #t - 1) .. " and " .. t[#t] end
    local out = {}
    if #close > 0 then out[#out + 1] = "Close to " .. list(close) .. "." end
    if #bad > 0 then out[#out + 1] = "Can't stand " .. list(bad) .. "." end
    if #out == 0 then return "Keeps to themselves." end
    return table.concat(out, " ")
end

-- who lives at camp (the party rows marked at base)
function W.members(player)
    local m = M()
    local get = type(m) == "table" and (m.partyRows or m.partyData) or nil
    local out = {}
    if type(get) ~= "function" then return out end
    local ok, rows = pcall(get, player)
    for _, r in ipairs(ok and type(rows) == "table" and rows or {}) do
        if type(r) == "table" and r.atBase and r.uid then out[#out + 1] = { uid = tostring(r.uid), name = tostring(r.name or r.uid) } end
    end
    table.sort(out, function(a, b) return a.uid < b.uid end)
    return out
end

----------------------------------------------------------------------------------------------------------------
-- the window
----------------------------------------------------------------------------------------------------------------
local function colorOf(t)
    local m = M()
    if fn(m, "webColor") then local ok, c = pcall(m.webColor, t, false, false); if ok and type(c) == "table" then return c end end
    if FRIENDLY[t] then return { r = 0.45, g = 0.75, b = 0.92 } end
    if HOSTILE[t] then return { r = 0.88, g = 0.3, b = 0.26 } end
    return { r = 0.62, g = 0.64, b = 0.68 }
end
local function you() local p = nil; pcall(function() p = ALifeSide.you() end); return p end

function W.build(win)
    local p = you()
    local members = W.members(p)
    local m = M()
    local tiesOf = function(uid) if fn(m, "tiesOf") then return m.tiesOf(uid, p, nil, false) end return {} end
    local edges = W.edges(members, tiesOf, K.num("campWebMinTie", 10), K.num("campWebMaxLines", 4))
    local top = 34
    local pos, idx = W.layout(members, edges, win.width, win.height - top - 30, 40)
    win.web = { members = members, edges = edges, pos = pos, idx = idx, top = top, at = K.nowMs() }
end

function W.ensureClass()
    if ALifeCampWebWindow ~= nil or type(ISPanel) ~= "table" then return ALifeCampWebWindow ~= nil end
    ALifeCampWebWindow = ISPanel:derive("ALifeCampWebWindow")
    local Win = ALifeCampWebWindow
    function Win:new(x, y, w, h)
        local o = ISPanel.new(self, x, y, w, h)
        o.moveWithMouse = true
        o.background = false
        return o
    end
    function Win:pillAt(x, y)
        local web = self.web
        if web == nil then return nil end
        for i, mm in ipairs(web.members) do
            local p = web.pos[i]
            local pw = (mm.pw or 60) / 2
            if p and x >= p.x - pw and x <= p.x + pw and y >= web.top + p.y - 11 and y <= web.top + p.y + 11 then return mm end
        end
        return nil
    end
    function Win:prerender()
        local Fc = (type(M()) == "table" and type(M().Fancy) == "table" and M().Fancy.C) or nil
        local bg = Fc and Fc.bg or { r = 0.086, g = 0.094, b = 0.106 }
        local gold = Fc and Fc.gold or { r = 0.84, g = 0.70, b = 0.38 }
        local dim = Fc and Fc.dim or { r = 0.49, g = 0.5, b = 0.52 }
        self:drawRect(0, 0, self.width, self.height, 0.96, bg.r, bg.g, bg.b)
        self:drawRectBorder(0, 0, self.width, self.height, 0.8, gold.r * 0.4, gold.g * 0.4, gold.b * 0.3)
        self:drawText("How they get on", 14, 8, gold.r, gold.g, gold.b, 1, UIFont.Medium)
        self:drawTextRight("X", self.width - 12, 8, dim.r, dim.g, dim.b, 1, UIFont.Medium)
        if self.web == nil or K.nowMs() - self.web.at > 5000 then W.build(self) end
        local web = self.web
        if #web.members == 0 then
            self:drawTextCentre("Nobody lives at your camp yet.", self.width / 2, self.height / 2, dim.r, dim.g, dim.b, 1, UIFont.Small)
            return
        end
        local hover = self:isMouseOver() and self:pillAt(self:getMouseX(), self:getMouseY()) or nil
        local top = web.top
        -- lines first
        for _, e in ipairs(web.edges) do
            local i, j = web.idx[e.a], web.idx[e.b]
            local a, b = web.pos[i], web.pos[j]
            if a and b then
                local mine = hover == nil or hover.uid == e.a or hover.uid == e.b
                local c = colorOf(e.type)
                local t = 1 + math.min(3, math.abs(tonumber(e.score) or 0) / 30)
                local ex, ey = b.x - a.x, b.y - a.y
                local d = math.max(1, math.sqrt(ex * ex + ey * ey))
                local nx, ny = -ey / d * t / 2, ex / d * t / 2
                local al = mine and 0.85 or 0.12
                self:drawPolygon(nil, a.x + nx, top + a.y + ny, b.x + nx, top + b.y + ny, b.x - nx, top + b.y - ny, a.x - nx, top + a.y - ny, c.r, c.g, c.b, al)
                if hover and mine and e.word ~= "" then
                    local mx, my = (a.x + b.x) / 2, top + (a.y + b.y) / 2
                    local tw = getTextManager():MeasureStringX(UIFont.Small, e.word)
                    self:drawRect(mx - tw / 2 - 4, my - 8, tw + 8, 16, 0.85, bg.r, bg.g, bg.b)
                    self:drawTextCentre(e.word, mx, my - 8, c.r, c.g, c.b, 1, UIFont.Small)
                end
            end
        end
        -- name pills
        for i, mm in ipairs(web.members) do
            local p = web.pos[i]
            local first = string.match(mm.name, "^(%S+)") or mm.name
            local tw = getTextManager():MeasureStringX(UIFont.Small, first)
            mm.pw = tw + 16
            local x, y = p.x - mm.pw / 2, top + p.y - 10
            local on = hover ~= nil and hover.uid == mm.uid
            self:drawRect(x, y, mm.pw, 20, 0.95, on and 0.2 or 0.14, on and 0.18 or 0.15, on and 0.14 or 0.16)
            self:drawRectBorder(x, y, mm.pw, 20, on and 1 or 0.5, gold.r, gold.g, gold.b)
            self:drawTextCentre(first, p.x, y + 2, 0.92, 0.92, 0.92, 1, UIFont.Small)
        end
        -- the summary line for whoever is pointed at
        if hover then
            local line = hover.name .. ": " .. W.summary(hover.uid, web.members, web.edges)
            self:drawText(line, 14, self.height - 24, 0.85, 0.85, 0.85, 1, UIFont.Small)
        else
            self:drawText("Point at someone to see only their ties. Click for their page.", 14, self.height - 24, dim.r, dim.g, dim.b, 1, UIFont.Small)
        end
    end
    function Win:onMouseUp(x, y)
        if ISPanel.onMouseUp then ISPanel.onMouseUp(self, x, y) end
        if x >= self.width - 28 and y <= 30 then self:close(); return true end
        local mm = self:pillAt(x, y)
        if mm and fn(M(), "openRelationship") then pcall(M().openRelationship, mm.uid) end
        return true
    end
    function Win:close()
        self:setVisible(false)
        self:removeFromUIManager()
        W.win = nil
    end
    return true
end

function W.open()
    if W.win then W.win:close(); return nil end
    if not W.ensureClass() then return nil end
    local sw, sh = 1280, 720
    pcall(function() sw, sh = getCore():getScreenWidth(), getCore():getScreenHeight() end)
    local w, h = math.min(760, sw - 80), math.min(560, sh - 80)
    local win = ALifeCampWebWindow:new((sw - w) / 2, (sh - h) / 2, w, h)
    win:initialise()
    win:addToUIManager()
    W.win = win
    return win
end

-- the Camp tab's button (the page class is ALifeTalkCampHub, ALifeTalk_Window.lua)
function W.addButton()
    local P = ALifeTalkCampHub
    if type(P) ~= "table" or type(P.actions) ~= "function" or P._alcpWebBtn then return P ~= nil and P._alcpWebBtn == true end
    local orig = P.actions
    P._alcpWebBtn = true
    P.actions = function(self, ...)
        local out = orig(self, ...)
        if type(out) == "table" then out[#out + 1] = { label = "How they get on", fn = function() W.open() end } end
        return out
    end
    return true
end
if Events and Events.OnGameStart then Events.OnGameStart.Add(function() pcall(W.addButton) end) end
print("[ALifeFxWeb] ready " .. K.VERSION .. ": the camp's web (Camp tab > How they get on)")
return W
