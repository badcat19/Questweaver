-- Questweaver - journey tracker
-- The window you see while playing. On top, the step you're on: who to talk to, what to accept
-- or turn in, every kill/loot count, with distance and an arrow. Below it, the steps after it
-- in a list you can scroll. Steps at the same NPC are one step. Drag it anywhere, resize it
-- from the corner, lock it in place. Only shown while a journey is active.

local ADDON, ns = ...
local QCB = ns.QCB
local Journey = QCB.Journey

local GOLD = "|cffe6b84c"
local GREEN = "|cff40ff40"
local GREY = "|cff9c8f76"
local DEFAULT_W, DEFAULT_H = 300, 380
local MIN_W, MIN_H, MAX_W, MAX_H = 220, 170, 640, 900
local HEADER_H = 30
local LINE_H = 16
local LIST_LINES = 3 -- lines per step in the list (the current step shows all of them)

local function Icon(path, size) return ("|T%s:%d:%d:0:0|t"):format(path, size or 14, size or 14) end
local ICON = {
    talk = Icon("Interface\\GossipFrame\\GossipGossipIcon"),
    accept = Icon("Interface\\GossipFrame\\AvailableQuestIcon"),
    turnin = Icon("Interface\\GossipFrame\\ActiveQuestIcon"),
    fly = Icon("Interface\\GossipFrame\\TaxiGossipIcon"),
    kill = Icon("Interface\\MINIMAP\\Minimap_skull_normal"),
    level = Icon("Interface\\GossipFrame\\TrainerGossipIcon"),
    buy = Icon("Interface\\GossipFrame\\VendorGossipIcon"),
    dot = "  ",
}

local t -- the tracker frame

local function FileExists(path) return not GetFileIDFromPath or GetFileIDFromPath(path) ~= nil end

----------------------------------------------------------------------------------------------
-- Map pin and arrow
----------------------------------------------------------------------------------------------

local pinned, tomtomUid
-- force: you clicked a step (always put the game's map pin). Otherwise the game's map pin is
-- only set when "Pin each step on the map" is on: a pin set by an addon makes WoW: Forever
-- block the world map's pins when you open the map in combat. TomTom's arrow is always fine.
local function PinPlace(place, force)
    local key = place and (place.zone .. ":" .. place.x .. ":" .. place.y) or nil
    if key == pinned and not force then return end
    pinned = key
    if _G.TomTom and tomtomUid and _G.TomTom.RemoveWaypoint then pcall(_G.TomTom.RemoveWaypoint, _G.TomTom, tomtomUid) end
    tomtomUid = nil
    if not place then return end
    local uiMap = QCB.UiMapForArea(place.zone)
    if not uiMap then return end
    local gamePin = force or (QCB.db and QCB.db.journeyMapPin == true)
    if gamePin and not InCombatLockdown() then pcall(function()
        if C_Map.CanSetUserWaypointOnMap and not C_Map.CanSetUserWaypointOnMap(uiMap) then return end
        if C_Map.SetUserWaypoint and UiMapPoint then
            C_Map.SetUserWaypoint(UiMapPoint.CreateFromCoordinates(uiMap, place.x / 100, place.y / 100))
            if C_SuperTrack and C_SuperTrack.SetSuperTrackedUserWaypoint then C_SuperTrack.SetSuperTrackedUserWaypoint(true) end
        end
    end) end
    if _G.TomTom and _G.TomTom.AddWaypoint then
        local ok, uid = pcall(_G.TomTom.AddWaypoint, _G.TomTom, uiMap, place.x / 100, place.y / 100,
            { title = "Journey: " .. (place.name or "next step"), persistent = false, silent = true })
        if ok then tomtomUid = uid end
    end
end

local function OpenMapAt(place)
    if not place or not WorldMapFrame then return end
    PinPlace(place, true)
    local uiMap = QCB.UiMapForArea(place.zone)
    if not uiMap then return end
    if not WorldMapFrame:IsShown() and ToggleWorldMap then ToggleWorldMap() end
    pcall(WorldMapFrame.SetMapID, WorldMapFrame, uiMap)
end

-- Width and height of a zone map in yards (so the arrow isn't skewed on wide maps)
local sizes = {}
local function MapSize(uiMap)
    if sizes[uiMap] then return sizes[uiMap][1], sizes[uiMap][2] end
    local w, h = 1, 1
    if C_Map.GetMapWorldSize then
        local ok, mw, mh = pcall(C_Map.GetMapWorldSize, uiMap)
        if ok and mw and mh and mw > 0 and mh > 0 then w, h = mw, mh end
    end
    if w == 1 and C_Map.GetWorldPosFromMapPos and CreateVector2D then
        local ok1, _, a = pcall(C_Map.GetWorldPosFromMapPos, uiMap, CreateVector2D(0, 0))
        local ok2, _, b = pcall(C_Map.GetWorldPosFromMapPos, uiMap, CreateVector2D(1, 1))
        if ok1 and ok2 and type(a) == "table" and type(b) == "table" then
            local ax, ay, bx, by = a.x, a.y, b.x, b.y
            if type(a.GetXY) == "function" then ax, ay = a:GetXY(); bx, by = b:GetXY() end
            -- world x runs north-south, world y east-west
            local mh, mw = math.abs(ax - bx), math.abs(ay - by)
            if mw > 0 and mh > 0 then w, h = mw, mh end
        end
    end
    sizes[uiMap] = { w, h }
    return w, h
end

-- Direction from you to a place (radians, counter-clockwise from straight ahead) and the distance
-- in yards. In another zone: straight towards it. No direction when it's on another continent.
local function Bearing(place)
    if not place or not C_Map or not C_Map.GetBestMapForUnit then return nil end
    local C = QCB.Catchup
    local here, there = C.PlayerWorldPos(), C.WorldPos(place)
    local dist = C.Distance(here, there)
    local uiMap = C_Map.GetBestMapForUnit("player")
    if not uiMap or not GetPlayerFacing then return nil, dist end
    if uiMap ~= QCB.UiMapForArea(place.zone) then
        -- another map (Orgrimmar from Durotar): world positions, x grows north, y grows west
        local facing = GetPlayerFacing()
        if not (here and there and here.cont == there.cont and facing) then return nil, dist end
        return math.atan2(there.y - here.y, there.x - here.x) - facing, dist
    end
    local pos = C_Map.GetPlayerMapPosition(uiMap, "player")
    if not pos then return nil, dist end
    local px, py = pos.x, pos.y
    if type(pos.GetXY) == "function" then px, py = pos:GetXY() end
    local w, h = MapSize(uiMap)
    local east = (place.x / 100 - px) * w
    local south = (place.y / 100 - py) * h
    local facing = GetPlayerFacing()
    if not facing then return nil, dist end
    -- map: x grows east, y grows south. Facing: 0 = north, counter-clockwise.
    return math.atan2(-east, -south) - facing, dist
end
Journey.Bearing = Bearing

-- A step inside a pocket (Spirit Rock up its hidden path, Kolkar Crag): the arrow first leads
-- to the way out of the pocket you're in, then to the way into the step's pocket.
local DOOR_REACHED = 15 -- yards
local DOOR_MEMORY = 600 -- seconds: an entrance you just went through stays passed
local passedDoor = {}
local function PocketWaypoint(place)
    local ZG, C = QCB.ZoneGuide, QCB.Catchup
    if not (ZG and ZG.PocketOf and place) then return nil end
    local here, there = C.PlayerWorldPos(), C.WorldPos(place)
    if not here or not there then return nil end
    -- pockets you're in that the step isn't (leave those first, innermost first), then pockets the
    -- step is in that you aren't (enter those, outermost first)
    local atHere, atThere = ZG.PocketsAt(here), ZG.PocketsAt(there)
    local inThere, inHere = {}, {}
    for _, p in ipairs(atThere) do inThere[p] = true end
    for _, p in ipairs(atHere) do inHere[p] = true end
    local mine, theirs
    for _, p in ipairs(atHere) do if not inThere[p] then mine = p; break end end
    for i = #atThere, 1, -1 do if not inHere[atThere[i]] then theirs = atThere[i]; break end end
    if not mine and not theirs then return nil end
    local now = GetTime()
    local function nearestDoor(p, from)
        local best, bestD
        for _, d in ipairs(p.data.doors or {}) do
            local loc = { zone = p.zone, x = d[1], y = d[2] }
            local dd = C.Distance(from, C.WorldPos(loc))
            if dd and (not bestD or dd < bestD) then best, bestD = loc, dd end
        end
        return best, bestD
    end
    local function lead(p, label)
        local door, d = nearestDoor(p, here)
        if not door or not d then return nil end
        local key = ("%d:%.1f:%.1f"):format(door.zone, door.x, door.y)
        if d <= DOOR_REACHED then passedDoor[key] = now end
        if passedDoor[key] and now - passedDoor[key] < DOOR_MEMORY then return nil end
        return door, label
    end
    if mine then
        local door, label = lead(mine, "the way out")
        if door then return door, label end
    end
    if theirs then return lead(theirs, "the way in") end
    return nil
end

-- Where the arrow points for a step. Kill/collect steps are spread over spots (camps): the
-- arrow goes to the nearest spot with something you still need, stays while the mobs you need are
-- around (their nameplates), and moves on to the next spot when that one is empty. Parts your
-- quest log shows as done (Raider's Battleaxe: 1/1, Kul Tiras Sailor slain: 10/10) are skipped.
-- Returns place, spot number, number of spots.
local CAMP_REACHED = 45 -- yards
local EMPTY_WAIT = 5    -- seconds at a spot without a mob you need before moving on
local campAt = {}       -- [questId] = spot you're heading to
local emptySince = {}   -- [questId] = when the spot you're at was first seen empty

-- the texts of the objectives you've finished ("Kul Tiras Sailor slain: 10/10")
local function DoneTexts(quest)
    local out = {}
    local objs = C_QuestLog.GetQuestObjectives and C_QuestLog.GetQuestObjectives(quest)
    for _, o in ipairs(type(objs) == "table" and objs or {}) do
        local t = o.text
        if o.finished and type(t) == "string" and not (issecretvalue and issecretvalue(t)) then table.insert(out, t) end
    end
    return out
end
local function IsDone(name, done)
    for _, t in ipairs(done) do if t:find(name, 1, true) then return true end end
    return false
end
Journey.IsObjectiveDone = function(quest, name) return IsDone(name, DoneTexts(quest)) end

-- a mob you still need, alive, with its nameplate up (nil: the game gives no nameplates)
local function MobsNearby(names)
    if not (C_NamePlate and C_NamePlate.GetNamePlates) then return nil end
    local plates = C_NamePlate.GetNamePlates() or {}
    for _, plate in ipairs(plates) do
        local unit = plate.namePlateUnitToken or (plate.UnitFrame and plate.UnitFrame.unit)
        if unit and UnitExists(unit) and not UnitIsDead(unit) then
            local n = UnitName(unit)
            if type(n) == "string" and not (issecretvalue and issecretvalue(n)) and names[n] then return true end
        end
    end
    return false
end

-- An NPC who walks a route (QuestieDB): nobody knows where on it they are, so the arrow leads to
-- the nearest point of the route and then along it, and back from its end, until you meet them.
local ROUTE_MIN = 40      -- yards: a shorter walk is as good as standing still
local ROUTE_REACHED = 20  -- yards
local ROUTE_LOST = 120    -- yards: this far from the point you were sent to: nearest point again
local onRoute = {}        -- { id, zone, pts, i, dir }
local function RouteAim(place)
    if not (place and place.kind == "npc" and place.id and ns.DB.RouteOf) then return nil end
    local C = QCB.Catchup
    local r = onRoute
    if r.id ~= place.id or r.zone ~= place.zone then
        r = { id = place.id, zone = place.zone, pts = {} }
        onRoute = r
        local reach = 0
        for _, c in ipairs(ns.DB.RouteOf(place.id, place.zone) or {}) do
            local loc = { zone = place.zone, x = c[1], y = c[2], name = place.name }
            loc.pos = C.WorldPos(loc)
            if loc.pos then
                table.insert(r.pts, loc)
                reach = math.max(reach, C.Distance(r.pts[1].pos, loc.pos) or 0)
            end
        end
        if reach < ROUTE_MIN then r.pts = {} end
    end
    local n = #r.pts
    local here = n > 1 and C.PlayerWorldPos()
    if not here then return nil end
    local function away(i) return C.Distance(here, r.pts[i].pos) or 1e9 end
    -- still on the way there, or off the route: the point nearest to you
    if not r.i or not r.dir or away(r.i) > ROUTE_LOST then
        r.i, r.dir = 1, nil
        for i = 2, n do if away(i) < away(r.i) then r.i = i end end
    end
    if away(r.i) <= ROUTE_REACHED then
        r.dir = r.dir or (r.i <= n / 2 and 1 or -1) -- the longer part first
        for _ = 1, 2 * n do
            if r.i + r.dir < 1 or r.i + r.dir > n then r.dir = -r.dir end
            r.i = r.i + r.dir
            if away(r.i) > ROUTE_REACHED then break end
        end
    end
    return r.pts[r.i]
end
Journey.RouteAim = RouteAim

-- the NPC is your target or has a nameplate up
local function InSight(name)
    if not name then return false end
    local n = UnitExists("target") and UnitName("target")
    if type(n) == "string" and not (issecretvalue and issecretvalue(n)) and n == name then return true end
    return MobsNearby({ [name] = true }) == true
end

-- Everything else for the quest is done and only something from a vendor is missing (you skipped
-- the "Buy" step, or used it up): the nearest vendor and the item names, or nil
local function OnlyShopping(quest)
    local ZG = QCB.ZoneGuide
    local buy = quest and ZG and ZG.BuyItems and ZG.BuyItems(quest)
    if not (buy and QCB.IsOnQuest(quest)) then return nil end
    local objs = C_QuestLog.GetQuestObjectives and C_QuestLog.GetQuestObjectives(quest)
    local first, names = nil, {}
    for _, o in ipairs(type(objs) == "table" and objs or {}) do
        if not o.finished then
            local t, item = o.text, nil
            if type(t) ~= "string" or (issecretvalue and issecretvalue(t)) then return nil end
            for _, it in ipairs(buy) do if t:find(it.name, 1, true) then item = it end end
            if not item then return nil end
            first = first or item
            table.insert(names, item.name)
        end
    end
    local v = first and ZG.VendorFor(first.id, QCB.Catchup.PlayerWorldPos())
    if v then return v, names end
    return nil
end
Journey.OnlyShopping = OnlyShopping

-- What an NPC wants for a quest item, while you don't have it (nil: nothing, or it's in your bags)
local function TradeMissing(quest, npcName)
    local want = QCB.ZoneGuide.TradeFor(quest, npcName)
    local count = (C_Item and C_Item.GetItemCount) or GetItemCount
    if want and count and (count(want.id) or 0) == 0 then return want end
    return nil
end

-- What to buy before a quest can start, for the tracker's card
local function BuyLines(plan)
    local out = {}
    for _, b in ipairs(plan and plan.buyFirst or {}) do
        table.insert(out, "|cffffd100Buy at the Auction House:|r |cff7db8ff" .. b.name .. "|r " .. GREY .. "(for "
            .. QCB.QuestName(b.quest) .. ", it waits until you have it)|r")
    end
    return out
end

local function TargetPlace(g)
    if not g then return nil end
    local s = g.steps[1]
    if not (s and s.kind == "objectives" and s.quest and QCB.ZoneGuide and QCB.ZoneGuide.SpotsFor) then return g.place end
    local shop = OnlyShopping(s.quest)
    if shop then return shop end
    local spots = QCB.ZoneGuide.SpotsFor(s.quest)
    if not spots then return g.place end
    local done = DoneTexts(s.quest)
    local talk = QCB.ZoneGuide.TalkTo(s.quest) -- people to talk to: they stay where they are
    -- the spots with something left to do
    local open, isOpen = {}, {}
    for i, sp in ipairs(spots) do
        local left = next(sp.needs) == nil
        for need in pairs(sp.needs) do if not IsDone(need, done) then left = true end end
        if left then table.insert(open, i); isOpen[i] = true end
    end
    if #open == 0 then return g.place end
    -- someone who trades for an item you don't have: the other spots first
    if talk and #open > 1 then
        local rest = {}
        for _, i in ipairs(open) do
            if not (talk[spots[i].name] and TradeMissing(s.quest, spots[i].name)) then table.insert(rest, i) end
        end
        if #rest > 0 and #rest < #open then
            open, isOpen = rest, {}
            for _, i in ipairs(open) do isOpen[i] = true end
        end
    end
    local C = QCB.Catchup
    local here = C.PlayerWorldPos()
    local function nearest(fromPos, skip)
        local best, bestD
        for _, i in ipairs(open) do
            if i ~= skip then
                local d = C.Distance(fromPos, C.WorldPos(spots[i])) or 1e9
                if not bestD or d < bestD then best, bestD = i, d end
            end
        end
        return best
    end
    local cur = campAt[s.quest]
    if not (cur and isOpen[cur]) then cur = nearest(here); emptySince[s.quest] = nil end
    local sp = spots[cur]
    local d = C.Distance(here, C.WorldPos(sp))
    if d and d < CAMP_REACHED and sp.npc and #open > 1 and not (talk and talk[sp.name]) then
        -- here: the mobs you still need around? stay; none for a few seconds? the next spot
        local wanted = {}
        for n in pairs(sp.names) do if not IsDone(n, done) then wanted[n] = true end end
        if MobsNearby(wanted) then
            emptySince[s.quest] = nil
        else
            emptySince[s.quest] = emptySince[s.quest] or GetTime()
            if GetTime() - emptySince[s.quest] > EMPTY_WAIT then
                cur = nearest(C.WorldPos(sp), cur) or cur
                emptySince[s.quest] = nil
                sp = spots[cur]
            end
        end
    end
    campAt[s.quest] = cur
    -- named after something you still need there
    for n in pairs(sp.names) do if not IsDone(n, done) then sp.name = n; break end end
    if #open < 2 or (talk and talk[sp.name]) then return sp end
    local n = 0
    for k, i in ipairs(open) do if i == cur then n = k end end
    return sp, n, #open
end
Journey.TargetPlace = TargetPlace

----------------------------------------------------------------------------------------------
-- Steps as you see them: steps at the same NPC become one, each with its lines
----------------------------------------------------------------------------------------------

-- a quest name; your goals get a diamond and "goal"
local function Q(id)
    if Journey.IsGoal and Journey.IsGoal(id) then return "|TInterface\\TargetingFrame\\UI-RaidTargetingIcon_3:12|t |cffffb040" .. QCB.QuestName(id) .. " (goal)|r" end
    return GOLD .. QCB.QuestName(id) .. "|r"
end

-- " (Theramore Marine, Theramore Preserver)" after an item in a line of your quest log
local function DroppedBy(quest, text)
    if issecretvalue and issecretvalue(text) then return "" end
    for _, src in ipairs(QCB.ZoneGuide.ItemSources(quest)) do
        if text:find(src.item, 1, true) then return GREY .. " (" .. table.concat(src.mobs, ", ") .. ")|r" end
    end
    return ""
end

-- Who hands you the item in a line of your quest log, when it isn't a drop (Warsong Saw Blades: the owner was
-- sent to Pixel and nothing said why, 2026-12-30)
local function GivenBy(quest, text)
    if issecretvalue and issecretvalue(text) then return nil end
    for name, item in pairs(QCB.ZoneGuide.TalkTo(quest) or {}) do
        if text:find(item, 1, true) then return name end
    end
    return nil
end

-- Objective lines straight from your quest log ("0/10 Mottled Boar slain"), or what the data
-- says when the quest isn't in your log yet
local function ObjectiveLines(s, max)
    local out = {}
    if s.quest and C_QuestLog.GetQuestObjectives then
        local objs = C_QuestLog.GetQuestObjectives(s.quest)
        -- what's left first: a short list (max) must not show only the finished ones
        local done = {}
        for _, o in ipairs(type(objs) == "table" and objs or {}) do
            if o.text and o.text ~= "" then
                if o.finished then table.insert(done, ICON.kill .. " " .. GREEN .. o.text .. "|r")
                else
                    -- an item: who drops it ("3/10 Theramore Medal" says nothing about the marines)
                    local giver = GivenBy(s.quest, o.text)
                    local want = giver and TradeMissing(s.quest, giver)
                    if want then
                        table.insert(out, ICON.talk .. " " .. o.text .. " (" .. GREEN .. giver .. "|r trades it for |cff7db8ff" .. want.name .. "|r)")
                    elseif giver then table.insert(out, ICON.talk .. " " .. o.text .. " (talk to " .. GREEN .. giver .. "|r)")
                    else table.insert(out, ICON.kill .. " " .. o.text .. DroppedBy(s.quest, o.text)) end
                end
            end
        end
        for _, l in ipairs(done) do table.insert(out, l) end
        local shop, names = OnlyShopping(s.quest)
        if shop then table.insert(out, 1, ICON.buy .. " Buy |cff7db8ff" .. table.concat(names, ", ") .. "|r from " .. GREEN .. shop.name .. "|r") end
    end
    if #out == 0 then
        local talk = s.quest and QCB.ZoneGuide.TalkTo(s.quest)
        if talk then
            local names = {}
            for n in pairs(talk) do table.insert(names, n) end
            table.sort(names)
            table.insert(out, ICON.talk .. " Talk to " .. GREEN .. table.concat(names, ", ") .. "|r")
        elseif s.mobs and #s.mobs > 0 then
            table.insert(out, ICON.kill .. " Kill |cffff7060" .. table.concat(s.mobs, ", ") .. "|r")
        elseif s.things and #s.things > 0 then
            table.insert(out, ICON.kill .. " Loot/use |cff7db8ff" .. table.concat(s.things, ", ") .. "|r")
        elseif s.text and s.text ~= "" then
            table.insert(out, ICON.dot .. s.text)
        end
    end
    while max and #out > max do table.remove(out) end
    return out
end

Journey.ObjectiveLines = ObjectiveLines

-- A reward worth having (an upgrade for you, a bigger bag): one line under the quest
local function RewardLine(qid, choosing)
    local R = QCB.Rewards
    local b = R and R.BestFor and R.BestFor(qid)
    if not b then return nil end
    local name, _, quality = R.ItemDisplay(b.itemId)
    local color = quality and ITEM_QUALITY_COLORS and ITEM_QUALITY_COLORS[quality]
    local hex = color and color.hex or "|cff1eff00"
    local icon = b.icon and ("|T" .. b.icon .. ":12:12|t ") or ""
    return ICON.dot .. icon .. (choosing and "Pick " or "Reward ") .. hex .. name .. "|r" .. GREY .. " (" .. R.GainText(b) .. ")|r"
end
Journey.RewardLine = RewardLine

-- Where to look when the map isn't enough (Data\Notes.lua): "up in the tower of Tiragarde Keep"
local NOTE_COLOR = "|cff9fd0ff"
local function NoteLine(quest, kind)
    local n = quest and ns.Data and ns.Data.notes and ns.Data.notes[quest]
    local text = n and n[kind]
    if type(text) ~= "string" or text == "" then return nil end
    return ICON.dot .. NOTE_COLOR .. text .. "|r"
end
Journey.NoteLine = NoteLine

local function GroupLines(g, compact)
    local lines = {}
    local s = g.steps[1]
    if g.npc then
        -- someone inside a dungeon (Falrin Treeshaper in Dire Maul): the arrow stops at its
        -- entrance, so say where they are
        local inside = s.dungeon and QCB.DungeonName and QCB.DungeonName(s.dungeon)
        table.insert(lines, ICON.talk .. (s.object and " Click " or " Talk to ") .. GREEN .. (g.who or "?") .. "|r"
            .. (inside and (GREY .. " inside " .. inside .. "|r") or ""))
        for _, st in ipairs(g.steps) do
            if st.kind == "accept" then
                local need = st.object and QCB.StartNeedsItem and QCB.StartNeedsItem(st.quest)
                if need and not need.have then
                    table.insert(lines, ICON.dot .. ("Needs |cff7db8ff%s|r%s"):format(need.name, need.from and (" (" .. need.from .. ")") or ""))
                end
                table.insert(lines, ICON.accept .. " Accept " .. Q(st.quest))
                local rl = RewardLine(st.quest, false)
                if rl then table.insert(lines, rl) end
                local nl = NoteLine(st.quest, "accept")
                if nl then table.insert(lines, nl) end
            else
                table.insert(lines, ICON.turnin .. " Turn in " .. Q(st.quest))
                local rl = RewardLine(st.quest, true)
                if rl then table.insert(lines, rl) end
                local nl = NoteLine(st.quest, "turnin")
                if nl then table.insert(lines, nl) end
            end
        end
    elseif s.kind == "accept" then
        -- started by an item you loot
        local from = s.mobs and #s.mobs > 0 and (" from |cffff7060" .. table.concat(s.mobs, ", ") .. "|r") or ""
        table.insert(lines, ICON.kill .. (" Loot |cff7db8ff%s|r%s"):format(s.fromItem or "the item", from))
        table.insert(lines, ICON.accept .. " Use it to accept " .. Q(s.quest))
        local nl = NoteLine(s.quest, "accept")
        if nl then table.insert(lines, nl) end
    elseif s.kind == "collect" then
        -- the item first, then the objective it's for (Samuel's Remains, then Marla's Grave)
        table.insert(lines, ICON.dot .. (s.group and " |cffff9a3aGroup|r: " or "") .. Q(s.quest))
        if s.mobs and #s.mobs > 0 then
            table.insert(lines, ICON.kill .. " Kill |cffff7060" .. table.concat(s.mobs, ", ") .. "|r")
        end
        local left = Journey.ItemNames(s, true)
        table.insert(lines, (s.buy and ICON.buy or ICON.dot) .. (s.buy and " Buy" or " Loot") .. " |cff7db8ff" .. (left ~= "" and left or Journey.ItemNames(s)) .. "|r"
            .. ((s.mobs and #s.mobs > 0) and "" or Journey.CollectFrom(s)))
    elseif s.kind == "objectives" then
        -- an elite outside a dungeon (Emberstrife): say so where you look while playing
        table.insert(lines, ICON.dot .. ((s.group and not s.dungeon) and " |cffff9a3aGroup|r: " or "") .. Q(s.quest))
        local nl = NoteLine(s.quest, "objectives")
        if nl then table.insert(lines, nl) end
        for _, l in ipairs(ObjectiveLines(s, compact and 2 or nil)) do table.insert(lines, l) end
    elseif s.kind == "fly" then
        if s.who then table.insert(lines, ICON.talk .. " Talk to " .. GREEN .. s.who .. "|r" .. (s.from and (GREY .. " at " .. s.from .. "|r") or "")) end
        table.insert(lines, ICON.fly .. (" Fly to %s %s(%s)|r"):format(s.dest or "?", GREY, QCB.ZoneName(s.toZone)))
    elseif s.kind == "travel" then
        table.insert(lines, ICON.fly .. " Travel to " .. QCB.ZoneName(s.toZone) .. (s.hint and (GREY .. " (" .. s.hint .. ")|r") or ""))
    elseif s.kind == "train" then
        table.insert(lines, ICON.talk .. " Talk to " .. GREEN .. (s.who or "your class trainer") .. "|r")
        if s.spells and #s.spells > 0 then
            local shown = {}
            for i = 1, math.min(3, #s.spells) do shown[i] = s.spells[i] end
            local more = #s.spells > 3 and (GREY .. (" +%d more"):format(#s.spells - 3) .. "|r") or ""
            table.insert(lines, ICON.level .. " Train |cffffd100" .. table.concat(shown, ", ") .. "|r" .. more)
            if s.cost and s.cost > 0 and GetCoinTextureString then
                table.insert(lines, ICON.dot .. GREY .. "Costs " .. GetCoinTextureString(s.cost) .. "|r")
            end
        else
            table.insert(lines, ICON.level .. (" Train new spells %s(level %d)|r"):format(GREY, s.level))
        end
    elseif s.kind == "level" then
        table.insert(lines, ICON.level .. (" Reach level %d %s(kill mobs on the way)|r"):format(s.level, GREY))
    elseif s.kind == "farm" then
        table.insert(lines, ICON.kill .. " |cffff9a3aGroup|r: " .. QCB.Journey.FarmText(s))
    end
    if compact then
        -- a short step in the list; a reward worth having always stays visible
        local max = LIST_LINES
        for _, l in ipairs(lines) do
            if l:find("^" .. ICON.dot .. "|T") or l:find("Pick ", 1, true) or l:find("Reward ", 1, true)
                or l:find(NOTE_COLOR, 1, true) then max = max + 1 end
        end
        max = math.min(max, LIST_LINES + 2)
        while #lines > max do table.remove(lines) end
    end
    return lines
end

-- Mobs that live all over the zone (raptors, zhevras in the Barrens) for a later step: you kill
-- them while you walk to the current one, so the current step says what's still missing
local ALONG_MAX = 3
-- the quests they're for
local function AlongQuests(g)
    local out, seen = {}, {}
    local plan, cur = Journey.plan, Journey.Current()
    local roamFor = QCB.ZoneGuide and QCB.ZoneGuide.RoamFor
    if not (plan and cur and roamFor and g) then return out end
    for _, s in ipairs(g.steps) do if s.kind == "objectives" and s.quest then seen[s.quest] = true end end
    local zone = QCB.PlayerZone()
    for i = cur, #plan.steps do
        local s = plan.steps[i]
        if s.kind == "objectives" and s.quest and not s.done and not s.skipped and not s.waiting and not s.dungeon
            and not seen[s.quest] and s.zone == zone and QCB.IsOnQuest(s.quest) and roamFor(s.quest) then
            seen[s.quest] = true
            table.insert(out, s.quest)
        end
    end
    return out
end

-- Those you still need that live right where you are or where the step is: the raptors around the
-- Stolen Silver, for Raptor Horns. { name, ... }, 2 at most. Only while the step is out there too: no
-- bats in Targets while you buy thread in Brill. With `text`, a line of your quest log: only the mobs for
-- that line (Chen's Empty Keg: Stormsnouts have the horns, not the lion tusks).
local HERE_TOO = 200 -- yards
local function AlongHere(quest, g, text)
    local now = g.steps[1]
    if not (now.kind == "objectives" or (now.kind == "collect" and not now.buy)) then return {} end
    local C, r = QCB.Catchup, QCB.ZoneGuide.RoamFor(quest)
    local at = { C.PlayerWorldPos(), (C.WorldPos(now.place)) }
    local count, names = {}, {}
    for _, p in ipairs(r and r.points or {}) do
        if p.kind == "npc" and p.name and p.pos and not (p.need and Journey.IsObjectiveDone(quest, p.need))
            and (not text or text:find(p.need or p.name, 1, true)) then
            for k = 1, 2 do
                if at[k] and (C.Distance(at[k], p.pos) or 1e9) < HERE_TOO then
                    if not count[p.name] then count[p.name] = 0; table.insert(names, p.name) end
                    count[p.name] = count[p.name] + 1
                    break
                end
            end
        end
    end
    table.sort(names, function(a, b) if count[a] ~= count[b] then return count[a] > count[b] end return a < b end)
    return { names[1], names[2] }
end

-- What's still missing for a quest, each with its mobs around here: { { text, mobs }, ... }
local function AlongNeeds(quest, g)
    local out, all = {}, C_QuestLog.GetQuestObjectives and C_QuestLog.GetQuestObjectives(quest) or {}
    for _, o in ipairs(all) do
        if o.text and o.text ~= "" and not o.finished then
            local plain = #all > 1 and not (issecretvalue and issecretvalue(o.text))
            local mobs = (plain or #all == 1) and AlongHere(quest, g, plain and o.text or nil) or {}
            table.insert(out, { text = o.text, mobs = mobs })
        end
    end
    return out
end

local function AlongLines(g)
    local out = {}
    for _, quest in ipairs(AlongQuests(g)) do
        for _, o in ipairs(AlongNeeds(quest, g)) do
            local here = o.mobs
            if #out < ALONG_MAX then
                if #here > 0 then
                    table.insert(out, ICON.kill .. " Kill here too: |cffff7060" .. table.concat(here, ", ") .. "|r " .. GREY .. "(|r" .. o.text .. GREY .. ")|r")
                else
                    table.insert(out, ICON.kill .. GREY .. " While you walk: |r" .. o.text .. DroppedBy(quest, o.text))
                end
            end
        end
    end
    return out
end
Journey.AlongLines = AlongLines

-- "Travel to Orgrimmar" has no place of its own: the arrow goes to the first step you do there
local function TravelPlace(steps, i)
    for k = i + 1, #steps do
        local s = steps[k]
        if not s.done and not s.waiting then
            if s.kind == "travel" or s.kind == "fly" then return nil end
            if s.place then return s.place end
        end
    end
    return nil
end

-- The steps left, grouped: consecutive accepts / turn-ins at the same NPC are one step
local function Groups()
    local plan = Journey.plan
    local out = {}
    if not plan then return out end
    local cur = Journey.Current()
    if not cur then return out end
    local last
    for i = cur, #plan.steps do
        local s = plan.steps[i]
        if not s.done and not s.waiting then
            local npcStep = (s.kind == "accept" and not s.fromItem) or s.kind == "turnin"
            if npcStep and last and last.npc and last.who == s.who and s.who ~= nil then
                table.insert(last.steps, s)
            else
                last = { steps = { s }, npc = npcStep, who = s.who, index = i,
                    place = s.place or (s.kind == "travel" and TravelPlace(plan.steps, i)) or nil }
                table.insert(out, last)
            end
        end
    end
    return out
end
Journey.Groups = Groups

----------------------------------------------------------------------------------------------
-- The frame
----------------------------------------------------------------------------------------------

local function Locked() return Journey.State().trackerLocked == true end

-- Let a child frame move the whole tracker (unless it's locked)
local function Draggable(w)
    w:RegisterForDrag("LeftButton")
    w:SetScript("OnDragStart", function() if not Locked() then t:StartMoving() end end)
    w:SetScript("OnDragStop", function()
        t:StopMovingOrSizing()
        local point, _, rel, x, y = t:GetPoint()
        Journey.State().trackerPos = { point, rel, x, y }
    end)
end

local function SmallButton(parent, texture, fallback, tip, onClick)
    local b = CreateFrame("Button", nil, parent)
    b:SetSize(16, 16)
    if FileExists(texture) then
        b:SetNormalTexture(texture)
        local art = b:GetNormalTexture()
        if art then art.item = true end -- (you can click it: keeps its color in the dark look)
        b:SetHighlightTexture("Interface\\Buttons\\ButtonHilight-Square", "ADD")
    else
        local fs = b:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
        fs:SetPoint("CENTER")
        fs:SetText(fallback)
    end
    b:SetScript("OnClick", onClick)
    b:SetScript("OnEnter", function(self)
        GameTooltip:SetOwner(self, "ANCHOR_TOP")
        GameTooltip:AddLine(type(tip) == "function" and tip() or tip, 1, 1, 1, true)
        GameTooltip:Show()
    end)
    b:SetScript("OnLeave", function() GameTooltip:Hide() end)
    return b
end

local Layout -- forward

-- The little circle in front of a step: click it to skip the step. Filled: skipped (click again
-- to bring it back).
local function Circle(parent, size)
    local b = CreateFrame("Button", nil, parent)
    b:SetSize(size, size)
    local tex = b:CreateTexture(nil, "ARTWORK")
    tex:SetAllPoints()
    tex:SetTexture("Interface\\Buttons\\UI-RadioButton")
    tex:SetTexCoord(0, 0.25, 0, 1)
    b.tex = tex
    b:SetHighlightTexture("Interface\\Buttons\\UI-RadioButton", "ADD")
    local hl = b:GetHighlightTexture()
    if hl then hl:SetTexCoord(0.5, 0.75, 0, 1) end
    function b:SetFilled(filled) self.tex:SetTexCoord(filled and 0.25 or 0, filled and 0.5 or 0.25, 0, 1) end
    return b
end

local function SkipTip(self, s)
    if not s then return end
    GameTooltip:SetOwner(self, "ANCHOR_LEFT")
    GameTooltip:AddLine("Skip: " .. Journey.StepLabel(s), 1, 0.82, 0)
    GameTooltip:AddLine(Journey.SkipMeaning(s), 1, 1, 1, true)
    GameTooltip:AddLine("Changed your mind? Undo, or bring it back from the done list at the top.", 0.6, 0.6, 0.6, true)
    GameTooltip:Show()
end

local function Build()
    local f = CreateFrame("Frame", "QuestweaverJourneyTracker", UIParent, BackdropTemplateMixin and "BackdropTemplate" or nil)
    t = f
    f:SetSize(DEFAULT_W, DEFAULT_H)
    f:SetPoint("RIGHT", UIParent, "RIGHT", -80, 60)
    f:SetFrameStrata("MEDIUM")
    f:SetMovable(true)
    f:SetResizable(true)
    if f.SetResizeBounds then f:SetResizeBounds(MIN_W, MIN_H, MAX_W, MAX_H)
    elseif f.SetMinResize then f:SetMinResize(MIN_W, MIN_H); f:SetMaxResize(MAX_W, MAX_H) end
    f:EnableMouse(true)
    f:SetClampedToScreen(true)
    f:Hide()
    Draggable(f)
    if f.SetBackdrop then
        f:SetBackdrop({ bgFile = "Interface\\Buttons\\WHITE8x8", edgeFile = "Interface\\Tooltips\\UI-Tooltip-Border",
            edgeSize = 14, insets = { left = 3, right = 3, top = 3, bottom = 3 } })
        f:SetBackdropColor(0.05, 0.04, 0.03, 0.86)
        f:SetBackdropBorderColor(0.8, 0.63, 0.27, 1)
    end

    -- Header: title + level progress, small buttons on the right
    local title = f:CreateFontString(nil, "OVERLAY", "GameFontNormal")
    title:SetPoint("TOPLEFT", 9, -7)
    f.title = title
    local xpBg = f:CreateTexture(nil, "BORDER")
    xpBg:SetPoint("TOPLEFT", 9, -23)
    xpBg:SetPoint("TOPRIGHT", -146, -23)
    xpBg:SetHeight(3)
    QCB.Fill(xpBg, 0.16, 0.13, 0.09, 1)
    local xpBar = f:CreateTexture(nil, "ARTWORK")
    xpBar:SetPoint("TOPLEFT", xpBg, "TOPLEFT")
    xpBar:SetHeight(3)
    QCB.Fill(xpBar, 0.55, 0.43, 0.84, 1)
    f.xpBg, f.xpBar = xpBg, xpBar

    local pause = SmallButton(f, "Interface\\TimeManager\\PauseButton", "II",
        "Pause your journey: hides this tracker, nothing is lost. /qw journey or Start on the Journey page brings it back.",
        function() Journey.Pause() end)
    pause:SetPoint("TOPRIGHT", -7, -7)
    local lock = SmallButton(f, "Interface\\Buttons\\LockButton-Unlocked-Up", "L",
        function() return Locked() and "Unlock: move and resize again." or "Lock in place." end,
        function()
            Journey.State().trackerLocked = not Locked()
            Layout()
        end)
    lock:SetPoint("RIGHT", pause, "LEFT", -4, 0)
    f.lock = lock
    local replan = SmallButton(f, "Interface\\Buttons\\UI-RefreshButton", "R",
        "Plan again from where you are now. Keeps what you added. To clear it, use Start over on the Journey page.\nRight-click: quest somewhere else (zones for your level).",
        function(_, button)
            if button == "RightButton" then
                QCB.db.zonesOpen = true
                if QCB.OpenView then QCB.OpenView("journey") end
            else
                if Journey.Replan("button") then
                    -- (the first steps can be the same: say that it's a new route)
                    Journey.plannedAt = GetTime()
                    Layout()
                    C_Timer.After(6, function() Layout() end)
                end
            end
        end)
    replan:RegisterForClicks("LeftButtonUp", "RightButtonUp")
    replan:SetPoint("RIGHT", lock, "LEFT", -4, 0)
    local report = SmallButton(f, "Interface\\Buttons\\UI-GuildButton-PublicNote-Up", "!",
        "Report a problem with this step (wrong step, NPC not here, quest not offered, path blocked). /qw share shows what you can send us.",
        function() if QCB.Share then QCB.Share.ShowReportMenu() end end)
    report:SetPoint("RIGHT", replan, "LEFT", -4, 0)
    -- the whole route, your goals and what's left out, in the main window
    local page = SmallButton(f, "Interface\\Icons\\INV_Misc_Map02", "J",
        "Open the Journey page: your whole route, your goals, and the quests left out with the reason.",
        function() if QCB.OpenView then QCB.OpenView("journey") end end)
    page:SetPoint("RIGHT", report, "LEFT", -4, 0)
    -- shown when quests on your route reward an upgrade for you
    local gift = SmallButton(f, "Interface\\Icons\\INV_Box_01", "+",
        function()
            local n = t and t.upgradeCount or 0
            return ("%d quest%s on your route reward%s an upgrade for you (the step says which).\nClick: Gear for me, to add more to your journey."):format(
                n, n == 1 and "" or "s", n == 1 and "s" or "")
        end,
        function() if QCB.OpenView then QCB.OpenView("rewards", "upgrades") end end)
    gift:SetPoint("RIGHT", page, "LEFT", -4, 0)
    gift:Hide()
    f.gift = gift

    -- Above the current step: "+ 5 done" (click to see what you did or skipped, and bring a
    -- skipped step back), or "Skipped: ... Undo" for a few seconds after you skip something
    local hist = CreateFrame("Frame", nil, f)
    hist:SetPoint("TOPLEFT", 6, -HEADER_H)
    hist:SetPoint("TOPRIGHT", -6, -HEADER_H)
    hist:SetHeight(1)
    hist.toggle = CreateFrame("Button", nil, hist)
    hist.toggle:SetPoint("TOPLEFT", 2, 0)
    hist.toggle:SetPoint("TOPRIGHT", -2, 0)
    hist.toggle:SetHeight(14)
    hist.toggle.text = hist.toggle:CreateFontString(nil, "OVERLAY", "GameFontDisableSmall")
    hist.toggle.text:SetPoint("LEFT", 2, 0)
    hist.toggle.text:SetPoint("RIGHT", -2, 0)
    hist.toggle.text:SetJustifyH("LEFT")
    hist.toggle:SetScript("OnClick", function()
        local recent = Journey.RecentSkip(10)
        if recent then
            Journey.UnskipStep(recent)
        else
            Journey.State().historyOpen = not Journey.State().historyOpen
        end
        Layout()
    end)
    hist.toggle:SetScript("OnEnter", function(self)
        GameTooltip:SetOwner(self, "ANCHOR_LEFT")
        if Journey.RecentSkip(10) then
            GameTooltip:AddLine("Undo: bring the step you just skipped back.", 1, 1, 1, true)
        else
            GameTooltip:AddLine("What you've done and skipped. Click a skipped step to bring it back.", 1, 1, 1, true)
        end
        GameTooltip:Show()
    end)
    hist.toggle:SetScript("OnLeave", function() GameTooltip:Hide() end)
    hist.lines = {}
    f.hist = hist

    -- Weapon tip (opt-in): a very good weapon from a quest, with Add and Not this one
    local tip = CreateFrame("Button", nil, f)
    tip:SetPoint("TOPLEFT", hist, "BOTTOMLEFT", 0, 0)
    tip:SetPoint("TOPRIGHT", hist, "BOTTOMRIGHT", 0, 0)
    tip:SetHeight(1)
    tip.text = tip:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    tip.text:SetPoint("TOPLEFT", 4, -2)
    tip.text:SetPoint("RIGHT", -4, 0)
    tip.text:SetJustifyH("LEFT")
    tip.text:SetSpacing(2)
    local function answer(label, add)
        local b = CreateFrame("Button", nil, tip)
        b.text = b:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
        b.text:SetPoint("LEFT")
        b.text:SetText(GOLD .. label .. "|r")
        b:SetSize(add and 30 or 80, 14)
        b:SetScript("OnClick", function() QCB.Rewards.AnswerTip(add); Layout() end)
        b:SetScript("OnEnter", function(self)
            GameTooltip:SetOwner(self, "ANCHOR_LEFT")
            GameTooltip:AddLine(add and "Add its quests to your journey, where they fit your route." or "Don't show this weapon again.", 1, 1, 1, true)
            GameTooltip:Show()
        end)
        b:SetScript("OnLeave", function() GameTooltip:Hide() end)
        return b
    end
    tip.add, tip.no = answer("Add", true), answer("Not this one", false)
    tip.add:SetPoint("BOTTOMLEFT", 4, 4)
    tip.no:SetPoint("LEFT", tip.add, "RIGHT", 14, 0)
    tip:SetScript("OnEnter", function(self)
        if not self.itemId then return end
        GameTooltip:SetOwner(self, "ANCHOR_LEFT")
        GameTooltip:SetItemByID(self.itemId)
        GameTooltip:Show()
    end)
    tip:SetScript("OnLeave", function() GameTooltip:Hide() end)
    tip:Hide()
    Draggable(tip)
    f.tip = tip

    -- Current step: a box with all its lines, distance and arrow
    local card = CreateFrame("Button", nil, f, BackdropTemplateMixin and "BackdropTemplate" or nil)
    card:SetPoint("TOPLEFT", tip, "BOTTOMLEFT", 0, 0)
    card:SetPoint("TOPRIGHT", tip, "BOTTOMRIGHT", 0, 0)
    card:RegisterForClicks("LeftButtonUp", "RightButtonUp")
    if card.SetBackdrop then
        card:SetBackdrop({ bgFile = "Interface\\Buttons\\WHITE8x8", edgeFile = "Interface\\Tooltips\\UI-Tooltip-Border",
            edgeSize = 10, insets = { left = 2, right = 2, top = 2, bottom = 2 } })
        card:SetBackdropColor(0.16, 0.12, 0.06, 0.95)
        card:SetBackdropBorderColor(0.9, 0.72, 0.3, 1)
    end
    card.circle = Circle(card, 13)
    card.circle:SetPoint("TOPLEFT", 6, -5)
    card.circle:SetScript("OnClick", function()
        local g = card.group
        if g then Journey.SkipStep(g.steps[1]) end
    end)
    card.circle:SetScript("OnEnter", function(self) SkipTip(self, card.group and card.group.steps[1]) end)
    card.circle:SetScript("OnLeave", function() GameTooltip:Hide() end)
    card.step = card:CreateFontString(nil, "OVERLAY", "GameFontDisableSmall")
    card.step:SetPoint("TOPLEFT", 23, -6)
    card.dist = card:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    card.dist:SetPoint("TOPRIGHT", -8, -6)
    card.text = card:CreateFontString(nil, "OVERLAY", "GameFontHighlight")
    card.text:SetPoint("TOPLEFT", 8, -22)
    card.text:SetPoint("RIGHT", -8, 0)
    card.text:SetJustifyH("LEFT")
    card.text:SetJustifyV("TOP")
    card.text:SetSpacing(3)
    card:SetScript("OnClick", function(self, button)
        local g = self.group
        if not g then return end
        if button == "RightButton" then
            local s = g.steps[1]
            if s.quest then Journey.ShowStepMenu(self, s.quest, s) end
        else
            OpenMapAt(TargetPlace(g))
        end
    end)
    card:SetScript("OnEnter", function(self)
        GameTooltip:SetOwner(self, "ANCHOR_LEFT")
        GameTooltip:AddLine("The step you're on", 1, 0.82, 0)
        GameTooltip:AddLine("Click: show it on the map.  Right-click: skip it, do it next, later, or leave it out.  The circle skips it.", 1, 1, 1, true)
        GameTooltip:Show()
    end)
    card:SetScript("OnLeave", function() GameTooltip:Hide() end)
    Draggable(card)
    f.card = card

    -- The steps after it, in a list you can scroll
    local scroll = CreateFrame("ScrollFrame", "QuestweaverJourneyScroll", f, "UIPanelScrollFrameTemplate")
    scroll:SetPoint("TOPLEFT", card, "BOTTOMLEFT", 0, -6)
    scroll:SetPoint("BOTTOMRIGHT", -26, 10)
    local bar = scroll.ScrollBar
    if type(bar) ~= "table" then bar = _G["QuestweaverJourneyScrollScrollBar"] end
    if bar then
        bar:ClearAllPoints()
        bar:SetPoint("TOPLEFT", scroll, "TOPRIGHT", 4, -14)
        bar:SetPoint("BOTTOMLEFT", scroll, "BOTTOMRIGHT", 4, 14)
        bar:SetAlpha(0.7)
    end
    local child = CreateFrame("Frame", nil, scroll)
    child:SetSize(DEFAULT_W - 34, 10)
    scroll:SetScrollChild(child)
    scroll:EnableMouse(true)
    Draggable(scroll)
    f.scroll, f.child, f.rows = scroll, child, {}

    -- Resize grip
    local grip = CreateFrame("Button", nil, f)
    grip:SetSize(14, 14)
    grip:SetPoint("BOTTOMRIGHT", -3, 3)
    grip:SetNormalTexture("Interface\\ChatFrame\\UI-ChatIM-SizeGrabber-Up")
    grip:SetHighlightTexture("Interface\\ChatFrame\\UI-ChatIM-SizeGrabber-Highlight")
    grip:SetPushedTexture("Interface\\ChatFrame\\UI-ChatIM-SizeGrabber-Down")
    grip:SetScript("OnMouseDown", function() if not Locked() then f:StartSizing("BOTTOMRIGHT") end end)
    grip:SetScript("OnMouseUp", function()
        f:StopMovingOrSizing()
        Journey.State().trackerSize = { f:GetWidth(), f:GetHeight() }
        local point, _, rel, x, y = f:GetPoint()
        Journey.State().trackerPos = { point, rel, x, y }
    end)
    f.grip = grip
    f:SetScript("OnSizeChanged", function() if Layout then Layout() end end)

    -- Distance, a few times a second (the arrow is its own window, see below)
    local acc = 0
    f:SetScript("OnUpdate", function(self, elapsed)
        acc = acc + elapsed
        if acc < 0.25 then return end
        acc = 0
        local g = self.card.group
        local place, camp, camps = TargetPlace(g)
        -- the "Undo" line goes away by itself after a few seconds
        local recent = Journey.RecentSkip(10) ~= nil
        if recent ~= (self.recentShown or false) then Layout() end
        local _, d = Bearing(place)
        local campText = camps and ("camp %d/%d  "):format(camp, camps) or ""
        if d and d < 1e5 then
            self.card.dist:SetText(campText .. ("%d yd"):format(math.floor(d / 5 + 0.5) * 5))
        else
            self.card.dist:SetText(place and QCB.ZoneName(place.zone) or "")
        end
    end)
    return f
end

-- One block in the list (a step with up to LIST_LINES lines)
local function Row(i)
    local r = t.rows[i]
    if r then return r end
    r = CreateFrame("Button", nil, t.child)
    r:RegisterForClicks("LeftButtonUp", "RightButtonUp")
    r:SetHighlightTexture("Interface\\QuestFrame\\UI-QuestTitleHighlight", "ADD")
    r.circle = Circle(r, 11)
    r.circle:SetPoint("TOPLEFT", 2, -3)
    r.circle:SetScript("OnClick", function() if r.group then Journey.SkipStep(r.group.steps[1]) end end)
    r.circle:SetScript("OnEnter", function(self) SkipTip(self, r.group and r.group.steps[1]) end)
    r.circle:SetScript("OnLeave", function() GameTooltip:Hide() end)
    r.num = r:CreateFontString(nil, "OVERLAY", "GameFontDisableSmall")
    r.num:SetPoint("TOPLEFT", 14, -3)
    r.num:SetWidth(16)
    r.num:SetJustifyH("RIGHT")
    r.text = r:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    r.text:SetPoint("TOPLEFT", 34, -3)
    r.text:SetPoint("RIGHT", -2, 0)
    r.text:SetJustifyH("LEFT")
    r.text:SetJustifyV("TOP")
    r.text:SetSpacing(2)
    r.line = r:CreateTexture(nil, "BORDER")
    r.line:SetPoint("BOTTOMLEFT", 4, 0)
    r.line:SetPoint("BOTTOMRIGHT", -4, 0)
    r.line:SetHeight(1)
    QCB.Fill(r.line, 0.55, 0.42, 0.18, 0.35)
    r:SetScript("OnClick", function(self, button)
        local g = self.group
        if not g then return end
        if button == "RightButton" then
            if g.steps[1].quest then Journey.ShowStepMenu(self, g.steps[1].quest, g.steps[1]) end
        else
            OpenMapAt(g.place)
        end
    end)
    r:SetScript("OnEnter", function(self)
        if not self.group then return end
        GameTooltip:SetOwner(self, "ANCHOR_LEFT")
        for _, l in ipairs(GroupLines(self.group, false)) do GameTooltip:AddLine(l, 1, 1, 1, true) end
        GameTooltip:AddLine("Click: show on the map.  Right-click: skip it, do it next, later, or leave it out.", 0.5, 0.5, 0.5, true)
        GameTooltip:Show()
    end)
    r:SetScript("OnLeave", function() GameTooltip:Hide() end)
    Draggable(r)
    t.rows[i] = r
    return r
end

Layout = function()
    if not t or not t:IsShown() then return end
    local level = UnitLevel("player")
    local xp, max = UnitXP("player") or 0, UnitXPMax("player") or 1
    local pct = max > 0 and xp / max or 0
    t.title:SetText(("%sJourney|r  %slevel %d  %d%%|r"):format(GOLD, GREY, level, math.floor(pct * 100)))
    t.xpBar:SetWidth(math.max(1, t.xpBg:GetWidth() * pct))
    local locked = Locked()
    t.grip:SetShown(not locked)
    local lockTex = locked and "Interface\\Buttons\\LockButton-Locked-Up" or "Interface\\Buttons\\LockButton-Unlocked-Up"
    if FileExists(lockTex) then t.lock:SetNormalTexture(lockTex) end
    -- upgrades on your route (the gift in the header)
    local nUp, seenQ = 0, {}
    local plan, cur = Journey.plan, Journey.Current()
    if plan and cur and QCB.Rewards and QCB.Rewards.BestFor then
        for i = cur, #plan.steps do
            local s = plan.steps[i]
            if s.quest and not seenQ[s.quest] and (s.kind == "accept" or s.kind == "turnin") and not s.done then
                seenQ[s.quest] = true
                if QCB.Rewards.BestFor(s.quest) then nUp = nUp + 1 end
            end
        end
    end
    t.upgradeCount = nUp
    t.gift:SetShown(nUp > 0)

    -- above the current step: "Skipped: ... Undo" for a few seconds, else "+ 5 done" (open: the
    -- last steps, skipped ones can be brought back)
    local H = t.hist
    local recent = Journey.RecentSkip(10)
    t.recentShown = recent ~= nil
    local done = Journey.History(20)
    local open = Journey.State().historyOpen and not recent
    local hh = 0
    if recent then
        H.toggle.text:SetText(GREY .. "Skipped: |r" .. Journey.StepLabel(recent) .. "   " .. GOLD .. "Undo|r")
        H.toggle:Show(); hh = 16
    elseif Journey.plannedAt and GetTime() - Journey.plannedAt < 5 then
        H.toggle.text:SetText(GOLD .. "New route planned|r")
        H.toggle:Show(); hh = 16
    elseif #done > 0 then
        H.toggle.text:SetText(GREY .. (open and "- " or "+ ") .. #done .. " done|r")
        H.toggle:Show(); hh = 16
    else
        H.toggle:Hide()
    end
    local shown = 0
    if open then
        for i = 1, math.min(6, #done) do
            local s = done[i]
            local L = H.lines[i]
            if not L then
                L = CreateFrame("Button", nil, H)
                L:SetHeight(14)
                L:SetHighlightTexture("Interface\\QuestFrame\\UI-QuestTitleHighlight", "ADD")
                L.circle = Circle(L, 10)
                L.circle:SetPoint("LEFT", 4, 0)
                L.text = L:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
                L.text:SetPoint("LEFT", 18, 0)
                L.text:SetPoint("RIGHT", -2, 0)
                L.text:SetJustifyH("LEFT")
                L.text:SetWordWrap(false)
                local function back() if L.step and L.step.skipped then Journey.UnskipStep(L.step); Layout() end end
                L:SetScript("OnClick", back)
                L.circle:SetScript("OnClick", back)
                L:SetScript("OnEnter", function(self)
                    GameTooltip:SetOwner(self, "ANCHOR_LEFT")
                    GameTooltip:AddLine(Journey.StepLabel(L.step), 1, 0.82, 0)
                    GameTooltip:AddLine(L.step and L.step.skipped and "You skipped this. Click to bring it back where it was."
                        or "Done in the game.", 1, 1, 1, true)
                    GameTooltip:Show()
                end)
                L:SetScript("OnLeave", function() GameTooltip:Hide() end)
                H.lines[i] = L
            end
            L.step = s
            L:ClearAllPoints()
            L:SetPoint("TOPLEFT", 0, -hh - (i - 1) * 14)
            L:SetPoint("TOPRIGHT", 0, -hh - (i - 1) * 14)
            L.circle:SetFilled(true)
            L.circle:SetShown(s.skipped == true)
            if s.skipped then
                L.text:SetText(GREY .. "Skipped: " .. Journey.StepLabel(s) .. "|r")
            else
                L.text:SetText("|TInterface\\RaidFrame\\ReadyCheck-Ready:11:11|t " .. GREY .. Journey.StepLabel(s) .. "|r")
            end
            L:Show()
            shown = i
        end
    end
    for i = shown + 1, #H.lines do H.lines[i]:Hide() end
    H:SetHeight(math.max(1, hh + shown * 14))

    local w = QCB.Rewards and QCB.Rewards.CurrentTip and QCB.Rewards.CurrentTip()
    t.tip.itemId = w and w.itemId
    t.tip:SetShown(w ~= nil)
    if w then
        local name, _, quality = QCB.Rewards.ItemDisplay(w.itemId)
        local color = quality and ITEM_QUALITY_COLORS and ITEM_QUALITY_COLORS[quality]
        t.tip.text:SetWidth(math.max(100, t:GetWidth() - 22))
        t.tip.text:SetText(("%sWorth getting:|r %s%s|r %s(%.0f dps, yours %.0f)|r\n%s%s|r"):format(GOLD, color and color.hex or "|cffffffff",
            name, GREY, w.dps, w.mine, GREY, QCB.Rewards.TipText(w)))
        t.tip:SetHeight(t.tip.text:GetStringHeight() + 26)
    else
        t.tip:SetHeight(1)
    end

    local groups = Groups()
    local plan = Journey.plan
    local first = groups[1]
    t.card.group = first
    t.card.circle:SetShown(first ~= nil)
    t.card.circle:SetFilled(false)
    t.card.text:SetWidth(math.max(100, t:GetWidth() - 28))
    if first then
        t.card.step:SetText("Now")
        local lines = GroupLines(first, false)
        for _, l in ipairs(AlongLines(first)) do table.insert(lines, l) end
        local plan = Journey.plan
        if plan and plan.trainHint then
            local what = plan.trainSpells and #plan.trainSpells > 0
                and (": " .. table.concat(plan.trainSpells, ", ", 1, math.min(3, #plan.trainSpells))) or ""
            table.insert(lines, ICON.level .. (" |cffffd100New spells at your class trainer%s|r %s(level %d)|r"):format(what, GREY, plan.trainHint))
        end
        for _, l in ipairs(BuyLines(plan)) do table.insert(lines, l) end
        t.card.text:SetText(table.concat(lines, "\n"))
        t.card:SetHeight(math.max(44, 28 + t.card.text:GetStringHeight()))
        PinPlace(TargetPlace(first))
    else
        t.card.step:SetText("")
        t.card.text:SetText(GREY .. (plan and plan.error and ("Couldn't plan: " .. plan.error)
            or (Journey.Manual and Journey.Manual() and "Your journey is empty. Type /qw and choose what to do: a zone, dungeons, keys and attunements."
            or "Nothing left to plan here. Level up, choose a zone (/qw), or press the refresh button.")) .. "|r"
            .. (plan and plan.buyFirst and ("\n" .. table.concat(BuyLines(plan), "\n")) or ""))
        t.card:SetHeight(math.max(44, 28 + t.card.text:GetStringHeight()))
        PinPlace(nil)
    end

    local width = math.max(100, t:GetWidth() - 38)
    t.child:SetWidth(width)
    local y = 0
    local n = 0
    for gi = 2, #groups do
        n = n + 1
        local g = groups[gi]
        local r = Row(n)
        r.group = g
        r:SetWidth(width)
        r:ClearAllPoints()
        r:SetPoint("TOPLEFT", 0, -y)
        r.num:SetText(("%02d"):format(gi))
        r.circle:SetFilled(false)
        r.text:SetWidth(width - 38)
        r.text:SetText(table.concat(GroupLines(g, true), "\n"))
        local h = math.max(LINE_H, r.text:GetStringHeight()) + 8
        r:SetHeight(h)
        r:Show()
        y = y + h
    end
    for k = n + 1, #t.rows do t.rows[k].group = nil; t.rows[k]:Hide() end
    t.child:SetHeight(math.max(y, 1))
    if Journey.UpdateTargets then Journey.UpdateTargets() end
end

----------------------------------------------------------------------------------------------
-- The arrow and the active targets: each its own small window you can put anywhere
----------------------------------------------------------------------------------------------

local function SavePos(frame, key)
    local point, _, rel, x, y = frame:GetPoint()
    Journey.State()[key] = { point, rel, x, y }
end

local function MovableBy(frame, key)
    frame:SetMovable(true)
    frame:EnableMouse(true)
    frame:RegisterForDrag("LeftButton")
    frame:SetClampedToScreen(true)
    frame:SetScript("OnDragStart", function(self) if not Locked() then self:StartMoving() end end)
    frame:SetScript("OnDragStop", function(self) self:StopMovingOrSizing(); SavePos(self, key) end)
end

local function RestorePos(frame, key, ...)
    local p = Journey.State()[key]
    frame:ClearAllPoints()
    if p then frame:SetPoint(p[1], UIParent, p[2], p[3], p[4]) else frame:SetPoint(...) end
end

local function Tip(frame, title, text)
    frame:SetScript("OnEnter", function(self)
        GameTooltip:SetOwner(self, "ANCHOR_TOP")
        GameTooltip:AddLine(title, 1, 0.82, 0)
        GameTooltip:AddLine(text, 1, 1, 1, true)
        GameTooltip:Show()
    end)
    frame:SetScript("OnLeave", function() GameTooltip:Hide() end)
end

-- The arrow: our own drawn arrow (Media/arrow.tga), gold unless you pick another color, turning
-- smoothly; distance and who/what is there underneath.
local MEDIA = "Interface\\AddOns\\" .. ADDON .. "\\Media\\"
local PLATE = 40 -- the arrow's size (before the "Arrow size" setting)

-- Arrow colors (Options > AddOns > Questweaver > Arrow color). "direction": green ahead,
-- yellow to the side, red behind you.
Journey.ARROW_COLORS = {
    { key = "gold", name = "Gold", rgb = { 1, 0.78, 0.25 } },
    { key = "direction", name = "Green ahead, red behind" },
    { key = "green", name = "Green", rgb = { 0.35, 1, 0.35 } },
    { key = "orange", name = "Orange", rgb = { 1, 0.55, 0.15 } },
    { key = "blue", name = "Blue", rgb = { 0.35, 0.7, 1 } },
    { key = "white", name = "White", rgb = { 1, 1, 1 } },
}
local function ArrowColor(angle)
    local key = QCB.db and QCB.db.arrowColor or "gold"
    for _, c in ipairs(Journey.ARROW_COLORS) do
        if c.key == key and c.rgb then return c.rgb[1], c.rgb[2], c.rgb[3] end
    end
    if key == "direction" and angle then
        local k = math.abs(((angle + math.pi) % (2 * math.pi)) - math.pi) / math.pi
        return math.min(1, 0.25 + 1.6 * k), math.min(1, 1.9 * (1 - k)), 0.2
    end
    return 1, 0.78, 0.25
end

local function Wrap(a) return ((a + math.pi) % (2 * math.pi)) - math.pi end

-- You died: the arrow leads to your body until you're alive again. The game says where it is on the map
-- you're on or one above it; else it's where you were when you died.
local diedAt, body, bodyAt
local function YesFlag(fn)
    local ok, v = pcall(fn or function() end, "player")
    return ok and not (issecretvalue and issecretvalue(v)) and v and true or false
end
local function BodyPos()
    if not YesFlag(UnitIsGhost) then body = nil; return nil end
    if body and GetTime() - bodyAt < 1 then return body end
    local C = QCB.Catchup
    bodyAt = GetTime()
    body = diedAt
    local uiMap = C_Map and C_Map.GetBestMapForUnit and C_Map.GetBestMapForUnit("player")
    for _ = 1, 3 do
        if not uiMap then break end
        local ok, p = pcall(function() return C_DeathInfo.GetCorpseMapPosition(uiMap) end)
        if ok and type(p) == "table" then
            local x, y = p.x, p.y
            if type(p.GetXY) == "function" then x, y = p:GetXY() end
            local known = type(x) == "number" and not (issecretvalue and issecretvalue(x)) and (x ~= 0 or y ~= 0)
            local w = known and C.MapToWorld(uiMap, x, y)
            if w then body = w; break end
        end
        local info = C_Map.GetMapInfo and C_Map.GetMapInfo(uiMap)
        uiMap = info and info.parentMapID and info.parentMapID > 0 and info.parentMapID or nil
    end
    return body
end
local deathEv = CreateFrame("Frame")
deathEv:RegisterEvent("PLAYER_DEAD")
deathEv:SetScript("OnEvent", function()
    local ok, p = pcall(QCB.Catchup.PlayerWorldPos)
    diedAt = ok and p or nil
end)
Journey.BodyPos = BodyPos

local arrow
local function BuildArrow()
    local a = CreateFrame("Frame", "QuestweaverJourneyArrow", UIParent)
    a:SetSize(120, PLATE + 30)
    a:SetFrameStrata("MEDIUM")
    MovableBy(a, "arrowPos")
    a.tex = a:CreateTexture(nil, "ARTWORK")
    a.tex:SetSize(PLATE, PLATE)
    a.tex:SetPoint("TOP")
    a.tex:SetTexture(MEDIA .. "arrow")
    a.done = a:CreateTexture(nil, "ARTWORK")
    a.done.item = true
    a.done:SetSize(PLATE * 0.75, PLATE * 0.75)
    a.done:SetPoint("CENTER", a.tex, "CENTER")
    a.done:SetTexture("Interface\\RaidFrame\\ReadyCheck-Ready")
    a.done:Hide()
    a.dist = a:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
    a.dist:SetPoint("TOP", a.tex, "BOTTOM", 0, -1)
    a.name = a:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    a.name:SetPoint("TOP", a.dist, "BOTTOM", 0, -1)
    a.name:SetWidth(120)
    a.name:SetWordWrap(false)
    a.name:SetTextColor(0.75, 0.7, 0.6)
    Tip(a, "Journey arrow", "Points to your next step, or to your body when you die. Drag to move it. Size, color and on/off: Options > AddOns > Questweaver.")
    local shown, acc = nil, 0
    a:SetScript("OnUpdate", function(self, elapsed)
        acc = acc + elapsed
        if acc < 0.02 then return end
        local dt = acc
        acc = 0
        local corpse = not (IsInInstance and IsInInstance()) and BodyPos()
        if corpse then
            local here, facing = QCB.Catchup.PlayerWorldPos(), GetPlayerFacing and GetPlayerFacing()
            local d = QCB.Catchup.Distance(here, corpse)
            self.done:Hide()
            self.name:SetText("Your body")
            self.dist:SetText(d and d < 1e5 and ("%d yd"):format(math.floor(d / 5 + 0.5) * 5) or "")
            self.tex:SetShown(d and d < 1e5 and facing and true or false)
            if d and d < 1e5 and facing then
                local angle = Wrap(math.atan2(corpse.y - here.y, corpse.x - here.x) - facing)
                shown = shown and (shown + Wrap(angle - shown) * math.min(1, dt * 12)) or angle
                self.tex:SetRotation(shown)
                self.tex:SetVertexColor(ArrowColor(shown))
            end
            return
        end
        local g = t and t.card and t.card.group
        local place, camp, camps = TargetPlace(g)
        -- inside a dungeon there's no map to point on: show nothing (it said "Feralas" in Dire Maul)
        if not place or (IsInInstance and IsInInstance()) then
            self.tex:Hide(); self.done:Hide(); self.dist:SetText(""); self.name:SetText("")
            return
        end
        -- someone who walks a route: aim at the route (checked 4 times a second)
        self.wpAge = (self.wpAge or 1) + dt
        if self.wpAge > 0.25 or self.wpFor ~= place then
            self.wpAge, self.wpFor = 0, place
            self.wp, self.via = nil, nil
            self.route = nil
            if not camps then self.wp, self.via = PocketWaypoint(place) end
            if not self.wp and not camps then
                self.route = RouteAim(place)
                if self.route then self.wp, self.via = self.route, "walks around" end
            end
        end
        -- several camps: "Lazy Peon - camp 2/4"; the arrow moves on by itself, no check mark
        local dn = place.dungeon and place.name ~= QCB.DungeonName(place.dungeon) and QCB.DungeonName(place.dungeon)
        self.name:SetText((place.name or "") .. (dn and ("  |cff9c8f76(" .. dn .. " entrance)|r") or "") .. (camps and ("  |cff9c8f76camp %d/%d|r"):format(camp, camps) or "")
            .. (self.wp and ("  |cff9c8f76(" .. self.via .. ")|r") or ""))
        local _, d = Bearing(self.route or place)
        local angle = Bearing(self.wp or place)
        -- "You're there" only at someone (or something) to talk to or click: for mobs and things
        -- to collect, the arrow keeps pointing
        -- (an NPC to accept from or hand in to, a flight master, a trainer; not an item to loot or
        -- an object on the ground)
        local first = g and g.steps[1]
        local atNpc = first and (((first.kind == "accept" or first.kind == "turnin") and g.npc and not first.object
            and not first.fromItem) or first.kind == "fly" or first.kind == "train")
        local there = d and d < 12
        if self.route then there = InSight(place.name) end
        if angle and there and not camps and atNpc then
            self.tex:Hide(); self.done:Show(); self.dist:SetText(self.route and "Close by" or "You're there")
            return
        end
        self.done:Hide()
        if angle then
            -- turn smoothly towards the new direction instead of jumping
            angle = Wrap(angle)
            shown = shown and (shown + Wrap(angle - shown) * math.min(1, dt * 12)) or angle
            self.tex:Show()
            self.tex:SetRotation(shown)
            self.tex:SetVertexColor(ArrowColor(shown))
        else
            shown = nil
            self.tex:Hide()
        end
        if d and d < 1e5 then
            self.dist:SetText(("%d yd"):format(math.floor(d / 5 + 0.5) * 5))
        else
            self.dist:SetText(QCB.ZoneName(place.zone))
        end
    end)
    RestorePos(a, "arrowPos", "TOP", UIParent, "TOP", 0, -120)
    return a
end

-- Active targets: the NPC you talk to and the mobs you kill for the next steps. Click one to
-- target it and put a raid mark on it. Usable quest items you carry come first. These are
-- secure buttons (targeting and using items need them), so they only change out of combat.
local targets
local pendingTargets = false
-- Up to 8 targets (the game has 8 raid marks: the star for NPCs, the other 7 for mobs) and 4
-- items. The current step's come first at full brightness; the next steps' are dimmed. Slots
-- wrap into rows of COLUMNS, so a quest with many mobs and things to gather stays compact.
local ENEMY_MARKS = { 8, 7, 2, 6, 3, 5, 4 } -- skull, cross, circle, square, diamond, moon, triangle
local FRIEND_MARK = 1                       -- star
local MAX_TARGETS, MAX_ITEMS, BTN, PAD, GAP, COLUMNS = 8, 4, 26, 6, 4, 6

local function ItemCount(id)
    local f = (C_Item and C_Item.GetItemCount) or GetItemCount
    return f and f(id) or 0
end

-- The item a quest gives you when you accept it, if it has a "Use:" effect (Earth Sapta for
-- Call of Earth: drink it, then hand the quest in). Letters and packages you only carry have
-- no use effect and aren't shown.
local function QuestUseItem(questId)
    local id = questId and ns.DB and QCB.get(ns.DB.Quest, "sourceItemId", questId)
    if type(id) ~= "number" or id <= 0 then return nil end
    local spell = (C_Item and C_Item.GetItemSpell) or GetItemSpell
    if spell and not spell(id) then return nil end
    return id
end

-- A mob you only need for items you have enough of already
local function OnlyForDone(quest, mob)
    local forItem = false
    for _, src in ipairs(QCB.ZoneGuide.ItemSources(quest)) do
        if src.from[mob] then
            forItem = true
            if not Journey.IsObjectiveDone(quest, src.item) then return false end
        end
    end
    if not forItem then return false end
    local obj = QCB.get(ns.DB.Quest, "objectives", quest) or {}
    for _, c in ipairs(obj[1] or {}) do if ns.DB.Npc.name(c[1]) == mob then return false end end
    for _, kc in ipairs(obj[5] or {}) do for _, n in ipairs(kc[1] or {}) do if ns.DB.Npc.name(n) == mob then return false end end end
    return true
end

-- { name, kind = "friend"|"enemy", icon, now = current step? }, { { id, now } }
local function TargetList()
    local list, seen, items, seenItem = {}, {}, {}, {}
    local function add(name, kind, icon, now)
        if type(name) == "string" and name ~= "" and not seen[name] and #list < MAX_TARGETS then
            seen[name] = true
            table.insert(list, { name = name, kind = kind, icon = icon, now = now })
        end
    end
    local function addItem(id, now)
        if id and not seenItem[id] and #items < MAX_ITEMS and ItemCount(id) > 0 then
            seenItem[id] = true
            table.insert(items, { id = id, now = now })
        end
    end
    -- the step you're on only, and not the mobs you're done with (Kul Tiras Sailor slain: 10/10)
    for i, g in ipairs(Groups()) do
        if i > 1 then break end
        local now = i == 1
        if now and g.npc and g.who and not g.steps[1].object then
            -- a quest to hand in: "?", also when you pick up the next one there (like over the
            -- NPC's head); "!" once only pickups are left
            local handIn = false
            for _, s in ipairs(g.steps) do if s.kind == "turnin" then handIn = true end end
            add(g.who, "friend", handIn and "Interface\\GossipFrame\\ActiveQuestIcon" or "Interface\\GossipFrame\\AvailableQuestIcon", true)
        end
        for _, s in ipairs(g.steps) do
            if now and s.kind == "train" and s.who then add(s.who, "friend", "Interface\\GossipFrame\\TrainerGossipIcon", true) end
            if now and s.kind == "fly" and s.who and s.who ~= "the flight master" then
                add(s.who, "friend", "Interface\\GossipFrame\\TaxiGossipIcon", true)
            end
            if s.kind == "collect" then
                if s.buy and s.who then add(s.who, "friend", "Interface\\GossipFrame\\VendorGossipIcon", now) end
                for _, m in ipairs(s.mobs or {}) do add(m, "enemy", nil, now) end
            elseif s.kind == "objectives" then
                local talk = s.quest and QCB.ZoneGuide.TalkTo(s.quest) or {}
                local shop = OnlyShopping(s.quest)
                if shop then add(shop.name, "friend", "Interface\\GossipFrame\\VendorGossipIcon", now) end
                for n, item in pairs(talk) do
                    if not Journey.IsObjectiveDone(s.quest, item) then add(n, "friend", "Interface\\GossipFrame\\GossipGossipIcon", now) end
                end
                for _, m in ipairs(shop and {} or QCB.ZoneGuide.WithSources(s.quest, s.mobs)) do
                    if not talk[m] and not Journey.IsObjectiveDone(s.quest, m) and not OnlyForDone(s.quest, m) then add(m, "enemy", nil, now) end
                end
                for _, u in ipairs(s.useItems or {}) do addItem(u.id, now) end
            elseif s.kind == "turnin" then
                addItem(QuestUseItem(s.quest), now)
            elseif s.kind == "accept" and s.fromItem then
                for _, m in ipairs(s.mobs or {}) do add(m, "enemy", nil, now) end
            end
        end
    end
    -- and the mobs around here for a later step
    local g = Groups()[1]
    for _, quest in ipairs(g and AlongQuests(g) or {}) do
        for _, o in ipairs(AlongNeeds(quest, g)) do
            for _, m in ipairs(o.mobs) do add(m, "enemy", nil, true) end
        end
    end
    return list, items
end

Journey.TargetList = TargetList

local EDGE = { 0.8, 0.63, 0.27 }
local EDGE_HOVER = { 1, 0.86, 0.35 }
local EDGE_ITEM = { 1, 0.82, 0 }

local function SlotBackdrop(b, edge)
    if not b.SetBackdrop then return end
    b:SetBackdrop({ bgFile = "Interface\\Buttons\\WHITE8x8", edgeFile = "Interface\\Buttons\\WHITE8x8",
        edgeSize = 1, insets = { left = 1, right = 1, top = 1, bottom = 1 } })
    b:SetBackdropColor(0.06, 0.045, 0.03, 0.95)
    b:SetBackdropBorderColor(edge[1], edge[2], edge[3], 0.9)
end

local function BuildTargets()
    local f = CreateFrame("Frame", "QuestweaverJourneyTargets", UIParent, BackdropTemplateMixin and "BackdropTemplate" or nil)
    f:SetSize(120, 50)
    f:SetFrameStrata("MEDIUM")
    MovableBy(f, "targetsPos")
    if f.SetBackdrop then
        f:SetBackdrop({ bgFile = "Interface\\Buttons\\WHITE8x8", edgeFile = "Interface\\Tooltips\\UI-Tooltip-Border",
            edgeSize = 10, insets = { left = 2, right = 2, top = 2, bottom = 2 } })
        f:SetBackdropColor(0.05, 0.04, 0.03, 0.82)
        f:SetBackdropBorderColor(EDGE[1], EDGE[2], EDGE[3], 0.9)
    end
    local title = f:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
    title:SetPoint("TOPLEFT", PAD + 1, -5)
    title:SetText(GOLD .. "Targets|r")
    f.title = title
    Tip(f, "Targets", "Click a target to target it and mark it; quest items: click to use. The current step's are bright, the next steps' dimmed. Drag to move; size, names and layout in Options > AddOns > Questweaver.")
    f.buttons, f.items = {}, {}
    local template = BackdropTemplateMixin and "SecureActionButtonTemplate,BackdropTemplate" or "SecureActionButtonTemplate"
    local function makeButton(isItem)
        local b = CreateFrame("Button", nil, f, template)
        b:SetSize(BTN, BTN)
        b:RegisterForClicks("AnyUp", "AnyDown")
        b.edge = isItem and EDGE_ITEM or EDGE
        SlotBackdrop(b, b.edge)
        b.icon = b:CreateTexture(nil, "ARTWORK")
        b.icon:SetPoint("TOPLEFT", 2, -2)
        b.icon:SetPoint("BOTTOMRIGHT", -2, 2)
        b.mark = b:CreateTexture(nil, "OVERLAY")
        b.mark:SetSize(11, 11)
        b.mark:SetPoint("BOTTOMRIGHT", 1, -1)
        b.mark:Hide()
        local hl = b:CreateTexture(nil, "HIGHLIGHT")
        hl:SetPoint("TOPLEFT", 1, -1)
        hl:SetPoint("BOTTOMRIGHT", -1, 1)
        QCB.Fill(hl, 1, 0.85, 0.4, 0.2)
        b.label = b:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
        b.label:SetWordWrap(false)
        if isItem then
            b.count = b:CreateFontString(nil, "OVERLAY", "NumberFontNormalSmall")
            b.count:SetPoint("BOTTOMRIGHT", -1, 1)
            b.cd = CreateFrame("Cooldown", nil, b, "CooldownFrameTemplate")
            b.cd:SetPoint("TOPLEFT", 2, -2)
            b.cd:SetPoint("BOTTOMRIGHT", -2, 2)
        end
        b:SetScript("OnEnter", function(self)
            if self.SetBackdropBorderColor then self:SetBackdropBorderColor(EDGE_HOVER[1], EDGE_HOVER[2], EDGE_HOVER[3], 1) end
            GameTooltip:SetOwner(self, "ANCHOR_TOP")
            if self.itemId then
                GameTooltip:SetItemByID(self.itemId)
                GameTooltip:AddLine("Click: use it.", 0.5, 0.5, 0.5)
            elseif self.targetName then
                GameTooltip:AddLine(self.targetName, self.enemy and 1 or 0.25, self.enemy and 0.45 or 1, self.enemy and 0.4 or 0.25)
                GameTooltip:AddLine("Click: target and mark it." .. (self.later and " (a later step)" or ""), 1, 1, 1)
            end
            GameTooltip:Show()
        end)
        b:SetScript("OnLeave", function(self)
            if self.SetBackdropBorderColor then self:SetBackdropBorderColor(self.edge[1], self.edge[2], self.edge[3], 0.9) end
            GameTooltip:Hide()
        end)
        b:Hide()
        return b
    end
    for i = 1, MAX_ITEMS do f.items[i] = makeButton(true) end
    for i = 1, MAX_TARGETS do f.buttons[i] = makeButton(false) end
    RestorePos(f, "targetsPos", "TOP", UIParent, "TOP", 0, -240)
    f:Hide()
    return f
end

local function ItemCooldown(b)
    if not (b.cd and b.itemId) then return end
    local start, duration = 0, 0
    if C_Container and C_Container.GetItemCooldown then
        start, duration = C_Container.GetItemCooldown(b.itemId)
    elseif GetItemCooldown then
        start, duration = GetItemCooldown(b.itemId)
    end
    if start and duration and duration > 0 then b.cd:SetCooldown(start, duration) else b.cd:Clear() end
end

local lastTargetsKey
local function UpdateTargets()
    local want = Journey.IsActive() and QCB.db and QCB.db.journeyTargets ~= false
    if InCombatLockdown() then pendingTargets = true; return end
    pendingTargets = false
    if not want then
        if targets then targets:Hide() end
        lastTargetsKey = nil
        return
    end
    targets = targets or BuildTargets()
    targets:SetScale(QCB.db.targetsScale or 1)
    local vertical = QCB.db.targetsVertical == true
    local names = QCB.db.targetsNames == true
    local list, items = TargetList()
    local parts = { vertical and "v" or "h", names and "n" or "-" }
    for _, it in ipairs(items) do table.insert(parts, "i" .. it.id .. "x" .. ItemCount(it.id) .. (it.now and "!" or "")) end
    for _, e in ipairs(list) do table.insert(parts, e.kind .. e.name .. (e.icon or "") .. (e.now and "!" or "")) end
    local key = table.concat(parts, "|")
    for _, b in ipairs(targets.items) do ItemCooldown(b) end
    if key == lastTargetsKey and targets:IsShown() == (#list + #items > 0) then return end
    lastTargetsKey = key

    -- A grid: COLUMNS slots per row (one column with names beside them when "in a column")
    local cols = vertical and 1 or COLUMNS
    local cellW = vertical and BTN or (names and 58 or BTN)
    local cellH = BTN + ((names and not vertical) and 12 or 0)
    local TOP = 18
    local pos, maxCol, rows = 0, 0, 0
    local function place(b, labelText, now)
        local col, row = pos % cols, math.floor(pos / cols)
        b:ClearAllPoints()
        b:SetPoint("TOPLEFT", PAD + col * (cellW + GAP) + (cellW - BTN) / 2, -TOP - row * (cellH + GAP))
        b.label:ClearAllPoints()
        if names and vertical then
            b.label:SetPoint("LEFT", b, "RIGHT", 6, 0)
            b.label:SetWidth(120)
            b.label:SetJustifyH("LEFT")
        elseif names then
            b.label:SetPoint("TOP", b, "BOTTOM", 0, -1)
            b.label:SetWidth(cellW)
            b.label:SetJustifyH("CENTER")
        end
        b.label:SetText(labelText)
        b.label:SetShown(names)
        b:SetAlpha(now and 1 or 0.55)
        b:Show()
        if col + 1 > maxCol then maxCol = col + 1 end
        rows = row + 1
        pos = pos + 1
    end

    for i, b in ipairs(targets.items) do
        local it = items[i]
        b.itemId, b.targetName = it and it.id, nil
        if it then
            local id = it.id
            b:SetAttribute("type", "item")
            b:SetAttribute("item", "item:" .. id)
            local icon = (C_Item and C_Item.GetItemIconByID and C_Item.GetItemIconByID(id)) or (GetItemIcon and GetItemIcon(id))
            b.icon.item = true
            b.icon:SetTexture(icon or 134400)
            b.icon:SetTexCoord(0.08, 0.92, 0.08, 0.92)
            local n = ItemCount(id)
            b.count:SetText(n > 1 and n or "")
            local name = (C_Item and C_Item.GetItemNameByID and C_Item.GetItemNameByID(id)) or ""
            place(b, "|cffffd100" .. name .. "|r", it.now)
            ItemCooldown(b)
        else
            b:Hide()
        end
    end
    local enemy = 0
    for i, b in ipairs(targets.buttons) do
        local e = list[i]
        b.itemId = nil
        if e then
            local mark
            if e.kind == "enemy" then
                enemy = enemy + 1
                mark = ENEMY_MARKS[enemy] or 8
                b.icon.item = true -- the mark over the mob has this color
                b.icon:SetTexture("Interface\\TargetingFrame\\UI-RaidTargetingIcon_" .. mark)
                b.icon:SetTexCoord(0, 1, 0, 1)
                b.mark:Hide()
            else
                mark = FRIEND_MARK
                b.icon:SetTexture(e.icon or "Interface\\GossipFrame\\GossipGossipIcon")
                b.icon:SetTexCoord(0, 1, 0, 1)
                b.mark.item = true
                b.mark:SetTexture("Interface\\TargetingFrame\\UI-RaidTargetingIcon_" .. mark)
                b.mark:Show()
            end
            b.targetName, b.enemy, b.later = e.name, e.kind == "enemy", not e.now
            b:SetAttribute("type", "macro")
            -- marks only through the game's own /tm command (WoW: Forever blocks SetRaidTarget
            -- from addon code); /tm 0 first so a second click doesn't take the mark off again
            b:SetAttribute("macrotext", ("/cleartarget\n/targetexact %s\n/tm 0\n/tm %d"):format(e.name, mark))
            place(b, (e.kind == "enemy" and "|cffff7060" or GREEN) .. e.name .. "|r", e.now)
        else
            b.targetName = nil
            b:Hide()
        end
    end
    local n = #list + #items
    local labelW = (names and vertical) and 126 or 0
    targets:SetSize(math.max(64, PAD * 2 + maxCol * (cellW + GAP) - GAP + labelW),
        TOP + rows * (cellH + GAP) - GAP + PAD)
    targets:SetShown(n > 0)
end
Journey.UpdateTargets = UpdateTargets

local function ShowExtras(show)
    local wantArrow = show and QCB.db and QCB.db.journeyArrow ~= false
    if wantArrow then
        arrow = arrow or BuildArrow()
        arrow:SetScale(QCB.db.arrowScale or 1)
        arrow:Show()
    elseif arrow then
        arrow:Hide()
    end
    UpdateTargets()
end
Journey.ShowExtras = function() ShowExtras(Journey.IsActive()) end

local extrasEv = CreateFrame("Frame")
extrasEv:RegisterEvent("PLAYER_REGEN_ENABLED")
extrasEv:RegisterEvent("BAG_UPDATE_DELAYED")
extrasEv:RegisterEvent("BAG_UPDATE_COOLDOWN")
extrasEv:SetScript("OnEvent", function(_, event)
    if event == "PLAYER_REGEN_ENABLED" then
        if pendingTargets then UpdateTargets() end
    elseif Journey.IsActive() then
        UpdateTargets()
    end
end)

function Journey.ShowTracker(show)
    ShowExtras(show)
    if show then
        if not t then Build() end
        local s = Journey.State()
        if s.trackerPos then
            t:ClearAllPoints()
            t:SetPoint(s.trackerPos[1], UIParent, s.trackerPos[2], s.trackerPos[3], s.trackerPos[4])
        end
        if s.trackerSize then t:SetSize(s.trackerSize[1], s.trackerSize[2]) end
        t:Show()
        Layout()
    elseif t then
        t:Hide()
        PinPlace(nil)
    end
end

local onChangedBefore = Journey.OnChanged
Journey.OnChanged = function()
    if onChangedBefore then onChangedBefore() end
    Layout()
    if QCB.OnJourneyChanged then QCB.OnJourneyChanged() end
end

-- kill/loot counts change without a step finishing
local ev = CreateFrame("Frame")
ev:RegisterEvent("QUEST_LOG_UPDATE")
ev:RegisterEvent("PLAYER_XP_UPDATE")
local pending
ev:SetScript("OnEvent", function()
    if pending then return end
    pending = true
    C_Timer.After(0.2, function() pending = false; Layout() end)
end)

-- The tracker's text, without colors (for /qw selftest and testing)
function Journey.TrackerText(maxGroups)
    local out = {}
    for i, g in ipairs(Groups()) do
        if i > (maxGroups or 6) then break end
        local lines = GroupLines(g, i > 1)
        if i == 1 then for _, l in ipairs(AlongLines(g)) do table.insert(lines, l) end end
        for k, l in ipairs(lines) do
            l = l:gsub("|T.-|t", ""):gsub("|c%x%x%x%x%x%x%x%x", ""):gsub("|r", "")
            table.insert(out, (k == 1 and (i == 1 and "Now " or ("%02d  "):format(i)) or "     ") .. l)
        end
    end
    return out
end

----------------------------------------------------------------------------------------------
-- Right-click menu on a step: you decide (the automatic planner never reorders the next steps,
-- but you always can)
----------------------------------------------------------------------------------------------

local menu
local function BuildMenu()
    local m = CreateFrame("Frame", "QuestweaverJourneyMenu", UIParent, BackdropTemplateMixin and "BackdropTemplate" or nil)
    m:SetFrameStrata("DIALOG")
    m:SetSize(170, 116)
    m:EnableMouse(true)
    m:Hide()
    if m.SetBackdrop then
        m:SetBackdrop({ bgFile = "Interface\\Buttons\\WHITE8x8", edgeFile = "Interface\\Tooltips\\UI-Tooltip-Border",
            edgeSize = 12, insets = { left = 3, right = 3, top = 3, bottom = 3 } })
        m:SetBackdropColor(0.05, 0.04, 0.03, 0.96)
        m:SetBackdropBorderColor(0.8, 0.63, 0.27, 1)
    end
    m.title = m:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
    m.title:SetPoint("TOPLEFT", 8, -7)
    m.title:SetPoint("RIGHT", -8, 0)
    m.title:SetJustifyH("LEFT")
    m.title:SetWordWrap(false)
    local items = {
        { "Skip this step", function(id, step)
            if not step and Journey.plan then
                for _, s in ipairs(Journey.plan.steps) do if s.quest == id and not s.done then step = s; break end end
            end
            if step then Journey.SkipStep(step) end
        end },
        { "Do this next", function(id) Journey.MoveQuest(id, "next") end },
        { "Do it later", function(id) Journey.MoveQuest(id, "later") end },
        { "Leave it out", function(id) Journey.Skip(id) end },
    }
    for i, it in ipairs(items) do
        local b = CreateFrame("Button", nil, m)
        b:SetSize(154, 18)
        b:SetPoint("TOPLEFT", 8, -8 - i * 20)
        b:SetHighlightTexture("Interface\\QuestFrame\\UI-QuestTitleHighlight", "ADD")
        local fs = b:CreateFontString(nil, "OVERLAY", "GameFontHighlight")
        fs:SetPoint("LEFT", 4, 0)
        fs:SetText(it[1])
        b:SetScript("OnClick", function()
            m:Hide()
            if m.questId then it[2](m.questId, m.step) end
        end)
    end
    -- close when you click anywhere else
    m:SetScript("OnShow", function(self) self.shownAt = GetTime() end)
    -- a quick click is over before the next frame looks: listen for the click itself too
    if m.RegisterEvent and pcall(m.RegisterEvent, m, "GLOBAL_MOUSE_DOWN") then
        m:SetScript("OnEvent", function(self)
            if self:IsShown() and GetTime() - (self.shownAt or 0) > 0.2 and not self:IsMouseOver() then self:Hide() end
        end)
    end
    m:SetScript("OnUpdate", function(self)
        if GetTime() - (self.shownAt or 0) > 0.2 and (IsMouseButtonDown("LeftButton") or IsMouseButtonDown("RightButton"))
            and not self:IsMouseOver() then
            self:Hide()
        end
    end)
    table.insert(UISpecialFrames, "QuestweaverJourneyMenu")
    return m
end

function Journey.ShowStepMenu(anchor, questId, step)
    if not questId then return end
    menu = menu or BuildMenu()
    menu.questId, menu.step = questId, step
    menu.title:SetText(GOLD .. QCB.QuestName(questId) .. "|r")
    menu:ClearAllPoints()
    local x, y = GetCursorPosition()
    local scale = UIParent:GetEffectiveScale()
    menu:SetPoint("TOPLEFT", UIParent, "BOTTOMLEFT", x / scale, y / scale)
    menu:Show()
end
