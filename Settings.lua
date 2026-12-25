-- Questweaver - settings
-- One set of controls, shown in a small window (/qw settings, the Settings button) and in the
-- game's Options > AddOns list.

local ADDON, ns = ...
local QCB = ns.QCB

local Settings_ = {}
QCB.Settings = Settings_

local GOLD = "|cffe6b84c"

local function J() return QCB.Journey end
local function TrackerRefresh() if J() and J().IsActive() and J().ShowTracker then J().ShowTracker(true) end end

local OPTIONS = {
    { header = "How you level (for this character)" },
    { key = "guideMode", choice = true, label = "Level with",
      tip = "Questweaver's journey plans your quests as you play. With RestedXP's guides, Questweaver shows what your guide is missing instead, and the journey stays out of the way.",
      get = function() return QCB.GuideMode() end,
      set = function(v) QCB.SetGuideMode(v) end,
      choices = function()
          if not QCB.HasRXP() then return { { key = "journey", name = "Questweaver Journey" } } end
          return { { key = "journey", name = "Questweaver Journey" }, { key = "rxp", name = "RestedXP guides" } }
      end },
    { header = "Your journey" },
    { key = "journeyActive", label = "Journey on (tracker shown while you play)",
      tip = "Your personal guide. Same as Start / Pause on the Journey page or /qw journey.",
      get = function() return J() and J().IsActive() end,
      set = function(v) if not J() then return end if v then J().Start() else J().Pause() end end },
    { key = "trackerLocked", label = "Lock the journey windows in place",
      tip = "The tracker, the arrow and the active targets: no moving or resizing until you unlock them (also the lock button on the tracker).",
      get = function() return J() and J().State().trackerLocked end,
      set = function(v) if J() then J().State().trackerLocked = v end end,
      onChange = TrackerRefresh },
    { key = "journeyArrow", label = "Arrow to the next step",
      tip = "A separate arrow you can place anywhere.",
      onChange = function() if J() and J().ShowExtras then J().ShowExtras() end end },
    { key = "arrowColor", choice = true, label = "Arrow color",
      choices = function() return J() and J().ARROW_COLORS or {} end },
    { key = "journeyTrails", label = "Learn the paths I walk (trails)",
      tip = "While the journey is on, the way you walk to a step is remembered when it's clearly not a straight line (around a cliff, into a cave), and the arrow follows it next time. Stays on your computer; /qw share shows it if you want to send it to us." },
    { key = "journeyMapPin", label = "Also pin each step on the game's map",
      tip = "Off: the arrow (and TomTom, if you use it) shows the way, and clicking a step pins it. On: every new step is pinned on the map. A pin set by an addon can make the game block the map's pins if you open the map during a fight." },
    { key = "journeyTargets", label = "Active targets and quest items",
      tip = "Buttons for the NPC and mobs of your next steps (click: target and mark) and for quest items you need to use.",
      onChange = function() if J() and J().ShowExtras then J().ShowExtras() end end },
    { key = "targetsNames", label = "Show names with the targets",
      tip = "Off: just the icons (the name shows when you hover one). On: names under them, or beside them in a column.",
      onChange = function() if J() and J().ShowExtras then J().ShowExtras() end end },
    { key = "targetsVertical", label = "Targets in a column",
      tip = "Off: rows of up to 6.",
      onChange = function() if J() and J().ShowExtras then J().ShowExtras() end end },
    { key = "arrowScale", stepper = true, label = "Arrow size", min = 0.6, max = 1.8, step = 0.1,
      onChange = function() if J() and J().ShowExtras then J().ShowExtras() end end },
    { key = "targetsScale", stepper = true, label = "Targets size", min = 0.6, max = 1.6, step = 0.1,
      onChange = function() if J() and J().ShowExtras then J().ShowExtras() end end },

    { header = "Journey automation (off unless you turn it on; hold Shift to skip it once)" },
    { key = "autoAccept", label = "Accept journey quests automatically",
      tip = "When you talk to a quest giver, quests your journey plans are picked and accepted. Other quests are left to you." },
    { key = "autoTurnIn", label = "Turn in journey quests automatically",
      tip = "Completed quests your journey plans are handed in. When there's a reward to choose, you choose." },
    { key = "autoFlight", label = "Take the planned flight automatically",
      tip = "When you open the flight map and your journey's next step is a flight, it flies you there." },

    { header = "RestedXP" },
    { key = "guideCheck", label = "Check my RestedXP guide",
      tip = "Look for quests in your RestedXP guide that you can't do or never picked up.",
      onChange = function() if QCB.Guide then QCB.Guide.Update(true) end end },
    { key = "popupOnGuideLoad", label = "Open the RestedXP check when a new guide loads",
      tip = "Only when the new guide has quests you can't do yet. Never at login." },

    { header = "Notifications (off unless you turn them on)" },
    { key = "chatMessages", label = "Chat messages",
      tip = "Automatic messages in chat. Replies to things you click or type are always shown." },
    { key = "weaponTips", label = "Journey: tell me about very good weapons from quests",
      tip = "One line in the journey window when a quest gives a weapon much better than yours that you'd keep for levels. Add it to your journey, or say no and it won't come back. Not for druids.",
      onChange = TrackerRefresh },
    { key = "sounds", label = "Sounds",
      tip = "Play a warning sound for new guide problems and target warnings." },

    { header = "Mobs (off unless you turn them on)" },
    { key = "tooltipLines", label = "Mob tooltips: show quests you need it for but don't have",
      tip = "Adds a red \"Missing quest\" line to a mob's tooltip." },
    { key = "targetWarning", label = "Big on-screen warning when I target such a mob (guide quests)",
      tip = "Shows a raid-warning style message, at most every 2 minutes per quest." },
    { key = "zoneTips", label = "Chat tip for other available quests in the zone that need this mob",
      tip = "Quests that are not in your guide but you could pick up." },

    { header = "Items (off unless you turn it on)" },
    { key = "itemTooltipLines", label = "Item tooltips: do I still need this for a quest or guide?",
      tip = "Adds \"keep\", \"optional\" or \"safe to delete\" lines to quest items' tooltips. The \"Your bags\" list in the Questweaver window always shows this." },

    { header = "General" },
    { key = "minimapShown", label = "Minimap button",
      get = function() return not QCB.db.minimap.hide end,
      set = function(v) QCB.db.minimap.hide = not v end,
      onChange = function() if QCB.UpdateMinimapButton then QCB.UpdateMinimapButton() end end },
    { key = "welcomeNewChars", label = "Welcome window for new characters",
      tip = "Opens once when a new level 1 character logs in for the first time. /qw welcome opens it any time." },
    { key = "backgroundArt", label = "Background art in the window",
      tip = "Game art behind the title and parchment behind the lists. Off: plain dark.",
      onChange = function() if QCB.UpdateWindowArt then QCB.UpdateWindowArt() end end },
    -- only listed when EllesmereUI is loaded (Skin.lua)
    { key = "look", choice = true, label = "Look",
      when = function() return QCB.Skin and QCB.Skin.Available() end,
      tip = "Forever: the game's own look. EllesmereUI: Questweaver's windows in EllesmereUI's style. EllesmereUI Dark: near-black windows and white titles; quest colors stay. Changing it may need a reload.",
      get = function() return QCB.Skin.Look() end,
      set = function(v) QCB.Skin.SetLook(v) end,
      choices = function() return { { key = "forever", name = "Forever" }, { key = "eui", name = "EllesmereUI" },
          { key = "dark", name = "EllesmereUI Dark" } } end },
}

local function BuildControls(parent, topOffset)
    local controls = {}
    local y = topOffset or -16
    for _, opt in ipairs(OPTIONS) do
        if opt.when and not opt.when() then
            -- not for this setup
        elseif opt.header then
            y = y - 8
            local h = parent:CreateFontString(nil, "OVERLAY", "GameFontNormal")
            h:SetPoint("TOPLEFT", 16, y)
            h:SetText(GOLD .. opt.header .. "|r")
            y = y - 20
        elseif opt.choice then
            -- Color: [<] Gold [>]
            local label = parent:CreateFontString(nil, "OVERLAY", "GameFontHighlight")
            label:SetPoint("TOPLEFT", 26, y - 4)
            label:SetWidth(120)
            label:SetJustifyH("LEFT")
            label:SetText(opt.label)
            local prev = CreateFrame("Button", nil, parent, "UIPanelButtonTemplate")
            prev:SetSize(24, 20)
            prev:SetPoint("LEFT", label, "RIGHT", 6, 0)
            prev:SetText("<")
            local value = parent:CreateFontString(nil, "OVERLAY", "GameFontNormal")
            value:SetPoint("LEFT", prev, "RIGHT", 6, 0)
            value:SetWidth(170)
            local nextB = CreateFrame("Button", nil, parent, "UIPanelButtonTemplate")
            nextB:SetSize(24, 20)
            nextB:SetPoint("LEFT", value, "RIGHT", 6, 0)
            nextB:SetText(">")
            local function index()
                local list = opt.choices()
                local cur = opt.get and opt.get() or QCB.db[opt.key]
                for i, c in ipairs(list) do if c.key == cur then return i, list end end
                return 1, list
            end
            local holder = { Refresh = function()
                local i, list = index()
                value:SetText(list[i] and list[i].name or "")
            end }
            local function change(d)
                local i, list = index()
                if #list == 0 then return end
                i = ((i - 1 + d) % #list) + 1
                if opt.set then opt.set(list[i].key) else QCB.db[opt.key] = list[i].key end
                holder.Refresh()
                -- a choice can change other options (Level with puts the journey on or off)
                for _, r in ipairs(QCB.settingsRefresh or {}) do pcall(r) end
                if opt.onChange then opt.onChange() end
            end
            prev:SetScript("OnClick", function() change(-1) end)
            nextB:SetScript("OnClick", function() change(1) end)
            table.insert(controls, holder)
            y = y - 28
            if opt.tip then
                local note = parent:CreateFontString(nil, "OVERLAY", "GameFontDisableSmall")
                note:SetPoint("TOPLEFT", 26, y + 2)
                note:SetWidth(520)
                note:SetJustifyH("LEFT")
                note:SetText(opt.tip)
                y = y - (note:GetStringHeight() + 8)
            end
        elseif opt.stepper then
            -- Size: [-] 100% [+]
            local label = parent:CreateFontString(nil, "OVERLAY", "GameFontHighlight")
            label:SetPoint("TOPLEFT", 26, y - 4)
            label:SetWidth(120)
            label:SetJustifyH("LEFT")
            label:SetText(opt.label)
            local minus = CreateFrame("Button", nil, parent, "UIPanelButtonTemplate")
            minus:SetSize(24, 20)
            minus:SetPoint("LEFT", label, "RIGHT", 6, 0)
            minus:SetText("-")
            local value = parent:CreateFontString(nil, "OVERLAY", "GameFontHighlight")
            value:SetPoint("LEFT", minus, "RIGHT", 6, 0)
            value:SetWidth(44)
            local plus = CreateFrame("Button", nil, parent, "UIPanelButtonTemplate")
            plus:SetSize(24, 20)
            plus:SetPoint("LEFT", value, "RIGHT", 6, 0)
            plus:SetText("+")
            local holder = { Refresh = function() value:SetText(("%d%%"):format(math.floor((QCB.db[opt.key] or 1) * 100 + 0.5))) end }
            local function change(d)
                local v = (QCB.db[opt.key] or 1) + d
                v = math.max(opt.min, math.min(opt.max, math.floor(v * 10 + 0.5) / 10))
                QCB.db[opt.key] = v
                holder.Refresh()
                if opt.onChange then opt.onChange() end
            end
            minus:SetScript("OnClick", function() change(-opt.step) end)
            plus:SetScript("OnClick", function() change(opt.step) end)
            table.insert(controls, holder)
            y = y - 28
        else
            local cb = CreateFrame("CheckButton", nil, parent, "UICheckButtonTemplate")
            cb:SetSize(24, 24)
            cb:SetPoint("TOPLEFT", 20, y)
            local label = cb:CreateFontString(nil, "OVERLAY", "GameFontHighlight")
            label:SetPoint("LEFT", cb, "RIGHT", 4, 1)
            label:SetText(opt.label)
            local get = opt.get or function() return QCB.db[opt.key] end
            local set = opt.set or function(v) QCB.db[opt.key] = v end
            cb.Refresh = function(self) self:SetChecked(get() and true or false) end
            cb:SetScript("OnClick", function(self)
                set(self:GetChecked() and true or false)
                if opt.onChange then opt.onChange() end
            end)
            cb:SetScript("OnEnter", function(self)
                if not opt.tip then return end
                GameTooltip:SetOwner(self, "ANCHOR_RIGHT")
                GameTooltip:AddLine(opt.label, 1, 0.82, 0)
                GameTooltip:AddLine(opt.tip, 1, 1, 1, true)
                GameTooltip:Show()
            end)
            cb:SetScript("OnLeave", function() GameTooltip:Hide() end)
            table.insert(controls, cb)
            y = y - 26
        end
    end

    -- Look-ahead: [-] 30 [+]
    y = y - 6
    local la = parent:CreateFontString(nil, "OVERLAY", "GameFontHighlight")
    la:SetPoint("TOPLEFT", 24, y - 4)
    la:SetText("Guide steps to check ahead for missing quests:")
    local minus = CreateFrame("Button", nil, parent, "UIPanelButtonTemplate")
    minus:SetSize(24, 20)
    minus:SetPoint("LEFT", la, "RIGHT", 8, 0)
    minus:SetText("-")
    local value = parent:CreateFontString(nil, "OVERLAY", "GameFontHighlight")
    value:SetPoint("LEFT", minus, "RIGHT", 8, 0)
    value:SetWidth(24)
    local plus = CreateFrame("Button", nil, parent, "UIPanelButtonTemplate")
    plus:SetSize(24, 20)
    plus:SetPoint("LEFT", value, "RIGHT", 8, 0)
    plus:SetText("+")
    local function setLA(v)
        QCB.db.guideLookahead = math.max(10, math.min(60, v))
        value:SetText(tostring(QCB.db.guideLookahead))
        if QCB.Guide then QCB.Guide.Update(true) end
    end
    minus:SetScript("OnClick", function() setLA(QCB.db.guideLookahead - 5) end)
    plus:SetScript("OnClick", function() setLA(QCB.db.guideLookahead + 5) end)
    y = y - 34

    local reset = CreateFrame("Button", nil, parent, "UIPanelButtonTemplate")
    reset:SetSize(170, 22)
    reset:SetPoint("TOPLEFT", 20, y)
    reset:SetText("Reset window positions")
    reset:SetScript("OnClick", function()
        QCB.db.guidePanelPos = nil
        local p = _G.QuestweaverGuidePanel
        if p then p:ClearAllPoints(); p:SetPoint("TOPRIGHT", -260, -180) end
        if J() then
            local s = J().State()
            s.trackerPos, s.trackerSize, s.arrowPos, s.targetsPos = nil, nil, nil, nil
            for name, pt in pairs({ QuestweaverJourneyArrow = { "TOP", 0, -120 }, QuestweaverJourneyTargets = { "TOP", 0, -220 } }) do
                local w = _G[name]
                if w then w:ClearAllPoints(); w:SetPoint(pt[1], UIParent, pt[1], pt[2], pt[3]) end
            end
            local t = _G.QuestweaverJourneyTracker
            if t then t:ClearAllPoints(); t:SetPoint("RIGHT", UIParent, "RIGHT", -80, 60); t:SetSize(300, 380) end
        end
    end)
    local discord = CreateFrame("Button", nil, parent, "UIPanelButtonTemplate")
    discord:SetSize(170, 22)
    discord:SetPoint("LEFT", reset, "RIGHT", 8, 0)
    discord:SetText("Questweaver Discord")
    discord:SetScript("OnClick", function() if QCB.Share then QCB.Share.ShowDiscord() end end)
    local coffee = CreateFrame("Button", nil, parent, "UIPanelButtonTemplate")
    coffee:SetSize(150, 22)
    coffee:SetPoint("LEFT", discord, "RIGHT", 8, 0)
    coffee:SetText("Buy me a coffee")
    coffee:SetScript("OnClick", function() if QCB.Share then QCB.Share.ShowCoffee() end end)
    y = y - 30

    local function RefreshAll()
        for _, cb in ipairs(controls) do cb:Refresh() end
        value:SetText(tostring(QCB.db.guideLookahead))
    end
    parent:HookScript("OnShow", RefreshAll)
    QCB.settingsRefresh = QCB.settingsRefresh or {}
    table.insert(QCB.settingsRefresh, RefreshAll)
    return -y
end

----------------------------------------------------------------------------------------------
-- Standalone window
----------------------------------------------------------------------------------------------

local win = CreateFrame("Frame", "QuestweaverSettingsFrame", UIParent, "BasicFrameTemplateWithInset")
win:SetPoint("CENTER")
win:SetFrameStrata("DIALOG")
win:SetMovable(true)
win:EnableMouse(true)
win:RegisterForDrag("LeftButton")
win:SetScript("OnDragStart", win.StartMoving)
win:SetScript("OnDragStop", win.StopMovingOrSizing)
win:SetClampedToScreen(true)
win:Hide()
table.insert(UISpecialFrames, "QuestweaverSettingsFrame")
local wt = win:CreateFontString(nil, "OVERLAY", "GameFontHighlight")
wt:SetPoint("TOP", 0, -5)
wt:SetText("|T" .. QCB.ICON .. ":14|t  " .. GOLD .. "Questweaver|r - Settings")
-- The settings list scrolls when it's taller than the space it has
local function ScrollArea(parent, name, top, bottom, width)
    local sf = CreateFrame("ScrollFrame", name, parent, "UIPanelScrollFrameTemplate")
    sf:SetPoint("TOPLEFT", 0, top)
    sf:SetPoint("BOTTOMRIGHT", -28, bottom)
    local child = CreateFrame("Frame", nil, sf)
    child:SetSize(width, 10)
    sf:SetScrollChild(child)
    local h = BuildControls(child, -6)
    child:SetHeight(h + 10)
    return h + 10
end

win:SetSize(520, 600)
ScrollArea(win, "QuestweaverSettingsScroll", -26, 8, 480)

----------------------------------------------------------------------------------------------
-- Options > AddOns: the same settings in the game's own options, like other big addons
----------------------------------------------------------------------------------------------

local version = (C_AddOns and C_AddOns.GetAddOnMetadata and C_AddOns.GetAddOnMetadata(ADDON, "Version"))
    or (GetAddOnMetadata and GetAddOnMetadata(ADDON, "Version")) or ""

local canvas = CreateFrame("Frame")
Settings_.canvas = canvas -- for the EllesmereUI look (Skin.lua)
canvas.name = "Questweaver"
canvas:SetSize(600, 700)
local ct = canvas:CreateFontString(nil, "OVERLAY", "GameFontHighlightHuge")
ct:SetPoint("TOPLEFT", 16, -16)
ct:SetText("|T" .. QCB.ICON .. ":24|t  " .. GOLD .. "Questweaver|r  |cff808080" .. version .. "|r")
local sub = canvas:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
sub:SetPoint("TOPLEFT", ct, "BOTTOMLEFT", 0, -6)
sub:SetText("Your journey, quest chains, quest rewards and your bags. Type /qw to open it.")
local open = CreateFrame("Button", nil, canvas, "UIPanelButtonTemplate")
open:SetSize(150, 22)
open:SetPoint("TOPRIGHT", -16, -18)
open:SetText("Open Questweaver")
open:SetScript("OnClick", function()
    if SettingsPanel and SettingsPanel:IsShown() and HideUIPanel then HideUIPanel(SettingsPanel) end
    if QCB.Toggle then QCB.Toggle(true) end
end)
local divider = canvas:CreateTexture(nil, "ARTWORK")
divider:SetPoint("TOPLEFT", 16, -60)
divider:SetPoint("TOPRIGHT", -16, -60)
divider:SetHeight(1)
QCB.Fill(divider, 0.8, 0.63, 0.27, 0.5)
ScrollArea(canvas, "QuestweaverOptionsScroll", -64, 10, 560)

-- Registered as soon as the addon loads (like Auctionator and others); the result is kept for
-- /qw status, so "it's not in the list" can be explained.
local function RegisterOptions()
    if Settings_.category or Settings_.legacy then return end
    if Settings and Settings.RegisterCanvasLayoutCategory and Settings.RegisterAddOnCategory then
        local ok, err = pcall(function()
            local category = Settings.RegisterCanvasLayoutCategory(canvas, "Questweaver")
            Settings.RegisterAddOnCategory(category)
            Settings_.category = category
        end)
        if ok then Settings_.problem = nil; return end
        Settings_.problem = tostring(err)
    end
    if InterfaceOptions_AddCategory then
        local ok, err = pcall(InterfaceOptions_AddCategory, canvas)
        if ok then Settings_.legacy = true; Settings_.problem = nil; return end
        Settings_.problem = tostring(err)
    end
    Settings_.problem = Settings_.problem or "this game client has no Options > AddOns list for addons"
end
RegisterOptions()
local ev = CreateFrame("Frame")
ev:RegisterEvent("PLAYER_LOGIN")
ev:SetScript("OnEvent", function() RegisterOptions() end)

-- "Options > AddOns: Questweaver is listed" (for /qw status)
function Settings_.StatusText()
    if Settings_.category then return "listed under Options > AddOns" end
    if Settings_.legacy then return "listed under Interface Options > AddOns" end
    return "not listed: " .. tostring(Settings_.problem)
end

-- The settings button and /qw settings: open the game's Options right at Questweaver (and close
-- them again when they're already open there). Our own small window only when that can't work.
function Settings_.Toggle()
    if Settings_.category and Settings and Settings.OpenToCategory then
        if SettingsPanel and SettingsPanel:IsShown() then
            if HideUIPanel then HideUIPanel(SettingsPanel) else SettingsPanel:Hide() end
            return
        end
        if QCB.frame and QCB.frame:IsShown() then QCB.frame:Hide() end
        local c = Settings_.category
        local id = (c.GetID and c:GetID()) or c.ID
        if pcall(Settings.OpenToCategory, id) then return end
    elseif Settings_.legacy and InterfaceOptionsFrame_OpenToCategory then
        if pcall(InterfaceOptionsFrame_OpenToCategory, canvas) then return end
    end
    if win:IsShown() then win:Hide() else win:Show() end
end
