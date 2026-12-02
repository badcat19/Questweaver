-- Questweaver - RestedXP guide check + mob warnings
--
-- 1) Looks at the next N steps of the active RestedXP guide. Any "complete" or "turn in" step
--    for a quest you neither have nor have finished - and that the guide won't have you pick up
--    first - is reported as missing, with where to get it.
-- 2) When you target (or mouse over) a mob that is an objective for a quest you don't have,
--    it warns you: loudly for RestedXP guide quests, quietly for other available quests in the zone.

local ADDON, ns = ...
local QCB = ns.QCB
local ST = QCB.ST

local Guide = {}
QCB.Guide = Guide

local missing, missingSet, guideQuests = {}, {}, {}
local alerted = {}       -- [questId] = true once we've announced it as newly missing
local warnedMob = {}     -- [questId] = GetTime() of last mob warning
local zoneMobs, zoneMobsFor -- npcId -> {questIds} for available quests in the current zone

local function RXP()
    local r = _G.RXP
    if type(r) == "table" and type(r.currentGuide) == "table" and type(r.currentGuide.steps) == "table"
        and type(r.GetGuideProgress) == "function" then
        return r
    end
    return nil
end

-- (only while you level with RestedXP's guides: with the journey, the check stays quiet)
function Guide.Available()
    return QCB.db and QCB.db.guideCheck and RXP() ~= nil and (not QCB.UseRXP or QCB.UseRXP())
end

function Guide.IsGuideQuest(id) return guideQuests[id] == true end
function Guide.HasGuide() return RXP() ~= nil end
function Guide.GuideName()
    local rxp = RXP()
    -- currentGuide.name, not currentGuideName: RXP overwrites the latter while parsing other guides
    return rxp and (rxp.currentGuide.name or rxp.currentGuideName) or "No guide"
end

function Guide.OpenPlan()
    if not QCB.EnsureIndex() then return end
    QCB.db.lastZone = "guide"
    QCB.frame:Show()
    QCB.Refresh(true)
end
function Guide.MissingCount() return #missing end

function Guide.MissingByZone()
    local out = {}
    for _, m in ipairs(missing) do
        local q = QCB.quests and QCB.quests[m.id]
        if q and q.zone then out[q.zone] = (out[q.zone] or 0) + 1 end
    end
    return out
end

----------------------------------------------------------------------------------------------
-- Scan the guide
----------------------------------------------------------------------------------------------

local function Scan()
    wipe(missing); wipe(missingSet); wipe(guideQuests)
    local rxp = RXP()
    if not rxp or not Guide.Available() then return end
    local steps = rxp.currentGuide.steps
    local ok, current = pcall(rxp.GetGuideProgress)
    if not ok or type(current) ~= "number" then current = 1 end
    local last = math.min(#steps, current + (QCB.db.guideLookahead or 30))

    -- Where does the guide (still) tell you to accept each quest?
    local acceptAt = {}
    for i = current, last do
        local step = steps[i]
        if type(step) == "table" and type(step.elements) == "table" then
            for _, e in ipairs(step.elements) do
                if e.tag == "accept" and type(e.questId) == "number" and not acceptAt[e.questId] then
                    acceptAt[e.questId] = i
                end
            end
        end
    end

    for i = current, last do
        local step = steps[i]
        if type(step) == "table" and type(step.elements) == "table" and not step.completed then
            for _, e in ipairs(step.elements) do
                local id = e.questId
                if type(id) == "number" and (e.tag == "complete" or e.tag == "turnin") then
                    guideQuests[id] = true
                    local pickedUpFirst = acceptAt[id] and acceptAt[id] <= i
                    if not e.completed and not e.skipIfMissing and not missingSet[id] and not pickedUpFirst
                        and not QCB.IsCompleted(id) and not QCB.IsOnQuest(id) and not QCB.InstantQuest(id) then
                        missingSet[id] = true
                        table.insert(missing, { id = id, step = i, tag = e.tag, stepsAway = i - current })
                    end
                end
            end
        end
    end
end

----------------------------------------------------------------------------------------------
-- Panel
----------------------------------------------------------------------------------------------

----------------------------------------------------------------------------------------------
-- Full guide plan: walk every step of the loaded guide in order and work out, for each quest,
-- whether you will actually be able to do it - taking into account what you've already done
-- and what this guide will have you turn in before that step.
----------------------------------------------------------------------------------------------

local function PrereqsSatisfied(id, isDone)
    local q = QCB.quests and QCB.quests[id]
    if not q then return true, nil end -- unknown to our index: assume fine
    local unmet = {}
    if q.preGroup then
        for _, p in ipairs(q.preGroup) do
            if not isDone(p) then table.insert(unmet, p) end
        end
    end
    if q.preSingle then
        local any = false
        for _, p in ipairs(q.preSingle) do
            if isDone(p) then any = true; break end
        end
        if not any then
            for _, p in ipairs(q.preSingle) do table.insert(unmet, p) end
            unmet.single = true
        end
    end
    return #unmet == 0, unmet
end

local function AlternativeDone(id)
    local q = QCB.quests and QCB.quests[id]
    if not q or not q.exclusive then return nil end
    for _, other in ipairs(q.exclusive) do
        if QCB.IsCompleted(other) or QCB.IsOnQuest(other) then return other end
    end
    return nil
end

-- Returns nil if no guide, else a plan table:
-- { name, current, total, skip = {...}, pickup = {...}, okCount, doneCount }
-- each item: { id, steps = {i,...}, firstStep, passed = bool, unmet = {ids}, alt = id, unlock = {ids} }
function Guide.Analyze()
    local rxp = RXP()
    if not rxp then return nil end
    local steps = rxp.currentGuide.steps
    local ok, current = pcall(rxp.GetGuideProgress)
    if not ok or type(current) ~= "number" then current = 1 end

    local guideTurnIn = {}  -- quests this guide will have you hand in (and that you can actually do)
    local willHave = {}     -- quests you'll have in your log when the guide asks for them
    local items, order = {}, {}
    local function isDone(id) return QCB.IsCompleted(id) or guideTurnIn[id] end

    -- Quests this guide gives you anywhere (a collect step may come before the accept)
    local acceptedHere = {}
    for _, step in ipairs(steps) do
        if type(step) == "table" and type(step.elements) == "table" then
            for _, e in ipairs(step.elements) do
                if e.tag == "accept" and type(e.questId) == "number" then acceptedHere[e.questId] = true end
            end
        end
    end
    if QCB.Items and QCB.Items.ReadAhead then QCB.Items.ReadAhead() end

    -- "collect X" steps: the quest they're for, when you won't have it. Usually the step names
    -- the quest; otherwise our data says which quest needs the item (only if just one does).
    -- nil when it's fine: you have it, did it, or this or a later guide gives it to you.
    local function CollectProblem(e)
        if type(e.id) ~= "number" then return nil end
        local qid = type(e.questId) == "number" and e.questId or nil
        if not qid and QCB.Items and QCB.Items.QuestsForItem then
            for _, link in ipairs(QCB.Items.QuestsForItem(e.id) or {}) do
                if link.role == "objective" and QCB.quests and QCB.quests[link.id] and not QCB.IsCompleted(link.id) then
                    if qid then return nil end -- more than one quest wants it: can't tell
                    qid = link.id
                end
            end
        end
        if not qid then return nil end
        if QCB.IsCompleted(qid) or QCB.IsOnQuest(qid) or willHave[qid] or acceptedHere[qid] then return nil end
        if QCB.quests and QCB.Status(qid) == ST.SKIPPED then return nil end
        local laterGuide, known = nil, false
        if QCB.Items and QCB.Items.AcceptedAhead then laterGuide, known = QCB.Items.AcceptedAhead(qid) end
        if laterGuide or not known then return nil end -- a later guide gives it (or we don't know yet)
        return qid
    end

    for i, step in ipairs(steps) do
        if type(step) == "table" and type(step.elements) == "table" then
            for _, e in ipairs(step.elements) do
                local id, tag = e.questId, e.tag
                local collectItem
                if tag == "collect" and not e.skipIfMissing then
                    id = CollectProblem(e)
                    collectItem = id and e.id
                end
                if type(id) == "number" and (tag == "accept" or tag == "complete" or tag == "turnin" or collectItem) and not e.skipIfMissing then
                    local rec = items[id]
                    if not rec then
                        rec = { id = id, steps = {}, firstStep = i }
                        items[id] = rec
                        table.insert(order, rec)
                    end
                    if rec.steps[#rec.steps] ~= i then table.insert(rec.steps, i) end
                    rec.tags = rec.tags or {}
                    rec.tags[tag] = true -- what the zone guide itself does with this quest
                    if collectItem and not rec.collectItem then rec.collectItem, rec.collectStep = collectItem, i end

                    if not rec.state then
                        if QCB.IsCompleted(id) then
                            rec.state = "done"
                        elseif QCB.IsOnQuest(id) then
                            rec.state = "ok"; willHave[id] = true
                        elseif QCB.quests and QCB.Status(id) == ST.SKIPPED then
                            rec.state = "done" -- you're already past it (later quest / alternative done)
                        else
                            local alt = AlternativeDone(id)
                            if alt then
                                rec.state = "skip"; rec.alt = alt
                            else
                                local met, unmet = PrereqsSatisfied(id, isDone)
                                local blockedNow = QCB.quests and QCB.Status(id) == ST.LOCKED and QCB.blockReason[id]
                                if not met then
                                    rec.state = "skip"; rec.unmet = unmet
                                elseif blockedNow then
                                    -- Prerequisites fine, but something else says no (reputation, profession, ...)
                                    rec.state = "skip"; rec.blocked = blockedNow; rec.blocker = id
                                elseif tag == "accept" or QCB.InstantQuest(id) then
                                    -- (instant: taken and handed in on the spot at the same NPC)
                                    rec.state = "ok"; willHave[id] = true
                                else
                                    -- The guide wants you to finish a quest it never gave you in this part
                                    rec.state = "pickup"; willHave[id] = true
                                end
                            end
                        end
                    end
                    if tag == "turnin" and willHave[id] and rec.state ~= "skip" then
                        guideTurnIn[id] = true
                    end
                end
            end
        end
    end

    local plan = { name = rxp.currentGuide.name or rxp.currentGuideName or "current guide",
                   current = current, total = #steps, skip = {}, pickup = {}, okCount = 0, doneCount = 0,
                   guideTags = {}, guideFirstStep = {} }
    for id, rec in pairs(items) do plan.guideTags[id], plan.guideFirstStep[id] = rec.tags, rec.firstStep end
    for _, rec in ipairs(order) do
        rec.passed = rec.steps[#rec.steps] < current
        if rec.state == "skip" then
            if rec.unmet then
                rec.unlock = QCB.UnlockPath(rec.id)
                if not rec.unlock then
                    -- Explain why: something in the chain isn't offered to you (rep, profession, ...)
                    rec.blocker, rec.blocked = QCB.FindBlocker(rec.id)
                end
            end
            table.insert(plan.skip, rec)
        elseif rec.state == "pickup" then
            table.insert(plan.pickup, rec)
        elseif rec.state == "done" then
            plan.doneCount = plan.doneCount + 1
        else
            plan.okCount = plan.okCount + 1
        end
    end
    return plan
end

local PANEL_W, ROW_H, MAX_ROWS = 420, 34, 8
local panel = CreateFrame("Frame", "QuestweaverGuidePanel", UIParent, "BasicFrameTemplateWithInset")
panel:SetSize(PANEL_W, 120)
panel:SetPoint("TOPRIGHT", -260, -180)
-- Above the Questweaver window (HIGH), which opens it; otherwise it would appear behind it
panel:SetFrameStrata("DIALOG")
panel:SetToplevel(true)
panel:SetMovable(true)
panel:EnableMouse(true)
panel:RegisterForDrag("LeftButton")
panel:SetScript("OnDragStart", panel.StartMoving)
panel:SetScript("OnDragStop", function(self)
    self:StopMovingOrSizing()
    local point, _, relPoint, x, y = self:GetPoint()
    QCB.db.guidePanelPos = { point, relPoint, x, y }
end)
panel:SetClampedToScreen(true)
panel:Hide()

panel.title = panel:CreateFontString(nil, "OVERLAY", "GameFontHighlight")
panel.title:SetPoint("TOP", 0, -5)
panel.title:SetText("|T" .. QCB.ICON .. ":14|t  |cffe6b84cQuestweaver|r - RestedXP check")

panel.header = panel:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
panel.header:SetPoint("TOPLEFT", 14, -32)
panel.header:SetPoint("RIGHT", -14, 0)
panel.header:SetJustifyH("LEFT")

panel.footer = panel:CreateFontString(nil, "OVERLAY", "GameFontDisableSmall")
panel.footer:SetPoint("BOTTOMLEFT", 14, 34)
panel.footer:SetPoint("RIGHT", -14, 0)
panel.footer:SetJustifyH("LEFT")

panel.planBtn = CreateFrame("Button", nil, panel, "UIPanelButtonTemplate")
panel.planBtn:SetSize(92, 22)
panel.planBtn:SetPoint("BOTTOMRIGHT", -10, 8)
panel.planBtn:SetText("Full plan")
panel.planBtn:SetScript("OnClick", function() Guide.OpenPlan() end)

panel.catchBtn = CreateFrame("Button", nil, panel, "UIPanelButtonTemplate")
panel.catchBtn:SetSize(PANEL_W - 124, 22)
panel.catchBtn:SetPoint("BOTTOMLEFT", 10, 8)
panel.catchBtn:SetScript("OnClick", function(self)
    if self.mode == "return" then
        QCB.Catchup.Return()
    else
        QCB.Catchup.Load()
    end
    C_Timer.After(0.5, function() Guide.Update(true) end)
end)
panel.catchBtn:SetScript("OnEnter", function(self)
    GameTooltip:SetOwner(self, "ANCHOR_TOP")
    if self.mode == "return" then
        GameTooltip:AddLine("Leave the catch-up guide and go back to your zone guide now.", 1, 1, 1, true)
    else
        GameTooltip:AddLine("Load catch-up guide", 1, 0.82, 0)
        GameTooltip:AddLine("Loads a RestedXP guide with the earlier quests you're missing, then takes you back to this guide.", 1, 1, 1, true)
    end
    GameTooltip:Show()
end)
panel.catchBtn:SetScript("OnLeave", function() GameTooltip:Hide() end)

panel.rows = {}
local function GetRow(i)
    local r = panel.rows[i]
    if r then return r end
    r = CreateFrame("Button", nil, panel)
    r:SetSize(PANEL_W - 24, ROW_H - 2)
    r:SetPoint("TOPLEFT", 12, -60 - (i - 1) * ROW_H)
    r:SetHighlightTexture("Interface\\QuestFrame\\UI-QuestTitleHighlight", "ADD")
    r.bg = r:CreateTexture(nil, "BACKGROUND")
    r.bg:SetAllPoints()
    r.bg:SetColorTexture(0.6, 0.1, 0.1, 0.18)
    r.icon = r:CreateTexture(nil, "ARTWORK")
    r.icon:SetSize(18, 18)
    r.icon:SetPoint("LEFT", 4, 0)
    r.name = r:CreateFontString(nil, "OVERLAY", "GameFontNormal")
    r.name:SetPoint("TOPLEFT", 28, -3)
    r.name:SetPoint("RIGHT", -110, 0)
    r.name:SetJustifyH("LEFT")
    r.name:SetWordWrap(false)
    r.sub = r:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    r.sub:SetPoint("BOTTOMLEFT", 28, 3)
    r.sub:SetPoint("RIGHT", -110, 0)
    r.sub:SetJustifyH("LEFT")
    r.sub:SetWordWrap(false)
    r.map = CreateFrame("Button", nil, r, "UIPanelButtonTemplate")
    r.map:SetSize(48, 20)
    r.map:SetPoint("RIGHT", -2, 0)
    r.map:SetText("Map")
    r.map:SetScript("OnClick", function(self) QCB.ShowOnMap(self.questOverride or self:GetParent().questId) end)
    r.chain = CreateFrame("Button", nil, r, "UIPanelButtonTemplate")
    r.chain:SetSize(54, 20)
    r.chain:SetPoint("RIGHT", r.map, "LEFT", -2, 0)
    r.chain:SetText("Chain")
    r.chain:SetScript("OnClick", function(self) QCB.FocusQuest(self:GetParent().questId) end)
    r:SetScript("OnEnter", function(self) QCB.ShowQuestTooltip(self, self.questId) end)
    r:SetScript("OnLeave", function() GameTooltip:Hide() end)
    r:SetScript("OnClick", function(self) if IsShiftKeyDown() then QCB.ShowWowhead(self.questId) end end)
    panel.rows[i] = r
    return r
end

-- Rows for the popup: everything in the loaded guide (still ahead of you) that you can't do or
-- never picked up.
local function PlanItems(plan)
    local items = {}
    for _, rec in ipairs(plan.skip) do
        if not rec.passed then table.insert(items, { rec = rec, kind = "skip" }) end
    end
    for _, rec in ipairs(plan.pickup) do
        if not rec.passed then table.insert(items, { rec = rec, kind = "pickup" }) end
    end
    return items
end

local function RefreshPanel()
    for _, r in ipairs(panel.rows) do r:Hide() end
    local rxp = RXP()
    local items, plan = {}, nil
    panel.catchBtn:Hide()

    if not rxp then
        panel.header:SetText("RestedXP guide not loaded, or no guide is active.")
    elseif not QCB.db.guideCheck then
        panel.header:SetText("The guide check is off. Type /qw guide on to turn it on.")
    elseif QCB.ZoneGuide and QCB.ZoneGuide.IsZoneGuide() then
        local nextName = rxp.currentGuide.next and ((rxp.currentGuide.next):match("\\(.+)$") or rxp.currentGuide.next)
        panel.header:SetText(("|cff40ff40Questweaver zone guide loaded:|r %s.%s"):format(tostring(rxp.currentGuide.name),
            nextName and (" When you finish it, RestedXP takes you back to |cffffd100" .. nextName .. "|r.") or ""))
        if nextName then
            panel.catchBtn.mode = "return"
            panel.catchBtn:SetText("Back to " .. nextName)
            panel.catchBtn:Show()
        end
    elseif QCB.Catchup and QCB.Catchup.IsCatchupGuide() then
        local nextName = (rxp.currentGuide.next or ""):match("\\(.+)$") or rxp.currentGuide.next or "your zone guide"
        panel.header:SetText(("|cff40ff40Catch-up guide loaded.|r When you finish it, RestedXP takes you back to |cffffd100%s|r where you left off.")
            :format(nextName))
        panel.catchBtn.mode = "return"
        panel.catchBtn:SetText("Back to zone guide now")
        panel.catchBtn:Show()
    elseif QCB.quests then
        plan = Guide.Analyze()
        if plan then
            items = PlanItems(plan)
            if #items == 0 then
                panel.header:SetText(("|cff40ff40You can do every quest in %s.|r"):format(plan.name))
            else
                local skipN, pickN = 0, 0
                for _, it in ipairs(items) do
                    if it.kind == "skip" then skipN = skipN + 1 else pickN = pickN + 1 end
                end
                panel.header:SetText(("|cffffd100%s|r:  |cffff5050%d you can't do yet|r,  |cffff9933%d you never picked up|r")
                    :format(plan.name, skipN, pickN))
                local questsIn, excluded = QCB.Catchup.Preview(plan)
                if questsIn > 0 then
                    panel.catchBtn.mode = "load"
                    panel.catchBtn:SetText(("Load catch-up guide (%d quest%s)"):format(questsIn, questsIn == 1 and "" or "s"))
                    panel.catchBtn:Show()
                end
                panel.excluded = excluded
            end
        end
    else
        panel.header:SetText("Building the quest index...")
    end

    local shown = math.min(#items, MAX_ROWS)
    for i = 1, shown do
        local it, rec = items[i], items[i].rec
        local r = GetRow(i)
        r.questId = rec.id
        local look = QCB.Diagram.LOOK
        local stepsText = (rec.firstStep <= plan.current) and "now" or ("step %d"):format(rec.firstStep)
        r.name:SetText(("%s  |cff808080(%s)|r"):format(QCB.QuestName(rec.id), stepsText))
        local mapQuest
        if it.kind == "skip" then
            r.bg:SetColorTexture(0.6, 0.1, 0.1, 0.18)
            r.icon:SetTexture(look[ST.LOCKED].icon)
            if rec.alt then
                r.sub:SetText("|cff40ff40You did the alternative quest - skip it.|r")
            elseif rec.unlock and #rec.unlock > 1 then
                mapQuest = rec.unlock[1]
                local tags = plan.guideTags and plan.guideTags[mapQuest]
                if #rec.unlock == 2 and tags and tags.accept and not tags.turnin then
                    -- the guide gives you the earlier quest itself, but too late: no catch-up needed,
                    -- just finish that quest first
                    r.sub:SetText(("Turn in %s first. Your guide picks it up at step %d.")
                        :format(QCB.QuestName(mapQuest), plan.guideFirstStep[mapQuest] or 0))
                else
                    r.sub:SetText(("Needs %d earlier quest%s. Starts with: %s")
                        :format(#rec.unlock - 1, #rec.unlock == 2 and "" or "s", QCB.QuestName(mapQuest)))
                end
            else
                if rec.blocked then
                    local who = (rec.blocker and rec.blocker ~= rec.id) and (QCB.QuestName(rec.blocker) .. ": ") or ""
                    r.sub:SetText(("|cff808080Not offered to you - %s%s. Skip it.|r"):format(who, rec.blocked))
                else
                    r.sub:SetText("|cff808080Can't be unlocked from here - skip it.|r")
                end
            end
        else
            r.bg:SetColorTexture(0.6, 0.35, 0.05, 0.18)
            r.icon:SetTexture(look[ST.AVAILABLE].icon)
            mapQuest = rec.id
            if rec.collectItem then
                local item = QCB.get(QCB.DB.Item, "name", rec.collectItem) or "an item"
                r.sub:SetText(("Step %d collects %s for it. From: %s")
                    :format(rec.collectStep or 0, item, QCB.StarterText(rec.id)))
            else
                r.sub:SetText("Never picked up. From: " .. QCB.StarterText(rec.id))
            end
        end
        r.map.questOverride = mapQuest
        local info = mapQuest and QCB.StarterInfo(mapQuest)
        r.map:SetShown(info ~= nil and info.mapZone ~= nil and info.mapX ~= nil and info.mapX >= 0)
        r.chain:SetShown(QCB.quests ~= nil and QCB.quests[rec.id] ~= nil and QCB.quests[rec.id].chain ~= nil)
        r:Show()
    end

    local extra = #items - shown
    local foot = (extra > 0 and ("+%d more (Full plan).  "):format(extra) or "")
    if panel.catchBtn:IsShown() and panel.catchBtn.mode == "load" and (panel.excluded or 0) > 0 then
        foot = foot .. ("%d can't be included (dungeon quests).  "):format(panel.excluded)
    end
    foot = foot .. "Reopen it from the RestedXP button in the Questweaver window."
    panel.footer:SetText(foot)
    panel:SetHeight(60 + shown * ROW_H + 58)
end
Guide.RefreshPanel = RefreshPanel

----------------------------------------------------------------------------------------------
-- How many quests in the loaded guide need attention. Shown only inside Questweaver's own
-- window (the RestedXP button) and the minimap button tooltip - never as something on screen.
----------------------------------------------------------------------------------------------

local pendingCount = 0
local function CurrentGuideKey()
    local rxp = RXP()
    return rxp and tostring(rxp.currentGuide.key or rxp.currentGuide.name) or nil
end

function Guide.PendingCount() return pendingCount end

-- Recount what the RestedXP check would list (cheap enough to run on step / quest changes)
local function RecountPending()
    pendingCount = 0
    if not (QCB.quests and QCB.db.guideCheck and RXP()) then return end
    if QCB.Catchup and QCB.Catchup.IsCatchupGuide() then return end
    local ok, plan = pcall(Guide.Analyze)
    if ok and plan then pendingCount = #PlanItems(plan) end
end

local function UpdateButton()
    if QCB.UpdateGuideButton then QCB.UpdateGuideButton(pendingCount, Guide.Available()) end
end

table.insert(UISpecialFrames, "QuestweaverGuidePanel") -- Esc closes it

function Guide.TogglePanel()
    if panel:IsShown() then panel:Hide() return end
    QCB.EnsureIndex()
    Guide.Update(true)
    panel:Show()
    panel:Raise()
    RefreshPanel()
end

----------------------------------------------------------------------------------------------
-- Update loop
----------------------------------------------------------------------------------------------

local lastKey
local ready = false -- set a few seconds after login, so we don't shout during loading
function Guide.Update(force)
    if not ready and not force then return end
    Scan()
    local key = {}
    for _, m in ipairs(missing) do table.insert(key, m.id) end
    key = table.concat(key, ",")

    -- Announce quests that just became "missing"
    local fresh = {}
    for _, m in ipairs(missing) do
        if not alerted[m.id] then
            alerted[m.id] = true
            table.insert(fresh, m)
        end
    end
    if #fresh > 0 and not force then
        for _, m in ipairs(fresh) do
            QCB.Notify(("|cffff5050Missing for your guide:|r |cffffd100%s|r - pick up from %s")
                :format(QCB.QuestName(m.id), QCB.StarterText(m.id)))
        end
        QCB.AlertSound()
    end

    lastKey = key
    if ready or force then RecountPending() end
    UpdateButton()
    if panel:IsShown() then RefreshPanel() end
end

----------------------------------------------------------------------------------------------
-- Mob warnings (target + mouseover tooltip)
----------------------------------------------------------------------------------------------

local lastUiMap
local function BuildZoneMobs()
    local uiMap = C_Map and C_Map.GetBestMapForUnit and C_Map.GetBestMapForUnit("player")
    if uiMap == lastUiMap and zoneMobs then return end
    lastUiMap = uiMap
    local zone = QCB.PlayerZone()
    if zoneMobsFor == zone and zoneMobs then return end
    zoneMobsFor, zoneMobs = zone, {}
    local z = zone and QCB.zoneById and QCB.zoneById[zone]
    if not z then return end
    local function add(id)
        local q = QCB.quests[id]
        if q and q.zone == zone and not q.repeatable then
            local npcs = QCB.QuestTargets(id)
            for npcId in pairs(npcs) do
                zoneMobs[npcId] = zoneMobs[npcId] or {}
                table.insert(zoneMobs[npcId], id)
            end
        end
    end
    for _, chain in ipairs(z.chains) do
        for _, id in ipairs(chain.quests) do add(id) end
    end
    for _, id in ipairs(z.singles) do add(id) end
end

local function NpcIdFromUnit(unit) return QCB.NpcIdOf(unit) end

-- Returns list of { id, reason, guide = bool } for quests this mob is needed for but you don't have
local function MissingQuestsForNpc(npcId)
    local out = {}
    if not npcId then return out end
    for _, m in ipairs(missing) do
        local npcs = QCB.QuestTargets(m.id)
        if npcs[npcId] then table.insert(out, { id = m.id, reason = npcs[npcId], guide = true }) end
    end
    if QCB.quests then
        BuildZoneMobs()
        for _, id in ipairs(zoneMobs and zoneMobs[npcId] or {}) do
            if not missingSet[id] and QCB.Status(id) == ST.AVAILABLE then
                local npcs = QCB.QuestTargets(id)
                table.insert(out, { id = id, reason = npcs[npcId], guide = false })
            end
        end
    end
    return out
end

local function ReasonText(reason)
    if reason and reason:find("^drops ") then return "this mob " .. reason end
    return "you need to kill this mob"
end

local function OnTargetChanged()
    local db = QCB.db
    if not (db.targetWarning or db.zoneTips) then return end
    local list = MissingQuestsForNpc(NpcIdFromUnit("target"))
    local now = GetTime()
    for _, m in ipairs(list) do
        if not warnedMob[m.id] or now - warnedMob[m.id] > 120 then
            local name = QCB.QuestName(m.id)
            if m.guide and db.targetWarning then
                warnedMob[m.id] = now
                local msg = ("You don't have |cffffd100%s|r - %s for it!"):format(name, ReasonText(m.reason))
                if RaidNotice_AddMessage and RaidWarningFrame then
                    RaidNotice_AddMessage(RaidWarningFrame, msg, ChatTypeInfo and ChatTypeInfo["RAID_WARNING"] or { r = 1, g = 0.3, b = 0.1 })
                end
                QCB.AlertSound()
                QCB.Notify(msg .. " Pick it up from " .. QCB.StarterText(m.id) .. ".")
                return
            elseif not m.guide and db.zoneTips then
                warnedMob[m.id] = now
                QCB.Print(("Tip: |cffffd100%s|r is available and %s. Pick it up from %s.")
                    :format(name, ReasonText(m.reason), QCB.StarterText(m.id)))
                return
            end
        end
    end
end

local function AddTooltipLines(tooltip, unit)
    if not QCB.db or not QCB.db.tooltipLines then return end
    local list = MissingQuestsForNpc(NpcIdFromUnit(unit or "mouseover"))
    for i, m in ipairs(list) do
        if i > 3 then break end
        local color = m.guide and "|cffff5050" or "|cffffb050"
        tooltip:AddLine(("%sMissing quest:|r %s%s"):format(color, QCB.QuestName(m.id), m.guide and " (guide)" or ""), 1, 1, 1)
    end
    if #list > 0 then tooltip:Show() end
end

----------------------------------------------------------------------------------------------
-- Init
----------------------------------------------------------------------------------------------

function Guide.Init()
    local pos = QCB.db.guidePanelPos
    if pos then
        panel:ClearAllPoints()
        panel:SetPoint(pos[1], UIParent, pos[2], pos[3], pos[4])
    end

    local ev = CreateFrame("Frame")
    ev:RegisterEvent("PLAYER_TARGET_CHANGED")
    ev:RegisterEvent("ZONE_CHANGED_NEW_AREA")
    ev:SetScript("OnEvent", function(_, event)
        if event == "PLAYER_TARGET_CHANGED" then
            OnTargetChanged()
        else
            zoneMobsFor, lastUiMap = nil, nil
        end
    end)

    if TooltipDataProcessor and Enum and Enum.TooltipDataType and Enum.TooltipDataType.Unit then
        TooltipDataProcessor.AddTooltipPostCall(Enum.TooltipDataType.Unit, function(tooltip)
            if tooltip == GameTooltip then
                local _, unit = tooltip:GetUnit()
                AddTooltipLines(tooltip, unit)
            end
        end)
    elseif GameTooltip:HasScript("OnTooltipSetUnit") then
        GameTooltip:HookScript("OnTooltipSetUnit", function(tooltip)
            local _, unit = tooltip:GetUnit()
            AddTooltipLines(tooltip, unit)
        end)
    end

    -- Build the quest index a few seconds after login so mob warnings work, then poll the guide.
    C_Timer.After(6, function()
        QCB.EnsureIndex()
        Guide.Update(true)
        ready = true
        RecountPending()
        UpdateButton()
    end)

    -- Watch the guide that is actually loaded. (Not rxp.currentGuideName: RestedXP rewrites that
    -- while it reads other guides in the background, which caused announcements for guides you
    -- never opened.)
    local lastStep, lastGuide, seenGuide, wasCatchup
    C_Timer.NewTicker(2, function()
        local rxp = RXP()
        if not rxp then return end
        local ok, step = pcall(rxp.GetGuideProgress)
        local guideKey = CurrentGuideKey()
        if (ok and step ~= lastStep) or guideKey ~= lastGuide then
            lastStep, lastGuide = ok and step or nil, guideKey
            Guide.Update()
        end
        if not (ready and QCB.quests and guideKey) then return end
        if seenGuide == nil then
            seenGuide = guideKey -- the guide you logged in with: no popup at login
            wasCatchup = QCB.Catchup and QCB.Catchup.IsCatchupGuide()
            return
        end
        if guideKey == seenGuide then return end
        -- A different guide was loaded (you picked one, or RestedXP moved on to the next):
        -- open the RestedXP check if that guide has quests you can't do. This is the only time
        -- Questweaver opens anything by itself - never at login, no icons left on screen.
        seenGuide = guideKey
        local isCatchup = QCB.Catchup and QCB.Catchup.IsCatchupGuide()
        local backFromCatchup = wasCatchup
        wasCatchup = isCatchup
        if not QCB.db.guideCheck or isCatchup then return end
        RecountPending()
        UpdateButton()
        -- coming back from a catch-up guide: you just dealt with this list, don't pop it again
        -- (only while you level with RestedXP's guides; with the journey it stays quiet)
        if pendingCount > 0 and not backFromCatchup and (not QCB.UseRXP or QCB.UseRXP()) then
            QCB.Notify(("|cffffd100%s|r: %d quest(s) you can't do yet or never picked up.")
                :format(Guide.GuideName(), pendingCount))
            QCB.AlertSound()
            if QCB.db.popupOnGuideLoad and not panel:IsShown() then
                panel:Show()
                panel:Raise()
                RefreshPanel()
            end
        end
    end)
end
