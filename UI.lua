-- Questweaver - main window

local ADDON, ns = ...
local QCB = ns.QCB
local ST = QCB.ST
local Diagram = QCB.Diagram

local FRAME_W, FRAME_H = 1000, 730
local ZONE_W = 210
local CONTENT_W = FRAME_W - ZONE_W - 70
local GOLD = "|cffe6b84c"

local STATUS_LABEL = {
    [ST.DONE] = "|cff40ff40Done|r",
    [ST.SKIPPED] = "|cff808080Skipped|r",
    [ST.READY] = "|cffffff00Turn in|r",
    [ST.ACTIVE] = "|cffffd100In log|r",
    [ST.AVAILABLE] = "|cff33ccffAvailable|r",
    [ST.LOWLEVEL] = "|cffff9933Level %d|r",
    [ST.LOCKED] = "|cff808080Locked|r",
}

local CHAIN_COLOR = {
    complete = "|cff40ff40",
    progress = "|cffffd100",
    available = "|cffffffff",
    later = "|cff9d9d9d",
}

local function StatusLabel(id)
    local s = QCB.Status(id)
    if s == ST.LOWLEVEL then
        local q = QCB.quests and QCB.quests[id]
        return STATUS_LABEL[s]:format(q and q.req or 0)
    end
    return STATUS_LABEL[s]
end
QCB.StatusLabel = StatusLabel

local function LevelColor(level)
    if GetQuestDifficultyColor then
        local c = GetQuestDifficultyColor(level)
        if c then return ("|cff%02x%02x%02x"):format(c.r * 255, c.g * 255, c.b * 255) end
    end
    return "|cffffffff"
end

----------------------------------------------------------------------------------------------
-- Shared: Wowhead popup and quest tooltip
----------------------------------------------------------------------------------------------

StaticPopupDialogs["QUESTWEAVER_START_OVER"] = {
    text = "Start your journey over?\n\nEverything you added (goals, dungeons, endgame goals, zones) is taken out and your journey is planned again from where you are. Your quests stay in your quest log.",
    button1 = YES or "Yes",
    button2 = NO or "No",
    OnAccept = function() if QCB.Journey then QCB.Journey.StartOver(); QCB.Refresh() end end,
    timeout = 0,
    whileDead = true,
    hideOnEscape = true,
}

StaticPopupDialogs["QUESTWEAVER_WOWHEAD"] = {
    text = "Wowhead link (Ctrl+C to copy):",
    button1 = OKAY or "OK",
    hasEditBox = true,
    editBoxWidth = 320,
    OnShow = function(self, data)
        data = data or self.data
        local eb = self.editBox or self.EditBox
        if eb then eb:SetText(data or ""); eb:HighlightText(); eb:SetFocus() end
    end,
    EditBoxOnEscapePressed = function(self) self:GetParent():Hide() end,
    EditBoxOnEnterPressed = function(self) self:GetParent():Hide() end,
    timeout = 0,
    whileDead = true,
    hideOnEscape = true,
}

function QCB.ShowWowhead(id)
    StaticPopup_Show("QUESTWEAVER_WOWHEAD", nil, nil, "https://www.wowhead.com/classic/quest=" .. id)
end

-- Right-click on a quest anywhere (chains, search, diagram): on your route already: do it next;
-- else add it (and what it needs first) to your journey. Shift: do it next.
function QCB.AddToJourney(id)
    local J = QCB.Journey
    if not (J and id) or not QCB.UseJourney() then return end
    local s = QCB.Status(id)
    if s == ST.DONE or s == ST.SKIPPED then
        QCB.Print(("You've already done %s."):format(QCB.QuestName(id)))
        return
    end
    if J.PlannedStep and J.PlannedStep(id) then
        J.MoveQuest(id, "next")
        QCB.Print(("%s: you do it next."):format(QCB.QuestName(id)))
    else
        J.AddGoal(id, IsShiftKeyDown() and "next" or "fits")
    end
    QCB.Refresh()
end

-- Add quests as goals (skipping done ones); says how many went in
local function AddGoals(ids, itemId, mode)
    local J = QCB.Journey
    for _, g in ipairs(ids) do
        if not QCB.IsCompleted(g) then J.AddGoal(g, mode or "fits", itemId) end
    end
    QCB.Refresh()
end

-- Right-click menu on a quest (chains, search, diagram): this quest, its whole chain, or one of
-- the chain's rewards. The "Add to journey" button on a chain opens it too (chain and rewards).
local qmenu
local function QuestMenuFrame()
    if qmenu then return qmenu end
    local m = CreateFrame("Frame", "QuestweaverQuestMenu", UIParent, BackdropTemplateMixin and "BackdropTemplate" or nil)
    m:SetFrameStrata("DIALOG")
    m:EnableMouse(true)
    m:SetClampedToScreen(true)
    m:Hide()
    if m.SetBackdrop then
        m:SetBackdrop({ bgFile = "Interface\\Buttons\\WHITE8x8", edgeFile = "Interface\\Tooltips\\UI-Tooltip-Border",
            edgeSize = 12, insets = { left = 3, right = 3, top = 3, bottom = 3 } })
        m:SetBackdropColor(0.05, 0.04, 0.03, 0.96)
        m:SetBackdropBorderColor(0.8, 0.63, 0.27, 1)
    end
    m.title = m:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
    m.title:SetPoint("TOPLEFT", 8, -7)
    m.title:SetJustifyH("LEFT")
    m.title:SetWordWrap(false)
    m.buttons = {}
    m:SetScript("OnShow", function(self) self.shownAt = GetTime() end)
    if m.RegisterEvent and pcall(m.RegisterEvent, m, "GLOBAL_MOUSE_DOWN") then
        m:SetScript("OnEvent", function(self)
            if self:IsShown() and GetTime() - (self.shownAt or 0) > 0.2 and not self:IsMouseOver() then self:Hide() end
        end)
    end
    m:SetScript("OnUpdate", function(self)
        if GetTime() - (self.shownAt or 0) > 0.2 and (IsMouseButtonDown("LeftButton") or IsMouseButtonDown("RightButton"))
            and not self:IsMouseOver() then
            self:Hide()
        end
    end)
    table.insert(UISpecialFrames, "QuestweaverQuestMenu")
    qmenu = m
    return m
end

local function MenuButton(m, i)
    local b = m.buttons[i]
    if b then return b end
    b = CreateFrame("Button", nil, m)
    b:SetHeight(20)
    b:SetHighlightTexture("Interface\\QuestFrame\\UI-QuestTitleHighlight", "ADD")
    b.icon = b:CreateTexture(nil, "ARTWORK")
    b.icon:SetSize(16, 16)
    b.icon:SetPoint("LEFT", 4, 0)
    b.text = b:CreateFontString(nil, "OVERLAY", "GameFontHighlight")
    b.text:SetJustifyH("LEFT")
    b.text:SetWordWrap(false)
    b:SetScript("OnClick", function(self)
        m:Hide()
        if self.run then self.run() end
    end)
    b:SetScript("OnEnter", function(self)
        if not self.itemId then return end
        GameTooltip:SetOwner(self, "ANCHOR_RIGHT")
        GameTooltip:SetItemByID(self.itemId)
        GameTooltip:Show()
    end)
    b:SetScript("OnLeave", function() GameTooltip:Hide() end)
    m.buttons[i] = b
    return b
end

function QCB.ShowQuestMenu(id, anchor, chain)
    local J = QCB.Journey
    if not (J and id) then return end
    if not QCB.UseJourney() then
        QCB.Print("Switch \"Level with\" to Journey in the options to add quests to a journey.")
        return
    end
    local items = {}
    local done = QCB.IsCompleted(id) or QCB.Status(id) == ST.SKIPPED
    local list, ends
    if chain then
        -- the whole chain: from every quest that starts it
        list, ends = chain.quests, {}
        local seen = {}
        local inChain, later = {}, {}
        for _, c in ipairs(chain.quests) do inChain[c] = true end
        for _, c in ipairs(chain.quests) do
            local cq = QCB.quests[c]
            for _, l in ipairs({ cq.preGroup or {}, cq.preSingle or {} }) do
                for _, pq in ipairs(l) do if inChain[pq] then later[c] = true end end
            end
            if cq.next and cq.next ~= c then later[cq.next] = true end
        end
        for _, c in ipairs(chain.quests) do
            if not later[c] then
                local _, e = QCB.ChainFrom(c)
                for _, x in ipairs(e) do if not seen[x] then seen[x] = true; ends[#ends + 1] = x end end
            end
        end
    else
        if J.PlannedStep and J.PlannedStep(id) then
            items[#items + 1] = { text = "Do this next", run = function() QCB.AddToJourney(id) end }
        elseif not done and not (J.IsGoal and J.IsGoal(id)) then
            items[#items + 1] = { text = "Add this quest", run = function() AddGoals({ id }) end }
        end
        list, ends = QCB.ChainFrom(id)
    end
    local openEnds = {}
    for _, e in ipairs(ends) do
        if (chain or e ~= id) and not QCB.IsCompleted(e) and not (J.IsGoal and J.IsGoal(e)) then
            openEnds[#openEnds + 1] = e
        end
    end
    if #openEnds > 0 then
        local left = 0
        for _, c in ipairs(list) do if not QCB.IsCompleted(c) then left = left + 1 end end
        items[#items + 1] = { text = ("Add the whole chain (%d quests)"):format(left),
                              run = function() AddGoals(openEnds, nil, "next") end } -- (stays on top)
    end
    local gear = QCB.Rewards and QCB.Rewards.GearOf and QCB.Rewards.GearOf(list) or {}
    local shown = 0
    for _, g in ipairs(gear) do
        if shown < 8 and not QCB.IsCompleted(g.questId) and QCB.Status(g.questId) ~= ST.SKIPPED
            and not (J.IsGoal and J.IsGoal(g.questId)) then
            shown = shown + 1
            local name, _, quality = QCB.Rewards.ItemDisplay(g.itemId)
            local color = quality and ITEM_QUALITY_COLORS and ITEM_QUALITY_COLORS[quality]
            local label = (color and color.hex or "") .. name .. (color and "|r" or "")
            if g.questId ~= id then
                label = label .. " |cff9d9d9d(" .. QCB.QuestName(g.questId) .. ")|r"
            end
            items[#items + 1] = { text = "Get " .. label, icon = g.icon, itemId = g.itemId,
                                  run = function() AddGoals({ g.questId }, g.itemId) end }
        end
    end
    if #items == 0 then
        if chain or QCB.IsCompleted(id) then
            QCB.Print(chain and ("%s: all of it is done or already in your journey."):format(chain.title)
                or ("You've already done %s."):format(QCB.QuestName(id)))
        else
            QCB.Print(("%s is already in your journey."):format(QCB.QuestName(id)))
        end
        return
    end
    local m = QuestMenuFrame()
    m.title:SetText(GOLD .. (chain and chain.title or QCB.QuestName(id)) .. "|r")
    local width = m.title:GetStringWidth() + 16
    for i, it in ipairs(items) do
        local b = MenuButton(m, i)
        b.run, b.itemId = it.run, it.itemId
        b.icon:SetShown(it.icon ~= nil)
        b.icon.item = true
        if it.icon then b.icon:SetTexture(it.icon) end
        b.text:ClearAllPoints()
        b.text:SetPoint("LEFT", it.icon and 24 or 4, 0)
        b.text:SetText(it.text)
        width = math.max(width, b.text:GetStringWidth() + (it.icon and 24 or 4) + 20)
        b:ClearAllPoints()
        b:SetPoint("TOPLEFT", 6, -6 - i * 21)
        b:Show()
    end
    for i = #items + 1, #m.buttons do m.buttons[i]:Hide() end
    width = math.min(math.max(width, 180), 420)
    for i = 1, #items do m.buttons[i]:SetWidth(width - 12); m.buttons[i].text:SetPoint("RIGHT", -4, 0) end
    m.title:SetWidth(width - 16)
    m:SetSize(width, 14 + (#items + 1) * 21)
    m:ClearAllPoints()
    if anchor then
        m:SetPoint("TOPRIGHT", anchor, "BOTTOMRIGHT", 0, -2)
    else
        local x, y = GetCursorPosition()
        local scale = UIParent:GetEffectiveScale()
        m:SetPoint("TOPLEFT", UIParent, "BOTTOMLEFT", x / scale, y / scale)
    end
    m:Show()
end

-- The journey's view of a quest, for tooltips
local function JourneyTipLine(id)
    local J = QCB.Journey
    if not J or not QCB.UseJourney() then return nil end
    if J.IsGoal and J.IsGoal(id) then return "Your journey goal", 1, 0.69, 0.25 end
    local n = J.PlannedStep and J.PlannedStep(id)
    if n then return ("On your journey: in %d step%s"):format(n, n == 1 and "" or "s"), 1, 0.69, 0.25 end
    return nil
end

function QCB.ShowQuestTooltip(owner, id, clickHints)
    local q = QCB.quests and QCB.quests[id]
    GameTooltip:SetOwner(owner, "ANCHOR_RIGHT")
    if not q then
        GameTooltip:AddLine(QCB.QuestName(id), 1, 0.82, 0)
        GameTooltip:AddLine("Starts: " .. QCB.StarterText(id), 0.8, 0.8, 0.8, true)
        GameTooltip:Show()
        return
    end
    GameTooltip:AddLine(q.name, 1, 0.82, 0)
    GameTooltip:AddLine(("Quest level %d   Requires level %d   (ID %d)"):format(q.level, q.req, id), 1, 1, 1)
    GameTooltip:AddLine("Status: " .. StatusLabel(id), 1, 1, 1)
    if QCB.blockReason[id] then
        GameTooltip:AddLine("Not offered: " .. QCB.blockReason[id], 1, 0.5, 0.3, true)
    end
    GameTooltip:AddLine("Starts: " .. QCB.StarterText(id), 0.8, 0.8, 0.8, true)
    local function names(list)
        local out = {}
        for _, pid in ipairs(list or {}) do
            local pq = QCB.quests[pid]
            if pq then
                local done = QCB.Status(pid) == ST.DONE
                table.insert(out, (done and "|cff40ff40" or "|cffff6060") .. pq.name .. "|r")
            end
        end
        return table.concat(out, ", ")
    end
    if q.preGroup then GameTooltip:AddLine("Requires all of: " .. names(q.preGroup), 1, 1, 1, true) end
    if q.preSingle then GameTooltip:AddLine("Requires one of: " .. names(q.preSingle), 1, 1, 1, true) end
    if q.breadcrumbFor then
        GameTooltip:AddLine("Optional breadcrumb - leads you to: " .. QCB.quests[q.breadcrumbFor].name, 0.6, 0.6, 1, true)
    end
    if q.repeatable then GameTooltip:AddLine("Repeatable", 0.5, 0.8, 1) end
    if q.zone and QCB.db and q.zone ~= QCB.db.lastZone then
        GameTooltip:AddLine("Zone: " .. QCB.ZoneName(q.zone), 0.8, 0.8, 0.8)
    end
    if QCB.Guide and QCB.UseRXP() and QCB.Guide.IsGuideQuest(id) then
        GameTooltip:AddLine("Part of your current RestedXP guide", 0.4, 1, 0.4)
    end
    local gifts = QCB.Rewards and QCB.Rewards.For and QCB.Rewards.For(id) or {}
    if #gifts > 0 then
        GameTooltip:AddLine(#gifts == 1 and "Reward:" or "Rewards:", 1, 0.82, 0)
        for _, it in ipairs(gifts) do
            local c = it.quality and ITEM_QUALITY_COLORS and ITEM_QUALITY_COLORS[it.quality]
            local v = it.usable and 1 or 0.55
            GameTooltip:AddLine(("|T%s:14:14:0:0:64:64:5:59:5:59|t %s"):format(it.icon, it.name),
                it.usable and c and c.r or v, it.usable and c and c.g or v, it.usable and c and c.b or v)
        end
    end
    local jl, jr, jg, jb = JourneyTipLine(id)
    if jl then GameTooltip:AddLine(jl, jr, jg, jb) end
    GameTooltip:AddLine(" ")
    if clickHints then GameTooltip:AddLine("Click: show quest giver on map", 0.5, 0.5, 0.5) end
    if QCB.Journey and QCB.UseJourney() then
        GameTooltip:AddLine("Right-click: add to your journey", 0.5, 0.5, 0.5)
    end
    GameTooltip:AddLine("Shift-click: Wowhead link", 0.5, 0.5, 0.5)
    GameTooltip:Show()
end

----------------------------------------------------------------------------------------------
-- Main frame
----------------------------------------------------------------------------------------------

-- Look: a gold-edged dark frame with a round portrait, a header band with game art behind the
-- title, a darkened parchment behind the content and an icon rail outside the right edge. Only
-- the game's own textures are used; each has a plain fallback if the client lacks it.
local TITLE_H, HERO_H = 26, 92
local ROW_Y = -(TITLE_H + HERO_H + 8)  -- the row of buttons under the header band

local f = CreateFrame("Frame", "QuestweaverFrame", UIParent, BackdropTemplateMixin and "BackdropTemplate" or nil)
f:SetSize(FRAME_W, FRAME_H)
f:SetPoint("CENTER")
f:SetFrameStrata("HIGH")
f:SetMovable(true)
f:EnableMouse(true)
f:RegisterForDrag("LeftButton")
f:SetScript("OnDragStart", f.StartMoving)
f:SetScript("OnDragStop", f.StopMovingOrSizing)
f:SetClampedToScreen(true)
f:Hide()
table.insert(UISpecialFrames, "QuestweaverFrame")
QCB.frame = f
if f.SetBackdrop then
    f:SetBackdrop({ bgFile = "Interface\\Buttons\\WHITE8x8", edgeFile = "Interface\\Tooltips\\UI-Tooltip-Border",
        edgeSize = 16, insets = { left = 4, right = 4, top = 4, bottom = 4 } })
    f:SetBackdropColor(0.05, 0.04, 0.03, 0.97)
    f:SetBackdropBorderColor(0.8, 0.63, 0.27, 1)
end

-- Title bar
local titleBar = f:CreateTexture(nil, "BORDER")
QCB.Fill(titleBar, 0.1, 0.07, 0.04, 1)
titleBar:SetPoint("TOPLEFT", 5, -5)
titleBar:SetPoint("TOPRIGHT", -5, -5)
titleBar:SetHeight(TITLE_H - 5)
local titleLine = f:CreateTexture(nil, "BORDER")
QCB.Fill(titleLine, 0.8, 0.63, 0.27, 0.8)
titleLine:SetPoint("TOPLEFT", titleBar, "BOTTOMLEFT")
titleLine:SetPoint("TOPRIGHT", titleBar, "BOTTOMRIGHT")
titleLine:SetHeight(1)

local version = (C_AddOns and C_AddOns.GetAddOnMetadata and C_AddOns.GetAddOnMetadata(ADDON, "Version"))
    or (GetAddOnMetadata and GetAddOnMetadata(ADDON, "Version")) or ""
local title = f:CreateFontString(nil, "OVERLAY", "GameFontNormal")
title:SetPoint("TOP", 0, -9)
title:SetText(GOLD .. "Questweaver " .. version .. "|r")

local closeBtn = CreateFrame("Button", nil, f, "UIPanelCloseButton")
closeBtn:SetPoint("TOPRIGHT", 0, 0)
closeBtn:SetScript("OnClick", function() f:Hide() end)

-- Round portrait over the top-left corner (same ring as the minimap button, scaled up)
local portrait = CreateFrame("Frame", nil, f)
portrait:SetSize(64, 64)
portrait:SetPoint("TOPLEFT", -16, 16)
portrait:SetFrameLevel(f:GetFrameLevel() + 10)
do
    local k = 64 / 31
    local bg = portrait:CreateTexture(nil, "BACKGROUND")
    bg:SetTexture("Interface\\Minimap\\UI-Minimap-Background")
    bg:SetSize(20 * k, 20 * k)
    bg:SetPoint("TOPLEFT", 7 * k, -5 * k)
    local icon = portrait:CreateTexture(nil, "ARTWORK")
    icon:SetTexture(QCB.EMBLEM)
    icon:SetSize(18 * k, 18 * k)
    icon:SetPoint("TOPLEFT", 7 * k, -6 * k)
    local ring = portrait:CreateTexture(nil, "OVERLAY")
    ring:SetTexture("Interface\\Minimap\\MiniMap-TrackingBorder")
    ring:SetSize(53 * k, 53 * k)
    ring:SetPoint("TOPLEFT")
end

-- Header band: game art behind the zone title (a loading screen of the continent you're
-- looking at), darkened so the text reads. Plain dark when the art is off or missing.
local heroArt = f:CreateTexture(nil, "BACKGROUND", nil, 1)
heroArt:SetPoint("TOPLEFT", 5, -TITLE_H)
heroArt:SetPoint("TOPRIGHT", -5, -TITLE_H)
heroArt:SetHeight(HERO_H)
local heroShade = f:CreateTexture(nil, "BACKGROUND", nil, 2)
QCB.Fill(heroShade, 0, 0, 0, 0.45)
heroShade:SetAllPoints(heroArt)
local heroLine = f:CreateTexture(nil, "BORDER")
QCB.Fill(heroLine, 0.8, 0.63, 0.27, 0.5)
heroLine:SetPoint("TOPLEFT", heroArt, "BOTTOMLEFT")
heroLine:SetPoint("TOPRIGHT", heroArt, "BOTTOMRIGHT")
heroLine:SetHeight(1)

-- Header background: the Scholomance loading screen, cropped to the band keeping its
-- proportions (aspect = width / height of the picture, cy = which height to centre on). The
-- others are only fallbacks for a client that lacks it ("tile" textures repeat at their real size).
local HERO_ART = {
    { name = "Scholomance", path = "Interface\\Glues\\LoadingScreens\\LoadScreenScholomance", aspect = 4 / 3, cy = 0.45, dim = 0.55 },
    { name = "Dark rock", path = "Interface\\FrameGeneral\\UI-Background-Rock", tile = 256, dim = 0.7 },
    { name = "Dark stone", path = "Interface\\DialogFrame\\UI-DialogBox-Background-Dark", tile = 64, dim = 1 },
}
-- Does the client have this file? SetTexture says yes even for missing files, so ask for the
-- file's id instead (nil when it doesn't exist). Without that function: assume it's there.
local function FileExists(path)
    if GetFileIDFromPath then return GetFileIDFromPath(path) ~= nil end
    return true
end

-- Try textures in order; skip files the client doesn't have
local function SetFirstTexture(tex, paths)
    for _, p in ipairs(paths) do
        if FileExists(p) and tex:SetTexture(p) ~= false then return p end
    end
    return nil
end

local function ApplyArt(tex, art, w, h)
    if art.tile then
        if tex:SetTexture(art.path, "REPEAT", "REPEAT") == false then return false end
        tex:SetHorizTile(true)
        tex:SetVertTile(true)
        tex:SetTexCoord(0, w / art.tile, 0, h / art.tile)
    else
        if tex:SetTexture(art.path) == false then return false end
        tex:SetHorizTile(false)
        tex:SetVertTile(false)
        local frac = (h / w) * art.aspect -- share of the picture's height that keeps its proportions
        local top = math.max(0, math.min(1 - frac, art.cy - frac / 2))
        tex:SetTexCoord(0, 1, top, top + frac)
    end
    tex:SetVertexColor(art.dim, art.dim, art.dim)
    return true
end

-- The backgrounds this client has (checked once)
local available
local function AvailableArt()
    if available then return available end
    available = {}
    local probe = f:CreateTexture(nil, "BACKGROUND")
    probe:Hide()
    for _, art in ipairs(HERO_ART) do
        if FileExists(art.path) then table.insert(available, art) end
    end
    return available
end

local heroArtKey
local function UpdateHeroArt()
    local off = QCB.db and (QCB.db.backgroundArt == false or QCB.Mono())
    local key = off and "off" or "on"
    if key == heroArtKey then return end
    heroArtKey = key
    local art = (not off) and AvailableArt()[1] or nil
    if art and ApplyArt(heroArt, art, FRAME_W - 10, HERO_H) then
        QCB.heroArtUsed = art.name
    else
        heroArt:SetTexCoord(0, 1, 0, 1)
        QCB.Fill(heroArt, 0.07, 0.07, 0.08, 1)
        QCB.heroArtUsed = "none"
    end
end
QCB.UpdateHeroArt = function() heroArtKey = nil; UpdateHeroArt() end

local zoneTitle = f:CreateFontString(nil, "OVERLAY", "GameFontNormalLarge")
zoneTitle:SetFont(STANDARD_TEXT_FONT or "Fonts\\FRIZQT__.TTF", 22, "")
zoneTitle:SetTextColor(0.96, 0.93, 0.85)
zoneTitle:SetShadowOffset(1, -1)
zoneTitle:SetPoint("TOP", 0, -(TITLE_H + 24))
zoneTitle:SetWidth(FRAME_W - 160)
zoneTitle:SetJustifyH("CENTER")
zoneTitle:SetWordWrap(false)

local summary = f:CreateFontString(nil, "OVERLAY", "GameFontHighlight")
summary:SetPoint("TOP", zoneTitle, "BOTTOM", 0, -8)
summary:SetWidth(FRAME_W - 160)
summary:SetJustifyH("CENTER")
summary:SetTextColor(0.85, 0.82, 0.74)

-- Zone view only: build a RestedXP guide for this zone (ZoneGuide.lua)
local zoneGuideBtn = CreateFrame("Button", nil, f, "UIPanelButtonTemplate")
zoneGuideBtn:SetSize(150, 22)
zoneGuideBtn:SetText("RestedXP zone guide")
zoneGuideBtn:Hide()
zoneGuideBtn:SetScript("OnClick", function()
    if QCB.ZoneGuide then QCB.ZoneGuide.Load(QCB.db.lastZone) end
end)
zoneGuideBtn:SetScript("OnEnter", function(self)
    GameTooltip:SetOwner(self, "ANCHOR_BOTTOM")
    GameTooltip:AddLine("RestedXP zone guide", 1, 0.82, 0)
    GameTooltip:AddLine("Loads a RestedXP guide with every quest in this zone you can still do, in a short route.", 1, 1, 1, true)
    GameTooltip:Show()
end)
zoneGuideBtn:SetScript("OnLeave", function() GameTooltip:Hide() end)

local function MakeCheck(label, x, getter, setter)
    local cb = CreateFrame("CheckButton", nil, f, "UICheckButtonTemplate")
    cb:SetSize(22, 22)
    cb:SetPoint("TOPRIGHT", x, ROW_Y)
    local text = cb:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    text:SetPoint("RIGHT", cb, "LEFT", -2, 0)
    text:SetText(label)
    cb:SetScript("OnShow", function(self) self:SetChecked(getter()) end)
    cb:SetScript("OnClick", function(self) setter(self:GetChecked() and true or false); QCB.Refresh() end)
    return cb
end

MakeCheck("Hide completed", -16, function() return QCB.db.hideCompleted end, function(v) QCB.db.hideCompleted = v end)
MakeCheck("Single quests", -126, function() return QCB.db.showSingles end, function(v) QCB.db.showSingles = v end)

local viewBtn = CreateFrame("Button", nil, f, "UIPanelButtonTemplate")
viewBtn:SetSize(96, 22)
viewBtn:SetPoint("TOPRIGHT", -232, ROW_Y)
local function UpdateViewText()
    viewBtn:SetText(QCB.db.view == "diagram" and "List view" or "Diagram view")
end
viewBtn:SetScript("OnShow", UpdateViewText)
viewBtn:SetScript("OnClick", function()
    QCB.db.view = (QCB.db.view == "diagram") and "list" or "diagram"
    UpdateViewText()
    QCB.Refresh()
end)

local guideBtn = CreateFrame("Button", nil, f, "UIPanelButtonTemplate")
guideBtn:SetSize(130, 22)
guideBtn:SetPoint("RIGHT", viewBtn, "LEFT", -6, 0)
zoneGuideBtn:SetPoint("RIGHT", guideBtn, "LEFT", -6, 0)
guideBtn:SetText("RestedXP check")
guideBtn:SetScript("OnClick", function() if QCB.Guide then QCB.Guide.TogglePanel() end end)
guideBtn:SetScript("OnEnter", function(self)
    GameTooltip:SetOwner(self, "ANCHOR_BOTTOM")
    GameTooltip:AddLine("RestedXP guide check", 1, 0.82, 0)
    GameTooltip:AddLine("Quests in your loaded RestedXP guide that you can't do yet or never picked up.", 1, 1, 1, true)
    GameTooltip:Show()
end)
guideBtn:SetScript("OnLeave", function() GameTooltip:Hide() end)
function QCB.UpdateGuideButton(count, available)
    -- only while you level with RestedXP's guides
    guideBtn:SetShown(QCB.UseRXP())
    if not available then
        guideBtn:SetText("RestedXP: off")
        guideBtn:Enable()
        return
    end
    guideBtn:Enable()
    if count and count > 0 then
        guideBtn:SetText(("|cffff8050RestedXP: %d to check|r"):format(count))
    else
        guideBtn:SetText("|cff40ff40RestedXP: all good|r")
    end
end
f:HookScript("OnShow", function()
    if QCB.Guide and QCB.Guide.PendingCount then
        QCB.UpdateGuideButton(QCB.Guide.PendingCount(), QCB.Guide.Available())
    end
end)

local hereBtn = CreateFrame("Button", nil, f, "UIPanelButtonTemplate")
hereBtn:SetSize(ZONE_W - 10, 22)
hereBtn:SetPoint("TOPLEFT", 14, ROW_Y)
hereBtn:SetText("Go to current zone")
hereBtn:SetScript("OnClick", function()
    local zone = QCB.PlayerZone()
    if zone and QCB.zoneById[zone] then
        QCB.db.lastZone = zone
        QCB.Refresh(true)
    else
        QCB.Print("No quest chains found for your current zone.")
    end
end)

local function MakeScroll(x, y, w, h)
    local sf = CreateFrame("ScrollFrame", nil, f, "UIPanelScrollFrameTemplate")
    sf:SetPoint("TOPLEFT", x, y)
    sf:SetSize(w, h)
    local child = CreateFrame("Frame", nil, sf)
    child:SetSize(w, 1)
    sf:SetScrollChild(child)
    return sf, child
end

local LEGEND_H = 26
-- Search box: quest name or ID. While it has text the main pane shows search results.
local searchBox
do
    local ok, box = pcall(CreateFrame, "EditBox", "QuestweaverSearchBox", f, "SearchBoxTemplate")
    if not ok or not box then box = CreateFrame("EditBox", "QuestweaverSearchBox", f, "InputBoxTemplate") end
    searchBox = box
    searchBox:SetSize(ZONE_W - 16, 20)
    searchBox:SetPoint("TOPLEFT", 20, ROW_Y - 28)
    searchBox:SetAutoFocus(false)
    searchBox:SetMaxLetters(60)
    if searchBox.Instructions then searchBox.Instructions:SetText("Search quests (name or ID)") end
    searchBox:HookScript("OnTextChanged", function(self)
        local text = (self:GetText() or ""):match("^%s*(.-)%s*$")
        local was = QCB.searchText
        QCB.searchText = (#text >= 2 or tonumber(text)) and text or nil
        if QCB.searchText ~= was then QCB.Refresh(true) end
    end)
    searchBox:SetScript("OnEscapePressed", function(self) self:SetText(""); self:ClearFocus() end)
    searchBox:SetScript("OnEnterPressed", function(self) self:ClearFocus() end)
    searchBox:HookScript("OnEnter", function(self)
        GameTooltip:SetOwner(self, "ANCHOR_RIGHT")
        GameTooltip:AddLine("Search quests", 1, 0.82, 0)
        GameTooltip:AddLine("Type part of a quest name (e.g. \"betrayed\") or a quest ID. Shows whether you've done each one, and clicking a result opens its chain.", 1, 1, 1, true)
        GameTooltip:Show()
    end)
    searchBox:HookScript("OnLeave", function() GameTooltip:Hide() end)
end

local LIST_Y = ROW_Y - 54 -- top of the zone list and of the content
local zoneScroll, zoneChild = MakeScroll(12, LIST_Y, ZONE_W - 22, FRAME_H + LIST_Y - 42)

local settingsBtn = CreateFrame("Button", nil, f, "UIPanelButtonTemplate")
settingsBtn:SetSize(ZONE_W - 10, 22)
settingsBtn:SetPoint("BOTTOMLEFT", 14, 10)
settingsBtn:SetText("Settings")
settingsBtn:SetScript("OnClick", function() if QCB.Settings then QCB.Settings.Toggle() end end)
local CONTENT_Y = ROW_Y - 32
local mainScroll, mainChild = MakeScroll(ZONE_W + 24, CONTENT_Y, CONTENT_W, FRAME_H + CONTENT_Y - 22 - LEGEND_H)

-- Panels behind the zone list (dark) and the content (parchment, darkened so the light text
-- stays readable)
local listBg = f:CreateTexture(nil, "BACKGROUND", nil, 1)
QCB.Fill(listBg, 0, 0, 0, 0.5)
listBg:SetPoint("TOPLEFT", 10, LIST_Y + 4)
listBg:SetPoint("BOTTOMRIGHT", f, "BOTTOMLEFT", ZONE_W + 6, 38)

-- Background behind the chains and diagrams: dark rock, repeating at its real size and
-- darkened so the light text and diagrams read. The others are only fallbacks for a client
-- that lacks it.
local PANEL_ART = {
    { name = "Dark rock", path = "Interface\\FrameGeneral\\UI-Background-Rock", tile = 256, dim = 0.45 },
    { name = "Dark stone", path = "Interface\\DialogFrame\\UI-DialogBox-Background-Dark", tile = 64, dim = 1 },
    { name = "Plain dark" },
}
local contentBg = f:CreateTexture(nil, "BACKGROUND", nil, 1)
contentBg:SetPoint("TOPLEFT", ZONE_W + 16, CONTENT_Y + 6)
contentBg:SetPoint("BOTTOMRIGHT", -10, LEGEND_H + 12)

local panelAvailable
local function AvailablePanels()
    if panelAvailable then return panelAvailable end
    panelAvailable = {}
    local probe = f:CreateTexture(nil, "BACKGROUND")
    probe:Hide()
    for _, art in ipairs(PANEL_ART) do
        if not art.path or FileExists(art.path) then table.insert(panelAvailable, art) end
    end
    return panelAvailable
end

local function UpdateContentBg()
    local off = QCB.db and (QCB.db.backgroundArt == false or QCB.Mono())
    local art = (not off) and AvailablePanels()[1] or nil
    local w, h = CONTENT_W + 30, FRAME_H + CONTENT_Y - 22 - LEGEND_H
    local ok = false
    if art and art.path then ok = ApplyArt(contentBg, art, w, h) end
    if not ok then
        contentBg:SetHorizTile(false); contentBg:SetVertTile(false)
        contentBg:SetTexCoord(0, 1, 0, 1)
        QCB.Fill(contentBg, 0.07, 0.06, 0.05, 1)
    end
    QCB.parchmentUsed = (ok and art.name) or "Plain dark"
end

local contentEdge = CreateFrame("Frame", nil, f, BackdropTemplateMixin and "BackdropTemplate" or nil)
contentEdge:SetPoint("TOPLEFT", contentBg, -2, 2)
contentEdge:SetPoint("BOTTOMRIGHT", contentBg, 2, -2)
if contentEdge.SetBackdrop then
    contentEdge:SetBackdrop({ edgeFile = "Interface\\Tooltips\\UI-Tooltip-Border", edgeSize = 12 })
    contentEdge:SetBackdropBorderColor(0.55, 0.42, 0.18, 0.9)
end
f:HookScript("OnShow", UpdateContentBg)
-- Settings: background art on/off
QCB.UpdateWindowArt = function() QCB.UpdateHeroArt(); UpdateContentBg() end

-- Legend
local legend = f:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
legend:SetPoint("BOTTOMLEFT", ZONE_W + 26, 12)
do
    local L = Diagram.LOOK
    local function chip(status, text)
        return ("|T%s:14|t %s"):format(L[status].icon, text)
    end
    legend:SetText(table.concat({
        chip(ST.DONE, "Done"), chip(ST.ACTIVE, "In log"), chip(ST.READY, "Turn in"),
        chip(ST.AVAILABLE, "Available"), "|cffff9933!|r Too low", chip(ST.LOCKED, "Locked"),
        "|cff8080ff*|r Optional", GOLD .. "Glow|r = next step",
    }, "     "))
end

-- Bottom right: the Discord and a way to say thanks, as small links (the game can't open web
-- pages, so each shows its link ready to copy)
do
    local function LinkButton(text, tipTitle, tip, onClick)
        local b = CreateFrame("Button", nil, f)
        local fs = b:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
        fs:SetPoint("CENTER")
        fs:SetText(text)
        b:SetSize(fs:GetStringWidth() + 8, 18)
        b:SetHighlightTexture("Interface\\QuestFrame\\UI-QuestTitleHighlight", "ADD")
        b:SetScript("OnClick", onClick)
        b:SetScript("OnEnter", function(self)
            GameTooltip:SetOwner(self, "ANCHOR_TOP")
            GameTooltip:AddLine(tipTitle, 1, 0.82, 0)
            GameTooltip:AddLine(tip, 1, 1, 1, true)
            GameTooltip:Show()
        end)
        b:SetScript("OnLeave", function() GameTooltip:Hide() end)
        return b
    end
    local coffee = LinkButton("|cffffdd00Buy me a coffee|r", "Buy me a coffee",
        "Questweaver is free, and every feature stays free. Shows the link to copy.",
        function() if QCB.Share then QCB.Share.ShowCoffee() end end)
    coffee:SetPoint("BOTTOMRIGHT", -14, 9)
    local discord = LinkButton("|cff8c9effDiscord|r", "Questweaver Discord",
        "Help, bug reports and ideas. Shows the invite link to copy.",
        function() if QCB.Share then QCB.Share.ShowDiscord() end end)
    discord:SetPoint("RIGHT", coffee, "LEFT", -6, 0)
end

-- Icon rail outside the right edge: the window's views, one click each
local rail = {}
local function RailView()
    if QCB.searchText then return "search" end
    local z = QCB.db and QCB.db.lastZone
    if z == "bags" then return "bags" end
    if z == "rewards" then return "rewards" end
    if z == "guide" then return "guide" end
    if z == "journey" then return "journey" end
    if z == "endgame" then return "endgame" end
    return "chains"
end
local RAIL = {
    { id = "journey", icon = "Interface\\Icons\\INV_Misc_Map02", label = "Your journey", tip = "Your personal guide: where to quest next, from wherever you are.",
      click = function()
          if searchBox then searchBox:SetText(""); searchBox:ClearFocus() end
          QCB.db.lastZone = "journey"
          QCB.Refresh(true)
      end },
    { id = "endgame", icon = "Interface\\Icons\\INV_Misc_Key_14", label = "Endgame", tip = "Keys, attunements, Tier 0 and Tier 0.5: what you have done, what comes next, and + Journey to plan it.",
      click = function()
          if searchBox then searchBox:SetText(""); searchBox:ClearFocus() end
          QCB.db.lastZone = "endgame"
          QCB.Refresh(true)
      end },
    { id = "chains", icon = "Interface\\Icons\\INV_Misc_Book_09", label = "Quest chains", tip = "Quest chains of a zone.",
      click = function()
          if searchBox then searchBox:SetText(""); searchBox:ClearFocus() end
          local z = QCB.db.lastZone
          if type(z) ~= "number" or not (QCB.zoneById and QCB.zoneById[z]) then
              local here = QCB.PlayerZone()
              QCB.db.lastZone = (here and QCB.zoneById and QCB.zoneById[here]) and here
                  or (QCB.zones and QCB.zones[1] and QCB.zones[1].areaId) or z
          end
          QCB.Refresh(true)
      end },
    { id = "search", icon = "Interface\\Icons\\INV_Misc_Spyglass_03", label = "Search", tip = "Find any quest by name or ID.",
      click = function() if searchBox then searchBox:SetFocus() end end },
    { id = "rewards", icon = "Interface\\Icons\\INV_Box_01", label = "Quest rewards", tip = "Gear for me: quest rewards that are upgrades for you (weapons, armor, necks, rings, trinkets, cloaks, bags). + Journey adds the quest to your journey.",
      click = function()
          if searchBox then searchBox:SetText(""); searchBox:ClearFocus() end
          QCB.db.lastZone = "rewards"
          QCB.Refresh(true)
      end },
    { id = "bags", icon = "Interface\\Icons\\INV_Misc_Bag_10", label = "Your bags", tip = "Which quest items you still need.",
      click = function()
          if searchBox then searchBox:SetText(""); searchBox:ClearFocus() end
          QCB.db.lastZone = "bags"
          QCB.Refresh(true)
      end },
    { id = "guide", icon = "Interface\\Icons\\INV_Misc_Map_01", label = "RestedXP guide", tip = "Your loaded RestedXP guide, step by step.",
      click = function()
          if not (QCB.Guide and QCB.Guide.HasGuide and QCB.Guide.HasGuide()) then
              QCB.Print("No RestedXP guide is loaded.")
              return
          end
          if searchBox then searchBox:SetText(""); searchBox:ClearFocus() end
          QCB.db.lastZone = "guide"
          QCB.Refresh(true)
      end },
    { id = "settings", icon = "Interface\\Icons\\INV_Misc_Gear_01", label = "Settings", tip = "Questweaver settings.",
      click = function() if QCB.Settings then QCB.Settings.Toggle() end end },
}
for i, def in ipairs(RAIL) do
    local b = CreateFrame("Button", nil, f, BackdropTemplateMixin and "BackdropTemplate" or nil)
    b:SetSize(42, 42)
    b:SetPoint("TOPLEFT", f, "TOPRIGHT", 2, ROW_Y - (i - 1) * 48)
    if b.SetBackdrop then
        b:SetBackdrop({ bgFile = "Interface\\Buttons\\WHITE8x8", edgeFile = "Interface\\Tooltips\\UI-Tooltip-Border",
            edgeSize = 12, insets = { left = 3, right = 3, top = 3, bottom = 3 } })
        b:SetBackdropColor(0.06, 0.045, 0.03, 0.95)
    end
    local icon = b:CreateTexture(nil, "ARTWORK")
    icon:SetPoint("TOPLEFT", 5, -5)
    icon:SetPoint("BOTTOMRIGHT", -5, 5)
    icon:SetTexture(def.icon)
    icon:SetTexCoord(0.08, 0.92, 0.08, 0.92)
    b:SetHighlightTexture("Interface\\Buttons\\ButtonHilight-Square", "ADD")
    b:SetScript("OnClick", function() def.click() end)
    b:SetScript("OnEnter", function(self)
        GameTooltip:SetOwner(self, "ANCHOR_RIGHT")
        GameTooltip:AddLine(def.label, 1, 0.82, 0)
        GameTooltip:AddLine(def.tip, 1, 1, 1, true)
        GameTooltip:Show()
    end)
    b:SetScript("OnLeave", function() GameTooltip:Hide() end)
    b.id = def.id
    rail[i] = b
end
local function UpdateRail()
    local view = RailView()
    -- the journey's icon only when you level with it, RestedXP's only when you use its guides
    local n = 0
    for _, b in ipairs(rail) do
        local show = true
        if b.id == "journey" then show = QCB.UseJourney() end
        if b.id == "guide" then show = QCB.UseRXP() end
        b:SetShown(show)
        if show then
            b:ClearAllPoints()
            b:SetPoint("TOPLEFT", f, "TOPRIGHT", 2, ROW_Y - n * 48)
            n = n + 1
        end
    end
    for _, b in ipairs(rail) do
        if b.SetBackdropBorderColor then
            if b.id == view then b:SetBackdropBorderColor(1, 0.82, 0, 1) else b:SetBackdropBorderColor(0.55, 0.42, 0.18, 1) end
        end
    end
end

----------------------------------------------------------------------------------------------
-- Row pools
----------------------------------------------------------------------------------------------

local function Pool(create)
    local pool = { items = {}, used = 0 }
    function pool:Reset()
        for _, item in ipairs(self.items) do item:Hide() end
        self.used = 0
    end
    function pool:Get()
        self.used = self.used + 1
        local item = self.items[self.used]
        if not item then
            item = create()
            self.items[self.used] = item
        end
        item:ClearAllPoints()
        item:Show()
        return item
    end
    return pool
end

local zoneRows = Pool(function()
    local b = CreateFrame("Button", nil, zoneChild)
    b:SetSize(ZONE_W - 24, 18)
    b:SetHighlightTexture("Interface\\QuestFrame\\UI-QuestTitleHighlight", "ADD")
    b.sel = b:CreateTexture(nil, "BACKGROUND")
    b.sel:SetAllPoints()
    QCB.Fill(b.sel, 0.9, 0.72, 0.3, 0.25)
    b.text = b:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    b.text:SetPoint("LEFT", 4, 0)
    b.text:SetPoint("RIGHT", -2, 0)
    b.text:SetJustifyH("LEFT")
    b.text:SetWordWrap(false)
    return b
end)

local chainRows = Pool(function()
    local b = CreateFrame("Button", nil, mainChild)
    b:SetSize(CONTENT_W - 4, 26)
    b:SetHighlightTexture("Interface\\QuestFrame\\UI-QuestTitleHighlight", "ADD")
    b.bg = b:CreateTexture(nil, "BACKGROUND")
    b.bg:SetAllPoints()
    QCB.Fill(b.bg, 1, 1, 1, 0.06)
    b.bar = b:CreateTexture(nil, "BORDER") -- progress bar along the bottom
    b.bar.item = true -- (shows the status: keeps its color)
    b.bar:SetPoint("BOTTOMLEFT", 0, 0)
    b.bar:SetHeight(2)
    b.arrow = b:CreateTexture(nil, "ARTWORK")
    b.arrow:SetSize(14, 14)
    b.arrow:SetPoint("LEFT", 4, 0)
    b.left = b:CreateFontString(nil, "OVERLAY", "GameFontNormal")
    b.left:SetPoint("LEFT", 22, 0)
    b.left:SetWidth(CONTENT_W * 0.55)
    b.left:SetJustifyH("LEFT")
    b.left:SetWordWrap(false)
    b.right = b:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    b.right:SetPoint("RIGHT", -6, 0)
    b.right:SetWidth(CONTENT_W * 0.40)
    b.right:SetJustifyH("RIGHT")
    b.right:SetWordWrap(false)
    -- "Add to journey": the whole chain or one of its rewards
    b.add = CreateFrame("Button", nil, b, "UIPanelButtonTemplate")
    b.add:SetSize(110, 20)
    b.add:SetPoint("RIGHT", -4, 0)
    b.add:SetText("Add to journey")
    b.add:Hide()
    b.add:SetScript("OnClick", function(self)
        local c = self:GetParent().chainRef
        if c then QCB.ShowQuestMenu(c.key, self, c) end
    end)
    b.add:SetScript("OnEnter", function(self)
        GameTooltip:SetOwner(self, "ANCHOR_RIGHT")
        GameTooltip:AddLine("Add this chain, or one of its rewards, to your journey.", 1, 1, 1, true)
        GameTooltip:Show()
    end)
    b.add:SetScript("OnLeave", function() GameTooltip:Hide() end)
    b:RegisterForClicks("LeftButtonUp", "RightButtonUp")
    return b
end)

local questRows = Pool(function()
    local r = CreateFrame("Button", nil, mainChild)
    r:SetSize(CONTENT_W - 4, 18)
    r:SetHighlightTexture("Interface\\QuestFrame\\UI-QuestTitleHighlight", "ADD")
    -- marks the quest you came for (search result, guide panel)
    r.focus = r:CreateTexture(nil, "BACKGROUND")
    r.focus:SetAllPoints()
    QCB.Fill(r.focus, 1, 0.82, 0, 0.22)
    r.focus:Hide()
    r.status = r:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    r.status:SetPoint("LEFT", 18, 0)
    r.status:SetWidth(62)
    r.status:SetJustifyH("LEFT")
    r.name = r:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    r.name:SetPoint("LEFT", 82, 0)
    r.name:SetWidth(CONTENT_W * 0.42)
    r.name:SetJustifyH("LEFT")
    r.name:SetWordWrap(false)
    r.giver = r:CreateFontString(nil, "OVERLAY", "GameFontDisableSmall")
    r.giver:SetPoint("LEFT", r.name, "RIGHT", 6, 0)
    r.giver:SetPoint("RIGHT", -52, 0)
    r.giver:SetJustifyH("LEFT")
    r.giver:SetWordWrap(false)
    r.map = CreateFrame("Button", nil, r, "UIPanelButtonTemplate")
    r.map:SetSize(46, 18)
    r.map:SetPoint("RIGHT", -2, 0)
    r.map:SetText("Map")
    r.map:SetScript("OnClick", function(self) QCB.ShowOnMap(self:GetParent().questId) end)
    r:SetScript("OnEnter", function(self) QCB.ShowQuestTooltip(self, self.questId) end)
    r:SetScript("OnLeave", function() GameTooltip:Hide() end)
    r:RegisterForClicks("LeftButtonUp", "RightButtonUp")
    r:SetScript("OnClick", function(self, button)
        if button == "RightButton" then
            QCB.ShowQuestMenu(self.questId)
        elseif IsShiftKeyDown() then
            QCB.ShowWowhead(self.questId)
        elseif self.openChain then
            -- search result: leave search and open the quest's chain (clearing the box
            -- re-lays the rows, so remember the id first)
            local id = self.questId
            searchBox:SetText("")
            searchBox:ClearFocus()
            QCB.FocusQuest(id)
        else
            -- in a zone: clicking a quest does the same as its Map button
            local s = QCB.Status(self.questId)
            if s ~= ST.DONE and s ~= ST.SKIPPED then
                QCB.focusZone, QCB.focusQuestId = QCB.db.lastZone, self.questId
                QCB.ShowOnMap(self.questId)
                QCB.Refresh()
            end
        end
    end)
    return r
end)

local textRows = Pool(function()
    local fs = mainChild:CreateFontString(nil, "OVERLAY", "GameFontNormal")
    fs:SetJustifyH("LEFT")
    return fs
end)

----------------------------------------------------------------------------------------------
-- Layout
----------------------------------------------------------------------------------------------

local function FillQuestRow(row, id, stepText)
    local q = QCB.quests[id]
    row.questId = id
    row.openChain = false
    row.focus:SetShown(id == QCB.focusQuestId)
    row.status:SetText(StatusLabel(id))
    local zoneNote = ""
    if q.zone and q.zone ~= QCB.db.lastZone then
        zoneNote = " |cff808080[" .. QCB.ZoneName(q.zone) .. "]|r"
    end
    local optional = q.breadcrumbFor and " |cff8080ff(optional)|r" or ""
    -- on your journey: a small orange mark (a goal gets "goal")
    local J = QCB.UseJourney() and QCB.Journey
    local jmark = ""
    if J and J.IsGoal and J.IsGoal(id) then jmark = " |cffffb040(goal)|r"
    elseif J and J.PlannedStep and J.PlannedStep(id) then jmark = " |cffffb040(journey)|r" end
    row.name:SetText(("%s%s[%d] %s|r%s%s%s"):format(stepText or "", LevelColor(q.level), q.level, q.name, optional, jmark, zoneNote))
    local s = QCB.Status(id)
    if s == ST.DONE or s == ST.SKIPPED then
        row.giver:SetText("")
        row.map:Hide()
    else
        row.giver:SetText(QCB.StarterText(id))
        local info = QCB.StarterInfo(id)
        row.map:SetShown(info ~= nil and info.mapZone ~= nil and info.mapX ~= nil and info.mapX >= 0)
    end
end

local RewardIcons
local STATE_RANK = { progress = 1, available = 2, later = 3, complete = 4 }
local BAR_COLOR = {
    complete = { 0.35, 0.85, 0.35 }, progress = { 1, 0.8, 0.2 },
    available = { 0.35, 0.7, 1 }, later = { 0.5, 0.5, 0.5 },
}

local GUIDE_VIEW = "guide"
local ITEMS_VIEW = "bags"
local REWARDS_VIEW = "rewards"
local JOURNEY_VIEW = "journey"
local ENDGAME_VIEW = "endgame"

----------------------------------------------------------------------------------------------
-- Search view
----------------------------------------------------------------------------------------------

local MAX_RESULTS = 150

-- The rewards of a quest as small icons, for a line of text
function RewardIcons(id)
    local out = ""
    for _, it in ipairs(QCB.Rewards and QCB.Rewards.For and QCB.Rewards.For(id) or {}) do
        out = out .. ("|T%s:14:14:0:0:64:64:5:59:5:59|t"):format(it.icon)
    end
    return out
end

local function LayoutSearch()
    local text = QCB.searchText
    local needle = text:lower()
    local asId = tonumber(text)
    local results = {}
    for id, q in pairs(QCB.quests) do
        if (asId and id == asId) or (not asId and q.name:lower():find(needle, 1, true)) then
            table.insert(results, id)
        end
    end
    table.sort(results, function(a, b)
        local qa, qb = QCB.quests[a], QCB.quests[b]
        local ea, eb = qa.name:lower() == needle, qb.name:lower() == needle
        if ea ~= eb then return ea end
        if qa.name ~= qb.name then return qa.name < qb.name end
        if qa.level ~= qb.level then return qa.level < qb.level end
        return a < b
    end)

    zoneTitle:SetText(("Search: \"%s\""):format(text))
    local done = 0
    for _, id in ipairs(results) do if QCB.Status(id) == ST.DONE then done = done + 1 end end
    summary:SetText(#results == 0 and "No quests found." or
        ("%d quest%s found, %d done. Click a quest to show it in its zone."):format(#results, #results == 1 and "" or "s", done))

    local y = 0
    -- An ID that exists in the data but isn't for your character
    if asId and #results == 0 and QCB.DB.Quest.Exists(asId) then
        local fs = textRows:Get()
        fs:SetPoint("TOPLEFT", 4, -y)
        fs:SetText(("|cffffd100%s|r (ID %d) exists, but not for your race, class or faction."):format(QCB.QuestName(asId), asId))
        y = y + 22
    end

    for i, id in ipairs(results) do
        if i > MAX_RESULTS then
            local fs = textRows:Get()
            fs:SetPoint("TOPLEFT", 4, -y)
            fs:SetText(("|cff808080... and %d more. Type more of the name to narrow it down.|r"):format(#results - MAX_RESULTS))
            y = y + 20
            break
        end
        local q = QCB.quests[id]
        local r = questRows:Get()
        r:SetPoint("TOPLEFT", 0, -y)
        FillQuestRow(r, id, "")
        r.openChain = true
        local s = QCB.Status(id)
        if q.chain and (s == ST.DONE or s == ST.SKIPPED) then
            local cdone, ctotal = QCB.ChainProgress(q.chain)
            r.giver:SetText(("Chain: %s (%d/%d)"):format(q.chain.title, cdone, ctotal))
        elseif s == ST.LOCKED and QCB.blockReason[id] then
            r.giver:SetText("|cffff8050" .. QCB.blockReason[id] .. "|r")
        end
        -- what the quest gives, as small icons (the tooltip has the names)
        local marks = RewardIcons(id)
        if marks ~= "" then r.giver:SetText(marks .. " " .. (r.giver:GetText() or "")) end
        y = y + 19
    end
    mainChild:SetHeight(math.max(y, 1))
end

local function LayoutZones()
    zoneRows:Reset()
    local y = 0
    local lastContinent

    -- "Your bags": which quest items you still need
    if QCB.Items then
        local b = zoneRows:Get()
        b:SetPoint("TOPLEFT", 0, -y)
        b:EnableMouse(true)
        b.text:SetText(GOLD .. "Your bags|r |cff808080(still needed?)|r")
        b.sel:SetShown(QCB.db.lastZone == ITEMS_VIEW)
        b:SetScript("OnClick", function()
            QCB.db.lastZone = ITEMS_VIEW
            QCB.Refresh(true)
        end)
        y = y + 22
    end

    -- Endgame: keys, attunements, Tier 0 and 0.5 (from level 50, when they start to matter)
    if QCB.Journey and QCB.Journey.ENDGAME and (UnitLevel("player") or 0) >= 50 then
        local b = zoneRows:Get()
        b:SetPoint("TOPLEFT", 0, -y)
        b:EnableMouse(true)
        b.text:SetText(GOLD .. "Endgame|r |cff808080(keys, Tier 0.5)|r")
        b.sel:SetShown(QCB.db.lastZone == ENDGAME_VIEW)
        b:SetScript("OnClick", function()
            QCB.db.lastZone = ENDGAME_VIEW
            QCB.Refresh(true)
        end)
        y = y + 22
    end

    -- RestedXP guide plan entry at the top
    if QCB.Guide and QCB.Guide.HasGuide() and QCB.UseRXP() then
        local h = zoneRows:Get()
        h:SetPoint("TOPLEFT", 0, -y)
        h.text:SetText(GOLD .. "RestedXP guide|r")
        h.sel:Hide()
        h:SetScript("OnClick", nil)
        h:EnableMouse(false)
        y = y + 20
        local b = zoneRows:Get()
        b:SetPoint("TOPLEFT", 0, -y)
        b:EnableMouse(true)
        b.text:SetText("  |T" .. QCB.ICON .. ":12|t " .. QCB.Guide.GuideName())
        b.sel:SetShown(QCB.db.lastZone == GUIDE_VIEW)
        b:SetScript("OnClick", function()
            QCB.db.lastZone = GUIDE_VIEW
            QCB.Refresh(true)
        end)
        y = y + 22
    end

    local guideZones = QCB.Guide and QCB.Guide.MissingByZone() or {}
    for _, z in ipairs(QCB.zones) do
        local count = #z.chains
        if count > 0 or (QCB.db.showSingles and #z.singles > 0) then
            if z.continent ~= lastContinent then
                lastContinent = z.continent
                local b = zoneRows:Get()
                b:SetPoint("TOPLEFT", 0, -y)
                b.text:SetText(GOLD .. z.continent .. "|r")
                b.sel:Hide()
                b:SetScript("OnClick", nil)
                b:EnableMouse(false)
                y = y + 20
            end
            local b = zoneRows:Get()
            b:SetPoint("TOPLEFT", 0, -y)
            b:EnableMouse(true)
            local warn = guideZones[z.areaId] and (" |cffff5050(" .. guideZones[z.areaId] .. " missing)|r") or ""
            b.text:SetText(("  %s |cff808080(%d)|r%s"):format(z.name, count, warn))
            b.sel:SetShown(z.areaId == QCB.db.lastZone)
            b:SetScript("OnClick", function()
                QCB.db.lastZone = z.areaId
                QCB.Refresh(true)
            end)
            y = y + 18
        end
    end
    zoneChild:SetHeight(math.max(y, 1))
end

local scrollTarget -- y offset to scroll to after layout (FocusQuest)

----------------------------------------------------------------------------------------------
-- Guide plan view
----------------------------------------------------------------------------------------------

local guideRows = Pool(function()
    local r = CreateFrame("Button", nil, mainChild)
    r:SetSize(CONTENT_W - 4, 36)
    r:SetHighlightTexture("Interface\\QuestFrame\\UI-QuestTitleHighlight", "ADD")
    r.bg = r:CreateTexture(nil, "BACKGROUND")
    r.bg:SetAllPoints()
    r.icon = r:CreateTexture(nil, "ARTWORK")
    r.icon:SetSize(18, 18)
    r.icon:SetPoint("LEFT", 6, 0)
    r.name = r:CreateFontString(nil, "OVERLAY", "GameFontNormal")
    r.name:SetPoint("TOPLEFT", 30, -4)
    r.name:SetPoint("RIGHT", -120, 0)
    r.name:SetJustifyH("LEFT")
    r.name:SetWordWrap(false)
    r.sub = r:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    r.sub:SetPoint("BOTTOMLEFT", 30, 5)
    r.sub:SetPoint("RIGHT", -120, 0)
    r.sub:SetJustifyH("LEFT")
    r.sub:SetWordWrap(false)
    r.map = CreateFrame("Button", nil, r, "UIPanelButtonTemplate")
    r.map:SetSize(50, 20)
    r.map:SetPoint("RIGHT", -4, 0)
    r.map:SetText("Map")
    r.map:SetScript("OnClick", function(self) QCB.ShowOnMap(self:GetParent().mapQuest) end)
    r.chain = CreateFrame("Button", nil, r, "UIPanelButtonTemplate")
    r.chain:SetSize(58, 20)
    r.chain:SetPoint("RIGHT", r.map, "LEFT", -2, 0)
    r.chain:SetText("Chain")
    r.chain:SetScript("OnClick", function(self) QCB.FocusQuest(self:GetParent().questId) end)
    r:SetScript("OnLeave", function() GameTooltip:Hide() end)
    r:SetScript("OnClick", function(self) if IsShiftKeyDown() then QCB.ShowWowhead(self.questId) end end)
    return r
end)

local function StepsText(rec, current)
    local list = {}
    for i, s in ipairs(rec.steps) do
        if i > 4 then table.insert(list, "..."); break end
        table.insert(list, tostring(s))
    end
    local where
    if rec.passed then
        where = "already passed"
    elseif rec.firstStep <= current then
        where = "now"
    else
        where = ("in %d steps"):format(rec.firstStep - current)
    end
    return ("step %s, %s"):format(table.concat(list, ", "), where)
end

local function NamesWithStatus(ids)
    local out = {}
    for _, id in ipairs(ids or {}) do
        table.insert(out, "|cffffd100" .. QCB.QuestName(id) .. "|r")
    end
    return table.concat(out, ", ")
end

local function GuideRowTooltip(row)
    local rec = row.rec
    QCB.ShowQuestTooltip(row, rec.id)
    if rec.alt then
        GameTooltip:AddLine("You did the alternative quest: " .. QCB.QuestName(rec.alt), 0.6, 1, 0.6, true)
    end
    if rec.unmet and #rec.unmet > 0 then
        GameTooltip:AddLine(" ")
        GameTooltip:AddLine((rec.unmet.single and "Needs one of: " or "Needs: ") .. NamesWithStatus(rec.unmet), 1, 0.4, 0.4, true)
    end
    if rec.unlock and #rec.unlock > 1 then
        GameTooltip:AddLine(" ")
        GameTooltip:AddLine("To unlock it, do in this order:", 1, 0.82, 0)
        for i, id in ipairs(rec.unlock) do
            local q = QCB.quests and QCB.quests[id]
            local zone = q and q.zone and QCB.ZoneName(q.zone) or "?"
            local text = ("%d. %s  |cff808080(%s)|r"):format(i, QCB.QuestName(id), zone)
            GameTooltip:AddLine(text, 1, 1, 1)
            if i == 1 then
                GameTooltip:AddLine("    Start: " .. QCB.StarterText(id), 0.7, 0.7, 0.7, true)
            end
        end
    end
    GameTooltip:Show()
end

local function LayoutGuide()
    local plan = QCB.Guide and QCB.Guide.Analyze()
    if not plan then
        zoneTitle:SetText("RestedXP guide")
        summary:SetText("No RestedXP guide is loaded.")
        mainChild:SetHeight(1)
        return
    end
    zoneTitle:SetText(plan.name)
    summary:SetText(("Step %d of %d.   |cffff5050%d to skip|r,  |cffff9933%d to pick up first|r,  |cff40ff40%d on track|r,  %d already done")
        :format(plan.current, plan.total, #plan.skip, #plan.pickup, plan.okCount, plan.doneCount))

    local y = 0
    local function Header(text, note)
        local fs = textRows:Get()
        fs:SetPoint("TOPLEFT", 4, -y)
        fs:SetText(text .. (note and ("  |cff808080" .. note .. "|r") or ""))
        y = y + 22
    end
    local function Row(rec, kind)
        local r = guideRows:Get()
        r:SetPoint("TOPLEFT", 0, -y)
        r.rec, r.questId = rec, rec.id
        r:SetScript("OnEnter", GuideRowTooltip)
        local q = QCB.quests and QCB.quests[rec.id]
        local lvl = q and (" |cff808080[" .. q.level .. "]|r") or ""
        r.name:SetText(("%s%s   |cff808080%s|r"):format(QCB.QuestName(rec.id), lvl, StepsText(rec, plan.current)))
        r:SetAlpha(rec.passed and 0.6 or 1)
        local look = Diagram.LOOK
        if kind == "skip" then
            QCB.Fill(r.bg, 0.6, 0.1, 0.1, 0.16)
            r.icon.item = true
            r.icon:SetTexture(look[ST.LOCKED].icon)
            if rec.alt then
                r.sub:SetText("|cff40ff40Skip - you did the alternative:|r " .. QCB.QuestName(rec.alt))
                r.mapQuest = nil
            elseif rec.unlock and #rec.unlock > 1 then
                local first = rec.unlock[1]
                r.sub:SetText(("|cffff5050Skip.|r Needs %s. To unlock, start with %s (%s)")
                    :format(NamesWithStatus(rec.unmet), QCB.QuestName(first), QCB.StarterText(first)))
                r.mapQuest = first
            else
                if rec.blocked then
                    local who = (rec.blocker and rec.blocker ~= rec.id) and (QCB.QuestName(rec.blocker) .. ": ") or ""
                    r.sub:SetText(("|cffff5050Skip.|r Not offered to you - %s%s"):format(who, rec.blocked))
                else
                    r.sub:SetText(("|cffff5050Skip.|r Needs %s (not obtainable from here)"):format(NamesWithStatus(rec.unmet)))
                end
                r.mapQuest = nil
            end
        else
            QCB.Fill(r.bg, 0.6, 0.35, 0.05, 0.16)
            r.icon.item = true
            r.icon:SetTexture(look[ST.AVAILABLE].icon)
            if rec.collectItem then
                local item = QCB.get(QCB.DB.Item, "name", rec.collectItem) or "an item"
                r.sub:SetText(("|cffff9933Not in your log|r - step %d has you collect %s for it. Pick up: %s")
                    :format(rec.collectStep or 0, item, QCB.StarterText(rec.id)))
            else
                r.sub:SetText("|cffff9933Not in your log|r - the guide expects you to have it. Pick up: " .. QCB.StarterText(rec.id))
            end
            r.mapQuest = rec.id
        end
        local info = r.mapQuest and QCB.StarterInfo(r.mapQuest)
        r.map:SetShown(info ~= nil and info.mapZone ~= nil and info.mapX ~= nil and info.mapX >= 0)
        r.chain:SetShown(q ~= nil and q.chain ~= nil)
        y = y + 38
    end

    Header("|cffff5050You can't do these - skip them in the guide|r", "hover for how to unlock")
    if #plan.skip == 0 then
        Header("|cff40ff40   Nothing to skip.|r")
    else
        for _, rec in ipairs(plan.skip) do Row(rec, "skip") end
    end
    y = y + 8
    Header("|cffff9933The guide expects you to already have these|r", "picked up in a part you replaced - get them or skip them")
    if #plan.pickup == 0 then
        Header("|cff40ff40   Nothing missing.|r")
    else
        for _, rec in ipairs(plan.pickup) do Row(rec, "pickup") end
    end
    y = y + 8
    local fs = textRows:Get()
    fs:SetPoint("TOPLEFT", 4, -y)
    fs:SetText("|cff808080Step numbers match the RestedXP guide. Faded rows are steps you've already passed. Shift-click a quest for Wowhead.|r")
    y = y + 22

    mainChild:SetHeight(math.max(y, 1))
end

----------------------------------------------------------------------------------------------
-- Bag view: quest items in your bags and whether you still need them
----------------------------------------------------------------------------------------------

local VERDICT_LOOK = {
    delete = { title = "|cff9d9d9dSafe to delete|r", note = "every quest that uses them is done", bg = { 0.4, 0.4, 0.4 } },
    keep = { title = "|cff40ff40Keep|r", note = "a quest in your log or an upcoming RestedXP guide needs them", bg = { 0.1, 0.6, 0.1 } },
    maybe = { title = "|cffffd100Only if you want those quests|r", note = "you haven't done the quest, but your guides don't do it", bg = { 0.6, 0.5, 0.05 } },
    unknown = { title = "|cff808080Quest items Questweaver doesn't know|r", note = "no quest or guide step in our data uses them", bg = { 0.3, 0.3, 0.3 } },
}

local function BagRowTooltip(row)
    GameTooltip:SetOwner(row, "ANCHOR_RIGHT")
    if row.link then GameTooltip:SetHyperlink(row.link) else GameTooltip:SetItemByID(row.itemId) end
    -- the item tooltip lines may be turned off; this view always explains itself
    if not QCB.db.itemTooltipLines then
        GameTooltip:AddLine(" ")
        QCB.Items.AddLines(GameTooltip, row.itemId)
    end
    if row.questId then GameTooltip:AddLine("Chain: open the quest in Questweaver", 0.5, 0.5, 0.5) end
    GameTooltip:Show()
end

local function LayoutBags()
    zoneTitle:SetText("Your bags")
    local list = QCB.Items.ScanBags()
    local counts = { delete = 0, keep = 0, maybe = 0, unknown = 0 }
    for _, e in ipairs(list) do counts[e.res.verdict] = counts[e.res.verdict] + 1 end
    local state, nGuides = QCB.Items.AheadState()
    local guideNote = ""
    if state == "reading" then
        guideNote = "   |cff808080Reading your upcoming RestedXP guides...|r"
    elseif state == "ready" then
        guideNote = ("   |cff808080Checked against your current RestedXP guide and the next %d.|r"):format(nGuides)
    end
    summary:SetText(("|cff9d9d9d%d safe to delete|r,  |cff40ff40%d keep|r,  |cffffd100%d optional|r%s")
        :format(counts.delete, counts.keep, counts.maybe, guideNote))

    local y = 0
    if #list == 0 then
        local fs = textRows:Get()
        fs:SetPoint("TOPLEFT", 4, -y)
        fs:SetText("No quest items in your bags.")
        y = y + 22
    end
    local lastVerdict
    for _, e in ipairs(list) do
        local res = e.res
        local look = VERDICT_LOOK[res.verdict]
        if res.verdict ~= lastVerdict then
            if lastVerdict then y = y + 8 end
            lastVerdict = res.verdict
            local fs = textRows:Get()
            fs:SetPoint("TOPLEFT", 4, -y)
            fs:SetText(look.title .. "  |cff808080" .. look.note .. "|r")
            y = y + 22
        end
        local r = guideRows:Get()
        r:SetPoint("TOPLEFT", 0, -y)
        r:SetAlpha(1)
        r.itemId, r.link, r.questId, r.rec = e.id, e.link, res.quest, nil
        QCB.Fill(r.bg, look.bg[1], look.bg[2], look.bg[3], 0.14)
        r.icon.item = true -- item icons keep their colors in the dark look
        r.icon:SetTexture(e.icon or 134400)
        local name = e.link or ("item " .. e.id)
        r.name:SetText(("%s%s"):format(name, e.count > 1 and (" |cffffffffx" .. e.count .. "|r") or ""))
        local first = res.lines[1]
        local sub = first and first[1] or ""
        if #res.lines > 1 and not (res.lines[2][1]):find("^%(still") then
            sub = sub .. ("  |cff808080(+%d more, hover)|r"):format(#res.lines - 1)
        end
        r.sub:SetText(sub)
        r:SetScript("OnEnter", BagRowTooltip)
        -- Map: where to pick up a quest you could still do
        r.mapQuest = (res.verdict == "maybe" and res.quest and QCB.Status(res.quest) == ST.AVAILABLE) and res.quest or nil
        local info = r.mapQuest and QCB.StarterInfo(r.mapQuest)
        r.map:SetShown(info ~= nil and info.mapZone ~= nil and info.mapX ~= nil and info.mapX >= 0)
        local q = res.quest and QCB.quests and QCB.quests[res.quest]
        r.chain:SetShown(q ~= nil and q.zone ~= nil)
        y = y + 38
    end
    y = y + 8
    local fs = textRows:Get()
    fs:SetPoint("TOPLEFT", 4, -y)
    fs:SetText("|cff808080Questweaver never deletes anything. Hover an item for the reasons. Items for quests you've already\n" ..
        "done are \"safe to delete\" as far as quests go - some can still be sold or used in professions.|r")
    y = y + 34
    mainChild:SetHeight(math.max(y, 1))
end

QCB.OnItemsChanged = function()
    if QCB.db and QCB.db.lastZone == ITEMS_VIEW and not QCB.searchText then QCB.Refresh() end
end

----------------------------------------------------------------------------------------------
-- Rewards view: which quests give bags, weapons and armor (Rewards.lua)
----------------------------------------------------------------------------------------------

local chipButtons = Pool(function()
    local b = CreateFrame("Button", nil, mainChild, "UIPanelButtonTemplate")
    b:SetHeight(20)
    return b
end)

-- Square icon buttons for the Slot and Stat filters: grey when off, in color with a gold edge
-- when on, the name in the tooltip
local ICON_CHIP = 28
local iconChips = Pool(function()
    local b = CreateFrame("Button", nil, mainChild, BackdropTemplateMixin and "BackdropTemplate" or nil)
    b:SetSize(ICON_CHIP, ICON_CHIP)
    if b.SetBackdrop then
        b:SetBackdrop({ bgFile = "Interface\\Buttons\\WHITE8X8", edgeFile = "Interface\\Buttons\\WHITE8X8", edgeSize = 1 })
        b:SetBackdropColor(0, 0, 0, 0.6)
    end
    b.icon = b:CreateTexture(nil, "ARTWORK")
    b.icon:SetPoint("TOPLEFT", 2, -2)
    b.icon:SetPoint("BOTTOMRIGHT", -2, 2)
    b.icon:SetTexCoord(0.08, 0.92, 0.08, 0.92)
    b.text = b:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    b.text:SetPoint("BOTTOM", 0, 1)
    local font = b.text:GetFont()
    if font then b.text:SetFont(font, 9, "OUTLINE") end
    local hl = b:CreateTexture(nil, "HIGHLIGHT")
    hl:SetTexture("Interface\\Buttons\\ButtonHilight-Square")
    hl:SetBlendMode("ADD")
    hl:SetAllPoints(b.icon)
    -- off: grey; on: color and a gold edge; under the mouse: color and a light edge
    function b:Paint(hover)
        local on, lit = self.selected, self.selected or hover
        self.icon:SetDesaturated(not lit)
        self.icon:SetAlpha(lit and 1 or 0.6)
        self.text:SetTextColor(on and 1 or (hover and 1 or 0.8), on and 0.82 or (hover and 1 or 0.8), on and 0 or (hover and 1 or 0.8))
        if self.SetBackdropBorderColor then
            if on then self:SetBackdropBorderColor(1, 0.82, 0, 1)
            elseif hover then self:SetBackdropBorderColor(1, 0.9, 0.6, 0.9)
            else self:SetBackdropBorderColor(0.3, 0.3, 0.3, 1) end
        end
    end
    b:SetScript("OnLeave", function(self) self:Paint(false); GameTooltip:Hide() end)
    return b
end)

local SLOT_ICONS = {
    head = "INV_Helmet_03", neck = "INV_Jewelry_Necklace_07", shoulder = "INV_Shoulder_02",
    back = "INV_Misc_Cape_01", chest = "INV_Chest_Chain_05", wrist = "INV_Bracer_07",
    hands = "INV_Gauntlets_04", waist = "INV_Belt_03", legs = "INV_Pants_03", feet = "INV_Boots_05",
    ring = "INV_Jewelry_Ring_03", trinket = "INV_Jewelry_Talisman_07", onehand = "INV_Sword_04",
    twohand = "INV_Axe_09", offhand = "INV_Misc_Book_09", shield = "INV_Shield_04",
    ranged = "INV_Weapon_Bow_07",
}
local STAT_ICONS = {
    sta = "Spell_Holy_WordFortitude", str = "Spell_Nature_Strength", agi = "Ability_Rogue_Sprint",
    int = "Spell_Holy_MagicalSentry", spi = "Spell_Holy_DivineSpirit", heal = "Spell_Holy_FlashHeal",
    spell = "Spell_Fire_FlameBolt", mp5 = "Spell_Nature_ManaRegenTotem", ap = "Ability_Warrior_BattleShout",
    hit = "Ability_Marksmanship", crit = "Ability_CriticalStrike", def = "Ability_Defend",
    armor = "INV_Chest_Plate06",
}
local STAT_SHORT = { sta = "Sta", str = "Str", agi = "Agi", int = "Int", spi = "Spi", heal = "Heal",
    spell = "Spell", mp5 = "Mp5", ap = "AP", hit = "Hit", crit = "Crit", def = "Def", armor = "Arm" }

local chipLabels = Pool(function()
    local fs = mainChild:CreateFontString(nil, "OVERLAY", "GameFontDisableSmall")
    fs:SetJustifyH("LEFT")
    return fs
end)

-- The wish list bar on the rewards page: what you ticked, what it takes, one button
local wishBar
local function WishBar()
    if wishBar then return wishBar end
    local b = CreateFrame("Frame", nil, mainChild)
    b:SetSize(CONTENT_W - 4, 44)
    b.bg = b:CreateTexture(nil, "BACKGROUND")
    b.bg:SetAllPoints()
    QCB.Fill(b.bg, 1, 0.82, 0, 0.08)
    b.title = b:CreateFontString(nil, "OVERLAY", "GameFontNormal")
    b.title:SetPoint("TOPLEFT", 8, -6)
    b.title:SetPoint("RIGHT", -190, 0)
    b.title:SetJustifyH("LEFT")
    b.sub = b:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    b.sub:SetPoint("BOTTOMLEFT", 8, 7)
    b.sub:SetPoint("RIGHT", -190, 0)
    b.sub:SetJustifyH("LEFT")
    b.sub:SetWordWrap(false)
    b.clear = CreateFrame("Button", nil, b, "UIPanelButtonTemplate")
    b.clear:SetSize(56, 22)
    b.clear:SetPoint("RIGHT", -6, 0)
    b.clear:SetText("Clear")
    b.clear:SetScript("OnClick", function() QCB.Journey.ClearWish(); QCB.Refresh() end)
    b.make = CreateFrame("Button", nil, b, "UIPanelButtonTemplate")
    b.make:SetSize(122, 22)
    b.make:SetPoint("RIGHT", b.clear, "LEFT", -4, 0)
    b.make:SetText("Make my journey")
    b.make:SetScript("OnClick", function() QCB.Journey.MakeWishJourney(); QCB.Refresh() end)
    b.make:SetScript("OnEnter", function(self)
        GameTooltip:SetOwner(self, "ANCHOR_TOP")
        GameTooltip:AddLine("Make my journey", 1, 0.82, 0)
        GameTooltip:AddLine("Adds every reward on your wish list to your journey, with the quests each one needs first, in one route.", 1, 1, 1, true)
        GameTooltip:Show()
    end)
    b.make:SetScript("OnLeave", function() GameTooltip:Hide() end)
    wishBar = b
    return b
end

local rewardRows = Pool(function()
    local r = CreateFrame("Button", nil, mainChild)
    r:SetSize(CONTENT_W - 4, 36)
    r:SetHighlightTexture("Interface\\QuestFrame\\UI-QuestTitleHighlight", "ADD")
    r.bg = r:CreateTexture(nil, "BACKGROUND")
    r.bg:SetAllPoints()
    r.icon = r:CreateTexture(nil, "ARTWORK")
    r.icon:SetSize(28, 28)
    r.icon:SetPoint("LEFT", 4, 0)
    r.name = r:CreateFontString(nil, "OVERLAY", "GameFontNormal")
    r.name:SetPoint("TOPLEFT", 38, -3)
    r.name:SetPoint("RIGHT", -256, 0)
    r.name:SetJustifyH("LEFT")
    r.name:SetWordWrap(false)
    r.sub = r:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    r.sub:SetPoint("BOTTOMLEFT", 38, 4)
    r.sub:SetPoint("RIGHT", -256, 0)
    r.sub:SetJustifyH("LEFT")
    r.sub:SetWordWrap(false)
    r.map = CreateFrame("Button", nil, r, "UIPanelButtonTemplate")
    r.map:SetSize(46, 20)
    r.map:SetPoint("RIGHT", -4, 0)
    r.map:SetText("Map")
    r.map:SetScript("OnClick", function(self) QCB.ShowOnMap(self:GetParent().questId) end)
    r.chain = CreateFrame("Button", nil, r, "UIPanelButtonTemplate")
    r.chain:SetSize(54, 20)
    r.chain:SetPoint("RIGHT", r.map, "LEFT", -2, 0)
    r.chain:SetText("Chain")
    r.chain:SetScript("OnClick", function(self) QCB.FocusQuest(self:GetParent().questId) end)
    r.guide = CreateFrame("Button", nil, r, "UIPanelButtonTemplate")
    r.guide:SetSize(64, 20)
    r.guide:SetPoint("RIGHT", r.chain, "LEFT", -2, 0)
    r.guide:SetText("Guide")
    r.guide:SetScript("OnClick", function(self) if QCB.ZoneGuide then QCB.ZoneGuide.LoadChain(self:GetParent().questId) end end)
    r.guide:SetScript("OnEnter", function(self)
        GameTooltip:SetOwner(self, "ANCHOR_TOP")
        GameTooltip:AddLine("RestedXP guide for this reward", 1, 0.82, 0)
        GameTooltip:AddLine("Loads a RestedXP guide that does this quest and the quests before it, in a short route.", 1, 1, 1, true)
        GameTooltip:Show()
    end)
    r.guide:SetScript("OnLeave", function() GameTooltip:Hide() end)
    r.want = CreateFrame("CheckButton", nil, r, "UICheckButtonTemplate")
    r.want:SetSize(24, 24)
    r.want:SetPoint("RIGHT", r.guide, "LEFT", -40, 0)
    r.want.label = r.want:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    r.want.label:SetPoint("LEFT", r.want, "RIGHT", 0, 1)
    r.want.label:SetText("Want")
    r.want:SetScript("OnClick", function(self)
        local p = self:GetParent()
        if QCB.Journey and p.questId then QCB.Journey.ToggleWish(p.questId, p.itemId) end
        QCB.Refresh()
    end)
    r.want:SetScript("OnEnter", function(self)
        GameTooltip:SetOwner(self, "ANCHOR_TOP")
        GameTooltip:AddLine("Wish list", 1, 0.82, 0)
        GameTooltip:AddLine("Tick the rewards you want, then \"Make my journey\" at the top plans them all in one route.", 1, 1, 1, true)
        GameTooltip:Show()
    end)
    r.want:SetScript("OnLeave", function() GameTooltip:Hide() end)
    r.journey = CreateFrame("Button", nil, r, "UIPanelButtonTemplate")
    r.journey:SetSize(78, 20)
    r.journey:SetPoint("RIGHT", r.guide, "LEFT", -2, 0)
    r.journey:SetText("+ Journey")
    r.journey:SetScript("OnClick", function(self)
        local p = self:GetParent()
        if QCB.Journey and p.questId then
            if p.planned then
                QCB.Journey.MoveQuest(p.questId, "next")
            else
                QCB.Journey.AddGoal(p.questId, IsShiftKeyDown() and "next" or "fits", p.itemId)
            end
            QCB.Refresh()
        end
    end)
    r.journey:SetScript("OnEnter", function(self)
        GameTooltip:SetOwner(self, "ANCHOR_TOP")
        if self:GetParent().planned then
            GameTooltip:AddLine("Do it next", 1, 0.82, 0)
            GameTooltip:AddLine("This quest is already on your route. Moves it up so you do it next.", 1, 1, 1, true)
        else
            GameTooltip:AddLine("Add to my journey", 1, 0.82, 0)
            GameTooltip:AddLine("Adds this quest, and the quests it needs first, to your journey where it fits your route. Shift-click: do it next.", 1, 1, 1, true)
        end
        GameTooltip:Show()
    end)
    r.journey:SetScript("OnLeave", function() GameTooltip:Hide() end)
    r:SetScript("OnEnter", function(self)
        GameTooltip:SetOwner(self, "ANCHOR_RIGHT")
        if self.link then GameTooltip:SetHyperlink(self.link) else GameTooltip:SetItemByID(self.itemId) end
        if self.questId then
            GameTooltip:AddLine(" ")
            GameTooltip:AddLine("Reward from: " .. QCB.QuestName(self.questId), 1, 0.82, 0)
            GameTooltip:AddLine("Starts: " .. QCB.StarterText(self.questId), 0.8, 0.8, 0.8, true)
            if self.source == "seen" then GameTooltip:AddLine("Seen in your quest log or at the quest giver", 0.5, 0.5, 0.5) end
            if self.source == "checked" then GameTooltip:AddLine("Missing in QuestieDB; added by Questweaver from Wowhead's WoW: Forever data", 0.5, 0.5, 0.5, true) end
            if self.why then GameTooltip:AddLine("You can't get this: " .. self.why, 1, 0.4, 0.4, true) end
            if self.firstStep then GameTooltip:AddLine(self.firstStep:gsub("^locked: s", "Locked. S") .. ". The Guide button does the whole chain.", 1, 0.7, 0.25, true) end
            if self.maybeAfter and not self.firstStep then
                GameTooltip:AddLine(("QuestieDB lists no earlier quest, but %s ends at the same quest giver. If the quest isn't offered, do that one first.")
                    :format(QCB.QuestName(self.maybeAfter)), 1, 0.7, 0.25, true)
            end
        end
        GameTooltip:Show()
    end)
    r:SetScript("OnLeave", function() GameTooltip:Hide() end)
    r:SetScript("OnClick", function(self)
        if not self.questId then return end
        if IsShiftKeyDown() then QCB.ShowWowhead(self.questId) else QCB.FocusQuest(self.questId) end
    end)
    return r
end)

QCB.rewardFilter = { kind = "upgrades", usable = true, hideDone = true, canGet = true, level = "any", sort = "best",
    slots = {}, stats = {} }

local function LayoutRewards()
    zoneTitle:SetText("Quest rewards")
    local R = QCB.Rewards
    if not R then summary:SetText(""); mainChild:SetHeight(1); return end
    local flt = QCB.rewardFilter
    flt.slots, flt.stats = flt.slots or {}, flt.stats or {}
    if flt.kind == "weapon" or flt.kind == "armor" or flt.kind == "jewelry" then flt.kind = "all" end
    local list, subs, cantGet, loading = R.List(flt)

    local y, x, indent = 2, 0, 0
    local function chip(label, selected, onClick)
        local b = chipButtons:Get()
        b:SetText(label)
        b:SetWidth(b:GetFontString():GetStringWidth() + 24)
        if x + b:GetWidth() > CONTENT_W - 10 then x = indent; y = y + 24 end
        b:SetPoint("TOPLEFT", x, -y)
        if selected then b:LockHighlight() else b:UnlockHighlight() end
        b:GetFontString():SetTextColor(selected and 1 or 0.75, selected and 0.82 or 0.75, selected and 0 or 0.75)
        b:SetScript("OnClick", function() onClick(); QCB.Refresh(true) end)
        b:SetScript("OnEnter", nil)
        b:SetScript("OnLeave", nil)
        x = x + b:GetWidth() + 4
    end
    local rowH = 24
    local function iconChip(key, name, texture, short, selected, onClick)
        local b = iconChips:Get()
        if x + ICON_CHIP > CONTENT_W - 10 then x = indent; y = y + ICON_CHIP + 4 end
        b:SetPoint("TOPLEFT", x, -y)
        b.icon:SetTexture("Interface\\Icons\\" .. texture)
        b.text:SetText(short or "")
        b.selected = selected and true or false
        b:Paint(b:IsMouseOver())
        b:SetScript("OnClick", function() onClick(); QCB.Refresh(true) end)
        b:SetScript("OnEnter", function(self)
            self:Paint(true)
            GameTooltip:SetOwner(self, "ANCHOR_TOP")
            GameTooltip:AddLine(name, 1, 0.82, 0)
            GameTooltip:AddLine(selected and "Click to turn off" or "Click to show only these (pick several if you like)", 0.8, 0.8, 0.8)
            GameTooltip:Show()
        end)
        -- clicked: the tooltip under the mouse says what a click does now
        if b:IsMouseOver() and GameTooltip:GetOwner() == b then b:GetScript("OnEnter")(b) end
        x = x + ICON_CHIP + 3
        rowH = ICON_CHIP + 4
    end
    local function newRow() x, indent = 0, 0; y = y + rowH; rowH = 24 end
    local function label(text, iconRow)
        local fs = chipLabels:Get()
        fs:SetPoint("TOPLEFT", x, -(y + (iconRow and 8 or 4)))
        fs:SetText(text)
        x = x + 44
        indent = 44
    end

    for _, k in ipairs({ { "upgrades", "Gear for me" }, { "all", "All rewards" }, { "bag", "Bags" }, { "other", "Other" } }) do
        chip(k[2], flt.kind == k[1], function() flt.kind = k[1]; flt.sub = nil end)
    end
    if flt.kind == "upgrades" or flt.kind == "all" then
        -- slots and stats: click several; nothing on = all of them
        newRow()
        label("Slot", true)
        for _, c in ipairs(R.SLOT_CHIPS) do
            iconChip(c[1], c[2], SLOT_ICONS[c[1]] or "INV_Misc_QuestionMark", nil, flt.slots[c[1]],
                function() flt.slots[c[1]] = (not flt.slots[c[1]]) or nil; flt.sub = nil end)
        end
        newRow()
        label("Stat", true)
        for _, c in ipairs(R.STAT_CHIPS) do
            iconChip(c[1], c[2], STAT_ICONS[c[1]] or "INV_Misc_QuestionMark", STAT_SHORT[c[1]], flt.stats[c[1]],
                function() flt.stats[c[1]] = (not flt.stats[c[1]]) or nil end)
        end
        if next(flt.slots) or next(flt.stats) then
            x = x + 6
            local yIcon = y
            y = y + 4 -- the text button sits centred on the icon row
            chip("Clear", false, function() wipe(flt.slots); wipe(flt.stats); flt.sub = nil end)
            y = yIcon
        end
        -- weapon and armor types, when you picked a slot
        if next(flt.slots) then
            local keys = {}
            for k in pairs(subs) do
                local kind, id = k:match("^(%a+):(%d+)$")
                local names = kind == "weapon" and R.WEAPON or kind == "armor" and R.ARMOR
                if names and names[tonumber(id)] and not (kind == "armor" and tonumber(id) == 0) then
                    table.insert(keys, { key = k, name = names[tonumber(id)] })
                end
            end
            if #keys > 1 then
                table.sort(keys, function(a, b) return a.name < b.name end)
                newRow()
                label("Type")
                chip("All types", flt.sub == nil, function() flt.sub = nil end)
                for _, k in ipairs(keys) do chip(k.name, flt.sub == k.key, function() flt.sub = k.key end) end
            elseif flt.sub then
                flt.sub = nil
            end
        end
    end
    newRow()
    local CHECK = "|TInterface\\Buttons\\UI-CheckBox-Check:14|t"
    chip((flt.canGet and CHECK or "") .. "Can get now", flt.canGet, function() flt.canGet = not flt.canGet end)
    chip((flt.usable and CHECK or "") .. "Usable by me", flt.usable, function() flt.usable = not flt.usable end)
    chip((flt.hideDone and CHECK or "") .. "Hide done", flt.hideDone, function() flt.hideDone = not flt.hideDone end)
    chip((flt.dungeon and CHECK or "") .. "Dungeons only", flt.dungeon, function() flt.dungeon = not flt.dungeon end)
    newRow()
    for _, k in ipairs({ { "any", "Any level" }, { "now", "Up to my level" }, { "soon", "Next 5 levels" } }) do
        chip(k[2], flt.level == k[1], function() flt.level = k[1] end)
    end
    x = x + 12
    for _, k in ipairs({ { "best", "Highest item level" }, { "level", "Lowest level first" } }) do
        chip(k[2], flt.sort == k[1], function() flt.sort = k[1] end)
    end
    y = y + 30

    local st = R.stats or {}
    summary:SetText(("%d reward%s found.%s%s  |cff808080From QuestieDB%s.|r"):format(#list, #list == 1 and "" or "s",
        (flt.canGet and cantGet > 0) and (" |cff808080%d hidden that you can't get.|r"):format(cantGet) or "",
        (loading or 0) > 0 and (" |cff808080Reading %d more items...|r"):format(loading) or "",
        (st.learned or 0) > 0 and (" and " .. st.learned .. " seen at quest givers") or ""))

    -- the wish list works in both ways of levelling: making the journey switches to it
    local useJourney = QCB.Journey ~= nil
    if useJourney then
        local w = QCB.Journey.WishSummary()
        if w.count > 0 then
            local b = WishBar()
            b:ClearAllPoints()
            b:SetPoint("TOPLEFT", 0, -y)
            b:Show()
            b.title:SetText(("Wish list: %d reward%s  |cffbbbbbb%s|r"):format(w.count, w.count == 1 and "" or "s", w.names))
            local need = {}
            if w.quests > 0 then table.insert(need, ("%d quest%s"):format(w.quests, w.quests == 1 and "" or "s")) end
            if #w.dungeons > 0 then table.insert(need, "|cffff9a3a" .. table.concat(w.dungeons, ", ") .. " (group)|r") end
            if #w.zones > 0 then table.insert(need, table.concat(w.zones, ", ")) end
            b.sub:SetText((#need > 0 and ("Needs " .. table.concat(need, "; ")) or "")
                .. (QCB.UseRXP() and "  |cff808080(switches you from RestedXP to the journey)|r" or ""))
            y = y + 50
        end
    end

    if #list == 0 then
        local fs = textRows:Get()
        fs:SetPoint("TOPLEFT", 4, -y)
        fs:SetText("|cff808080No quest rewards match. Try another filter, or turn off \"Can get now\" / \"Usable by me\" / \"Hide done\".|r")
        y = y + 22
    end
    for i, e in ipairs(list) do
        if i > 150 then
            local fs = textRows:Get()
            fs:SetPoint("TOPLEFT", 4, -y)
            fs:SetText(("|cff808080... and %d more. Pick a narrower filter.|r"):format(#list - 150))
            y = y + 20
            break
        end
        local r = rewardRows:Get()
        r:SetPoint("TOPLEFT", 0, -y)
        r.itemId, r.questId, r.source = e.itemId, e.questId, e.source
        r.why, r.firstStep, r.maybeAfter = e.why, e.firstStep, (not e.done) and R.MaybeAfter(e.questId) or nil
        local name, link, quality = R.ItemDisplay(e.itemId)
        r.link = link
        local color = quality and ITEM_QUALITY_COLORS and ITEM_QUALITY_COLORS[quality]
        local lv = ""
        if e.kind ~= "bag" and (e.ilvl or 0) > 0 then
            lv = ("  |cff808080item level %d%s|r"):format(e.ilvl, (e.reqLevel or 0) > 0 and (", needs level " .. e.reqLevel) or "")
        end
        if e.gain then
            -- how much better than what you have
            lv = lv .. (e.kind == "bag" and ("  |cff40ff40+%d slots|r |cff808080(your smallest bag has %d)|r"):format(e.gain, e.have or 0)
                or ("  |cff40ff40+%d|r |cff808080over your %s (%d)|r"):format(e.gain, e.slotName or "slot", e.have or 0))
        end
        if e.dps then
            lv = lv .. ("  |cff40ff40+%.1f damage per second|r |cff808080(yours %.1f)|r"):format(e.dps, e.myDps)
        end
        if e.tip then lv = "  |cffffb040worth getting|r" .. lv end
        local planned = QCB.Journey and QCB.Journey.PlannedStep and QCB.Journey.PlannedStep(e.questId)
        if QCB.Journey and QCB.Journey.IsGoal(e.questId) then lv = lv .. "  |cffffb040your goal|r"
        elseif planned then lv = lv .. ("  |cffffb040on your route (step %d)|r"):format(planned) end
        r.planned = planned
        local statText = (e.kind == "weapon" or e.kind == "armor" or e.kind == "jewelry")
            and R.StatText(e.stats or R.Stats(e.itemId), next(flt.stats) and flt.stats) or nil
        if statText then lv = "  |cff7db8ff" .. statText .. "|r" .. lv end
        r.name:SetText(("%s%s|r  |cffbbbbbb%s|r%s"):format(color and color.hex or "|cffffffff", name, e.typeText, lv))
        local where = e.zone and QCB.ZoneName(e.zone) or "?"
        local note = ""
        if not e.canGet and e.why then
            note = "|cffff6060Can't get: " .. e.why .. "|r  "
        elseif e.firstStep then
            note = "|cffffb040" .. e.firstStep:gsub("^locked", "Locked") .. "|r  "
        elseif r.maybeAfter then
            note = "|cffffb040May need " .. QCB.QuestName(r.maybeAfter) .. " first|r  "
        end
        local dungeon = QCB.DungeonOf(e.questId)
        if dungeon then where = "|r|cffff9a3a" .. (QCB.DungeonName(dungeon) or where) .. " (group)|r|cff808080" end
        r.sub:SetText(("%s%s %s  |cff808080[%d] %s%s|r"):format(note, StatusLabel(e.questId), QCB.QuestName(e.questId), e.level, where,
            e.chainText and (" - " .. e.chainText) or ""))
        r.icon.item = true -- item icons keep their colors in the dark look
        r.icon:SetTexture(e.icon or 134400)
        QCB.Fill(r.bg, 1, 1, 1, e.done and 0.02 or 0.05)
        r:SetAlpha(e.done and 0.55 or 1)
        local info = (not e.done) and QCB.StarterInfo(e.questId)
        r.map:SetShown(info ~= nil and info ~= false and info.mapZone ~= nil and info.mapX ~= nil and info.mapX >= 0)
        local q = QCB.quests[e.questId]
        r.chain:SetShown(q ~= nil and q.zone ~= nil)
        r.guide:SetShown(not e.done and QCB.UseRXP())
        local wantable = not e.done and e.canGet and useJourney and not QCB.Journey.IsGoal(e.questId) and not planned
        r.want:SetShown(wantable)
        r.want:SetChecked(wantable and QCB.Journey.IsWished(e.questId) or false)
        -- already on your route: "Do next" moves it up
        r.journey:SetShown(not e.done and useJourney and planned ~= nil and planned > 3)
        r.journey:SetText("Do next")
        y = y + 38
    end

    -- Bags the data knows without saying where they come from (often new Forever quest rewards)
    if flt.kind == "bag" and R.UnlinkedBags then
        local unlinked = R.UnlinkedBags()
        if #unlinked > 0 then
            y = y + 10
            local fs = textRows:Get()
            fs:SetPoint("TOPLEFT", 4, -y)
            fs:SetText(GOLD .. "New Forever bags with no known quest|r  |cff808080QuestieDB knows these bags, but not which quest " ..
                "gives them. Once you have the quest in your log, the bag moves up with its quest.|r")
            fs:SetWidth(CONTENT_W - 10)
            y = y + 34
            for _, e in ipairs(unlinked) do
                local r = rewardRows:Get()
                r:SetPoint("TOPLEFT", 0, -y)
                r.itemId, r.questId, r.source = e.itemId, nil, nil
                r.why, r.firstStep, r.maybeAfter = nil, nil, nil
                local name, link, quality = R.ItemDisplay(e.itemId)
                r.link = link
                local color = quality and ITEM_QUALITY_COLORS and ITEM_QUALITY_COLORS[quality]
                r.name:SetText(("%s%s|r  |cffbbbbbb%s|r"):format(color and color.hex or "|cffffffff", name, e.typeText))
                local known = R.BAG_SOURCE and R.BAG_SOURCE[e.itemId]
                r.sub:SetText(known and ("|cffd8c8a0" .. known .. "|r") or "|cff808080Quest unknown in the data|r")
                r.icon.item = true -- item icons keep their colors in the dark look
                r.icon:SetTexture(e.icon or 134400)
                QCB.Fill(r.bg, 1, 1, 1, 0.03)
                r:SetAlpha(0.85)
                r.map:Hide(); r.chain:Hide(); r.guide:Hide(); r.journey:Hide(); r.want:Hide()
                y = y + 38
            end
        end
    end
    mainChild:SetHeight(math.max(y, 1))
end

----------------------------------------------------------------------------------------------
-- Journey view: the whole plan (Journey.lua), grouped by zone
----------------------------------------------------------------------------------------------

local journeyRows = Pool(function()
    local r = CreateFrame("Button", nil, mainChild)
    r:SetSize(CONTENT_W - 4, 20)
    r:RegisterForClicks("LeftButtonUp", "RightButtonUp")
    r:SetHighlightTexture("Interface\\QuestFrame\\UI-QuestTitleHighlight", "ADD")
    r.bg = r:CreateTexture(nil, "BACKGROUND")
    r.bg:SetAllPoints()
    r.num = r:CreateFontString(nil, "OVERLAY", "GameFontDisableSmall")
    r.num:SetPoint("LEFT", 4, 0)
    r.num:SetWidth(24)
    r.num:SetJustifyH("RIGHT")
    r.text = r:CreateFontString(nil, "OVERLAY", "GameFontHighlight")
    r.text:SetPoint("LEFT", 34, 0)
    r.text:SetPoint("RIGHT", -4, 0)
    r.text:SetJustifyH("LEFT")
    r.text:SetWordWrap(false)
    -- "Remove" on the goal rows
    r.remove = CreateFrame("Button", nil, r, "UIPanelButtonTemplate")
    r.remove:SetSize(66, 18)
    r.remove:SetPoint("RIGHT", -4, 0)
    r.remove:SetText("Remove")
    r.remove:Hide()
    r.remove:SetScript("OnClick", function(self)
        local p = self:GetParent()
        if p.onRemove then p.onRemove(); QCB.Refresh() end
    end)
    r:SetScript("OnClick", function(self, button)
        if button == "RightButton" then
            if self.skipId then QCB.Journey.ShowStepMenu(self, self.skipId) end
            if self.goalId then QCB.Journey.RemoveGoal(self.goalId); QCB.Refresh() end
        elseif self.openView then
            QCB.db.lastZone = self.openView
            QCB.Refresh(true)
        elseif self.dungeonId then
            if QCB.Journey.IsDungeonGoal(self.dungeonId) then
                QCB.Journey.RemoveDungeon(self.dungeonId)
            else
                QCB.Journey.AddDungeon(self.dungeonId)
            end
            QCB.Refresh()
        elseif self.goalId then
            QCB.FocusQuest(self.goalId)
        elseif self.unskipId then
            QCB.Journey.State().skipped[self.unskipId] = nil
            QCB.Journey.Extend("put back")
        elseif self.questId then
            QCB.FocusQuest(self.questId)
        end
    end)
    r:SetScript("OnEnter", function(self)
        if not self.tip then return end
        GameTooltip:SetOwner(self, "ANCHOR_RIGHT")
        GameTooltip:AddLine(self.tip, 1, 1, 1, true)
        GameTooltip:Show()
    end)
    r:SetScript("OnLeave", function() GameTooltip:Hide() end)
    return r
end)
-- rows are reused with other widths (the Endgame page indents chain rows): back to full width
do
    local get = journeyRows.Get
    function journeyRows:Get()
        local r = get(self)
        r:SetWidth(CONTENT_W - 4)
        r.openView = nil
        r.onRemove = nil
        r.remove:Hide()
        r.text:SetPoint("RIGHT", -4, 0)
        return r
    end
end

-- Rows with an icon, a name, a line under it and a button (Endgame page, "What do you want to do?")
local endgameRows = Pool(function()
    local r = CreateFrame("Button", nil, mainChild)
    r:SetSize(CONTENT_W - 4, 38)
    r:SetHighlightTexture("Interface\\QuestFrame\\UI-QuestTitleHighlight", "ADD")
    r.bg = r:CreateTexture(nil, "BACKGROUND")
    r.bg:SetAllPoints()
    r.icon = r:CreateTexture(nil, "ARTWORK")
    r.icon:SetSize(30, 30)
    r.icon:SetPoint("LEFT", 4, 0)
    r.name = r:CreateFontString(nil, "OVERLAY", "GameFontNormal")
    r.name:SetPoint("TOPLEFT", 40, -4)
    r.name:SetPoint("RIGHT", -120, 0)
    r.name:SetJustifyH("LEFT")
    r.name:SetWordWrap(false)
    r.sub = r:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    r.sub:SetPoint("BOTTOMLEFT", 40, 5)
    r.sub:SetPoint("RIGHT", -120, 0)
    r.sub:SetJustifyH("LEFT")
    r.sub:SetWordWrap(false)
    r.btn = CreateFrame("Button", nil, r, "UIPanelButtonTemplate")
    r.btn:SetSize(108, 22)
    r.btn:SetPoint("RIGHT", -4, 0)
    r.btn:SetScript("OnClick", function(self)
        local p = self:GetParent()
        if p.onButton then p.onButton() end
        QCB.Refresh()
    end)
    r.btn:SetScript("OnEnter", function(self)
        local p = self:GetParent()
        if not p.btnTip then return end
        GameTooltip:SetOwner(self, "ANCHOR_TOP")
        GameTooltip:AddLine(p.btnTip, 1, 1, 1, true)
        GameTooltip:Show()
    end)
    r.btn:SetScript("OnLeave", function() GameTooltip:Hide() end)
    r:SetScript("OnClick", function(self) if self.onClick then self.onClick(); QCB.Refresh() end end)
    r:SetScript("OnEnter", function(self)
        if not self.tip then return end
        GameTooltip:SetOwner(self, "ANCHOR_RIGHT")
        GameTooltip:AddLine(self.tip, 1, 1, 1, true)
        GameTooltip:Show()
    end)
    r:SetScript("OnLeave", function() GameTooltip:Hide() end)
    return r
end)

-- Each zone its own icon (they all had the same map); checked, for a client without one of them
do
    local I = "Interface\\Icons\\"
    local ICONS = {
        [14] = "Spell_Arcane_TeleportOrgrimmar", [215] = "Spell_Arcane_TeleportThunderBluff", [85] = "Spell_Arcane_TeleportUnderCity",
        [12] = "Spell_Arcane_TeleportStormWind", [1] = "Spell_Arcane_TeleportIronForge", [141] = "Spell_Arcane_TeleportDarnassus",
        [493] = "Spell_Arcane_TeleportMoonglade",
        [17] = "Ability_Hunter_Pet_TallStrider", [406] = "Ability_Hunter_EagleEye", [331] = "Spell_Nature_ProtectionformNature",
        [400] = "Ability_Hunter_Pet_WindSerpent", [405] = "Ability_Hunter_Pet_Scorpid", [15] = "INV_Misc_Head_Dragon_Black",
        [148] = "Ability_Hunter_Pet_Crab", [357] = "Ability_Hunter_Pet_Hyena", [440] = "Ability_Hunter_Pet_Turtle",
        [16] = "Spell_Frost_SummonWaterElemental", [361] = "Spell_Nature_CorrosiveBreath", [490] = "Ability_Mount_Raptor",
        [618] = "Spell_Frost_FrostBolt02", [1377] = "Spell_Nature_InsectSwarm",
        [130] = "Ability_Hunter_Pet_Wolf", [267] = "INV_Misc_Head_Human_01", [45] = "Spell_Nature_EarthElemental_Totem",
        [47] = "INV_Misc_Head_Troll_01", [40] = "Ability_Hunter_Pet_Boar", [38] = "Ability_Hunter_Pet_Crocolisk",
        [44] = "INV_Misc_Head_Gnoll_01", [10] = "Ability_Hunter_Pet_Spider", [11] = "Ability_Hunter_Pet_Raptor",
        [33] = "Ability_Hunter_Pet_Gorilla", [3] = "Ability_Hunter_Pet_Vulture", [8] = "INV_Misc_MonsterClaw_04",
        [51] = "Spell_Fire_Volcano", [46] = "INV_Misc_Head_Dragon_Red", [4] = "Spell_Shadow_SummonFelHunter",
        [28] = "Spell_Shadow_RaiseDead", [139] = "Spell_Shadow_CallofBone", [41] = "Ability_Hunter_Pet_Bat",
    }
    function QCB.ZoneIcon(zone)
        local path = ICONS[zone] and I .. ICONS[zone]
        if path and (not GetFileIDFromPath or GetFileIDFromPath(path)) then return path end
        return I .. "INV_Misc_Map_01"
    end
end

local function LayoutJourney()
    zoneTitle:SetText("Your journey")
    local J = QCB.Journey
    if not J then summary:SetText(""); mainChild:SetHeight(1); return end
    local active = J.IsActive()
    if active and not J.plan then J.Replan("page") end
    local plan = J.plan

    local y, x = 2, 0
    local function chip(label, onClick, tip)
        local b = chipButtons:Get()
        b:SetText(label)
        b:SetWidth(b:GetFontString():GetStringWidth() + 24)
        b:SetPoint("TOPLEFT", x, -y)
        b:UnlockHighlight()
        b:GetFontString():SetTextColor(1, 0.82, 0)
        b:SetScript("OnClick", function() onClick(); QCB.Refresh() end)
        b:SetScript("OnEnter", function(self)
            GameTooltip:SetOwner(self, "ANCHOR_TOP")
            GameTooltip:AddLine(tip, 1, 1, 1, true)
            GameTooltip:Show()
        end)
        b:SetScript("OnLeave", function() GameTooltip:Hide() end)
        x = x + b:GetWidth() + 4
    end
    if active then
        chip("Pause journey", J.Pause, "Hide the tracker. Your journey picks up again when you start it.")
        chip("Plan again", function() J.Replan("button") end, "Plan from where you are now.")
        chip("Start over", function() StaticPopup_Show("QUESTWEAVER_START_OVER") end,
            "Take out everything you added (goals, dungeons, zones) and plan again from where you are. At the top level your journey is then empty, ready for what you choose.")
        if (UnitLevel("player") or 0) >= 50 then
            chip("Endgame goals", function() QCB.db.lastZone = ENDGAME_VIEW end, "Keys, attunements, Tier 0 and Tier 0.5: add one and it joins your journey.")
        end
    else
        chip("Start my journey", J.Start, "Plan the next quests from where you are and show them in a tracker while you play.")
    end
    local skipped = J.State().skipped
    local nSkipped = 0
    for _ in pairs(skipped) do nSkipped = nSkipped + 1 end
    if nSkipped > 0 then
        chip(("Put back %d left out"):format(nSkipped), J.ClearSkipped, "Put every quest you left out back into your journey.")
    end
    y = y + 30

    local function text(s, indent, h)
        local fs = textRows:Get()
        fs:SetPoint("TOPLEFT", indent or 4, -y)
        fs:SetWidth(CONTENT_W - 10 - (indent or 4))
        fs:SetText(s)
        y = y + (h or 20)
        return fs
    end

    -- Dungeons for your level: add one and its quests join the route (one run with a group);
    -- shown before you start a journey too (adding one starts it)
    local function DungeonList()
        local dungeons = J.DungeonsForLevel and J.DungeonsForLevel() or {}
        if #dungeons == 0 then return end
        y = y + 10
        text(GOLD .. "Dungeons for your level|r  |cff808080(click to add one to your journey, or take it out)|r")
        for _, d in ipairs(dungeons) do
            local r = journeyRows:Get()
            r:SetPoint("TOPLEFT", 0, -y)
            r.questId, r.skipId, r.unskipId, r.goalId, r.dungeonId = nil, nil, nil, nil, d.id
            local added = J.IsDungeonGoal(d.id)
            r.num:SetText(added and "|cffff9a3a+|r" or "")
            r.text:SetText(("%s%s|r  |cff808080level %d-%d, %d quest%s%s|r"):format(added and "|cffff9a3a" or "|cffbbbbbb",
                d.name, d.lo, d.hi, d.quests, d.quests == 1 and "" or "s", added and ", in your journey" or ""))
            QCB.Fill(r.bg, 0, 0, 0, 0)
            r.tip = added and "In your journey. Click to take it out."
                or "Click to add it: its quests on the way, one run with a group, then the route goes on from your new level."
            y = y + 20
        end
    end

    -- Choosing what to do: zones to quest in (any level), and at the top level everything the
    -- journey can hold (nothing is picked for you there)
    local function FirstStepIn(zone)
        if not (plan and plan.steps) then return nil end
        for i, s in ipairs(plan.steps) do
            if not s.done and not s.skipped and s.quest and s.zone == zone then return i end
        end
    end
    local function ChoiceRow(icon, name, sub, btnText, btnTip, onButton, onClick, tip, lit)
        local r = endgameRows:Get()
        r:SetPoint("TOPLEFT", 0, -y)
        r:SetWidth(CONTENT_W - 4)
        r.icon.item = true
        r.icon:SetTexture(icon)
        r.icon:SetDesaturated(false)
        r.name:SetText(name)
        r.sub:SetText(sub or "")
        QCB.Fill(r.bg, 0.25, 0.18, 0.08, lit and 0.5 or 0)
        r.btn:SetShown(btnText ~= nil)
        if btnText then r.btn:SetText(btnText) end
        r.btnTip, r.onButton, r.onClick, r.tip = btnTip, onButton, onClick, tip
        y = y + 40
    end
    -- 3 zones at a time, the one you chose counted; "Other zones" shows the next ones
    local ZONES = 3
    local function ZoneRows(open)
        local manual = J.Manual and J.Manual()
        local choices = J.ZoneChoices and J.ZoneChoices() or {}
        local byZone, rows = {}, {}
        for _, c in ipairs(choices) do byZone[c.zone] = c end
        -- yours first (in your order), then the best for you
        for _, z in ipairs(J.FocusZones and J.FocusZones() or {}) do
            table.insert(rows, byZone[z] or { zone = z, count = 0, log = 0 })
            byZone[z] = nil
        end
        local nMine = #rows
        for _, c in ipairs(choices) do if byZone[c.zone] then table.insert(rows, c) end end
        local limit = open and math.max(2, ZONES - nMine) or 0
        local from = nMine + (QCB.zonePage or 0) * limit
        if open and from >= #rows then QCB.zonePage, from = nil, nMine end
        for i, c in ipairs(rows) do
          if i <= nMine or (i > from and i <= from + limit) then
            local chosen = i <= nMine
            local at = chosen and FirstStepIn(c.zone)
            local cont = not chosen and QCB.ContinentName and QCB.ContinentName(c.zone)
            local FIT = { easy = "|cffbbbbbbeasy, less XP|r", good = "|cff40bf40good for your level|r",
                mixed = "|cffff9a3asome too strong for you|r", hard = "|cffff4040too strong for you|r" }
            local lvl = c.fit and (", level %s: %s"):format(c.lo == c.hi and c.lo or (c.lo .. "-" .. c.hi), FIT[c.fit]) or ""
            local sub = ("%d quest%s%s%s%s"):format(c.count, c.count == 1 and "" or "s", lvl,
                c.log > 0 and (", %d in your log"):format(c.log) or "", cont and ("  |cff808080" .. cont .. "|r") or "")
            if chosen then sub = sub .. (at and ("  |cffff9a3a> step %d of your journey|r"):format(at) or "  |cffff9a3a> in your journey|r") end
            ChoiceRow(QCB.ZoneIcon(c.zone), (chosen and "|cffff9a3a" or "|cffffd100") .. (QCB.ZoneName(c.zone) or "?") .. "|r"
                .. (c.here and "  |cff808080you're here|r" or (c.suggested and "  |cff40bf40suggested|r" or "")), sub,
                chosen and "Take out" or "Quest here",
                chosen and "Take this zone out of your journey." or
                    (manual and "Your journey goes here: the zone's quests for your level." or
                    "Your journey goes here next, in place of the zone you chose before."),
                function() QCB.zonePage = nil; if chosen then J.StopZone(c.zone) else J.QuestHere(c.zone) end; J.ForgetChoices() end,
                function() QCB.db.lastZone = c.zone end, "Click: see this zone's quests.", chosen)
          end
        end
        if open and #rows - nMine > limit then
            ChoiceRow("Interface\\Icons\\INV_Misc_Map_02", "|cffbbbbbbOther zones|r", nil, "Show others", "Show other zones with quests for you.",
                function() QCB.zonePage = (QCB.zonePage or 0) + 1 end, function() QCB.zonePage = (QCB.zonePage or 0) + 1 end, nil, false)
        end
    end
    -- Quest rewards you want: pick them on the rewards page (Want), then one journey for all
    local function RewardsRow()
        local nWish = 0
        for _ in pairs(J.Wish and J.Wish() or {}) do nWish = nWish + 1 end
        local open = function()
            QCB.db.lastZone = REWARDS_VIEW
            if QCB.rewardFilter and nWish == 0 then QCB.rewardFilter.kind = "all" end
        end
        ChoiceRow("Interface\\Icons\\INV_Box_01", "|cffffd100Gear from quest rewards|r",
            nWish > 0 and ("|cffff9a3a%d on your wish list|r: Make my journey on the rewards page"):format(nWish)
                or "Pick the rewards you want (by slot and stat), then one journey gets them all",
            "Choose", "Open Quest rewards: tick Want on the rewards you'd like, then Make my journey.",
            open, open, "Click: open Quest rewards.", nWish > 0)
    end
    local function ChoiceBlock()
        local manual = J.Manual and J.Manual()
        if J.PruneEndgame then pcall(J.PruneEndgame) end
        y = y + 6
        if manual then
            text(GOLD .. "What do you want to do?|r  |cff808080(at the top level your journey holds only what you choose)|r")
            local nEnd = 0
            for _ in pairs(J.EndgameGoals and J.EndgameGoals() or {}) do nEnd = nEnd + 1 end
            for _ in pairs(J.FarmGoals and J.FarmGoals() or {}) do nEnd = nEnd + 1 end
            ChoiceRow("Interface\\Icons\\INV_Misc_Key_14", "|cffffd100Keys, attunements, Tier 0 and Tier 0.5|r",
                nEnd > 0 and ("|cffff9a3a%d in your journey|r"):format(nEnd) or "Blackrock Spire, Scholomance, Stratholme, Dire Maul; your dungeon sets",
                "Open", "The Endgame page: what you've done, what's next, + Journey.", function() QCB.db.lastZone = ENDGAME_VIEW end,
                function() QCB.db.lastZone = ENDGAME_VIEW end, "Click: open the Endgame page.", nEnd > 0)
            local nLog = 0
            for id in pairs(QCB.quests) do if QCB.IsOnQuest(id) then nLog = nLog + 1 end end
            local useLog = J.UsesLog and J.UsesLog()
            ChoiceRow("Interface\\Icons\\INV_Misc_Book_09", "|cffffd100The quests in your log|r",
                ("%d quest%s%s"):format(nLog, nLog == 1 and "" or "s", useLog and "  |cffff9a3a> in your journey|r" or ""),
                useLog and "Take out" or "+ Journey", useLog and "Take your quest log out of the journey." or "Plan every quest in your log.",
                function() J.SetUseLog(not useLog) end, nil, nil, useLog)
            RewardsRow()
            y = y + 4
            text(GOLD .. "Quest in a zone|r  |cff808080(zones with quests for your level, best first)|r")
            ZoneRows(true)
        else
            RewardsRow()
            local open = QCB.db.zonesOpen
            ChoiceRow("Interface\\Icons\\INV_Misc_Spyglass_03", "|cffffd100Quest somewhere else|r",
                "Bored here? See which zones fit your level: your journey goes there next", open and "Close" or "Choose a zone",
                open and "Hide the zones." or "Show zones with quests for your level.",
                function() QCB.db.zonesOpen = not open or nil end, function() QCB.db.zonesOpen = not open or nil end,
                nil, false)
            ZoneRows(open) -- (closed: only the zone you chose)
        end
    end

    if not active and not plan then
        summary:SetText("A personal guide from wherever you are, at any level.")
        text("|cffd8c8a0Start your journey and Questweaver looks at your level and quest log, picks the best place to quest " ..
            "right now, and plans the next quests there: who to talk to, what to kill, where to turn in, when to fly. " ..
            "A small tracker shows the next 10 steps while you play. It follows what you do and plans again when you " ..
            "level up, pick up something else, or run out of steps.|r", 4, 60)
        text("|cff808080Right-click a step to skip it, do it next, do it later or leave the quest out. Want a certain quest " ..
            "or reward? Right-click it in Quest chains or Search, or tick Want in Quest rewards. Planned from " ..
            "QuestieDB's data, not hand-written: if a step is wrong, press Report on the tracker.|r", 4, 54)
        if QCB.UseRXP() then
            text("|cff808080You level with RestedXP's guides now. Starting your journey (or Quest here) switches to " ..
                "the journey; Settings, \"Level with\" switches back.|r", 4, 40)
        elseif QCB.HasRXP() then
            text("|cff808080Level with RestedXP's guides instead? Settings, \"Level with\": Questweaver then shows what " ..
                "your guide is missing, and the journey stays out of the way.|r", 4, 40)
        end
        ChoiceBlock()
        DungeonList()
        mainChild:SetHeight(y)
        return
    end
    if not plan or #plan.steps == 0 then
        local manual = J.Manual and J.Manual()
        summary:SetText(plan and plan.error and ("Couldn't plan: " .. plan.error)
            or (manual and "Your journey is empty: choose what to do below." or "Nothing to plan from here right now."))
        if not manual then text("|cff808080Level up, choose a zone below, or press Plan again.|r") end
        ChoiceBlock()
        DungeonList()
        mainChild:SetHeight(y)
        return
    end

    local names = {}
    for _, z in ipairs(plan.zones or {}) do table.insert(names, QCB.ZoneName(z)) end
    summary:SetText(("%d steps left%s.  |cff808080Planned %s ago at level %d.%s|r"):format(plan.left or #plan.steps,
        #names > 0 and (" in " .. table.concat(names, ", ")) or "", SecondsToTime and SecondsToTime(math.max(time() - plan.made, 1)) or "",
        plan.level or 0, active and "" or "  Paused."))

    -- what you chose and can choose first, above the long list of steps
    ChoiceBlock()
    DungeonList()
    y = y + 6

    -- Your goals: endgame goals, farm runs and quests you added, with where they are in the route
    do
        local rows = {}
        local inEndgame = {}
        for key, e in pairs(J.EndgameGoals and J.EndgameGoals() or {}) do
            local st = J.EndgameStatus(key)
            local def
            for _, g in ipairs(J.ENDGAME) do if g.key == key then def = g end end
            if def and st then
                if e.final then inEndgame[e.final] = true end
                local label, at = J.StepRowText(st.next)
                table.insert(rows, { text = ("|cffffd100%s|r  |cff808080%s|r"):format(def.title, def.what),
                    at = at, label = label, view = ENDGAME_VIEW, tip = "An endgame goal. Click: open the Endgame page.", done = st.done,
                    remove = function() J.RemoveEndgame(key) end })
            end
        end
        for d, f in pairs(J.FarmGoals and J.FarmGoals() or {}) do
            table.insert(rows, { text = "|cffff9a3a" .. J.FarmText({ dungeon = d, items = f.items }) .. "|r",
                label = (J.StepRowText(nil, d)), at = select(2, J.StepRowText(nil, d)), view = ENDGAME_VIEW, farm = true,
                tip = "A farm run (Tier 0). Click: open the Endgame page.", remove = function() J.RemoveFarm(d) end })
        end
        -- dungeons you added (an endgame goal's dungeons are part of that goal)
        local endgameDungeon = {}
        for _, g in ipairs(J.ENDGAME or {}) do
            if g.dungeon and (J.EndgameGoals() or {})[g.key] then endgameDungeon[g.dungeon] = true end
        end
        for d, g in pairs(J.DungeonGoals and J.DungeonGoals() or {}) do
            if not g.endgame and not endgameDungeon[d] then
                local first
                for _, id in ipairs(J.GoalDungeonQuests(d)) do
                    local _, at = J.StepRowText(id)
                    if at and (not first or at < first.at) then first = { id = id, at = at } end
                end
                table.insert(rows, { text = ("|cffffd100%s|r  |cff808080dungeon, %d quests|r"):format(QCB.DungeonName(d) or QCB.ZoneName(d), #J.GoalDungeonQuests(d)),
                    label = first and (J.StepRowText(first.id)), at = first and first.at, dungeon = true,
                    tip = "A dungeon you added: its quests are on your route.", remove = function() J.RemoveDungeon(d) end })
            end
        end
        for qid, g in pairs(J.Goals and J.Goals() or {}) do
            if not inEndgame[qid] then
                local item = g.item and ((C_Item and C_Item.GetItemNameByID and C_Item.GetItemNameByID(g.item)) or ("item " .. g.item))
                table.insert(rows, { text = ("|cffffd100%s|r%s"):format(QCB.QuestName(qid), item and ("  |cff808080for " .. item .. "|r") or ""),
                    label = (J.StepRowText(qid)), at = select(2, J.StepRowText(qid)), goalId = qid, tip = "A quest you added. Click: show its chain.",
                    remove = function() J.RemoveGoal(qid) end })
            end
        end
        if #rows > 0 then
            table.sort(rows, function(a, b) return (a.at or 9999) < (b.at or 9999) end)
            y = y + 4
            text(GOLD .. "Your goals|r  |cff808080(what you added, and the step it starts at)|r")
            for _, it in ipairs(rows) do
                local r = journeyRows:Get()
                r:SetPoint("TOPLEFT", 0, -y)
                r.questId, r.skipId, r.unskipId, r.goalId, r.dungeonId = nil, nil, nil, it.goalId, nil
                r.openView = it.view
                r.num:SetText(it.view and (it.goalId == nil and it.farm and "|TInterface\\Icons\\INV_Misc_Bag_10:14|t" or "|TInterface\\Icons\\INV_Misc_Key_14:14|t")
                    or (it.dungeon and "|cffff9a3a+|r") or "|TInterface\\GossipFrame\\AvailableQuestIcon:14|t")
                r.onRemove = it.remove
                r.remove:SetShown(it.remove ~= nil)
                if it.remove then r.text:SetPoint("RIGHT", -76, 0) end
                r.text:SetText(it.text .. ((it.done and "  |cff40ff40done|r") or (it.label and ("  |cffff9a3a> " .. it.label .. "|r")) or "  |cff808080not planned yet|r"))
                QCB.Fill(r.bg, 0, 0, 0, 0)
                r.tip = it.tip
                y = y + 20
            end
            y = y + 6
        end
    end

    local cur = J.Current()
    local lastZone, n = nil, 0
    for i, s in ipairs(plan.steps) do
        local z = s.zone or s.toZone
        if z and z ~= lastZone and (s.quest or s.kind == "level") then
            y = y + 6
            text(GOLD .. QCB.ZoneName(z) .. "|r", 4, 20)
            lastZone = z
        elseif s.kind == "fly" or s.kind == "travel" then
            lastZone = nil
        end
        local r = journeyRows:Get()
        r:SetPoint("TOPLEFT", 0, -y)
        n = n + 1
        r.questId, r.skipId, r.unskipId, r.goalId, r.dungeonId = s.quest, s.quest, nil, nil, nil
        r.num:SetText(i == cur and (GOLD .. ">|r") or tostring(i))
        local text = J.StepText(s)
        if s.done then
            text = "|cff808080" .. text:gsub("|c%x%x%x%x%x%x%x%x", ""):gsub("|r", "") .. "  (done)|r"
        elseif s.waiting then
            text = "|cff808080" .. text:gsub("|c%x%x%x%x%x%x%x%x", ""):gsub("|r", "") .. (s.needsItem and ("  (when you have " .. s.needsItem .. ")|r") or "  (when you reach it)|r")
        end
        r.text:SetText(text)
        QCB.Fill(r.bg, 0.25, 0.18, 0.08, i == cur and 0.8 or 0)
        r.tip = s.quest and "Click: open the quest's chain.  Right-click: do it next, later, or leave it out." or nil
        y = y + 20
    end

    -- Quests in your log the route can't hold, and why
    local unplanned = {}
    for id, why in pairs(plan.unplanned or {}) do table.insert(unplanned, { id = id, why = why }) end
    if #unplanned > 0 then
        y = y + 10
        text(GOLD .. "In your quest log, not in the route|r  |cff808080(the journey can't plan these)|r")
        for _, u in ipairs(unplanned) do
            text(("|cffbbbbbb%s|r  |cff808080%s|r"):format(QCB.QuestName(u.id), u.why), 14)
        end
    end

    -- Quests left out of this plan, and why
    local out = plan.excluded or {}
    if #out > 0 then
        y = y + 10
        text(GOLD .. "Not in this plan|r  |cff808080(a few, with the reason)|r")
        for k, ex in ipairs(out) do
            if k > 12 then text(("|cff808080... and %d more|r"):format(#out - 12), 14); break end
            text(("|cffbbbbbb%s|r  |cff808080%s|r"):format(QCB.QuestName(ex.id), ex.reason), 14)
        end
    end
    if nSkipped > 0 then
        y = y + 10
        text(GOLD .. "Left out by you|r  |cff808080(click to put one back)|r")
        for id in pairs(skipped) do
            local r = journeyRows:Get()
            r:SetPoint("TOPLEFT", 0, -y)
            r.questId, r.skipId, r.unskipId, r.goalId, r.dungeonId = nil, nil, id, nil, nil
            r.num:SetText("")
            r.text:SetText("|cffbbbbbb" .. QCB.QuestName(id) .. "|r")
            QCB.Fill(r.bg, 0, 0, 0, 0)
            r.tip = "Click to put it back into your journey."
            y = y + 20
        end
    end
    mainChild:SetHeight(math.max(y, 1))
end

----------------------------------------------------------------------------------------------
-- Endgame view: keys, Tier 0.5, Tier 0 and raids, each with your progress and + Journey
----------------------------------------------------------------------------------------------

local ENDGAME_ICONS = {
    ubrs = "Interface\\Icons\\INV_Jewelry_Ring_01", scholo = "Interface\\Icons\\INV_Misc_Key_11",
    strat = "Interface\\Icons\\INV_Misc_Key_13", dm = "Interface\\Icons\\INV_Misc_Key_10",
    t05 = "Interface\\Icons\\INV_Chest_Plate03", ony = "Interface\\Icons\\INV_Jewelry_Talisman_11",
    mc = "Interface\\Icons\\Spell_Fire_LavaSpawn", bwl = "Interface\\Icons\\INV_Misc_Head_Dragon_Black",
}

local TICK = "|TInterface\\RaidFrame\\ReadyCheck-Ready:14|t"

local function LayoutEndgame()
    local J = QCB.Journey
    zoneTitle:SetText("Endgame")
    summary:SetText("Keys, attunements and Tier 0.5: what you've done and what's next. + Journey plans it with your route.")
    local y = 4
    -- a way back to the journey, right where you look first
    do
        local b = chipButtons:Get()
        b:SetText("Open your journey")
        b:SetWidth(b:GetFontString():GetStringWidth() + 24)
        b:SetPoint("TOPLEFT", 0, -2)
        b:UnlockHighlight()
        b:GetFontString():SetTextColor(1, 0.82, 0)
        b:SetScript("OnClick", function() QCB.db.lastZone = JOURNEY_VIEW; QCB.Refresh() end)
        b:SetScript("OnEnter", function(self)
            GameTooltip:SetOwner(self, "ANCHOR_TOP")
            GameTooltip:AddLine("Your journey's steps. Goals you add here show at the top there.", 1, 1, 1, true)
            GameTooltip:Show()
        end)
        b:SetScript("OnLeave", function() GameTooltip:Hide() end)
        y = y + 26
    end
    local function text(s, indent, h)
        local fs = textRows:Get()
        fs:SetPoint("TOPLEFT", indent or 4, -y)
        fs:SetWidth(CONTENT_W - 10 - (indent or 4))
        fs:SetText(s)
        y = y + (h or 20)
        return fs
    end
    QCB.db.endgameOpen = QCB.db.endgameOpen or {}
    local open = QCB.db.endgameOpen
    local level = UnitLevel("player") or 1

    local function GoalRow(g)
        local st = J.EndgameStatus(g.key)
        local inJourney = J.IsEndgameGoal(g.key)
        local r = endgameRows:Get()
        r:SetPoint("TOPLEFT", 0, -y)
        r.icon.item = true
        r.icon:SetTexture((g.item and GetItemIcon and GetItemIcon(g.item)) or ENDGAME_ICONS[g.key] or "Interface\\Icons\\INV_Misc_QuestionMark")
        r.icon:SetDesaturated(not st.open and not st.done)
        local arrow = st.chain and (open[g.key] and "|cff808080[-]|r " or "|cff808080[+]|r ") or ""
        r.name:SetText(arrow .. ((st.open or st.done) and "|cffffd100" or "|cff808080") .. g.title .. "|r  |cff808080" .. g.what .. "|r")
        local sub
        -- what you've done counts even while the raid isn't open (your Onyxia attunement)
        if st.done then
            sub = "|cff40ff40Done|r" .. (st.open and "" or "  |cff808080The raid isn't open on WoW Forever yet.|r")
        elseif not st.open then
            sub = ((st.have or 0) > 0 and ("%d of %d quests done.  "):format(st.have, st.total) or "")
                .. "|cff808080Not open on WoW Forever yet.|r"
        elseif g.dungeon then
            sub = ("Drops from |cffff7060%s|r in %s"):format(g.from, QCB.DungeonName(g.dungeon) or "")
        elseif st.blocked then
            sub = "|cffff8050" .. st.blocked .. "|r"
        elseif st.next then
            local _, ps = J.StepRow(st.next)
            local where = (ps and (ps.zone or ps.toZone)) or (QCB.quests[st.next] and QCB.quests[st.next].zone)
            if ps and inJourney then where = nil end -- the "> journey step" label says where
            sub = ("%d of %d quests done.  Next: |cffffd100%s|r%s"):format(st.have, st.total, QCB.QuestName(st.next),
                where and ("  |cff808080" .. QCB.ZoneName(where) .. "|r") or "")
            if st.level and st.level > level then sub = sub .. ("  |cffff8050from level %d|r"):format(st.level) end
        end
        -- where it is in your journey, so you can find it there
        if inJourney and st.open and not st.done then
            local label = st.next and J.StepRowText(st.next)
            sub = (sub or "") .. (label and ("  |cffff9a3a> journey " .. label .. "|r") or "  |cffff9a3a> in your journey|r")
        end
        r.sub:SetText(sub or "")
        QCB.Fill(r.bg, 0.25, 0.18, 0.08, inJourney and 0.5 or 0)
        r.onClick = st.chain and function() open[g.key] = not open[g.key] or nil end or nil
        r.tip = st.chain and "Click to see every quest of the chain." or nil
        r.btn:SetShown(st.open and not st.done and not st.blocked)
        if inJourney then
            r.btn:SetText("Take out")
            r.btnTip = "In your journey. Click to take it out."
            r.onButton = function() J.RemoveEndgame(g.key) end
        else
            r.btn:SetText("+ Journey")
            r.btnTip = g.dungeon and ("Adds %s to your journey: one run with a group, kill %s."):format(QCB.DungeonName(g.dungeon) or "", g.from)
                or "Adds the whole chain to your journey: quests on the way, dungeon runs with a group."
            r.onButton = function() J.AddEndgame(g.key) end
        end
        y = y + 40
        -- the chain, opened
        if open[g.key] and st.chain then
            -- quests sharing a name (Seal of Ascension twice) get "part 1", "part 2"
            local names, seen = {}, {}
            for _, id in ipairs(st.chain) do local nm = QCB.QuestName(id); names[nm] = (names[nm] or 0) + 1 end
            for _, id in ipairs(st.chain) do
                local done = QCB.IsCompleted(id)
                local d = J.QuestDungeon and J.QuestDungeon(id)
                local nm = QCB.QuestName(id)
                if names[nm] > 1 then seen[nm] = (seen[nm] or 0) + 1; nm = nm .. (" (part %d)"):format(seen[nm]) end
                local label = not done and J.StepRowText(id)
                local jr = journeyRows:Get()
                jr:SetPoint("TOPLEFT", 20, -y)
                jr:SetWidth(CONTENT_W - 24)
                jr.questId, jr.skipId, jr.unskipId, jr.goalId, jr.dungeonId = id, nil, nil, nil, nil
                jr.num:SetText(done and TICK or (id == st.next and (GOLD .. ">|r") or ""))
                jr.text:SetText((done and "|cff808080" or "|cffffd100") .. nm .. "|r" ..
                    (label and ("  |cffff9a3a> journey " .. label .. "|r")
                    or ((d and ("  |cffff9a3a" .. (QCB.DungeonName(d) or "") .. "|r") or "") ..
                    ((QCB.quests[id] and QCB.quests[id].zone and not d) and ("  |cff808080" .. QCB.ZoneName(QCB.quests[id].zone) .. "|r") or ""))))
                QCB.Fill(jr.bg, 0, 0, 0, 0)
                jr.tip = "Click: open the quest's chain."
                y = y + 20
            end
            y = y + 4
        end
    end

    local groups = {
        { id = "key", title = "Keys", note = "the doors of the endgame dungeons" },
        { id = "tier", title = "Tier 0.5", note = "Dungeon Set 2: your Tier 0 pieces, upgraded by a long chain" },
    }
    for _, grp in ipairs(groups) do
        y = y + 6
        text(GOLD .. grp.title .. "|r  |cff808080(" .. grp.note .. ")|r")
        for _, g in ipairs(J.ENDGAME) do if g.group == grp.id then GoalRow(g) end end
    end

    -- Tier 0: the pieces, where they drop, which you have
    local pieces = J.Tier0Pieces and J.Tier0Pieces() or {}
    if #pieces > 0 then
        y = y + 6
        local nHave = 0
        for _, p in ipairs(pieces) do if p.have or p.handedIn then nHave = nHave + 1 end end
        text(GOLD .. "Tier 0|r  |cff808080(Dungeon Set 1: you have " .. nHave .. " of " .. #pieces .. " pieces)|r")
        local lastD
        for _, p in ipairs(pieces) do
            if p.dungeon ~= lastD then
                lastD = p.dungeon
                -- one row per dungeon: what's left to farm there, + Journey for a run
                local d, need, bosses = p.dungeon, {}, {}
                for _, x in ipairs(pieces) do
                    if x.dungeon == d and not x.have and not x.handedIn then
                        table.insert(need, x.item)
                        if x.from ~= "the dungeon's monsters" then table.insert(bosses, x.from) end
                    end
                end
                local farming = J.IsFarm(d)
                local r = endgameRows:Get()
                r:SetPoint("TOPLEFT", 0, -y)
                r.icon.item = true
                r.icon:SetTexture("Interface\\Icons\\INV_Misc_Bag_10")
                r.icon:SetDesaturated(#need == 0)
                r.name:SetText("|cffff9a3a" .. (QCB.DungeonName(d) or "") .. "|r")
                if #need == 0 then
                    r.sub:SetText("|cff40ff40Nothing left to farm here|r")
                else
                    r.sub:SetText(("%d to farm%s%s"):format(#need,
                        #bosses > 0 and (": |cffff7060" .. table.concat(bosses, ", ") .. "|r") or ", from the dungeon's monsters",
                        farming and (J.StepRowText(nil, d) and ("  |cffff9a3a> journey " .. J.StepRowText(nil, d) .. "|r") or "  |cffff9a3a> in your journey|r") or ""))
                end
                QCB.Fill(r.bg, 0.25, 0.18, 0.08, farming and 0.5 or 0)
                r.onClick, r.tip = nil, nil
                r.btn:SetShown(#need > 0)
                if farming then
                    r.btn:SetText("Take out")
                    r.btnTip = "In your journey. Click to take the run out."
                    r.onButton = function() J.RemoveFarm(d) end
                else
                    r.btn:SetText("+ Journey")
                    r.btnTip = "Adds a run with a group to your journey, after this dungeon's quests if it has some. It's done once the pieces are in your bags."
                    r.onButton = function() J.AddFarm(d, need) end
                end
                y = y + 40
            end
            local link = select(2, GetItemInfo(p.item))
            text(("%s %s  |cff808080%s|r"):format((p.have or p.handedIn) and TICK or "|cff808080-|r", link or p.name,
                p.have and "you have it" or p.handedIn and "handed in for Tier 0.5" or ("from " .. p.from)), 30)
        end
    end

    y = y + 6
    text(GOLD .. "Raids|r  |cff808080(attunements)|r")
    for _, g in ipairs(J.ENDGAME) do if g.group == "raid" then GoalRow(g) end end
    mainChild:SetHeight(math.max(y, 1))
end

QCB.OnJourneyChanged = function()
    if QCB.frame and QCB.frame:IsShown() and QCB.db.lastZone == JOURNEY_VIEW and not QCB.searchText then QCB.Refresh() end
end

QCB.OnRewardsChanged = function()
    -- (zones and search show rewards too: once their names arrive)
    local R = QCB.Rewards
    if not (QCB.frame and QCB.frame:IsShown()) then return end
    if (QCB.db.lastZone == REWARDS_VIEW and not QCB.searchText) or (R and R.waiting) then
        if R then R.waiting = false end
        QCB.Refresh()
    end
end

-- Back: every page you leave (a zone, the journey, the Endgame page, a search, the page a quest
-- you clicked was on) is remembered with where you were scrolled, and "< Back" returns to it
local history, shownView, goingBack = {}, nil, false
local VIEW_NAMES = { journey = "your journey", endgame = "Endgame", rewards = "Rewards", bags = "Your bags", guide = "the guide" }
local function ViewKey() return QCB.searchText and ("search:" .. QCB.searchText) or QCB.db.lastZone end
local function ViewName(key)
    if type(key) == "string" and key:find("^search:") then return 'the search "' .. key:sub(8) .. '"' end
    return VIEW_NAMES[key] or (QCB.ZoneName and QCB.ZoneName(key)) or tostring(key)
end
local backBtn = CreateFrame("Button", nil, f, "UIPanelButtonTemplate")
backBtn:SetSize(70, 22)
backBtn:SetPoint("TOPLEFT", ZONE_W + 24, ROW_Y)
backBtn:SetText("< Back")
backBtn:Hide()
backBtn:SetScript("OnClick", function()
    local h = table.remove(history)
    if not h then return end
    goingBack = true
    if type(h.key) == "string" and h.key:find("^search:") then
        searchBox:SetText(h.key:sub(8))
    else
        if QCB.searchText then QCB.searchText = nil; searchBox:SetText("") end
        QCB.db.lastZone = h.key
    end
    QCB.Refresh()
    mainScroll:SetVerticalScroll(h.scroll or 0)
    goingBack = false
end)
backBtn:SetScript("OnEnter", function(self)
    local h = history[#history]
    GameTooltip:SetOwner(self, "ANCHOR_BOTTOM")
    GameTooltip:AddLine(h and ("Back to " .. ViewName(h.key)) or "Back", 1, 1, 1)
    GameTooltip:Show()
end)
backBtn:SetScript("OnLeave", function() GameTooltip:Hide() end)

-- Zone pages: "Quest here next" (your journey goes to this zone next)
local questHereBtn = CreateFrame("Button", nil, f, "UIPanelButtonTemplate")
questHereBtn:SetSize(130, 22)
questHereBtn:SetPoint("TOPLEFT", ZONE_W + 100, ROW_Y)
questHereBtn:Hide()
questHereBtn:SetScript("OnClick", function()
    local J, z = QCB.Journey, QCB.db.lastZone
    if J.IsFocusZone(z) then J.StopZone(z) else J.QuestHere(z) end
    if J.ForgetChoices then J.ForgetChoices() end
    QCB.Refresh()
end)
questHereBtn:SetScript("OnEnter", function(self)
    local J = QCB.Journey
    GameTooltip:SetOwner(self, "ANCHOR_BOTTOM")
    if J.IsFocusZone(QCB.db.lastZone) then
        GameTooltip:AddLine("Take this zone out of your journey.", 1, 1, 1, true)
    else
        GameTooltip:AddLine("Your journey goes here next: this zone's quests for your level" ..
            (J.Manual() and "." or ", then on as before."), 1, 1, 1, true)
    end
    GameTooltip:Show()
end)
questHereBtn:SetScript("OnLeave", function() GameTooltip:Hide() end)
local function NoteView()
    local key = ViewKey()
    local function isSearch(k) return type(k) == "string" and k:find("^search:") ~= nil end
    -- (typing a search letter by letter is one page)
    if shownView ~= nil and key ~= shownView and not goingBack and not (isSearch(key) and isSearch(shownView)) then
        -- the same page twice in a row is one entry
        if not (history[#history] and history[#history].key == shownView) then
            table.insert(history, { key = shownView, scroll = mainScroll:GetVerticalScroll() })
            if #history > 30 then table.remove(history, 1) end
        end
    end
    shownView = key
    backBtn:SetShown(#history > 0)
end

local function LayoutMain(resetScroll)
    NoteView()
    chainRows:Reset()
    questRows:Reset()
    textRows:Reset()
    guideRows:Reset()
    chipButtons:Reset()
    chipLabels:Reset()
    iconChips:Reset()
    if wishBar then wishBar:Hide() end
    rewardRows:Reset()
    journeyRows:Reset()
    endgameRows:Reset()
    Diagram.ReleaseAll()
    zoneGuideBtn:Hide()
    questHereBtn:Hide()
    UpdateRail()
    UpdateHeroArt()
    if QCB.searchText then
        LayoutSearch()
        if resetScroll then mainScroll:SetVerticalScroll(0) end
        return
    end
    if QCB.db.lastZone == GUIDE_VIEW then
        LayoutGuide()
        if resetScroll then mainScroll:SetVerticalScroll(0) end
        return
    end
    if QCB.db.lastZone == ITEMS_VIEW then
        LayoutBags()
        if resetScroll then mainScroll:SetVerticalScroll(0) end
        return
    end
    if QCB.db.lastZone == JOURNEY_VIEW then
        LayoutJourney()
        if resetScroll then mainScroll:SetVerticalScroll(0) end
        return
    end
    if QCB.db.lastZone == ENDGAME_VIEW then
        LayoutEndgame()
        if resetScroll then mainScroll:SetVerticalScroll(0) end
        return
    end
    if QCB.db.lastZone == REWARDS_VIEW then
        LayoutRewards()
        if resetScroll then mainScroll:SetVerticalScroll(0) end
        return
    end
    local zone = QCB.zoneById[QCB.db.lastZone]
    if not zone then
        zoneTitle:SetText("Pick a zone on the left")
        summary:SetText("")
        mainChild:SetHeight(1)
        return
    end
    zoneTitle:SetText(zone.name)
    -- Opening a zone starts with every chain folded, so the list is easy to scan. Only the
    -- chain of a quest you just picked (search, guide check) stays open.
    if QCB.shownZone ~= QCB.db.lastZone then
        QCB.shownZone = QCB.db.lastZone
        local keep = QCB.focusChain and QCB.focusChain.key
        for k in pairs(QCB.db.expanded) do
            if k ~= keep then QCB.db.expanded[k] = nil end
        end
    end
    zoneGuideBtn:SetShown(QCB.ZoneGuide ~= nil and QCB.UseRXP())
    guideBtn:SetShown(QCB.UseRXP())
    -- your journey goes here next (or takes the zone out again)
    if QCB.Journey and QCB.Journey.QuestHere and not QCB.UseRXP() then
        local mine = QCB.Journey.IsFocusZone(QCB.db.lastZone)
        questHereBtn:SetText(mine and "Take this zone out" or "Quest here next")
        questHereBtn:SetWidth(questHereBtn:GetFontString():GetStringWidth() + 30)
        questHereBtn:Show()
    end
    if QCB.focusZone ~= QCB.db.lastZone then QCB.focusQuestId = nil end

    local list, stats = {}, { complete = 0, progress = 0, available = 0, later = 0 }
    for _, chain in ipairs(zone.chains) do
        local done, total, nextId, state = QCB.ChainProgress(chain)
        stats[state] = stats[state] + 1
        if not (QCB.db.hideCompleted and state == "complete") then
            table.insert(list, { chain = chain, done = done, total = total, nextId = nextId, state = state })
        end
    end
    table.sort(list, function(a, b)
        if a.state ~= b.state then return STATE_RANK[a.state] < STATE_RANK[b.state] end
        if a.chain.minLevel ~= b.chain.minLevel then return a.chain.minLevel < b.chain.minLevel end
        return a.chain.key < b.chain.key
    end)
    summary:SetText(("%d chains:  |cffffd100%d in progress|r,  %d ready to start,  |cff9d9d9d%d not yet available|r,  |cff40ff40%d complete|r")
        :format(#zone.chains, stats.progress, stats.available, stats.later, stats.complete))

    local diagramMode = QCB.db.view == "diagram"
    local y = 0
    for _, entry in ipairs(list) do
        local chain = entry.chain
        local expanded = QCB.db.expanded[chain.key]
        local b = chainRows:Get()
        b:SetPoint("TOPLEFT", 0, -y)
        if QCB.focusChain == chain then scrollTarget = y end
        local levels = (chain.minLevel == chain.maxLevel) and ("Lv " .. chain.minLevel)
            or ("Lv " .. chain.minLevel .. "-" .. chain.maxLevel)
        b.arrow:SetTexture(expanded and "Interface\\Buttons\\UI-MinusButton-Up" or "Interface\\Buttons\\UI-PlusButton-Up")
        b.left:SetText(("%s%s|r  |cff808080%s, %d quests|r"):format(CHAIN_COLOR[entry.state], chain.title, levels, entry.total))
        local right = ("%d/%d"):format(entry.done, entry.total)
        if entry.nextId then
            right = right .. "   Next: " .. StatusLabel(entry.nextId) .. " " .. QCB.quests[entry.nextId].name
        end
        b.right:SetText(right)
        local c = BAR_COLOR[entry.state]
        QCB.Fill(b.bar, c[1], c[2], c[3], 0.9)
        b.bar:SetWidth(math.max(1, (CONTENT_W - 4) * entry.done / math.max(1, entry.total)))
        -- "Add to journey" on an open chain (journey mode, something left to do)
        b.chainRef = chain
        local canAdd = expanded and entry.state ~= "complete" and QCB.Journey ~= nil and QCB.UseJourney()
        b.add:SetShown(canAdd)
        b.right:ClearAllPoints()
        b.right:SetPoint("RIGHT", canAdd and -120 or -6, 0)
        b.right:SetWidth(CONTENT_W * 0.40 - (canAdd and 114 or 0))
        b:SetScript("OnClick", function(self, button)
            if button == "RightButton" and QCB.UseJourney() then
                QCB.ShowQuestMenu(chain.key, nil, chain)
                return
            end
            QCB.db.expanded[chain.key] = not QCB.db.expanded[chain.key] or nil
            QCB.Refresh()
        end)
        b:SetScript("OnEnter", function(self)
            GameTooltip:SetOwner(self, "ANCHOR_RIGHT")
            GameTooltip:AddLine(chain.title, 1, 0.82, 0, true)
            GameTooltip:AddLine(("%d quests, %d done"):format(entry.total, entry.done), 1, 1, 1)
            if entry.nextId then
                GameTooltip:AddLine("Next step: " .. QCB.quests[entry.nextId].name, 1, 1, 1, true)
                GameTooltip:AddLine("Starts: " .. QCB.StarterText(entry.nextId), 0.8, 0.8, 0.8, true)
            end
            GameTooltip:AddLine("Click to expand / collapse", 0.5, 0.5, 0.5)
            if QCB.UseJourney() then GameTooltip:AddLine("Right-click: add to your journey", 0.5, 0.5, 0.5) end
            GameTooltip:Show()
        end)
        b:SetScript("OnLeave", function() GameTooltip:Hide() end)
        y = y + 28

        if expanded then
            if diagramMode then
                local canvas, h, scale = Diagram.Draw(mainChild, chain, CONTENT_W - 8, entry.nextId, zone.areaId)
                canvas:SetPoint("TOPLEFT", mainChild, "TOPLEFT", 0, -(y + 2) / scale)
                y = y + h + 12
            else
                local followed = {}
                for _, id in ipairs(chain.quests) do
                    for pre in pairs(QCB.quests[id].orderSet or {}) do followed[pre] = true end
                end
                for _, id in ipairs(chain.quests) do
                    local r = questRows:Get()
                    r.followed = followed[id]
                    r:SetPoint("TOPLEFT", 0, -y)
                    local step = (chain.depth[id] or 0) + 1
                    FillQuestRow(r, id, ("|cff808080%d.|r "):format(step))
                    if id == QCB.focusQuestId and QCB.focusChain == chain then scrollTarget = math.max(0, y - 40) end
                    y = y + 19
                    -- the chain's last quests: what they give
                    if not r.followed then
                        local names = {}
                        for _, it in ipairs(QCB.Rewards and QCB.Rewards.For and QCB.Rewards.For(id) or {}) do
                            local c = it.quality and ITEM_QUALITY_COLORS and ITEM_QUALITY_COLORS[it.quality]
                            table.insert(names, ("|T%s:14:14:0:0:64:64:5:59:5:59|t %s%s|r"):format(it.icon,
                                (it.usable and c and c.hex) or (it.usable and "|cffffffff") or "|cff808080", it.name))
                        end
                        if #names > 0 then
                            local fs = textRows:Get()
                            fs:SetPoint("TOPLEFT", 82, -(y + 1))
                            fs:SetText("|cff808080Gives:|r " .. table.concat(names, "   "))
                            y = y + 19
                        end
                    end
                end
                y = y + 6
            end
        end
    end

    if #list == 0 then
        local fs = textRows:Get()
        fs:SetPoint("TOPLEFT", 4, -y)
        fs:SetText(#zone.chains == 0 and "No quest chains in this zone." or "All chains here are complete.")
        y = y + 20
    end

    if QCB.db.showSingles and #zone.singles > 0 then
        y = y + 8
        local fs = textRows:Get()
        fs:SetPoint("TOPLEFT", 4, -y)
        fs:SetText("Single quests (not part of a chain)")
        y = y + 20
        for _, id in ipairs(zone.singles) do
            local s = QCB.Status(id)
            if id == QCB.focusQuestId or not (QCB.db.hideCompleted and (s == ST.DONE or s == ST.SKIPPED)) then
                local r = questRows:Get()
                r:SetPoint("TOPLEFT", 0, -y)
                if id == QCB.focusQuestId and QCB.focusSingle then scrollTarget = math.max(0, y - 40) end
                FillQuestRow(r, id, QCB.quests[id].repeatable and "|cff80c0ff(R)|r " or "")
                y = y + 19
            end
        end
    end

    mainChild:SetHeight(math.max(y, 1))
    QCB.focusChain, QCB.focusSingle = nil, nil
    if scrollTarget then
        local target = scrollTarget
        scrollTarget, QCB.focusChain = nil, nil
        C_Timer.After(0, function()
            mainScroll:SetVerticalScroll(math.min(target, mainScroll:GetVerticalScrollRange()))
        end)
    elseif resetScroll then
        mainScroll:SetVerticalScroll(0)
    end
end

function QCB.Refresh(resetScroll)
    if not f:IsShown() or not QCB.quests then return end
    LayoutZones()
    LayoutMain(resetScroll)
end

QCB.OnProgressChanged = function()
    QCB.Refresh()
    if QCB.Guide then QCB.Guide.Update() end
end

function QCB.EnsureIndex()
    if QCB.quests then return true end
    local start = debugprofilestop and debugprofilestop()
    local ok, err = QCB.BuildIndex()
    if not ok then
        QCB.Print(err or "Could not build the quest index.")
        return false
    end
    if start then
        QCB.indexTime = (debugprofilestop() - start) / 1000
    end
    if not QCB.db.lastZone or (QCB.db.lastZone ~= GUIDE_VIEW and QCB.db.lastZone ~= ITEMS_VIEW
        and QCB.db.lastZone ~= REWARDS_VIEW and QCB.db.lastZone ~= JOURNEY_VIEW and QCB.db.lastZone ~= ENDGAME_VIEW and not QCB.zoneById[QCB.db.lastZone]) then
        local here = QCB.PlayerZone()
        QCB.db.lastZone = (here and QCB.zoneById[here]) and here or (QCB.zones[1] and QCB.zones[1].areaId)
    end
    return true
end

function QCB.Toggle(forceShow)
    if f:IsShown() and not forceShow then
        f:Hide()
        return
    end
    if not QCB.EnsureIndex() then return end
    -- while your journey is on, the window opens on it (the other pages are one click away)
    if QCB.Journey and QCB.Journey.IsActive and QCB.Journey.IsActive() and not QCB.searchText then
        QCB.db.lastZone = "journey"
    end
    f:Show()
    QCB.Refresh(true)
    if QCB.Guide then QCB.Guide.Update() end
end

-- Open the window on one of its pages ("journey", "rewards", "bags", "guide"); for rewards a
-- filter kind can come along ("upgrades": Gear for me)
function QCB.OpenView(view, rewardKind)
    if not QCB.EnsureIndex() then return end
    if searchBox then searchBox:SetText(""); searchBox:ClearFocus() end
    QCB.searchText = nil
    QCB.db.lastZone = view
    if view == "rewards" and rewardKind and QCB.rewardFilter then
        QCB.rewardFilter.kind = rewardKind
        QCB.rewardFilter.sub = nil
    end
    f:Show()
    QCB.Refresh(true)
end

-- Open the window on the chain that contains a quest (used by the guide panel)
function QCB.FocusQuest(id)
    if not QCB.EnsureIndex() then return end
    local q = QCB.quests[id]
    if not q or not q.zone or not QCB.zoneById[q.zone] then
        QCB.ShowOnMap(id)
        return
    end
    QCB.db.lastZone = q.zone
    QCB.focusZone, QCB.focusQuestId = q.zone, id
    -- collapse the zone's other chains, so the one you asked for is what you see
    for _, chain in ipairs(QCB.zoneById[q.zone].chains) do
        if chain ~= q.chain then QCB.db.expanded[chain.key] = nil end
    end
    if q.chain then
        QCB.db.expanded[q.chain.key] = true
        QCB.focusChain, QCB.focusSingle = q.chain, nil
        QCB.db.hideCompleted = false
    else
        -- a quest that isn't part of a chain: scroll to it in "Single quests"
        QCB.focusChain, QCB.focusSingle = nil, true
        QCB.db.showSingles = true
    end
    f:Show()
    QCB.Refresh(true)
end

----------------------------------------------------------------------------------------------
-- Minimap button (LibDBIcon if another addon provides it, otherwise our own button)
----------------------------------------------------------------------------------------------

local function MinimapClick(button)
    if IsControlKeyDown() then
        if QCB.Settings then QCB.Settings.Toggle() end
    elseif button == "RightButton" then
        if QCB.UseRXP() then
            if QCB.Guide then QCB.Guide.TogglePanel() end
        else
            QCB.OpenView("journey")
        end
    elseif IsShiftKeyDown() then
        QCB.ClearMapPins()
        QCB.Print("Map pins cleared.")
    else
        QCB.Toggle()
    end
end

local function MinimapTooltip(tt)
    tt:AddLine(GOLD .. "Questweaver|r")
    tt:AddLine("Left-click: open Questweaver (your journey while it's on)", 1, 1, 1)
    tt:AddLine(QCB.UseRXP() and "Right-click: RestedXP check" or "Right-click: your journey", 1, 1, 1)
    tt:AddLine("Ctrl-click: settings", 1, 1, 1)
    tt:AddLine("Shift-click: clear map pins", 1, 1, 1)
    if QCB.Guide and QCB.UseRXP() then
        local n = QCB.Guide.PendingCount()
        if n > 0 then tt:AddLine(("RestedXP guide: %d quest(s) to check"):format(n), 1, 0.5, 0.3) end
    end
end

-- Our own minimap button, used when no LibDBIcon is around. Drag it around the minimap edge.
local function CreateOwnMinimapButton()
    local b = CreateFrame("Button", "QuestweaverMinimapButton", Minimap)
    b:SetSize(31, 31)
    b:SetFrameStrata("MEDIUM")
    b:SetFrameLevel(8)
    b:RegisterForClicks("LeftButtonUp", "RightButtonUp")
    b:RegisterForDrag("LeftButton")
    b:SetHighlightTexture("Interface\\Minimap\\UI-Minimap-ZoomButton-Highlight")
    local overlay = b:CreateTexture(nil, "OVERLAY")
    overlay:SetSize(53, 53)
    overlay:SetTexture("Interface\\Minimap\\MiniMap-TrackingBorder")
    overlay:SetPoint("TOPLEFT")
    local bg = b:CreateTexture(nil, "BACKGROUND")
    bg:SetSize(20, 20)
    bg:SetTexture("Interface\\Minimap\\UI-Minimap-Background")
    bg:SetPoint("TOPLEFT", 7, -5)
    local icon = b:CreateTexture(nil, "ARTWORK")
    icon:SetSize(18, 18)
    icon:SetTexture(QCB.EMBLEM)
    icon:SetPoint("TOPLEFT", 7, -6)

    local function place()
        local angle = math.rad(QCB.db.minimap.minimapPos or 220)
        b:ClearAllPoints()
        b:SetPoint("CENTER", Minimap, "CENTER", math.cos(angle) * 80, math.sin(angle) * 80)
    end
    b:SetScript("OnDragStart", function(self)
        self:SetScript("OnUpdate", function()
            local mx, my = Minimap:GetCenter()
            local cx, cy = GetCursorPosition()
            local scale = Minimap:GetEffectiveScale()
            QCB.db.minimap.minimapPos = math.deg(math.atan2(cy / scale - my, cx / scale - mx)) % 360
            place()
        end)
    end)
    b:SetScript("OnDragStop", function(self) self:SetScript("OnUpdate", nil) end)
    b:SetScript("OnClick", function(_, button) MinimapClick(button) end)
    b:SetScript("OnEnter", function(self)
        GameTooltip:SetOwner(self, "ANCHOR_LEFT")
        MinimapTooltip(GameTooltip)
        GameTooltip:Show()
    end)
    b:SetScript("OnLeave", function() GameTooltip:Hide() end)
    place()
    QCB.UpdateMinimapButton = function() b:SetShown(not QCB.db.minimap.hide) end
    QCB.UpdateMinimapButton()
end

function QCB.OnLogin()
    if QCB.Guide then QCB.Guide.Init() end
    if QCB.Items then QCB.Items.Init() end
    local LibStub = _G.LibStub
    local LDB = LibStub and LibStub("LibDataBroker-1.1", true)
    local icon = LibStub and LibStub("LibDBIcon-1.0", true)
    if not LDB or not icon then
        CreateOwnMinimapButton()
        return
    end
    local launcher = LDB:NewDataObject("Questweaver", {
        type = "launcher",
        text = "Questweaver",
        icon = QCB.EMBLEM,
        OnClick = function(_, button) MinimapClick(button) end,
        OnTooltipShow = MinimapTooltip,
    })
    if launcher then
        icon:Register("Questweaver", launcher, QCB.db.minimap)
        QCB.UpdateMinimapButton = function()
            if QCB.db.minimap.hide then icon:Hide("Questweaver") else icon:Show("Questweaver") end
        end
    else
        CreateOwnMinimapButton()
    end
end
