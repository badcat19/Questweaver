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
    if QCB.Guide and QCB.Guide.IsGuideQuest(id) then
        GameTooltip:AddLine("Part of your current RestedXP guide", 0.4, 1, 0.4)
    end
    local jl, jr, jg, jb = JourneyTipLine(id)
    if jl then GameTooltip:AddLine(jl, jr, jg, jb) end
    GameTooltip:AddLine(" ")
    if clickHints then GameTooltip:AddLine("Click: show quest giver on map", 0.5, 0.5, 0.5) end
    local st = QCB.Status(id)
    if QCB.Journey and QCB.UseJourney() and st ~= ST.DONE and st ~= ST.SKIPPED and not (QCB.Journey.IsGoal and QCB.Journey.IsGoal(id)) then
        GameTooltip:AddLine((QCB.Journey.PlannedStep and QCB.Journey.PlannedStep(id)) and "Right-click: do it next in your journey"
            or "Right-click: add to your journey (Shift: do it next)", 0.5, 0.5, 0.5)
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
titleBar:SetColorTexture(0.1, 0.07, 0.04, 1)
titleBar:SetPoint("TOPLEFT", 5, -5)
titleBar:SetPoint("TOPRIGHT", -5, -5)
titleBar:SetHeight(TITLE_H - 5)
local titleLine = f:CreateTexture(nil, "BORDER")
titleLine:SetColorTexture(0.8, 0.63, 0.27, 0.8)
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
heroShade:SetColorTexture(0, 0, 0, 0.45)
heroShade:SetAllPoints(heroArt)
local heroLine = f:CreateTexture(nil, "BORDER")
heroLine:SetColorTexture(0.8, 0.63, 0.27, 0.5)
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
    local off = QCB.db and QCB.db.backgroundArt == false
    local key = off and "off" or "on"
    if key == heroArtKey then return end
    heroArtKey = key
    local art = (not off) and AvailableArt()[1] or nil
    if art and ApplyArt(heroArt, art, FRAME_W - 10, HERO_H) then
        QCB.heroArtUsed = art.name
    else
        heroArt:SetTexCoord(0, 1, 0, 1)
        heroArt:SetColorTexture(0.07, 0.07, 0.08, 1)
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
listBg:SetColorTexture(0, 0, 0, 0.5)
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
    local off = QCB.db and QCB.db.backgroundArt == false
    local art = (not off) and AvailablePanels()[1] or nil
    local w, h = CONTENT_W + 30, FRAME_H + CONTENT_Y - 22 - LEGEND_H
    local ok = false
    if art and art.path then ok = ApplyArt(contentBg, art, w, h) end
    if not ok then
        contentBg:SetHorizTile(false); contentBg:SetVertTile(false)
        contentBg:SetTexCoord(0, 1, 0, 1)
        contentBg:SetColorTexture(0.07, 0.06, 0.05, 1)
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
        "Help, bug reports, trails and ideas. Shows the invite link to copy.",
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
    return "chains"
end
local RAIL = {
    { id = "journey", icon = "Interface\\Icons\\INV_Misc_Map02", label = "Your journey", tip = "Your personal guide: where to quest next, from wherever you are.",
      click = function()
          if searchBox then searchBox:SetText(""); searchBox:ClearFocus() end
          QCB.db.lastZone = "journey"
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
    b.sel:SetColorTexture(0.9, 0.72, 0.3, 0.25)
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
    b.bg:SetColorTexture(1, 1, 1, 0.06)
    b.bar = b:CreateTexture(nil, "BORDER") -- progress bar along the bottom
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
    return b
end)

local questRows = Pool(function()
    local r = CreateFrame("Button", nil, mainChild)
    r:SetSize(CONTENT_W - 4, 18)
    r:SetHighlightTexture("Interface\\QuestFrame\\UI-QuestTitleHighlight", "ADD")
    -- marks the quest you came for (search result, guide panel)
    r.focus = r:CreateTexture(nil, "BACKGROUND")
    r.focus:SetAllPoints()
    r.focus:SetColorTexture(1, 0.82, 0, 0.22)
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
            QCB.AddToJourney(self.questId)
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
    if J and J.IsGoal and J.IsGoal(id) then jmark = " |cffffb040<> goal|r"
    elseif J and J.PlannedStep and J.PlannedStep(id) then jmark = " |cffffb040<> journey|r" end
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

local STATE_RANK = { progress = 1, available = 2, later = 3, complete = 4 }
local BAR_COLOR = {
    complete = { 0.35, 0.85, 0.35 }, progress = { 1, 0.8, 0.2 },
    available = { 0.35, 0.7, 1 }, later = { 0.5, 0.5, 0.5 },
}

local GUIDE_VIEW = "guide"
local ITEMS_VIEW = "bags"
local REWARDS_VIEW = "rewards"
local JOURNEY_VIEW = "journey"

----------------------------------------------------------------------------------------------
-- Search view
----------------------------------------------------------------------------------------------

local MAX_RESULTS = 150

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

    -- RestedXP guide plan entry at the top
    if QCB.Guide and QCB.Guide.HasGuide() then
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
            r.bg:SetColorTexture(0.6, 0.1, 0.1, 0.16)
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
            r.bg:SetColorTexture(0.6, 0.35, 0.05, 0.16)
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
        r.bg:SetColorTexture(look.bg[1], look.bg[2], look.bg[3], 0.14)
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

QCB.rewardFilter = { kind = "upgrades", usable = true, hideDone = true, canGet = true, level = "any", sort = "best" }

local function LayoutRewards()
    zoneTitle:SetText("Quest rewards")
    local R = QCB.Rewards
    if not R then summary:SetText(""); mainChild:SetHeight(1); return end
    local flt = QCB.rewardFilter
    local list, subs, cantGet = R.List(flt)

    local y, x = 2, 0
    local function chip(label, selected, onClick)
        local b = chipButtons:Get()
        b:SetText(label)
        b:SetWidth(b:GetFontString():GetStringWidth() + 24)
        if x + b:GetWidth() > CONTENT_W - 10 then x = 0; y = y + 24 end
        b:SetPoint("TOPLEFT", x, -y)
        if selected then b:LockHighlight() else b:UnlockHighlight() end
        b:GetFontString():SetTextColor(selected and 1 or 0.75, selected and 0.82 or 0.75, selected and 0 or 0.75)
        b:SetScript("OnClick", function() onClick(); QCB.Refresh(true) end)
        b:SetScript("OnEnter", nil)
        b:SetScript("OnLeave", nil)
        x = x + b:GetWidth() + 4
    end
    local function newRow() x = 0; y = y + 24 end

    for _, k in ipairs({ { "upgrades", "Gear for me" }, { "all", "All" }, { "bag", "Bags" }, { "weapon", "Weapons" },
                         { "armor", "Armor" }, { "jewelry", "Necks, rings, trinkets" }, { "other", "Other" } }) do
        chip(k[2], flt.kind == k[1], function() flt.kind = k[1]; flt.sub = nil end)
    end
    if flt.kind == "weapon" or flt.kind == "armor" or flt.kind == "jewelry" then
        newRow()
        local names = (flt.kind == "weapon" and R.WEAPON) or (flt.kind == "jewelry" and R.JEWELRY) or R.ARMOR
        chip("All types", flt.sub == nil, function() flt.sub = nil end)
        local ids = {}
        for id in pairs(subs) do if names[id] then table.insert(ids, id) end end
        table.sort(ids, function(a, b) return names[a] < names[b] end)
        for _, id in ipairs(ids) do
            chip(names[id], flt.sub == id, function() flt.sub = id end)
        end
    end
    newRow()
    local CHECK = "|TInterface\\Buttons\\UI-CheckBox-Check:14|t"
    chip((flt.canGet and CHECK or "") .. "Can get now", flt.canGet, function() flt.canGet = not flt.canGet end)
    chip((flt.usable and CHECK or "") .. "Usable by me", flt.usable, function() flt.usable = not flt.usable end)
    chip((flt.hideDone and CHECK or "") .. "Hide done", flt.hideDone, function() flt.hideDone = not flt.hideDone end)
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
    summary:SetText(("%d reward%s found.%s  |cff808080From QuestieDB%s.|r"):format(#list, #list == 1 and "" or "s",
        (flt.canGet and cantGet > 0) and (" |cff808080%d hidden that you can't get.|r"):format(cantGet) or "",
        (st.learned or 0) > 0 and (" and " .. st.learned .. " seen at quest givers") or ""))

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
        local planned = QCB.Journey and QCB.Journey.PlannedStep and QCB.Journey.PlannedStep(e.questId)
        if QCB.Journey and QCB.Journey.IsGoal(e.questId) then lv = lv .. "  |cffffb040your goal|r"
        elseif planned then lv = lv .. ("  |cffffb040on your route (step %d)|r"):format(planned) end
        r.planned = planned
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
        r.sub:SetText(("%s%s %s  |cff808080[%d] %s%s|r"):format(note, StatusLabel(e.questId), QCB.QuestName(e.questId), e.level, where,
            e.chainText and (" - " .. e.chainText) or ""))
        r.icon:SetTexture(e.icon or 134400)
        r.bg:SetColorTexture(1, 1, 1, e.done and 0.02 or 0.05)
        r:SetAlpha(e.done and 0.55 or 1)
        local info = (not e.done) and QCB.StarterInfo(e.questId)
        r.map:SetShown(info ~= nil and info ~= false and info.mapZone ~= nil and info.mapX ~= nil and info.mapX >= 0)
        local q = QCB.quests[e.questId]
        r.chain:SetShown(q ~= nil and q.zone ~= nil)
        r.guide:SetShown(not e.done and QCB.UseRXP())
        r.journey:SetShown(not e.done and e.canGet and QCB.Journey ~= nil and QCB.UseJourney() and not QCB.Journey.IsGoal(e.questId)
            and not (planned and planned <= 3))
        r.journey:SetText(planned and "Do next" or "+ Journey")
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
                r.icon:SetTexture(e.icon or 134400)
                r.bg:SetColorTexture(1, 1, 1, 0.03)
                r:SetAlpha(0.85)
                r.map:Hide(); r.chain:Hide(); r.guide:Hide(); r.journey:Hide()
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
    r:SetScript("OnClick", function(self, button)
        if button == "RightButton" then
            if self.skipId then QCB.Journey.ShowStepMenu(self, self.skipId) end
            if self.goalId then QCB.Journey.RemoveGoal(self.goalId); QCB.Refresh() end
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

    if not active and not plan then
        summary:SetText("A personal guide from wherever you are, at any level.")
        text("|cffd8c8a0Start your journey and Questweaver looks at your level and quest log, picks the best place to quest " ..
            "right now, and plans the next quests there: who to talk to, what to kill, where to turn in, when to fly. " ..
            "A small tracker shows the next 10 steps while you play. It follows what you do and plans again when you " ..
            "level up, pick up something else, or run out of steps.|r", 4, 60)
        text("|cff808080Right-click a step to skip it, do it next, do it later or leave the quest out. Want a certain quest " ..
            "or reward? Right-click it in Quest chains or Search, or press + Journey in Quest rewards. Planned from " ..
            "QuestieDB's data, not hand-written: if a step is wrong, press Report on the tracker.|r", 4, 54)
        if QCB.HasRXP() then
            text("|cff808080Level with RestedXP's guides instead? Settings, \"Level with\": Questweaver then shows what " ..
                "your guide is missing, and the journey stays out of the way.|r", 4, 40)
        end
        mainChild:SetHeight(y)
        return
    end
    if not plan or #plan.steps == 0 then
        summary:SetText(plan and plan.error and ("Couldn't plan: " .. plan.error) or "Nothing to plan from here right now.")
        text("|cff808080Level up, move to another zone, or press Plan again.|r")
        mainChild:SetHeight(y)
        return
    end

    local names = {}
    for _, z in ipairs(plan.zones or {}) do table.insert(names, QCB.ZoneName(z)) end
    summary:SetText(("%d steps left in %s.  |cff808080Planned %s ago at level %d.%s|r"):format(plan.left or #plan.steps,
        table.concat(names, ", "), SecondsToTime and SecondsToTime(math.max(time() - plan.made, 1)) or "",
        plan.level or 0, active and "" or "  Paused."))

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
        r.questId, r.skipId, r.unskipId, r.goalId = s.quest, s.quest, nil, nil
        r.num:SetText(i == cur and (GOLD .. ">|r") or tostring(i))
        local text = J.StepText(s)
        if s.done then
            text = "|cff808080" .. text:gsub("|c%x%x%x%x%x%x%x%x", ""):gsub("|r", "") .. "  (done)|r"
        elseif s.waiting then
            text = "|cff808080" .. text:gsub("|c%x%x%x%x%x%x%x%x", ""):gsub("|r", "") .. "  (when you reach it)|r"
        end
        r.text:SetText(text)
        r.bg:SetColorTexture(0.25, 0.18, 0.08, i == cur and 0.8 or 0)
        r.tip = s.quest and "Click: open the quest's chain.  Right-click: do it next, later, or leave it out." or nil
        y = y + 20
    end

    -- Your goals (added with "+ Journey" in Quest rewards)
    local goals = {}
    for qid, g in pairs(J.Goals and J.Goals() or {}) do table.insert(goals, { id = qid, g = g }) end
    if #goals > 0 then
        y = y + 10
        text(GOLD .. "Your goals|r  |cff808080(click: show the quest's chain, right-click: remove)|r")
        for _, it in ipairs(goals) do
            local r = journeyRows:Get()
            r:SetPoint("TOPLEFT", 0, -y)
            r.questId, r.skipId, r.unskipId, r.goalId = nil, nil, nil, it.id
            r.num:SetText("|cffffb040<>|r")
            local item = it.g.item and ((C_Item and C_Item.GetItemNameByID and C_Item.GetItemNameByID(it.g.item)) or ("item " .. it.g.item))
            r.text:SetText(("|cffffd100%s|r%s"):format(QCB.QuestName(it.id), item and ("  |cff808080for " .. item .. "|r") or ""))
            r.bg:SetColorTexture(0, 0, 0, 0)
            r.tip = "A quest you added to your journey."
            y = y + 20
        end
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
            r.questId, r.skipId, r.unskipId, r.goalId = nil, nil, id, nil
            r.num:SetText("")
            r.text:SetText("|cffbbbbbb" .. QCB.QuestName(id) .. "|r")
            r.bg:SetColorTexture(0, 0, 0, 0)
            r.tip = "Click to put it back into your journey."
            y = y + 20
        end
    end
    mainChild:SetHeight(math.max(y, 1))
end

QCB.OnJourneyChanged = function()
    if QCB.frame and QCB.frame:IsShown() and QCB.db.lastZone == JOURNEY_VIEW and not QCB.searchText then QCB.Refresh() end
end

QCB.OnRewardsChanged = function()
    if QCB.frame and QCB.frame:IsShown() and QCB.db.lastZone == REWARDS_VIEW and not QCB.searchText then QCB.Refresh() end
end

local function LayoutMain(resetScroll)
    chainRows:Reset()
    questRows:Reset()
    textRows:Reset()
    guideRows:Reset()
    chipButtons:Reset()
    rewardRows:Reset()
    journeyRows:Reset()
    Diagram.ReleaseAll()
    zoneGuideBtn:Hide()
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
        b.bar:SetColorTexture(c[1], c[2], c[3], 0.9)
        b.bar:SetWidth(math.max(1, (CONTENT_W - 4) * entry.done / math.max(1, entry.total)))
        b:SetScript("OnClick", function()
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
                for _, id in ipairs(chain.quests) do
                    local r = questRows:Get()
                    r:SetPoint("TOPLEFT", 0, -y)
                    local step = (chain.depth[id] or 0) + 1
                    FillQuestRow(r, id, ("|cff808080%d.|r "):format(step))
                    if id == QCB.focusQuestId and QCB.focusChain == chain then scrollTarget = math.max(0, y - 40) end
                    y = y + 19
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
        and QCB.db.lastZone ~= REWARDS_VIEW and QCB.db.lastZone ~= JOURNEY_VIEW and not QCB.zoneById[QCB.db.lastZone]) then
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
