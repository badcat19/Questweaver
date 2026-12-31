-- Questweaver - data layer
-- Reads quest / NPC / object / item and zone data from QuestieDB (the Questie project's quest
-- database, a separate addon and a required dependency) through its public API, and answers the
-- questions the rest of the addon asks, including "can I take this quest?".
-- API: https://github.com/Questie/QuestieDB/blob/master/docs/api.md

local ADDON, ns = ...
local D = ns.Data or {}

local DB = {}
ns.DB = DB

-- The QuestieDB API version (contract) this code was written against
DB.CONTRACT = 4

local lib = _G.LibQuestieDB
if type(lib) ~= "table" or type(lib.Quest) ~= "table" then
    lib = nil
    DB.problem = "QuestieDB is missing or turned off. Questweaver needs it for its quest data: install or enable QuestieDB."
elseif type(lib.RequireContract) == "function" then
    local ok, msg = lib.RequireContract(DB.CONTRACT)
    if not ok then
        DB.problem = "This QuestieDB version doesn't fit this Questweaver version - update whichever is older. ("
            .. tostring(msg) .. ")"
        lib = nil
    end
end
DB.lib = lib

-- "QuestieDB 1.1.6" for /qw status
function DB.SourceText()
    local meta = C_AddOns and C_AddOns.GetAddOnMetadata or GetAddOnMetadata
    local v = meta and meta("QuestieDB", "Version")
    return lib and ("QuestieDB " .. tostring(v or "?")) or "QuestieDB missing"
end

----------------------------------------------------------------------------------------------
-- Entities: DB.Quest.name(id), DB.Npc.spawns(id), ...  (same call style the rest of the addon uses)
-- Thin wrappers around QuestieDB's named getters, with "0 means none" turned into nil where the
-- rest of the addon tests a field for presence.
----------------------------------------------------------------------------------------------

local function zeroNil(v) if v == 0 then return nil end return v end

-- QuestieDB returns {} for "no starters/finishers/objectives"; treat that as nil
local function emptyNil(v) if type(v) == "table" and next(v) == nil then return nil end return v end

local function Entity(source, fields, transforms)
    local e = {}
    for _, name in ipairs(fields) do
        local tf = transforms and transforms[name]
        local getter = source and source[name]
        e[name] = function(id)
            if type(getter) ~= "function" or id == nil then return nil end
            local v = getter(id)
            if tf then v = tf(v, id) end
            return v
        end
    end
    local allIds
    function e.GetAllIds()
        if not allIds then
            allIds = (source and source.GetAllIds and source.GetAllIds()) or {}
        end
        return allIds
    end
    function e.Exists(id) return source ~= nil and source.Exists ~= nil and source.Exists(id) or false end
    return e
end

-- Earlier quests QuestieDB doesn't list yet, checked against public WoW: Forever sources
-- (warcraft.wiki.gg, Wowhead). Only used where QuestieDB has none; drop an entry once it has it.
DB.PRE_FIX = {
    -- Doctor Jurgens / Nami chain (Red Bag): Beach Bot > Mechanical Romance > Frosty Favors >
    -- Red Bag Blues > Poacher's Den > Bookin' it Back > Rift Away
    [84137] = { 84135 }, [84138] = { 84137 }, [84146] = { 84138 }, [84211] = { 84146 },
    [84212] = { 84211 }, [84213] = { 84212 },
}
local function preFix(v, id) return v or DB.PRE_FIX[id] end

DB.Quest = Entity(lib and lib.Quest, {
    "name", "questLevel", "requiredLevel", "requiredRaces", "requiredClasses", "zoneOrSort",
    "preQuestSingle", "preQuestGroup", "exclusiveTo", "nextQuestInChain", "breadcrumbForQuestId",
    "specialFlags", "startedBy", "finishedBy", "objectives", "triggerEnd", "sourceItemId",
    "objectivesText", "requiredMinRep", "requiredMaxRep", "requiredSkill", "requiredMaxLevel",
    "parentQuest", "requiredSpell", "questFlags", "breadcrumbs", "requiredSourceItems",
    "availableUntilCompleted", "disabledByQuest",
}, {
    nextQuestInChain = zeroNil, breadcrumbForQuestId = zeroNil, sourceItemId = zeroNil,
    requiredMaxLevel = zeroNil, parentQuest = zeroNil, requiredSpell = zeroNil,
    availableUntilCompleted = zeroNil, disabledByQuest = zeroNil,
    startedBy = emptyNil, finishedBy = emptyNil, objectives = emptyNil,
    preQuestSingle = function(v, id) return preFix(emptyNil(v), id) end,
})

-- NPCs that walk a path have no spawn points, only waypoints: use the first point per zone
local function SpawnsOrWaypoints(spawns, id)
    if type(spawns) == "table" and next(spawns) ~= nil then return spawns end
    local wps = lib and lib.Npc and lib.Npc.waypoints and lib.Npc.waypoints(id)
    if type(wps) ~= "table" then return nil end
    local out
    for zone, paths in pairs(wps) do
        local p = type(paths) == "table" and paths[1]
        local c = type(p) == "table" and p[1]
        if type(c) == "table" and c[1] and c[2] then
            out = out or {}
            out[zone] = { { c[1], c[2] } }
        end
    end
    return out
end

-- The route an NPC walks in a zone, as QuestieDB has it: { {x, y}, ... }, or nil
function DB.RouteOf(id, zone)
    local f = lib and lib.Npc and lib.Npc.waypoints
    local wps = f and id and f(id)
    local paths = type(wps) == "table" and wps[zone]
    local p = type(paths) == "table" and paths[1]
    return type(p) == "table" and #p > 1 and p or nil
end

-- Every path it walks: { [zone] = { path, ... } }
function DB.PathsOf(id)
    local f = lib and lib.Npc and lib.Npc.waypoints
    local w = f and id and f(id)
    return type(w) == "table" and w or {}
end

DB.Npc = Entity(lib and lib.Npc, {
    "name", "zoneID", "npcFlags", "friendlyToFaction", "spawns", "minLevel", "maxLevel", "subName", "rank",
}, { spawns = SpawnsOrWaypoints, zoneID = zeroNil })

DB.Object = Entity(lib and lib.Object, { "name", "zoneID", "spawns" }, { zoneID = zeroNil })

-- An item someone gives you through a small quest of its own (the three Updates for The Warsong
-- Reports: talk to the scout, the runner and the outrider). QuestieDB mostly lists that NPC as the
-- item's source; where it doesn't, it's whoever takes that small quest back.
local givenBy = {}
local function GivenBy(itemId, side)
    local I = lib and lib.Item
    if not (I and I.questRewards) then return nil end
    if givenBy[itemId] == nil then
        local out = { {}, {} }
        local known = false
        for _, f in ipairs({ "npcDrops", "objectDrops", "itemDrops" }) do
            local v = I[f] and I[f](itemId)
            if type(v) == "table" and next(v) ~= nil then known = true end
        end
        local rewards = not known and I.questRewards(itemId)
        for _, child in ipairs(type(rewards) == "table" and rewards or {}) do
            local parent = DB.Quest.parentQuest(child)
            local obj = parent and DB.Quest.objectives(parent)
            for _, it in ipairs(type(obj) == "table" and obj[3] or {}) do
                if it[1] == itemId then
                    local fin = DB.Quest.finishedBy(child) or {}
                    for k = 1, 2 do
                        for _, id in ipairs(fin[k] or {}) do table.insert(out[k], id) end
                    end
                    break
                end
            end
        end
        givenBy[itemId] = out
    end
    local list = givenBy[itemId][side]
    return #list > 0 and list or nil
end

DB.Item = Entity(lib and lib.Item, { "name", "npcDrops", "objectDrops", "itemDrops", "startQuest",
    "questRewards", "vendors", "class", "subClass", "itemLevel", "requiredLevel" }, {
    npcDrops = function(v, id) return emptyNil(v) and v or GivenBy(id, 1) or v end,
    objectDrops = function(v, id) return emptyNil(v) and v or GivenBy(id, 2) or v end,
})

-- Quest XP measured from players (QuestieDB's QuestXP support data): { questLevel, xp } or nil
local questXP
function DB.QuestXP(id)
    if questXP == nil then
        local m = lib and lib.Support and lib.Support.Get and lib.Support.Get("QuestXP")
        questXP = (type(m) == "table" and type(m.db) == "table") and m.db or false
    end
    local e = questXP and questXP[id]
    if type(e) == "table" and type(e[2]) == "number" then return e end
    return nil
end

DB.Enum = {
    npcFlags = (lib and lib.Enum and lib.Enum.npcFlags) or { FLIGHT_MASTER = 8 },
    factionRaceMasks = (lib and lib.Enum and lib.Enum.factionRaceMasks) or {},
}

----------------------------------------------------------------------------------------------
-- Zones and dungeons (QuestieDB's zone support data)
----------------------------------------------------------------------------------------------

local function decode(v)
    if type(v) == "table" then return v end
    if type(v) == "string" then
        local fn = loadstring(v)
        if fn then
            local ok, t = pcall(fn)
            if ok and type(t) == "table" then return t end
        end
    end
    return {}
end

local function merged(base, over)
    local t = {}
    for k, v in pairs(decode(base)) do t[k] = v end
    for k, v in pairs(decode(over)) do t[k] = v end
    return t
end

local zoneSupport = lib and lib.Support and lib.Support.Get and lib.Support.Get("ZoneDB")
local priv = zoneSupport and zoneSupport.private or {}
local areaToUiMap = merged(priv.areaIdToUiMapId, priv.areaIdToUiMapIdOverride)
local uiMapToArea = merged(priv.uiMapIdToAreaId, priv.uiMapIdToAreaIdOverride)
local parentZone = merged(priv.subZoneToParentZone, priv.subZoneToParentZoneOverride)
local dungeons = decode(priv.dungeons)   -- [areaId] = { name, {alternative areaIds}, parentZone, {{zone, x, y}, ...} }
local altToDungeon = {}
for areaId, d in pairs(dungeons) do
    for _, alt in ipairs(type(d[2]) == "table" and d[2] or {}) do altToDungeon[alt] = areaId end
end

function DB.ParentZone(areaId)
    if type(areaId) ~= "number" or areaId <= 0 then return nil end
    local p = altToDungeon[areaId] or parentZone[areaId]
    if type(p) == "number" and p > 0 then return p end
    return areaId
end

-- Who drops an item, `limit` at most, those in the quest's own zone first (rare ones and elites
-- after the others): 36 kinds of mobs drop murloc eyes, and the first 8 in the list live in
-- Westfall and the Wetlands, not in Silverpine. As listed: dungeon quests, and things hundreds
-- of kinds of mobs drop (potions), where the zone says nothing.
local WORLD_DROP = 300
function DB.LivesIn(npc, zone)
    local spawns = zone and DB.Npc.spawns(npc)
    for z in pairs(type(spawns) == "table" and spawns or {}) do
        if DB.ParentZone(z) == zone then return true end
    end
    return false
end
local dropsNear = {}
function DB.DropsNear(itemId, zone, limit)
    local drops = DB.Item.npcDrops and DB.Item.npcDrops(itemId)
    if type(drops) ~= "table" then return {} end
    if #drops <= limit then return drops end
    zone = zone and #drops <= WORLD_DROP and not DB.IsDungeon(zone) and DB.ParentZone(zone) or nil
    local key = itemId .. ":" .. (zone or 0) .. ":" .. limit
    if dropsNear[key] then return dropsNear[key] end
    local out, rare, rest = {}, {}, {}
    for _, n in ipairs(drops) do
        local list = rest
        if zone and DB.LivesIn(n, zone) then list = (DB.Npc.rank(n) or 0) > 0 and rare or out end
        table.insert(list, n)
    end
    for _, more in ipairs({ rare, rest }) do
        for _, n in ipairs(more) do table.insert(out, n) end
    end
    for i = #out, limit + 1, -1 do out[i] = nil end
    dropsNear[key] = out
    return out
end

function DB.UiMapForArea(areaId)
    local m = areaId and areaToUiMap[areaId]
    if type(m) == "number" and m > 0 then return m end
    return nil
end

local areaByName -- built on first use: C_Map.GetAreaInfo needs a loaded client
function DB.AreaForUiMap(uiMapId)
    if not uiMapId then return nil end
    local a = uiMapToArea[uiMapId]
    if a then return a end
    -- Fall back to matching names (e.g. a map the data doesn't list)
    local info = C_Map and C_Map.GetMapInfo and C_Map.GetMapInfo(uiMapId)
    if not (info and info.name) then return nil end
    if not areaByName then
        areaByName = {}
        for areaId in pairs(areaToUiMap) do
            local name = C_Map.GetAreaInfo and C_Map.GetAreaInfo(areaId)
            if name and (not areaByName[name] or areaId < areaByName[name]) then areaByName[name] = areaId end
        end
    end
    return areaByName[info.name]
end

function DB.IsDungeon(areaId)
    return areaId ~= nil and (dungeons[areaId] ~= nil or altToDungeon[areaId] ~= nil)
end

-- The dungeon's main area id (its other areas, like Gnomeregan's 133, map to it), or nil
function DB.DungeonId(areaId)
    if areaId == nil then return nil end
    if dungeons[areaId] then return areaId end
    return altToDungeon[areaId]
end

-- Every area id of a dungeon with this one's name (Dire Maul: East, North and West)
function DB.DungeonGroup(areaId)
    local name = DB.DungeonName(areaId)
    local out = {}
    if not name then return out end
    for id, d in pairs(dungeons) do
        if type(d) == "table" and d[1] == name then table.insert(out, id) end
    end
    return out
end

-- The dungeon's name from the data, or nil
function DB.DungeonName(areaId)
    local d = dungeons[areaId] or dungeons[altToDungeon[areaId] or -1]
    return d and type(d[1]) == "string" and d[1] or nil
end

-- List of {zone, x, y} entrances, or nil
function DB.DungeonEntrance(areaId)
    local d = dungeons[areaId] or dungeons[altToDungeon[areaId] or -1]
    return d and type(d[4]) == "table" and d[4] or nil
end

-- Quests QuestieDB knows but that aren't in the game: Questie's own live list when Questie is
-- installed, plus the copy we ship (Data\Hidden.lua) for everyone else.
local questieCorrections
local function QuestieHidden()
    if not questieCorrections then
        local loader = _G.QuestieLoader
        if type(loader) ~= "table" or type(loader.ImportModule) ~= "function" then return nil end
        local ok, mod = pcall(loader.ImportModule, loader, "QuestieCorrections")
        if not ok or type(mod) ~= "table" then return nil end
        questieCorrections = mod
    end
    local t = questieCorrections.hiddenQuests
    return type(t) == "table" and t or nil
end

function DB.IsHidden(questId)
    if D.hidden and D.hidden[questId] then return true end
    local q = QuestieHidden()
    local v = q and q[questId]
    -- Questie marks some quests "HIDE_ON_MAP" only; those still exist
    return v ~= nil and v ~= false and v ~= "HIDE_ON_MAP"
end

----------------------------------------------------------------------------------------------
-- Player state helpers (reputation, skills, spells)
----------------------------------------------------------------------------------------------

-- Factions you haven't met yet start below neutral for these (same list Questie uses)
local STARTS_BELOW_NEUTRAL = { [87] = true, [576] = true, [910] = true, [941] = true, [970] = true, [978] = true, [1015] = true, [1171] = true }

local FACTION_STANDING = { -42000, -6000, -3000, 0, 3000, 9000, 21000, 42000 } -- hated..exalted lower bounds

-- Reputation points with a faction (0 = start of neutral), or nil if not known yet
local function ReputationValue(factionId)
    if C_Reputation and C_Reputation.GetFactionDataByID then
        local data = C_Reputation.GetFactionDataByID(factionId)
        if data and data.currentStanding then return data.currentStanding end
    end
    if GetFactionInfoByID then
        local name, _, standing, _, _, barValue = GetFactionInfoByID(factionId)
        if name and barValue then return barValue end
        if name and standing then return FACTION_STANDING[standing] end
    end
    return nil
end
DB.ReputationValue = ReputationValue

local function FactionValueOrDefault(factionId)
    local v = ReputationValue(factionId)
    if v then return v end
    return STARTS_BELOW_NEUTRAL[factionId] and -36000 or 0
end

local function FactionName(factionId)
    if C_Reputation and C_Reputation.GetFactionDataByID then
        local data = C_Reputation.GetFactionDataByID(factionId)
        if data and data.name then return data.name end
    end
    if GetFactionInfoByID then
        local name = GetFactionInfoByID(factionId)
        if name then return name end
    end
    return "faction #" .. tostring(factionId)
end

local function StandingName(value)
    local names = { "Hated", "Hostile", "Unfriendly", "Neutral", "Friendly", "Honored", "Revered", "Exalted" }
    local idx = 1
    for i, lower in ipairs(FACTION_STANDING) do if value >= lower then idx = i end end
    return names[idx]
end

-- Profession skill lines (ids used by the data) and their English names as a fallback
local SKILL_NAMES = {
    [129] = "First Aid", [164] = "Blacksmithing", [165] = "Leatherworking", [171] = "Alchemy",
    [182] = "Herbalism", [185] = "Cooking", [186] = "Mining", [197] = "Tailoring", [202] = "Engineering",
    [333] = "Enchanting", [356] = "Fishing", [393] = "Skinning", [762] = "Riding",
}

local function SkillRank(skillId)
    if C_SkillInfo and C_SkillInfo.GetNumSkillLines then
        for i = 1, C_SkillInfo.GetNumSkillLines() do
            local s = C_SkillInfo.GetSkillLineInfo(i)
            if s and not s.isHeader and (s.skillID == skillId or s.name == SKILL_NAMES[skillId]) then return s.rank end
        end
        return nil
    end
    if GetNumSkillLines and GetSkillLineInfo then
        local want = SKILL_NAMES[skillId] and (_G["PROFESSIONS_" .. SKILL_NAMES[skillId]:upper():gsub(" ", "_")] or SKILL_NAMES[skillId])
        for i = 1, GetNumSkillLines() do
            local name, isHeader, _, rank = GetSkillLineInfo(i)
            if not isHeader and name and (name == SKILL_NAMES[skillId] or name == want) then return rank end
        end
    end
    return nil
end

local function KnowsSpell(spellId)
    if IsPlayerSpell and IsPlayerSpell(spellId) then return true end
    if IsSpellKnown and IsSpellKnown(spellId) then return true end
    return false
end

local function IsCompleted(id)
    if C_QuestLog and C_QuestLog.IsQuestFlaggedCompleted then return C_QuestLog.IsQuestFlaggedCompleted(id) and true or false end
    if IsQuestFlaggedCompleted then return IsQuestFlaggedCompleted(id) and true or false end
    return false
end

local function IsOnQuest(id)
    if C_QuestLog and C_QuestLog.IsOnQuest then return C_QuestLog.IsOnQuest(id) and true or false end
    if C_QuestLog and C_QuestLog.GetLogIndexForQuestID then return C_QuestLog.GetLogIndexForQuestID(id) ~= nil end
    return false
end

----------------------------------------------------------------------------------------------
-- "Not offered" observations: when you talk to a quest giver who should offer a quest by our
-- data and doesn't, remember it. That catches anything the data can't know (server changes).
----------------------------------------------------------------------------------------------

local function NotOffered() return QuestweaverDB and QuestweaverDB.notOffered or nil end

function DB.MarkNotOffered(questId, npcName)
    if not QuestweaverDB then return end
    QuestweaverDB.notOffered = QuestweaverDB.notOffered or {}
    QuestweaverDB.notOffered[questId] = { level = UnitLevel("player"), npc = npcName, time = time() }
end

-- true when it had been marked
function DB.ClearNotOffered(questId)
    local t = NotOffered()
    if t and t[questId] then t[questId] = nil; return true end
    return false
end

----------------------------------------------------------------------------------------------
-- Can the player take this quest right now? (everything except prerequisites and level, which
-- Core checks itself). Returns ok, reason, skipped. "skipped" means you're already past it.
----------------------------------------------------------------------------------------------

function DB.CanTake(id)
    local Q = DB.Quest
    if DB.IsHidden(id) then return false, "removed or not available on this server" end

    -- Already past it in the chain
    local nextId = Q.nextQuestInChain(id)
    if nextId and (IsCompleted(nextId) or IsOnQuest(nextId)) then
        return false, "you already did the next quest in this chain", true
    end

    local maxLevel = Q.requiredMaxLevel(id)
    if maxLevel and UnitLevel("player") > maxLevel then
        return false, ("only up to level %d"):format(maxLevel)
    end

    local minRep = Q.requiredMinRep(id)
    if type(minRep) == "table" and minRep[1] then
        if FactionValueOrDefault(minRep[1]) < (minRep[2] or 0) then
            return false, ("needs %s with %s"):format(StandingName(minRep[2] or 0), FactionName(minRep[1]))
        end
    end
    local maxRep = Q.requiredMaxRep(id)
    if type(maxRep) == "table" and maxRep[1] then
        if FactionValueOrDefault(maxRep[1]) >= (maxRep[2] or 0) then
            return false, ("only below %s with %s"):format(StandingName(maxRep[2] or 0), FactionName(maxRep[1]))
        end
    end

    local skill = Q.requiredSkill(id)
    if type(skill) == "table" and skill[1] then
        local rank = SkillRank(skill[1])
        local skillName = SKILL_NAMES[skill[1]] or ("skill #" .. skill[1])
        if not rank then return false, ("needs %s"):format(skillName) end
        if rank < (skill[2] or 0) then return false, ("needs %s %d"):format(skillName, skill[2]) end
    end

    local spell = Q.requiredSpell(id)
    if spell then
        if spell > 0 and not KnowsSpell(spell) then return false, "needs a spell you don't know" end
        if spell < 0 and KnowsSpell(-spell) then return false, "not available once you know a certain spell" end
    end

    local untilDone = Q.availableUntilCompleted(id)
    if untilDone and IsCompleted(untilDone) then
        return false, "no longer offered after " .. (Q.name(untilDone) or "another quest"), true
    end
    local disabledBy = Q.disabledByQuest(id)
    if disabledBy and IsOnQuest(disabledBy) then
        return false, "not offered while you have " .. (Q.name(disabledBy) or "another quest")
    end

    -- What we saw ourselves at the quest giver
    -- (not for a quest on the way to a goal you chose: the giver may only have been hidden, like
    -- Magistrate Marduke, a ghost you see with the Spectral Essence on)
    local seen = NotOffered() and NotOffered()[id]
    if seen and (seen.level or 0) >= UnitLevel("player") and not (ns.QCB and ns.QCB.GoalNeeds and ns.QCB.GoalNeeds(id)) then
        return false, ("%s didn't offer it when you visited"):format(seen.npc or "The quest giver")
    end

    return true
end
