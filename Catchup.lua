-- Questweaver - catch-up guide generator
--
-- Turns the guide plan (quests you can't do in the loaded RestedXP guide, and quests it expects
-- you to already have) into a real RestedXP guide: accept / complete / turn in steps for the
-- prerequisite quests, with coordinates from Questweaver's own data, grouped by zone. When you
-- finish it, RestedXP loads your zone guide again (#next).

local ADDON, ns = ...
local QCB = ns.QCB
local ST = QCB.ST

local Catchup = {}
QCB.Catchup = Catchup

Catchup.GROUP = "Questweaver"
local get = QCB.get

local function Lib() return ns.DB end

local function RXP()
    local r = _G.RXP
    if type(r) == "table" and type(r.currentGuide) == "table" and type(r.GetGuideTable) == "function" then
        return r
    end
    return nil
end

function Catchup.IsCatchupGuide()
    local rxp = RXP()
    return rxp and rxp.currentGuide and rxp.currentGuide.group == Catchup.GROUP or false
end

----------------------------------------------------------------------------------------------
-- Locations
----------------------------------------------------------------------------------------------

-- { zone, x, y, name, id, kind } for an NPC or object, preferring a spawn in `preferZone`
local function EntityLoc(kind, id, preferZone)
    local lib = Lib()
    if not lib or not id then return nil end
    local entity = (kind == "npc") and lib.Npc or lib.Object
    local zone, x, y = QCB.SpawnIn(get(entity, "spawns", id), preferZone)
    return { kind = kind, id = id, name = get(entity, "name", id) or ("#" .. id), zone = zone, x = x, y = y }
end

local function StartLoc(qid, preferZone)
    local sb = get(Lib().Quest, "startedBy", qid)
    if type(sb) ~= "table" then return nil end
    if sb[1] and sb[1][1] then return EntityLoc("npc", sb[1][1], preferZone) end
    if sb[2] and sb[2][1] then return EntityLoc("object", sb[2][1], preferZone) end
    if sb[3] and sb[3][1] then
        return { kind = "item", id = sb[3][1], name = get(Lib().Item, "name", sb[3][1]) or "an item" }
    end
    return nil
end

local function EndLoc(qid, preferZone)
    local fb = get(Lib().Quest, "finishedBy", qid)
    if type(fb) ~= "table" then return nil end
    if fb[1] and fb[1][1] then return EntityLoc("npc", fb[1][1], preferZone) end
    if fb[2] and fb[2][1] then return EntityLoc("object", fb[2][1], preferZone) end
    return nil
end

-- Where you do the objectives, mob names to target, and how many objectives there are
local function ObjectiveInfo(qid, preferZone)
    local lib = Lib()
    local obj = get(lib.Quest, "objectives", qid) or {}
    local trigger = get(lib.Quest, "triggerEnd", qid)
    local count = #(obj[1] or {}) + #(obj[2] or {}) + #(obj[3] or {}) + (obj[4] and 1 or 0)
        + #(obj[5] or {}) + (type(obj[6]) == "number" and obj[6] or #(obj[6] or {})) + (trigger and 1 or 0)
    local loc, mobs, seen = nil, {}, {}
    local function addMob(npcId)
        local name = get(lib.Npc, "name", npcId)
        if name and not seen[name] and #mobs < 3 then seen[name] = true; table.insert(mobs, name) end
        if not loc then
            local l = EntityLoc("npc", npcId, preferZone)
            if l and l.zone then loc = l end
        end
    end
    for _, c in ipairs(obj[1] or {}) do addMob(c[1]) end
    for _, kc in ipairs(obj[5] or {}) do for _, n in ipairs(kc[1] or {}) do addMob(n) end end
    for _, it in ipairs(obj[3] or {}) do
        for _, n in ipairs(ns.DB.DropsNear(it[1], preferZone, 3)) do
            addMob(n)
        end
        if not loc then
            local objs = get(lib.Item, "objectDrops", it[1])
            if objs and objs[1] then
                local l = EntityLoc("object", objs[1], preferZone)
                if l and l.zone then loc = l end
            end
        end
    end
    if not loc then
        for _, o in ipairs(obj[2] or {}) do
            local l = EntityLoc("object", o[1], preferZone)
            if l and l.zone then loc = l; break end
        end
    end
    if not loc and type(trigger) == "table" then
        local zone, x, y = QCB.SpawnIn(trigger[2], preferZone)
        if zone then loc = { zone = zone, x = x, y = y, name = trigger[1] } end
    end

    -- Items you get by opening something in your bags (e.g. "A Small Pack"), and the item the
    -- quest giver hands you. Both go on RestedXP's Active Items button via .use.
    local useItems, seenItem = {}, {}
    local function addUse(itemId, opens)
        if itemId and itemId > 0 and not seenItem[itemId] then
            seenItem[itemId] = true
            table.insert(useItems, { id = itemId, name = get(lib.Item, "name", itemId) or ("item #" .. itemId), opens = opens })
        end
    end
    for _, it in ipairs(obj[3] or {}) do
        for _, container in ipairs(get(lib.Item, "itemDrops", it[1]) or {}) do addUse(container, true) end
    end
    addUse(get(lib.Quest, "sourceItemId", qid), false)

    local text = get(lib.Quest, "objectivesText", qid)
    text = type(text) == "table" and text[1] or nil
    if QCB.ZoneGuide and QCB.ZoneGuide.WithSources then mobs = QCB.ZoneGuide.WithSources(qid, mobs) end
    return loc, mobs, count, useItems, text
end

local function GotoLine(loc)
    if not loc or not loc.zone or not loc.x or loc.x < 0 or QCB.IsDungeon(loc.zone) then return nil end
    local uiMap = QCB.UiMapForArea(loc.zone)
    if not uiMap then return nil end
    return ("    .goto %d,%.2f,%.2f"):format(uiMap, loc.x, loc.y)
end

-- World position { cont, x, y } (in yards) for a place in our data, so distances work across
-- zones. nil when unknown (dungeons, items, missing coordinates).
local function MapToWorld(uiMap, x, y)
    if not (uiMap and x and y and C_Map and C_Map.GetWorldPosFromMapPos and CreateVector2D) then return nil end
    local ok, cont, pos = pcall(C_Map.GetWorldPosFromMapPos, uiMap, CreateVector2D(x, y))
    if not ok or not cont or type(pos) ~= "table" then return nil end
    local wx, wy = pos.x, pos.y
    if type(pos.GetXY) == "function" then wx, wy = pos:GetXY() end
    if type(wx) ~= "number" or type(wy) ~= "number" then return nil end
    return { cont = cont, x = wx, y = wy }
end

Catchup.MapToWorld = MapToWorld

function Catchup.WorldPos(loc)
    if not loc or not loc.zone or not loc.x or loc.x < 0 or not loc.y or QCB.IsDungeon(loc.zone) then return nil end
    return MapToWorld(QCB.UiMapForArea(loc.zone), loc.x / 100, loc.y / 100)
end

function Catchup.PlayerWorldPos()
    if not (C_Map and C_Map.GetBestMapForUnit and C_Map.GetPlayerMapPosition) then return nil end
    local uiMap = C_Map.GetBestMapForUnit("player")
    if not uiMap then return nil end
    local ok, p = pcall(C_Map.GetPlayerMapPosition, uiMap, "player")
    if not ok or not p then return nil end
    local x, y = p.x, p.y
    if type(p.GetXY) == "function" then x, y = p:GetXY() end
    return MapToWorld(uiMap, x, y)
end

-- Straight-line distance in yards; another continent counts as very far
function Catchup.Distance(a, b)
    if not a or not b then return nil end
    if a.cont ~= b.cont then return 1e5 end
    local dx, dy = a.x - b.x, a.y - b.y
    return math.sqrt(dx * dx + dy * dy)
end

-- RXP treats "--" as a comment and "," as an argument separator
local function Clean(s) return (tostring(s or ""):gsub("[\r\n|]", " "):gsub("%-%-", "-")) end
local function CleanArg(s) return (Clean(s):gsub(",", "")) end

----------------------------------------------------------------------------------------------
-- Flight paths (RestedXP's flight point data + your discovered flight paths)
----------------------------------------------------------------------------------------------

local function Faction() return UnitFactionGroup("player") end

-- RestedXP's flight point id for a zone (one per zone), or nil
function Catchup.FlightPointForZone(areaId)
    local rxp = RXP()
    local byZone = rxp and type(rxp.FPbyZone) == "table" and rxp.FPbyZone[Faction()]
    local uiMap = QCB.UiMapForArea(areaId)
    return byZone and uiMap and byZone[uiMap] or nil
end

function Catchup.KnowsFlightPoint(fpId)
    return fpId and type(RXPCData) == "table" and type(RXPCData.flightPaths) == "table"
        and RXPCData.flightPaths[fpId] and true or false
end

-- "Zoram'gar Outpost, Ashenvale" -> "Zoram'gar Outpost"
function Catchup.FlightPointName(fpId)
    local rxp = RXP()
    local db = rxp and type(rxp.FPDB) == "table" and rxp.FPDB[Faction()]
    local name = db and db[fpId] and db[fpId].name
    if type(name) ~= "string" then return nil end
    return name:match("^([^,]+)") or name
end

-- RestedXP matches .fly with a Lua pattern; keep only safe characters
function Catchup.FlyArg(name)
    return (tostring(name):gsub("[%(%)%.%[%]%*%+%?%^%$%%,|]", ""):gsub("%-%-", "-"))
end

-- The flight points you know in a zone: { { id, name, uiMap, mx, my, pos } }. RestedXP's zone
-- table doesn't have Forever's new zones (Mount Hyjal, Riverglades), so the flight paths your
-- character has discovered ("Summit of Eternity, Mount Hyjal") count too, matched by zone
-- name. Positions come from the game's own flight map.
local function SameZoneName(a, b)
    a, b = tostring(a or ""):lower(), tostring(b or ""):lower()
    if a == "" or b == "" then return false end
    return a == b or a:sub(1, #b) == b or b:sub(1, #a) == a
end

function Catchup.KnownFlightPoints(areaId)
    local list, seen = {}, {}
    if not areaId then return list end
    local function add(id, name)
        if id and not seen[id] and Catchup.KnowsFlightPoint(id) then
            seen[id] = true
            table.insert(list, { id = id, name = name })
        end
    end
    local paths = type(RXPCData) == "table" and type(RXPCData.flightPaths) == "table" and RXPCData.flightPaths or {}
    local rxpId = Catchup.FlightPointForZone(areaId)
    if rxpId then add(rxpId, Catchup.FlightPointName(rxpId) or paths[rxpId]) end
    local zoneName = QCB.ZoneName(areaId)
    for id, full in pairs(paths) do
        if type(full) == "string" then
            local zn = full:match(",%s*([^,]-)%s*$") or full
            if SameZoneName(zn, zoneName) then add(id, full:match("^([^,]+)") or full) end
        end
    end
    -- where they are, from the game's flight map
    local uiMap = QCB.UiMapForArea(areaId)
    if uiMap and #list > 0 and C_TaxiMap and type(C_TaxiMap.GetTaxiNodesForMap) == "function" then
        local ok, nodes = pcall(C_TaxiMap.GetTaxiNodesForMap, uiMap)
        if ok and type(nodes) == "table" then
            for _, node in ipairs(nodes) do
                for _, fp in ipairs(list) do
                    if fp.id == node.nodeID and node.position then
                        local x, y = node.position.x, node.position.y
                        if type(node.position.GetXY) == "function" then x, y = node.position:GetXY() end
                        if type(x) == "number" and type(y) == "number" then
                            fp.uiMap, fp.mx, fp.my = uiMap, x * 100, y * 100
                            fp.pos = MapToWorld(uiMap, x, y)
                        end
                    end
                end
            end
        end
    end
    return list
end

-- Of `list`, the flight point nearest to `pos` (or the first one when there's no position)
local function NearestFP(list, pos)
    local best, bestD
    for _, fp in ipairs(list) do
        local d = Catchup.Distance(pos, fp.pos) or 1e9
        if not best or d < bestD then best, bestD = fp, d end
    end
    return best
end

-- How to fly from one zone to another: { from = fp, to = fp, dest = name } or nil when you can't
-- (another continent, or you don't know a flight path at both ends). `fromPos` / `toPos` pick the
-- flight point nearest to where you are and to where you're going, when a zone has several.
function Catchup.FlightRoute(fromZone, toZone, fromPos, toPos)
    if not fromZone or not toZone or fromZone == toZone then return nil end
    if QCB.ContinentName(fromZone) ~= QCB.ContinentName(toZone) then return nil end
    local a = NearestFP(Catchup.KnownFlightPoints(fromZone), fromPos)
    local b = NearestFP(Catchup.KnownFlightPoints(toZone), toPos)
    if not a or not b or a.id == b.id then return nil end
    return { from = a, to = b, dest = b.name or Catchup.FlightPointName(b.id) }
end

-- The flight point name to fly to when going from one zone to another, or nil
function Catchup.FlightDest(fromZone, toZone, fromPos, toPos)
    local r = Catchup.FlightRoute(fromZone, toZone, fromPos, toPos)
    return r and r.dest or nil
end

-- Flight master NPCs per zone for your faction (from QuestieDB's NPC data), built once
local flightMasters
function Catchup.FlightMasters()
    if flightMasters then return flightMasters end
    flightMasters = {}
    local lib = Lib()
    local flag = lib and lib.Enum and lib.Enum.npcFlags and lib.Enum.npcFlags.FLIGHT_MASTER
    if not flag or not lib.Npc or not lib.Npc.GetAllIds then return flightMasters end
    local mine = (Faction() == "Horde") and "H" or "A"
    for _, id in ipairs(lib.Npc.GetAllIds()) do
        local flags = get(lib.Npc, "npcFlags", id)
        if flags and bit.band(flags, flag) ~= 0 then
            local friendly = get(lib.Npc, "friendlyToFaction", id)
            if type(friendly) == "string" and friendly:find(mine) then
                local zone = QCB.ParentZone(get(lib.Npc, "zoneID", id))
                if zone then
                    flightMasters[zone] = flightMasters[zone] or {}
                    table.insert(flightMasters[zone], id)
                end
            end
        end
    end
    return flightMasters
end

-- The flight master standing at a flight point: { loc, name } with loc = { zone, x, y } for the
-- arrow. QuestieDB's NPC when one is close to the flight point, else the flight point itself.
local function FlightMasterAt(zone, fp)
    local best, bestD
    for _, id in ipairs(Catchup.FlightMasters()[zone] or {}) do
        local l = EntityLoc("npc", id, zone)
        local d = l and l.zone and Catchup.Distance(fp.pos, Catchup.WorldPos(l))
        if d and (not bestD or d < bestD) then best, bestD = l, d end
    end
    if best and (not fp.pos or bestD < 150) then return best end
    if fp.mx then return { kind = "place", zone = zone, x = fp.mx, y = fp.my, name = "the flight master", uiMap = fp.uiMap } end
    return best
end

Catchup.FlightMasterAt = FlightMasterAt

-- The steps for getting from one zone to the next: fly when you know a flight path at both
-- ends, else a "Travel to" step that completes when you arrive (RestedXP's .zone). Returns
-- the lines, and where you land (world position) when it's a flight.
function Catchup.TravelSteps(fromZone, toZone, fromPos, toPos)
    local lines = {}
    local toMap = QCB.UiMapForArea(toZone)
    local toName = Clean(QCB.ZoneName(toZone))
    local r = Catchup.FlightRoute(fromZone, toZone, fromPos, toPos)
    if r and r.dest then
        local fm = FlightMasterAt(fromZone, r.from)
        table.insert(lines, "step")
        if fm then
            local go
            if fm.kind == "place" then
                go = ("    .goto %d,%.2f,%.2f"):format(fm.uiMap, fm.x, fm.y)
            else
                go = GotoLine(fm)
            end
            if go then table.insert(lines, go) end
            table.insert(lines, ("    >>Talk to |cRXP_FRIENDLY_%s|r at %s"):format(Clean(fm.name), Clean(r.from.name or "the flight point")))
        end
        table.insert(lines, ("    .fly %s >>Fly to %s (%s)"):format(Catchup.FlyArg(r.dest), Clean(r.dest), toName))
        if fm and fm.kind ~= "place" then table.insert(lines, "    .target " .. CleanArg(fm.name)) end
        return lines, r.to.pos or nil, true
    end
    if not toMap then return lines end
    local hint = ""
    if fromZone and QCB.ContinentName(fromZone) ~= QCB.ContinentName(toZone) then
        hint = " (take the boat or zeppelin)"
    elseif #Catchup.KnownFlightPoints(toZone) == 0 and Catchup.FlightPointForZone(toZone) then
        hint = " (you don't have the flight path there yet)"
    end
    table.insert(lines, "step")
    table.insert(lines, ("    .zone %d >>Travel to %s%s"):format(toMap, toName, hint))
    return lines
end

----------------------------------------------------------------------------------------------
-- Build
----------------------------------------------------------------------------------------------

local function InDungeon(qid)
    local q = QCB.quests and QCB.quests[qid]
    if q and q.zone and QCB.IsDungeon(q.zone) then return true end
    local loc = ObjectiveInfo(qid, q and q.zone)
    return loc and loc.zone and QCB.IsDungeon(loc.zone) or false
end

-- The "who/what to go to" line of an accept or turn-in step: talk to an NPC, or click an object.
-- For objects that only give their quest once you carry an item (e.g. the Locked Cabinet needs
-- the Dalson Cabinet Key), say which item and where it drops.
function Catchup.GiverLine(loc, questId, accepting)
    if not loc or not loc.name then return nil end
    if loc.kind == "object" then
        local need = accepting and QCB.StartNeedsItem and QCB.StartNeedsItem(questId)
        if need then
            return ("    >>Get |cRXP_LOOT_%s|r%s, then click |cRXP_PICK_%s|r"):format(Clean(need.name),
                need.from and (" (drops from |cRXP_ENEMY_" .. Clean(need.from) .. "|r)") or "", Clean(loc.name))
        end
        return ("    >>Click |cRXP_PICK_%s|r"):format(Clean(loc.name))
    end
    return ("    >>Talk to |cRXP_FRIENDLY_%s|r"):format(Clean(loc.name))
end

-- Shared with the zone guides (ZoneGuide.lua)
Catchup.EntityLoc, Catchup.GotoLine, Catchup.Clean, Catchup.CleanArg = EntityLoc, GotoLine, Clean, CleanArg
Catchup.InDungeon = InDungeon
Catchup.StartLoc, Catchup.EndLoc, Catchup.ObjectiveInfo = StartLoc, EndLoc, ObjectiveInfo

-- Returns { text, name, count, quests = {ids}, excluded = {{id, reason}}, targets = n }
function Catchup.Build(plan, origGroup, origName)
    local result = { quests = {}, excluded = {}, count = 0 }
    local include, ordered = {}, {}
    local function add(id)
        if not include[id] then include[id] = true; table.insert(ordered, id) end
    end

    -- 1) Which quests go in? Only up to the point where the zone guide takes over:
    --    - a quest the zone guide accepts itself: stop before it
    --    - a quest the zone guide completes / turns in: just get it into the log (and do the
    --      objectives if the guide only turns it in), then stop - the guide does the rest
    local tagsOf = plan.guideTags or {}
    local acceptOnly, noTurnin = {}, {}
    for _, rec in ipairs(plan.skip) do
        if not rec.passed and rec.unlock and #rec.unlock > 1 then
            local path = {}
            for _, id in ipairs(rec.unlock) do
                local t = tagsOf[id]
                if t and t.accept then break end
                table.insert(path, id)
                if t and (t.complete or t.turnin) then
                    if t.complete then acceptOnly[id] = true else noTurnin[id] = true end
                    break
                end
            end
            local blocked, reason
            for _, id in ipairs(path) do
                if InDungeon(id) then
                    blocked, reason = id, "needs the dungeon quest " .. QCB.QuestName(id)
                    break
                elseif QCB.Status(id) == ST.LOWLEVEL then
                    local q = QCB.quests[id]
                    blocked, reason = id, ("needs %s, which requires level %d"):format(QCB.QuestName(id), q and q.req or 0)
                    break
                end
            end
            if blocked then
                table.insert(result.excluded, { id = rec.id, reason = reason })
            else
                for _, id in ipairs(path) do add(id) end
            end
        elseif not rec.passed and not rec.alt then
            local why = "no way to unlock it is known"
            if rec.blocked then
                why = (rec.blocker and rec.blocker ~= rec.id)
                    and ("%s isn't offered to you (%s)"):format(QCB.QuestName(rec.blocker), rec.blocked)
                    or ("not offered to you (%s)"):format(rec.blocked)
            end
            table.insert(result.excluded, { id = rec.id, reason = why })
        end
    end
    local pickupOnly = acceptOnly
    for _, rec in ipairs(plan.pickup) do
        if not rec.passed then
            if InDungeon(rec.id) then
                table.insert(result.excluded, { id = rec.id, reason = "starts in a dungeon" })
            elseif QCB.Status(rec.id) == ST.LOWLEVEL then
                local q = QCB.quests and QCB.quests[rec.id]
                table.insert(result.excluded, { id = rec.id, reason = ("requires level %d"):format(q and q.req or 0) })
            else
                add(rec.id)
                pickupOnly[rec.id] = true -- the zone guide completes and turns it in
            end
        end
    end
    result.quests = ordered
    if #ordered == 0 then return result end

    -- 2) Tasks: accept / complete / turn in, each with a place
    local tasks = {}
    for _, id in ipairs(ordered) do
        local q = QCB.quests and QCB.quests[id]
        local pz = q and q.zone
        local onQuest = QCB.IsOnQuest(id)
        local objLoc, mobs, objCount, useItems, objText = ObjectiveInfo(id, pz)
        local t = {}
        if not onQuest then
            local s = StartLoc(id, pz)
            t.A = { id = id, kind = "A", loc = s, zone = s and QCB.ParentZone(s.zone) or pz }
            table.insert(tasks, t.A)
        end
        if not pickupOnly[id] then
            local done = onQuest and C_QuestLog and C_QuestLog.IsComplete and C_QuestLog.IsComplete(id)
            if objCount > 0 and not done then
                t.C = { id = id, kind = "C", loc = objLoc, zone = objLoc and QCB.ParentZone(objLoc.zone) or pz,
                        mobs = mobs, count = objCount, useItems = useItems, objText = objText }
                table.insert(tasks, t.C)
            end
            if not noTurnin[id] then
                local e = EndLoc(id, pz)
                t.T = { id = id, kind = "T", loc = e, zone = e and QCB.ParentZone(e.zone) or pz }
                table.insert(tasks, t.T)
            end
        end
        for _, task in pairs(t) do task.group = t end
    end

    -- 3) Order
    local emitted, turnedIn = {}, {}
    local function prereqsDone(id)
        local q = QCB.quests and QCB.quests[id]
        if not q then return true end
        local function done(p) return QCB.IsCompleted(p) or turnedIn[p] end
        for _, p in ipairs(q.preGroup or {}) do if not done(p) then return false end end
        if q.preSingle then
            for _, p in ipairs(q.preSingle) do if done(p) then return true end end
            return false
        end
        return true
    end
    local function ready(task)
        if emitted[task] then return false end
        local g = task.group
        if task.kind == "A" then return prereqsDone(task.id) end
        if g.A and not emitted[g.A] then return false end
        if task.kind == "T" and g.C and not emitted[g.C] then return false end
        return true
    end
    --    Route: finish one zone before leaving it, and inside it always go to the nearest thing
    --    you can do next. The next zone is the nearest one with something to do (same continent
    --    first). At the same spot: accept, then turn in, then objectives.
    for _, task in ipairs(tasks) do task.pos = Catchup.WorldPos(task.loc) end
    local PRIORITY = { A = 1, T = 2, C = 3 }
    local sequence = {}
    local curZone = QCB.PlayerZone()
    local curPos = Catchup.PlayerWorldPos()
    local function cost(task)
        local d = Catchup.Distance(curPos, task.pos)
        if not d then
            -- Unknown spot: an item you use from your bags costs nothing, anything else goes last
            d = (task.kind == "A" and task.loc and task.loc.kind == "item") and 0 or 1e6
        end
        return d + PRIORITY[task.kind]
    end
    while true do
        local avail = {}
        for _, task in ipairs(tasks) do if ready(task) then table.insert(avail, task) end end
        if #avail == 0 then break end
        local here = {}
        for _, task in ipairs(avail) do if task.zone == curZone then table.insert(here, task) end end
        if #here == 0 then
            -- Next zone: the nearest task elsewhere decides; without positions, the zone with
            -- the most to do
            local byZone, nearest, nearestD = {}, nil, nil
            for _, task in ipairs(avail) do
                local z = task.zone or 0
                byZone[z] = (byZone[z] or 0) + 1
                local d = Catchup.Distance(curPos, task.pos)
                if d and (not nearestD or d < nearestD) then nearest, nearestD = z, d end
            end
            local best = nearest
            if not best then
                local bestN = -1
                for z, n in pairs(byZone) do if n > bestN then best, bestN = z, n end end
            end
            -- If the guide flies you there, you start at that zone's flight master
            local route = curZone and best and Catchup.FlightRoute(curZone, best, curPos)
            if route and route.to.pos then curPos = route.to.pos end
            curZone = best
            for _, task in ipairs(avail) do if (task.zone or 0) == best then table.insert(here, task) end end
        end
        local task, taskCost
        for _, t in ipairs(here) do
            local c = cost(t)
            if not task or c < taskCost or (c == taskCost and t.id < task.id) then task, taskCost = t, c end
        end
        emitted[task] = true
        if task.kind == "T" then turnedIn[task.id] = true end
        if task.pos then curPos = task.pos end
        table.insert(sequence, task)
    end

    -- Quests that could never start (their prerequisite isn't in this catch-up guide, e.g. the
    -- zone guide hands it in later) are reported instead of silently dropped.
    local emittedQuest = {}
    for _, task in ipairs(sequence) do emittedQuest[task.id] = true end
    local kept = {}
    for _, id in ipairs(ordered) do
        if emittedQuest[id] then
            table.insert(kept, id)
        else
            local q = QCB.quests and QCB.quests[id]
            local firstUnmet
            for _, p in ipairs((q and (q.preGroup or q.preSingle)) or {}) do
                if not QCB.IsCompleted(p) and not turnedIn[p] then firstUnmet = p; break end
            end
            table.insert(result.excluded, { id = id, reason = firstUnmet
                and ("becomes available after %s (done later in the zone guide)"):format(QCB.QuestName(firstUnmet))
                or "its prerequisites can't be done from here" })
        end
    end
    result.quests = kept
    if #kept == 0 then return result end

    -- 4) Write the guide
    local faction = UnitFactionGroup("player")
    local name = "Catch-up: " .. Clean(origName)
    local lines = {
        "#forever",
        "#classic",
        "<< " .. faction,
        "#name " .. name,
        "#version " .. tostring(time() % 100000),
        "#group " .. Catchup.GROUP,
        "#next " .. tostring(origGroup):gsub("[\r\n]", "") .. "\\" .. tostring(origName):gsub("[\r\n]", ""),
        "",
    }
    local lastStep -- merge accept/turn in at the same NPC into one step
    local function step(task)
        local qname = Clean(QCB.QuestName(task.id))
        local loc = task.loc
        if (task.kind == "A" or task.kind == "T") and lastStep and loc and loc.kind == "npc"
            and lastStep.npc == loc.id then
            table.insert(lines, task.kind == "A" and ("    .accept %d >>Accept %s"):format(task.id, qname)
                or ("    .turnin %d >>Turn in %s"):format(task.id, qname))
            return
        end
        table.insert(lines, "step")
        local go = GotoLine(loc)
        if go then table.insert(lines, go) end
        if task.kind == "A" then
            if loc and loc.kind == "item" then
                table.insert(lines, ("    >>Get |cRXP_LOOT_%s|r and use it to start the quest"):format(Clean(loc.name)))
            elseif loc then
                table.insert(lines, Catchup.GiverLine(loc, task.id, true))
            end
            table.insert(lines, ("    .accept %d >>Accept %s"):format(task.id, qname))
        elseif task.kind == "C" then
            local opens = {}
            for _, u in ipairs(task.useItems or {}) do
                if u.opens then table.insert(opens, Clean(u.name)) end
            end
            local what
            if #task.mobs > 0 then
                what = "Kill/loot |cRXP_ENEMY_" .. Clean(table.concat(task.mobs, ", ")) .. "|r"
            elseif #opens > 0 then
                what = "Open |cRXP_LOOT_" .. table.concat(opens, ", ") .. "|r in your bags"
            elseif task.objText and task.objText ~= "" then
                what = Clean(task.objText)
            else
                what = "Do the objectives"
            end
            table.insert(lines, ("    >>%s for |cRXP_WARN_%s|r"):format(what, qname))
            for _, u in ipairs(task.useItems or {}) do
                table.insert(lines, ("    .use %d"):format(u.id))
            end
            for i = 1, task.count do
                table.insert(lines, ("    .complete %d,%d"):format(task.id, i))
            end
            for _, m in ipairs(task.mobs) do table.insert(lines, "    .mob " .. CleanArg(m)) end
        else
            if loc then table.insert(lines, Catchup.GiverLine(loc, task.id, false)) end
            table.insert(lines, ("    .turnin %d >>Turn in %s"):format(task.id, qname))
        end
        if loc and loc.kind == "npc" and task.kind ~= "C" then
            table.insert(lines, "    .target " .. CleanArg(loc.name))
            lastStep = { npc = loc.id }
        else
            lastStep = nil
        end
        result.count = result.count + 1
    end
    -- Travel between zones: fly when you know both flight paths, otherwise a "Travel to" step
    -- that completes when you arrive (RestedXP's .zone).
    local function Travel(fromZone, toZone, fromPos, toPos)
        local add, _, flew = Catchup.TravelSteps(fromZone, toZone, fromPos, toPos)
        for _, l in ipairs(add) do table.insert(lines, l) end
        if #add > 0 then result.count = result.count + 1 end
        if flew then result.flights = (result.flights or 0) + 1 end
    end

    local here, herePos = QCB.PlayerZone(), Catchup.PlayerWorldPos()
    for _, task in ipairs(sequence) do
        if task.zone and task.zone ~= here then
            Travel(here, task.zone, herePos, task.pos)
            here = task.zone
            lastStep = nil
        end
        step(task)
        if task.pos then herePos = task.pos end
    end

    result.text = table.concat(lines, "\n")
    result.name = name
    return result
end

----------------------------------------------------------------------------------------------
-- Load into RestedXP
----------------------------------------------------------------------------------------------

function Catchup.Load()
    local rxp = RXP()
    if not rxp or not _G.RXPGuides or not _G.RXPGuides.RegisterGuide then
        QCB.Print("RestedXP isn't loaded.")
        return
    end
    if Catchup.IsCatchupGuide() then
        QCB.Print("A Questweaver guide is already loaded. Finish it or switch back to your RestedXP guide first.")
        return
    end
    if not QCB.EnsureIndex() then return end
    local plan = QCB.Guide.Analyze()
    if not plan then return end
    local origGroup, origName = rxp.currentGuide.group, rxp.currentGuide.name
    local result = Catchup.Build(plan, origGroup, origName)
    if result.count == 0 then
        QCB.Print("Nothing to catch up on for " .. tostring(origName) .. ".")
        for _, ex in ipairs(result.excluded) do
            QCB.Print(("  Skip %s - %s"):format(QCB.QuestName(ex.id), ex.reason))
        end
        return
    end

    local savedName = rxp.currentGuideName -- RXP's parser overwrites this while reading a guide
    local ok, err = pcall(_G.RXPGuides.RegisterGuide, result.text)
    local guide = ok and rxp.GetGuideTable(Catchup.GROUP, result.name)
    if not guide then
        rxp.currentGuideName = savedName
        QCB.Print("RestedXP couldn't read the catch-up guide" .. ((not ok and err) and (": " .. tostring(err)) or "."))
        QuestweaverDB.debugCatchupText = result.text
        return
    end
    if type(RXPCData) == "table" and type(RXPCData.guideProgress) == "table" and guide.key then
        RXPCData.guideProgress[guide.key] = nil -- always start a fresh catch-up at step 1
    end
    QuestweaverDB.lastCatchupText = result.text
    rxp:LoadGuide(guide)

    -- This is a direct result of a click, so always confirm in chat
    QCB.Print(("Loaded |cffffd100%s|r: %d steps for %d quest(s)%s. RestedXP returns you to %s when you finish.")
        :format(result.name, result.count, #result.quests,
            (result.flights and result.flights > 0) and (", " .. result.flights .. " flight(s)") or "",
            tostring(origName)))
    if rxp.settings and rxp.settings.profile and rxp.settings.profile.enableFPAutomation == false then
        QCB.Print("Tip: turn on RestedXP's flight path automation so it picks the destination when you talk to a flight master.")
    end
    for _, ex in ipairs(result.excluded) do
        QCB.Print(("  Not included: %s - %s. Skip it in the zone guide."):format(QCB.QuestName(ex.id), ex.reason))
    end
end

-- After /reload the catch-up guide would be gone (it only lives in memory), and RestedXP would
-- show an empty guide. Re-register it before RestedXP restores the current guide.
local reg = CreateFrame("Frame")
reg:RegisterEvent("ADDON_LOADED")
reg:SetScript("OnEvent", function(self, _, name)
    if name ~= ADDON then return end
    self:UnregisterAllEvents()
    if not (QuestweaverDB and type(RXPCData) == "table" and RXPCData.currentGuideGroup == Catchup.GROUP
        and _G.RXPGuides and _G.RXPGuides.RegisterGuide) then return end
    -- the catch-up guide and the zone guide (ZoneGuide.lua), whichever exists
    for _, text in ipairs({ QuestweaverDB.lastCatchupText or false, QuestweaverDB.lastZoneGuideText or false }) do
        if text then pcall(_G.RXPGuides.RegisterGuide, text) end
    end
end)

-- Leave the catch-up guide early and go back to the zone guide
function Catchup.Return()
    local rxp = RXP()
    if not rxp or not Catchup.IsCatchupGuide() then return end
    local nextName = rxp.currentGuide.next
    if not nextName then return end
    local group, name = nextName:match("^(.+)\\(.+)$")
    local guide = group and rxp.GetGuideTable(group, name)
    if guide then rxp:LoadGuide(guide) else QCB.Print("Couldn't find " .. tostring(nextName) .. ".") end
end

-- Quick summary for the popup: how many quests the catch-up guide would cover
local previewKey, previewA, previewB
function Catchup.Preview(plan)
    local rxp = RXP()
    if not rxp or not plan then return 0, 0 end
    local key = tostring(rxp.currentGuide.name) .. "|" .. tostring(plan.current) .. "|" .. tostring(QCB.statusEpoch)
    if key == previewKey then return previewA, previewB end
    local ok, result = pcall(Catchup.Build, plan, rxp.currentGuide.group, rxp.currentGuide.name)
    if not ok or not result then return 0, 0 end
    previewKey, previewA, previewB = key, #result.quests, #result.excluded
    return previewA, previewB
end
