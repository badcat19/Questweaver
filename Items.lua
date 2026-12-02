-- Questweaver - "Do I still need this item?"
--
-- For an item in your bags it works out which quests use it (quest objective, item that starts
-- a quest, item the quest needs you to carry), whether you have done those quests, and which
-- RestedXP guides still use it: the rest of your current guide plus the guides that follow it
-- (#next), read ahead even if RestedXP hasn't opened them yet. That is what makes it work when
-- you skipped whole zones.

local ADDON, ns = ...
local QCB = ns.QCB
local ST = QCB.ST
local get = QCB.get

local Items = {}
QCB.Items = Items

local MAX_GUIDES = 60

local function RXP()
    local r = _G.RXP
    if type(r) == "table" and type(r.currentGuide) == "table" and type(r.GetGuideTable) == "function" then
        return r
    end
    return nil
end

local function AddName(map, id, name)
    local list = map[id]
    if not list then list = {}; map[id] = list end
    for _, n in ipairs(list) do if n == name then return end end
    table.insert(list, name)
end

----------------------------------------------------------------------------------------------
-- Item -> quests (from our own quest data)
----------------------------------------------------------------------------------------------

local itemQuests -- [itemId] = { { id = questId, role = "objective" | "starts" | "required" | "delivers" } }

local function BuildItemIndex()
    if itemQuests then return true end
    if not QCB.quests and not (QCB.EnsureIndex and QCB.EnsureIndex()) then return false end
    local Q = ns.DB and ns.DB.Quest
    if not Q then return false end
    itemQuests = {}
    local function add(itemId, qid, role)
        if type(itemId) ~= "number" or itemId <= 0 then return end
        local list = itemQuests[itemId]
        if not list then list = {}; itemQuests[itemId] = list end
        for _, e in ipairs(list) do if e.id == qid then return end end
        table.insert(list, { id = qid, role = role })
    end
    for qid in pairs(QCB.quests) do
        local obj = get(Q, "objectives", qid)
        if type(obj) == "table" and type(obj[3]) == "table" then
            for _, it in ipairs(obj[3]) do
                if type(it) == "table" then add(it[1], qid, "objective") end
            end
        end
        local starts = get(Q, "startedBy", qid)
        if type(starts) == "table" and type(starts[3]) == "table" then
            for _, itemId in ipairs(starts[3]) do add(itemId, qid, "starts") end
        end
        local req = get(Q, "requiredSourceItems", qid)
        if type(req) == "table" then
            for _, itemId in ipairs(req) do add(itemId, qid, "required") end
        end
        -- The item the quest is about, e.g. "Bring the Tablet of Markri to Andron Gant"
        local src = get(Q, "sourceItemId", qid)
        if type(src) == "number" then add(src, qid, "delivers") end
    end
    return true
end

function Items.QuestsForItem(itemId)
    if not BuildItemIndex() then return nil end
    return itemQuests[itemId]
end

----------------------------------------------------------------------------------------------
-- Upcoming RestedXP guides
----------------------------------------------------------------------------------------------

-- Record which quests and items a guide's steps use. For the current guide only the steps
-- you haven't done yet count.
local function Record(into, name, steps, fromStep, isCurrent)
    for i = fromStep, #steps do
        local step = steps[i]
        if type(step) == "table" and type(step.elements) == "table" and not (isCurrent and step.completed) then
            for _, e in ipairs(step.elements) do
                if type(e) == "table" and not (isCurrent and e.completed) then
                    local tag = e.tag
                    if type(e.questId) == "number" and (tag == "accept" or tag == "complete"
                        or tag == "turnin" or tag == "collect") then
                        AddName(into.quests, e.questId, name)
                        if tag == "accept" and into.accepts and not into.accepts[e.questId] then
                            into.accepts[e.questId] = name
                        end
                    end
                    if tag == "collect" and type(e.id) == "number" then
                        AddName(into.items, e.id, name)
                    end
                    if type(e.activeItems) == "table" then
                        for itemId in pairs(e.activeItems) do
                            if type(itemId) == "number" then AddName(into.items, itemId, name) end
                        end
                    end
                end
            end
        end
    end
end

-- The guide RestedXP goes to after this one (same rules as RestedXP's own #next)
local function ResolveNext(rxp, guide)
    local nxt = guide.next
    if type(nxt) ~= "string" or nxt == "" then return nil end
    local group = guide.group or ""
    local fallback
    for part in nxt:gmatch("[^;]+") do
        part = part:match("^%s*(.-)%s*$")
        local g, n = part:match("^(.+)\\%s*(.+)$")
        if g then group = g else n = part end
        if type(rxp.affix) == "function" then n = (n:gsub("^(%d)-(%d%d?)", rxp.affix)) end
        local t = rxp.GetGuideTable(group, n)
        if t then
            fallback = fallback or t
            local active = true
            if type(rxp.IsGuideActive) == "function" then
                local ok, res = pcall(rxp.IsGuideActive, t)
                active = not ok or res
            end
            if active then return t end
        end
    end
    return fallback
end

-- Upcoming guides are read once per current guide, one guide per frame so nothing stutters.
local ahead = { state = "none" }

local function OnAheadReady()
    if QCB.OnItemsChanged then QCB.OnItemsChanged() end
    -- the guide check looks at collect steps for quests later guides give you
    if QCB.Guide and QCB.Guide.Update then QCB.Guide.Update(true) end
end

function Items.ReadAhead()
    local rxp = RXP()
    if not rxp then ahead = { state = "none" }; return end
    local cur = rxp.currentGuide
    local key = cur.key or cur.name
    if ahead.key == key and ahead.state ~= "none" then return end
    local my = { key = key, state = "reading", quests = {}, items = {}, guides = {}, accepts = {} }
    ahead = my
    local seen = { [key or ""] = true }
    local guide = cur
    local function Next()
        if ahead ~= my then return end
        local nxt = #my.guides < MAX_GUIDES and ResolveNext(rxp, guide)
        if nxt then
            local ok, full = pcall(rxp.FetchGuide, rxp, nxt)
            if ok and type(full) == "table" then
                -- expand #include steps the way RestedXP does when it loads a guide
                if type(rxp.ProcessGuideTable) == "function" then
                    local ok2, processed = pcall(rxp.ProcessGuideTable, full)
                    if ok2 and type(processed) == "table" then full = processed end
                end
            end
            local k = ok and type(full) == "table" and (full.key or full.name)
            if k and not seen[k] and type(full.steps) == "table" then
                seen[k] = true
                guide = full
                table.insert(my.guides, full.name)
                Record(my, full.name, full.steps, 1, false)
                C_Timer.After(0.05, Next)
                return
            end
        end
        my.state = "ready"
        OnAheadReady()
    end
    C_Timer.After(0, Next)
end

function Items.AheadState()
    return ahead.state, ahead.guides and #ahead.guides or 0
end

-- The first upcoming RestedXP guide (after the current one) that gives you this quest, or nil.
-- Second value: false while the upcoming guides are still being read.
function Items.AcceptedAhead(questId)
    if ahead.state ~= "ready" then return nil, false end
    return ahead.accepts and ahead.accepts[questId] or nil, true
end

local now, nowKey

-- Guide names (current guide first, then upcoming ones) that use a quest / an item
local function GuidesFor(questId, itemId)
    local out, seen = {}, {}
    local function addAll(list)
        for _, n in ipairs(list or {}) do
            if not seen[n] then seen[n] = true; table.insert(out, n) end
        end
    end
    local rxp = RXP()
    if rxp and type(rxp.currentGuide.steps) == "table" then
        local ok, current = pcall(rxp.GetGuideProgress)
        if not ok or type(current) ~= "number" then current = 1 end
        -- the rest of the current guide, re-read when the guide or its step changes
        local memoKey = tostring(rxp.currentGuide.key or rxp.currentGuide.name) .. "|" .. current
            .. "|" .. tostring(QCB.statusEpoch)
        if nowKey ~= memoKey then
            now = { quests = {}, items = {} }
            Record(now, rxp.currentGuide.name, rxp.currentGuide.steps, current, true)
            nowKey = memoKey
        end
        if questId then addAll(now.quests[questId]) end
        if itemId then addAll(now.items[itemId]) end
    end
    if ahead.quests then
        if questId then addAll(ahead.quests[questId]) end
        if itemId then addAll(ahead.items[itemId]) end
    end
    return out
end

----------------------------------------------------------------------------------------------
-- Verdict
----------------------------------------------------------------------------------------------

Items.KEEP, Items.MAYBE, Items.DELETE, Items.UNKNOWN = "keep", "maybe", "delete", "unknown"
local RANK = { keep = 1, maybe = 2, delete = 3, unknown = 4 }

local ROLE_TEXT = {
    objective = "objective of",
    starts = "starts",
    required = "needed to do",
    delivers = "needed to do",
}

local function GuideText(names)
    if #names == 0 then return nil end
    local text = names[1]
    if #names > 1 then text = text .. (" (+%d more)"):format(#names - 1) end
    return text
end

-- Returns nil for items no quest or guide uses, otherwise
-- { verdict, lines = { {text, r, g, b} }, quest = questId to open, short = one-line summary }
-- Items guides tell you to use that aren't quest items (the Hearthstone)
local NOT_QUEST_ITEMS = { [6948] = true }

function Items.Check(itemId)
    if type(itemId) ~= "number" or NOT_QUEST_ITEMS[itemId] then return nil end
    local links = Items.QuestsForItem(itemId) or {}
    local itemGuides = GuidesFor(nil, itemId)
    if #links == 0 and #itemGuides == 0 then return nil end

    local res = { verdict = nil, lines = {}, quest = nil }
    local best = 99
    local function verdict(v, qid)
        if RANK[v] < best then best = RANK[v]; res.verdict = v; res.quest = qid or res.quest end
    end
    local doneNames = {}

    for _, link in ipairs(links) do
        local qid, role = link.id, link.role
        local s = QCB.Status(qid)
        local qname = "|cffffd100" .. QCB.QuestName(qid) .. "|r"
        local inLog = s == ST.ACTIVE or s == ST.READY
        if s == ST.DONE or s == ST.SKIPPED or (role == "starts" and inLog) then
            table.insert(doneNames, QCB.QuestName(qid))
        else
            local guides = GuidesFor(qid)
            local where = GuideText(guides)
            if inLog then
                verdict(Items.KEEP, qid)
                table.insert(res.lines, { ("Keep: %s %s (in your quest log)%s"):format(ROLE_TEXT[role], qname,
                    where and (" - guide: " .. where) or ""), 0.4, 1, 0.4 })
            elseif where then
                verdict(Items.KEEP, qid)
                table.insert(res.lines, { ("Keep: %s %s - guide: %s"):format(ROLE_TEXT[role], qname, where), 0.4, 1, 0.4 })
            elseif s == ST.LOCKED and QCB.blockReason[qid] then
                verdict(Items.MAYBE, qid)
                table.insert(res.lines, { ("Probably not needed: %s %s, which isn't offered to you (%s)")
                    :format(ROLE_TEXT[role], qname, QCB.blockReason[qid]), 1, 0.7, 0.3 })
            else
                verdict(Items.MAYBE, qid)
                local note = RXP() and "not in your upcoming RestedXP guides" or "you haven't done it yet"
                table.insert(res.lines, { ("Only if you want to do %s (%s)"):format(qname, note), 1, 0.82, 0 })
            end
        end
    end

    if #itemGuides > 0 then
        verdict(Items.KEEP)
        table.insert(res.lines, { "Keep: RestedXP guide uses it - " .. GuideText(itemGuides), 0.4, 1, 0.4 })
    end

    if not res.verdict then
        res.verdict = Items.DELETE
        res.quest = links[1] and links[1].id
        local list = table.concat(doneNames, ", ", 1, math.min(#doneNames, 3))
        if #doneNames > 3 then list = list .. (", +%d more"):format(#doneNames - 3) end
        table.insert(res.lines, { "Not needed anymore: you're done with " .. list, 0.6, 0.6, 0.6 })
    end

    if RXP() and ahead.state == "reading" then
        table.insert(res.lines, { "(still reading your upcoming RestedXP guides)", 0.5, 0.5, 0.5 })
    end
    return res
end

local VERDICT_TITLE = {
    keep = "|cff40ff40Questweaver: keep|r",
    maybe = "|cffffd100Questweaver: optional|r",
    delete = "|cff9d9d9dQuestweaver: safe to delete|r",
}

function Items.AddLines(tooltip, itemId)
    local res = Items.Check(itemId)
    if not res then return false end
    tooltip:AddLine(VERDICT_TITLE[res.verdict] or "Questweaver")
    for i, l in ipairs(res.lines) do
        if i > 4 then break end
        tooltip:AddLine(l[1], l[2], l[3], l[4], true)
    end
    return true
end

----------------------------------------------------------------------------------------------
-- Bags
----------------------------------------------------------------------------------------------

local GetNumSlots = C_Container and C_Container.GetContainerNumSlots or GetContainerNumSlots
local function SlotInfo(bag, slot)
    if C_Container and C_Container.GetContainerItemInfo then
        local info = C_Container.GetContainerItemInfo(bag, slot)
        if info then return info.itemID, info.stackCount, info.iconFileID, info.hyperlink end
        return nil
    end
    local icon, count, _, _, _, _, link, _, _, id = GetContainerItemInfo(bag, slot)
    return id, count, icon, link
end

local GetInstant = (C_Item and C_Item.GetItemInfoInstant) or GetItemInfoInstant
local GetInfo = (C_Item and C_Item.GetItemInfo) or GetItemInfo
local QUEST_CLASS =(Enum and Enum.ItemClass and Enum.ItemClass.Questitem) or 12

-- Every quest-related item in your bags, with a verdict, sorted: safe to delete first.
function Items.ScanBags()
    Items.ReadAhead()
    local byId, list = {}, {}
    local lastBag = NUM_TOTAL_EQUIPPED_BAG_SLOTS or NUM_BAG_SLOTS or 4
    for bag = 0, lastBag do
        for slot = 1, (GetNumSlots(bag) or 0) do
            local id, count, icon, link = SlotInfo(bag, slot)
            if id then
                local e = byId[id]
                if e then
                    e.count = e.count + (count or 1)
                else
                    byId[id] = { id = id, count = count or 1, icon = icon, link = link }
                end
            end
        end
    end
    for id, e in pairs(byId) do
        local res = Items.Check(id)
        if res then
            e.res = res
            table.insert(list, e)
        else
            local classId = GetInstant and select(6, GetInstant(id))
            if classId == QUEST_CLASS then
                e.res = { verdict = Items.UNKNOWN, lines = { { "Questweaver doesn't know a quest or guide step that uses it.", 0.6, 0.6, 0.6 } } }
                table.insert(list, e)
            end
        end
    end
    local ORDER = { delete = 1, keep = 2, maybe = 3, unknown = 4 }
    table.sort(list, function(a, b)
        local ra, rb = ORDER[a.res.verdict], ORDER[b.res.verdict]
        if ra ~= rb then return ra < rb end
        local na, nb = GetInfo(a.id) or "", GetInfo(b.id) or ""
        if na ~= nb then return na < nb end
        return a.id < b.id
    end)
    return list
end

----------------------------------------------------------------------------------------------
-- Init: item tooltip lines (opt-in), keep the bag view current
----------------------------------------------------------------------------------------------

local function OnItemTooltip(tooltip, data)
    if not QCB.db or not QCB.db.itemTooltipLines then return end
    if tooltip ~= GameTooltip and tooltip ~= ItemRefTooltip then return end
    if tooltip.IsForbidden and tooltip:IsForbidden() then return end
    local id = data and data.id
    if not id then
        local _, link = tooltip:GetItem()
        id = type(link) == "string" and tonumber(link:match("item:(%d+)"))
    end
    if not id then return end
    Items.ReadAhead()
    if Items.AddLines(tooltip, id) then tooltip:Show() end
end

function Items.Init()
    if TooltipDataProcessor and Enum and Enum.TooltipDataType and Enum.TooltipDataType.Item then
        TooltipDataProcessor.AddTooltipPostCall(Enum.TooltipDataType.Item, OnItemTooltip)
    else
        GameTooltip:HookScript("OnTooltipSetItem", function(tt) OnItemTooltip(tt) end)
        ItemRefTooltip:HookScript("OnTooltipSetItem", function(tt) OnItemTooltip(tt) end)
    end
    local ev = CreateFrame("Frame")
    ev:RegisterEvent("BAG_UPDATE_DELAYED")
    ev:RegisterEvent("QUEST_TURNED_IN")
    ev:SetScript("OnEvent", function()
        if QCB.OnItemsChanged then QCB.OnItemsChanged() end
    end)
end
