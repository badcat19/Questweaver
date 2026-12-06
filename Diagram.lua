-- Questweaver - chain diagram
-- Draws one quest chain as a top-to-bottom flow: every step of the chain is a row, quests at the
-- same step sit side by side, and lines connect each quest to the quests it unlocks.

local ADDON, ns = ...
local QCB = ns.QCB
local ST = QCB.ST

local Diagram = {}
QCB.Diagram = Diagram

local NODE_W, NODE_H = 170, 40
local H_GAP, V_GAP = 14, 26
local PAD = 8
local MIN_SCALE = 0.6

-- Node look per status: background, border, icon, icon tint/desaturate
local LOOK = {
    [ST.DONE]      = { bg = { 0.08, 0.24, 0.08, 0.95 }, border = { 0.35, 0.85, 0.35 }, icon = "Interface\\RaidFrame\\ReadyCheck-Ready" },
    [ST.SKIPPED]   = { bg = { 0.12, 0.12, 0.12, 0.85 }, border = { 0.40, 0.40, 0.40 }, icon = "Interface\\RaidFrame\\ReadyCheck-Ready", desat = true },
    [ST.READY]     = { bg = { 0.32, 0.26, 0.04, 0.95 }, border = { 1.00, 0.90, 0.20 }, icon = "Interface\\GossipFrame\\ActiveQuestIcon" },
    [ST.ACTIVE]    = { bg = { 0.26, 0.20, 0.04, 0.95 }, border = { 1.00, 0.75, 0.10 }, icon = "Interface\\GossipFrame\\IncompleteQuestIcon" },
    [ST.AVAILABLE] = { bg = { 0.05, 0.17, 0.32, 0.95 }, border = { 0.35, 0.70, 1.00 }, icon = "Interface\\GossipFrame\\AvailableQuestIcon" },
    [ST.LOWLEVEL]  = { bg = { 0.26, 0.13, 0.04, 0.95 }, border = { 1.00, 0.55, 0.15 }, icon = "Interface\\GossipFrame\\AvailableQuestIcon", tint = { 1, 0.6, 0.2 } },
    [ST.LOCKED]    = { bg = { 0.08, 0.08, 0.08, 0.90 }, border = { 0.30, 0.30, 0.30 }, icon = QCB.MEDIA .. "lock" },
}
Diagram.LOOK = LOOK

local BACKDROP = {
    bgFile = "Interface\\Buttons\\WHITE8X8",
    edgeFile = "Interface\\Buttons\\WHITE8X8",
    edgeSize = 1,
    insets = { left = 1, right = 1, top = 1, bottom = 1 },
}

----------------------------------------------------------------------------------------------
-- Layout (pure data, no frames)
----------------------------------------------------------------------------------------------

-- Returns positions[id] = {x, y}, width, height, edges = {{from, to, kind}}
function Diagram.Layout(chain)
    local quests = QCB.quests
    local inChain = {}
    for _, id in ipairs(chain.quests) do inChain[id] = true end

    local rows, maxDepth = {}, 0
    for _, id in ipairs(chain.quests) do
        local d = chain.depth[id] or 0
        rows[d] = rows[d] or {}
        table.insert(rows[d], id)
        if d > maxDepth then maxDepth = d end
    end

    local parentsOf, edges = {}, {}
    for _, id in ipairs(chain.quests) do
        parentsOf[id] = {}
        for pre in pairs(quests[id].orderSet or {}) do
            if inChain[pre] then
                table.insert(parentsOf[id], pre)
                local kind = (quests[pre].breadcrumbFor == id) and "breadcrumb" or "normal"
                table.insert(edges, { from = pre, to = id, kind = kind })
            end
        end
    end

    -- Order each row by the average position of its parents (fewer crossing lines)
    local slot = {}
    for d = 0, maxDepth do
        local row = rows[d] or {}
        local key = {}
        for _, id in ipairs(row) do
            local sum, n = 0, 0
            for _, p in ipairs(parentsOf[id]) do
                if slot[p] then sum = sum + slot[p]; n = n + 1 end
            end
            key[id] = n > 0 and (sum / n) or 0
        end
        table.sort(row, function(a, b)
            if key[a] ~= key[b] then return key[a] < key[b] end
            if quests[a].level ~= quests[b].level then return quests[a].level < quests[b].level end
            return a < b
        end)
        -- normalised slot centre (0..1) for the next row's ordering
        for i, id in ipairs(row) do slot[id] = (i - 0.5) / #row end
        rows[d] = row
    end

    local widest = 1
    for d = 0, maxDepth do widest = math.max(widest, #(rows[d] or {})) end
    local width = widest * NODE_W + (widest - 1) * H_GAP + PAD * 2
    local height = (maxDepth + 1) * NODE_H + maxDepth * V_GAP + PAD * 2

    local positions = {}
    for d = 0, maxDepth do
        local row = rows[d] or {}
        local rowW = #row * NODE_W + (#row - 1) * H_GAP
        local x0 = (width - rowW) / 2
        for i, id in ipairs(row) do
            positions[id] = { x = x0 + (i - 1) * (NODE_W + H_GAP), y = PAD + d * (NODE_H + V_GAP) }
        end
    end
    return positions, width, height, edges
end

----------------------------------------------------------------------------------------------
-- Frames
----------------------------------------------------------------------------------------------

local canvasPool = {}

local function CreateNode(canvas)
    local n = CreateFrame("Button", nil, canvas, "BackdropTemplate")
    n:SetSize(NODE_W, NODE_H)
    n:SetBackdrop(BACKDROP)
    n:RegisterForClicks("LeftButtonUp", "RightButtonUp")

    n.icon = n:CreateTexture(nil, "ARTWORK")
    n.icon:SetSize(16, 16)
    n.icon:SetPoint("LEFT", 6, 0)

    n.name = n:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    n.name:SetPoint("TOPLEFT", 26, -6)
    n.name:SetPoint("RIGHT", -5, 0)
    n.name:SetJustifyH("LEFT")
    n.name:SetWordWrap(false)

    n.sub = n:CreateFontString(nil, "OVERLAY", "GameFontDisableSmall")
    n.sub:SetPoint("BOTTOMLEFT", 26, 6)
    n.sub:SetPoint("RIGHT", -5, 0)
    n.sub:SetJustifyH("LEFT")
    n.sub:SetWordWrap(false)

    local hl = n:CreateTexture(nil, "HIGHLIGHT")
    hl:SetAllPoints()
    hl:SetColorTexture(1, 1, 1, 0.08)

    -- Pulsing outline for "next step"
    n.glow = n:CreateTexture(nil, "OVERLAY")
    n.glow:SetPoint("TOPLEFT", -3, 3)
    n.glow:SetPoint("BOTTOMRIGHT", 3, -3)
    n.glow:SetColorTexture(1, 0.85, 0.2, 0.25)
    n.glow:Hide()
    local ag = n.glow:CreateAnimationGroup()
    ag:SetLooping("BOUNCE")
    local a = ag:CreateAnimation("Alpha")
    a:SetFromAlpha(0.15)
    a:SetToAlpha(0.9)
    a:SetDuration(0.8)
    n.glowAnim = ag

    n:SetScript("OnEnter", function(self) if QCB.ShowQuestTooltip then QCB.ShowQuestTooltip(self, self.questId, true) end end)
    n:SetScript("OnLeave", function() GameTooltip:Hide() end)
    n:SetScript("OnClick", function(self, button)
        if button == "RightButton" then
            if QCB.ShowQuestMenu then QCB.ShowQuestMenu(self.questId) end
        elseif IsShiftKeyDown() then
            if QCB.ShowWowhead then QCB.ShowWowhead(self.questId) end
        elseif button == "LeftButton" then
            QCB.ShowOnMap(self.questId)
        end
    end)
    return n
end

local function AcquireCanvas(parent)
    for _, c in ipairs(canvasPool) do
        if not c.inUse then
            c.inUse = true
            c:SetParent(parent)
            c:Show()
            return c
        end
    end
    local c = CreateFrame("Frame", nil, parent)
    c.nodes, c.lines = {}, {}
    c.inUse = true
    table.insert(canvasPool, c)
    return c
end

function Diagram.ReleaseAll()
    for _, c in ipairs(canvasPool) do
        c.inUse = false
        c:Hide()
        c:ClearAllPoints()
    end
end

local function StyleNode(n, id, chain, nextId, zoneId)
    local q = QCB.quests[id]
    local status = QCB.Status(id)
    local look = LOOK[status] or LOOK[ST.LOCKED]
    n.questId = id
    n:SetBackdropColor(unpack(look.bg))
    n:SetBackdropBorderColor(look.border[1], look.border[2], look.border[3], 1)
    n.icon:SetTexture(look.icon)
    n.icon:SetDesaturated(look.desat and true or false)
    if look.tint then n.icon:SetVertexColor(unpack(look.tint)) else n.icon:SetVertexColor(1, 1, 1) end

    local optional = q.breadcrumbFor and "|cff8080ff*|r " or ""
    n.name:SetText(optional .. q.name)
    local faded = (status == ST.DONE or status == ST.SKIPPED)
    n.name:SetTextColor(faded and 0.75 or 1, faded and 0.75 or 1, faded and 0.75 or 1)

    local sub
    if status == ST.LOWLEVEL then
        sub = ("|cffff9933Needs level %d|r"):format(q.req)
    elseif q.zone and q.zone ~= zoneId then
        sub = ("Lv %d  -  %s"):format(q.level, QCB.ZoneName(q.zone))
    else
        local info = QCB.StarterInfo(id)
        sub = ("Lv %d  -  %s"):format(q.level, info and info.name or "?")
    end
    n.sub:SetText(sub)
    n:SetAlpha((q.zone and q.zone ~= zoneId and not faded) and 0.8 or 1)

    if id == nextId then
        n.glow:Show()
        n.glowAnim:Play()
    else
        n.glowAnim:Stop()
        n.glow:Hide()
    end
end

local EDGE_DONE = { 0.35, 0.85, 0.35, 0.9 }
local EDGE_OPEN = { 0.55, 0.55, 0.55, 0.7 }
local EDGE_CRUMB = { 0.50, 0.50, 1.00, 0.8 }

-- Draws a chain into `parent` (a scroll child). Returns the canvas, its height in parent units and
-- its scale. The caller anchors it; anchor offsets on a scaled frame are in its own units (divide by scale).
function Diagram.Draw(parent, chain, availableWidth, nextId, zoneId)
    local canvas = AcquireCanvas(parent)
    local positions, width, height, edges = Diagram.Layout(chain)

    local scale = 1
    if width > availableWidth then scale = math.max(MIN_SCALE, availableWidth / width) end
    canvas:SetScale(scale)
    canvas:SetSize(math.max(width, availableWidth / scale), height)

    -- Centre the diagram horizontally inside the available width
    local offsetX = math.max(0, (availableWidth / scale - width) / 2)

    for _, n in ipairs(canvas.nodes) do n:Hide() end
    for _, l in ipairs(canvas.lines) do l:Hide() end

    local nodeFor, i = {}, 0
    for _, id in ipairs(chain.quests) do
        i = i + 1
        local n = canvas.nodes[i]
        if not n then
            n = CreateNode(canvas)
            canvas.nodes[i] = n
        end
        local p = positions[id]
        n:ClearAllPoints()
        n:SetPoint("TOPLEFT", canvas, "TOPLEFT", offsetX + p.x, -p.y)
        StyleNode(n, id, chain, nextId, zoneId)
        n:Show()
        nodeFor[id] = n
    end

    for k, e in ipairs(edges) do
        local line = canvas.lines[k]
        if not line then
            line = canvas:CreateLine(nil, "BACKGROUND")
            line:SetThickness(2)
            canvas.lines[k] = line
        end
        local color
        if e.kind == "breadcrumb" then
            color = EDGE_CRUMB
        else
            local s = QCB.Status(e.from)
            color = (s == ST.DONE or s == ST.SKIPPED) and EDGE_DONE or EDGE_OPEN
        end
        line:SetColorTexture(unpack(color))
        line:SetStartPoint("BOTTOM", nodeFor[e.from], 0, 0)
        line:SetEndPoint("TOP", nodeFor[e.to], 0, 0)
        line:Show()
    end

    return canvas, height * scale, scale
end
