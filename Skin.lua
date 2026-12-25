-- Questweaver - look: Forever (the game's own frames), EllesmereUI (the default when it is loaded) or
-- EllesmereUI Dark (flat near-black windows, gray lines, white titles; quest names, NPCs, mobs, items
-- and quest status keep their colors).
--
-- The EllesmereUI look uses EllesmereUI's own skinning API (EllesmereUI.RegisterSkin, see its
-- SKINNING_API.md): EllesmereUI hands us its primitives and we dress our frames with them, so
-- they follow the player's EllesmereUI colors and theme. Our windows are found here by their
-- global names, so the files that build them need nothing for it. With the Forever look nothing
-- in this file touches a frame. Going back to Forever needs a reload (a skin can't be taken off).
--
-- What a window gets:
--   window   - EllesmereUI's window shell on a frame just under ours (our own backdrop made
--              see-through; the window's lines and title strip, drawn in its BORDER layer, hidden).
--              EllesmereUI's Shell fades every texture of the frame it is given, and our windows
--              carry their own art (header picture, list backgrounds), hence the frame under it.
--   template - a Blizzard template window (BasicFrameTemplateWithInset): shelled directly.
--   panel    - our backdrop made flat in EllesmereUI's colors (tracker, targets, menus).
--   plain    - only the controls inside (the Options > AddOns page).
--   arrow    - our thin chevron (Media/arrow-flat.tga) and EllesmereUI's font on its two lines.
-- Inside every one: UIPanelButtonTemplate buttons, check boxes, input boxes, close buttons and
-- scroll bars get EllesmereUI's versions, and frames right inside it with a backdrop (the icon
-- rail, cards, target buttons) the flat look. The diagram's boxes are deeper and keep their colors.

local ADDON, ns = ...
local QCB = ns.QCB

local Skin = {}
QCB.Skin = Skin

local S                                   -- EllesmereUI's skin facade, once EllesmereUI calls us
local applied = false                     -- the EllesmereUI look is on in this session
local done = setmetatable({}, { __mode = "k" })     -- controls already dressed
local rootDone = setmetatable({}, { __mode = "k" }) -- windows already dressed
local flat = setmetatable({}, { __mode = "k" })     -- frame -> the colors our code asked for
local painting = false                    -- we are the one setting a backdrop color
local accentLines = {}                    -- selected-chip lines, recolored with the accent

local WHITE = "Interface\\Buttons\\WHITE8x8"
local FLAT = { bgFile = WHITE, edgeFile = WHITE, edgeSize = 1, insets = { left = 1, right = 1, top = 1, bottom = 1 } }
local FLAT_EDGE = { edgeFile = WHITE, edgeSize = 1 }   -- for a backdrop that was only an edge
local GRAY = { 0.2, 0.2, 0.2 }            -- EllesmereUI's control border
local DARK, DARK_CARD, DARK_LIT = 0.067, 0.115, 0.8 -- the dark look: window, card on it, selected edge

local ROOTS = {
    { name = "QuestweaverFrame", kind = "window", main = true },
    { name = "QuestweaverWelcome", kind = "window", noTopBar = true },
    { name = "QuestweaverShareFrame", kind = "window", noTopBar = true },
    { name = "QuestweaverSettingsFrame", kind = "template" },
    { name = "QuestweaverGuidePanel", kind = "template" },
    { name = "QuestweaverJourneyTracker", kind = "panel" },
    { name = "QuestweaverJourneyTargets", kind = "panel", secure = true },
    { name = "QuestweaverJourneyMenu", kind = "panel" },
    { name = "QuestweaverQuestMenu", kind = "panel" },
    { name = "QuestweaverReportMenu", kind = "panel" },
    { name = "QuestweaverJourneyArrow", kind = "arrow" },
    { get = function() return QCB.Settings and QCB.Settings.canvas end, kind = "plain" },
}

function Skin.Available()
    return type(EllesmereUI) == "table" and type(EllesmereUI.RegisterSkin) == "function"
end

-- "eui", "dark" or "forever": EllesmereUI's look by default when it is loaded
function Skin.Look()
    if not Skin.Available() then return "forever" end
    local db = QCB.db or QuestweaverDB
    local look = db and db.look
    return (look == "forever" or look == "dark") and look or "eui"
end

function Skin.Active() return applied end

local function Accent()
    if Skin.mono then return DARK_LIT, DARK_LIT, DARK_LIT end
    return S.GetAccentColor()
end

----------------------------------------------------------------------------------------------
-- The dark look: our golds and browns (frames, titles, selected rows) turn gray or white. Colors
-- that tell you something stay: quest names, NPCs, mobs, items, quest status, quest marks.
----------------------------------------------------------------------------------------------

-- gold, brown and cream: window dressing. Orange, green, blue, red and purple are not.
local function House(r, g, b)
    if r < g or g < b or r == 0 then return false end
    local sat = (r - b) / r
    return sat < 0.25 or (g / r > 0.64 and g / r < 0.95)
end
function Skin.Gray(r, g, b)
    if not House(r, g, b) then return r, g, b end
    local v = 0.3 * r + 0.59 * g + 0.11 * b
    return v, v, v
end
local function TextGray(r, g, b)
    if not House(r, g, b) then return r, g, b end
    local v = math.min(0.95, math.max(0.55, 0.65 * r + 0.35 * Skin.Gray(r, g, b)))
    return v, v, v
end

-- the same for the colors written inside a text (the game's quest yellow, ffd100, stays)
local HOUSE_CODES = { e6b84c = "f0f0f0", ["9c8f76"] = "999999", d8c8a0 = "cccccc", ffdd00 = "cccccc" }
local function GrayText(text)
    return (text:gsub("|c(%x%x)(%x%x%x%x%x%x)", function(a, code)
        local v = HOUSE_CODES[code:lower()]
        return v and ("|c" .. a .. v)
    end))
end
Skin.GrayText = GrayText

local graying = false
local function Secret(v) return issecretvalue ~= nil and issecretvalue(v) end

local function MonoText(fs, refont)
    local function Text()
        if graying then return end
        local text = fs:GetText()
        if Secret(text) or type(text) ~= "string" or not text:find("|", 1, true) then return end
        local g = GrayText(text)
        if g ~= text then graying = true; fs:SetText(g); graying = false end
    end
    local function Color()
        if graying then return end
        local r, g, b, a = fs:GetTextColor()
        if Secret(r) or type(r) ~= "number" then return end
        if r == g and g == b then return end
        r, g, b = TextGray(r, g, b)
        graying = true; fs:SetTextColor(r, g, b, a or 1); graying = false
    end
    if refont then
        local r, g, b, a = fs:GetTextColor()
        S.Font(fs)
        if type(r) == "number" then fs:SetTextColor(r, g, b, a or 1) end
    end
    hooksecurefunc(fs, "SetText", Text)
    hooksecurefunc(fs, "SetFormattedText", Text)
    hooksecurefunc(fs, "SetTextColor", Color)
    Text(); Color()
    return Text, Color
end

local function MonoTexture(tex)
    local function Art()
        if graying then return end
        graying = true; tex:SetDesaturated(not tex.item); graying = false
    end
    local function Tint()
        if graying then return end
        local r, g, b, a = tex:GetVertexColor()
        if type(r) ~= "number" or (r == g and g == b) then return end
        r, g, b = Skin.Gray(r, g, b)
        graying = true; tex:SetVertexColor(r, g, b, a or 1); graying = false
    end
    hooksecurefunc(tex, "SetTexture", Art)
    hooksecurefunc(tex, "SetDesaturated", function(_, on) if not on and not tex.item then Art() end end)
    hooksecurefunc(tex, "SetVertexColor", Tint)
    if not tex.item then Art() end
    Tint()
end

local function MonoEdge(frame)
    hooksecurefunc(frame, "SetBackdropBorderColor", function(self, r, g, b, a)
        if graying or painting or (r == g and g == b) then return end
        r, g, b = Skin.Gray(r, g, b)
        graying = true; self:SetBackdropBorderColor(r, g, b, a or 1); graying = false
    end)
    local r, g, b, a = frame:GetBackdropBorderColor()
    if type(r) == "number" then frame:SetBackdropBorderColor(r, g, b, a) end
end

local gray = setmetatable({}, { __mode = "k" }) -- frames, texts and textures already gray
local function Mono(frame, depth)
    if depth > 16 or (frame.IsForbidden and frame:IsForbidden()) then return end
    local kind = frame:GetObjectType()
    local label = frame.GetFontString and frame:GetFontString()
    local regions = { frame:GetRegions() }
    for i = 1, #regions do
        local r = regions[i]
        if not gray[r] then
            gray[r] = true
            local t = r:GetObjectType()
            if t == "FontString" then
                local text, color = MonoText(r, r ~= label and kind ~= "EditBox")
                if r == label then
                    -- a button sets its label without going through the label's own functions
                    hooksecurefunc(frame, "SetText", text)
                    for _, ev in ipairs({ "OnEnable", "OnDisable", "OnEnter", "OnLeave" }) do frame:HookScript(ev, color) end
                end
            elseif t == "Texture" then
                MonoTexture(r)
            end
        end
    end
    if not gray[frame] then
        gray[frame] = true
        if not flat[frame] and frame.GetBackdrop and frame.GetBackdropBorderColor and frame:GetBackdrop() then MonoEdge(frame) end
    end
    local kids = { frame:GetChildren() }
    for i = 1, #kids do Mono(kids[i], depth + 1) end
end

----------------------------------------------------------------------------------------------
-- Flat backdrops: our code keeps setting its own colors (selected rail icon, hovered target);
-- they are mapped to EllesmereUI's: panel fill with the alpha we asked for, a bright edge
-- (selected, hovered, current step) in the accent color, any other edge gray.
----------------------------------------------------------------------------------------------

local function Paint(frame)
    local st = flat[frame]
    if not st or not S then return end
    painting = true
    if st.clear then
        frame:SetBackdropColor(0, 0, 0, 0)
        frame:SetBackdropBorderColor(0, 0, 0, 0)
    else
        local r, g, b = S.GetPanelColor()
        local bg = st.bg
        if Skin.mono then
            r = (bg[1] + bg[2] + bg[3]) / 3 > 0.1 and DARK_CARD or DARK
            g, b = r, r
        elseif (bg[1] + bg[2] + bg[3]) / 3 > 0.1 then r, g, b = r + 0.05, g + 0.05, b + 0.05 end -- a lighter card
        frame:SetBackdropColor(r, g, b, bg[4] or 1)
        local e = st.edge
        if math.max(e[1], e[2], e[3]) >= 0.85 then
            local ar, ag, ab = Accent()
            frame:SetBackdropBorderColor(ar, ag, ab, e[4] or 1)
        else
            frame:SetBackdropBorderColor(GRAY[1], GRAY[2], GRAY[3], e[4] or 1)
        end
    end
    painting = false
end

-- clear = true: fully see-through (the window shell under it draws the window)
local function Flat(frame, clear)
    if flat[frame] or not (frame.SetBackdrop and frame.GetBackdrop and frame:GetBackdrop()) then return end
    local st = { clear = clear, bg = { frame:GetBackdropColor() }, edge = { frame:GetBackdropBorderColor() } }
    flat[frame] = st
    frame:SetBackdrop(frame:GetBackdrop().bgFile and FLAT or FLAT_EDGE)
    hooksecurefunc(frame, "SetBackdropColor", function(self, r, g, b, a)
        if painting then return end
        st.bg = { r or 0, g or 0, b or 0, a or 1 }
        Paint(self)
    end)
    hooksecurefunc(frame, "SetBackdropBorderColor", function(self, r, g, b, a)
        if painting then return end
        st.edge = { r or 0, g or 0, b or 0, a or 1 }
        Paint(self)
    end)
    Paint(frame)
end

----------------------------------------------------------------------------------------------
-- Controls
----------------------------------------------------------------------------------------------

local closeArt
local function CloseArt(b)
    local n = b.GetNormalTexture and b:GetNormalTexture()
    if not n then return nil end
    return (n.GetAtlas and n:GetAtlas()) or n:GetTexture()
end
-- A button that looks like the game's close button (same art as a fresh UIPanelCloseButton)
local function IsCloseButton(b)
    if closeArt == nil then
        local ref = CreateFrame("Button", nil, nil, "UIPanelCloseButton")
        ref:Hide()
        closeArt = CloseArt(ref) or false
    end
    return closeArt and CloseArt(b) == closeArt
end

local function Button(b)
    S.Button(b)
    if S.StateButtonLabel then S.StateButtonLabel(b) end
    -- a chip that stays lit (the selected filter) gets an accent line, like EllesmereUI's tabs;
    -- on its own small frame so EllesmereUI's re-fading of the button's art leaves it alone
    local holder = CreateFrame("Frame", nil, b)
    holder:SetAllPoints(b)
    local line = holder:CreateTexture(nil, "OVERLAY")
    line:SetHeight(2)
    line:SetPoint("BOTTOMLEFT", 1, 1)
    line:SetPoint("BOTTOMRIGHT", -1, 1)
    line:SetColorTexture(Accent())
    line:Hide()
    accentLines[#accentLines + 1] = line
    hooksecurefunc(b, "LockHighlight", function() line:Show() end)
    hooksecurefunc(b, "UnlockHighlight", function() line:Hide() end)
end

local function ScrollBar(sf)
    local name = sf.GetName and sf:GetName()
    local bar = sf.ScrollBar
    if type(bar) ~= "table" and name then bar = _G[name .. "ScrollBar"] end
    if type(bar) ~= "table" or done[bar] then return end
    done[bar] = true
    if bar.Track or bar.Back then S.ScrollBar(bar) return end
    -- the older slider bar: arrows and track faded (still clickable), a thin light thumb
    S.FadeRegions(sf)
    S.FadeRegions(bar)
    local barName = bar.GetName and bar:GetName()
    for _, k in ipairs({ "ScrollUpButton", "ScrollDownButton" }) do
        local b = bar[k] or (barName and _G[barName .. k])
        if b then
            S.FadeRegions(b)
            for _, get in ipairs({ "GetNormalTexture", "GetPushedTexture", "GetDisabledTexture", "GetHighlightTexture" }) do
                local t = b[get] and b[get](b)
                if t then t:SetAlpha(0) end
            end
        end
    end
    local thumb = bar.GetThumbTexture and bar:GetThumbTexture()
    if thumb then
        thumb:SetColorTexture(1, 1, 1, 0.3)
        thumb:SetWidth(4)
        thumb:SetAlpha(1)
    end
end

-- Dress the controls under a frame. depth 0 = the window's own children.
local function Walk(root, frame, depth)
    if depth > 14 or (frame.IsForbidden and frame:IsForbidden()) then return end
    local kids = { frame:GetChildren() }
    for i = 1, #kids do
        local c = kids[i]
        if not done[c] then
            local t = c:GetObjectType()
            if t == "CheckButton" then
                done[c] = true
                S.Checkbox(c)
            elseif t == "Button" and c.Left and c.Middle and c.Right then
                done[c] = true
                Button(c)
            elseif t == "Button" and IsCloseButton(c) then
                done[c] = true
                S.CloseButton(c)
                c:SetFrameLevel(root:GetFrameLevel() + 8) -- above the window border
            elseif t == "EditBox" and (c.Left or c.Middle or c.Mid) then
                done[c] = true
                S.EditBox(c)
            elseif t == "ScrollFrame" then
                ScrollBar(c)
            end
            if depth == 0 and not done[c] and c.GetBackdrop then Flat(c) end
            if not done[c] then Walk(root, c, depth + 1) end
        end
    end
end

----------------------------------------------------------------------------------------------
-- Windows
----------------------------------------------------------------------------------------------

-- ours = only the lines we drew (the flat backdrop's own edges are in that layer too)
local function HideLines(frame, ours)
    local regions = { frame:GetRegions() }
    for i = 1, #regions do
        local r = regions[i]
        if r:GetObjectType() == "Texture" and r:GetDrawLayer() == "BORDER" and (not ours or QCB.fills[r]) then r:SetAlpha(0) end
    end
end

local function Under(frame, def)
    if Skin.mono then -- flat, no theme art
        Flat(frame)
        HideLines(frame, true)
        return
    end
    Flat(frame, true)
    local u = CreateFrame("Frame", nil, frame)
    done[u] = true
    u:SetAllPoints(frame)
    u:EnableMouse(false)
    local function Level() u:SetFrameLevel(math.max(0, frame:GetFrameLevel() - 1)) end
    Level()
    frame:HookScript("OnShow", Level)
    S.Shell(u, def.noTopBar and { noTopBar = true } or nil)
    -- the window's gold lines and title strip give way to the shell's
    HideLines(frame)
end

local function FindRoot(def)
    if def.get then return def.get() end
    return _G[def.name]
end

local function SkinRoot(def, frame)
    if def.secure and InCombatLockdown() then return end -- the target buttons wait for the fight to end
    if not rootDone[frame] then
        rootDone[frame] = true
        if def.kind == "window" then
            Under(frame, def)
        elseif def.kind == "template" then
            if Skin.mono then S.Panel(frame) else S.Shell(frame) end
            if frame.Inset then S.Inset(frame.Inset) end
            if frame.CloseButton then done[frame.CloseButton] = true; S.CloseButton(frame.CloseButton) end
        elseif def.kind == "panel" then
            Flat(frame)
        elseif def.kind == "arrow" then
            -- our thin chevron (Media/arrow-flat.tga, drawn by Dev/make-arrow-flat.ps1)
            if frame.tex then frame.tex:SetTexture("Interface\\AddOns\\" .. ADDON .. "\\Media\\arrow-flat") end
            if frame.dist then S.Font(frame.dist) end
            if frame.name then S.Font(frame.name) end
        end
        if def.kind ~= "arrow" then
            frame:HookScript("OnShow", function(self) if applied then SkinRoot(def, self) end end)
        end
    end
    if def.kind ~= "arrow" then Walk(frame, frame, 0) end
    if Skin.mono then Mono(frame, 0) end
end

local function Scan(all)
    if not applied then return end
    for _, def in ipairs(ROOTS) do
        local frame = FindRoot(def)
        -- the main window is walked when it shows and after each refresh, not every second
        if frame and (not rootDone[frame] or all or (frame:IsShown() and not def.main and def.kind ~= "arrow")) then
            local ok, err = pcall(SkinRoot, def, frame)
            if not ok then geterrorhandler()(err) end
        end
    end
end

local function Apply()
    local look = Skin.Look()
    if applied or not S or look == "forever" then return end
    applied = look
    if look == "dark" then
        Skin.mono = true
        for tex, c in pairs(QCB.fills) do QCB.Fill(tex, c[1], c[2], c[3], c[4]) end
        if QCB.UpdateWindowArt then QCB.UpdateWindowArt() end
    end
    Scan(true)
    -- rows made later (pooled buttons in the main window)
    if type(QCB.Refresh) == "function" then
        hooksecurefunc(QCB, "Refresh", function()
            local f = QCB.frame
            if f and f:IsShown() then Scan(true) end
        end)
    end
    -- windows built on first use (tracker, targets, menus, share, welcome)
    if C_Timer and C_Timer.NewTicker then C_Timer.NewTicker(1, function() Scan(false) end) end
    if S.OnLooksChanged then
        S.OnLooksChanged(function()
            for frame in pairs(flat) do Paint(frame) end
            local r, g, b = Accent()
            for _, line in ipairs(accentLines) do line:SetColorTexture(r, g, b) end
        end)
    end
end

-- (only a key of the game's table: assigning StaticPopupDialogs itself would taint every popup)
StaticPopupDialogs["QUESTWEAVER_RELOAD_LOOK"] = {
    text = "Questweaver's new look shows after a reload. Reload now?",
    button1 = "Reload",
    button2 = "Later",
    OnAccept = function() ReloadUI() end,
    timeout = 0, whileDead = true, hideOnEscape = true,
}

-- The setting (Options > AddOns > Questweaver > Look)
-- Registered with EllesmereUI only with its look (the default while it is loaded): with Forever this file
-- does nothing at all (registering at load ran EllesmereUI's code inside ours, and Blizzard's
-- action bars and character frame then blamed Questweaver for taint: BugSack's "Fatality").
local registered = false
local function Register()
    if registered or not Skin.Available() then return end
    registered = true
    -- EllesmereUI calls this at login, or right away once logged in (only if the player kept
    -- Questweaver on in its list of addon skins)
    EllesmereUI.RegisterSkin(ADDON, function(facade)
        S = facade
        Apply()
    end)
end

function Skin.SetLook(v)
    if not QCB.db then return end
    QCB.db.look = (v == "eui" or v == "dark") and v or "forever"
    if applied == v then
        if StaticPopup_Hide then StaticPopup_Hide("QUESTWEAVER_RELOAD_LOOK") end
    elseif not applied then
        if v ~= "forever" then
            Register()
            Apply()
        end
    elseif StaticPopup_Show then
        StaticPopup_Show("QUESTWEAVER_RELOAD_LOOK")
    end
end

-- The saved setting is known once our saved variables load
local loader = CreateFrame("Frame")
loader:RegisterEvent("ADDON_LOADED")
loader:SetScript("OnEvent", function(self, _, name)
    if name ~= ADDON then return end
    self:UnregisterEvent("ADDON_LOADED")
    if Skin.Look() ~= "forever" then Register() end
end)
