-- Questweaver - quest rewards
-- Which quests give which items (bags, weapons, armor), from QuestieDB's "rewarded by quest"
-- data plus what quest givers show you in game (remembered, to fill gaps in the data for
-- Forever's new quests). Used by the Rewards view in the main window.

local ADDON, ns = ...
local QCB = ns.QCB
local ST = QCB.ST
local get = QCB.get

local Rewards = {}
QCB.Rewards = Rewards

local CLASS_CONTAINER, CLASS_WEAPON, CLASS_ARMOR = 1, 2, 4

Rewards.WEAPON = {
    [0] = "One-Hand Axe", [1] = "Two-Hand Axe", [2] = "Bow", [3] = "Gun", [4] = "One-Hand Mace",
    [5] = "Two-Hand Mace", [6] = "Polearm", [7] = "One-Hand Sword", [8] = "Two-Hand Sword", [10] = "Staff",
    [13] = "Fist Weapon", [15] = "Dagger", [16] = "Thrown", [18] = "Crossbow", [19] = "Wand",
}
Rewards.ARMOR = { [0] = "Off-hand and misc",[1] = "Cloth", [2] = "Leather", [3] = "Mail", [4] = "Plate", [6] = "Shield" }

-- What each class can use (weapon / armor subclasses). A class not listed can use everything.
local CAN = {
    DRUID = { w = { [4] = 1, [5] = 1, [10] = 1, [13] = 1, [15] = 1 }, a = { [0] = 1, [1] = 1, [2] = 1 } },
    WARRIOR = { w = { [0] = 1, [1] = 1, [2] = 1, [3] = 1, [4] = 1, [5] = 1, [6] = 1, [7] = 1, [8] = 1, [10] = 1, [13] = 1, [15] = 1, [16] = 1, [18] = 1 },
                a = { [0] = 1, [1] = 1, [2] = 1, [3] = 1, [4] = 1, [6] = 1 } },
    PALADIN = { w = { [0] = 1, [1] = 1, [4] = 1, [5] = 1, [6] = 1, [7] = 1, [8] = 1 }, a = { [0] = 1, [1] = 1, [2] = 1, [3] = 1, [4] = 1, [6] = 1 } },
    HUNTER = { w = { [0] = 1, [1] = 1, [2] = 1, [3] = 1, [6] = 1, [7] = 1, [8] = 1, [10] = 1, [13] = 1, [15] = 1, [16] = 1, [18] = 1 },
               a = { [0] = 1, [1] = 1, [2] = 1, [3] = 1 } },
    ROGUE = { w = { [2] = 1, [3] = 1, [4] = 1, [7] = 1, [13] = 1, [15] = 1, [16] = 1, [18] = 1 }, a = { [0] = 1, [1] = 1, [2] = 1 } },
    PRIEST = { w = { [4] = 1, [10] = 1, [15] = 1, [19] = 1 }, a = { [0] = 1, [1] = 1 } },
    MAGE = { w = { [7] = 1, [10] = 1, [15] = 1, [19] = 1 }, a = { [0] = 1, [1] = 1 } },
    WARLOCK = { w = { [7] = 1, [10] = 1, [15] = 1, [19] = 1 }, a = { [0] = 1, [1] = 1 } },
    SHAMAN = { w = { [0] = 1, [1] = 1, [4] = 1, [5] = 1, [10] = 1, [13] = 1, [15] = 1 }, a = { [0] = 1, [1] = 1, [2] = 1, [3] = 1, [6] = 1 } },
}

local function ItemInstant(id)
    local f = (C_Item and C_Item.GetItemInfoInstant) or GetItemInfoInstant
    if not f then return nil end
    local _, _, _, equipLoc, icon, classId, subClassId = f(id)
    return classId, subClassId, equipLoc, icon
end

local function ItemFull(id)
    local f = (C_Item and C_Item.GetItemInfo) or GetItemInfo
    if not f then return nil end
    local name, link, quality = f(id)
    if not name and C_Item and C_Item.RequestLoadItemDataByID then pcall(C_Item.RequestLoadItemDataByID, id) end
    return name, link, quality
end

-- Bag size from the item's tooltip ("18 Slot Bag"); nil when the game can't tell yet
local slotCache = {}
local function BagSlots(id)
    if slotCache[id] ~= nil then return slotCache[id] or nil end
    local slots
    if C_TooltipInfo and C_TooltipInfo.GetItemByID then
        local ok, data = pcall(C_TooltipInfo.GetItemByID, id)
        for _, line in ipairs(ok and data and data.lines or {}) do
            local n = line.leftText and line.leftText:match("(%d+) Slot")
            if n then slots = tonumber(n); break end
        end
    end
    if slots then
        slotCache[id] = slots
    elseif C_Item and C_Item.RequestLoadItemDataByID then
        -- not loaded yet: ask for it; GET_ITEM_INFO_RECEIVED redraws the view when it arrives
        pcall(C_Item.RequestLoadItemDataByID, id)
    end
    return slots
end

----------------------------------------------------------------------------------------------
-- Index: [questId] = { itemIds }, from QuestieDB and from what you've seen in game
----------------------------------------------------------------------------------------------

-- Gaps in QuestieDB we checked against public WoW: Forever sources (Wowhead's Forever item pages
-- and guides). Drop an entry once QuestieDB has it.
local KNOWN_REWARDS = {
    [93269] = { 260307 }, -- Top of the Post (Mount Hyjal, 3rd of the Sebelia mail chain): Hyjal Postal Satchel, 18 slots
    [79976] = { 211527 }, -- This Must Be The Place (end of the scavenger hunt that starts at level 14): Cozy Sleeping Bag
}
-- Where a bag without a quest really comes from
local BAG_SOURCE = {
    [262801] = "Not a quest reward: sold by Dala Fairmaw (Barkskin Burrow quartermaster, Mount Hyjal) at Honored, for 15 Deadwood Tribal Beads",
}
Rewards.BAG_SOURCE = BAG_SOURCE

local byQuest, entries, built

local function Learned() return QuestweaverDB and QuestweaverDB.learnedRewards or {} end

local function Add(qid, itemId, source)
    if not (QCB.quests and QCB.quests[qid]) or type(itemId) ~= "number" then return end
    byQuest[qid] = byQuest[qid] or {}
    for _, e in ipairs(byQuest[qid]) do if e.itemId == itemId then return end end
    local e = { itemId = itemId, questId = qid, source = source }
    table.insert(byQuest[qid], e)
    table.insert(entries, e)
end

function Rewards.Build()
    if built then return true end
    if not (QCB.EnsureIndex and QCB.EnsureIndex()) then return false end
    local start = debugprofilestop and debugprofilestop()
    byQuest, entries = {}, {}
    local I = ns.DB.Item
    local fromData = 0
    for _, itemId in ipairs(I.GetAllIds()) do
        local qs = get(I, "questRewards", itemId)
        if type(qs) == "table" then
            for _, qid in ipairs(qs) do Add(qid, itemId, "data"); fromData = fromData + 1 end
        end
    end
    for qid, items in pairs(KNOWN_REWARDS) do
        for _, itemId in ipairs(items) do Add(qid, itemId, "checked") end
    end
    -- rewards of the quests in your log (not while you have the quest log open: it selects quests)
    local logOpen = (QuestMapFrame and QuestMapFrame:IsVisible()) or (QuestLogFrame and QuestLogFrame:IsVisible())
    if not logOpen and Rewards.LearnFromQuestLog then pcall(Rewards.LearnFromQuestLog) end
    local learned = 0
    for qid, items in pairs(Learned()) do
        for _, itemId in ipairs(items) do Add(qid, itemId, "seen"); learned = learned + 1 end
    end
    built = true
    Rewards.stats = { fromData = fromData, learned = learned, entries = #entries,
                      seconds = start and (debugprofilestop() - start) / 1000 or nil }
    return true
end

-- Item facts for filtering: only what the game knows without asking the server (cached)
local facts = {}
local function Facts(itemId)
    local f = facts[itemId]
    if f and (f.inGame or not ItemInstant(itemId)) then return f end -- not known yet: ask again
    f = {}
    local classId, subId, equipLoc, icon = ItemInstant(itemId)
    f.classId = classId or get(ns.DB.Item, "class", itemId)
    f.subId = subId or get(ns.DB.Item, "subClass", itemId)
    f.equipLoc, f.icon = equipLoc, icon
    f.dbName = get(ns.DB.Item, "name", itemId)
    f.inGame = classId ~= nil -- the game client knows the item
    f.ilvl = get(ns.DB.Item, "itemLevel", itemId)
    f.reqLevel = get(ns.DB.Item, "requiredLevel", itemId)
    facts[itemId] = f
    return f
end

-- Item level and required level; the game's own numbers once the item is loaded
local function Levels(itemId)
    local f = Facts(itemId)
    if not f.fromGame then
        local gi = (C_Item and C_Item.GetItemInfo) or GetItemInfo
        local name, ilvl, req
        if gi then name, _, _, ilvl, req = gi(itemId) end
        if name then
            f.fromGame = true
            if type(ilvl) == "number" and ilvl > 0 then f.ilvl = ilvl end
            if type(req) == "number" then f.reqLevel = req end
        end
    end
    return f.ilvl or 0, f.reqLevel or 0
end

-- Holiday and event quests (QuestieDB's quest sort keys): only there while the event runs
local EVENT_SORT = {
    [-404] = "Feast of Winter Veil", [-402] = "Harvest Festival", [-378] = "Children's Week",
    [-376] = "Love is in the Air", [-375] = "Pilgrim's Bounty", [-374] = "Noblegarden",
    [-370] = "Brewfest", [-369] = "Midsummer Fire Festival", [-366] = "Lunar Festival",
    [-364] = "Darkmoon Faire", [-41] = "Day of the Dead", [-22] = "a holiday", [-21] = "Hallow's End",
    [-368] = "an invasion event", [-365] = "the Ahn'Qiraj war effort", [-241] = "a tournament",
}

Rewards.EVENT_SORT = EVENT_SORT

-- Can this character get the reward? false + why when we know it can't (other class or race
-- for an earlier quest, a reputation or profession it can't reach, an event that isn't on, an
-- item the game doesn't have, no known quest giver). Cached until quest progress changes.
local canCache, canEpoch = {}, -1
function Rewards.CanGet(itemId, qid)
    if canEpoch ~= QCB.statusEpoch then wipe(canCache); canEpoch = QCB.statusEpoch end
    local key = qid * 1000000 + itemId
    local c = canCache[key]
    if c then return c[1], c[2] end
    local ok, why = true, nil
    local q = QCB.quests and QCB.quests[qid]
    local status = QCB.Status(qid)
    local sort = get(ns.DB.Quest, "zoneOrSort", qid)
    if not Facts(itemId).inGame then
        ok, why = false, "the game doesn't have this item"
    elseif not q then
        ok, why = false, "not for your class or race"
    elseif status == ST.DONE or status == ST.SKIPPED or status == ST.ACTIVE or status == ST.READY then
        ok = true
    elseif type(sort) == "number" and EVENT_SORT[sort] then
        ok, why = false, "only during " .. EVENT_SORT[sort]
    elseif not q.startedBy and not (Learned()[qid]) then
        ok, why = false, "no known quest giver"
    elseif status == ST.LOCKED then
        local path = QCB.UnlockPath(qid)
        if not path then
            local _, reason = QCB.FindBlocker(qid)
            ok, why = false, reason or "its earlier quests can't be done from here"
        end
    end
    canCache[key] = { ok, why }
    return ok, why
end

-- Is the quest still locked, and what do you do first? "start with X" or nil
local function FirstStep(qid, status)
    if status ~= ST.LOCKED then return nil end
    local path = QCB.UnlockPath(qid)
    local first = path and path[1]
    if first and first ~= qid then
        return ("locked: start the chain with %s"):format(QCB.QuestName(first)), first
    end
    return nil
end

-- QuestieDB lists no earlier quest, but a quest just before it (by ID) ends at the same quest
-- giver and leads nowhere: probably a missing link (e.g. Red Bag Blues before it was fixed).
-- Returns that quest's id or nil. Only a hint, never used to lock anything.
local maybeCache = {}
local preOf -- [questId] = true when another quest needs it first
local function IsSomeonesPre(p)
    if not preOf then
        preOf = {}
        for _, other in pairs(QCB.quests or {}) do
            for _, list in ipairs({ other.preSingle or {}, other.preGroup or {} }) do
                for _, x in ipairs(list) do preOf[x] = true end
            end
        end
    end
    return preOf[p] or false
end
function Rewards.MaybeAfter(qid)
    if maybeCache[qid] ~= nil then return maybeCache[qid] or nil end
    local Q = ns.DB.Quest
    local result = false
    local q = QCB.quests and QCB.quests[qid]
    local sb = get(Q, "startedBy", qid)
    if q and not q.preSingle and not q.preGroup and not q.otherClassPre and not q.repeatable and type(sb) == "table" then
        local starters = {}
        for _, n in ipairs(sb[1] or {}) do starters["n" .. n] = true end
        for _, o in ipairs(sb[2] or {}) do starters["o" .. o] = true end
        for p = qid - 1, qid - 15, -1 do
            local P = QCB.quests[p]
            if P and P.name ~= q.name and not P.repeatable and (P.level or 0) <= (q.level or 0)
                and (P.level or 0) >= (q.level or 0) - 3 and not P.next then
                local fb = get(Q, "finishedBy", p)
                local hit = false
                if type(fb) == "table" then
                    for _, n in ipairs(fb[1] or {}) do if starters["n" .. n] then hit = true end end
                    for _, o in ipairs(fb[2] or {}) do if starters["o" .. o] then hit = true end end
                end
                if hit and not IsSomeonesPre(p) then result = p; break end
            end
        end
    end
    maybeCache[qid] = result
    return result or nil
end

-- Name, link and quality for a row on screen (asks the server only for these)
function Rewards.ItemDisplay(itemId)
    local name, link, quality = ItemFull(itemId)
    return name or (Facts(itemId).dbName) or ("item " .. itemId), link, quality
end

-- Necks, rings, trinkets and cloaks get their own group ("jewelry"); sub = the slot
Rewards.JEWELRY = { INVTYPE_NECK = "Neck", INVTYPE_FINGER = "Ring", INVTYPE_TRINKET = "Trinket", INVTYPE_CLOAK = "Cloak" }

local function Kind(f)
    if f.classId == CLASS_CONTAINER then return "bag" end
    if f.classId == CLASS_WEAPON then return "weapon" end
    if f.classId == CLASS_ARMOR then
        if f.equipLoc and Rewards.JEWELRY[f.equipLoc] then return "jewelry" end
        return "armor"
    end
    return "other"
end

-- The value the sub-type chips filter on: weapon/armor subclass, or the jewelry slot
local function SubOf(f, kind)
    if kind == "jewelry" then return f.equipLoc end
    return f.subId
end

local function TypeText(f, itemId)
    local kind = Kind(f)
    if kind == "bag" then
        local n = BagSlots(itemId)
        return n and (n .. " Slot Bag") or "Bag"
    elseif kind == "weapon" then
        return Rewards.WEAPON[f.subId] or "Weapon"
    elseif kind == "jewelry" then
        return Rewards.JEWELRY[f.equipLoc] or "Jewelry"
    elseif kind == "armor" then
        local slot = f.equipLoc and _G[f.equipLoc]
        if f.subId == 0 then return slot or "Jewelry" end
        return (Rewards.ARMOR[f.subId] or "Armor") .. (slot and slot ~= "" and (" " .. slot) or "")
    end
    return "Other"
end

----------------------------------------------------------------------------------------------
-- Slots and stats for the filter chips (several can be on at once)
----------------------------------------------------------------------------------------------

-- Slot chips, in the order shown: key, label, the equip locations it covers
Rewards.SLOT_CHIPS = {
    { "head", "Head", { "INVTYPE_HEAD" } }, { "neck", "Neck", { "INVTYPE_NECK" } },
    { "shoulder", "Shoulders", { "INVTYPE_SHOULDER" } }, { "back", "Back", { "INVTYPE_CLOAK" } },
    { "chest", "Chest", { "INVTYPE_CHEST", "INVTYPE_ROBE" } }, { "wrist", "Wrists", { "INVTYPE_WRIST" } },
    { "hands", "Hands", { "INVTYPE_HAND" } }, { "waist", "Waist", { "INVTYPE_WAIST" } },
    { "legs", "Legs", { "INVTYPE_LEGS" } }, { "feet", "Feet", { "INVTYPE_FEET" } },
    { "ring", "Ring", { "INVTYPE_FINGER" } }, { "trinket", "Trinket", { "INVTYPE_TRINKET" } },
    { "onehand", "One-hand", { "INVTYPE_WEAPON", "INVTYPE_WEAPONMAINHAND" } },
    { "twohand", "Two-hand", { "INVTYPE_2HWEAPON" } },
    { "offhand", "Off-hand", { "INVTYPE_HOLDABLE", "INVTYPE_WEAPONOFFHAND" } },
    { "shield", "Shield", { "INVTYPE_SHIELD" } },
    { "ranged", "Ranged", { "INVTYPE_RANGED", "INVTYPE_RANGEDRIGHT", "INVTYPE_THROWN", "INVTYPE_RELIC" } },
}
local SLOT_OF = {}
for _, c in ipairs(Rewards.SLOT_CHIPS) do for _, loc in ipairs(c[3]) do SLOT_OF[loc] = c[1] end end
function Rewards.SlotOf(itemId) local f = Facts(itemId); return f.equipLoc and SLOT_OF[f.equipLoc] end

-- Stat chips: key, label, short name for the row ("+12 Int")
Rewards.STAT_CHIPS = {
    { "sta", "Stamina", "Sta" }, { "str", "Strength", "Str" }, { "agi", "Agility", "Agi" },
    { "int", "Intellect", "Int" }, { "spi", "Spirit", "Spi" }, { "heal", "Healing", "healing" },
    { "spell", "Spell damage", "spell damage" }, { "mp5", "Mana regen", "mana per 5 sec" },
    { "ap", "Attack power", "attack power" }, { "hit", "Hit", "% hit" }, { "crit", "Crit", "% crit" },
    { "def", "Defense", "defense" }, { "armor", "Armor", "armor" },
}

-- Read from the item's tooltip (the game's own text): base stats and the "Equip:" lines.
-- English text for the Equip lines; base stats also from GetItemStats where the game has it.
local BASE = { stamina = "sta", strength = "str", agility = "agi", intellect = "int", spirit = "spi" }
local EQUIP = {
    { "damage and healing done by magical spells and effects by up to (%d+)", { "spell", "heal" } },
    { "healing done by .- by up to (%d+)", { "heal" } },
    { "damage done by .-spells .- by up to (%d+)", { "spell" } },
    { "(%d+) mana per 5 sec", { "mp5" } },
    { "attack power by (%d+)", { "ap" } },
    { "%+(%d+) attack power", { "ap" } },
    { "chance to hit by (%d+)%%", { "hit" } },
    { "critical strike by (%d+)%%", { "crit" } },
    { "defense by (%d+)", { "def" } },
    { "%+(%d+) defense", { "def" } },
}
local scanTip
local function TooltipLines(itemId)
    local lines = {}
    if C_TooltipInfo and C_TooltipInfo.GetItemByID then
        local ok, data = pcall(C_TooltipInfo.GetItemByID, itemId)
        for _, line in ipairs(ok and data and data.lines or {}) do
            if line.leftText then table.insert(lines, line.leftText) end
        end
        return lines
    end
    if not scanTip then
        scanTip = CreateFrame("GameTooltip", "QuestweaverScanTip", nil, "GameTooltipTemplate")
        scanTip:SetOwner(WorldFrame, "ANCHOR_NONE")
    end
    scanTip:ClearLines()
    scanTip:SetItemByID(itemId)
    for i = 1, scanTip:NumLines() do
        local fs = _G["QuestweaverScanTipTextLeft" .. i]
        local t = fs and fs:GetText()
        if t then table.insert(lines, t) end
    end
    return lines
end

local statCache = {}
-- { sta = 10, int = 12, heal = 33, ... } (only stats it has), or nil while the game hasn't loaded it
function Rewards.Stats(itemId)
    local c = statCache[itemId]
    if c then return c end
    local gi = (C_Item and C_Item.GetItemInfo) or GetItemInfo
    local name, link = gi and gi(itemId)
    if not name then
        if C_Item and C_Item.RequestLoadItemDataByID then pcall(C_Item.RequestLoadItemDataByID, itemId) end
        return nil
    end
    local st = {}
    local lines = TooltipLines(itemId)
    if #lines == 0 then return nil end
    for _, t in ipairs(lines) do
        local l = t:lower()
        local n, word = l:match("^%+(%d+) (%a+)$")
        if n and BASE[word] then st[BASE[word]] = (st[BASE[word]] or 0) + tonumber(n) end
        local a = l:match("^(%d+) armor$")
        if a then st.armor = tonumber(a) end
        if l:find("^equip:") or l:find("^%+%d+ ") then
            for _, p in ipairs(EQUIP) do
                local v = l:match(p[1])
                if v then
                    for _, k in ipairs(p[2]) do st[k] = math.max(st[k] or 0, tonumber(v)) end
                    break
                end
            end
        end
    end
    statCache[itemId] = st
    return st
end

-- "+12 Int, +33 healing" for the chosen stats (or all it has when none chosen)
function Rewards.StatText(st, chosen)
    if not st then return nil end
    local parts = {}
    for _, c in ipairs(Rewards.STAT_CHIPS) do
        local v = st[c[1]]
        if v and c[1] ~= "armor" and (not chosen or not next(chosen) or chosen[c[1]]) then
            if c[3]:sub(1, 1) == "%" then table.insert(parts, ("+%d%s"):format(v, c[3]))
            else table.insert(parts, ("+%d %s"):format(v, c[3])) end
        end
    end
    return #parts > 0 and table.concat(parts, ", ") or nil
end

local function Usable(f)
    local _, classFile = UnitClass("player")
    local can = CAN[classFile or ""]
    if not can then return true end
    local kind = Kind(f)
    if kind == "weapon" then return can.w[f.subId] == 1 end
    if kind == "armor" then return can.a[f.subId] == 1 end
    return true
end

local function ChainText(qid)
    local q = QCB.quests and QCB.quests[qid]
    local chain = q and q.chain
    if not chain then return nil end
    for i, id in ipairs(chain.quests) do
        if id == qid then return ("chapter %d of %d of %s"):format(i, #chain.quests, chain.title) end
    end
    return nil
end

----------------------------------------------------------------------------------------------
-- Upgrades: is a reward better than what you wear in that slot?
----------------------------------------------------------------------------------------------

local SLOTS = {
    INVTYPE_HEAD = { 1 }, INVTYPE_NECK = { 2 }, INVTYPE_SHOULDER = { 3 }, INVTYPE_CHEST = { 5 }, INVTYPE_ROBE = { 5 },
    INVTYPE_WAIST = { 6 }, INVTYPE_LEGS = { 7 }, INVTYPE_FEET = { 8 }, INVTYPE_WRIST = { 9 }, INVTYPE_HAND = { 10 },
    INVTYPE_FINGER = { 11, 12 }, INVTYPE_TRINKET = { 13, 14 }, INVTYPE_CLOAK = { 15 },
    INVTYPE_WEAPON = { 16, 17 }, INVTYPE_2HWEAPON = { 16 }, INVTYPE_WEAPONMAINHAND = { 16 },
    INVTYPE_WEAPONOFFHAND = { 17 }, INVTYPE_SHIELD = { 17 }, INVTYPE_HOLDABLE = { 17 },
    INVTYPE_RANGED = { 18 }, INVTYPE_RANGEDRIGHT = { 18 }, INVTYPE_THROWN = { 18 },
}
local SLOT_NAME = { [1] = "head", [2] = "neck", [3] = "shoulders", [5] = "chest", [6] = "waist", [7] = "legs",
    [8] = "feet", [9] = "wrists", [10] = "hands", [11] = "ring", [12] = "ring", [13] = "trinket", [14] = "trinket",
    [15] = "back", [16] = "main hand", [17] = "off hand", [18] = "ranged" }

-- The armor type worth wearing (1 cloth, 2 leather, 3 mail, 4 plate) for your class and level
local function BestArmor()
    local _, class = UnitClass("player")
    local level = UnitLevel("player") or 1
    if class == "WARRIOR" or class == "PALADIN" then return level >= 40 and 4 or 3 end
    if class == "HUNTER" or class == "SHAMAN" then return level >= 40 and 3 or 2 end
    if class == "ROGUE" or class == "DRUID" then return 2 end
    return 1
end

local function EquippedLevel(slot)
    local link = GetInventoryItemLink and GetInventoryItemLink("player", slot)
    if not link then return 0 end
    local lvl
    if C_Item and C_Item.GetDetailedItemLevelInfo then lvl = C_Item.GetDetailedItemLevelInfo(link) end
    if not lvl then
        local gi = (C_Item and C_Item.GetItemInfo) or GetItemInfo
        lvl = gi and select(4, gi(link))
    end
    return lvl or 0
end

local function SmallestBag()
    local get = (C_Container and C_Container.GetContainerNumSlots) or GetContainerNumSlots
    if not get then return nil end
    local smallest
    for bag = 1, 4 do
        local n = get(bag) or 0
        if not smallest or n < smallest then smallest = n end
    end
    return smallest
end

-- How much better than what you have: gain, slot name, what you have (item level or bag slots).
-- nil when it isn't an upgrade (or isn't gear).
function Rewards.Upgrade(f, kind, itemId, ilvl)
    if kind == "bag" then
        local slots, smallest = BagSlots(itemId), SmallestBag()
        if slots and smallest and slots > smallest then return slots - smallest, "smallest bag", smallest end
        return nil
    end
    if not (kind == "weapon" or kind == "armor" or kind == "jewelry") then return nil end
    if kind == "armor" and f.subId and f.subId >= 1 and f.subId <= 4 and f.subId ~= BestArmor() then return nil end
    local list = f.equipLoc and SLOTS[f.equipLoc]
    if not list or not ilvl or ilvl <= 0 then return nil end
    local worst, worstSlot
    for _, slot in ipairs(list) do
        local l = EquippedLevel(slot)
        if not worst or l < worst then worst, worstSlot = l, slot end
    end
    if worst and ilvl > worst then return ilvl - worst, SLOT_NAME[worstSlot] or "slot", worst end
    return nil
end

-- The best reward of one quest for you right now: an upgrade you can use (better than what you
-- wear, wearable within 3 levels) or a bigger bag. nil when it has none. Cached a few seconds
-- (the tracker asks on every redraw).
local bestCache, bestTime = {}, 0
function Rewards.BestFor(qid)
    if not qid then return nil end
    local now = GetTime and GetTime() or 0
    if now - bestTime > 5 then bestCache, bestTime = {}, now end
    local c = bestCache[qid]
    if c ~= nil then return c or nil end
    local best = false
    local q = QCB.quests and QCB.quests[qid]
    local myLevel = UnitLevel("player") or 1
    if Rewards.Build() and byQuest[qid] and (not q or (q.req or 0) <= myLevel + 3) then
        for _, e in ipairs(byQuest[qid]) do
            local f = Facts(e.itemId)
            local kind = Kind(f)
            if kind ~= "other" and Usable(f) then
                local ilvl, req = Levels(e.itemId)
                if (req or 0) <= myLevel + 3 then
                    local gain, slotName = Rewards.Upgrade(f, kind, e.itemId, ilvl)
                    -- a bag counts like a big upgrade: more room for the whole journey
                    local score = gain and (kind == "bag" and gain * 3 or gain)
                    if score and (not best or score > best.score) then
                        best = { itemId = e.itemId, kind = kind, gain = gain, slotName = slotName, score = score,
                                 icon = f.icon, typeText = TypeText(f, e.itemId) }
                    end
                end
            end
        end
    end
    bestCache[qid] = best
    return best or nil
end

-- Gear (weapons, armor, jewelry, bags) the given quests reward that you can use:
-- { itemId, questId, icon } in quest order, for the quest right-click menu
function Rewards.GearOf(qids)
    local out = {}
    if not Rewards.Build() then return out end
    for _, qid in ipairs(qids or {}) do
        for _, e in ipairs(byQuest[qid] or {}) do
            local f = Facts(e.itemId)
            if Kind(f) ~= "other" and Usable(f) and f.inGame then
                table.insert(out, { itemId = e.itemId, questId = qid, icon = f.icon })
            end
        end
    end
    return out
end

-- A short line for a reward: "Ring: +8 item level" / "14 Slot Bag: +4 slots"
function Rewards.GainText(b)
    if not b then return nil end
    if b.kind == "bag" then return ("%s, +%d slots"):format(b.typeText or "Bag", b.gain) end
    return ("%s, +%d item level"):format(b.typeText or "Gear", b.gain)
end

-- filter = { kind = "upgrades"|"all"|"bag"|"weapon"|"armor"|"jewelry"|"other", sub = subclass or nil, usable = bool,
--   hideDone = bool, canGet = bool (hide what this character can't get), level = "any"|"now"|"soon",
--   sort = "best"|"level" }
--   slots = { [slotKey] = true } (any of them), stats = { [statKey] = true } (has at least one;
--   more of them first)
-- "now": items you can equip at your level; "soon": items for your next 5 levels.
-- Returns the matching rewards (sorted), which weapon/armor subclasses are present, and how
-- many were hidden because you can't get them.
function Rewards.List(filter)
    if not Rewards.Build() then return {}, {}, 0 end
    local out, subs, cantGet = {}, {}, 0
    local myLevel = UnitLevel("player") or 1
    local upgrades = filter.kind == "upgrades"
    local slots = filter.slots and next(filter.slots) and filter.slots
    local stats = filter.stats and next(filter.stats) and filter.stats
    local loading = 0
    for _, e in ipairs(entries) do
        local f = Facts(e.itemId)
        local kind = Kind(f)
        local status = QCB.Status(e.questId)
        local done = status == ST.DONE or status == ST.SKIPPED
        local okUse = (not filter.usable and not upgrades) or Usable(f)
        local okKind = filter.kind == "all" or filter.kind == kind
            or (upgrades and (kind == "bag" or kind == "weapon" or kind == "armor" or kind == "jewelry"))
        if slots and not (f.equipLoc and slots[SLOT_OF[f.equipLoc] or ""]) then okKind = false end
        if stats and not (kind == "weapon" or kind == "armor" or kind == "jewelry") then okKind = false end
        if okKind and okUse and not ((filter.hideDone or upgrades) and done) then
            local can, why = true, nil
            if not done then can, why = Rewards.CanGet(e.itemId, e.questId) end
            local ilvl, req = Levels(e.itemId)
            local q = QCB.quests[e.questId]
            local need = (req and req > 0) and req or (q and q.req) or 0
            local okLevel = filter.level == "any" or not filter.level
                or (filter.level == "now" and need <= myLevel)
                or (filter.level == "soon" and need > myLevel and need <= myLevel + 5)
            local gain, slotName, have
            if upgrades then
                -- gear for you: better than what you wear, wearable within a few levels
                gain, slotName, have = Rewards.Upgrade(f, kind, e.itemId, ilvl)
                okLevel = gain ~= nil and need <= myLevel + 3 and (q == nil or (q.req or 0) <= myLevel + 3)
            end
            if (filter.canGet or upgrades) and not can then
                cantGet = cantGet + 1
            elseif okLevel then
                local sub = SubOf(f, kind)
                local subKey = sub and (kind .. ":" .. tostring(sub))
                if (kind == "weapon" or kind == "armor" or kind == "jewelry") and sub then subs[subKey] = true end
                local st, statHits, statSum
                if stats then
                    st = Rewards.Stats(e.itemId)
                    statHits, statSum = 0, 0
                    if st then
                        for k in pairs(stats) do
                            if st[k] then statHits = statHits + 1; statSum = statSum + st[k] end
                        end
                    else
                        loading = loading + 1
                    end
                end
                if (not filter.sub or subKey == filter.sub) and (not stats or (statHits or 0) > 0) then
                    local first, firstId = FirstStep(e.questId, status)
                    table.insert(out, {
                        itemId = e.itemId, questId = e.questId, source = e.source,
                        icon = f.icon, kind = kind, typeText = TypeText(f, e.itemId),
                        slots = kind == "bag" and BagSlots(e.itemId) or nil,
                        ilvl = ilvl, reqLevel = need,
                        status = status, done = done, level = q and q.level or 0,
                        zone = q and q.zone, chainText = ChainText(e.questId),
                        canGet = can, why = why, firstStep = first, firstId = firstId,
                        gain = gain, slotName = slotName, have = have,
                        stats = st, statHits = statHits, statSum = statSum,
                    })
                end
            end
        end
    end
    local byLevel = filter.sort == "level"
    table.sort(out, function(a, b)
        if a.done ~= b.done then return not a.done end
        if a.canGet ~= b.canGet then return a.canGet end
        if stats then
            -- more of the stats you chose first, then more of them
            if (a.statHits or 0) ~= (b.statHits or 0) then return (a.statHits or 0) > (b.statHits or 0) end
            if (a.statSum or 0) ~= (b.statSum or 0) then return (a.statSum or 0) > (b.statSum or 0) end
        end
        if upgrades then
            -- what you can do now first, then the biggest step up
            local an, bn = a.reqLevel <= myLevel, b.reqLevel <= myLevel
            if an ~= bn then return an end
            if (a.gain or 0) ~= (b.gain or 0) then return (a.gain or 0) > (b.gain or 0) end
        end
        if (a.slots or 0) ~= (b.slots or 0) then return (a.slots or 0) > (b.slots or 0) end
        if byLevel then
            if a.reqLevel ~= b.reqLevel then return a.reqLevel < b.reqLevel end
        elseif a.ilvl ~= b.ilvl then
            return a.ilvl > b.ilvl
        end
        if a.level ~= b.level then return a.level < b.level end
        return a.itemId < b.itemId
    end)
    return out, subs, cantGet, loading
end

-- Bags QuestieDB knows but without saying where they come from (no quest, vendor or mob):
-- often a reward of one of Forever's new quests the data hasn't linked yet. Biggest first.
local unlinked
function Rewards.UnlinkedBags()
    if not Rewards.Build() then return {} end
    if not unlinked then
        unlinked = {}
        local I = ns.DB.lib and ns.DB.lib.Item
        local rewarded = {}
        for _, e in ipairs(entries) do rewarded[e.itemId] = true end
        for _, id in ipairs(I and I.GetAllIds() or {}) do
            -- Forever's new items only (item IDs above 200000): the classic bags without a
            -- source in the data are crafted ones (tailoring, leatherworking), not quest rewards
            if id >= 200000 and I.class(id) == CLASS_CONTAINER and not rewarded[id] then
                local name = I.name(id)
                local known = I.questRewards(id) or I.vendors(id) or I.npcDrops(id) or I.objectDrops(id)
                if not known and type(name) == "string" and not name:find("DNT") and not name:find("Reagent Bag") then
                    table.insert(unlinked, id)
                end
            end
        end
    end
    local out = {}
    for _, id in ipairs(unlinked) do
        local f = Facts(id)
        table.insert(out, { itemId = id, icon = f.icon, slots = BagSlots(id), typeText = TypeText(f, id) })
    end
    table.sort(out, function(a, b)
        if (a.slots or 0) ~= (b.slots or 0) then return (a.slots or 0) > (b.slots or 0) end
        return a.itemId > b.itemId
    end)
    return out
end

-- Remember rewards the game shows (fills gaps in the data)
local function Remember(qid, seen)
    if not qid or qid == 0 or #seen == 0 or not (QCB.quests and QCB.quests[qid]) then return end
    QuestweaverDB.learnedRewards = QuestweaverDB.learnedRewards or {}
    local known = QuestweaverDB.learnedRewards[qid] or {}
    local changed = false
    for _, id in ipairs(seen) do
        local have = false
        for _, k in ipairs(known) do if k == id then have = true end end
        if not have then table.insert(known, id); changed = true end
    end
    QuestweaverDB.learnedRewards[qid] = known
    if changed and built then
        for _, id in ipairs(seen) do Add(qid, id, "seen") end
    end
end

local function LinkId(link) return link and tonumber(link:match("item:(%d+)")) end

-- A quest giver's window (offering a quest, or the reward screen when you hand it in)
local function LearnFromQuestFrame()
    local seen = {}
    local function read(kind, n)
        for i = 1, n or 0 do
            local id = LinkId(GetQuestItemLink and GetQuestItemLink(kind, i))
            if id then table.insert(seen, id) end
        end
    end
    read("reward", GetNumQuestRewards and GetNumQuestRewards())
    read("choice", GetNumQuestChoices and GetNumQuestChoices())
    Remember(GetQuestID and GetQuestID(), seen)
end

-- Every quest in your quest log (its rewards are shown in the log)
local function LearnFromQuestLog()
    if not (C_QuestLog and C_QuestLog.GetNumQuestLogEntries and C_QuestLog.GetInfo) then return end
    if not GetQuestLogItemLink then return end
    local selected = C_QuestLog.GetSelectedQuest and C_QuestLog.GetSelectedQuest()
    for i = 1, C_QuestLog.GetNumQuestLogEntries() do
        local info = C_QuestLog.GetInfo(i)
        local qid = info and not info.isHeader and info.questID
        if qid and qid > 0 and QCB.quests and QCB.quests[qid] then
            if C_QuestLog.SetSelectedQuest then pcall(C_QuestLog.SetSelectedQuest, qid) end
            local seen = {}
            local okR, nR = pcall(GetNumQuestLogRewards or function() return 0 end, qid)
            local okC, nC = pcall(GetNumQuestLogChoices or function() return 0 end, qid)
            if not okR or type(nR) ~= "number" then nR = 0 end
            if not okC or type(nC) ~= "number" then nC = 0 end
            for r = 1, nR or 0 do
                local ok, link = pcall(GetQuestLogItemLink, "reward", r, qid)
                local id = ok and LinkId(link)
                if id then table.insert(seen, id) end
            end
            for c = 1, nC or 0 do
                local ok, link = pcall(GetQuestLogItemLink, "choice", c, qid)
                local id = ok and LinkId(link)
                if id then table.insert(seen, id) end
            end
            Remember(qid, seen)
        end
    end
    if selected and C_QuestLog.SetSelectedQuest then pcall(C_QuestLog.SetSelectedQuest, selected) end
end
Rewards.LearnFromQuestLog = LearnFromQuestLog

local ev = CreateFrame("Frame")
ev:RegisterEvent("QUEST_DETAIL")
ev:RegisterEvent("QUEST_COMPLETE")
ev:RegisterEvent("GET_ITEM_INFO_RECEIVED")
ev:RegisterEvent("QUEST_ACCEPTED")
local pending
ev:SetScript("OnEvent", function(_, event)
    if event == "QUEST_ACCEPTED" then
        -- a new quest in your log: remember its rewards (a moment later, once the log has it)
        C_Timer.After(1, function()
            local logOpen = (QuestMapFrame and QuestMapFrame:IsVisible()) or (QuestLogFrame and QuestLogFrame:IsVisible())
            if not logOpen and QCB.quests then pcall(LearnFromQuestLog) end
        end)
    elseif event == "GET_ITEM_INFO_RECEIVED" then
        -- names and qualities arrive a moment later: redraw the Rewards view once
        if built and not pending and QCB.OnRewardsChanged then
            pending = true
            C_Timer.After(0.3, function() pending = false; QCB.OnRewardsChanged() end)
        end
    else
        LearnFromQuestFrame()
    end
end)
