-- Questweaver - zone guides
--
-- Builds a RestedXP guide for every quest in one zone that this character can still do, from
-- QuestieDB's data: quest givers, objectives, chains, levels and measured quest XP. It is
-- generated, not hand-written and not playtested by default, so the chat summary says so.
--
-- How the route is made:
--  1. Pick the quests: in this zone, for your faction/race/class, not done, not blocked
--     (reputation, profession, ...), giver / objectives / turn-in inside the zone, and every
--     prerequisite either done or in the guide too. Gray quests are left out unless a later
--     quest needs them.
--  2. Every quest becomes up to three tasks with a place on the map: accept (the quest giver),
--     objectives (the middle of where its mobs / objects are) and turn in.
--  3. A first route always goes to the nearest task you can do next (accept before objectives
--     before turn in, prerequisites first, level requirements respected using quest XP).
--  4. The route is then improved: tasks and short runs of tasks are moved to wherever they make
--     the total distance shortest, as long as every rule above still holds.
--  5. Quests that cost a long detour for little XP are dropped (and listed in chat).
--  6. Where the route reaches a quest you may not have the level for yet, a "reach level X"
--     step is added; RestedXP ticks it off by itself if you're already there.

local ADDON, ns = ...
local QCB = ns.QCB
local ST = QCB.ST
local get = QCB.get

local ZoneGuide = {}
QCB.ZoneGuide = ZoneGuide

ZoneGuide.PREFIX = "Zone: "

local function Lib() return ns.DB end
local function Catchup() return QCB.Catchup end

-- Classic Era XP needed for each level (calibrated against your real XP bar at runtime, in case
-- Forever's curve differs)
local XP_TO_LEVEL = {
    400, 900, 1400, 2100, 2800, 3600, 4500, 5400, 6500, 7600, 8800, 10100, 11400, 12900, 14400,
    16000, 17700, 19400, 21300, 23200, 25200, 27300, 29400, 31700, 34000, 36400, 38900, 41400,
    44300, 47400, 50800, 54500, 58600, 62800, 67100, 71600, 76100, 80800, 85700, 90700, 95800,
    101000, 106300, 111800, 117500, 123200, 129100, 135100, 141200, 147500, 153900, 160400,
    167100, 173900, 180800, 187900, 195000, 202300, 209800,
}
-- Quest XP is only part of what you earn while questing (mobs you kill on the way). Used only
-- to estimate your level along the route; real levels are checked in game by RestedXP.
local KILL_XP_FACTOR = 1.4
-- A dungeon run's kills, as a share of a level at your level: only for the estimate of your level
-- along the route (a cautious figure; the journey plans again with your real level after the run)
local DUNGEON_KILL_LEVELS = 0.3
-- how much nearer the steps a chosen dungeon run waits for look to the route (they come sooner)
local RUN_PULL = tonumber(os and os.getenv and os.getenv("QW_RUNPULL") or "") or 0.1
-- Dropping quests that aren't worth the trip. Every quest costs time anyway: QUEST_SECONDS with
-- objectives, QUICK_QUEST_SECONDS for talk/deliver quests. A detour adds detour / speed seconds.
-- A quest is dropped when its XP per second, detour included, falls below half of what a typical
-- quest of this zone gives (median XP in QUEST_SECONDS). Mounted, that allows a median quest about
-- 2100 yards of detour, one with 2/3 of the median XP about 700, one with half the median none;
-- a talk/deliver quest with 1/3 of the median XP still about 1000.
local QUEST_SECONDS = 210       -- a quest with objectives (kill, loot, use)
local QUICK_QUEST_SECONDS = 40  -- a quest without objectives (talk to someone, deliver something)
local MIN_RATE = 0.5            -- share of the zone's typical XP per second a quest must reach
-- yards per second: on foot, or mounted from level 40
local function Speed() return UnitLevel("player") >= 40 and 10 or 7 end
local MIN_DETOUR_TO_DROP = 250
local MAX_POINTS = 60
local TIME_BUDGET_MS = 400

----------------------------------------------------------------------------------------------
-- Level simulation
----------------------------------------------------------------------------------------------

local function NewSim()
    local level = UnitLevel("player")
    local cal = 1
    local base = XP_TO_LEVEL[level]
    local max = UnitXPMax and UnitXPMax("player")
    if base and max and max > 0 then cal = max / base end
    return { level = level, xp = UnitXP and UnitXP("player") or 0, cal = cal }
end

-- Typical quest XP by quest level (median of the quests whose XP we know, smoothed over 5
-- levels). About 40% of quests, most of WoW Forever's own, have no XP figure in the data; they
-- count with this instead of as worthless (they used to never make it into the journey).
local TYPICAL_XP = {
    40, 90, 170, 270, 340, 450, 540, 480, 630, 630, 630, 630, 880, 880, 880, 980, 1050, 1150, 1150, 1250,
    1250, 1400, 1650, 1950, 2000, 2000, 2000, 2100, 1850, 1900, 2350, 2450, 2050, 2100, 2100, 2700, 2750, 2850,
    2850, 3000, 3000, 3150, 3450, 3600, 3600, 3900, 3900, 4400, 4400, 4550, 4700, 4700, 4200, 4200, 4200, 4500,
    4650, 6600, 6600, 6600,
}

-- Quest series with little XP and no figure in the data: the libraries' book quests (find a
-- book, bring it to the librarian in Stormwind / Undercity). Seen in game: 77 XP for a level 20
-- book, 288 for a level 35 one, not the ~600-1000 a typical unknown quest counts with; a
-- hand-made guide leaves them out too.
local LOW_XP_FINISHER = { [211022] = true, [211033] = true }
local function LowXPSeries(id)
    local fb = get(Lib().Quest, "finishedBy", id)
    local npc = type(fb) == "table" and type(fb[1]) == "table" and fb[1][1]
    return npc and LOW_XP_FINISHER[npc] or false
end
ZoneGuide.LowXPSeries = LowXPSeries

local function QuestXPAt(id, level)
    local e = Lib().QuestXP(id)
    local q = QCB.quests and QCB.quests[id]
    local xp = e and e[2] or 0
    if xp <= 0 and QCB.LearnedXP then xp = QCB.LearnedXP(id) or 0 end -- seen in game
    if xp <= 0 and q and q.level and q.level > 0 then
        xp = (TYPICAL_XP[math.min(60, q.level)] or 0) * (LowXPSeries(id) and 0.08 or 0.5) -- unknown: cautious (seen in game replaces it)
    end
    local qlevel = (e and e[1]) or (q and q.level) or level
    local diff = level - qlevel
    if diff >= 10 then
        xp = xp * 0.1
    elseif diff > 5 then
        xp = xp * (1 - 0.2 * (diff - 5))
    end
    return xp
end

local function AddXP(s, amount)
    s.xp = s.xp + amount
    while XP_TO_LEVEL[s.level] and s.xp >= XP_TO_LEVEL[s.level] * s.cal do
        s.xp = s.xp - XP_TO_LEVEL[s.level] * s.cal
        s.level = s.level + 1
    end
end

----------------------------------------------------------------------------------------------
-- Places
----------------------------------------------------------------------------------------------

local function ZoneOf(areaId) return areaId and QCB.ParentZone(areaId) or nil end

local function WithPos(loc)
    if loc then loc.pos = Catchup().WorldPos(loc) end
    return loc
end

-- Spawn points of NPCs or objects; in `zoneId` only, or anywhere when zoneId is nil
local function SpawnPoints(kind, ids, zoneId, out)
    local lib = Lib()
    local entity = (kind == "npc") and lib.Npc or lib.Object
    for _, entry in ipairs(ids) do
        local id, need = entry, nil
        if type(entry) == "table" then id, need = entry.id, entry.need end
        local spawns = get(entity, "spawns", id)
        if type(spawns) == "table" then
            for z, list in pairs(spawns) do
                if type(list) == "table" and (zoneId == nil or ZoneOf(z) == zoneId) and not QCB.IsDungeon(z) then
                    local n = #list
                    local stepN = math.max(1, math.floor(n / 20))
                    for i = 1, n, stepN do
                        local c = list[i]
                        if type(c) == "table" and type(c[1]) == "number" and c[1] >= 0 and c[2] then
                            local loc = WithPos({ zone = z, x = c[1], y = c[2], kind = kind, id = id,
                                name = get(entity, "name", id), need = need })
                            if loc.pos then table.insert(out, loc) end
                        end
                    end
                end
            end
        end
    end
    return out
end

local function Dist(a, b) return Catchup().Distance(a, b) end

-- On foot (Roads.lua); a straight line where the ground isn't known. A real walk is about 1.4 times the
-- straight line, and the planner's yards ("close by", costs) were set for straight lines: so it counts
-- 72% of it (9 starts x 300 steps: 1277 real yards per quest; unscaled 1420, straight lines 1373).
local ON_FOOT = 0.72
local function OnFoot(a, b)
    local d = QCB.Roads and QCB.Roads.Walk(a, b)
    return d and d * ON_FOOT or Dist(a, b)
end

-- Walking distance: on foot, and into or out of a pocket (Data\Pockets.lua), which goes
-- through its entrance. From Spirit Rock, Pal'juh in Kolkar Crag is 150 yards away on the map
-- but the walk is down the hidden path and round to the crag's entrance. Pockets can be inside
-- pockets (Spirit Rock inside the Valley of Trials): you go out through each one you leave and
-- in through each one you enter.
local pocketCache
local function Pockets()
    if pocketCache then return pocketCache end
    local list, W = {}, Catchup().WorldPos
    for _, p in ipairs(ns.Data and ns.Data.pockets or {}) do
        local doors = {}
        for _, d in ipairs(p.doors or {}) do
            local w = W({ zone = p.zone, x = d[1], y = d[2] })
            if w then doors[#doors + 1] = w end
        end
        local e = { r = p.r, doors = doors, name = p.name, zone = p.zone, data = p }
        if p.poly then
            e.poly = {}
            for _, v in ipairs(p.poly) do
                local w = W({ zone = p.zone, x = v[1], y = v[2] })
                if w then e.poly[#e.poly + 1] = w end
            end
            if #e.poly >= 3 then
                e.cont = e.poly[1].cont
                local area = 0
                for i = 1, #e.poly do
                    local a, b = e.poly[i], e.poly[i % #e.poly + 1]
                    area = area + a.x * b.y - b.x * a.y
                end
                e.area = math.abs(area) / 2
            else
                e.poly = nil
            end
        else
            e.center = W({ zone = p.zone, x = p.x, y = p.y })
            e.r = p.r or 50
            e.area = math.pi * e.r * e.r
            e.cont = e.center and e.center.cont
        end
        if (e.poly or e.center) and #doors > 0 then table.insert(list, e) end
    end
    -- innermost first
    table.sort(list, function(a, b) return a.area < b.area end)
    -- only cache once the maps are known (they are once the game has loaded)
    if #list > 0 or #(ns.Data and ns.Data.pockets or {}) == 0 then pocketCache = list end
    return list
end

local function Inside(p, pos)
    if pos.cont ~= p.cont then return false end
    if p.center then return (Dist(pos, p.center) or 1e9) <= p.r end
    local inside, poly = false, p.poly
    local j = #poly
    for i = 1, #poly do
        local a, b = poly[i], poly[j]
        if (a.y > pos.y) ~= (b.y > pos.y) and pos.x < (b.x - a.x) * (pos.y - a.y) / (b.y - a.y) + a.x then
            inside = not inside
        end
        j = i
    end
    return inside
end

-- every pocket you're in, innermost first
local function PocketsAt(pos)
    local out = {}
    if not pos then return out end
    for _, p in ipairs(Pockets()) do
        if Inside(p, pos) then out[#out + 1] = p end
    end
    return out
end

local function PocketOf(pos) return PocketsAt(pos)[1] end

local function Walk(a, b)
    if not a or not b then return Dist(a, b) end
    local pa, pb = PocketsAt(a), PocketsAt(b)
    if #pa == 0 and #pb == 0 then return OnFoot(a, b) end
    local inB, inA = {}, {}
    for _, p in ipairs(pb) do inB[p] = true end
    for _, p in ipairs(pa) do inA[p] = true end
    local route = {}
    for _, p in ipairs(pa) do if not inB[p] then route[#route + 1] = p end end           -- out, inner to outer
    for i = #pb, 1, -1 do if not inA[pb[i]] then route[#route + 1] = pb[i] end end       -- in, outer to inner
    local total, cur = 0, a
    for _, p in ipairs(route) do
        local best, bestD
        for _, d in ipairs(p.doors) do
            local dd = Dist(cur, d)
            if dd and (not bestD or dd < bestD) then best, bestD = d, dd end
        end
        if not best then return Dist(a, b) end
        total, cur = total + bestD, best
    end
    -- (inside a pocket the last bit is a straight line from its entrance)
    return total + ((#pb == 0 and OnFoot or Dist)(cur, b) or 1e6)
end
ZoneGuide.Walk, ZoneGuide.PocketOf, ZoneGuide.PocketsAt = Walk, PocketOf, PocketsAt
function ZoneGuide.ResetPockets() pocketCache = nil end

-- The spawn point closest to all the others: a real spot in the middle of where things are
local function Medoid(points)
    local n = #points
    if n == 0 then return nil end
    if n > MAX_POINTS then
        local sampled, stepN = {}, n / MAX_POINTS
        for i = 0, MAX_POINTS - 1 do sampled[#sampled + 1] = points[math.floor(i * stepN) + 1] end
        points, n = sampled, #sampled
    end
    local best, bestSum
    for i = 1, n do
        local a, s = points[i].pos, 0
        for j = 1, n do s = s + (Dist(a, points[j].pos) or 0) end
        if not bestSum or s < bestSum then best, bestSum = points[i], s end
    end
    return best
end

-- Set by ZoneGuide.PlanSteps for the journey: quest ids of the dungeons you chose to do
-- ({ [questId] = dungeonId }). Those dungeon quests are planned like any other (pick them up on
-- the way, run the dungeon with a group, hand them in after); every other dungeon quest is left
-- out, as before.
local DUNGEON_OK
-- Dungeons an endgame chain needs: more than one run allowed ([areaId] = true), each run its own
-- visit (the Seal of Ascension: gems in Lower Blackrock Spire, Emberstrife outside, back to Vaelan)
local MULTI_RUN
local GROUP_OK -- quests of your endgame goals: elites in them are fine (you go with a group)
local MAX_RUNS = 6

-- An NPC or object (from a list) that stands only inside a dungeon (the data has no map spot
-- for it): { kind, id, name, zone = the dungeon's area } or nil
local function GiverInDungeon(list, kind)
    local entity = kind == "npc" and Lib().Npc or Lib().Object
    for _, id in ipairs(type(list) == "table" and list or {}) do
        local spawns = get(entity, "spawns", id)
        if type(spawns) == "table" then
            for z in pairs(spawns) do
                if QCB.DungeonId(z) then
                    return { kind = kind, id = id, name = get(entity, "name", id) or ("#" .. id), zone = z }
                end
            end
        end
    end
    return nil
end

-- An NPC or object (from a list) standing in the zone
local function GiverIn(list, kind, zoneId)
    for _, id in ipairs(type(list) == "table" and list or {}) do
        local loc = Catchup().EntityLoc(kind, id, zoneId)
        if loc and loc.zone and ZoneOf(loc.zone) == zoneId then return WithPos(loc) end
    end
    return nil
end

-- First NPC/object of a list wherever it is (to say where a quest starts or ends instead)
local function GiverAnywhere(list, kind)
    for _, id in ipairs(type(list) == "table" and list or {}) do
        local loc = Catchup().EntityLoc(kind, id, nil)
        if loc and loc.zone then return loc end
    end
    return nil
end

local function ItemName(id) return get(Lib().Item, "name", id) or ("item #" .. tostring(id)) end

-- An NPC or object that stands in several places (the Minor Manifestation of Earth is at
-- Spirit Rock in Durotar and at Kodo Rock in Mulgore): the spawn closest to `ref`. One in another race's
-- starting zone only when there's no other (it's in Dun Morogh too: a tauren in Tirisfal was sent there)
local CITY = { [1637] = true, [1638] = true, [1497] = true, [1519] = true, [1537] = true, [1657] = true }
local function OtherStart(zone)
    local z = zone and QCB.ParentZone(zone)
    return z and not CITY[z] and ZoneGuide.IsForeignHome(z) and 1e7 or 0
end
local function NearestSpawn(loc, ref)
    if not (loc and ref and (loc.kind == "npc" or loc.kind == "object") and loc.id) then return loc end
    local entity = loc.kind == "npc" and Lib().Npc or Lib().Object
    local spawns = get(entity, "spawns", loc.id)
    if type(spawns) ~= "table" then return loc end
    local best, bestD = loc, loc.pos and Dist(loc.pos, ref) or nil
    if bestD then bestD = bestD + OtherStart(loc.zone) end
    for z, list in pairs(spawns) do
        if type(list) == "table" and not QCB.IsDungeon(z) then
            local other = OtherStart(z)
            for _, c in ipairs(list) do
                if type(c) == "table" and type(c[1]) == "number" and c[1] >= 0 and c[2] then
                    local l = WithPos({ zone = z, x = c[1], y = c[2], kind = loc.kind, id = loc.id, name = loc.name })
                    local d = l.pos and Dist(l.pos, ref)
                    d = d and d + other
                    if d and (not bestD or d < bestD) then best, bestD = l, d end
                end
            end
        end
    end
    return best
end

-- The one mob that drops an item, when it roams far (Washte Pawne, 440 yards; Aean Swiftriver, 2700): you
-- take its quest when you meet it, you don't go looking (the owner, 2026-12-31). The journey only.
-- (Ursangous, Shadumbra and Sharptalon walk about 300 yards: those you can find.)
local ROAMS, ROAMS_SPAWNS = 400, 6
local LOOK_FOR = true
local roamer = {}
local function Roamer(itemId, drops)
    if roamer[itemId] == nil then
        roamer[itemId] = false
        local n = #drops == 1 and drops[1]
        local pts, count = {}, 0
        local function add(z, c)
            local w = type(c) == "table" and type(c[1]) == "number" and c[1] >= 0 and c[2]
                and Catchup().WorldPos({ zone = z, x = c[1], y = c[2] })
            if w then table.insert(pts, w) end
        end
        for z, list in pairs(n and get(Lib().Npc, "spawns", n) or {}) do
            for _, c in ipairs(type(list) == "table" and list or {}) do count = count + 1; add(z, c) end
        end
        if n and count > 0 and count <= ROAMS_SPAWNS then
            for z, list in pairs(ns.DB.PathsOf(n)) do
                for _, path in ipairs(type(list) == "table" and list or {}) do
                    if type(path) == "table" and type(path[1]) == "table" then
                        for _, c in ipairs(path) do add(z, c) end
                    else
                        add(z, path)
                    end
                end
            end
            for i = 1, #pts do
                for j = i + 1, #pts do
                    local d = Dist(pts[i], pts[j])
                    if d and d >= ROAMS and d < 1e5 then roamer[itemId] = get(Lib().Npc, "name", n) or "a mob" end
                end
            end
        end
    end
    return roamer[itemId] or nil
end

-- Where to accept: { loc } or nil, reason
local function StartInfo(qid, zoneId, anywhere)
    local sb = get(Lib().Quest, "startedBy", qid)
    if type(sb) ~= "table" then return nil, "the data doesn't say who gives this quest" end
    local loc = GiverIn(sb[1], "npc", zoneId) or GiverIn(sb[2], "object", zoneId)
    if loc then return loc end
    if type(sb[3]) == "table" and sb[3][1] then
        -- started by an item: kill/loot where it drops, then use it
        local itemId = sb[3][1]
        local drops = get(Lib().Item, "npcDrops", itemId) or {}
        local objDrops = get(Lib().Item, "objectDrops", itemId) or {}
        local who = not LOOK_FOR and #objDrops == 0 and not (QCB.GoalNeeds and QCB.GoalNeeds(qid)) and Roamer(itemId, drops)
        if who then
            local count = (C_Item and C_Item.GetItemCount) or GetItemCount
            if not count or (count(itemId) or 0) == 0 then
                return nil, ("starts with %s from %s, who roams far: take it if you meet them"):format(ItemName(itemId), who)
            end
        end
        local pts = SpawnPoints("npc", drops, zoneId, {})
        SpawnPoints("object", objDrops, zoneId, pts)
        local m = Medoid(pts)
        if not m then
            -- drops only inside a dungeon or raid (the Head of Nefarian): only with that dungeon
            local inside = GiverInDungeon(drops, "npc") or GiverInDungeon(objDrops, "object")
            if inside then
                if not (DUNGEON_OK and DUNGEON_OK[qid]) then
                    return nil, ("starts with %s, which drops inside %s"):format(ItemName(itemId), QCB.ZoneName(inside.zone) or "a dungeon")
                end
                return { kind = "item", item = itemId, name = ItemName(itemId), mobs = { inside.name }, zone = inside.zone }
            end
        end
        -- nothing says where to get it (a Craftsman's Writ, and it asks for crafted goods): only
        -- when you have it already. The journey crossed the sea back and forth for these.
        -- (not in a dungeon you chose, nor after an earlier quest: that one gives it)
        local q = QCB.quests and QCB.quests[qid]
        local after = q and ((q.preSingle and q.preSingle[1]) or (q.preGroup and q.preGroup[1]))
        if not m and not after and not (DUNGEON_OK and DUNGEON_OK[qid]) then
            local f = (C_Item and C_Item.GetItemCount) or GetItemCount
            if not f or (f(itemId) or 0) == 0 then
                return nil, ("starts with %s, and the data doesn't say where to get it"):format(ItemName(itemId))
            end
        end
        local mobs, seen = {}, {}
        for _, n in ipairs(drops) do
            local name = get(Lib().Npc, "name", n)
            if name and not seen[name] and #mobs < 3 then seen[name] = true; table.insert(mobs, name) end
        end
        return { kind = "item", item = itemId, name = ItemName(itemId), mobs = mobs,
                 zone = m and m.zone, x = m and m.x, y = m and m.y, pos = m and m.pos }
    end
    local away = GiverAnywhere(sb[1], "npc") or GiverAnywhere(sb[2], "object")
    if away and anywhere then return WithPos(away) end
    if away then return nil, ("starts outside this zone (%s)"):format(QCB.ZoneName(ZoneOf(away.zone))) end
    if DUNGEON_OK and DUNGEON_OK[qid] then
        local inside = GiverInDungeon(sb[1], "npc") or GiverInDungeon(sb[2], "object")
        if inside then return inside end
    end
    return nil, "the data doesn't say who gives this quest"
end

local function EndInfo(qid, zoneId, anywhere)
    local fb = get(Lib().Quest, "finishedBy", qid)
    if type(fb) ~= "table" then return nil, "the data doesn't say where to turn it in" end
    local loc = GiverIn(fb[1], "npc", zoneId) or GiverIn(fb[2], "object", zoneId)
    if loc then return loc end
    local away = GiverAnywhere(fb[1], "npc") or GiverAnywhere(fb[2], "object")
    if away and anywhere then return WithPos(away) end
    if away then return nil, ("turned in outside this zone (%s)"):format(QCB.ZoneName(ZoneOf(away.zone))) end
    if DUNGEON_OK and DUNGEON_OK[qid] then
        local inside = GiverInDungeon(fb[1], "npc") or GiverInDungeon(fb[2], "object")
        if inside then return inside end
    end
    return nil, "the data doesn't say where to turn it in"
end

-- Which mobs to name for each item a quest wants: { { item = name, mobs = { up to 2 }, from = { [mob] = true } } }.
-- Not the ones you kill for the quest anyway (The Guns of Northwatch: the captain has one Theramore
-- Medal, the marines have the other nine), unless nobody else drops it. Not NPCs of
-- your faction, nor items friendly people give you (TalkTo); plainstriders are "friendly" to both sides
-- in the data and still what you hunt.
local SOURCES = 2
local sourceCache = {}
function ZoneGuide.ItemSources(qid)
    if sourceCache[qid] then return sourceCache[qid] end
    local lib, out = Lib(), {}
    local obj = get(lib.Quest, "objectives", qid) or {}
    local q = QCB.quests and QCB.quests[qid]
    local zone = q and q.zone and QCB.ParentZone(q.zone)
    local side = (UnitFactionGroup("player") or ""):sub(1, 1)
    local kill = {}
    for _, c in ipairs(obj[1] or {}) do kill[c[1]] = true end
    for _, kc in ipairs(obj[5] or {}) do for _, n in ipairs(kc[1] or {}) do kill[n] = true end end
    for _, it in ipairs(obj[3] or {}) do
        local here, strong, away, killed, from = {}, {}, {}, {}, {}
        local function friendly(n)
            local f = get(lib.Npc, "friendlyToFaction", n)
            return side ~= "" and type(f) == "string" and f:find(side, 1, true) ~= nil, f
        end
        local given = true
        for _, n in ipairs(get(lib.Item, "npcDrops", it[1]) or {}) do if not friendly(n) then given = false; break end end
        for _, n in ipairs(given and {} or ns.DB.DropsNear(it[1], zone, 8)) do
            local name = get(lib.Npc, "name", n)
            local mine, f = friendly(n)
            if name and not from[name] and not (mine and f ~= "AH") then
                from[name] = true
                local near = (get(lib.Npc, "rank", n) or 0) > 0 and strong or here -- (rares and elites: last)
                table.insert(kill[n] and killed or (ns.DB.LivesIn(n, zone) and near or away), name)
            end
        end
        for _, name in ipairs(strong) do table.insert(here, name) end
        local list = #here > 0 and here or #away > 0 and away or killed
        local mobs = {}
        for i = 1, math.min(SOURCES, #list) do mobs[i] = list[i] end
        local item = get(lib.Item, "name", it[1])
        if item and #mobs > 0 then table.insert(out, { item = item, mobs = mobs, from = from, only = list == killed }) end
    end
    sourceCache[qid] = out
    return out
end

-- The mobs of a step, and for each item none of them stands for, the ones that drop it
function ZoneGuide.WithSources(qid, mobs)
    local lib, out, has, kill = Lib(), {}, {}, {}
    for _, c in ipairs((get(lib.Quest, "objectives", qid) or {})[1] or {}) do kill[get(lib.Npc, "name", c[1]) or ""] = true end
    for _, m in ipairs(mobs or {}) do has[m] = true; table.insert(out, m) end
    for _, src in ipairs(ZoneGuide.ItemSources(qid)) do
        local named = false
        for m in pairs(has) do if src.from[m] and (src.only or not kill[m]) then named = true end end
        if not named then
            for _, m in ipairs(src.mobs) do if not has[m] then has[m] = true; table.insert(out, m) end end
        end
    end
    return out
end

-- Objectives: count, the place in the middle of them, what to kill / loot / use
local function ObjectiveInfo(qid, zoneId, anywhere)
    local lib = Lib()
    local obj = get(lib.Quest, "objectives", qid) or {}
    local trigger = get(lib.Quest, "triggerEnd", qid)
    local count = #(obj[1] or {}) + #(obj[2] or {}) + #(obj[3] or {}) + (obj[4] and 1 or 0)
        + #(obj[5] or {}) + (type(obj[6]) == "number" and obj[6] or #(obj[6] or {})) + (trigger and 1 or 0)
    local npcs, objs, mobs, things, seenMob, seenThing = {}, {}, {}, {}, {}, {}
    local function addMob(id, need)
        if type(id) ~= "number" then return end
        local name = get(lib.Npc, "name", id)
        table.insert(npcs, { id = id, need = need or name })
        if name and not seenMob[name] and #mobs < 3 then seenMob[name] = true; table.insert(mobs, name) end
    end
    local function addObj(id, need)
        if type(id) ~= "number" then return end
        local name = get(lib.Object, "name", id)
        table.insert(objs, { id = id, need = need or name })
        if name and not seenThing[name] and #things < 3 then seenThing[name] = true; table.insert(things, name) end
    end
    for _, c in ipairs(obj[1] or {}) do addMob(c[1]) end
    for _, kc in ipairs(obj[5] or {}) do for _, n in ipairs(kc[1] or {}) do addMob(n) end end
    for _, o in ipairs(obj[2] or {}) do addObj(o[1]) end
    for _, it in ipairs(obj[3] or {}) do
        local itemName = get(lib.Item, "name", it[1])
        for _, n in ipairs(ns.DB.DropsNear(it[1], zoneId, 8)) do
            addMob(n, itemName)
        end
        for i, o in ipairs(get(lib.Item, "objectDrops", it[1]) or {}) do
            if i > 4 then break end
            addObj(o, itemName)
        end
    end
    local pts = SpawnPoints("npc", npcs, zoneId, {})
    SpawnPoints("object", objs, zoneId, pts)
    if type(trigger) == "table" and type(trigger[2]) == "table" then
        for z, list in pairs(trigger[2]) do
            if ZoneOf(z) == zoneId and type(list) == "table" then
                for _, c in ipairs(list) do
                    if type(c) == "table" and c[1] and c[1] >= 0 then
                        local loc = WithPos({ zone = z, x = c[1], y = c[2], name = trigger[1] })
                        if loc.pos then table.insert(pts, loc) end
                    end
                end
            end
        end
    end
    local outside, split = false, false
    if #pts == 0 and (#npcs + #objs) > 0 then
        local elsewhere = SpawnPoints("npc", npcs, nil, {})
        SpawnPoints("object", objs, nil, elsewhere)
        if anywhere then
            -- one quest, sources on both continents and none of them has all (My Little Friends:
            -- tarantulas in Stranglethorn, weevils in Arathi, flesh pickers in Desolace): no one
            -- place to send you, and the boat both ways for it
            local conts, needs = {}, {}
            for _, p in ipairs(elsewhere) do
                local k = p.need or p.name or "?"
                needs[k] = true
                if p.pos and p.pos.cont then
                    conts[p.pos.cont] = conts[p.pos.cont] or {}
                    conts[p.pos.cont][k] = true
                end
            end
            local nCont, covered = 0, false
            for _, has in pairs(conts) do
                nCont = nCont + 1
                local all = true
                for k in pairs(needs) do if not has[k] then all = false end end
                if all then covered = true end
            end
            if nCont > 1 and not covered then split = true end
            -- chain guides: the objectives may be in another zone; use the zone most of them are in
            local count, best = {}, nil
            for _, p in ipairs(elsewhere) do
                local z = ZoneOf(p.zone)
                count[z] = (count[z] or 0) + 1
                if not best or count[z] > count[best] then best = z end
            end
            for _, p in ipairs(elsewhere) do if ZoneOf(p.zone) == best then table.insert(pts, p) end end
        else
            outside = #elsewhere > 0
        end
    end

    -- how many of the sources stand inside each dungeon, and how many outside (the Unadorned Seal
    -- drops in Lower Blackrock Spire, and from one quartermaster in the mountain outside)
    local insideOf, nOutside = {}, 0
    for _, set in ipairs({ { npcs, lib.Npc }, { objs, lib.Object } }) do
        for _, e in ipairs(set[1]) do
            local spawns = get(set[2], "spawns", e.id)
            local inD, out = nil, false
            for z in pairs(type(spawns) == "table" and spawns or {}) do
                local d = QCB.DungeonId(z)
                if d then inD = d else out = true end
            end
            if inD then insideOf[inD] = (insideOf[inD] or 0) + 1 end
            if out and not inD then nOutside = nOutside + 1 end
        end
    end

    local useItems, seenItem = {}, {}
    local function addUse(itemId, opens)
        if itemId and itemId > 0 and not seenItem[itemId] then
            seenItem[itemId] = true
            table.insert(useItems, { id = itemId, name = ItemName(itemId), opens = opens })
        end
    end
    for _, it in ipairs(obj[3] or {}) do
        for _, container in ipairs(get(lib.Item, "itemDrops", it[1]) or {}) do addUse(container, true) end
    end
    addUse(get(lib.Quest, "sourceItemId", qid), false)

    local text = get(lib.Quest, "objectivesText", qid)
    text = type(text) == "table" and text[1] or nil
    return { loc = Medoid(pts), points = pts, count = count, mobs = ZoneGuide.WithSources(qid, mobs), things = things, useItems = useItems,
             text = text, outside = outside, split = split, trigger = type(trigger) == "table" and trigger[1] or nil,
             insideOf = insideOf, nOutside = nOutside }
end

----------------------------------------------------------------------------------------------
-- 1) Which quests
----------------------------------------------------------------------------------------------

-- zoneId: every quest of that zone. onlyIds (chain guides): just those quests, wherever they are.
-- Set by ZoneGuide.PlanSteps while it plans the part of a journey after its locked steps:
-- { done = {}, accepted = {}, ready = {} } quest ids those steps will have handled
local ASSUME
local function Done(id) return QCB.IsCompleted(id) or (ASSUME ~= nil and ASSUME.done[id] == true) end

local function HasItem(id, n)
    local f = (C_Item and C_Item.GetItemCount) or GetItemCount
    return f ~= nil and (f(id) or 0) >= (n or 1)
end

-- What a quest needs you to get BEFORE its objective can be done: Samuel's Remains (from Samuel
-- Fipps) before you can bury them at Marla's Grave. The data lists only the grave as the
-- objective and the item apart (requiredSourceItems). One entry per place to go:
-- { items = { {id, name} }, loc, points, mobs, things, level, elite, each }
-- each: one item per objective (a Sunscale Feather for each of three nests)
-- how many, where it's more than one (the quest data doesn't say): Cyclonian's three charms,
-- Aquementas' claws, the shellfish Jinar'Zillen trades for a fish
local PREP_COUNT = { [4479] = 8, [4480] = 8, [4481] = 8, [11172] = 11, [13545] = 10 }
local PREP_NEAR = 150 -- yards: items this close together are one stop
local function GetFirst(qid, objLoc)
    local lib = Lib()
    local req = get(lib.Quest, "requiredSourceItems", qid)
    if type(req) ~= "table" or not (objLoc and objLoc.pos) then return {} end
    local obj = get(lib.Quest, "objectives", qid) or {}
    local skip, target = {}, {}
    for _, it in ipairs(obj[3] or {}) do
        local oid = it[1]
        skip[oid] = true -- an objective of its own: it has a step already
        for _, n in ipairs(get(lib.Item, "npcDrops", it[1]) or {}) do target["npc" .. n] = true end
        for _, o in ipairs(get(lib.Item, "objectDrops", it[1]) or {}) do target["object" .. o] = true end
    end
    for _, c in ipairs(obj[1] or {}) do target["npc" .. tostring(c[1])] = true end
    for _, kc in ipairs(obj[5] or {}) do for _, n in ipairs(kc[1] or {}) do target["npc" .. n] = true end end
    for _, o in ipairs(obj[2] or {}) do target["object" .. tostring(o[1])] = true end
    local given = get(lib.Quest, "sourceItemId", qid) -- handed to you with the quest
    local had = ASSUME and ASSUME.collected or {}
    local out, zone = {}, ZoneOf(objLoc.zone)
    for _, item in ipairs(req) do
        if type(item) == "number" and not skip[item] and item ~= given and not had[item]
            and not (QCB.IsOnQuest(qid) and HasItem(item, PREP_COUNT[item])) then
            skip[item] = true
            local npcs, objs, same = {}, {}, false
            for _, n in ipairs(ns.DB.DropsNear(item, zone, 8)) do table.insert(npcs, n) end
            for _, n in ipairs(get(lib.Item, "npcDrops", item) or {}) do
                if target["npc" .. n] then same = true end
            end
            for i, o in ipairs(get(lib.Item, "objectDrops", item) or {}) do
                if i <= 4 then table.insert(objs, o) end
                if target["object" .. o] then same = true end
            end
            -- in the objective's own zone if it can be had there, else where most of it is
            local pts = SpawnPoints("npc", npcs, zone, {})
            SpawnPoints("object", objs, zone, pts)
            if #pts == 0 then
                local all, count, best = SpawnPoints("npc", npcs, nil, {}), {}, nil
                SpawnPoints("object", objs, nil, all)
                for _, p in ipairs(all) do
                    local z = ZoneOf(p.zone)
                    count[z] = (count[z] or 0) + 1
                    if not best or count[z] > count[best] then best = z end
                end
                for _, p in ipairs(all) do if ZoneOf(p.zone) == best then table.insert(pts, p) end end
            end
            local loc = not same and Medoid(pts)
            if loc and loc.pos and loc.pos.cont == objLoc.pos.cont then
                local e
                for _, x in ipairs(out) do
                    local d = Catchup().Distance(x.loc.pos, loc.pos)
                    if d and d <= PREP_NEAR then e = x; break end
                end
                if not e then
                    e = { items = {}, loc = loc, points = {}, mobs = {}, things = {}, seen = {} }
                    table.insert(out, e)
                end
                table.insert(e.items, { id = item, name = ItemName(item), n = PREP_COUNT[item] })
                for _, p in ipairs(pts) do
                    table.insert(e.points, p)
                    local list = p.kind == "npc" and e.mobs or e.things
                    if p.name and not e.seen[p.name] and #list < 3 then e.seen[p.name] = true; table.insert(list, p.name) end
                    if p.kind == "npc" and not e.seen[p.id] then
                        e.seen[p.id] = true
                        -- the easiest mob that has it
                        local lv, rank = get(lib.Npc, "maxLevel", p.id), get(lib.Npc, "rank", p.id)
                        if type(lv) == "number" and lv > 0 and (not e.level or lv < e.level) then
                            e.level, e.elite = lv, (rank == 1 or rank == 2 or rank == 3) or nil
                        end
                    end
                end
            end
        end
    end
    for _, e in ipairs(out) do
        e.seen = nil
        e.each = (#out == 1 and #e.items == 1 and #(obj[2] or {}) > 1) or nil
    end
    return out
end

-- Quest items nothing drops and nobody gives you: you buy them (The Chill of Death: Coarse Thread
-- from Abigail Shiel in Brill). The journey used to know only the bats for its pelts.
-- Not bought: goods players make or gather that one odd vendor also lists (leather, the Darkmoon
-- Faire's Enchanted Leather, an Explosive Sheep).
local MADE = { [4384] = true, [18662] = true }
local TRADE_GOODS, FEW_VENDORS = 7, 3
local boughtCache, vendorCache = {}, {}
local function IsBought(item)
    if boughtCache[item] ~= nil then return boughtCache[item] end
    local I = Lib().Item
    local vendors = get(I, "vendors", item)
    local yes = type(vendors) == "table" and #vendors > 0 and not MADE[item]
        and not (get(I, "class", item) == TRADE_GOODS and #vendors < FEW_VENDORS)
    for _, f in ipairs({ "npcDrops", "objectDrops", "itemDrops" }) do
        local v = yes and get(I, f, item)
        if type(v) == "table" and next(v) ~= nil then yes = false end
    end
    boughtCache[item] = yes
    return yes
end

-- { { id, name }, ... } a quest needs you to buy, or nil
local buyCache = {}
function ZoneGuide.BuyItems(qid)
    if buyCache[qid] == nil then
        local out, seen = {}, {}
        local given = get(Lib().Quest, "sourceItemId", qid)
        local function add(item, needSource)
            if type(item) ~= "number" or seen[item] or item == given then return end
            seen[item] = true
            -- (Tharlendris Seeds: a quest gives you the first ones)
            local rewards = needSource and get(Lib().Item, "questRewards", item)
            if IsBought(item) and not (type(rewards) == "table" and next(rewards) ~= nil) then
                table.insert(out, { id = item, name = ItemName(item) })
            end
        end
        local obj = get(Lib().Quest, "objectives", qid)
        for _, it in ipairs(type(obj) == "table" and obj[3] or {}) do add(it[1]) end
        local req = get(Lib().Quest, "requiredSourceItems", qid)
        for _, item in ipairs(type(req) == "table" and req or {}) do add(item, true) end
        buyCache[qid] = #out > 0 and out or false
    end
    return buyCache[qid] or nil
end

-- How many are still to buy: from your quest log when it says (0: that part is done), else one
function ZoneGuide.BuyNeed(qid, name)
    local objs = C_QuestLog and C_QuestLog.GetQuestObjectives and C_QuestLog.GetQuestObjectives(qid)
    for _, o in ipairs(type(objs) == "table" and objs or {}) do
        local t = o.text
        if type(t) == "string" and not (issecretvalue and issecretvalue(t)) and t:find(name, 1, true) then
            if o.finished then return 0 end
            return type(o.numRequired) == "number" and o.numRequired > 0 and o.numRequired or 1
        end
    end
    return 1
end

-- Where the vendors that sell it to your faction stand
local function VendorSpots(item)
    if vendorCache[item] then return vendorCache[item] end
    local N, out = Lib().Npc, {}
    local side = (UnitFactionGroup("player") or ""):sub(1, 1)
    for _, id in ipairs(get(Lib().Item, "vendors", item) or {}) do
        local f, sub = get(N, "friendlyToFaction", id), get(N, "subName", id)
        local fair = type(sub) == "string" and sub:find("Darkmoon", 1, true) -- not always there
        if side ~= "" and type(f) == "string" and f:find(side, 1, true) and not fair then
            for z, list in pairs(get(N, "spawns", id) or {}) do
                if type(list) == "table" and not QCB.IsDungeon(z) then
                    for _, c in ipairs(list) do
                        if type(c) == "table" and type(c[1]) == "number" and c[1] >= 0 and c[2] then
                            local l = WithPos({ zone = z, x = c[1], y = c[2], kind = "npc", id = id, name = get(N, "name", id) })
                            if l.pos then table.insert(out, l) end
                        end
                    end
                end
            end
        end
    end
    if #out > 0 then vendorCache[item] = out end -- (maps not loaded yet: ask again)
    return out
end

-- The vendor least out of the way from one place to the next (either can be nil), or nil when
-- none is on that continent
function ZoneGuide.VendorFor(item, from, to)
    local best, bestD
    local cont = (to and to.cont) or (from and from.cont)
    for _, l in ipairs(VendorSpots(item)) do
        if cont == nil or l.pos.cont == cont then
            local d = (from and from.cont == l.pos.cont and Dist(from, l.pos) or 0) + (to and Dist(l.pos, to) or 0)
            if not bestD or d < bestD or (d == bestD and l.id < best.id) then best, bestD = l, d end
        end
    end
    return best
end

-- One entry per vendor to visit, like GetFirst's: { buy = true, items, loc, mobs, things, points, who }
local function BuyInfo(qid, from, to)
    local out = {}
    local had = ASSUME and ASSUME.collected or {}
    for _, it in ipairs(ZoneGuide.BuyItems(qid) or {}) do
        local onQuest = QCB.IsOnQuest(qid)
        local need = onQuest and ZoneGuide.BuyNeed(qid, it.name) or 1
        if not had[qid .. ":" .. it.id] and need > 0 and not (onQuest and HasItem(it.id, need)) then
            local loc = ZoneGuide.VendorFor(it.id, from, to)
            if loc then
                local e
                for _, x in ipairs(out) do if x.loc.id == loc.id then e = x end end
                if not e then
                    e = { buy = true, items = {}, loc = loc, points = { loc }, mobs = {}, things = {}, who = loc.name }
                    table.insert(out, e)
                end
                table.insert(e.items, { id = it.id, name = it.name })
            end
        end
    end
    return out
end

-- Everything to get or buy before a quest's objectives. from: where you come from; finish: where
-- it's handed in (for a quest that's all shopping, with no place of its own)
local function PrepInfo(qid, objLoc, from, finish)
    local out = GetFirst(qid, objLoc)
    local to = (objLoc and objLoc.pos) or (finish and finish.pos)
    for _, e in ipairs(BuyInfo(qid, from, to)) do table.insert(out, e) end
    return out
end
ZoneGuide.PrepInfo = PrepInfo

-- A place inside a dungeon has no spot on the world map: use the dungeon's entrance (that's
-- where you go). Marks the place with the dungeon's name.
local function AtEntrance(loc, dungeonId)
    local d = dungeonId or (loc and loc.zone and QCB.DungeonId(loc.zone))
    local list = d and QCB.DungeonEntrance(d)
    local e = type(list) == "table" and list[1]
    if not (type(e) == "table" and e[1] and e[2] and e[3]) then return loc end
    local out = { zone = e[1], x = e[2], y = e[3], name = (loc and loc.name) or QCB.DungeonName(d),
                  kind = loc and loc.kind, id = loc and loc.id, dungeon = d }
    out.pos = Catchup().WorldPos(out)
    return out.pos and out or loc
end
ZoneGuide.AtEntrance = AtEntrance

-- The level of the mobs a quest sends you to (the highest of those you kill or loot from),
-- or nil when it has none. Its objectives wait until those mobs are at most MOB_ABOVE levels
-- above you: easy fights first, like a hand-made guide (a level 7 isn't sent to level 10 mobs).
local MOB_ABOVE = (os and os.getenv and tonumber(os.getenv("QW_MOBABOVE") or "")) or 2
-- (from level 13 mobs on, one: the owner fought 27s and 28s at 25 and wants them a level or two below;
-- 2026-12-31)
local function Above(mob) return mob > 12 and math.min(MOB_ABOVE, 1) or MOB_ABOVE end
-- in the route order: yards added per level the mobs are above you (they come later)
local MOB_COST = (os and os.getenv and tonumber(os.getenv("QW_MOBCOST") or "")) or 250
local mobCache = {}
local function MobLevel(id)
    if mobCache[id] ~= nil then return mobCache[id] or nil end
    local L = Lib()
    local obj = get(L.Quest, "objectives", id)
    local q = QCB.quests and QCB.quests[id]
    local ql = get(L.Quest, "questLevel", id) or 0
    local qz = q and q.zone
    local function level(n)
        local lv = type(n) == "number" and get(L.Npc, "maxLevel", n)
        local rank = type(n) == "number" and get(L.Npc, "rank", n)
        -- elites are handled on their own (EliteFor); bosses and odd data don't count here
        if type(lv) == "number" and lv > 0 and lv < 70 and not (rank and rank > 0) then return lv end
        return nil
    end
    -- one mob you kill once: a level above you is fine (Prospector Khazgorm, 26, at the end of
    -- Gann's Reclamation, whose other mobs are 21-23: it was left out at 25)
    local function once(n, lv)
        if not lv or lv <= 12 then return lv end
        local count = 0
        for _, list in pairs(get(L.Npc, "spawns", n) or {}) do count = count + (type(list) == "table" and #list or 0) end
        return count > 0 and count <= 5 and lv - 1 or lv
    end
    local best
    local function take(lv)
        -- far above the quest's own level: the data lists mobs from elsewhere, not this fight
        if lv and (ql <= 0 or lv <= ql + 5) and (not best or lv > best) then best = lv end
    end
    if type(obj) == "table" then
        -- mobs to kill: the strongest of them is the fight
        for _, c in ipairs(obj[1] or {}) do
            local n = type(c) == "table" and c[1]
            local lv = level(n)
            local spawns, count = lv and get(L.Npc, "spawns", n) or {}, 0
            for _, list in pairs(spawns) do count = count + (type(list) == "table" and #list or 0) end
            take(count == 1 and once(n, lv) or lv)
        end
        for _, kc in ipairs(obj[5] or {}) do
            for _, n in ipairs(type(kc) == "table" and kc[1] or {}) do take(level(n)) end
        end
        -- an item that drops: the usual mob in the quest's zone that drops it, the middle one (the easiest satyr
        -- is 26, so Satyr Horns counted as fine at 25, but most of them are 28). Those far above the easiest
        -- one aren't the ones you go for.
        for _, it in ipairs(obj[3] or {}) do
            local drops = type(it) == "table" and get(L.Item, "npcDrops", it[1])
            local lvs, last = {}, nil
            for _, n in ipairs(type(drops) == "table" and drops or {}) do
                local z = get(L.Npc, "zoneID", n)
                if not qz or (z and ZoneOf(z) == qz) then
                    local lv = level(n)
                    if lv then table.insert(lvs, lv); last = n end
                end
            end
            table.sort(lvs)
            while #lvs > 1 and lvs[#lvs] > lvs[1] + 4 do table.remove(lvs) end
            take(#lvs == 1 and once(last, lvs[1]) or lvs[math.floor(#lvs / 2) + 1])
        end
    end
    mobCache[id] = best or false
    return best
end
ZoneGuide.MobLevel = MobLevel
ZoneGuide.MOB_ABOVE = MOB_ABOVE
-- The level you need for a quest's objectives (0: no mobs to fight)
local function MobNeed(id)
    local m = MobLevel(id)
    if not m then return 0 end
    -- starting-zone mobs (level 6 and below) are easy even a little above you: the valley is
    -- done in one go
    return m - Above(m) - (m <= 6 and 2 or 0)
end
ZoneGuide.MobNeed = MobNeed
-- How strong the fight of a quest is: its mobs, else (things on the ground, escorts: the data has no mobs
-- for them) the quest's own level; nil when there's nothing to fight (a delivery)
function ZoneGuide.FightLevel(id)
    local m = MobLevel(id)
    if m then return m end
    local L = Lib()
    local obj, sb = get(L.Quest, "objectives", id), get(L.Quest, "startedBy", id)
    local some = type(get(L.Quest, "triggerEnd", id)) == "table" or (type(sb) == "table" and type(sb[3]) == "table" and next(sb[3]) ~= nil)
    for _, l in pairs(type(obj) == "table" and obj or {}) do
        if type(l) ~= "table" or next(l) ~= nil then some = true end
    end
    local ql = get(L.Quest, "questLevel", id) or 0
    return some and ql > 0 and ql or nil
end

-- A battleground quest: it asks for Marks of Honor (Warsong Gulch, Arathi Basin, Alterac
-- Valley, WoW Forever's Darkspear Islands...), which only the battleground gives
local bgCache = {}
-- Warsong Gulch, Arathi Basin, Alterac Valley, Darkspear Islands (WoW: Forever)
local BG_ZONES = { [3277] = true, [3358] = true, [2597] = true, [16606] = true }
local function BattlegroundQuest(id)
    if bgCache[id] ~= nil then return bgCache[id] end
    local obj = get(Lib().Quest, "objectives", id)
    -- quests of a battleground itself (The Battle for Darkspear Islands!: "win in Darkspear Islands")
    local yes = BG_ZONES[get(Lib().Quest, "zoneOrSort", id) or 0] == true
    for _, it in ipairs(type(obj) == "table" and obj[3] or {}) do
        local name = type(it) == "table" and get(Lib().Item, "name", it[1])
        if type(name) == "string" and name:find("Mark of Honor", 1, true) then yes = true end
    end
    bgCache[id] = yes
    return yes
end
ZoneGuide.BattlegroundQuest = BattlegroundQuest

-- A quest built around an elite you'd need a group for (The Coastal Menace: Old Murk-Eye): the
-- name of that elite, or nil. Fine once you're 3 levels above it. Hand-written guides leave these
-- out when you level alone, and so do we (it shows on the Journey page with the reason).
local ELITE_RANKS = { [1] = true, [2] = true, [3] = true } -- elite, rare elite, boss
-- Quests whose elite the data doesn't link (the item comes from an object): quest -> NPC.
-- Seal of Ascension part 2: the seal is forged after you beat Emberstrife (elite, 61) down.
local ELITE_FIX = { [4743] = 10321 }
local function EliteFor(id, level)
    local function elite(npc)
        local rank = npc and get(Lib().Npc, "rank", npc)
        if rank and ELITE_RANKS[rank] and level < (get(Lib().Npc, "maxLevel", npc) or 0) + 3 then
            return get(Lib().Npc, "name", npc) or ("NPC " .. npc)
        end
        return nil
    end
    if ELITE_FIX[id] then return elite(ELITE_FIX[id]) end
    local obj = get(Lib().Quest, "objectives", id)
    if type(obj) ~= "table" then return nil end
    -- something to kill that's elite
    for _, c in ipairs(type(obj[1]) == "table" and obj[1] or {}) do
        local name = type(c) == "table" and elite(c[1])
        if name then return name end
    end
    -- an item only elites drop (Old Murk-Eye's scale)
    for _, it in ipairs(type(obj[3]) == "table" and obj[3] or {}) do
        local drops = type(it) == "table" and get(Lib().Item, "npcDrops", it[1])
        if type(drops) == "table" and #drops > 0 and not get(Lib().Item, "objectDrops", it[1]) then
            local name
            for _, npc in ipairs(drops) do
                name = elite(npc)
                if not name then break end
            end
            if name then return name end
        end
    end
    return nil
end
ZoneGuide.EliteFor = EliteFor
local ORIGIN -- where the route starts (world position), while planning

----------------------------------------------------------------------------------------------
-- Versions of the same quest
-- Some quests exist once per race (the shaman's Call of Earth: an orc version from Canaga in
-- the Valley of Trials, a tauren one from Seer Ravenfeather in Mulgore). Forever's data marks
-- both for every Horde race, so without this the route would send an orc to Mulgore. Two quests
-- are versions of each other when they have the same name, neither leads to the other, and
-- they share their earlier quests or their quest giver (or, for class quests, have no earlier
-- quests at all). You do one: the one already done or in your log, else the closest.
----------------------------------------------------------------------------------------------

local byName, byNameFor
local function SameName(name)
    if byNameFor ~= QCB.quests then
        byName, byNameFor = {}, QCB.quests
        for id, q in pairs(QCB.quests or {}) do
            if q.name then
                byName[q.name] = byName[q.name] or {}
                table.insert(byName[q.name], id)
            end
        end
        for _, list in pairs(byName) do table.sort(list) end
    end
    return byName[name] or {}
end

local function PreKey(q)
    local function k(l)
        if not l then return "" end
        local t = {}
        for _, v in ipairs(l) do t[#t + 1] = v end
        table.sort(t)
        return table.concat(t, ",")
    end
    return k(q.preSingle) .. "|" .. k(q.preGroup)
end

local function StarterKey(id)
    local sb = get(Lib().Quest, "startedBy", id)
    if type(sb) ~= "table" then return nil end
    if type(sb[1]) == "table" and sb[1][1] then return "n" .. sb[1][1] end
    if type(sb[2]) == "table" and sb[2][1] then return "o" .. sb[2][1] end
    if type(sb[3]) == "table" and sb[3][1] then return "i" .. sb[3][1] end
    return nil
end

-- a comes somewhere before b (an earlier quest, or earlier in the chain, at any distance)
local function Leads(a, b)
    local seen, stack = {}, { b.id }
    while #stack > 0 do
        local id = table.remove(stack)
        local q = QCB.quests[id]
        if q then
            local before = {}
            for _, l in ipairs({ q.preSingle or {}, q.preGroup or {} }) do
                for _, p in ipairs(l) do before[#before + 1] = p end
            end
            for p in pairs(q.orderSet or {}) do before[#before + 1] = p end
            for _, p in ipairs(before) do
                if p == a.id then return true end
                if not seen[p] then seen[p] = true; stack[#stack + 1] = p end
            end
        end
    end
    return false
end

local function Versions(a, b)
    if not a or not b or a.id == b.id or a.name ~= b.name or Leads(a, b) or Leads(b, a) then return false end
    local pa, pb = PreKey(a), PreKey(b)
    if pa == pb and pa ~= "|" then return true end
    -- they share an earlier quest (the Skyborne Call of Earth part 2 needs 1516, 1519 or 92466;
    -- the orc one 1516 or 1519)
    local pre = {}
    for _, l in ipairs({ a.preSingle or {}, a.preGroup or {} }) do for _, p in ipairs(l) do pre[p] = true end end
    for _, l in ipairs({ b.preSingle or {}, b.preGroup or {} }) do for _, p in ipairs(l) do if pre[p] then return true end end end
    local sa = StarterKey(a.id)
    if sa and sa == StarterKey(b.id) then return true end
    if pa == "|" and pb == "|" then
        local ca, cb = get(Lib().Quest, "requiredClasses", a.id) or 0, get(Lib().Quest, "requiredClasses", b.id) or 0
        return ca ~= 0 and ca == cb
    end
    return false
end
ZoneGuide.Versions = Versions

-- Each race's starting zone and capital. Of two ways to the same thing (a class quest from
-- Thunder Bluff or from Undercity), a hand-made guide sends you to your own race's places;
-- so does this one: another race's home counts as far out of the way.
local RACE_HOME = {
    Orc = { [14] = true, [1637] = true }, Troll = { [14] = true, [1637] = true },
    Tauren = { [215] = true, [1638] = true }, Scourge = { [85] = true, [1497] = true },
    Undead = { [85] = true, [1497] = true }, Human = { [12] = true, [1519] = true },
    Dwarf = { [1] = true, [1537] = true }, Gnome = { [1] = true, [1537] = true },
    NightElf = { [141] = true, [1657] = true }, Skyborne = { [16593] = true },
}
local ALL_HOMES = {}
for _, t in pairs(RACE_HOME) do for z in pairs(t) do ALL_HOMES[z] = true end end
local FOREIGN_HOME = 3000 -- yards added for a giver or turn-in in another race's home

local function ForeignHome(c)
    local _, raceFile = UnitRace("player")
    local mine = RACE_HOME[raceFile or ""] or {}
    for _, loc in ipairs({ c.start or false, c.finish or false }) do
        local z = loc and loc.zone and ZoneOf(loc.zone)
        if z and ALL_HOMES[z] and not mine[z] then return true end
    end
    return false
end
ZoneGuide.ForeignHome = ForeignHome
-- Is this zone another race's starting zone or capital?
function ZoneGuide.IsForeignHome(zone)
    zone = ZoneOf(zone)
    if not (zone and ALL_HOMES[zone]) then return false end
    local _, raceFile = UnitRace("player")
    return not (RACE_HOME[raceFile or ""] or {})[zone]
end

-- How far out of your way a quest is: from where the route starts, to its giver, its
-- objectives and where you hand it in
local function VersionCost(c)
    local d, at = ForeignHome(c) and FOREIGN_HOME or 0, ORIGIN
    for _, loc in ipairs({ c.start or false, (c.obj and c.obj.loc) or false, c.finish or false }) do
        if loc and loc.pos then
            if at then d = d + (Walk(at, loc.pos) or 1e6) end
            at = loc.pos
        elseif loc then
            d = d + 1e6
        end
    end
    return d
end

local function DropOtherVersions(cand, exclude)
    local ids = {}
    for id in pairs(cand) do table.insert(ids, id) end
    table.sort(ids)
    -- 1) you did (or are on) another version already
    for _, id in ipairs(ids) do
        local c = cand[id]
        if c and not c.onQuest then
            for _, oid in ipairs(SameName(c.q.name)) do
                local o = QCB.quests[oid]
                if oid ~= id and Versions(c.q, o) and (Done(oid) or (cand[oid] and cand[oid].onQuest)) then
                    cand[id] = nil
                    exclude(id, ("you do the other version (%d) instead"):format(oid))
                    break
                end
            end
        end
    end
    -- 2) several versions still open: keep the one closest to your way. A version you can't
    --    reach (its earlier quest was dropped as another race's version) doesn't count.
    local function viable(c)
        for _, p in ipairs(c.q.preGroup or {}) do if not Done(p) and not cand[p] then return false end end
        if c.q.preSingle then
            for _, p in ipairs(c.q.preSingle) do if Done(p) or cand[p] then return true end end
            return false
        end
        return true
    end
    local changed = true
    while changed do
        changed = false
        for _, id in ipairs(ids) do
            local c = cand[id]
            if c and not c.onQuest and viable(c) then
                for _, oid in ipairs(SameName(c.q.name)) do
                    local oc = cand[oid]
                    if oc and oid ~= id and viable(oc) and Versions(c.q, oc.q) then
                        local mine, theirs = VersionCost(c), VersionCost(oc)
                        if oc.onQuest or theirs < mine or (theirs == mine and oid < id) then
                            cand[id] = nil
                            exclude(id, ("another version of it is closer (%d)"):format(oid))
                            changed = true
                            break
                        end
                    end
                end
            end
        end
    end
end

local function Collect(zoneId, onlyIds)
    local zoneName = zoneId and QCB.ZoneName(zoneId) or "the zone"
    local chain = onlyIds ~= nil
    local source = QCB.quests or {}
    if chain then
        source = {}
        for _, id in ipairs(onlyIds) do if QCB.quests[id] then source[id] = QCB.quests[id] end end
    end
    local cand, excluded = {}, {}
    local function exclude(id, reason) table.insert(excluded, { id = id, reason = reason }) end
    local greenRange = GetQuestGreenRange and GetQuestGreenRange() or 8
    local level = UnitLevel("player")

    for id, q in pairs(source) do
        if chain and q.repeatable and not QCB.IsOnQuest(id) then
            exclude(id, "repeatable: added once you pick it up")
        elseif (chain or q.zone == zoneId) and (not q.repeatable or QCB.IsOnQuest(id)) then
            local qz = chain and q.zone or zoneId
            local st = QCB.Status(id)
            -- the journey's locked steps: what they'll have done by the time this part starts
            if ASSUME then
                if ASSUME.done[id] then st = ST.DONE
                elseif ASSUME.ready[id] then st = ST.READY
                elseif ASSUME.accepted[id] and st ~= ST.READY then st = ST.ACTIVE end
            end
            if st ~= ST.DONE and st ~= ST.SKIPPED then
                local onQuest = st == ST.ACTIVE or st == ST.READY
                local ok, why, skipped = true, nil, nil
                if not onQuest then ok, why, skipped = Lib().CanTake(id) end
                if skipped then
                    -- already past it / no longer offered: not a problem, just not needed
                elseif not ok then
                    exclude(id, why or "not available to you")
                elseif not (DUNGEON_OK and DUNGEON_OK[id]) and Catchup().InDungeon(id) then
                    exclude(id, "dungeon quest")
                elseif st ~= ST.READY and BattlegroundQuest(id) then
                    -- the marks come from the battleground, not from anywhere on the route: the
                    -- hand-in joins your journey once you have them
                    exclude(id, "battleground quest: hand it in once you have the marks")
                elseif not onQuest and not (DUNGEON_OK and DUNGEON_OK[id]) and not (GROUP_OK and GROUP_OK[id]) and EliteFor(id, level) then
                    exclude(id, ("needs a group: %s is elite"):format(EliteFor(id, level)))
                else
                    local c = { id = id, q = q, onQuest = onQuest, ready = (st == ST.READY) }
                    -- elites, in a dungeon's quests you chose to do with a group, or in a quest you have (Emberstrife
                    -- for the Seal of Ascension): the step says "Group"
                    if ((DUNGEON_OK and DUNGEON_OK[id]) or (GROUP_OK and GROUP_OK[id]) or onQuest) and EliteFor(id, level) then c.elite = true end
                    local reason
                    if not onQuest then c.start, reason = StartInfo(id, qz, chain) end
                    if not reason then c.finish, reason = EndInfo(id, qz, chain) end
                    if not reason and chain then
                        -- givers that stand in several places: the spawn near the quest's other end
                        if c.start and c.finish and c.finish.pos then c.start = NearestSpawn(c.start, c.finish.pos) end
                        local ref = (c.start and c.start.pos) or (onQuest and ORIGIN)
                        if c.finish and ref then c.finish = NearestSpawn(c.finish, ref) end
                    end
                    if not reason then
                        c.obj = ObjectiveInfo(id, qz, chain)
                        if c.obj.outside then reason = "its objectives are outside " .. zoneName
                        elseif c.obj.split and not c.ready and not (GROUP_OK and GROUP_OK[id]) and not (DUNGEON_OK and DUNGEON_OK[id]) then
                            reason = "its objectives are on both continents" -- (a goal you chose: still yours)
                        end
                    end
                    -- a dungeon you chose: what happens inside it happens at its entrance
                    local dId = not reason and DUNGEON_OK and DUNGEON_OK[id]
                    if dId then
                        c.dungeon = dId
                        if c.start and not c.start.pos then c.start = AtEntrance(c.start, (c.start.zone and QCB.DungeonId(c.start.zone)) or dId) end
                        if c.finish and not c.finish.pos then c.finish = AtEntrance(c.finish, (c.finish.zone and QCB.DungeonId(c.finish.zone)) or dId) end
                        if c.obj.count > 0 and not c.obj.loc then
                            c.obj.loc = AtEntrance(nil, dId)
                            c.obj.dungeon = dId
                        end
                        local nIn = c.obj.insideOf and c.obj.insideOf[dId] or 0
                        if c.obj.count > 0 and c.obj.loc and ((c.obj.loc.zone and QCB.DungeonId(c.obj.loc.zone) == dId)
                            or nIn > (c.obj.nOutside or 0)) then
                            c.obj.loc = AtEntrance(nil, dId)
                            c.obj.dungeon = dId
                        end
                        if (c.start and not c.start.pos) or (c.finish and not c.finish.pos)
                            or (c.obj.count > 0 and not (c.obj.loc and c.obj.loc.pos)) then
                            reason = "the data has no entrance for this dungeon"
                        end
                    end
                    if reason then
                        exclude(id, reason)
                    else
                        local e = Lib().QuestXP(id)
                        c.qlevel = (e and e[1]) or q.level or level
                        c.gray = (level - c.qlevel) > greenRange
                        cand[id] = c
                    end
                end
            end
        end
    end

    DropOtherVersions(cand, exclude)

    -- A chosen dungeon is one run. Every quest has to fit "before, inside, after": a quest that
    -- needs something done outside after you were inside, then inside again (Allegiance to the
    -- Old Gods: the Damp Note drops in Blackfathom Deeps, you take it to Zoram'gar, then go back
    -- in) would need a second run: left out.
    if DUNGEON_OK then
        local ds = {}
        for _, c in pairs(cand) do
            for _, d in ipairs({ c.start and c.start.dungeon or 0, c.obj.dungeon or 0, c.finish and c.finish.dungeon or 0 }) do
                if d ~= 0 then ds[d] = true end
            end
        end
        local drop = {}
        for d in pairs(ds) do
            local phase = {} -- 0 before the run, 1 inside, 2 after; false: needs a second run
            local function P(id, depth)
                if phase[id] ~= nil then return phase[id] end
                local c = cand[id]
                if not c or depth > 40 then return 0 end
                phase[id] = 0
                local cur, ok = 0, true
                local function after(p)
                    local pp = P(p, depth + 1)
                    if pp == false then ok = false elseif pp > cur then cur = pp end
                end
                if not c.onQuest then
                    for _, p in ipairs(c.q.preGroup or {}) do after(p) end
                    local anyDone = false
                    for _, p in ipairs(c.q.preSingle or {}) do if Done(p) then anyDone = true end end
                    if not anyDone then
                        for _, p in ipairs(c.q.preSingle or {}) do if cand[p] then after(p); break end end
                    end
                end
                -- 0 before, 1 inside run 1, 2 after it, 3 inside run 2, ... (more than one run
                -- only where MULTI_RUN allows it)
                local maxPhase = (MULTI_RUN and MULTI_RUN[d]) and (2 * MAX_RUNS - 1) or 1
                c.runIdx = c.runIdx or {}
                c.runIdx[d] = {}
                local function part(kind, inside)
                    if inside then
                        if cur % 2 == 0 then cur = cur + 1 end
                        if cur > maxPhase then ok = false end
                        c.runIdx[d][kind] = (cur + 1) / 2
                    elseif cur % 2 == 1 then
                        cur = cur + 1
                    end
                end
                if not c.onQuest then part("A", c.start and c.start.dungeon == d) end
                if c.obj.count > 0 and not c.ready then part("C", c.obj.dungeon == d) end
                part("T", c.finish and c.finish.dungeon == d)
                phase[id] = ok and cur or false
                return phase[id]
            end
            local ids = {}
            for id in pairs(cand) do table.insert(ids, id) end
            table.sort(ids)
            for _, id in ipairs(ids) do if P(id, 0) == false then drop[id] = drop[id] or d end end
        end
        for id, d in pairs(drop) do
            cand[id] = nil
            exclude(id, ((MULTI_RUN and MULTI_RUN[d]) and "comes in a later run into " or "needs a second run into ")
                .. (QCB.DungeonName(d) or "the dungeon"))
        end
    end

    -- Exclusive quests: keep the one that leads to more quests
    local function dependents(id)
        local n = 0
        for _, c in pairs(cand) do
            for _, p in ipairs(c.q.preGroup or {}) do if p == id then n = n + 1 end end
            for _, p in ipairs(c.q.preSingle or {}) do if p == id then n = n + 1 end end
        end
        return n
    end
    local ids = {}
    for id in pairs(cand) do table.insert(ids, id) end
    table.sort(ids)
    for _, id in ipairs(ids) do
        local c = cand[id]
        if c and c.q.exclusive and not c.onQuest then
            for _, other in ipairs(c.q.exclusive) do
                local oc = cand[other]
                if oc and other ~= id then
                    -- yours over another race's (a tauren warrior's quest from Thunder Bluff,
                    -- not Undercity), then the one that leads to more, then the closer one
                    local fMine, fOther = ForeignHome(c), ForeignHome(oc)
                    local dMine, dOther = dependents(id), dependents(other)
                    local keepOther
                    if oc.onQuest then keepOther = true
                    elseif fMine ~= fOther then keepOther = fMine
                    elseif dMine ~= dOther then keepOther = dOther > dMine
                    else
                        local cm, co = VersionCost(c), VersionCost(oc)
                        keepOther = co < cm or (co == cm and other < id)
                    end
                    if keepOther then
                        cand[id] = nil
                        exclude(id, "you can only do one of it and " .. QCB.QuestName(other))
                        break
                    end
                end
            end
        end
    end

    -- Prerequisites must be done or in the guide (repeat until nothing changes)
    local changed = true
    while changed do
        changed = false
        for id, c in pairs(cand) do
            if not c.onQuest then
                local missing
                for _, p in ipairs(c.q.preGroup or {}) do
                    if not Done(p) and not cand[p] then missing = p; break end
                end
                if not missing and c.q.preSingle then
                    local any = false
                    for _, p in ipairs(c.q.preSingle) do
                        if Done(p) or cand[p] then any = true; break end
                    end
                    if not any then missing = c.q.preSingle[1] end
                end
                if missing then
                    cand[id] = nil
                    exclude(id, ("needs %s first, which isn't in this guide"):format(QCB.QuestName(missing)))
                    changed = true
                end
            end
        end
    end

    -- Gray quests only when a later quest needs them
    local needed = {}
    local function markNeeded(id)
        local c = cand[id]
        if not c then return end
        for _, p in ipairs(c.q.preGroup or {}) do
            if cand[p] and not needed[p] then needed[p] = true; markNeeded(p) end
        end
        for _, p in ipairs(c.q.preSingle or {}) do
            if cand[p] and not needed[p] then needed[p] = true; markNeeded(p) end
        end
    end
    for id, c in pairs(cand) do if not c.gray then markNeeded(id) end end
    for id, c in pairs(cand) do
        if c.gray and not c.onQuest and not needed[id] and not chain then
            cand[id] = nil
            exclude(id, "gray for you (almost no XP)")
        end
    end
    return cand, excluded
end

----------------------------------------------------------------------------------------------
-- 2) Tasks and their order rules
----------------------------------------------------------------------------------------------

-- A accept, P get an item the objectives need, C objectives, T turn in
local KIND_RANK = { A = 1, T = 2, C = 3, P = 3 }

local function MakeTasks(cand, acceptOnly, startPos)
    local tasks, runs = {}, {}
    for id, c in pairs(cand) do
        local g = { id = id, c = c }
        if not c.onQuest then
            g.A = { id = id, kind = "A", loc = c.start, pos = c.start and c.start.pos, group = g }
            table.insert(tasks, g.A)
        end
        if acceptOnly and acceptOnly[id] then
            -- picked up here, done on the other continent: only the pickup now (nothing when
            -- you have it already)
            g.acceptOnly = true
            c.group = g
        else
        local done = c.ready
        if c.obj.count > 0 and not done then
            local loc = c.obj.loc
            g.C = { id = id, kind = "C", loc = loc, pos = loc and loc.pos, group = g }
            g.P = {}
            for _, e in ipairs(PrepInfo(id, loc, (c.start and c.start.pos) or startPos, c.finish)) do
                local p = { id = id, kind = "P", loc = e.loc, pos = e.loc.pos, group = g, prep = e }
                table.insert(g.P, p)
                table.insert(tasks, p)
            end
            table.insert(tasks, g.C)
        end
        g.T = { id = id, kind = "T", loc = c.finish, pos = c.finish and c.finish.pos, group = g }
        table.insert(tasks, g.T)
        c.group = g
        end
    end
    -- A dungeon you chose: one run for everything inside it (picking up, objectives, handing
    -- in), after what it needs outside; ZoneGuide.PlanSteps writes the steps, all at the entrance
    local partOf = {}
    for _, t in ipairs(tasks) do
        local c = t.group.c
        local d = (t.kind == "A" and c.start and c.start.dungeon) or (t.kind == "T" and c.finish and c.finish.dungeon)
            or (t.kind == "C" and not t.run and c.obj.dungeon)
        if d then
            local k = c.runIdx and c.runIdx[d] and c.runIdx[d][t.kind] or 1
            local run = runs[d .. ":" .. k]
            if not run then
                run = { id = t.id, kind = "C", loc = t.loc, pos = t.pos, group = t.group, run = true, quests = {}, runNo = k }
                runs[d .. ":" .. k] = run
            end
            run.parts = run.parts or {}
            table.insert(run.parts, t)
            if t.id < run.id then run.id, run.group = t.id, t.group end
            if t.kind == "C" then table.insert(run.quests, t.id) end
            partOf[t] = run
        end
    end
    for _, t in ipairs(tasks) do t.preds = {} end
    for id, c in pairs(cand) do
        local g = c.group
        if g.acceptOnly then
            -- nothing after the pickup
        elseif g.C then
            if g.A then table.insert(g.C.preds, g.A) end
            for _, p in ipairs(g.P or {}) do
                if g.A then table.insert(p.preds, g.A) end
                table.insert(g.C.preds, p)
            end
            table.insert(g.T.preds, g.C)
        elseif g.A then
            table.insert(g.T.preds, g.A)
        end
        if g.A then
            local q = c.q
            for _, p in ipairs(q.preGroup or {}) do
                if cand[p] then table.insert(g.A.preds, cand[p].group.T) end
            end
            if q.preSingle then
                local anyDone = false
                for _, p in ipairs(q.preSingle) do if Done(p) then anyDone = true end end
                if not anyDone then
                    for _, p in ipairs(q.preSingle) do
                        if cand[p] then table.insert(g.A.preds, cand[p].group.T); break end
                    end
                end
            end
            -- A breadcrumb is turned in before the quest it leads to is accepted
            for bid, bc in pairs(cand) do
                if bc.q.breadcrumbFor == id and bid ~= id then table.insert(g.A.preds, bc.group.T) end
            end
        end
    end
    if next(partOf) then
        -- the run takes the parts' places: outside tasks wait for the run, the run waits for
        -- what its parts wait for outside; the parts keep their own order inside the run
        local out, inRun = {}, {}
        for _, run in pairs(runs) do
            if run.parts then
                for _, p in ipairs(run.parts) do inRun[p] = run end
            end
        end
        for _, run in pairs(runs) do
            local seen = {}
            if not run.preds then run.preds = {} end
            for _, p in ipairs(run.preds) do seen[p] = true end
            for _, part in ipairs(run.parts or {}) do
                for _, p in ipairs(part.preds) do
                    local m = inRun[p] or p
                    if m ~= run and not seen[m] then seen[m] = true; table.insert(run.preds, m) end
                end
            end
        end
        local placedRun = {}
        for _, t in ipairs(tasks) do
            local run = inRun[t]
            if run then
                if not placedRun[run] then placedRun[run] = true; table.insert(out, run) end
            else
                if not t.run then
                    local seen, np = {}, {}
                    for _, p in ipairs(t.preds) do
                        local m = inRun[p] or p
                        if m ~= t and not seen[m] then seen[m] = true; table.insert(np, m) end
                    end
                    t.preds = np
                end
                if not (t.run and placedRun[t]) then
                    if t.run then placedRun[t] = true end
                    table.insert(out, t)
                end
            end
        end
        tasks = out
    end
    for _, t in ipairs(tasks) do
        t.succs = t.succs or {}
        for _, p in ipairs(t.preds) do
            p.succs = p.succs or {}
            table.insert(p.succs, t)
        end
    end
    return tasks
end

----------------------------------------------------------------------------------------------
-- Quest log: the route never holds more quests than your log takes (counting the quests you
-- already have)
----------------------------------------------------------------------------------------------

local LOG_SHIFT = 0 -- quests more (or fewer) in your log when this part starts, after the steps kept before it
local function LogLimits()
    local max = C_QuestLog and C_QuestLog.GetMaxNumQuestsCanAccept and C_QuestLog.GetMaxNumQuestsCanAccept()
    if type(max) ~= "number" or max <= 0 then max = 20 end
    local open = 0
    local getN = (C_QuestLog and C_QuestLog.GetNumQuestLogEntries) or GetNumQuestLogEntries
    if getN then
        local _, n = getN()
        open = tonumber(n) or 0
    end
    return max, math.max(0, open + LOG_SHIFT)
end

-- Most quests you'd have in your log at once along this route
local function LogPeak(seq, open)
    local n, peak = open, open
    for _, t in ipairs(seq) do
        if t.kind == "A" then
            n = n + 1
            if n > peak then peak = n end
        elseif t.kind == "T" then
            n = n - 1
        end
    end
    return peak
end

----------------------------------------------------------------------------------------------
-- 3) First route: nearest next task
----------------------------------------------------------------------------------------------

-- journey: a route you follow as you go, so finishing what you started matters more than the
-- shortest total walk. A turn-in gets cheaper the longer it has been waiting, objectives of a
-- quest you already have beat accepting new ones far away.
-- stayIn: { [zone] = true }, the zones you chose at the top level: a step of their quests in any
-- other zone (a hand-in in Winterspring) waits until nothing is left to do in them. goals: quests
-- this doesn't hold back.
local AWAY_COST = 5e4
local E = function(n, d) return (os and os.getenv and tonumber(os.getenv(n) or "")) or d end
local USE_ROAM, HUNT = E("QW_ROAM", 1), E("QW_HUNT", 1200)
local WAYS = { { wait = E("QW_WAIT", 0.25), floor = E("QW_FLOOR", 0) }, { wait = 0.25, floor = 0.4 }, { wait = 0, floor = 0 }, { wait = 0.1, floor = 0 } }
local TRY, MEANW = E("QW_TRY", 1), E("QW_MEANW", 2)

-- Roaming mobs: raptors, plainstriders and zhevras live all over the Barrens, not in one camp.
-- You kill them while you walk between other quests, so their quest is no trip of its own.
-- A quest counts as roaming when everything it needs is found in many places far apart.
local ROAM_SPOT, ROAM_SPOTS, ROAM_SPAN, CELL = 140, 12, 1500, 100
local roamCache = {}
function ZoneGuide.RoamFor(id)
    if roamCache[id] ~= nil then return roamCache[id] or nil end
    roamCache[id] = false
    local q = QCB.quests and QCB.quests[id]
    local ok, o = pcall(ObjectiveInfo, id, q and q.zone)
    if not ok or type(o) ~= "table" or o.dungeon or type(o.points) ~= "table" or #o.points < ROAM_SPOTS then return nil end
    local needs = {}
    for _, p in ipairs(o.points) do
        if not p.pos or p.pos.cont ~= o.points[1].pos.cont then return nil end
        local n = p.need or "?"
        needs[n] = needs[n] or {}
        table.insert(needs[n], p)
    end
    for _, list in pairs(needs) do
        local spots, span = {}, 0
        for _, p in ipairs(list) do
            local new = true
            for _, s in ipairs(spots) do if Dist(s, p.pos) < ROAM_SPOT then new = false; break end end
            if new then
                for _, s in ipairs(spots) do span = math.max(span, Dist(s, p.pos)) end
                spots[#spots + 1] = p.pos
            end
        end
        if #spots < ROAM_SPOTS or span < ROAM_SPAN then return nil end
    end
    local cells = {}
    for _, p in ipairs(o.points) do
        local cx, cy = math.floor(p.pos.x / CELL), math.floor(p.pos.y / CELL)
        for x = cx - 1, cx + 1 do for y = cy - 1, cy + 1 do cells[x * 10000 + y] = true end end
    end
    roamCache[id] = { points = o.points, cells = cells, cont = o.points[1].pos.cont }
    return roamCache[id]
end
-- Yards of the way from a to b where its mobs are around you
function ZoneGuide.RoamAlong(r, a, b)
    if not a or not b or a.cont ~= r.cont or b.cont ~= r.cont then return 0 end
    local d = Dist(a, b)
    local n = math.floor(d / CELL)
    local along = 0
    for i = 1, n do
        local f = (i - 0.5) / n
        local x, y = math.floor((a.x + (b.x - a.x) * f) / CELL), math.floor((a.y + (b.y - a.y) * f) / CELL)
        if r.cells[x * 10000 + y] then along = along + CELL end
    end
    return along
end
ZoneGuide.HUNT = HUNT

-- A quest that gives next to nothing at your level any more (Ride to Orgrimmar, level 10, at 19: 83
-- XP) and leads to nothing better: fine when you're there anyway, not worth a trip. Class quests
-- and your goals always are.
local LOW_WORTH = E("QW_LOW", 0.25)
local leadsTo
function ZoneGuide.LowWorth(id, level)
    if LOW_WORTH <= 0 or level >= 60 then return false end
    if not leadsTo then
        leadsTo = {}
        for cid, q in pairs(QCB.quests or {}) do
            for _, list in ipairs({ q.preSingle or {}, q.preGroup or {} }) do
                for _, p in ipairs(list) do leadsTo[p] = leadsTo[p] or {}; table.insert(leadsTo[p], cid) end
            end
        end
    end
    local enough = LOW_WORTH * (TYPICAL_XP[level] or 0)
    local seen = {}
    local function worth(q, depth)
        if seen[q] or depth > 6 then return false end
        seen[q] = true
        local quest = QCB.quests[q]
        if not quest or (depth > 0 and (QCB.IsCompleted(q) or (quest.req or 0) > level + 3)) then return false end
        local c = get(Lib().Quest, "requiredClasses", q)
        if type(c) == "number" and c ~= 0 then return true end
        if QCB.GoalNeeds and QCB.GoalNeeds(q) then return true end
        if QuestXPAt(q, level) >= enough then return true end
        for _, n in ipairs(leadsTo[q] or {}) do if worth(n, depth + 1) then return true end end
        local nx = get(Lib().Quest, "nextQuestInChain", q)
        return nx and worth(nx, depth + 1) or false
    end
    return not worth(id, 0)
end

-- Work next to you that you can do now (yards), and how much of the way back to it counts when a
-- step leads away from it
local STAY_NEAR, STAY_COST = 1000, 0.5
-- In a camp you take everything it has before you go out, and come back once with several done (the
-- owner in Splintertree Post, 2026-12-30: took one quest, was sent to do it, the others still there).
-- Yards from where you came into the camp (straight), and how much closer its quests count.
local CAMP, CAMP_PULL = 400, 0.25
-- A quest that starts the moment you take it (an escort: something has to happen at a place): done at
-- once, so nothing is picked up in between, and it doesn't pull
local function StartsNow(id)
    local te = get(Lib().Quest, "triggerEnd", id)
    return type(te) == "table" and te[1] ~= nil
end

-- One zone, one visit (what hand-made routes do): the zone you're in is finished before you leave, then the
-- easiest zone with work comes; a hand-in or a pickup in any other zone waits until it's near.
-- Which zones have that much work, easiest first: { [zone] = rank }, how many
local SWEEP, SWEEP_WORK = E("QW_SWEEP", 1), 3
local SWEEP_STEP = 2e5 -- (more than any walk)
local function ZoneRanks(tasks, first)
    local sum, n, list, rank = {}, {}, {}, {}
    for _, t in ipairs(tasks) do
        local z = t.kind == "C" and not t.run and t.pos and t.loc and t.loc.zone and ZoneOf(t.loc.zone)
        if z then
            local q = t.group.c.q
            sum[z] = (sum[z] or 0) + math.max((q.level or 0) < 60 and q.level or 0, MobLevel(t.id) or 0)
            n[z] = (n[z] or 0) + 1
            if n[z] == SWEEP_WORK then table.insert(list, z) end
        end
    end
    table.sort(list, function(a, b)
        local x, y = sum[a] / n[a], sum[b] / n[b]
        if x ~= y then return x < y end
        return a < b
    end)
    for i, z in ipairs(list) do rank[z] = i end
    -- (first: zones you chose yourself, in your order; they lead)
    for i, z in ipairs(first or {}) do
        if not rank[z] then table.insert(list, z) end
        rank[z] = i - #first
    end
    return rank, #list
end

local function Greedy(tasks, startPos, journey, startZone, stayIn, goals, way, ranks)
    way = way or WAYS[1]
    local done, seq = {}, {}
    local sim = NewSim()
    local cur = startPos
    -- the zone you're in (journey): going to another zone by air, you start there from the
    -- flight master, not from where you took off (flying into Camp Mojache, Talo Thornhoof next
    -- to the flight master came after Falrin in Dire Maul, nearer to Orgrimmar on the map)
    local curZone = journey and startZone or nil
    local landed
    local remaining = #tasks
    local maxLog, open = LogLimits()
    local readySince = {}
    -- what a dungeon run you chose waits for (its pickups and the quests before them): sooner,
    -- so the run comes while the dungeon is your level
    local forRun = {}
    local function mark(t)
        for _, p in ipairs(t.preds or {}) do
            if not forRun[p] then forRun[p] = true; mark(p) end
        end
    end
    for _, t in ipairs(tasks) do if t.run then mark(t) end end
    local roam, along, spots = {}, {}, {}
    local low, lowAt = {}, nil
    local campAt = journey and startPos or nil -- where you came into the camp you're in
    if journey and USE_ROAM > 0 then
        for _, t in ipairs(tasks) do
            local r = t.kind == "C" and not t.run and not t.group.c.elite and t.pos and ZoneGuide.RoamFor(t.id)
            if r and r.cont == t.pos.cont then roam[t], along[t] = r, 0 end
        end
    end
    while remaining > 0 do
        local best, bestCost, gated, overLog, overCost, bestSpot
        -- in a pocket (a crag, a hilltop, a cave): what's in there comes first, you don't walk
        -- all the way out and back in
        local here = PocketOf(cur)
        -- objectives of quests you have, close by: leaving them means walking back later (the owner
        -- took two quests at Bandarion Keep and was sent to Brill before doing them)
        local near = {}
        if journey and cur then
            for _, c in ipairs(tasks) do
                if not done[c] and (c.kind == "C" or c.kind == "P") and not c.run and not roam[c]
                    and not c.group.c.elite and c.pos and c.pos.cont == cur.cont then
                    local open = true
                    for _, p in ipairs(c.preds) do if not done[p] then open = false; break end end
                    local mob = open and ((c.kind == "C" and MobLevel(c.id)) or (c.prep and c.prep.level)) or 0
                    if open and mob - sim.level - (mob <= 6 and 2 or 0) <= 0 then
                        local away = Walk(cur, c.pos)
                        if away and away < STAY_NEAR then table.insert(near, { task = c, away = away }) end
                    end
                end
            end
        end
        if lowAt ~= sim.level then low, lowAt = {}, sim.level end
        -- (ranks: the zones with something to do now, and the easiest of them)
        local work, first = {}, nil
        if ranks then
            for _, t in ipairs(tasks) do
                local z = not done[t] and t.kind ~= "T" and t.loc and t.loc.zone and ZoneOf(t.loc.zone)
                if z and ranks[z] and not work[z] and (t.kind ~= "A" or (t.group.c.q.req or 0) <= sim.level) then
                    local ok = true
                    for _, p in ipairs(t.preds) do if not done[p] then ok = false; break end end
                    local mob = ok and ((t.kind == "C" and not t.run and MobLevel(t.id)) or (t.prep and t.prep.level)) or 0
                    if ok and mob <= sim.level + Above(mob) then
                        work[z] = true
                        if not first or ranks[z] < first then first = ranks[z] end
                    end
                end
            end
        end
        for _, t in ipairs(tasks) do
            if not done[t] then
                if journey and low[t.id] == nil then low[t.id] = ZoneGuide.LowWorth(t.id, sim.level) end
                local ok = true
                for _, p in ipairs(t.preds) do if not done[p] then ok = false; break end end
                if ok then
                    local req = t.kind == "A" and (t.group.c.q.req or 0) or 0
                    if req > sim.level then
                        if not gated or req < gated then gated = req end
                    else
                        -- Unknown place: objectives without map data (or a quest item to use)
                        -- cost nothing, so they come right after accepting
                        local unknownFree = t.kind == "C" or (t.kind == "A" and t.loc and t.loc.kind == "item")
                        local d = Walk(cur, t.pos) or (t.pos == nil and unknownFree and 0) or 1e6
                        local spot
                        if roam[t] and cur and cur.cont == roam[t].cont then
                            -- the nearest place they live, and the hunt that's still left
                            local bd
                            for _, p in ipairs(roam[t].points) do
                                local pd = Dist(cur, p.pos)
                                if not bd or pd < bd then spot, bd = p, pd end
                            end
                            d = bd + math.max(0, HUNT - along[t])
                        end
                        -- another continent: it waits until nothing on this one is left, then
                        -- everything over there is done together (no boat for one hand-in)
                        local overSea = cur and t.pos and cur.cont ~= nil and t.pos.cont ~= nil and cur.cont ~= t.pos.cont
                        local goesOut = false
                        if stayIn and t.pos and not t.run and not (goals and goals[t.id]) and stayIn[t.group.c.q.zone or 0] then
                            local z = t.loc and t.loc.zone and ZoneOf(t.loc.zone)
                            goesOut = z ~= nil and not stayIn[z] and z ~= curZone
                        end
                        if goesOut then
                            d = d + AWAY_COST
                        elseif journey and d < 1e6 and not overSea then
                            readySince[t] = readySince[t] or #seq
                            local waited = #seq - readySince[t]
                            if t.kind == "T" and t.group.c.obj and t.group.c.obj.count == 0
                                and not (t.group.c.ready and t.loc and t.loc.zone and ZoneOf(t.loc.zone) == curZone) then
                                -- a delivery (A Peon's Burden: carry it to the innkeeper): it rides
                                -- along until you get there anyway; no rushing off to hand it in
                                -- (in your log the game calls it ready from the start: that pulls only inside the
                                -- zone you're in. Delivery to Silverpine Forest pulled you out of Brill with its
                                -- quests still open)
                            elseif low[t.id] and t.kind == "T" then
                                -- hardly any XP: waiting doesn't make it more urgent
                                d = d * 0.6
                            elseif t.kind == "T" then
                                d = d * 0.6 * math.max(way.floor, 1 / (1 + way.wait * waited))
                            elseif t.run then
                                -- a dungeon run with everything picked up: soon, while its
                                -- quests are still your level (cheaper the longer it waits)
                                d = d * 0.5 / (1 + 0.5 * waited)
                            elseif t.kind == "C" or t.kind == "P" then
                                -- (picked up earlier in this plan: the same as in your log)
                                d = d * ((t.group.c.onQuest or (t.group.A and done[t.group.A])) and 0.6 or 0.8)
                            end
                        end
                        -- (not at 60: you can't outlevel it, so nearby quests come first; Of Lost Honor
                        -- next to you waited for a trip to Scholomance)
                        if journey and forRun[t] and d < 1e6 and sim.level < 60 then d = d * RUN_PULL end
                        if here and t.pos and d < 1e6 and Inside(here, t.pos) then d = d * 0.05 end
                        -- mobs above you: later in the route, the further above the later
                        -- (starting-zone mobs, level 6 and below, count two lower: the valley in one go)
                        local mob = (t.kind == "C" and not t.run and MobLevel(t.id)) or (t.prep and t.prep.level)
                        local over = mob and (mob - sim.level - (mob <= 6 and 2 or 0)) or 0
                        if over > 0 then d = d + MOB_COST * over end
                        local take = campAt and t.kind == "A" and t.pos and d < 1e6 and not overSea and not goesOut
                            and not (t.loc and t.loc.kind == "item") and (not here or Inside(here, t.pos))
                            and (Dist(campAt, t.pos) or 1e9) <= CAMP and not StartsNow(t.id)
                        if take then
                            d = d * CAMP_PULL
                        elseif t.pos and d < 1e6 then
                            local back = 0
                            for _, n in ipairs(near) do
                                if n.task ~= t then back = math.max(back, (Walk(t.pos, n.task.pos) or 0) - n.away) end
                            end
                            d = d + STAY_COST * back
                        end
                        if ranks and d < 1e6 then
                            local z = t.loc and t.loc.zone and ZoneOf(t.loc.zone)
                            if z and z == curZone and first and first <= 0 and (ranks[z] or 1) > 0
                                and not t.group.c.onQuest then
                                -- you chose another zone: here only what's in your log
                                d = d + SWEEP_STEP * (1 + (ranks[z] or 1) - first)
                            elseif z and z ~= curZone then
                                d = d + SWEEP_STEP * (1 + (work[z] and ranks[z] - first or 0))
                            elseif mob and mob > sim.level + Above(mob) then
                                d = d + SWEEP_STEP -- too strong yet: it doesn't hold you here
                            end
                        end
                        local cost = d + KIND_RANK[t.kind]
                        if t.kind == "A" and open >= maxLog then
                            -- log full: only if nothing else can be done
                            if not overLog or cost < overCost then overLog, overCost = t, cost end
                        elseif not best or cost < bestCost or (cost == bestCost and t.id < best.id) then
                            best, bestCost, bestSpot = t, cost, spot
                        end
                    end
                end
            end
        end
        if not best and not gated then best = overLog end
        local tz = best and curZone and best.loc and best.loc.zone and ZoneOf(best.loc.zone)
        local fly = tz and tz ~= curZone and not QCB.IsDungeon(tz) and not landed
            and Catchup().FlightRoute(curZone, tz, cur, best.pos)
        if fly and fly.to and fly.to.pos then
            -- choose again from where the flight lands
            cur, curZone, landed = fly.to.pos, tz, true
        elseif not best then
            if not gated then break end -- shouldn't happen: every rule points backwards
            sim.level, sim.xp = gated, 0 -- the guide will ask you to reach that level here
        else
            if best.kind == "A" then open = open + 1 elseif best.kind == "T" then open = open - 1 end
            done[best] = true
            remaining = remaining - 1
            table.insert(seq, best)
            local at = best.pos
            if bestSpot then at = bestSpot.pos; spots[best] = bestSpot end
            for t in pairs(roam) do
                if not done[t] and at then
                    local mine = true
                    for _, p in ipairs(t.preds) do if not done[p] or p == best then mine = false; break end end
                    if mine then along[t] = along[t] + ZoneGuide.RoamAlong(roam[t], cur, at) end
                end
            end
            if at then cur = at end
            if journey and at then
                if (best.kind ~= "A" and best.kind ~= "T") or (best.kind == "A" and StartsNow(best.id)) then
                    campAt = nil
                elseif not campAt or (Dist(campAt, at) or 1e9) > CAMP then
                    campAt = at
                end
            end
            if curZone and tz then curZone = tz end
            landed = nil
            if best.kind == "T" then AddXP(sim, QuestXPAt(best.id, sim.level) * KILL_XP_FACTOR) end
        end
    end
    return seq, spots
end

----------------------------------------------------------------------------------------------
-- 4) Improve the route
----------------------------------------------------------------------------------------------

local function RouteLength(seq, startPos)
    local total, cur = 0, startPos
    for _, t in ipairs(seq) do
        if t.pos then
            total = total + (Walk(cur, t.pos) or 0)
            cur = t.pos
        end
    end
    return total
end

-- Earliest position each accept may have, given the levels you'd reach along this route. Where
-- the route needs a level before you'd have it, the guide adds a "reach level" step there (the
-- same rule Write uses), so that accept may not move any earlier.
local function LevelSlots(seq)
    local sim = NewSim()
    local reachAt = {} -- [level] = position after which you are that level
    for l = 1, sim.level do reachAt[l] = 0 end
    for i, t in ipairs(seq) do
        if t.kind == "A" then
            local req = t.group.c.q.req or 0
            if req > sim.level then
                for l = sim.level + 1, req do reachAt[l] = reachAt[l] or (i - 1) end
                sim.level, sim.xp = req, 0
            end
        elseif t.kind == "T" then
            AddXP(sim, QuestXPAt(t.id, sim.level) * KILL_XP_FACTOR)
            for l = 1, sim.level do if not reachAt[l] then reachAt[l] = i end end
        end
    end
    local slot = {}
    for _, t in ipairs(seq) do
        if t.kind == "A" then slot[t] = reachAt[t.group.c.q.req or 0] or 0 end
    end
    return slot
end

-- Accepts the route reaches more than one level too early (by the estimate): { [group] = {req, level} }
local function FarGates(seq)
    local sim, far = NewSim(), {}
    for _, t in ipairs(seq) do
        if t.kind == "A" then
            local req = t.group.c.q.req or 0
            if req > sim.level + 1 then
                far[t.group] = { req = req, level = sim.level }
            elseif req > sim.level then
                sim.level, sim.xp = req, 0
            end
        elseif t.kind == "T" and not far[t.group] then
            AddXP(sim, QuestXPAt(t.id, sim.level) * KILL_XP_FACTOR)
        end
    end
    return far
end

-- Distance between two tasks, skipping unknown places
local function Leg(a, b)
    if not a or not b or not a.pos or not b.pos then return 0 end
    return Walk(a.pos, b.pos) or 0
end

local function Improve(seq, startPos)
    local n = #seq
    if n < 3 then return seq end
    local startTask = { pos = startPos }
    local deadline = debugprofilestop and (debugprofilestop() + TIME_BUDGET_MS) or nil
    local improved, passes = true, 0
    local idx = {}
    local function reindex() for i, t in ipairs(seq) do idx[t] = i end end
    reindex()
    local slot = LevelSlots(seq)
    local function at(i) if i == 0 then return startTask end return seq[i] end
    -- never make the quest log fuller than your log allows (or than the first route already is)
    local logMax, logOpen = LogLimits()
    local logLimit = math.max(logMax, LogPeak(seq, logOpen))

    while improved and passes < 40 do
        improved = false
        passes = passes + 1
        for len = 1, 3 do
            local i = 1
            while i + len - 1 <= n do
                if deadline and debugprofilestop() > deadline then return seq end
                local j = i + len - 1
                local first, last = seq[i], seq[j]
                local prev, nxt = at(i - 1), seq[j + 1]
                -- what removing the run saves
                local gain = Leg(prev, first) + (nxt and Leg(last, nxt) or 0) - (nxt and Leg(prev, nxt) or 0)
                if gain > 1 then
                    -- limits from the order rules (and levels for accepts)
                    local lo, hi = 0, n + 1
                    for k = i, j do
                        local t = seq[k]
                        for _, p in ipairs(t.preds) do
                            local pi = idx[p]
                            if pi and (pi < i or pi > j) and pi > lo then lo = pi end
                        end
                        for _, s in ipairs(t.succs) do
                            local si = idx[s]
                            if si and (si < i or si > j) and si < hi then hi = si end
                        end
                        if t.kind == "A" and slot[t] and slot[t] > lo then lo = slot[t] end
                    end
                    -- try inserting between positions p and p+1 (original numbering), outside the run
                    local bestP, bestDelta
                    for p = lo, hi - 1 do
                        if p < i - 1 or p > j then
                            local a, b = at(p), seq[p + 1]
                            if b == first then b = seq[j + 1] end
                            local add = Leg(a, first) + (b and Leg(last, b) or 0) - (b and Leg(a, b) or 0)
                            local delta = add - gain
                            if delta < -1 and (not bestDelta or delta < bestDelta) then bestP, bestDelta = p, delta end
                        end
                    end
                    if bestP then
                        local trial = {}
                        for k = 1, n do trial[k] = seq[k] end
                        local run = {}
                        for k = i, j do table.insert(run, trial[k]) end
                        for _ = i, j do table.remove(trial, i) end
                        local insertAt = (bestP < i) and (bestP + 1) or (bestP - len + 1)
                        for k = #run, 1, -1 do table.insert(trial, insertAt, run[k]) end
                        -- keep it only if your quest log still has room
                        if LogPeak(trial, logOpen) <= logLimit then
                            seq = trial
                            reindex()
                            slot = LevelSlots(seq)
                            improved = true
                        end
                    end
                end
                i = i + 1
            end
        end
    end
    return seq
end

-- The journey: work you pass anyway is done on that trip. Greedy takes the nearest next step and never looks
-- back: the owner (2026-12-30) was sent from Splintertree Post to the far side of Ashenvale and back, and only
-- then to the satyrs next to the camp; Shadumbra, on that same way, was a trip of its own after that.
-- Steps (up to 3 in a row, any kind) only ever move EARLIER, next to a step in the same zone, when that makes
-- the walk shorter and the hand-ins come sooner on the whole (score, from PlanSteps). The one thing that's put
-- off: a trip a follow-up would send you on again (Together, below).
local ON_WAY, ON_WAY_MS = E("QW_ONWAY", 1), 250
local JOIN, JOIN_FROM = E("QW_JOIN", 350), 400 -- yards: objectives this close are one trip; not what's next to you now
local ON_WAY_SAVES = 150 -- yards
local function OnTheWay(seq, spots, startPos, startZone, score)
    local n = #seq
    if ON_WAY <= 0 or n < 4 or not startPos then return seq end
    local deadline = debugprofilestop and (debugprofilestop() + ON_WAY_MS) or nil
    local function at(t) return spots[t] and spots[t].pos or t.pos end
    local far = {}
    local function leg(a, b)
        if not a or not b or a == b then return 0 end
        far[a] = far[a] or {}
        if not far[a][b] then far[a][b] = Walk(a, b) or 1e5 end
        return far[a][b]
    end
    local zone, fixed, mob = {}, {}, {}
    for _, t in ipairs(seq) do
        local loc = spots[t] or t.loc
        zone[t] = loc and loc.zone and ZoneOf(loc.zone) or nil
        fixed[t] = not at(t) or not zone[t] or t.run or StartsNow(t.id)
            or (t.kind == "C" and USE_ROAM > 0 and ZoneGuide.RoamFor(t.id) ~= nil) or false
        mob[t] = (t.kind == "C" and not t.run and MobLevel(t.id)) or (t.prep and t.prep.level) or nil
    end
    local maxLog, open = LogLimits()
    local logLimit = math.max(maxLog, LogPeak(seq, open))
    local best = score(seq, spots)
    local idx, slot, level
    local function reindex()
        idx, level, slot = {}, {}, LevelSlots(seq)
        local sim = NewSim()
        for i, t in ipairs(seq) do
            idx[t], level[i] = i, sim.level
            if t.kind == "A" and (t.group.c.q.req or 0) > sim.level then sim.level, sim.xp = t.group.c.q.req, 0
            elseif t.kind == "T" then AddXP(sim, QuestXPAt(t.id, sim.level) * KILL_XP_FACTOR) end
        end
    end
    reindex()
    -- the last step with a place up to i (0: where you start), and the first one from i on
    local function before(i)
        while i > 0 and not at(seq[i]) do i = i - 1 end
        if i <= 0 then return startPos, startZone end
        return at(seq[i]), zone[seq[i]]
    end
    local function after(i)
        while seq[i] and not at(seq[i]) do i = i + 1 end
        if seq[i] then return at(seq[i]), zone[seq[i]] end
    end
    -- how much too strong its mobs are when it's done at place i
    local function over(t, i)
        local m = mob[t]
        return m and math.max(0, m - level[i] - (m <= 6 and 2 or 0)) or 0
    end
    local function Earlier()
    local improved, passes = true, 0
    while improved and passes < 20 do
        improved, passes = false, passes + 1
        for len = 1, 3 do
            for i = 2, n - len + 1 do
                if deadline and debugprofilestop() > deadline then return end
                local j, free = i + len - 1, true
                for k = i, j do if fixed[seq[k]] or zone[seq[k]] ~= zone[seq[i]] then free = false; break end end
                if free then
                    local first, last, z = at(seq[i]), at(seq[j]), zone[seq[i]]
                    local prev, nxt = before(i - 1), after(j + 1)
                    local gain = leg(prev, first) + leg(last, nxt) - leg(prev, nxt)
                    if gain >= ON_WAY_SAVES then
                        local lo = 0
                        for k = i, j do
                            local t = seq[k]
                            for _, p in ipairs(t.preds or {}) do
                                local pi = idx[p]
                                if pi and pi < i and pi > lo then lo = pi end
                            end
                            if t.kind == "A" and (slot[t] or 0) > lo then lo = slot[t] end
                        end
                        local to, saves
                        for p = lo, i - 2 do
                            local a, za = before(p)
                            local b, zb = after(p + 1)
                            -- (an escort starts the moment you take it: nothing in between)
                            if (za == z or zb == z) and not (p > 0 and seq[p].kind == "A" and StartsNow(seq[p].id)) then
                                local cost, ok = leg(a, first) + leg(last, b) - leg(a, b), true
                                for k = i, j do
                                    local o = over(seq[k], p + 1)
                                    if mob[seq[k]] and o > Above(mob[seq[k]]) and o > over(seq[k], i) then ok = false end
                                    cost = cost + MOB_COST * (o - over(seq[k], i))
                                end
                                if ok and gain - cost >= ON_WAY_SAVES and (not saves or gain - cost > saves) then
                                    to, saves = p, gain - cost
                                end
                            end
                        end
                        if to then
                            local trial = {}
                            for k = 1, to do trial[#trial + 1] = seq[k] end
                            for k = i, j do trial[#trial + 1] = seq[k] end
                            for k = to + 1, n do if k < i or k > j then trial[#trial + 1] = seq[k] end end
                            local sc = LogPeak(trial, open) <= logLimit and score(trial, spots)
                            if sc and sc < best then
                                seq, best, improved = trial, sc, true
                                reindex()
                            end
                        end
                    end
                end
            end
        end
    end
    end
    -- Levels you'd have to grind along a route
    local function Jumps(q)
        local sim, sum = NewSim(), 0
        for _, t in ipairs(q) do
            if t.kind == "A" and (t.group.c.q.req or 0) > sim.level then
                sum = sum + t.group.c.q.req - sim.level
                sim.level, sim.xp = t.group.c.q.req, 0
            elseif t.kind == "T" then AddXP(sim, QuestXPAt(t.id, sim.level) * KILL_XP_FACTOR) end
        end
        return sum
    end
    -- A follow-up that sends you back to a place you've been (kill the ogres, hand something else in, kill
    -- their chief): the first trip waits until you have both, when that saves walking on the whole. Never what's
    -- next to you now.
    local function JoinTrip(i, k)
        local c, f = seq[i], seq[k]
        local later = false -- could f have been done with c already?
        for _, p in ipairs(f.preds or {}) do if (idx[p] or 0) > i then later = true end end
        if not later then return nil end
        -- what comes after c (its hand-in, the quests that opens) moves behind it
        local after_, all, d = { [c] = true }, {}, 0
        for x = i + 1, n do
            for _, p in ipairs(seq[x].preds or {}) do
                if after_[p] then
                    after_[seq[x]] = true
                    if seq[x].run or StartsNow(seq[x].id) then return nil end
                    d = d + 1; all[d] = seq[x]
                    break
                end
            end
        end
        if after_[f] then return nil end
        local out = {}
        for _, t in ipairs(seq) do
            if t == f then out[#out + 1] = c end
            if not after_[t] then out[#out + 1] = t end
        end
        for _, t in ipairs(all) do
            local where, need = {}, 0
            for x, o in ipairs(out) do where[o] = x end
            for _, p in ipairs(t.preds or {}) do need = math.max(need, where[p] or 0) end
            local to, cost = need, nil
            for p = need, #out do
                local a, b = out[p], out[p + 1]
                if not (a and a.kind == "A" and StartsNow(a.id)) then
                    local x = at(t) and leg(a and at(a), at(t)) + leg(at(t), b and at(b)) - leg(a and at(a), b and at(b)) or 0
                    if not cost or x < cost - 1 then to, cost = p, x end
                end
            end
            table.insert(out, to + 1, t)
        end
        return #out == n and out or nil
    end
    local function Together()
        local changed, rounds = false, 0
        local again = JOIN > 0
        while again and rounds < 8 do
            again, rounds = false, rounds + 1
            local jumps = Jumps(seq)
            for i = 1, n - 1 do
                local c = seq[i]
                if c.kind == "C" and not fixed[c] and leg(startPos, at(c)) > JOIN_FROM then
                    for k = i + 2, n do
                        if deadline and debugprofilestop() > deadline then return changed end
                        local f = seq[k]
                        if f.kind == "C" and not fixed[f] and f.id ~= c.id and zone[f] == zone[c] and leg(at(c), at(f)) <= JOIN then
                            local trial = JoinTrip(i, k)
                            local sc = trial and LogPeak(trial, open) <= logLimit and Jumps(trial) <= jumps and score(trial, spots)
                            if sc and sc < best - ON_WAY_SAVES then
                                seq, best, again, changed = trial, sc, true, true
                                reindex()
                                break
                            end
                        end
                    end
                end
                if again then break end
            end
        end
        return changed
    end
    Earlier()
    if Together() then Earlier() end
    return seq
end

----------------------------------------------------------------------------------------------
-- 5) Drop quests that cost a long detour for little XP
----------------------------------------------------------------------------------------------

local function Detour(seq, startPos, group)
    local mine = {}
    for _, k in ipairs({ "A", "C", "T" }) do if group[k] then mine[group[k]] = true end end
    for _, p in ipairs(group.P or {}) do mine[p] = true end
    local with, without, cur, cur2 = 0, 0, startPos, startPos
    for _, t in ipairs(seq) do
        if t.pos then
            with = with + (Walk(cur, t.pos) or 0); cur = t.pos
            if not mine[t] then without = without + (Walk(cur2, t.pos) or 0); cur2 = t.pos end
        end
    end
    return with - without
end

local function DropPoorQuests(seq, startPos, cand, excluded)
    local xps = {}
    local lvl = UnitLevel("player")
    for id in pairs(cand) do
        if Lib().QuestXP(id) then table.insert(xps, QuestXPAt(id, lvl)) end
    end
    table.sort(xps)
    local median = xps[math.floor((#xps + 1) / 2)] or 0
    if median <= 0 then return seq end
    local dropped = true
    while dropped do
        dropped = false
        local worst, worstRatio, worstDetour, worstXP
        for id, c in pairs(cand) do
            local hasDependents = false
            for _, k in ipairs({ "A", "C", "T" }) do
                local t = c.group[k]
                for _, s in ipairs(t and t.succs or {}) do
                    if s.group ~= c.group and cand[s.id] then hasDependents = true end
                end
            end
            if not c.onQuest and not hasDependents then
                local detour = Detour(seq, startPos, c.group)
                -- no XP data: assume a typical quest rather than a worthless one
                local xp = Lib().QuestXP(id) and QuestXPAt(id, lvl) or median
                -- xp / (own time + detour / speed) >= MIN_RATE * median / QUEST_SECONDS
                local own = (c.obj.count == 0) and QUICK_QUEST_SECONDS or QUEST_SECONDS
                local allowed = Speed() * (QUEST_SECONDS * (xp / median) / MIN_RATE - own)
                if detour > MIN_DETOUR_TO_DROP and detour > allowed then
                    local ratio = detour / math.max(allowed, 1)
                    if not worstRatio or ratio > worstRatio then
                        worst, worstRatio, worstDetour, worstXP = id, ratio, detour, xp
                    end
                end
            end
        end
        if worst then
            local g = cand[worst].group
            local out = {}
            for _, t in ipairs(seq) do if t.group ~= g then table.insert(out, t) end end
            seq = out
            -- unhook it from the order rules of other tasks
            for _, t in ipairs(seq) do
                for k = #t.preds, 1, -1 do if t.preds[k].group == g then table.remove(t.preds, k) end end
            end
            cand[worst] = nil
            table.insert(excluded, { id = worst, poor = true,
                reason = ("left out: about %d yards out of the way for %d XP (a typical quest here gives %d)")
                    :format(math.floor(worstDetour / 10 + 0.5) * 10, math.floor(worstXP), math.floor(median)) })
            dropped = true
        end
    end
    return seq
end

----------------------------------------------------------------------------------------------
-- 6) Write the RestedXP guide
----------------------------------------------------------------------------------------------

local function Write(seq, zoneId, cand, nextGuide, guideName)
    local C = Catchup()
    local Clean, CleanArg, GotoLine = C.Clean, C.CleanArg, C.GotoLine
    local name = guideName or (ZoneGuide.PREFIX .. Clean(QCB.ZoneName(zoneId)))
    local lines = {
        "#forever",
        "#classic",
        "<< " .. UnitFactionGroup("player"),
        "#name " .. name,
        "#version " .. tostring(time() % 100000),
        "#group " .. C.GROUP,
    }
    if nextGuide then table.insert(lines, "#next " .. nextGuide) end
    table.insert(lines, "")
    local count = 0

    -- Getting from one zone to the next: fly when you know both flight paths, else travel
    local function Travel(fromZone, toZone, fromPos, toPos)
        local add = C.TravelSteps(fromZone, toZone, fromPos, toPos)
        for _, l in ipairs(add) do table.insert(lines, l) end
        if #add > 0 then count = count + 1 end
    end

    local sim = NewSim()
    local lastNpc
    local curZone, curPos = QCB.PlayerZone(), C.PlayerWorldPos()
    for _, t in ipairs(seq) do
        local c = t.group.c
        local qname = Clean(QCB.QuestName(t.id))
        local loc = t.loc
        local tz = loc and loc.zone and ZoneOf(loc.zone)
        local tPos = loc and C.WorldPos(loc)
        if tz and tz ~= curZone and not QCB.IsDungeon(tz) then
            Travel(curZone, tz, curPos, tPos)
            curZone = tz
            lastNpc = nil
        end
        if tPos then curPos = tPos end
        if t.kind == "A" and (c.q.req or 0) > sim.level then
            table.insert(lines, "step")
            table.insert(lines, ("    .xp %d >>Reach level %d for the next quests. You're probably close: kill mobs on the way if you're short")
                :format(c.q.req, c.q.req))
            count = count + 1
            sim.level, sim.xp = c.q.req, 0
            lastNpc = nil
        end
        if (t.kind == "A" or t.kind == "T") and lastNpc and loc and loc.kind == "npc" and loc.id == lastNpc then
            -- same NPC as the step before: add it to that step
            table.insert(lines, t.kind == "A" and ("    .accept %d >>Accept %s"):format(t.id, qname)
                or ("    .turnin %d >>Turn in %s"):format(t.id, qname))
        else
            table.insert(lines, "step")
            local go = GotoLine(loc)
            if go then table.insert(lines, go) end
            if t.kind == "A" then
                if loc and loc.kind == "item" then
                    local from = (#(loc.mobs or {}) > 0) and (" from |cRXP_ENEMY_" .. Clean(table.concat(loc.mobs, ", ")) .. "|r") or ""
                    table.insert(lines, ("    >>Loot |cRXP_LOOT_%s|r%s and use it to start the quest"):format(Clean(loc.name), from))
                    table.insert(lines, ("    .use %d"):format(loc.item))
                    for _, m in ipairs(loc.mobs or {}) do table.insert(lines, "    .mob " .. CleanArg(m)) end
                elseif loc then
                    table.insert(lines, C.GiverLine(loc, t.id, true))
                end
                table.insert(lines, ("    .accept %d >>Accept %s"):format(t.id, qname))
            elseif t.kind == "P" then
                local e, names = t.prep, {}
                for _, it in ipairs(e.items) do table.insert(names, Clean(it.name)) end
                local from = #e.mobs > 0 and (" from |cRXP_ENEMY_" .. Clean(table.concat(e.mobs, ", ")) .. "|r") or ""
                if e.buy then from = " from |cRXP_FRIENDLY_" .. Clean(e.who) .. "|r" end
                table.insert(lines, ("    >>%s |cRXP_LOOT_%s|r%s for |cRXP_WARN_%s|r"):format(e.buy and "Buy" or "Get", table.concat(names, ", "), from, qname))
                for _, it in ipairs(e.items) do table.insert(lines, ("    .collect %d,%d,%d"):format(it.id, it.n or 1, t.id)) end
                for _, m in ipairs(e.mobs) do table.insert(lines, "    .mob " .. CleanArg(m)) end
            elseif t.kind == "C" then
                local o = c.obj
                local opens = {}
                for _, u in ipairs(o.useItems or {}) do if u.opens then table.insert(opens, Clean(u.name)) end end
                local what
                if #o.mobs > 0 and #o.things > 0 then
                    what = "Kill |cRXP_ENEMY_" .. Clean(table.concat(o.mobs, ", ")) .. "|r and loot |cRXP_LOOT_"
                        .. Clean(table.concat(o.things, ", ")) .. "|r"
                elseif #o.mobs > 0 then
                    what = "Kill/loot |cRXP_ENEMY_" .. Clean(table.concat(o.mobs, ", ")) .. "|r"
                elseif #o.things > 0 then
                    what = "Loot/use |cRXP_LOOT_" .. Clean(table.concat(o.things, ", ")) .. "|r"
                elseif #opens > 0 then
                    what = "Open |cRXP_LOOT_" .. table.concat(opens, ", ") .. "|r in your bags"
                elseif o.text and o.text ~= "" then
                    what = Clean(o.text)
                elseif o.trigger then
                    what = "Go to " .. Clean(o.trigger)
                else
                    what = "Do the objectives"
                end
                table.insert(lines, ("    >>%s for |cRXP_WARN_%s|r"):format(what, qname))
                for _, u in ipairs(o.useItems or {}) do table.insert(lines, ("    .use %d"):format(u.id)) end
                for i = 1, o.count do table.insert(lines, ("    .complete %d,%d"):format(t.id, i)) end
                for _, m in ipairs(o.mobs) do table.insert(lines, "    .mob " .. CleanArg(m)) end
            else
                if c.obj.count == 0 and c.obj.text and c.obj.text ~= "" and not c.ready then
                    -- no objective data: say what the quest asks, RestedXP waits for the turn-in
                    table.insert(lines, ("    >>%s"):format(Clean(c.obj.text)))
                end
                if loc then table.insert(lines, C.GiverLine(loc, t.id, false)) end
                table.insert(lines, ("    .turnin %d >>Turn in %s"):format(t.id, qname))
            end
            if loc and loc.kind == "npc" and t.kind ~= "C" then
                table.insert(lines, "    .target " .. CleanArg(loc.name))
                lastNpc = loc.id
            else
                lastNpc = nil
            end
            count = count + 1
        end
        if t.kind == "T" then AddXP(sim, QuestXPAt(t.id, sim.level) * KILL_XP_FACTOR) end
    end
    return table.concat(lines, "\n"), name, count, sim.level
end

----------------------------------------------------------------------------------------------
-- Build + load
----------------------------------------------------------------------------------------------

-- zoneId: a zone guide. chainIds + guideName instead: a guide for exactly those quests (a reward
-- and the quests before it), across zones, nothing left out for being a detour.
function ZoneGuide.Build(zoneId, nextGuide, chainIds, guideName)
    local result = { excluded = {}, quests = 0, count = 0 }
    local chain = chainIds ~= nil
    if not zoneId and not chain then return result end
    local cand, excluded = Collect(zoneId, chainIds)
    result.excluded = excluded

    -- Where you start: here if you're in the zone, else the zone's flight master if you can fly
    -- there, else wherever the first task is
    local startPos
    local here = QCB.PlayerZone()
    if chain or here == zoneId then
        startPos = Catchup().PlayerWorldPos()
    else
        local route = here and Catchup().FlightRoute(here, zoneId, Catchup().PlayerWorldPos())
        startPos = route and route.to.pos or nil
    end

    local seq
    for _ = 1, 4 do
        local tasks = MakeTasks(cand, nil, Catchup().PlayerWorldPos())
        if #tasks == 0 then return result end
        seq = Greedy(tasks, startPos)
        -- Quests the first route couldn't place completely (circular prerequisites in the data)
        if #seq < #tasks then
            local placed = {}
            for _, t in ipairs(seq) do placed[t] = true end
            local broken = {}
            for _, t in ipairs(tasks) do
            if not placed[t] then
                broken[t.group] = true
                for _, p in ipairs(t.parts or {}) do broken[p.group] = true end
            end
        end
            local out = {}
            for _, t in ipairs(seq) do if not broken[t.group] then table.insert(out, t) end end
            seq = out
            for g in pairs(broken) do
                cand[g.id] = nil
                table.insert(excluded, { id = g.id, reason = "its prerequisites in the data go in a circle" })
            end
        end
        seq = Improve(seq, startPos)
        -- Quests you'd need to grind more than a level for: leave them (and what follows them) out
        if chain then break end -- a chain guide keeps every quest; "reach level" steps cover levels
        local far = FarGates(seq)
        if not next(far) then break end
        local function dropWithFollowers(g, why)
            if not cand[g.id] then return end
            cand[g.id] = nil
            table.insert(excluded, { id = g.id, reason = why })
            for _, k in ipairs({ "A", "C", "T" }) do
                for _, s in ipairs(g[k] and g[k].succs or {}) do
                    if s.group ~= g then dropWithFollowers(s.group, "follows " .. QCB.QuestName(g.id) .. ", which needs a higher level") end
                end
            end
        end
        for g, info in pairs(far) do
            dropWithFollowers(g, ("needs level %d; this guide gets you to about %d"):format(info.req, info.level))
        end
    end
    -- (if the last round above still dropped quests, take their steps out too)
    local kept = {}
    for _, t in ipairs(seq or {}) do
        if cand[t.id] and cand[t.id].group == t.group then table.insert(kept, t) end
    end
    seq = kept
    if #seq == 0 then return result end
    local before = #seq
    if not chain then seq = DropPoorQuests(seq, startPos, cand, excluded) end
    if #seq ~= before then seq = Improve(seq, startPos) end

    local n = 0
    for _ in pairs(cand) do n = n + 1 end
    result.quests = n
    result.yards = RouteLength(seq, startPos)
    local logMax, logOpen = LogLimits()
    result.logMax, result.logPeak = logMax, LogPeak(seq, logOpen)
    result.text, result.name, result.count, result.endLevel = Write(seq, zoneId, cand, nextGuide, guideName)
    return result
end


----------------------------------------------------------------------------------------------
-- Journey: the same route, as data instead of a RestedXP guide (Journey.lua shows it itself)
----------------------------------------------------------------------------------------------

-- A place for the journey's arrow and map pin: { zone, x, y, name, kind, id }
local function Place(loc)
    if not loc or not loc.zone or not loc.x or loc.x < 0 then return nil end
    return { zone = loc.zone, x = loc.x, y = loc.y, name = loc.name, kind = loc.kind, id = loc.id }
end

-- Mobs or things spread over several spots ("search for the lazy peons", cactus apples): group
-- their spawn points into camps (spots about CAMP_RADIUS yards apart) and order the camps as a
-- loop, so the journey's arrow can walk you from one camp to the next until you're done.
-- Returns a list of places (2 to MAX_CAMPS), or nil when everything is in one spot.
local CAMP_RADIUS, MAX_CAMPS = 140, 6
-- Several things to get (Raider's Bow, Raider's Battleaxe, Raider's Shield): one spot for each,
-- so the arrow can move on to what you still need once a part is done
local function Parts(points)
    if type(points) ~= "table" then return nil end
    local groups, order = {}, {}
    for _, p in ipairs(points) do
        if p.need then
            if not groups[p.need] then groups[p.need] = {}; table.insert(order, p.need) end
            table.insert(groups[p.need], p)
        end
    end
    if #order < 2 then return nil end
    local out = {}
    for _, need in ipairs(order) do
        local m = Medoid(groups[need])
        if m then table.insert(out, { zone = m.zone, x = m.x, y = m.y, name = m.name, need = need }) end
    end
    return #out >= 2 and out or nil
end

-- The parts of a quest's objectives, worked out on the spot (for routes planned before parts
-- were kept on the step)
function ZoneGuide.PartsFor(qid)
    local q = QCB.quests and QCB.quests[qid]
    if not q then return nil end
    local ok, o = pcall(ObjectiveInfo, qid, q.zone)
    if not ok or not o then return nil end
    local parts = Parts(o.points)
    if not parts then
        -- the objectives may be outside the quest's zone
        ok, o = pcall(ObjectiveInfo, qid, nil, true)
        parts = ok and o and Parts(o.points) or nil
    end
    return parts
end

local function Camps(points)
    if type(points) ~= "table" or #points < 2 then return nil end
    local clusters = {}
    for _, p in ipairs(points) do
        local best, bestD
        for _, c in ipairs(clusters) do
            local d = Dist(p.pos, c.first.pos)
            if d and d < CAMP_RADIUS and (not bestD or d < bestD) then best, bestD = c, d end
        end
        if best then table.insert(best.pts, p) else table.insert(clusters, { first = p, pts = { p } }) end
    end
    if #clusters < 2 then return nil end
    table.sort(clusters, function(a, b) return #a.pts > #b.pts end)
    -- leave out stray single spawns when there are real camps
    local keep = {}
    for _, c in ipairs(clusters) do
        if #keep < MAX_CAMPS and (#c.pts > 1 or #clusters[1].pts == 1) then
            c.center = Medoid(c.pts) or c.first
            table.insert(keep, c)
        end
    end
    if #keep < 2 then return nil end
    -- a loop: from the biggest camp, always on to the nearest camp not visited yet
    local order, used = { keep[1] }, { [keep[1]] = true }
    while #order < #keep do
        local last, best, bestD = order[#order], nil, nil
        for _, c in ipairs(keep) do
            if not used[c] then
                local d = Dist(last.center.pos, c.center.pos) or 1e9
                if not bestD or d < bestD then best, bestD = c, d end
            end
        end
        used[best] = true
        table.insert(order, best)
    end
    local out = {}
    for _, c in ipairs(order) do
        local p = Place(c.center)
        if p then table.insert(out, p) end
    end
    return #out >= 2 and out or nil
end

-- Plans exactly these quests (wherever they are) from where you stand. Returns steps:
--   { kind = "accept"|"objectives"|"turnin", quest = id, place = {...}, who = name, ... }
--   { kind = "fly", fromZone, toZone, dest, place = flight master }
--   { kind = "travel", toZone, hint }
--   { kind = "level", level = n }
-- plus the quests left out ({ id, reason }) and the candidate records.
-- Your class's trainers ("Warrior Trainer" in QuestieDB's NPC data) that are friendly to you,
-- with their place. Built once.
local classTrainers
local function ClassTrainers()
    if classTrainers then return classTrainers end
    classTrainers = {}
    local N = Lib().Npc
    local className = UnitClass("player")
    if not (N and N.GetAllIds and type(className) == "string") then return classTrainers end
    local want = className .. " Trainer"
    local mine = (UnitFactionGroup("player") == "Horde") and "H" or "A"
    for _, id in ipairs(N.GetAllIds()) do
        if get(N, "subName", id) == want then
            local friendly = get(N, "friendlyToFaction", id)
            if type(friendly) == "string" and friendly:find(mine) then
                local loc = Catchup().EntityLoc("npc", id, nil)
                if loc and loc.zone and loc.x and loc.x >= 0 then
                    WithPos(loc)
                    if loc.pos then table.insert(classTrainers, loc) end
                end
            end
        end
    end
    return classTrainers
end
ZoneGuide.ClassTrainers = ClassTrainers

-- A class trainer within reach of where the route is (same area, a short walk), or nil
local TRAINER_REACH = 700
local function NearTrainer(pos)
    if not pos then return nil end
    local best, bestD
    for _, tr in ipairs(ClassTrainers()) do
        local d = Dist(pos, tr.pos)
        if d and d < TRAINER_REACH and (not bestD or d < bestD) then best, bestD = tr, d end
    end
    return best
end

ZoneGuide.NearTrainer, ZoneGuide.Place = NearTrainer, Place

-- The spots of a quest's objectives (worked out when the arrow needs them): spawns grouped
-- into camps, each knowing which parts it has (Raider's Bow, Kul Tiras Marine) and the names of
-- the mobs there, so the arrow can skip what's done and move on from an empty camp
-- Quest items with no source among these points: Call of Fire's Reagent Pouch drops in Durotar,
-- its Fire Tar only in the Barrens. Adds where they drop: the nearest zone that has them, from
-- the easier mobs.
local EASY_LEVELS = 4
local function AddMissingItems(qid, points)
    local ref = points[1] and points[1].pos
    local lib = Lib()
    local obj = get(lib.Quest, "objectives", qid) or {}
    if not ref then return end
    local have = {}
    for _, p in ipairs(points) do if p.need then have[p.need] = true end end
    for _, it in ipairs(obj[3] or {}) do
        local name = get(lib.Item, "name", it[1])
        if name and not have[name] then
            have[name] = true
            local npcs, objs, levels, easiest = {}, {}, {}, nil
            for _, n in ipairs(ns.DB.DropsNear(it[1], points[1].zone, 8)) do
                table.insert(npcs, { id = n, need = name })
                local lv = get(lib.Npc, "minLevel", n)
                if type(lv) == "number" and lv > 0 then
                    levels[n] = lv
                    if not easiest or lv < easiest then easiest = lv end
                end
            end
            for i, o in ipairs(get(lib.Item, "objectDrops", it[1]) or {}) do
                if i > 4 then break end
                table.insert(objs, { id = o, need = name })
            end
            local all = SpawnPoints("npc", npcs, nil, {})
            SpawnPoints("object", objs, nil, all)
            local usable, near, nearD = {}, nil, nil
            for _, p in ipairs(all) do
                local lv = p.kind == "npc" and levels[p.id]
                if p.pos and not (lv and lv > easiest + EASY_LEVELS) then
                    table.insert(usable, p)
                    local d = Dist(ref, p.pos) or 1e9
                    if not nearD or d < nearD then near, nearD = ZoneOf(p.zone), d end
                end
            end
            for _, p in ipairs(usable) do if ZoneOf(p.zone) == near then table.insert(points, p) end end
        end
    end
end

-- Quest items a friendly NPC gives you (Kor'ghan's antidote, the Warsong Reports): who to talk
-- to, { [name] = item name }, or nil. They aren't mobs to kill.
local talkCache = {}
function ZoneGuide.TalkTo(qid)
    if talkCache[qid] == nil then
        local lib = Lib()
        local side = (UnitFactionGroup("player") or ""):sub(1, 1)
        local out = {}
        local obj = get(lib.Quest, "objectives", qid)
        for _, it in ipairs(type(obj) == "table" and obj[3] or {}) do
            local item, names, all = get(lib.Item, "name", it[1]), {}, true
            for _, n in ipairs(get(lib.Item, "npcDrops", it[1]) or {}) do
                local f = get(lib.Npc, "friendlyToFaction", n)
                if side ~= "" and type(f) == "string" and f:find(side, 1, true) then
                    table.insert(names, get(lib.Npc, "name", n))
                else
                    all = false
                end
            end
            if all and item then for _, name in ipairs(names) do out[name] = item end end
        end
        talkCache[qid] = next(out) ~= nil and out or false
    end
    return talkCache[qid] or nil
end

-- Some of them don't give it, they trade it, in a small quest of their own under this one: Pixel's Warsong
-- Saw Blades for a Deadly Blunderbuss (the owner stood there with nothing to give, 2026-12-30).
-- Returns { id, name } of what this NPC wants, or nil.
local children
function ZoneGuide.TradeFor(qid, npcName)
    local lib = Lib()
    if not children then
        children = {}
        for _, id in ipairs(lib.Quest.GetAllIds()) do
            local parent = get(lib.Quest, "parentQuest", id)
            if parent and parent ~= 0 then
                children[parent] = children[parent] or {}
                table.insert(children[parent], id)
            end
        end
    end
    local item = (ZoneGuide.TalkTo(qid) or {})[npcName]
    for _, id in ipairs(item and children[qid] or {}) do
        local sb, obj = get(lib.Quest, "startedBy", id), get(lib.Quest, "objectives", id)
        -- (named after the item: it's the one that gives it)
        if get(lib.Quest, "name", id) == item and type(sb) == "table" and type(obj) == "table" then
            for _, n in ipairs(sb[1] or {}) do
                local want = get(lib.Npc, "name", n) == npcName and obj[3] and obj[3][1] and obj[3][1][1]
                if want then return { id = want, name = get(lib.Item, "name", want) or ("item #" .. want) } end
            end
        end
    end
    return nil
end

-- A trade for something players make (no mob, chest or vendor in the data has it): bought at the Auction
-- House, so the quest waits until it's in your bags. Returns { id, name, gives = item id }, or nil.
local buyCache = {}
function ZoneGuide.BuyFirst(qid)
    if buyCache[qid] == nil then
        local lib, found = Lib(), false
        local obj = get(lib.Quest, "objectives", qid)
        for npc, item in pairs(ZoneGuide.TalkTo(qid) or {}) do
            local want = ZoneGuide.TradeFor(qid, npc)
            local sold = want
            for _, src in ipairs({ "npcDrops", "objectDrops", "itemDrops", "vendors" }) do
                local l = want and get(lib.Item, src, want.id)
                if type(l) == "table" and next(l) ~= nil then sold = nil end
            end
            for _, it in ipairs(sold and type(obj) == "table" and obj[3] or {}) do
                if get(lib.Item, "name", it[1]) == item then found = { id = want.id, name = want.name, gives = it[1] } end
            end
        end
        buyCache[qid] = found
    end
    return buyCache[qid] or nil
end

local spotsCache = {}
function ZoneGuide.SpotsFor(qid)
    if spotsCache[qid] ~= nil then return spotsCache[qid] or nil end
    local q = QCB.quests and QCB.quests[qid]
    local ok, o = false, nil
    if q then ok, o = pcall(ObjectiveInfo, qid, q.zone) end
    if not (ok and o and o.points and #o.points > 0) then ok, o = pcall(ObjectiveInfo, qid, nil, true) end
    local points = ok and o and o.points or {}
    pcall(AddMissingItems, qid, points)
    local clusters = {}
    for _, p in ipairs(points) do
        local best, bestD
        for _, c in ipairs(clusters) do
            local d = Dist(p.pos, c.first.pos)
            if d and d < CAMP_RADIUS and (not bestD or d < bestD) then best, bestD = c, d end
        end
        if best then table.insert(best.pts, p) else table.insert(clusters, { first = p, pts = { p } }) end
    end
    table.sort(clusters, function(a, b) return #a.pts > #b.pts end)
    -- the ten biggest, and after those only a spot with something none of them has
    local out, covered = {}, {}
    for _, c in ipairs(clusters) do
        local new = false
        for _, p in ipairs(c.pts) do if p.need and not covered[p.need] then new = true end end
        if #out < 10 or new then
            for _, p in ipairs(c.pts) do if p.need then covered[p.need] = true end end
            local m = Medoid(c.pts) or c.first
            local spot = { zone = m.zone, x = m.x, y = m.y, needs = {}, names = {}, npc = false, size = #c.pts }
            for _, p in ipairs(c.pts) do
                if p.need then spot.needs[p.need] = true end
                if p.name then spot.names[p.name] = true end
                if p.kind == "npc" then spot.npc = true end
                spot.name = spot.name or p.name
            end
            table.insert(out, spot)
        end
    end
    spotsCache[qid] = #out > 0 and out or false
    return #out > 0 and out or nil
end

-- opts (all optional):
--   assume    = { done = {}, accepted = {}, ready = {} }: quests the steps before this part will
--               have handled (the journey's locked steps); planned as if that already happened
--   startPos  = world position this part starts from (else where you stand)
--   startZone = zone it starts in (else your zone)
--   stayIn, goals = { [zone] = true }, { [id] = true }: see Greedy
--   acceptOnly = { [id] = true }: only pick these up (the rest is on another continent)
-- Training is not planned here: the journey adds it when you really reach the level.
-- Quests that pay little for what they cost are left out (owner's request 2026-12-30: four level 18
-- quests in the Barrens at 25, about 900 XP each where the others give 2000). Cost: the walk the route
-- saves without them, and the time at them; next to where you go anyway they stay. A quest others in
-- the route need is weighed together with those; one that opens a better quest later stays.
local POOR_RATE = (os and os.getenv and tonumber(os.getenv("QW_POORRATE") or "")) or 0.5 -- of the route's XP for the time
local POOR_XP = 0.6      -- of the route's average quest
local POOR_FROM = 12     -- not in the starting zones: you need everything there
local opens
local function Opens(id)
    if not opens then
        opens = {}
        for qid, q in pairs(QCB.quests) do
            for _, l in ipairs({ q.preGroup or {}, q.preSingle or {} }) do
                for _, p in ipairs(l) do opens[p] = opens[p] or {}; table.insert(opens[p], qid) end
            end
        end
    end
    return opens[id] or {}
end

local function DropPoor(seq, spots, startPos, keep)
    local level = UnitLevel("player")
    local C = Catchup()
    if POOR_RATE <= 0 or level < POOR_FROM or not startPos then return seq, {} end
    local function leg(a, b)
        local d = a and b and C.Distance(a, b) or 0
        return math.min(d * 1.2, 4000) / 7
    end
    local COST = { A = 8, T = 8, P = 40, C = 120 }
    local pos, of, xp, can, total, n = {}, {}, {}, {}, 0, 0
    local old = {} -- in your log, 5 or more levels below you: only while you're there anyway
    for _, t in ipairs(seq) do
        pos[t] = spots[t] and spots[t].pos or t.pos
        of[t.id] = of[t.id] or {}
        table.insert(of[t.id], t)
        if t.kind == "T" then xp[t.id] = QuestXPAt(t.id, level); total, n = total + xp[t.id], n + 1 end
    end
    if n < 6 then return seq, {} end -- (a short route: nothing to choose from)
    local time, cur = 0, startPos
    for _, t in ipairs(seq) do
        time = time + (COST[t.kind] or 8) + leg(cur, pos[t])
        cur = pos[t] or cur
    end
    local rate, mean = total / math.max(time, 60), total / n
    for id, ts in pairs(of) do
        local g = ts[1].group
        local c = g.c
        local class = get(Lib().Quest, "requiredClasses", id)
        local q = QCB.quests[id]
        old[id] = QCB.IsOnQuest(id) and not c.ready and q and (q.level or 0) > 0 and level - q.level >= 5 or nil
        can[id] = xp[id] and (old[id] or (g.A and not QCB.IsOnQuest(id))) and not g.acceptOnly and not keep[id]
            and not c.obj.dungeon and not (c.start and c.start.dungeon) and not (c.finish and c.finish.dungeon)
            and not (type(class) == "number" and class ~= 0) or false
    end
    local gone, out = {}, {}
    for _ = 1, 15 do
        local worst, worstRate
        for id in pairs(of) do
            if can[id] and not gone[id] and (old[id] or xp[id] <= POOR_XP * mean) then
                -- with what needs it in this route
                local unit, ok, sum = { [id] = true }, true, 0
                local more = true
                while more do
                    more = false
                    for _, t in ipairs(seq) do
                        if not unit[t.id] and not gone[t.id] then
                            for _, p in ipairs(t.preds or {}) do
                                if unit[p.id] then unit[t.id], more = true, true; break end
                            end
                        end
                    end
                end
                for u in pairs(unit) do
                    if not can[u] then ok = false; break end
                    sum = sum + xp[u]
                    for _, f in ipairs(Opens(u)) do
                        local q = QCB.quests[f]
                        if not of[f] and not QCB.IsCompleted(f) and QCB.Status(f) ~= QCB.ST.SKIPPED
                            and QuestXPAt(f, math.max(level, q.level or 0)) > POOR_XP * mean then ok = false end
                    end
                end
                if ok then
                    local saved, last, lastAll = 0, startPos, startPos
                    for _, t in ipairs(seq) do
                        if not gone[t.id] then
                            saved = saved + leg(lastAll, pos[t])
                            lastAll = pos[t] or lastAll
                            if unit[t.id] then saved = saved + (COST[t.kind] or 8)
                            else saved = saved - leg(last, pos[t]); last = pos[t] or last end
                        end
                    end
                    local r = sum / math.max(saved, 1)
                    if saved > 0 and r < (old[id] and 1 or POOR_RATE) * rate and (not worstRate or r < worstRate) then worst, worstRate = unit, r end
                end
            end
        end
        if not worst then break end
        for u in pairs(worst) do gone[u] = true end
    end
    if not next(gone) then return seq, {} end
    local list = {}
    for _, t in ipairs(seq) do if not gone[t.id] then table.insert(out, t) end end
    for u in pairs(gone) do table.insert(list, u) end
    table.sort(list)
    return out, list
end

-- Yards of walking and flying along a route
function ZoneGuide.WalkOf(q, sp, from)
    local sum, cur = 0, from
    for _, t in ipairs(q) do
        local at = sp[t] and sp[t].pos or t.pos
        if at then sum = sum + (Walk(cur, at) or 0); cur = at end
    end
    return sum
end
local BACK_COST = E("QW_BACK", 8000) -- yards: coming back to a zone you've been in
local SWEEP_LOG = E("QW_SWEEPLOG", 0) > 0
function ZoneGuide.PlanSteps(ids, opts)
    opts = opts or {}
    ASSUME = opts.assume
    LOG_SHIFT = opts.logShift or 0
    DUNGEON_OK = opts.dungeons
    MULTI_RUN = opts.multiRun or (opts.dungeons and QCB.Journey and QCB.Journey.MultiRunSet and QCB.Journey.MultiRunSet())
    GROUP_OK = opts.groupOk or (QCB.Journey and QCB.Journey.EndgameQuestSet and QCB.Journey.EndgameQuestSet())
    local startPos = opts.startPos or Catchup().PlayerWorldPos()
    ORIGIN = startPos
    LOOK_FOR = false
    local ok, cand, excluded = pcall(Collect, nil, ids)
    LOOK_FOR = true
    ORIGIN = nil
    DUNGEON_OK = nil
    MULTI_RUN = nil
    GROUP_OK = nil
    if not ok then ASSUME = nil; error(cand) end
    local tasks = MakeTasks(cand, opts.acceptOnly, startPos)
    ASSUME = nil
    if #tasks == 0 then LOG_SHIFT = 0; return {}, excluded, cand end
    local seq, spots = Greedy(tasks, startPos, true, opts.startZone or QCB.PlayerZone(), opts.stayIn, opts.goals)
    -- the walk, and how soon the hand-ins come
    local function Score(q, sp)
        local tot, cur, sum, n, al, got = 0, startPos, 0, 0, {}, {}
        for _, t in ipairs(q) do
            local at = sp[t] and sp[t].pos or t.pos
            if at then
                for id, r in pairs(got) do al[id] = al[id] + ZoneGuide.RoamAlong(r, cur, at) end
                tot = tot + (Walk(cur, at) or 0); cur = at
            end
            local r = USE_ROAM > 0 and not t.run and ZoneGuide.RoamFor(t.id)
            if r and (t.kind == "A" or (t.kind == "C" and not al[t.id])) then got[t.id], al[t.id] = r, al[t.id] or 0 end
            if r and t.kind == "C" then tot = tot + math.max(0, HUNT - al[t.id]); got[t.id] = nil end
            if t.kind == "T" then sum, n = sum + tot, n + 1 end
        end
        return tot + MEANW * (n > 0 and sum / n or 0)
    end
    if TRY > 1 and startPos then
        local best = Score(seq, spots)
        for w = 2, math.min(TRY, #WAYS) do
            local other, sp = Greedy(tasks, startPos, true, opts.startZone or QCB.PlayerZone(), opts.stayIn, opts.goals, WAYS[w])
            local sc = #other == #seq and Score(other, sp)
            if sc and sc < best * 0.99 then seq, spots, best = other, sp, sc end
        end
    end
    -- Finishing zone by zone, when that's better: coming back to a zone costs more than the walk
    if SWEEP > 0 and startPos and not opts.stayIn then
        local ranks, count = ZoneRanks(tasks, opts.first)
        if count > 1 then
            local zone0 = opts.startZone or QCB.PlayerZone()
            local function Value(q, sp)
                local seen, last, back, hard, sim = {}, zone0, 0, 0, NewSim()
                for _, t in ipairs(q) do
                    local loc = sp[t] or t.loc
                    local z = loc and loc.zone and ZoneOf(loc.zone)
                    if z and z ~= last then
                        if seen[z] then back = back + 1 end
                        last = z
                    end
                    if z then seen[z] = true end
                    local mob = t.kind == "C" and not t.run and MobLevel(t.id)
                    if mob then hard = hard + math.max(0, mob - sim.level) end
                    if t.kind == "T" then AddXP(sim, QuestXPAt(t.id, sim.level) * KILL_XP_FACTOR) end
                end
                local v = Score(q, sp)
                if SWEEP_LOG then print("SWEEP", math.floor(v), "walk", math.floor(ZoneGuide.WalkOf(q, sp, startPos)), "back", back, "hard", hard) end
                return v + BACK_COST * back + MOB_COST * hard
            end
            local other, sp = Greedy(tasks, startPos, true, zone0, nil, opts.goals, nil, ranks)
            if #other == #seq and (opts.first or Value(other, sp) < Value(seq, spots)) then seq, spots = other, sp end
        end
    end
    if #seq < #tasks then
        -- circular prerequisites in the data: leave those quests out
        local placed, broken = {}, {}
        for _, t in ipairs(seq) do placed[t] = true end
        for _, t in ipairs(tasks) do
            if not placed[t] then
                broken[t.group] = true
                for _, p in ipairs(t.parts or {}) do broken[p.group] = true end
            end
        end
        local out = {}
        for _, t in ipairs(seq) do if not broken[t.group] then table.insert(out, t) end end
        seq = out
        for g in pairs(broken) do
            cand[g.id] = nil
            table.insert(excluded, { id = g.id, reason = "its prerequisites in the data go in a circle" })
        end
    end
    seq = OnTheWay(seq, spots, startPos, opts.startZone or QCB.PlayerZone(), Score)
    if opts.dropPoor then
        local poor
        seq, poor = DropPoor(seq, spots, startPos, opts.dropPoor)
        for _, id in ipairs(poor) do
            cand[id] = nil
            table.insert(excluded, { id = id, poor = true, reason = "little XP for the way there" })
        end
    end
    -- (no distance-only reshuffle here: it would push turn-ins to the end again)
    -- a dungeon run: one objectives step per quest, together
    local flat = {}
    for _, t in ipairs(seq) do
        if t.run and t.parts then
            -- inside the run: its parts in an order that keeps each one after what it needs
            local left, placed = {}, {}
            for _, p in ipairs(t.parts) do if cand[p.id] then table.insert(left, p) end end
            local order = { A = 1, C = 2, T = 3 }
            table.sort(left, function(a, b)
                if a.id ~= b.id then return a.id < b.id end
                return order[a.kind] < order[b.kind]
            end)
            local inThis = {}
            for _, p in ipairs(left) do inThis[p] = true end
            while #left > 0 do
                local pick
                for k, p in ipairs(left) do
                    local ready = true
                    for _, q in ipairs(p.preds) do
                        if inThis[q] and not placed[q] then ready = false; break end
                    end
                    if ready then pick = k; break end
                end
                pick = pick or 1
                local p = table.remove(left, pick)
                placed[p] = true
                table.insert(flat, p)
            end
        elseif t.run then
            table.sort(t.quests)
            for _, q in ipairs(t.quests) do
                if cand[q] then
                    table.insert(flat, { id = q, kind = "C", loc = t.loc, pos = t.pos, group = cand[q].group })
                end
            end
        else
            table.insert(flat, t)
        end
    end
    seq = flat

    local C = Catchup()
    local steps = {}
    local sim = NewSim()
    local seenDungeon = {}
    local curZone, curPos = opts.startZone or QCB.PlayerZone(), startPos
    for _, t in ipairs(seq) do
        local c = t.group.c
        local loc = spots[t] or t.loc
        local tz = loc and loc.zone and ZoneOf(loc.zone)
        local tPos = loc and loc.pos
        if tz and tz ~= curZone and not QCB.IsDungeon(tz) then
            local r = C.FlightRoute(curZone, tz, curPos, tPos)
            if r and r.dest then
                local fm = C.FlightMasterAt(curZone, r.from)
                local place = fm and (fm.kind == "place" and { zone = fm.zone, x = fm.x, y = fm.y, name = "flight master" } or Place(fm))
                table.insert(steps, { kind = "fly", fromZone = curZone, toZone = tz, dest = r.dest,
                    from = r.from.name, place = place, who = fm and fm.name })
                if r.to.pos then curPos = r.to.pos end
            else
                local hint
                if curZone and QCB.ContinentName(curZone) ~= QCB.ContinentName(tz) then hint = "take the boat or zeppelin" end
                table.insert(steps, { kind = "travel", toZone = tz, hint = hint })
            end
            curZone = tz
        end
        if t.kind == "A" and (c.q.req or 0) > sim.level then
            table.insert(steps, { kind = "level", level = c.q.req })
            sim.level, sim.xp = c.q.req, 0
        end
        -- mobs clearly too strong for you yet: the step waits in the tracker until you get there
        -- (not in a dungeon: you go with a group)
        local need = t.kind == "C" and not c.obj.dungeon and MobNeed(t.id) or 0
        local s = { quest = t.id, place = Place(loc), who = loc and loc.name, zone = tz or c.q.zone }
        if loc and loc.dungeon then s.dungeon = loc.dungeon end
        if t.kind == "C" and c.elite and not c.obj.dungeon then s.group, s.needLevel = true, 0 end -- with a group: no waiting for your level
        if t.kind == "C" and c.obj.dungeon then
            s.dungeon, s.group = c.obj.dungeon, true
            s.needLevel = 0 -- elites inside: you go with a group, the step doesn't wait for your level
            -- the dungeon's mobs: about DUNGEON_KILL_LEVELS of a level, once per dungeon
            if not seenDungeon[c.obj.dungeon] then
                seenDungeon[c.obj.dungeon] = true
                AddXP(sim, (XP_TO_LEVEL[sim.level] or 0) * sim.cal * DUNGEON_KILL_LEVELS)
            end
        end
        if t.kind == "A" then
            s.kind = "accept"
            if loc and loc.kind == "item" then s.fromItem = loc.name; s.mobs = loc.mobs end
            if loc and loc.kind == "object" then s.object = true end
        elseif t.kind == "P" then
            -- first the item, then the objective it's for
            local e = t.prep
            s.kind = "collect"
            s.items, s.mobs, s.things, s.each = e.items, e.mobs, e.things, e.each
            s.buy = e.buy
            if e.elite then s.group = true end
            local lv = e.level or 0
            s.needLevel = (e.elite or lv == 0) and 0 or (lv - Above(lv) - (lv <= 6 and 2 or 0))
        elseif t.kind == "C" then
            s.kind = "objectives"
            if USE_ROAM > 0 and not s.dungeon and ZoneGuide.RoamFor(t.id) then s.roam = true end
            if need > 0 and not s.group then s.needLevel = need end
            local o = c.obj
            s.mobs, s.things, s.useItems, s.text, s.trigger = o.mobs, o.things, o.useItems, o.text, o.trigger
            s.camps = Camps(o.points)
            s.parts = Parts(o.points)
        else
            s.kind = "turnin"
            if loc and loc.kind == "object" then s.object = true end
            if c.obj.count == 0 and not c.ready then s.text = c.obj.text end
        end
        table.insert(steps, s)
        if tPos then curPos = tPos end
        if t.kind == "T" then AddXP(sim, QuestXPAt(t.id, sim.level) * KILL_XP_FACTOR) end
    end
    LOG_SHIFT = 0
    return steps, excluded, cand
end

-- Quest XP at a level (for the journey's choice of quests)
ZoneGuide.QuestXPAt = QuestXPAt
ZoneGuide.XP_TO_LEVEL, ZoneGuide.KILL_XP_FACTOR = XP_TO_LEVEL, KILL_XP_FACTOR

ZoneGuide.CHAIN_PREFIX = "Chain: "

function ZoneGuide.IsZoneGuide()
    local rxp = _G.RXP
    local g = type(rxp) == "table" and rxp.currentGuide
    if not (type(g) == "table" and g.group == Catchup().GROUP and type(g.name) == "string") then return false end
    return g.name:sub(1, #ZoneGuide.PREFIX) == ZoneGuide.PREFIX
        or g.name:sub(1, #ZoneGuide.CHAIN_PREFIX) == ZoneGuide.CHAIN_PREFIX
end

-- RestedXP ready? Returns rxp, nextGuide ("Group\Name" of the guide you have now, unless it's one of ours)
local function Prepare()
    local rxp = _G.RXP
    if type(rxp) ~= "table" or not _G.RXPGuides or not _G.RXPGuides.RegisterGuide or type(rxp.GetGuideTable) ~= "function" then
        QCB.Print("RestedXP isn't loaded.")
        return nil
    end
    if not QCB.EnsureIndex() then return nil end
    local cur = rxp.currentGuide
    local nextGuide
    if type(cur) == "table" and cur.group and cur.name and cur.group ~= Catchup().GROUP then
        nextGuide = tostring(cur.group):gsub("[\r\n]", "") .. "\\" .. tostring(cur.name):gsub("[\r\n]", "")
    end
    return rxp, nextGuide
end

-- Build with `build()`, register the guide with RestedXP, load it and explain in chat
local function BuildAndLoad(rxp, nextGuide, build, emptyText)
    local start = debugprofilestop and debugprofilestop()
    local ok, result = pcall(build)
    if not ok then
        QCB.Print("Couldn't build the guide: " .. tostring(result))
        return
    end
    local ms = start and (debugprofilestop() - start) or 0
    if not result.text or result.count == 0 then
        QCB.Print(emptyText)
        for _, ex in ipairs(result.excluded) do
            QCB.Print(("  Not included: %s - %s"):format(QCB.QuestName(ex.id), ex.reason))
        end
        return
    end

    local savedName = rxp.currentGuideName
    local regOk, err = pcall(_G.RXPGuides.RegisterGuide, result.text)
    local guide = regOk and rxp.GetGuideTable(Catchup().GROUP, result.name)
    if not guide then
        rxp.currentGuideName = savedName
        QCB.Print("RestedXP couldn't read the guide" .. ((not regOk and err) and (": " .. tostring(err)) or "."))
        QuestweaverDB.debugZoneGuideText = result.text
        return
    end
    if type(RXPCData) == "table" and type(RXPCData.guideProgress) == "table" and guide.key then
        RXPCData.guideProgress[guide.key] = nil -- start the fresh route at step 1
    end
    QuestweaverDB.lastZoneGuideText = result.text
    rxp:LoadGuide(guide)

    QCB.Print(("Loaded |cffffd100%s|r: %d quests, %d steps, about %.1f km of travel. Built in %d ms.")
        :format(result.name, result.quests, result.count, (result.yards or 0) * 0.9144 / 1000, ms))
    QCB.Print("This guide is generated from QuestieDB's data, not hand-written. If a step is wrong, tell us which quest and what happened.")
    if result.logPeak and result.logMax and result.logPeak > result.logMax then
        QCB.Print(("|cffff8050Your quest log is too full for this route:|r it needs room for %d more quest(s). Abandon a few quests you don't need first, then load the guide again.")
            :format(result.logPeak - result.logMax))
    end
    local poor, other = {}, {}
    for _, ex in ipairs(result.excluded) do
        if ex.poor then table.insert(poor, ex) else table.insert(other, ex) end
    end
    if #poor > 0 then
        local names = {}
        for _, ex in ipairs(poor) do table.insert(names, QCB.QuestName(ex.id)) end
        QCB.Print("  Left out, a long detour for little XP: " .. table.concat(names, ", "))
    end
    for i, ex in ipairs(other) do
        if i > 12 then
            QCB.Print(("  ...and %d more not included."):format(#other - 12))
            break
        end
        QCB.Print(("  Not included: %s - %s"):format(QCB.QuestName(ex.id), ex.reason))
    end
    if nextGuide then
        QCB.Print(("When you finish, RestedXP goes back to %s."):format(nextGuide:match("\\(.+)$") or nextGuide))
    end
end

-- Every quest of a zone
function ZoneGuide.Load(zoneId)
    local rxp, nextGuide = Prepare()
    if not rxp then return end
    if not zoneId or not QCB.zoneById or not QCB.zoneById[zoneId] then
        QCB.Print("No quests found for that zone.")
        return
    end
    BuildAndLoad(rxp, nextGuide, function() return ZoneGuide.Build(zoneId, nextGuide) end,
        ("No quests left to do in %s for this character."):format(QCB.ZoneName(zoneId)))
end

-- A quest (e.g. the one that gives a reward you want) and every quest you need before it
function ZoneGuide.LoadChain(questId)
    local rxp, nextGuide = Prepare()
    if not rxp or not questId then return end
    local status = QCB.Status(questId)
    if status == ST.DONE or status == ST.SKIPPED then
        QCB.Print(("You've already done %s."):format(QCB.QuestName(questId)))
        return
    end
    local path = QCB.UnlockPath(questId)
    if not path then
        local _, why = QCB.FindBlocker(questId)
        QCB.Print(("%s can't be unlocked from here%s."):format(QCB.QuestName(questId), why and (": " .. why) or ""))
        return
    end
    local ids, hasTarget = {}, false
    for _, id in ipairs(path) do
        if not QCB.IsCompleted(id) then table.insert(ids, id) end
        if id == questId then hasTarget = true end
    end
    if not hasTarget then table.insert(ids, questId) end
    local name = ZoneGuide.CHAIN_PREFIX .. Catchup().Clean(QCB.QuestName(questId))
    BuildAndLoad(rxp, nextGuide, function() return ZoneGuide.Build(nil, nextGuide, ids, name) end,
        ("Couldn't make a guide for %s."):format(QCB.QuestName(questId)))
end
