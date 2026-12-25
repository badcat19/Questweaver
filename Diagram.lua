-- Questweaver - chain diagram
-- Draws one quest chain as a top-to-bottom flow: every step of the chain is a row, quests at the
-- same step sit side by side, and lines connect each quest to the quests it unlocks.

local ADDON, ns = ...
local QCB = ns.QCB
local ST = QCB.ST

local Diagram = {}
QCB.Diagram = Diagram

local NODE_W, NODE_H = 170, 40
local REWARD_H, REWARD_PAD = 18, 4 -- a line of the reward box under the last quest of a chain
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

-- The dark look: near-black boxes, the status on the edge and the icon
local MONO = {}
for status, look in pairs(LOOK) do
    local e = look.border
    local bg = (status == ST.READY or status == ST.ACTIVE) and 0.15 or status == ST.AVAILABLE and 0.12 or 0.08
    MONO[status] = { bg = { bg, bg, bg, 0.95 }, border = { e[1] * 0.8, e[2] * 0.8, e[3] * 0.8 } }
end

local BACKDROP = {
    bgFile = "Interface\\Buttons\\WHITE8X8",
    edgeFile = "Interface\\Buttons\\WHITE8X8",
    edgeSize = 1,
    insets = { left = 1, right = 1, top = 1, bottom = 1 },
}

----------------------------------------------------------------------------------------------
-- Layout (pure data, no frames)
----------------------------------------------------------------------------------------------

-- Returns positions[id] = {x, y}, width, height, edges = {{from, to, kind}}, ends = { [id] = true }
-- rewardsOf(id) = how many reward lines go under a quest nothing follows (nil: none)
function Diagram.Layout(chain, rewardsOf)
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

    -- the last quests of the chain, and the room their rewards take
    local ends, extra = {}, {}
    for _, id in ipairs(chain.quests) do ends[id] = true end
    for _, e in ipairs(edges) do ends[e.from] = nil end
    for id in pairs(ends) do
        local n = rewardsOf and rewardsOf(id) or 0
        if n > 0 then extra[id] = n * REWARD_H + REWARD_PAD * 2 end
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

    local positions = {}
    local y = PAD
    for d = 0, maxDepth do
        local row = rows[d] or {}
        local rowW = #row * NODE_W + (#row - 1) * H_GAP
        local x0 = (width - rowW) / 2
        local rowH = NODE_H
        for i, id in ipairs(row) do
            positions[id] = { x = x0 + (i - 1) * (NODE_W + H_GAP), y = y }
            rowH = math.max(rowH, NODE_H + (extra[id] or 0))
        end
        y = y + rowH + V_GAP
    end
    return positions, width, y - V_GAP + PAD, edges, ends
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
    n.icon.item = true -- (keeps its color in the dark look)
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

    -- a quest on the way that also gives something: the reward's icon
    n.gift = n:CreateTexture(nil, "ARTWORK")
    n.gift.item = true
    n.gift:SetSize(16, 16)
    n.gift:SetPoint("TOPRIGHT", -4, -4)
    n.gift:SetTexCoord(0.08, 0.92, 0.08, 0.92)
    n.gift:Hide()

    local hl = n:CreateTexture(nil, "HIGHLIGHT")
    hl:SetAllPoints()
    QCB.Fill(hl, 1, 1, 1, 0.08)

    -- Pulsing outline for "next step"
    n.glow = n:CreateTexture(nil, "OVERLAY")
    n.glow:SetPoint("TOPLEFT", -3, 3)
    n.glow:SetPoint("BOTTOMRIGHT", 3, -3)
    QCB.Fill(n.glow, 1, 0.85, 0.2, 0.25)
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

-- The rewards of a chain's last quest, right under it: icon and name, one line each
local function CreateRewardBox(canvas)
    local box = CreateFrame("Frame", nil, canvas, "BackdropTemplate")
    box:SetWidth(NODE_W)
    box:SetBackdrop(BACKDROP)
    box.rows = {}
    return box
end

local function RewardRow(box, i)
    local r = box.rows[i]
    if r then return r end
    r = CreateFrame("Button", nil, box)
    r:SetSize(NODE_W - 4, REWARD_H)
    r:SetPoint("TOPLEFT", 2, -(REWARD_PAD + (i - 1) * REWARD_H))
    r:RegisterForClicks("LeftButtonUp", "RightButtonUp")
    r.icon = r:CreateTexture(nil, "ARTWORK")
    r.icon.item = true
    r.icon:SetSize(15, 15)
    r.icon:SetPoint("LEFT", 5, 0)
    r.icon:SetTexCoord(0.08, 0.92, 0.08, 0.92)
    r.name = r:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    r.name:SetPoint("LEFT", 25, 0)
    r.name:SetPoint("RIGHT", -3, 0)
    r.name:SetJustifyH("LEFT")
    r.name:SetWordWrap(false)
    local hl = r:CreateTexture(nil, "HIGHLIGHT")
    hl:SetAllPoints()
    QCB.Fill(hl, 1, 1, 1, 0.1)
    r:SetScript("OnEnter", function(self)
        GameTooltip:SetOwner(self, "ANCHOR_RIGHT")
        GameTooltip:SetItemByID(self.itemId)
        GameTooltip:AddLine(" ")
        GameTooltip:AddLine("Reward from: " .. QCB.QuestName(self.questId), 1, 0.82, 0)
        if not self.usable then GameTooltip:AddLine("Your class can't use this", 0.6, 0.6, 0.6) end
        if QCB.Journey and QCB.UseJourney() then
            GameTooltip:AddLine("Click: add to your journey", 0.5, 0.5, 0.5)
        end
        GameTooltip:Show()
    end)
    r:SetScript("OnLeave", function() GameTooltip:Hide() end)
    r:SetScript("OnClick", function(self)
        if QCB.Journey and QCB.UseJourney() and QCB.ShowQuestMenu then QCB.ShowQuestMenu(self.questId, self) end
    end)
    box.rows[i] = r
    return r
end

local function FillRewardBox(box, id, list, edge)
    box:SetHeight(#list * REWARD_H + REWARD_PAD * 2)
    box:SetBackdropColor(0.04, 0.04, 0.04, 0.92)
    box:SetBackdropBorderColor(edge[1], edge[2], edge[3], 0.55)
    for _, r in ipairs(box.rows) do r:Hide() end
    for i, it in ipairs(list) do
        local r = RewardRow(box, i)
        r.itemId, r.questId, r.usable = it.itemId, id, it.usable
        r.icon:SetTexture(it.icon)
        local c = it.quality and ITEM_QUALITY_COLORS and ITEM_QUALITY_COLORS[it.quality]
        r.name:SetText((c and c.hex or "") .. it.name .. (c and "|r" or ""))
        r:SetAlpha(it.usable and 1 or 0.45)
        r:Show()
    end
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
    c.nodes, c.lines, c.boxes = {}, {}, {}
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
    local paint = QCB.Mono() and (MONO[status] or MONO[ST.LOCKED]) or look
    n.questId, n.edge = id, paint.border
    n:SetBackdropColor(unpack(paint.bg))
    n:SetBackdropBorderColor(paint.border[1], paint.border[2], paint.border[3], 1)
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
    local rewards = {}
    local function RewardsOf(id)
        if not rewards[id] then rewards[id] = QCB.Rewards and QCB.Rewards.For and QCB.Rewards.For(id) or {} end
        return #rewards[id]
    end
    local positions, width, height, edges, ends = Diagram.Layout(chain, RewardsOf)

    local scale = 1
    if width > availableWidth then scale = math.max(MIN_SCALE, availableWidth / width) end
    canvas:SetScale(scale)
    canvas:SetSize(math.max(width, availableWidth / scale), height)

    -- Centre the diagram horizontally inside the available width
    local offsetX = math.max(0, (availableWidth / scale - width) / 2)

    for _, n in ipairs(canvas.nodes) do n:Hide() end
    for _, l in ipairs(canvas.lines) do l:Hide() end
    for _, b in ipairs(canvas.boxes) do b:Hide() end
    local nBox = 0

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
        local gift = RewardsOf(id) > 0 and rewards[id] or nil
        n.gift:SetShown(gift ~= nil and not ends[id])
        n.name:SetPoint("RIGHT", (gift and not ends[id]) and -23 or -5, 0)
        if gift and not ends[id] then
            n.gift:SetTexture(gift[1].icon)
        elseif gift then
            nBox = nBox + 1
            local box = canvas.boxes[nBox]
            if not box then box = CreateRewardBox(canvas); canvas.boxes[nBox] = box end
            box:ClearAllPoints()
            box:SetPoint("TOPLEFT", canvas, "TOPLEFT", offsetX + p.x, -(p.y + NODE_H - 1))
            FillRewardBox(box, id, gift, n.edge)
            box:Show()
        end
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
        QCB.Fill(line, unpack(color))
        line:SetStartPoint("BOTTOM", nodeFor[e.from], 0, 0)
        line:SetEndPoint("TOP", nodeFor[e.to], 0, 0)
        line:Show()
    end

    return canvas, height * scale, scale
end
