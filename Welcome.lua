-- Questweaver - welcome window
-- Opens once when a new level 1 character logs in for the first time (like other addons'
-- "pick a guide" windows), so new players find out what Questweaver does. Can be turned off in
-- settings; /qw welcome opens it any time.

local ADDON, ns = ...
local QCB = ns.QCB

local Welcome = {}
QCB.Welcome = Welcome

local GOLD = "|cffe6b84c"
local W, H = 600, 420
local HEADER_H = 96

local frame

-- Open the main window on one of its views
local function OpenView(view)
    if not (QCB.EnsureIndex and QCB.EnsureIndex()) then return end
    QCB.searchText = nil
    if view == "chains" then
        local here = QCB.PlayerZone()
        if here and QCB.zoneById and QCB.zoneById[here] then QCB.db.lastZone = here end
    else
        QCB.db.lastZone = view
    end
    QCB.Toggle(true)
end

local CARDS = {
    { icon = "Interface\\Icons\\INV_Misc_Map02", title = "Your journey",
      text = "A personal guide from wherever you are: the next quests, planned as you play.",
      button = "Start my journey",
      click = function() if QCB.Journey and QCB.EnsureIndex and QCB.EnsureIndex() then QCB.Journey.Start() end end },
    { icon = "Interface\\Icons\\INV_Misc_Book_09", title = "Quest chains",
      text = "Every chain in your zone: what you've done, what's next and where to pick it up.",
      button = "Show my zone", click = function() OpenView("chains") end },
    { icon = "Interface\\Icons\\INV_Box_01", title = "Quest rewards",
      text = "Quests that give bags, weapons, armor, rings and trinkets, and the Cozy Sleeping Bag.",
      button = "Find rewards", click = function() OpenView("rewards") end },
    { icon = "Interface\\Icons\\INV_Misc_Bag_10", title = "Your bags",
      text = "Which quest items you still need, and which are safe to delete.",
      button = "Check bags", click = function() OpenView("bags") end },
}

local function HasRXP() return QCB.HasRXP and QCB.HasRXP() end

-- With RestedXP's guides, the first card is the RestedXP check instead of the journey
local RXP_CARD = { icon = "Interface\\Icons\\INV_Misc_Map_01", title = "RestedXP check",
    text = "Quests your RestedXP guide expects that you can't do yet or skipped, and a catch-up guide for them.",
    button = "Check my guide",
    click = function() if QCB.Guide and QCB.Guide.TogglePanel then QCB.Guide.TogglePanel() end end }
local CHOICE_H = 44

local function Build()
    local f = CreateFrame("Frame", "QuestweaverWelcome", UIParent, BackdropTemplateMixin and "BackdropTemplate" or nil)
    f:SetSize(W, H)
    f:SetPoint("CENTER", 0, 40)
    f:SetFrameStrata("DIALOG")
    f:SetMovable(true)
    f:EnableMouse(true)
    f:RegisterForDrag("LeftButton")
    f:SetScript("OnDragStart", f.StartMoving)
    f:SetScript("OnDragStop", f.StopMovingOrSizing)
    f:SetClampedToScreen(true)
    f:Hide()
    table.insert(UISpecialFrames, "QuestweaverWelcome")
    if f.SetBackdrop then
        f:SetBackdrop({ bgFile = "Interface\\Buttons\\WHITE8x8", edgeFile = "Interface\\Tooltips\\UI-Tooltip-Border",
            edgeSize = 16, insets = { left = 4, right = 4, top = 4, bottom = 4 } })
        f:SetBackdropColor(0.05, 0.04, 0.03, 0.97)
        f:SetBackdropBorderColor(0.8, 0.63, 0.27, 1)
    end

    -- Header band with the same art as the main window (Scholomance), darkened
    local art = f:CreateTexture(nil, "BACKGROUND", nil, 1)
    art:SetPoint("TOPLEFT", 5, -5)
    art:SetPoint("TOPRIGHT", -5, -5)
    art:SetHeight(HEADER_H)
    local path = "Interface\\Glues\\LoadingScreens\\LoadScreenScholomance"
    local have = not GetFileIDFromPath or GetFileIDFromPath(path) ~= nil
    if have and QCB.db.backgroundArt ~= false and not QCB.Mono() and art:SetTexture(path) ~= false then
        local frac = (HEADER_H / (W - 10)) * (4 / 3)
        local top = math.max(0, 0.45 - frac / 2)
        art:SetTexCoord(0, 1, top, top + frac)
        art:SetVertexColor(0.5, 0.5, 0.5)
    else
        QCB.Fill(art, 0.1, 0.07, 0.04, 1)
    end
    local line = f:CreateTexture(nil, "BORDER")
    QCB.Fill(line, 0.8, 0.63, 0.27, 0.6)
    line:SetPoint("TOPLEFT", art, "BOTTOMLEFT")
    line:SetPoint("TOPRIGHT", art, "BOTTOMRIGHT")
    line:SetHeight(1)

    -- Round portrait, like the main window
    local portrait = CreateFrame("Frame", nil, f)
    portrait:SetSize(72, 72)
    portrait:SetPoint("TOPLEFT", -14, 14)
    portrait:SetFrameLevel(f:GetFrameLevel() + 10)
    do
        local k = 72 / 31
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

    local close = CreateFrame("Button", nil, f, "UIPanelCloseButton")
    close:SetPoint("TOPRIGHT", 0, 0)
    close:SetScript("OnClick", function() f:Hide() end)

    local title = f:CreateFontString(nil, "OVERLAY", "GameFontNormalHuge")
    title:SetPoint("TOPLEFT", 74, -24)
    title:SetText(GOLD .. "Welcome to Questweaver|r")
    local sub = f:CreateFontString(nil, "OVERLAY", "GameFontHighlight")
    sub:SetPoint("TOPLEFT", title, "BOTTOMLEFT", 0, -8)
    sub:SetPoint("RIGHT", f, "RIGHT", -24, 0)
    sub:SetJustifyH("LEFT")
    sub:SetText("Your quest companion for WoW: Forever. Pick where to start.")
    f.sub = sub

    -- Four cards, 2 x 2
    local cardW, cardH = (W - 16 * 2 - 12) / 2, 108
    f.cards = {}
    for i, c in ipairs(CARDS) do
        local col, row = (i - 1) % 2, math.floor((i - 1) / 2)
        local card = CreateFrame("Frame", nil, f, BackdropTemplateMixin and "BackdropTemplate" or nil)
        card:SetSize(cardW, cardH)
        card:SetPoint("TOPLEFT", 16 + col * (cardW + 12), -(HEADER_H + 18) - row * (cardH + 12))
        if card.SetBackdrop then
            card:SetBackdrop({ bgFile = "Interface\\Buttons\\WHITE8x8", edgeFile = "Interface\\Tooltips\\UI-Tooltip-Border",
                edgeSize = 12, insets = { left = 3, right = 3, top = 3, bottom = 3 } })
            card:SetBackdropColor(0.09, 0.07, 0.05, 0.95)
            card:SetBackdropBorderColor(0.55, 0.42, 0.18, 1)
        end
        card.col, card.row = col, row
        local icon = card:CreateTexture(nil, "ARTWORK")
        icon:SetSize(36, 36)
        icon:SetPoint("TOPLEFT", 10, -10)
        icon:SetTexture(c.icon)
        local name = card:CreateFontString(nil, "OVERLAY", "GameFontNormalLarge")
        name:SetPoint("TOPLEFT", icon, "TOPRIGHT", 10, -2)
        name:SetText(GOLD .. c.title .. "|r")
        local text = card:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
        text:SetPoint("TOPLEFT", name, "BOTTOMLEFT", 0, -4)
        text:SetPoint("RIGHT", card, "RIGHT", -10, 0)
        text:SetJustifyH("LEFT")
        text:SetText(c.text)
        local b = CreateFrame("Button", nil, card, "UIPanelButtonTemplate")
        b:SetSize(120, 22)
        b:SetPoint("BOTTOMRIGHT", -10, 9)
        b:SetText(c.button)
        b:SetScript("OnClick", function()
            f:Hide()
            card.def.click()
        end)
        local note = card:CreateFontString(nil, "OVERLAY", "GameFontDisableSmall")
        note:SetPoint("BOTTOMLEFT", 10, 14)
        note:SetText("Needs RestedXP Guides")
        card.button, card.note, card.def = b, note, c
        card.icon, card.nameFs, card.textFs = icon, name, text
        f.cards[i] = card
    end
    f.cardW, f.cardH = cardW, cardH

    -- With RestedXP installed: how do you want to level? (for this character; Options to change)
    local choice = CreateFrame("Frame", nil, f)
    choice:SetPoint("TOPLEFT", 16, -(HEADER_H + 10))
    choice:SetPoint("TOPRIGHT", -16, -(HEADER_H + 10))
    choice:SetHeight(CHOICE_H - 8)
    local q = choice:CreateFontString(nil, "OVERLAY", "GameFontNormal")
    q:SetPoint("LEFT", 2, 0)
    q:SetText("How do you want to level?")
    local function ModeButton(label, mode, tip)
        local b = CreateFrame("Button", nil, choice, "UIPanelButtonTemplate")
        b:SetSize(170, 24)
        b:SetText(label)
        b:SetScript("OnClick", function()
            if QCB.SetGuideMode then QCB.SetGuideMode(mode) end
            Welcome.Show()
        end)
        b:SetScript("OnEnter", function(self)
            GameTooltip:SetOwner(self, "ANCHOR_TOP")
            GameTooltip:AddLine(label, 1, 0.82, 0)
            GameTooltip:AddLine(tip, 1, 1, 1, true)
            GameTooltip:Show()
        end)
        b:SetScript("OnLeave", function() GameTooltip:Hide() end)
        return b
    end
    local bRxp = ModeButton("RestedXP guides", "rxp",
        "Level with your RestedXP guides. Questweaver shows what your guide expects that you skipped; its own journey stays out of the way.")
    bRxp:SetPoint("RIGHT", choice, "RIGHT", -2, 0)
    local bJourney = ModeButton("Questweaver Journey", "journey",
        "Questweaver plans your quests as you play, for your level, race and class.")
    bJourney:SetPoint("RIGHT", bRxp, "LEFT", -8, 0)
    choice.journey, choice.rxp = bJourney, bRxp
    f.choice = choice

    -- Footer: show again for new characters?
    local check = CreateFrame("CheckButton", nil, f, "UICheckButtonTemplate")
    check:SetSize(24, 24)
    check:SetPoint("BOTTOMLEFT", 14, 12)
    local checkText = check:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    checkText:SetPoint("LEFT", check, "RIGHT", 2, 0)
    checkText:SetText("Show this for new characters")
    check:SetScript("OnClick", function(self) QCB.db.welcomeNewChars = self:GetChecked() and true or false end)
    f.check = check

    local hint = f:CreateFontString(nil, "OVERLAY", "GameFontDisableSmall")
    hint:SetPoint("BOTTOMLEFT", 20, 44)
    hint:SetText("Open Questweaver any time: /qw or the minimap button")

    local done = CreateFrame("Button", nil, f, "UIPanelButtonTemplate")
    done:SetSize(100, 22)
    done:SetPoint("BOTTOMRIGHT", -16, 14)
    done:SetText("Not now")
    done:SetScript("OnClick", function() f:Hide() end)

    local discord = CreateFrame("Button", nil, f, "UIPanelButtonTemplate")
    discord:SetSize(100, 22)
    discord:SetPoint("RIGHT", done, "LEFT", -8, 0)
    discord:SetText("Discord")
    discord:SetScript("OnClick", function() if QCB.Share then QCB.Share.ShowDiscord() end end)
    discord:SetScript("OnEnter", function(self)
        GameTooltip:SetOwner(self, "ANCHOR_TOP")
        GameTooltip:AddLine("Questweaver Discord", 1, 0.82, 0)
        GameTooltip:AddLine("Help, bug reports, trails and ideas.", 1, 1, 1, true)
        GameTooltip:Show()
    end)
    discord:SetScript("OnLeave", function() GameTooltip:Hide() end)

    return f
end

function Welcome.Show()
    frame = frame or Build()
    local rxp = HasRXP()
    -- the choice bar (only with RestedXP), the cards below it, the first card by your choice
    local mode = QCB.GuideMode and QCB.GuideMode() or "journey"
    local top = HEADER_H + 18 + (rxp and CHOICE_H or 0)
    frame:SetHeight(H + (rxp and CHOICE_H or 0))
    frame.choice:SetShown(rxp)
    if rxp then
        frame.choice.journey:SetEnabled(mode ~= "journey")
        frame.choice.rxp:SetEnabled(mode ~= "rxp")
    end
    for _, card in ipairs(frame.cards) do
        card:ClearAllPoints()
        card:SetPoint("TOPLEFT", 16 + card.col * (frame.cardW + 12), -top - card.row * (frame.cardH + 12))
    end
    local first = frame.cards[1]
    local def = (rxp and mode == "rxp") and RXP_CARD or CARDS[1]
    first.def = def
    first.icon:SetTexture(def.icon)
    first.nameFs:SetText(GOLD .. def.title .. "|r")
    first.textFs:SetText(def.text)
    first.button:SetText(def.button)
    for _, card in ipairs(frame.cards) do
        local needs = card.def.needsRXP and not rxp
        card.button:SetShown(not needs)
        card.note:SetShown(needs)
    end
    local name = UnitName("player")
    frame.sub:SetText(("Your quest companion for WoW: Forever%s. Pick where to start; you can come back to any of these later.")
        :format(name and (", " .. name) or ""))
    frame.check:SetChecked(QCB.db.welcomeNewChars ~= false)
    frame:Show()
    frame:Raise()
end

-- A brand-new character: level 1, no experience, no quests done yet
local function IsNewCharacter()
    if (UnitLevel("player") or 0) ~= 1 or (UnitXP("player") or 0) > 0 then return false end
    local done = C_QuestLog and C_QuestLog.GetAllCompletedQuestIDs and C_QuestLog.GetAllCompletedQuestIDs()
    return not (type(done) == "table" and #done > 0)
end

local ev = CreateFrame("Frame")
ev:RegisterEvent("PLAYER_ENTERING_WORLD")
ev:SetScript("OnEvent", function(self, _, isInitialLogin)
    if not isInitialLogin then return end
    self:UnregisterAllEvents()
    if not QCB.db or QCB.db.welcomeNewChars == false then return end
    local guid = QCB.CharacterKey()
    QCB.db.welcomed = QCB.db.welcomed or {}
    if not guid or QCB.db.welcomed[guid] or not IsNewCharacter() then return end
    QCB.db.welcomed[guid] = true
    -- a moment after login, so the game's own windows and other addons' are up first
    C_Timer.After(4, function()
        if not InCombatLockdown() then Welcome.Show() end
    end)
end)
