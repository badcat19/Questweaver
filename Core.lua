-- Questweaver - Core
-- Builds a zone -> quest chain index from QuestieDB's data (through DB.lua) and works out
-- the player's progress through every chain. Diagram.lua draws chains, UI.lua is the main
-- window, Guide.lua checks the RestedXP guide for quests you are missing.

local ADDON, ns = ...

local QCB = {}
ns.QCB = QCB
_G.Questweaver = QCB

-- Plain color textures: kept, so the dark look (Skin.lua) can turn them gray
QCB.fills = setmetatable({}, { __mode = "k" })
function QCB.Fill(tex, r, g, b, a)
    local c = QCB.fills[tex]
    if not c then c = {}; QCB.fills[tex] = c end
    c[1], c[2], c[3], c[4] = r, g, b, a or 1
    if QCB.Mono() and not tex.item then r, g, b = QCB.Skin.Gray(r, g, b) end
    tex:SetColorTexture(r, g, b, a or 1)
end
-- Is the dark look on?
function QCB.Mono() return QCB.Skin ~= nil and QCB.Skin.mono == true end

QCB.MEDIA = "Interface\\AddOns\\" .. ADDON .. "\\Media\\"
QCB.ICON = QCB.MEDIA .. "icon"      -- full icon with its gold ring (chat, titles, addon list)
QCB.EMBLEM = QCB.MEDIA .. "emblem"  -- the same without the ring, for round frames that have their own

local band = bit.band
local tinsert, tsort, tremove = table.insert, table.sort, table.remove

QCB.ST = {
    DONE = "done",          -- turned in
    SKIPPED = "skipped",    -- alternative / breadcrumb no longer needed
    READY = "ready",        -- in quest log, objectives complete
    ACTIVE = "active",      -- in quest log
    AVAILABLE = "available",-- can be picked up right now
    LOWLEVEL = "lowlevel",  -- prerequisites done, level too low
    LOCKED = "locked",      -- prerequisites missing
}
local ST = QCB.ST

QCB.quests = nil       -- [questId] = quest record (only quests this character can ever take)
QCB.chains = nil       -- array of chain records
QCB.zones = nil        -- array of { areaId, name, continent, chains = {...}, singles = {...} }
QCB.zoneById = nil

----------------------------------------------------------------------------------------------
-- Helpers
----------------------------------------------------------------------------------------------

-- Print: replies to something the player just did (slash command, button). Always shown.
function QCB.Print(msg)
    DEFAULT_CHAT_FRAME:AddMessage("|T" .. QCB.ICON .. ":0|t |cffe6b84cQuestweaver:|r " .. tostring(msg))
end

-- Notify: automatic messages nobody asked for. Only when the player opted in.
function QCB.Notify(msg)
    if QCB.db and QCB.db.chatMessages then QCB.Print(msg) end
end

function QCB.AlertSound()
    if QCB.db and QCB.db.sounds and SOUNDKIT and SOUNDKIT.RAID_WARNING then PlaySound(SOUNDKIT.RAID_WARNING) end
end

local DB = ns.DB
QCB.DB = DB

local function Lib()
    return DB
end

-- Safe field read: entity.field(id)
local function get(entity, field, id)
    if not entity then return nil end
    local fn = entity[field]
    if type(fn) ~= "function" then return nil end
    local ok, value = pcall(fn, id)
    if ok then return value end
    return nil
end
QCB.get = get

----------------------------------------------------------------------------------------------
-- Zones (QuestieDB zone data, see DB.lua)
----------------------------------------------------------------------------------------------

QCB.ParentZone = DB.ParentZone
QCB.UiMapForArea = DB.UiMapForArea
QCB.AreaForUiMap = DB.AreaForUiMap
QCB.IsDungeon = DB.IsDungeon
QCB.DungeonId, QCB.DungeonName, QCB.DungeonEntrance, QCB.DungeonGroup = DB.DungeonId, DB.DungeonName, DB.DungeonEntrance, DB.DungeonGroup

-- The dungeon a quest belongs to (its main area id), or nil: the data files it under the
-- dungeon, or its objectives are inside one. Quests filed under a dungeon whose own steps are
-- outside (talk to someone in Thunder Bluff) belong to it too: they're part of its chains.
local dungeonOf = {}
function QCB.DungeonOf(id)
    local d = dungeonOf[id]
    if d == nil then
        local q = QCB.quests and QCB.quests[id]
        d = q and q.zone and DB.DungeonId(q.zone)
        if not d and q and QCB.Catchup and QCB.Catchup.ObjectiveInfo then
            local loc = QCB.Catchup.ObjectiveInfo(id, q.zone)
            d = loc and loc.zone and DB.DungeonId(loc.zone)
        end
        dungeonOf[id] = d or false
    end
    return d or nil
end

function QCB.ZoneName(areaId)
    if not areaId then return "Unknown" end
    local name = C_Map and C_Map.GetAreaInfo and C_Map.GetAreaInfo(areaId)
    if not name or name == "" then
        local uiMap = QCB.UiMapForArea(areaId)
        local info = uiMap and C_Map.GetMapInfo(uiMap)
        name = info and info.name
    end
    return name or ("Zone " .. areaId)
end

local CONTINENT_TYPE = (Enum and Enum.UIMapType and Enum.UIMapType.Continent) or 2

function QCB.ContinentName(areaId)
    if QCB.IsDungeon(areaId) then return "Dungeons & Raids" end
    local uiMap = QCB.UiMapForArea(areaId)
    local guard = 0
    while uiMap and uiMap > 0 and guard < 10 do
        local info = C_Map.GetMapInfo(uiMap)
        if not info then break end
        if info.mapType == CONTINENT_TYPE then return info.name end
        uiMap = info.parentMapID
        guard = guard + 1
    end
    return "Other"
end

function QCB.PlayerZone()
    local uiMap = C_Map and C_Map.GetBestMapForUnit and C_Map.GetBestMapForUnit("player")
    return QCB.ParentZone(QCB.AreaForUiMap(uiMap))
end

----------------------------------------------------------------------------------------------
-- Index building
----------------------------------------------------------------------------------------------

local JUNK_PATTERNS = { "UNUSED", "DEPRECATED", "<NYI>", "<TXT>", "ZZOLD", "%[PH%]", "REUSEME" }

local function IsJunkName(name)
    if type(name) ~= "string" or name == "" then return true end
    if name:find("^%[") or name:find("^<") then return true end
    local upper = name:upper()
    for _, pattern in ipairs(JUNK_PATTERNS) do
        if upper:find(pattern) then return true end
    end
    return false
end

local function HiddenFilter()
    return DB.IsHidden
end

local function SpawnIn(spawns, preferredZone)
    if type(spawns) ~= "table" then return nil end
    if preferredZone then
        for zone, list in pairs(spawns) do
            if (zone == preferredZone or QCB.ParentZone(zone) == preferredZone) and list[1]
                and list[1][1] and list[1][1] >= 0 then
                return zone, list[1][1], list[1][2]
            end
        end
    end
    for zone, list in pairs(spawns) do
        if list[1] and list[1][1] and list[1][1] >= 0 then
            return zone, list[1][1], list[1][2]
        end
    end
    return nil
end

QCB.SpawnIn = SpawnIn

-- Race/class masks in the data go beyond 32 bits (Forever's new races), which bit.band can't
-- handle, so test bits with plain arithmetic (exact for numbers up to 2^53).
function QCB.HasAnyBit(mask, bits)
    for _, b in ipairs(bits) do
        if b > 0 and math.floor(mask / b) % 2 == 1 then return true end
    end
    return false
end

-- The race bit(s) quests use for the player's race. For the original races that's
-- 2^(raceID-1). Forever's new races use higher bits; we find them from the faction masks in
-- the data (all races of a faction minus the original ones).
local CLASSIC_RACE_MASK = { Alliance = 1 + 4 + 8 + 64, Horde = 2 + 16 + 32 + 128 }
function QCB.PlayerRaceBits()
    local _, _, raceId = UnitRace("player")
    if raceId and raceId >= 1 and raceId <= 8 then return { 2 ^ (raceId - 1) } end
    local faction = UnitFactionGroup("player")
    local masks = DB.Enum.factionRaceMasks or {}
    local function split(mask)
        local bits, b = {}, 1
        while mask > 0 and b <= 2 ^ 52 do
            if math.floor(mask / b) % 2 == 1 then table.insert(bits, b) end
            b = b * 2
        end
        return bits
    end
    local bits = split((masks[faction] or 0) - (CLASSIC_RACE_MASK[faction] or 0))
    if #bits == 0 then
        -- unknown: accept anything open to the player's faction
        bits = split(masks[faction] or 0)
    end
    return bits
end

function QCB.BuildIndex()
    local lib = Lib()
    if DB.problem then return false, DB.problem end
    if not lib or not lib.Quest or #lib.Quest.GetAllIds() == 0 then
        return false, "QuestieDB has no quest data - reinstall or update QuestieDB."
    end
    local Q, N, O = lib.Quest, lib.Npc, lib.Object

    local raceBits = QCB.PlayerRaceBits()
    local _, _, classId = UnitClass("player")
    local classBits = { classId and 2 ^ (classId - 1) or 0 }
    local isHidden = HiddenFilter()

    -- Pass 1: which quests can this character ever take?
    local quests = {}
    local notMine = {} -- quests in the game that are for another class or race: [id] = name
    for _, id in ipairs(Q.GetAllIds()) do
        local name = get(Q, "name", id)
        if not IsJunkName(name) and not isHidden(id) then
            local races = get(Q, "requiredRaces", id) or 0
            local classes = get(Q, "requiredClasses", id) or 0
            if (races == 0 or QCB.HasAnyBit(races, raceBits))
                and (classes == 0 or QCB.HasAnyBit(classes, classBits)) then
                quests[id] = {
                    id = id,
                    name = name,
                    level = get(Q, "questLevel", id) or 0,
                    req = get(Q, "requiredLevel", id) or 0,
                }
            else
                notMine[id] = name
            end
        end
    end

    -- Keeps the prerequisites this character can take. Also returns the first one that is for
    -- another class or race.
    local function eligible(list)
        if type(list) ~= "table" then return nil end
        local out, other
        for _, qid in ipairs(list) do
            if quests[qid] then
                out = out or {}
                tinsert(out, qid)
            elseif notMine[qid] and not other then
                other = qid
            end
        end
        return out, other
    end

    -- Pass 2: details, zone and links
    for id, q in pairs(quests) do
        local single, otherSingle = eligible(get(Q, "preQuestSingle", id))
        local group, otherGroup = eligible(get(Q, "preQuestGroup", id))
        q.preSingle, q.preGroup = single, group
        -- An earlier quest you must do is for another class or race: you can never take this one
        -- (all of a group are needed; one of a "single" list is enough)
        local blocker = otherGroup or (otherSingle and not single and otherSingle)
        if blocker then q.otherClassPre = notMine[blocker] or ("quest " .. blocker) end
        q.exclusive = eligible(get(Q, "exclusiveTo", id))
        local nextId = get(Q, "nextQuestInChain", id)
        q.next = (nextId and quests[nextId] and nextId ~= id) and nextId or nil
        local bc = get(Q, "breadcrumbForQuestId", id)
        q.breadcrumbFor = (bc and bc ~= 0 and quests[bc]) and bc or nil
        q.repeatable = band(get(Q, "specialFlags", id) or 0, 1) ~= 0
        q.startedBy = get(Q, "startedBy", id)

        local zoneOrSort = get(Q, "zoneOrSort", id)
        if type(zoneOrSort) == "number" and zoneOrSort > 0 then
            q.zone = QCB.ParentZone(zoneOrSort)
        else
            q.sort = zoneOrSort
            local sb = q.startedBy
            local npc = sb and sb[1] and sb[1][1]
            local obj = sb and sb[2] and sb[2][1]
            local z = (npc and get(N, "zoneID", npc)) or (obj and get(O, "zoneID", obj))
            if type(z) == "number" and z > 0 then q.zone = QCB.ParentZone(z) end
        end
    end

    -- Pass 3: link quests into chains (union-find) and record ordering prerequisites
    local parent = {}
    local function find(x)
        local p = parent[x]
        if p == nil or p == x then parent[x] = x; return x end
        local root = find(p)
        parent[x] = root
        return root
    end
    local function union(a, b)
        local ra, rb = find(a), find(b)
        if ra ~= rb then parent[ra] = rb end
    end
    local function addOrder(q, before)
        q.orderSet = q.orderSet or {}
        q.orderSet[before] = true
    end

    for id, q in pairs(quests) do
        find(id)
        for _, list in ipairs({ q.preSingle or {}, q.preGroup or {} }) do
            for _, pre in ipairs(list) do
                if pre ~= id then
                    union(id, pre)
                    addOrder(q, pre)
                end
            end
        end
        if q.next then
            union(id, q.next)
            addOrder(quests[q.next], id)
        end
        if q.breadcrumbFor then
            union(id, q.breadcrumbFor)
            addOrder(quests[q.breadcrumbFor], id)
        end
    end

    local groups = {}
    for id in pairs(quests) do
        local root = find(id)
        groups[root] = groups[root] or {}
        tinsert(groups[root], id)
    end

    -- Order a chain: topological by prerequisites, then by level.
    local function orderChain(list)
        local inSet, indeg, kids, depth = {}, {}, {}, {}
        for _, id in ipairs(list) do inSet[id] = true; indeg[id] = 0 end
        for _, id in ipairs(list) do
            for pre in pairs(quests[id].orderSet or {}) do
                if inSet[pre] then
                    indeg[id] = indeg[id] + 1
                    kids[pre] = kids[pre] or {}
                    tinsert(kids[pre], id)
                end
            end
        end
        local ready = {}
        for _, id in ipairs(list) do
            if indeg[id] == 0 then depth[id] = 0; tinsert(ready, id) end
        end
        local function cmp(a, b)
            if depth[a] ~= depth[b] then return depth[a] < depth[b] end
            if quests[a].level ~= quests[b].level then return quests[a].level < quests[b].level end
            return a < b
        end
        local out, placed = {}, {}
        while #ready > 0 do
            tsort(ready, cmp)
            local id = tremove(ready, 1)
            tinsert(out, id)
            placed[id] = true
            for _, kid in ipairs(kids[id] or {}) do
                depth[kid] = math.max(depth[kid] or 0, depth[id] + 1)
                indeg[kid] = indeg[kid] - 1
                if indeg[kid] == 0 then tinsert(ready, kid) end
            end
        end
        if #out < #list then -- cycle in data: append the rest by level
            local rest = {}
            for _, id in ipairs(list) do
                if not placed[id] then depth[id] = depth[id] or 0; tinsert(rest, id) end
            end
            tsort(rest, cmp)
            for _, id in ipairs(rest) do tinsert(out, id) end
        end
        return out, depth
    end

    -- Build chains and the zone index
    local chains, zoneById = {}, {}
    local function zoneEntry(areaId)
        local z = zoneById[areaId]
        if not z then
            z = { areaId = areaId, chains = {}, singles = {} }
            zoneById[areaId] = z
        end
        return z
    end

    for _, list in pairs(groups) do
        if #list >= 2 then
            local ordered, depth = orderChain(list)
            local chain = { quests = ordered, depth = depth, key = ordered[1] }
            local minL, maxL = 999, 0
            local zonesSeen = {}
            for _, id in ipairs(ordered) do
                local q = quests[id]
                q.chain = chain
                if q.level > 0 then
                    minL = math.min(minL, q.level)
                    maxL = math.max(maxL, q.level)
                end
                if q.zone and not zonesSeen[q.zone] then
                    zonesSeen[q.zone] = true
                    tinsert(zoneEntry(q.zone).chains, chain)
                end
            end
            chain.minLevel = (minL == 999) and 0 or minL
            chain.maxLevel = maxL
            local first, last = quests[ordered[1]].name, quests[ordered[#ordered]].name
            chain.title = (first == last) and first or (first .. "  >  " .. last)
            tinsert(chains, chain)
        else
            local q = quests[list[1]]
            if q.zone then tinsert(zoneEntry(q.zone).singles, q.id) end
        end
    end

    local zones = {}
    for areaId, z in pairs(zoneById) do
        z.name = QCB.ZoneName(areaId)
        z.continent = QCB.ContinentName(areaId)
        tsort(z.singles, function(a, b)
            if quests[a].level ~= quests[b].level then return quests[a].level < quests[b].level end
            return a < b
        end)
        tinsert(zones, z)
    end
    local continentOrder = { ["Eastern Kingdoms"] = 1, ["Kalimdor"] = 2, ["Dungeons & Raids"] = 3, ["Other"] = 9 }
    tsort(zones, function(a, b)
        local ca, cb = continentOrder[a.continent] or 5, continentOrder[b.continent] or 5
        if ca ~= cb then return ca < cb end
        if a.continent ~= b.continent then return a.continent < b.continent end
        return a.name < b.name
    end)

    QCB.quests, QCB.chains, QCB.zones, QCB.zoneById = quests, chains, zones, zoneById
    QCB.InvalidateStatus()
    return true
end

----------------------------------------------------------------------------------------------
-- Player progress
----------------------------------------------------------------------------------------------

local statusCache = {}

QCB.statusEpoch = 0
function QCB.InvalidateStatus()
    wipe(statusCache)
    QCB.statusEpoch = QCB.statusEpoch + 1
end

local function IsCompleted(id)
    if C_QuestLog and C_QuestLog.IsQuestFlaggedCompleted then
        return C_QuestLog.IsQuestFlaggedCompleted(id) and true or false
    elseif IsQuestFlaggedCompleted then
        return IsQuestFlaggedCompleted(id) and true or false
    end
    return false
end

local function IsOnQuest(id)
    if C_QuestLog then
        if C_QuestLog.IsOnQuest then return C_QuestLog.IsOnQuest(id) and true or false end
        if C_QuestLog.GetLogIndexForQuestID then return C_QuestLog.GetLogIndexForQuestID(id) ~= nil end
    end
    if GetQuestLogIndexByID then
        local index = GetQuestLogIndexByID(id)
        return index ~= nil and index > 0
    end
    return false
end

local function IsReadyToTurnIn(id)
    if C_QuestLog then
        if C_QuestLog.ReadyForTurnIn and C_QuestLog.ReadyForTurnIn(id) then return true end
        if C_QuestLog.IsComplete and C_QuestLog.IsComplete(id) then return true end
    end
    return false
end

QCB.IsCompleted = IsCompleted
QCB.IsOnQuest = IsOnQuest

local function PrereqsMet(q)
    if q.preGroup then
        for _, pre in ipairs(q.preGroup) do
            if not IsCompleted(pre) then return false end
        end
    end
    if q.preSingle then
        for _, pre in ipairs(q.preSingle) do
            if IsCompleted(pre) then return true end
        end
        return false
    end
    return true
end

-- Everything besides prerequisites and level: reputation, professions, max level, hidden
-- quests, "already past it" and what we saw at the quest giver. See DB.CanTake.
-- Returns ok, reasonText, skipped.
QCB.blockReason = {}
local function QuestieCheck(id)
    return DB.CanTake(id)
end

function QCB.Status(id)
    local cached = statusCache[id]
    if cached then return cached end
    local q = QCB.quests and QCB.quests[id]
    local status
    QCB.blockReason[id] = nil
    if IsCompleted(id) then
        status = ST.DONE
    elseif IsOnQuest(id) then
        status = IsReadyToTurnIn(id) and ST.READY or ST.ACTIVE
    elseif not q then
        -- not in our index (filtered/unknown)
        local ok, why, skipped = QuestieCheck(id)
        if ok == false and skipped then
            status = ST.SKIPPED
        elseif ok == false then
            status = ST.LOCKED
            QCB.blockReason[id] = why or "not available to you right now"
        else
            status = ST.AVAILABLE
        end
    else
        if q.exclusive then
            for _, other in ipairs(q.exclusive) do
                if IsCompleted(other) or IsOnQuest(other) then status = ST.SKIPPED; break end
            end
        end
        if not status and q.breadcrumbFor then
            local target = q.breadcrumbFor
            if IsCompleted(target) or IsOnQuest(target) then status = ST.SKIPPED end
        end
        if not status and q.otherClassPre then
            status = ST.LOCKED
            QCB.blockReason[id] = ("needs %s first, which is for another class or race"):format(q.otherClassPre)
        end
        if not status then
            if not PrereqsMet(q) then
                status = ST.LOCKED
            elseif UnitLevel("player") < (q.req or 0) then
                status = ST.LOWLEVEL
            else
                -- Prerequisites and level are fine; now reputation, professions, ...
                local ok, why, skipped = QuestieCheck(id)
                if ok == false and skipped then
                    status = ST.SKIPPED
                elseif ok == false then
                    status = ST.LOCKED
                    QCB.blockReason[id] = why or "not available to you right now"
                else
                    status = ST.AVAILABLE
                end
            end
        end
    end
    statusCache[id] = status
    return status
end

-- Returns done, total, nextQuestId, state ("complete" | "progress" | "available" | "later")
function QCB.ChainProgress(chain)
    local done, total, nextId, started = 0, 0, nil, false
    local nextRank = 99
    local rank = { [ST.READY] = 1, [ST.ACTIVE] = 2, [ST.AVAILABLE] = 3, [ST.LOWLEVEL] = 4 }
    for _, id in ipairs(chain.quests) do
        local s = QCB.Status(id)
        total = total + 1
        if s == ST.DONE then
            done = done + 1; started = true
        elseif s == ST.SKIPPED then
            done = done + 1
        else
            if s == ST.ACTIVE or s == ST.READY then started = true end
            local r = rank[s]
            if r and r < nextRank then nextRank, nextId = r, id end
        end
    end
    local state
    if done == total then
        state = "complete"
    elseif started then
        state = "progress"
    elseif nextId and QCB.Status(nextId) == ST.AVAILABLE then
        state = "available"
    else
        state = "later"
    end
    return done, total, nextId, state
end

----------------------------------------------------------------------------------------------
-- Quest giver location
----------------------------------------------------------------------------------------------

-- Returns { kind, id, name, zone, x, y, mapZone, mapX, mapY } or nil
function QCB.StarterInfo(id)
    local lib = Lib()
    local q = QCB.quests and QCB.quests[id]
    if not q then
        if not lib then return nil end
        local zoneOrSort = get(lib.Quest, "zoneOrSort", id)
        q = { startedBy = get(lib.Quest, "startedBy", id),
              zone = (type(zoneOrSort) == "number" and zoneOrSort > 0) and QCB.ParentZone(zoneOrSort) or nil }
    end
    local sb = q.startedBy
    if type(sb) ~= "table" then return nil end

    local function fromEntity(kind, entity, entityId)
        local name = get(entity, "name", entityId) or ("#" .. entityId)
        local zone, x, y = SpawnIn(get(entity, "spawns", entityId), q.zone)
        if not zone then
            local wps = get(entity, "waypoints", entityId)
            if type(wps) == "table" then
                for wz, paths in pairs(wps) do
                    if paths[1] and paths[1][1] then zone, x, y = wz, paths[1][1][1], paths[1][1][2]; break end
                end
            end
        end
        local info = { kind = kind, id = entityId, name = name, zone = zone, x = x, y = y }
        info.mapZone, info.mapX, info.mapY = zone, x, y
        -- Inside a dungeon: point the map at the entrance instead
        if zone and QCB.IsDungeon(zone) then
            local loc = DB.DungeonEntrance(zone)
            if type(loc) == "table" and loc[1] then
                info.mapZone, info.mapX, info.mapY = loc[1][1], loc[1][2], loc[1][3]
                info.inDungeon = true
            end
        end
        return info
    end

    if sb[1] and sb[1][1] then return fromEntity("npc", lib.Npc, sb[1][1]) end
    if sb[2] and sb[2][1] then return fromEntity("object", lib.Object, sb[2][1]) end
    if sb[3] and sb[3][1] then
        local itemId = sb[3][1]
        return { kind = "item", id = itemId, name = get(lib.Item, "name", itemId) or ("item #" .. itemId) }
    end
    return nil
end

-- Quests an object gives and takes back, whose only objective is an item (e.g. "Locked Away":
-- the Outhouse only opens with the Dalson Outhouse Key). You need the item before the object
-- offers the quest. Returns { name, from, have } or nil.
function QCB.StartNeedsItem(id)
    local lib = Lib()
    if not lib then return nil end
    local sb = get(lib.Quest, "startedBy", id)
    local fb = get(lib.Quest, "finishedBy", id)
    if type(sb) ~= "table" or (sb[1] and sb[1][1]) or not (sb[2] and sb[2][1]) then return nil end
    if type(fb) ~= "table" or not (fb[2] and fb[2][1] == sb[2][1]) then return nil end
    local obj = get(lib.Quest, "objectives", id)
    if type(obj) ~= "table" or not (obj[3] and obj[3][1]) then return nil end
    if (obj[1] and obj[1][1]) or (obj[2] and obj[2][1]) or (obj[5] and obj[5][1]) then return nil end
    local itemId = obj[3][1][1]
    local name = get(lib.Item, "name", itemId) or ("item #" .. tostring(itemId))
    local drops = get(lib.Item, "npcDrops", itemId)
    local from = type(drops) == "table" and drops[1] and get(lib.Npc, "name", drops[1]) or nil
    local count = (C_Item and C_Item.GetItemCount and C_Item.GetItemCount(itemId))
        or (GetItemCount and GetItemCount(itemId)) or 0
    local have = count > 0
    return { name = name, from = from, have = have }
end

function QCB.StarterText(id)
    local info = QCB.StarterInfo(id)
    if not info then return "Unknown start" end
    if info.kind == "item" then return "From item: " .. info.name end
    if not info.zone then return info.name end
    local where = QCB.ZoneName(QCB.ParentZone(info.zone) or info.zone)
    local text
    if info.x and info.x >= 0 then
        text = ("%s - %s (%.0f, %.0f)"):format(info.name, where, info.x, info.y)
    else
        text = ("%s - %s"):format(info.name, where)
    end
    local need = QCB.StartNeedsItem(id)
    if need and not need.have then text = text .. " - needs " .. need.name .. " first" end
    return text
end

-- What do you kill / loot for a quest? Returns { [npcId] = "reason text" }, { [objectId] = "reason" }
local targetCache = {}
function QCB.QuestTargets(id)
    if targetCache[id] then return targetCache[id].npcs, targetCache[id].objects end
    local lib = Lib()
    local npcs, objects = {}, {}
    local obj = lib and get(lib.Quest, "objectives", id)
    if type(obj) == "table" then
        for _, c in ipairs(obj[1] or {}) do
            if c[1] then npcs[c[1]] = "kill" end
        end
        for _, o in ipairs(obj[2] or {}) do
            if o[1] then objects[o[1]] = "use" end
        end
        for _, it in ipairs(obj[3] or {}) do
            local itemId = it[1]
            if itemId then
                local itemName = get(lib.Item, "name", itemId) or ("item #" .. itemId)
                for _, npcId in ipairs(get(lib.Item, "npcDrops", itemId) or {}) do
                    npcs[npcId] = "drops " .. itemName
                end
                for _, objId in ipairs(get(lib.Item, "objectDrops", itemId) or {}) do
                    objects[objId] = "contains " .. itemName
                end
            end
        end
        for _, kc in ipairs(obj[5] or {}) do
            for _, npcId in ipairs(kc[1] or {}) do npcs[npcId] = "kill" end
        end
    end
    targetCache[id] = { npcs = npcs, objects = objects }
    return npcs, objects
end

-- Shortest list of quests to do, in order, to unlock a locked quest (ending with the quest itself).
-- The first entry is something you can pick up (or already have). nil if no path is known.
local function CopySet(t) local c = {} for k in pairs(t) do c[k] = true end return c end

-- visiting: quests on the current recursion stack (cycle detection)
-- added:    quests already placed earlier in the path (shared prerequisites appear once)
local function UnlockPathRec(id, visiting, added, depth)
    if added[id] then return {} end
    if visiting[id] or depth > 50 then return nil end
    local q = QCB.quests and QCB.quests[id]
    local status = QCB.Status(id)
    -- Locked by something other than quests (reputation, profession, ...): can't unlock it here
    if status == ST.LOCKED and QCB.blockReason[id] then return nil end
    if not q or status ~= ST.LOCKED then
        added[id] = true
        return { id }
    end
    visiting[id] = true
    local path = {}
    local function append(sub)
        for _, x in ipairs(sub) do table.insert(path, x); added[x] = true end
    end
    for _, p in ipairs(q.preGroup or {}) do
        if not IsCompleted(p) then
            local sub = UnlockPathRec(p, visiting, added, depth + 1)
            if not sub then visiting[id] = nil; return nil end
            append(sub)
        end
    end
    if q.preSingle then
        local anyDone = false
        for _, p in ipairs(q.preSingle) do if IsCompleted(p) then anyDone = true; break end end
        if not anyDone then
            local best, bestAdded
            for _, p in ipairs(q.preSingle) do
                local branchAdded = CopySet(added)
                local sub = UnlockPathRec(p, visiting, branchAdded, depth + 1)
                if sub and (not best or #sub < #best) then best, bestAdded = sub, branchAdded end
            end
            if not best then visiting[id] = nil; return nil end
            for k in pairs(bestAdded) do added[k] = true end
            append(best)
        end
    end
    visiting[id] = nil
    table.insert(path, id)
    added[id] = true
    return path
end

function QCB.UnlockPath(id)
    return UnlockPathRec(id, {}, {}, 0)
end

-- The quests of id's chain that come after it (id first), and the chain's last quests among them
function QCB.ChainFrom(id)
    local q = QCB.quests and QCB.quests[id]
    if not (q and q.chain) then return { id }, { id } end
    local inChain = {}
    for _, c in ipairs(q.chain.quests) do inChain[c] = true end
    local function pres(c)
        local cq, out = QCB.quests[c], {}
        for _, l in ipairs({ cq and cq.preGroup or {}, cq and cq.preSingle or {} }) do
            for _, p in ipairs(l) do if inChain[p] then out[#out + 1] = p end end
        end
        return out
    end
    -- after[c]: c needs id first (through quests of the chain), or follows it by "next"
    local after = { [id] = true }
    local changed = true
    while changed do
        changed = false
        for _, c in ipairs(q.chain.quests) do
            if not after[c] then
                for _, p in ipairs(pres(c)) do if after[p] then after[c] = true; break end end
                if not after[c] then
                    for p in pairs(after) do
                        if QCB.quests[p] and QCB.quests[p].next == c then after[c] = true; break end
                    end
                end
                if after[c] then changed = true end
            end
        end
    end
    local list, needed = {}, {}
    for _, c in ipairs(q.chain.quests) do
        if after[c] then
            list[#list + 1] = c
            for _, p in ipairs(pres(c)) do needed[p] = true end
            local n = QCB.quests[c].next
            if n and n ~= c then needed[c] = needed[c] or (after[n] or false) end
        end
    end
    local ends = {}
    for _, c in ipairs(list) do if not needed[c] then ends[#ends + 1] = c end end
    if #ends == 0 then ends = { list[#list] } end
    return list, ends
end

-- First quest in the prerequisite tree that is blocked by something other than quests
-- (reputation, profession, ...). Returns questId, reason or nil.
function QCB.FindBlocker(id, seen)
    seen = seen or {}
    if seen[id] then return nil end
    seen[id] = true
    QCB.Status(id)
    if QCB.blockReason[id] then return id, QCB.blockReason[id] end
    local q = QCB.quests and QCB.quests[id]
    if not q then return nil end
    for _, list in ipairs({ q.preGroup or {}, q.preSingle or {} }) do
        for _, p in ipairs(list) do
            if not IsCompleted(p) then
                local b, why = QCB.FindBlocker(p, seen)
                if b then return b, why end
            end
        end
    end
    return nil
end

-- Quests you can accept and hand in on the spot (same NPC, only items to bring, or repeatable),
-- e.g. the cloth donation quests. A guide "turn in" step for these is never really missing.
local instantCache = {}
function QCB.InstantQuest(id)
    if instantCache[id] ~= nil then return instantCache[id] end
    local lib = Lib()
    local result = false
    if lib then
        local Q = lib.Quest
        if band(get(Q, "specialFlags", id) or 0, 1) ~= 0 then
            result = true
        else
            local sb, fb = get(Q, "startedBy", id), get(Q, "finishedBy", id)
            local sameNpc = false
            if type(sb) == "table" and type(fb) == "table" and sb[1] and fb[1] then
                for _, a in ipairs(sb[1]) do
                    for _, b in ipairs(fb[1]) do
                        if a == b then sameNpc = true end
                    end
                end
            end
            if sameNpc then
                local obj = get(Q, "objectives", id) or {}
                local onlyItems = not (obj[1] and #obj[1] > 0) and not (obj[2] and #obj[2] > 0)
                    and not (obj[5] and #obj[5] > 0) and not get(Q, "triggerEnd", id)
                result = onlyItems
            end
        end
    end
    instantCache[id] = result
    return result
end

function QCB.QuestName(id)
    local q = QCB.quests and QCB.quests[id]
    if q then return q.name end
    local lib = Lib()
    return (lib and get(lib.Quest, "name", id)) or ("Quest #" .. tostring(id))
end

----------------------------------------------------------------------------------------------
-- Show on map
----------------------------------------------------------------------------------------------

function QCB.ShowOnMap(id)
    local q = (QCB.quests and QCB.quests[id]) or { name = QCB.QuestName(id), level = 0 }
    local info = QCB.StarterInfo(id)
    if not info or not info.mapZone or not info.mapX or info.mapX < 0 then
        local how = (info and info.kind == "item") and (" It starts from an item: " .. info.name .. ".") or ""
        QCB.Print("No known map location for the quest giver of " .. q.name .. "." .. how)
        return
    end

    local uiMap = QCB.UiMapForArea(info.mapZone)
    if uiMap then
        local x, y = info.mapX / 100, info.mapY / 100
        -- 1) The game's own map pin (world map + minimap) and the tracking arrow
        pcall(function()
            if C_Map.CanSetUserWaypointOnMap and not C_Map.CanSetUserWaypointOnMap(uiMap) then return end
            if C_Map.SetUserWaypoint and UiMapPoint then
                C_Map.SetUserWaypoint(UiMapPoint.CreateFromCoordinates(uiMap, x, y))
                if C_SuperTrack and C_SuperTrack.SetSuperTrackedUserWaypoint then
                    C_SuperTrack.SetSuperTrackedUserWaypoint(true)
                end
            end
        end)
        -- 2) TomTom arrow if installed
        if _G.TomTom and _G.TomTom.AddWaypoint then
            pcall(_G.TomTom.AddWaypoint, _G.TomTom, uiMap, x, y, { title = q.name .. " (" .. info.name .. ")", persistent = false })
        end
        -- 3) Open the world map on that zone
        pcall(function()
            if WorldMapFrame then
                if not WorldMapFrame:IsShown() then
                    if ToggleWorldMap then ToggleWorldMap() else WorldMapFrame:Show() end
                end
                WorldMapFrame:SetMapID(uiMap)
            end
        end)
    end

    local extra = info.inDungeon and " (inside the dungeon - map shows the entrance)" or ""
    QCB.Print(("|cffffd100%s|r starts at %s%s"):format(q.name, QCB.StarterText(id), extra))
    local need = QCB.StartNeedsItem(id)
    if need then
        if need.have then
            QCB.Print(("You have the %s: use the %s to start it."):format(need.name, info.name))
        else
            QCB.Print(("The %s only offers this quest once you have the |cffffd100%s|r%s.")
                :format(info.name, need.name, need.from and (" (it drops from " .. need.from .. ")") or ""))
        end
    end
end

function QCB.ClearMapPins()
    if C_Map and C_Map.ClearUserWaypoint then pcall(C_Map.ClearUserWaypoint) end
end

----------------------------------------------------------------------------------------------
-- Events
----------------------------------------------------------------------------------------------

-- Real quest XP, learned as you play: the quest giver's window shows it, and the game says it
-- when you hand a quest in. Saved per quest with your level then; used where the quest data has
-- no XP figure (about a fifth of WoW Forever's quests), so the journey's guesses get replaced.
local learnXP = CreateFrame("Frame")
learnXP:RegisterEvent("QUEST_DETAIL")
learnXP:RegisterEvent("QUEST_TURNED_IN")
learnXP:SetScript("OnEvent", function(_, event, a1, a2)
    if not QuestweaverDB then return end
    local id, xp
    if event == "QUEST_TURNED_IN" then
        id, xp = a1, a2
    else
        id = GetQuestID and GetQuestID()
        xp = GetRewardXP and GetRewardXP()
    end
    if issecretvalue and (issecretvalue(id) or issecretvalue(xp)) then return end
    if type(id) ~= "number" or type(xp) ~= "number" or xp <= 0 then return end
    QuestweaverDB.learnedXP = QuestweaverDB.learnedXP or {}
    QuestweaverDB.learnedXP[id] = { xp = xp, level = UnitLevel("player") }
end)

-- A quest's real XP from what you've seen in game (full XP only: learned while it wasn't gray)
function QCB.LearnedXP(id)
    local l = QuestweaverDB and QuestweaverDB.learnedXP and QuestweaverDB.learnedXP[id]
    local q = QCB.quests and QCB.quests[id]
    if l and q and q.level and l.level <= q.level + 5 then return l.xp end
    return nil
end

local events = CreateFrame("Frame")
events:RegisterEvent("ADDON_LOADED")
events:RegisterEvent("PLAYER_LOGIN")
events:RegisterEvent("QUEST_TURNED_IN")
events:RegisterEvent("QUEST_ACCEPTED")
events:RegisterEvent("QUEST_REMOVED")
events:RegisterEvent("QUEST_LOG_UPDATE")
events:RegisterEvent("PLAYER_LEVEL_UP")

local pending = false
local function ScheduleRefresh()
    if pending then return end
    pending = true
    C_Timer.After(0.5, function()
        pending = false
        QCB.InvalidateStatus()
        if QCB.OnProgressChanged then QCB.OnProgressChanged() end
    end)
end

events:SetScript("OnEvent", function(_, event, arg1, arg2)
    if event == "ADDON_LOADED" then
        if arg1 == ADDON then
            QuestweaverDB = QuestweaverDB or {}
            local db = QuestweaverDB
            db.expanded = db.expanded or {}
            db.minimap = db.minimap or { hide = false }
            local defaults = {
                hideCompleted = false,
                showSingles = false,
                view = "diagram",        -- "diagram" | "list"
                guideCheck = true,       -- RestedXP guide check
                guideLookahead = 30,     -- guide steps to look ahead for "missing" quests
                popupOnGuideLoad = true, -- open the RestedXP check when a new guide loads
                chatMessages = false,    -- automatic chat messages (opt-in)
                sounds = false,          -- alert sounds (opt-in)
                weaponTips = false,      -- a line on the journey for very good quest weapons (opt-in)
                tooltipLines = false,    -- "Missing quest" line on mob tooltips (opt-in)
                targetWarning = false,   -- big on-screen warning when targeting such a mob (opt-in)
                zoneTips = false,        -- chat tips for non-guide quests in the zone (opt-in)
                itemTooltipLines = false, -- "keep / safe to delete" lines on item tooltips (opt-in)
                backgroundArt = true,    -- game art in the window's header and parchment behind content
                welcomeNewChars = true,  -- welcome window once for a new level 1 character
                journeyArrow = true,     -- the journey's arrow window
                journeyTargets = true,   -- the journey's active targets and quest items
                autoAccept = false,      -- accept journey quests automatically (opt-in)
                autoTurnIn = false,      -- turn in journey quests automatically (opt-in)
                autoFlight = false,      -- take the journey's flight automatically (opt-in)
                arrowColor = "gold",     -- journey arrow color
                journeyTrails = true,    -- learn the paths you walk (stays on your computer)
                targetsNames = false,    -- names with the journey targets (else on hover)
                journeyMapPin = false,   -- pin every journey step on the game map (opt-in)
            }
            for k, v in pairs(defaults) do
                if db[k] == nil then db[k] = v end
            end
            -- v3.1: nothing is added to the game's interface unless you open Questweaver.
            -- Drop the old popup settings and switch mob tooltip lines to opt-in once.
            if (db.settingsVersion or 0) < 31 then
                db.popupOnMissing, db.reopenButton, db.reopenPos = nil, nil, nil
                db.targetAlert = nil
                db.tooltipLines = false
            end
            -- v3.2: the RestedXP check opens again when a new guide loads (on by default)
            if (db.settingsVersion or 0) < 32 then
                db.popupOnGuideLoad = true
                db.settingsVersion = 32
            end
            QCB.db = db
        end
    elseif event == "PLAYER_LOGIN" then
        if QCB.OnLogin then QCB.OnLogin() end
    elseif event == "GOSSIP_SHOW" or event == "QUEST_GREETING" or event == "QUEST_DETAIL" then
        QCB.CheckQuestGiver(event)
    else
        if event == "QUEST_ACCEPTED" then
            local questId = arg2 or arg1 -- classic: (logIndex, questId); modern: (questId)
            if type(questId) == "number" then DB.ClearNotOffered(questId) end
        elseif event == "QUEST_TURNED_IN" then
            QCB.lastTurnIn = GetTime and GetTime() or time()
        end
        ScheduleRefresh()
    end
end)

----------------------------------------------------------------------------------------------
-- Quest givers: learn what they really offer
--
-- Our data says which NPC starts which quest. When you open a quest giver and a quest we think
-- you can take isn't in their list, the server must know something the data doesn't (Forever
-- changes, hidden requirements). Remember that so we stop sending you there; it's forgotten
-- when you level up or the quest shows up after all.
----------------------------------------------------------------------------------------------

events:RegisterEvent("GOSSIP_SHOW")
events:RegisterEvent("QUEST_GREETING")
events:RegisterEvent("QUEST_DETAIL")

local startsAt -- [npcId] = { questIds }
local function QuestsStartedBy(npcId)
    if not startsAt then
        startsAt = {}
        for id, q in pairs(QCB.quests or {}) do
            local sb = q.startedBy
            for _, n in ipairs(type(sb) == "table" and sb[1] or {}) do
                startsAt[n] = startsAt[n] or {}
                table.insert(startsAt[n], id)
            end
        end
    end
    return startsAt[npcId]
end

local lastListGuid

-- A unit's GUID, or nil when the game hides it from addons. WoW: Forever hands addons some
-- values as "secret" (unreadable); touching one as text is an error, so check first.
local function SafeGUID(unit)
    local ok, guid = pcall(UnitGUID, unit)
    if not ok or guid == nil then return nil end
    if issecretvalue and issecretvalue(guid) then return nil end
    if type(guid) ~= "string" then return nil end
    return guid
end

-- The NPC id of a unit ("npc", "target", "mouseover"), or nil (players, hidden values)
function QCB.NpcIdOf(unit)
    local guid = SafeGUID(unit)
    if not guid then return nil end
    local unitType, _, _, _, _, npcId = strsplit("-", guid)
    if unitType ~= "Creature" and unitType ~= "Vehicle" then return nil end
    return tonumber(npcId)
end

-- A key for this character that is always readable (GUID, else name and realm)
function QCB.CharacterKey()
    local guid = SafeGUID("player")
    if guid then return guid end
    local name = UnitName("player")
    local realm = GetRealmName and GetRealmName()
    if issecretvalue and (issecretvalue(name) or issecretvalue(realm)) then return "?" end
    return tostring(name) .. "-" .. tostring(realm)
end

----------------------------------------------------------------------------------------------
-- How you level: Questweaver's journey or RestedXP's guides (per character). Only a choice when
-- RestedXP is installed; the other one's buttons and windows stay out of the way.
----------------------------------------------------------------------------------------------

function QCB.HasRXP() return _G.RXPGuides ~= nil and type(_G.RXP) == "table" end

function QCB.GuideMode()
    if not QCB.HasRXP() then return "journey" end
    local key = QCB.CharacterKey()
    local chosen = QCB.db and QCB.db.guideMode and QCB.db.guideMode[key]
    if chosen == "rxp" or chosen == "journey" then return chosen end
    -- not chosen yet: the journey if this character ever used it, else RestedXP's guides
    local s = QuestweaverDB and QuestweaverDB.journey and QuestweaverDB.journey[key]
    if type(s) == "table" and (s.active or s.saved) then return "journey" end
    return "rxp"
end

function QCB.UseJourney() return QCB.GuideMode() == "journey" end
function QCB.UseRXP() return QCB.GuideMode() == "rxp" end

function QCB.SetGuideMode(mode, quiet)
    if mode ~= "rxp" and mode ~= "journey" then return end
    if mode == "rxp" and QCB.Journey and QCB.Journey.IsActive() then QCB.Journey.Pause() end
    QCB.db.guideMode = QCB.db.guideMode or {}
    QCB.db.guideMode[QCB.CharacterKey()] = mode
    if not quiet then
        QCB.Print(mode == "rxp" and "You level with RestedXP's guides: Questweaver shows what your guide is missing. (Options to change.)"
            or "You level with Questweaver's journey. (Options to change.)")
    end
    -- one guide at a time: choosing the journey puts it on (your saved route, else a new one) and
    -- RestedXP's windows away; choosing RestedXP paused the journey above and brings them back
    local J = QCB.Journey
    if mode == "journey" and J and not J.IsActive() then
        local saved = J.State().saved
        if type(saved) == "table" and type(saved.steps) == "table" and #saved.steps > 0 then
            J.State().active = true
            pcall(J.Resume)
            if J.ShowTracker then pcall(J.ShowTracker, true) end
        else
            pcall(J.Start)
        end
    end
    if QCB.QuietRXP then pcall(QCB.QuietRXP) end
    if QCB.Guide and QCB.Guide.Update then pcall(QCB.Guide.Update, true) end
    if QCB.Refresh then pcall(QCB.Refresh) end
    if QCB.OnGuideModeChanged then pcall(QCB.OnGuideModeChanged) end
end

-- While you level with the journey, RestedXP's windows (guide, steps, arrow, Active Targets) stay hidden (two
-- guides at once only confuse); they come back when you choose RestedXP.
local RXP_FRAMES = { "RXPFrame", "RXPG_ARROW", "RXPActivePartyStepsFrame" }
local rxpHidden, rxpHooked = {}, {}
local function RXPWindows()
    local list = {}
    for _, name in ipairs(RXP_FRAMES) do
        if _G[name] and _G[name].Hide then table.insert(list, _G[name]) end
    end
    local me = UnitName and UnitName("player")
    if me and _G["RXPActiveStepsFrame" .. me] then table.insert(list, _G["RXPActiveStepsFrame" .. me]) end
    local v2 = _G.RXPV2GuideWindow
    if type(v2) == "table" and v2.frame then table.insert(list, v2.frame) end
    -- every window RestedXP lists as its own (Active Targets, the item button, level splits...)
    local rxp = _G.RXP
    if type(rxp) == "table" and type(rxp.enabledFrames) == "table" then
        local have = {}
        for _, fr in ipairs(list) do have[fr] = true end
        for _, fr in pairs(rxp.enabledFrames) do
            if type(fr) == "table" and fr.Hide and not have[fr] then have[fr] = true; table.insert(list, fr) end
        end
    end
    return list
end
local function QuietWanted()
    return QCB.HasRXP() and QCB.UseJourney()
end
function QCB.QuietRXP()
    if InCombatLockdown and InCombatLockdown() then return end
    local want = QuietWanted()
    for _, fr in ipairs(RXPWindows()) do
        if want then
            if not rxpHooked[fr] then
                rxpHooked[fr] = true
                fr:HookScript("OnShow", function(self)
                    if QuietWanted() and not (InCombatLockdown and InCombatLockdown()) then
                        rxpHidden[self] = true
                        self:Hide()
                    end
                end)
            end
            if fr:IsShown() then rxpHidden[fr] = true; pcall(fr.Hide, fr) end
        elseif rxpHidden[fr] then
            rxpHidden[fr] = nil
            pcall(fr.Show, fr)
        end
    end
end
if C_Timer and C_Timer.NewTicker then C_Timer.NewTicker(3, function() pcall(QCB.QuietRXP) end) end

local TURNIN_GRACE = 20 -- seconds after a hand-in when "not offered" isn't trusted
function QCB.CheckQuestGiver(event)
    if not QCB.quests then return end
    QCB.InvalidateStatus() -- a turn-in at this NPC may have just changed what's available
    local npcId = QCB.NpcIdOf("npc")
    if not npcId then return end
    local guid = npcId
    local list = QuestsStartedBy(npcId)
    if not list then return end

    local ids, titles = {}, {}
    if event == "GOSSIP_SHOW" then
        if not (C_GossipInfo and C_GossipInfo.GetAvailableQuests) then return end
        for _, q in ipairs(C_GossipInfo.GetAvailableQuests() or {}) do
            if q.questID then ids[q.questID] = true end
            if q.title then titles[q.title] = true end
        end
        for _, q in ipairs(C_GossipInfo.GetActiveQuests and C_GossipInfo.GetActiveQuests() or {}) do
            if q.questID then ids[q.questID] = true end
        end
        lastListGuid = guid
        -- something to talk about first (Magistrate Marduke): the quest may come after it, so
        -- this visit tells us nothing about what he offers
        if C_GossipInfo.GetOptions and #(C_GossipInfo.GetOptions() or {}) > 0 then return end
    elseif event == "QUEST_GREETING" then
        for i = 1, (GetNumAvailableQuests and GetNumAvailableQuests() or 0) do
            local t = GetAvailableTitle(i)
            if t then titles[t] = true end
        end
        lastListGuid = guid
    else -- QUEST_DETAIL: only meaningful when the NPC opened a quest directly (no list first)
        if guid == lastListGuid then return end
        local id = GetQuestID and GetQuestID()
        if not id or id == 0 then return end
        ids[id] = true
    end

    -- right after a hand-in the NPC's list can still be the one from before it: Shadow Priest
    -- Sarvis's list without The Mindless Ones while Rude Awakening was being handed in (Deathknell,
    -- 2026-12-11) dropped the whole valley. What's there still counts; nothing is marked missing.
    local now = GetTime and GetTime() or time()
    local justHandedIn = QCB.lastTurnIn and (now - QCB.lastTurnIn) < TURNIN_GRACE

    local greenRange = GetQuestGreenRange and GetQuestGreenRange() or 8
    local npcName = UnitName("npc")
    if issecretvalue and issecretvalue(npcName) then npcName = nil end
    local changed, back = false, nil
    for _, qid in ipairs(list) do
        if ids[qid] or titles[QCB.QuestName(qid)] then
            if DB.ClearNotOffered(qid) then back = back or {}; table.insert(back, qid) end
        else
            local q = QCB.quests[qid]
            local trivial = q and (UnitLevel("player") - (q.level or 0)) > greenRange -- may be hidden as "trivial"
            if q and not q.repeatable and not trivial and not justHandedIn and QCB.Status(qid) == ST.AVAILABLE then
                DB.MarkNotOffered(qid, npcName)
                changed = true
            end
        end
    end
    if changed then ScheduleRefresh() end
    -- offered after all (marked missing on an earlier visit): the journey takes it back
    if back and QCB.Journey and QCB.Journey.OfferedAgain then QCB.Journey.OfferedAgain(back) end
end

-- /qw status: everything needed to diagnose "it doesn't work for me" from a chat screenshot
function QCB.PrintStatus()
    local function count(t) local n = 0 for _ in pairs(t or {}) do n = n + 1 end return n end
    local version = (C_AddOns and C_AddOns.GetAddOnMetadata and C_AddOns.GetAddOnMetadata(ADDON, "Version"))
        or (GetAddOnMetadata and GetAddOnMetadata(ADDON, "Version")) or "?"
    QCB.Print(("Status - version %s, data from %s (%d quests, %d for this character)"):format(version, DB.SourceText(),
        #DB.Quest.GetAllIds(), count(QCB.quests)))
    if DB.problem then QCB.Print("|cffff4040" .. DB.problem .. "|r") end
    if QCB.Settings and QCB.Settings.StatusText then QCB.Print("Settings: " .. QCB.Settings.StatusText()) end

    local raceName, raceFile, raceId = UnitRace("player")
    local className = UnitClass("player")
    local bits = {}
    for _, b in ipairs(QCB.PlayerRaceBits()) do table.insert(bits, ("2^%d"):format(math.floor(math.log(b) / math.log(2) + 0.5))) end
    QCB.Print(("Character: %s %s (race id %s, %s), level %d, %s; race bits %s")
        :format(tostring(raceName), tostring(className), tostring(raceId), tostring(raceFile), UnitLevel("player"),
            tostring(UnitFactionGroup("player")), table.concat(bits, "+")))

    local ok, err
    if QCB.EnsureIndex then ok, err = QCB.EnsureIndex() end
    if QCB.quests then
        QCB.Print(("Quest index: %d quests for this character, %d chains, %d zones"):format(count(QCB.quests), #(QCB.chains or {}), #(QCB.zones or {})))
    else
        QCB.Print("Quest index: NOT built" .. (err and (" - " .. tostring(err)) or ""))
    end

    local rxp = _G.RXP
    if type(rxp) ~= "table" then
        QCB.Print("RestedXP: not found (the global RXP table is missing)")
    elseif type(rxp.currentGuide) ~= "table" then
        QCB.Print("RestedXP: loaded, but no guide is active")
    else
        local g = rxp.currentGuide
        local okStep, step = pcall(rxp.GetGuideProgress)
        QCB.Print(("RestedXP: guide \"%s\" (group \"%s\"), %d steps, at step %s; guide check %s")
            :format(tostring(g.name), tostring(g.group), type(g.steps) == "table" and #g.steps or -1,
                okStep and tostring(step) or "?", QCB.db.guideCheck and "on" or "OFF"))
        local quests = 0
        for _, s in ipairs(type(g.steps) == "table" and g.steps or {}) do
            for _, e in ipairs(type(s.elements) == "table" and s.elements or {}) do
                if e.questId and (e.tag == "accept" or e.tag == "complete" or e.tag == "turnin") then quests = quests + 1 end
            end
        end
        QCB.Print(("RestedXP: %d accept/complete/turn-in steps found in the guide"):format(quests))
        if QCB.Guide and QCB.Guide.Analyze then
            local okPlan, plan = pcall(QCB.Guide.Analyze)
            if okPlan and plan then
                QCB.Print(("Plan: %d can't do, %d never picked up, %d on track, %d done; button count %d")
                    :format(#plan.skip, #plan.pickup, plan.okCount, plan.doneCount, QCB.Guide.PendingCount()))
            else
                QCB.Print("Plan: error - " .. tostring(plan))
            end
        end
    end
end

SLASH_QUESTWEAVER1 = "/qw"
SLASH_QUESTWEAVER2 = "/questweaver"
SLASH_QUESTWEAVER3 = "/chains"
SlashCmdList.QUESTWEAVER = function(msg)
    msg = (msg or ""):lower():match("^%s*(.-)%s*$")
    local db = QCB.db
    if msg == "clear" then
        QCB.ClearMapPins()
        QCB.Print("Map pins cleared.")
    elseif msg == "rebuild" then
        QCB.quests = nil
        if QCB.Toggle then QCB.Toggle(true) end
    elseif msg == "minimap" then
        db.minimap.hide = not db.minimap.hide
        if QCB.UpdateMinimapButton then QCB.UpdateMinimapButton() end
    elseif msg == "guide" then
        if QCB.Guide then QCB.Guide.TogglePanel() end
    elseif msg == "plan" then
        if QCB.Guide then QCB.Guide.OpenPlan() end
    elseif msg == "bags" or msg == "items" then
        if QCB.EnsureIndex and QCB.EnsureIndex() then
            QCB.searchText = nil
            db.lastZone = "bags"
            QCB.Toggle(true)
        end
    elseif msg == "welcome" then
        if QCB.Welcome then QCB.Welcome.Show() end
    elseif msg == "journey" then
        if QCB.Journey then
            if QCB.Journey.IsActive() then QCB.Journey.ShowTracker(true) else QCB.Journey.Start() end
        end
    elseif msg == "journey off" or msg == "journey pause" then
        if QCB.Journey then QCB.Journey.Pause() end
    elseif msg == "endgame" or msg == "attune" or msg == "keys" then
        -- /qw endgame: keys, attunements, Tier 0 and Tier 0.5
        if QCB.OpenView then QCB.OpenView("endgame") end
    elseif msg == "dungeon" or msg == "dungeons" or msg:match("^dungeons? ") then
        -- /qw dungeon: the dungeons for your level; /qw dungeon <name>: add it (again: take it out)
        local J = QCB.Journey
        if not (J and QCB.EnsureIndex and QCB.EnsureIndex()) then return end
        local want = msg:match("^dungeons?%s+(.+)$")
        local list = J.DungeonsForLevel()
        if not want then
            if #list == 0 then QCB.Print("No dungeon quests for your level right now.") end
            for _, d in ipairs(list) do
                QCB.Print(("%s  (level %d-%d, %d quests)%s"):format(d.name, d.lo, d.hi, d.quests,
                    J.IsDungeonGoal(d.id) and "  in your journey" or ""))
            end
            if #list > 0 then QCB.Print("/qw dungeon <name> adds one to your journey (again: takes it out).") end
            return
        end
        for _, d in ipairs(list) do
            if d.name:lower():find(want, 1, true) then
                if J.IsDungeonGoal(d.id) then
                    J.RemoveDungeon(d.id)
                    QCB.Print("Taken out of your journey: " .. d.name)
                else
                    J.AddDungeon(d.id)
                end
                if QCB.Refresh then QCB.Refresh() end
                return
            end
        end
        QCB.Print(("No dungeon for your level matches \"%s\". /qw dungeon lists them."):format(want))
    elseif msg == "share" then
        if QCB.Share then QCB.Share.Show() end
    elseif msg == "report" then
        if QCB.Share then QCB.Share.ShowReportMenu() end
    elseif msg == "discord" then
        if QCB.Share then QCB.Share.ShowDiscord() end
    elseif msg == "coffee" or msg == "support" or msg == "donate" then
        if QCB.Share then QCB.Share.ShowCoffee() end
    elseif msg == "selftest" then
        if QCB.SelfTest then QCB.SelfTest.Run() end
    elseif msg == "status" then
        QCB.PrintStatus()
    elseif msg == "export" and QCB.Export then
        -- developer tool (Dev\Export.lua), only present in development builds
        QCB.Export.Run()
    elseif msg == "catchup" then
        if QCB.Catchup then QCB.Catchup.Load() end
    elseif msg == "back" then
        if QCB.Catchup then QCB.Catchup.Return() end
    elseif msg == "zoneguide" or msg == "zone guide" then
        if QCB.ZoneGuide and QCB.EnsureIndex and QCB.EnsureIndex() then QCB.ZoneGuide.Load(QCB.PlayerZone()) end
    elseif msg == "guide off" or msg == "guide on" then
        db.guideCheck = (msg == "guide on")
        QCB.Print("RestedXP guide check " .. (db.guideCheck and "enabled." or "disabled."))
        if QCB.Guide then QCB.Guide.Update(true) end
    elseif msg == "target" then
        db.targetWarning = not db.targetWarning
        QCB.Print("On-screen target warnings " .. (db.targetWarning and "enabled." or "disabled."))
    elseif msg == "settings" or msg == "config" or msg == "options" then
        if QCB.Settings then QCB.Settings.Toggle() end
    elseif msg == "help" then
        QCB.Print("/qw journey - your personal guide  |  /qw journey off - pause it  |  /qw report, /qw share - help us fix steps")
        QCB.Print("/qw dungeon - dungeons for your level  |  /qw dungeon <name> - add one to your journey")
        QCB.Print("/qw endgame - keys, attunements, Tier 0 and Tier 0.5")
        QCB.Print("/qw - quest chains  |  /qw guide - guide popup  |  /qw plan - full guide plan  |  /qw settings")
        QCB.Print("/qw catchup - load catch-up guide  |  /qw back - back to zone guide  |  /qw clear - remove map pins")
        QCB.Print("/qw zoneguide - RestedXP guide for all quests in the zone you're in")
        QCB.Print("/qw bags - which quest items in your bags you still need  |  /qw welcome - the welcome window")
        QCB.Print("/qw status - diagnostics to send when something doesn't work  |  /qw selftest - test everything, then /reload")
        QCB.Print("/qw discord - the Questweaver Discord link (help, bugs, trails, ideas)  |  /qw coffee - say thanks")
    else
        if QCB.Toggle then QCB.Toggle() end
    end
end
