-- Questweaver - reports and sharing
-- Like reporting a closed road in a map app: the Report button on the journey tracker notes a
-- problem with the step you're on (wrong step, NPC or object not there, quest not offered, path
-- blocked or a long way round), right where it happens. /qw share shows everything you noted,
-- and the trails you walked, as plain text to paste in the Questweaver Discord. Nothing is ever
-- sent anywhere by Questweaver: you see exactly what you share. Only map positions, quest IDs
-- and the kind of problem: no names, no character, no account.

local ADDON, ns = ...
local QCB = ns.QCB

local Share = {}
QCB.Share = Share

local GOLD = "|cffe6b84c"
local MAX_REPORTS = 200

-- The Questweaver Discord (a permanent invite). The game can't open links, so we show it ready to copy.
QCB.DISCORD = "https://discord.gg/v9sKvVBpJ7"

local function PopupEditBox(popup)
    return popup.editBox or popup.EditBox or (popup.GetEditBox and popup:GetEditBox())
end

StaticPopupDialogs["QUESTWEAVER_LINK"] = {
    text = "%s",
    button1 = CLOSE or "Close",
    hasEditBox = true,
    editBoxWidth = 260,
    OnShow = function(self, data)
        local eb = PopupEditBox(self)
        if eb then eb:SetText(data or ""); eb:SetFocus(); eb:HighlightText() end
    end,
    EditBoxOnTextChanged = function(self, data)
        if self:GetText() ~= data then self:SetText(data or ""); self:HighlightText() end -- read only
    end,
    EditBoxOnEnterPressed = function(self) self:GetParent():Hide() end,
    EditBoxOnEscapePressed = function(self) self:GetParent():Hide() end,
    timeout = 0,
    whileDead = true,
    hideOnEscape = true,
    preferredIndex = 3,
}

-- Shows a link to copy (Ctrl+C), with a short line above it.
function Share.ShowLink(text, url)
    StaticPopup_Show("QUESTWEAVER_LINK", text, nil, url)
end

function Share.ShowDiscord()
    Share.ShowLink("The Questweaver Discord: help, bug reports, trails and ideas.\nPress Ctrl+C to copy the link.", QCB.DISCORD)
end

-- Questweaver is free and stays free; this is only a way to say thanks
QCB.COFFEE = "https://buymeacoffee.com/gr55nh0rn"

function Share.ShowCoffee()
    Share.ShowLink("Questweaver is free, and every feature stays free.\nIf it saves you time and you'd like to say thanks, you can buy me a coffee.\nPress Ctrl+C to copy the link.", QCB.COFFEE)
end

Share.KINDS = {
    { key = "wrong-step", label = "This step is wrong" },
    { key = "not-here", label = "The NPC or object isn't here" },
    { key = "not-offered", label = "The quest isn't offered" },
    { key = "path", label = "Path blocked or a long way round" },
    { key = "other", label = "Something else is off" },
}

local function Version()
    return (C_AddOns and C_AddOns.GetAddOnMetadata and C_AddOns.GetAddOnMetadata(ADDON, "Version"))
        or (GetAddOnMetadata and GetAddOnMetadata(ADDON, "Version")) or "?"
end

local function Reports()
    QuestweaverDB.reports = QuestweaverDB.reports or {}
    return QuestweaverDB.reports
end

-- Where you are: uiMap and map coordinates (0-100)
local function Here()
    local uiMap = C_Map and C_Map.GetBestMapForUnit and C_Map.GetBestMapForUnit("player")
    local pos = uiMap and C_Map.GetPlayerMapPosition(uiMap, "player")
    local x, y
    if pos then
        x, y = pos.x, pos.y
        if type(pos.GetXY) == "function" then x, y = pos:GetXY() end
    end
    return uiMap, x and x * 100, y and y * 100
end

function Share.Report(kind)
    local J = QCB.Journey
    local cur = J and J.Current and J.Current()
    local s = cur and J.plan and J.plan.steps[cur]
    local uiMap, x, y = Here()
    local r = { t = time(), v = Version(), kind = kind, lvl = UnitLevel("player"), map = uiMap,
                x = x and math.floor(x * 10 + 0.5) / 10, y = y and math.floor(y * 10 + 0.5) / 10,
                quest = s and s.quest, step = s and s.kind }
    if s and s.place then r.px, r.py, r.pzone = s.place.x, s.place.y, s.place.zone end
    local list = Reports()
    table.insert(list, r)
    while #list > MAX_REPORTS do table.remove(list, 1) end
    if J and J.Diary then J.Diary("report", kind .. (s and s.quest and (" " .. QCB.QuestName(s.quest)) or "")) end
    local label = kind
    for _, k in ipairs(Share.KINDS) do if k.key == kind then label = k.label end end
    QCB.Print(("Noted: %s%s. Thank you! /qw share shows what you can send us."):format(label,
        s and s.quest and (" (" .. QCB.QuestName(s.quest) .. ")") or ""))
end

----------------------------------------------------------------------------------------------
-- Report menu (the Report button on the tracker, or /qw report)
----------------------------------------------------------------------------------------------

local menu
local function BuildMenu()
    local m = CreateFrame("Frame", "QuestweaverReportMenu", UIParent, BackdropTemplateMixin and "BackdropTemplate" or nil)
    m:SetFrameStrata("DIALOG")
    m:SetSize(240, 28 + #Share.KINDS * 20)
    m:EnableMouse(true)
    m:Hide()
    if m.SetBackdrop then
        m:SetBackdrop({ bgFile = "Interface\\Buttons\\WHITE8x8", edgeFile = "Interface\\Tooltips\\UI-Tooltip-Border",
            edgeSize = 12, insets = { left = 3, right = 3, top = 3, bottom = 3 } })
        m:SetBackdropColor(0.05, 0.04, 0.03, 0.96)
        m:SetBackdropBorderColor(0.8, 0.63, 0.27, 1)
    end
    local title = m:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
    title:SetPoint("TOPLEFT", 8, -7)
    title:SetText(GOLD .. "Report a problem with this step|r")
    for i, k in ipairs(Share.KINDS) do
        local b = CreateFrame("Button", nil, m)
        b:SetSize(224, 18)
        b:SetPoint("TOPLEFT", 8, -6 - i * 20)
        b:SetHighlightTexture("Interface\\QuestFrame\\UI-QuestTitleHighlight", "ADD")
        local fs = b:CreateFontString(nil, "OVERLAY", "GameFontHighlight")
        fs:SetPoint("LEFT", 4, 0)
        fs:SetText(k.label)
        b:SetScript("OnClick", function() m:Hide(); Share.Report(k.key) end)
    end
    m:SetScript("OnShow", function(self) self.shownAt = GetTime() end)
    m:SetScript("OnUpdate", function(self)
        if GetTime() - (self.shownAt or 0) > 0.2 and (IsMouseButtonDown("LeftButton") or IsMouseButtonDown("RightButton"))
            and not self:IsMouseOver() then
            self:Hide()
        end
    end)
    table.insert(UISpecialFrames, "QuestweaverReportMenu")
    return m
end

function Share.ShowReportMenu()
    menu = menu or BuildMenu()
    menu:ClearAllPoints()
    local x, y = GetCursorPosition()
    local scale = UIParent:GetEffectiveScale()
    menu:SetPoint("TOPRIGHT", UIParent, "BOTTOMLEFT", x / scale, y / scale)
    menu:Show()
end

----------------------------------------------------------------------------------------------
-- /qw share: everything as text you can copy
----------------------------------------------------------------------------------------------

function Share.Text()
    local lines = {
        ("# Questweaver share, version %s, %s"):format(Version(), date("%Y-%m-%d")),
        "# Paste this in the Questweaver Discord: #trails for trails, #wrong-steps for reports.",
        "# It only holds map positions, quest IDs and the kind of problem. No names, no character, no account.",
    }
    for _, r in ipairs(QuestweaverDB.reports or {}) do
        table.insert(lines, ("REPORT %s q=%s step=%s map=%s at=%s,%s lvl=%s v=%s%s"):format(r.kind, tostring(r.quest or "-"),
            tostring(r.step or "-"), tostring(r.map or "-"), tostring(r.x or "-"), tostring(r.y or "-"), tostring(r.lvl),
            tostring(r.v), r.px and (" target=%s:%.1f,%.1f"):format(tostring(r.pzone), r.px, r.py) or ""))
    end
    if QCB.Trails then
        for _, l in ipairs(QCB.Trails.ShareLines()) do table.insert(lines, l) end
    end
    return table.concat(lines, "\n")
end

local win
local function BuildWindow()
    local f = CreateFrame("Frame", "QuestweaverShareFrame", UIParent, BackdropTemplateMixin and "BackdropTemplate" or nil)
    f:SetSize(560, 420)
    f:SetPoint("CENTER")
    f:SetFrameStrata("DIALOG")
    f:SetMovable(true)
    f:EnableMouse(true)
    f:RegisterForDrag("LeftButton")
    f:SetScript("OnDragStart", f.StartMoving)
    f:SetScript("OnDragStop", f.StopMovingOrSizing)
    f:SetClampedToScreen(true)
    f:Hide()
    table.insert(UISpecialFrames, "QuestweaverShareFrame")
    if f.SetBackdrop then
        f:SetBackdrop({ bgFile = "Interface\\Buttons\\WHITE8x8", edgeFile = "Interface\\Tooltips\\UI-Tooltip-Border",
            edgeSize = 16, insets = { left = 4, right = 4, top = 4, bottom = 4 } })
        f:SetBackdropColor(0.05, 0.04, 0.03, 0.97)
        f:SetBackdropBorderColor(0.8, 0.63, 0.27, 1)
    end
    local title = f:CreateFontString(nil, "OVERLAY", "GameFontNormalLarge")
    title:SetPoint("TOPLEFT", 14, -12)
    title:SetText(GOLD .. "Share with the Questweaver community|r")
    local help = f:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    help:SetPoint("TOPLEFT", title, "BOTTOMLEFT", 0, -6)
    help:SetPoint("RIGHT", f, "RIGHT", -14, 0)
    help:SetJustifyH("LEFT")
    help:SetText("Your reports and the trails you walked, as text. Click in the box, press Ctrl+A then Ctrl+C, and " ..
        "paste it in the Questweaver Discord. Nothing is sent by Questweaver itself.")
    f.counts = f:CreateFontString(nil, "OVERLAY", "GameFontDisableSmall")
    f.counts:SetPoint("TOPLEFT", help, "BOTTOMLEFT", 0, -4)
    local close = CreateFrame("Button", nil, f, "UIPanelCloseButton")
    close:SetPoint("TOPRIGHT", 0, 0)

    local sf = CreateFrame("ScrollFrame", "QuestweaverShareScroll", f, "UIPanelScrollFrameTemplate")
    sf:SetPoint("TOPLEFT", 14, -84)
    sf:SetPoint("BOTTOMRIGHT", -34, 44)
    local bg = f:CreateTexture(nil, "BACKGROUND", nil, 1)
    bg:SetPoint("TOPLEFT", sf, -4, 4)
    bg:SetPoint("BOTTOMRIGHT", sf, 4, -4)
    bg:SetColorTexture(0, 0, 0, 0.45)
    local eb = CreateFrame("EditBox", nil, sf)
    eb:SetMultiLine(true)
    eb:SetAutoFocus(false)
    eb:SetFontObject(ChatFontSmall or GameFontHighlightSmall)
    eb:SetWidth(500)
    eb:SetScript("OnEscapePressed", function(self) self:ClearFocus() end)
    eb:SetScript("OnTextChanged", function(self, user) if user then self:SetText(f.text or "") end end) -- read only
    sf:SetScrollChild(eb)
    f.eb = eb

    local select = CreateFrame("Button", nil, f, "UIPanelButtonTemplate")
    select:SetSize(110, 22)
    select:SetPoint("BOTTOMLEFT", 14, 12)
    select:SetText("Select all")
    select:SetScript("OnClick", function() eb:SetFocus(); eb:HighlightText() end)
    local clear = CreateFrame("Button", nil, f, "UIPanelButtonTemplate")
    clear:SetSize(170, 22)
    clear:SetPoint("LEFT", select, "RIGHT", 8, 0)
    clear:SetText("Clear my reports")
    clear:SetScript("OnClick", function()
        QuestweaverDB.reports = {}
        Share.Show()
    end)
    clear:SetScript("OnEnter", function(self)
        GameTooltip:SetOwner(self, "ANCHOR_TOP")
        GameTooltip:AddLine("Clear my reports", 1, 0.82, 0)
        GameTooltip:AddLine("After you've shared them. Your trails stay: your arrow keeps using them.", 1, 1, 1, true)
        GameTooltip:Show()
    end)
    clear:SetScript("OnLeave", function() GameTooltip:Hide() end)
    local discord = CreateFrame("Button", nil, f, "UIPanelButtonTemplate")
    discord:SetSize(130, 22)
    discord:SetPoint("BOTTOMRIGHT", -14, 12)
    discord:SetText("Discord link")
    discord:SetScript("OnClick", Share.ShowDiscord)
    return f
end

function Share.Show()
    win = win or BuildWindow()
    win.text = Share.Text()
    win.eb:SetText(win.text)
    local reports = #(QuestweaverDB.reports or {})
    local mine = QCB.Trails and QCB.Trails.Count() or 0
    win.counts:SetText(("%d report%s, %d trail%s"):format(reports, reports == 1 and "" or "s", mine, mine == 1 and "" or "s"))
    win:Show()
    win.eb:SetFocus()
    win.eb:HighlightText()
end
