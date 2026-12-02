-- Questweaver - journey
-- A personal guide that starts from wherever your character is, at any level: it reads your
-- level, quest log and completed quests, picks the best place to quest right now, and plans a
-- short route there (the zone guide's routing: quest givers, objectives, turn-ins, chains,
-- flights, level gates, quest log room). It follows what you do and plans again when you
-- level, run low on steps, or pick up something else. Nothing from RestedXP is needed.
--
--  Journey.Start() / Journey.Pause() / Journey.Replan()
--  Journey.plan = { steps = {...}, made = time(), zones = {...}, excluded = {...} }
--  Journey.Current() -> index of the step you're on

local ADDON, ns = ...
local QCB = ns.QCB
local ST = QCB.ST
local get = QCB.get

local Journey = {}
QCB.Journey = Journey

local GOLD = "|cffe6b84c"
local SHOW_STEPS = 10      -- steps in the tracker
local MIN_AHEAD = 12       -- plan again when fewer steps than this are left
local TARGET_QUESTS = 14   -- quests to aim for in one plan (besides the ones in your log)
local MAX_QUESTS = 32      -- never plan more than this many at once (routing time)
local STAY_BONUS = 1.35    -- keep questing where you are unless elsewhere is clearly better
-- capital cities (area ids): Stormwind, Ironforge, Darnassus, Orgrimmar, Thunder Bluff, Undercity
local CAPITALS = { [1519] = true, [1537] = true, [1657] = true, [1637] = true, [1638] = true, [1497] = true }
local MIX_SHARE = 0.6      -- a neighbouring zone this close to the best one is mixed in
-- another continent counts for this share of its score: you stay on your continent until the
-- other one is clearly better (hand-made guides cross about ten times from 1 to 60). The
-- offline tests can try other values (QW_AWAY).
-- One continent at a time: you stay on yours while it still has this many quests for your
-- level (cities not counted); then the journey crosses to the one with the most.
local STAY_WORK = 20
local MAX_ACCEPT_ONLY = 4  -- quests picked up for the other continent in one plan
local AWAY_FACTOR = (os and os.getenv and tonumber(os.getenv("QW_AWAY") or "")) or 0.6
local REPLAN_COOLDOWN = 15 -- seconds between automatic replans

----------------------------------------------------------------------------------------------
-- Saved state (per character)
----------------------------------------------------------------------------------------------

local function State()
    local db = QuestweaverDB
    db.journey = db.journey or {}
    local guid = QCB.CharacterKey()
    db.journey[guid] = db.journey[guid] or { active = false, skipped = {} }
    local s = db.journey[guid]
    s.skipped = s.skipped or {}
    return s
end
Journey.State = State

-- (never while you level with RestedXP's guides: then the journey stays out of the way)
function Journey.IsActive()
    return QuestweaverDB ~= nil and State().active == true and (not QCB.UseJourney or QCB.UseJourney())
end

----------------------------------------------------------------------------------------------
-- 1) Which quests: the best place to quest now, plus what's in your log there
----------------------------------------------------------------------------------------------

local function QuestLevel(id)
    local e = ns.DB.QuestXP(id)
    local q = QCB.quests[id]
    return (e and e[1]) or (q and q.level) or 0
end

local function IsEvent(id)
    local sort = get(ns.DB.Quest, "zoneOrSort", id)
    local ev = QCB.Rewards and QCB.Rewards.EVENT_SORT
    return type(sort) == "number" and ev and ev[sort] ~= nil
end

-- What questing somewhere is really worth: the quest's XP plus what you earn killing on the way.
-- Mobs at a quest's level give full kill XP while they're no more than 2 levels below you, less
-- below that, nothing once they're gray (6+ below): leftovers in a zone you've outgrown are worth
-- less than a zone at your level (why hand-made guides leave Westfall for Redridge at 19).
local KILL_SHARE = 0.4
local function KillShare(id)
    local diff = UnitLevel("player") - QuestLevel(id)
    local f
    if diff <= 2 then f = 1 elseif diff >= 6 then f = 0 else f = (6 - diff) / 4 end
    return (1 + KILL_SHARE * f) / (1 + KILL_SHARE)
end

-- The continent of a zone as the map knows it (the same number distances use); nil for
-- dungeons and places without a map
local contCache = {}
local function ContOf(zone)
    if not zone then return nil end
    zone = QCB.ParentZone(zone) or zone
    if contCache[zone] == nil then
        local p = not QCB.IsDungeon(zone) and QCB.Catchup.WorldPos({ zone = zone, x = 50, y = 50 })
        contCache[zone] = p and p.cont or false
    end
    return contCache[zone] or nil
end

-- The first place a quest still needs (giver, objectives, the one who takes it back) that is
-- not on continent `cont`; nil when all of it is there
local function PlaceOffContinent(id, cont)
    local C = QCB.Catchup
    local q = QCB.quests[id]
    if not q then return nil end
    local pz = q.zone
    local onQuest = QCB.IsOnQuest(id)
    local places = {}
    if not onQuest then
        local st = C.StartLoc(id, pz); places[#places + 1] = st and st.zone or pz
    end
    local ready = onQuest and ((C_QuestLog.ReadyForTurnIn and C_QuestLog.ReadyForTurnIn(id))
        or (C_QuestLog.IsComplete and C_QuestLog.IsComplete(id)))
    if not ready then
        local objLoc, _, count = C.ObjectiveInfo(id, pz)
        if objLoc and (count or 0) > 0 then places[#places + 1] = objLoc.zone end
    end
    local e = C.EndLoc(id, pz); places[#places + 1] = e and e.zone or pz
    for _, z in ipairs(places) do
        local c = ContOf(z)
        if c and c ~= cont then return z end
    end
    return nil
end

-- Where a zone's quests start, roughly (world position), for "how far is it"
local function ZoneSpot(ids)
    local C = QCB.Catchup
    local sx, sy, n, cont = 0, 0, 0, nil
    for i, id in ipairs(ids) do
        if i > 8 then break end
        local info = QCB.StarterInfo(id)
        local p = info and info.zone and C.WorldPos(info)
        if p and (not cont or p.cont == cont) then
            cont = p.cont
            sx, sy, n = sx + p.x, sy + p.y, n + 1
        end
    end
    if n == 0 then return nil end
    return { cont = cont, x = sx / n, y = sy / n }
end

-- The quests the next plan is made of. Returns ids, chosen zones, and the zone scores.
-- avoid: quests to leave out (a plan made of them came out empty); flip: go to the other
-- continent (this one has nothing left that can be planned)
function Journey.Pick(avoid, flip)
    local level = UnitLevel("player")
    local green = GetQuestGreenRange and GetQuestGreenRange() or 8
    local skipped = State().skipped
    local XPAt = QCB.ZoneGuide.QuestXPAt
    local pool, inLog = {}, {}
    for id, q in pairs(QCB.quests) do
        if not skipped[id] and not q.otherClassPre and not (avoid and avoid[id]) then
            local st = QCB.Status(id)
            if st == ST.ACTIVE or st == ST.READY then
                inLog[id] = true -- repeatable too: you picked it up
            elseif not q.repeatable and (st == ST.AVAILABLE or st == ST.LOWLEVEL or st == ST.LOCKED) and q.zone
                and not QCB.IsDungeon(q.zone) and not IsEvent(id)
                and not (QCB.ZoneGuide.BattlegroundQuest and QCB.ZoneGuide.BattlegroundQuest(id))
                -- the libraries' book quests start from a book you find, give little XP: only
                -- when you already have one in your log
                and not (QCB.ZoneGuide.LowXPSeries and QCB.ZoneGuide.LowXPSeries(id)) then
                local ql = QuestLevel(id)
                local blocked = st == ST.LOCKED and QCB.blockReason[id]
                -- (and not when its mobs are well above you yet: those come when you've grown)
                local mobOk = not QCB.ZoneGuide.MobNeed or QCB.ZoneGuide.MobNeed(id) <= level + 2
                if ql > 0 and level - ql <= green and ql <= level + 4 and (q.req or 0) <= level + 3 and not blocked and mobOk then
                    pool[id] = st
                end
            end
        end
    end
    -- A class quest given in another race's home (an orc shaman's Call of Air in Thunder Bluff)
    -- when there is a version of it outside: you do that one, like a hand-made guide for your race
    local ZG = QCB.ZoneGuide
    local function isClass(id)
        local c = get(ns.DB.Quest, "requiredClasses", id)
        return type(c) == "number" and c ~= 0
    end
    local function foreign(id)
        local q = QCB.quests[id]
        local st = q and QCB.Catchup.StartLoc(id, q.zone)
        local fin = q and QCB.Catchup.EndLoc(id, q.zone)
        return (st and ZG.IsForeignHome(st.zone)) or (fin and ZG.IsForeignHome(fin.zone)) or false
    end
    local byName
    for id in pairs(pool) do
        if isClass(id) and foreign(id) then
            if not byName then
                byName = {}
                for oid, oq in pairs(QCB.quests) do
                    if oq.name and isClass(oid) then
                        byName[oq.name] = byName[oq.name] or {}
                        table.insert(byName[oq.name], oid)
                    end
                end
            end
            local alts = {}
            for _, oid in ipairs(byName[QCB.quests[id].name] or {}) do alts[#alts + 1] = oid end
            for _, oid in ipairs(QCB.quests[id].exclusive or {}) do if QCB.quests[oid] then alts[#alts + 1] = oid end end
            for _, oid in ipairs(alts) do
                if oid ~= id and not foreign(oid) and (QCB.IsCompleted(oid) or inLog[oid] or QCB.Status(oid) ~= ST.SKIPPED) then
                    pool[id] = nil
                    break
                end
            end
        end
    end
    -- A quest that is given on one continent and finished on the other is not part of a zone's
    -- questing: it is picked up on the way (a few per plan) when the journey crosses anyway
    local overSea = {}
    for id in pairs(pool) do
        local c = ContOf(QCB.quests[id].zone)
        if c and PlaceOffContinent(id, c) then overSea[id] = true; pool[id] = nil end
    end
    -- Locked quests only when everything they still need is in the pool too (a chain you can
    -- walk from here), repeated until nothing changes
    local changed = true
    while changed do
        changed = false
        for id, st in pairs(pool) do
            if st == ST.LOCKED then
                local q = QCB.quests[id]
                local ok = true
                for _, p in ipairs(q.preGroup or {}) do
                    if not QCB.IsCompleted(p) and not pool[p] and not inLog[p] then ok = false end
                end
                if ok and q.preSingle then
                    local any = false
                    for _, p in ipairs(q.preSingle) do
                        if QCB.IsCompleted(p) or pool[p] or inLog[p] then any = true end
                    end
                    ok = any
                end
                if not ok then pool[id] = nil; changed = true end
            end
        end
    end

    -- Score each zone: XP you'd earn there for the time it takes, travel included
    -- every race's starting zone (16593: Thendal Grove, WoW Forever's Skyborne)
    local HOME_ZONE = { Orc = 14, Troll = 14, Tauren = 215, Scourge = 85, Undead = 85, Human = 12,
        Dwarf = 1, Gnome = 1, NightElf = 141, Skyborne = 16593 }
    local HOME_ZONES = { [14] = true, [215] = true, [85] = true, [12] = true, [1] = true, [141] = true, [16593] = true }
    local zones = {}
    local function zoneOf(id) return QCB.quests[id].zone end
    for id in pairs(pool) do
        local z = zoneOf(id)
        zones[z] = zones[z] or { zone = z, ids = {}, log = {}, xp = 0 }
        table.insert(zones[z].ids, id)
        zones[z].xp = zones[z].xp + XPAt(id, level) * KillShare(id)
    end
    for id in pairs(inLog) do
        local z = zoneOf(id)
        if z and not QCB.IsDungeon(z) then
            zones[z] = zones[z] or { zone = z, ids = {}, log = {}, xp = 0 }
            table.insert(zones[z].log, id)
            zones[z].xp = zones[z].xp + XPAt(id, level) * KillShare(id) * 1.5 -- already started: worth more
        end
    end
    local C = QCB.Catchup
    local here, herePos = QCB.PlayerZone(), C.PlayerWorldPos()
    local speed = level >= 40 and 10 or 7
    -- below level 10 you don't go to another race's starting zone (a gnome to Teldrassil):
    -- unless you're there already or have quests from there
    local _, raceFile = UnitRace("player")
    local myHome = HOME_ZONE[raceFile or ""]
    local list = {}
    for _, z in pairs(zones) do
      if not (level < 10 and HOME_ZONES[z.zone] and z.zone ~= myHome and z.zone ~= here and #z.log == 0) then
        local count = #z.ids + #z.log
        -- a quest above your level is slower (stronger mobs, more deaths): 15% per level above
        local seconds = 0
        for _, list in ipairs({ z.ids, z.log }) do
            for _, id in ipairs(list) do
                -- (its mobs count: a level 7 quest against level 10 mobs is a level 10 fight)
                local fight = math.max(QuestLevel(id), QCB.ZoneGuide.MobLevel and QCB.ZoneGuide.MobLevel(id) or 0)
                seconds = seconds + 150 * (1 + 0.15 * math.max(0, fight - level))
            end
        end
        local spot = ZoneSpot(#z.ids > 0 and z.ids or z.log)
        local d = C.Distance(herePos, spot)
        local away = false
        if d and d >= 1e5 then
            seconds = seconds + 900 -- another continent: the boat or zeppelin, and getting there
            away = true
        elseif d then
            local fly = C.FlightRoute(here, z.zone, herePos, spot)
            seconds = seconds + (fly and math.min(d / 25 + 60, d / speed) or d / speed)
        end
        z.score = z.xp / math.max(seconds, 60)
        -- nearby first: another continent has to be clearly better, not a bit (a big zone over
        -- the sea otherwise always wins, its trip shared by all its quests)
        if away then z.score = z.score * AWAY_FACTOR end
        -- a capital city is somewhere you pass through (training, flights, a few errands), not
        -- where you quest: it never leads the plan, its quests join one when it's on the way
        if CAPITALS[z.zone] then z.city = true end
        if z.zone == here or z.zone == State().zone then z.score = z.score * STAY_BONUS end
        z.count, z.away, z.cont = count, away, spot and spot.cont
        table.insert(list, z)
      end
    end
    table.sort(list, function(a, b) return a.score > b.score end)
    -- Which continent this plan is on (like a hand-made guide: Kalimdor for a stretch, then the
    -- Eastern Kingdoms): yours while it has enough to do at your level, else the one with most.
    local work = {}
    for _, z in ipairs(list) do
        if z.cont and not z.city then
            local n = 0
            for _, l in ipairs({ z.ids, z.log }) do
                for _, id in ipairs(l) do
                    -- what you can do now: not above your level; in the zone you're standing in, a
                    -- follow-up whose earlier quests are here too counts half (Silverpine at 12:
                    -- 11 to take, 25 more as you go, so an undead doesn't leave for the Barrens)
                    if pool[id] == ST.AVAILABLE or (inLog[id] and not PlaceOffContinent(id, z.cont)) then n = n + 1
                    elseif pool[id] == ST.LOCKED and z.zone == here then n = n + 0.5 end
                end
            end
            work[z.cont] = (work[z.cont] or 0) + n
        end
    end
    -- (when both are thin, you cross only for clearly more: no going back and forth)
    local goCont = herePos and herePos.cont
    -- below level 10 you stay on your race's continent (a goal can take you away for a moment)
    local homeCont = level < 10 and myHome and ContOf(myHome)
    if homeCont then goCont = homeCont end
    local hereWork = goCont and (work[goCont] or 0) or -1
    if homeCont then
        -- stays
    elseif flip and goCont then
        local best, from = 0, goCont
        for c, w in pairs(work) do
            if c ~= from and w > best then goCont, best = c, w end
        end
    elseif not goCont or hereWork < STAY_WORK then
        local best = hereWork
        for c, w in pairs(work) do
            if c ~= goCont and w > best and (hereWork < 0 or w >= math.max(STAY_WORK, hereWork * 1.5)) then
                goCont, best = c, w
            end
        end
    end
    if goCont then
        local only = {}
        for _, z in ipairs(list) do
            if z.cont == nil or z.cont == goCont then table.insert(only, z) end
        end
        if #only > 0 then list = only end
    end
    -- cities never lead: the best non-city zone first, a city can follow as the mixed-in one
    for i, z in ipairs(list) do
        if not z.city then
            if i > 1 then table.remove(list, i); table.insert(list, 1, z) end
            break
        end
    end

    -- A neighbouring zone almost as good (same continent, at least MIX_SHARE of the best score):
    -- some of its best quests go in too, so the route can mix them by distance (Barrens and
    -- Stonetalon at 17-22) instead of emptying one zone first.
    local mix = list[2] and list[1] and list[2].cont == list[1].cont and list[2].score >= MIX_SHARE * list[1].score
    local ids, chosen, n = {}, {}, 0
    for i, z in ipairs(list) do
        local keepGoing = mix and i == 2
        if n >= TARGET_QUESTS and #chosen > 0 and not keepGoing then break end
        if n >= MAX_QUESTS then break end -- a zone that doesn't fully fit gives its best quests
        local cap = (mix and i == 1) and math.floor(MAX_QUESTS * 0.65) or MAX_QUESTS
        table.insert(chosen, z.zone)
        for _, id in ipairs(z.log) do table.insert(ids, id) end
        table.sort(z.ids, function(a, b) return XPAt(a, level) > XPAt(b, level) end)
        for _, id in ipairs(z.ids) do
            if n < cap then table.insert(ids, id); n = n + 1 end
        end
    end

    -- a few quests for the other continent you can pick up on this one
    local extra = 0
    for id in pairs(overSea) do
        if extra >= MAX_ACCEPT_ONLY then break end
        local st = QCB.Status(id) == ST.AVAILABLE and QCB.Catchup.StartLoc(id, QCB.quests[id].zone)
        if st and goCont and ContOf(st.zone) == goCont then table.insert(ids, id); extra = extra + 1 end
    end

    -- Class quests (spells, forms, pets, totems...): always in your journey when you can do
    -- them, wherever they are on this continent, with the quests they need first
    local have = {}
    for _, id in ipairs(ids) do have[id] = true end
    local cont = here and QCB.ContinentName(here)
    local function isClassQuest(id)
        local c = get(ns.DB.Quest, "requiredClasses", id)
        return type(c) == "number" and c ~= 0
    end
    local function add(id)
        if not have[id] then have[id] = true; table.insert(ids, id) end
    end
    for id in pairs(inLog) do
        if isClassQuest(id) then add(id) end
    end
    for id in pairs(pool) do
        local q = QCB.quests[id]
        -- not another race's starting-zone class quests below 10 (the Skyborne shaman's in Thendal
        -- Grove for an orc)
        -- (nor, at any level, the ones in another race's home: a tauren warrior isn't sent to the
        -- Valley of Trials for the orcs' warrior quest)
        local elsewhere = q.zone and ((level < 10 and HOME_ZONES[q.zone] and q.zone ~= myHome and q.zone ~= here)
            or QCB.ZoneGuide.IsForeignHome(q.zone))
        if isClassQuest(id) and q.zone and not elsewhere and (not cont or QCB.ContinentName(q.zone) == cont) then
            for _, p in ipairs(QCB.UnlockPath(id) or { id }) do
                if pool[p] or inLog[p] or p == id then add(p) end
            end
        end
    end
    return ids, chosen, list
end

----------------------------------------------------------------------------------------------
-- 2) Plan
----------------------------------------------------------------------------------------------

-- How the route stays steady:
--  * The automatic planner never reorders the next LOCKED steps you haven't done. When it needs
--    to (running low on steps, a level up, a quest you picked up yourself), it keeps those and
--    plans only what comes after them (Journey.Extend). A full new route only when you start the
--    journey or press "plan again".
--  * You can always change it yourself: do a quest next, do it later, or leave it out.
--  * Every quest in your quest log is in the route, or listed with the reason it can't be.
--  * Steps that need a level (training) wait until you have it.
--  * A diary (State().diary) records what the journey did and why, for bug reports.
local LOCKED = 12
local TRAINER_AT = 120        -- yards: a step this close to the trainer (walking) gets training after it
local TRAINER_LOOKAHEAD = 30  -- steps to look ahead for one; none: a reminder in the tracker
-- 3: routes planned before 5.8.0 could hold another race's version of a quest, so they are
--    planned again once
-- 4: 5.13.0 plans one continent at a time, picks your race's versions and leaves battleground
--    quests out until you have the marks: routes from before are planned again once
local PLAN_VERSION = 4
local lastReplan = 0

local function Diary(event, detail)
    local s = State()
    s.diary = s.diary or {}
    table.insert(s.diary, { t = time(), lvl = UnitLevel("player"), ev = event, d = detail })
    while #s.diary > 150 do table.remove(s.diary, 1) end
end
Journey.Diary = Diary

local function Save()
    local p = Journey.plan
    if not p then return end
    State().saved = { steps = p.steps, excluded = p.excluded, zones = p.zones, made = p.made, level = p.level,
                      unplanned = p.unplanned, version = PLAN_VERSION }
end

-- Every quest in your log that the data knows
local function LogQuests()
    local out = {}
    for id, q in pairs(QCB.quests or {}) do
        if QCB.IsOnQuest(id) then table.insert(out, id) end -- repeatable too: you picked it up
    end
    return out
end

local function InRoute(plan)
    local set = {}
    for _, s in ipairs(plan.steps) do if s.quest and not s.done then set[s.quest] = true end end
    return set
end

-- A quest to pick up inside a pocket (Pal'juh in Kolkar Crag) that the route visits earlier
-- for something else: pick it up on that visit instead of walking all the way back in later.
-- Only accepts from `from` on move, only forward, and only to a visit where you have the level
-- and its earlier quests are handed in by then.
local function PullIntoPockets(steps, from)
    local ZG, C = QCB.ZoneGuide, QCB.Catchup
    if not (ZG and ZG.PocketOf) then return 0 end
    local function pocket(s)
        local p = s.place and s.place.x and ZG.PocketOf(C.WorldPos(s.place)) or nil
        if p and p.data and p.data.area then return nil end -- a big area (a valley): no pulling
        return p
    end
    local first
    for i, s in ipairs(steps) do if not s.done then first = i; break end end
    if not first then return 0 end
    local level, moved = UnitLevel("player"), 0
    local j = math.max(from or first, first + 1)
    while j <= #steps do
        local a = steps[j]
        local p = (a.kind == "accept" and not a.done and a.quest) and pocket(a) or nil
        local q = p and QCB.quests and QCB.quests[a.quest]
        local target
        if q and (q.req or 0) <= level then
            local handedIn = {}
            for i = 1, j - 1 do
                local s = steps[i]
                if s.kind == "turnin" and s.quest then handedIn[s.quest] = true end
                if i >= first and not s.done and pocket(s) == p then
                    local ok = true
                    for _, x in ipairs(q.preGroup or {}) do
                        if not (QCB.IsCompleted(x) or handedIn[x]) then ok = false end
                    end
                    if ok and q.preSingle then
                        local any = false
                        for _, x in ipairs(q.preSingle) do if QCB.IsCompleted(x) or handedIn[x] then any = true end end
                        ok = any
                    end
                    if ok then target = i; break end
                end
            end
        end
        if target and target + 1 < j then
            table.remove(steps, j)
            table.insert(steps, target + 1, a)
            moved = moved + 1
        end
        j = j + 1
    end
    return moved
end

-- Quests of your log the route can't hold, with the reason (shown on the Journey page)
local function NoteUnplanned(plan)
    plan.unplanned = {}
    local inRoute = InRoute(plan)
    local why = {}
    for _, ex in ipairs(plan.excluded or {}) do why[ex.id] = ex.reason end
    for _, id in ipairs(LogQuests()) do
        if not inRoute[id] and not State().skipped[id] then
            plan.unplanned[id] = why[id] or "the data doesn't say where to do or hand it in"
        end
    end
end

-- New spells: when you've reached a training level (every 2 levels) you haven't trained at, a
-- "train" step goes in right after the first step that takes you near a trainer of your class.
-- Nothing is planned for levels you don't have yet.
----------------------------------------------------------------------------------------------
-- What your class trainer teaches, and what you know
-- The first time you open your class trainer, Questweaver saves its list (spell, rank, level,
-- cost) for your class; all your characters of that class share it. Your spellbook says what
-- you know. Training is only planned when a spell at your level or below is missing. Before
-- the first visit there's no list: then it's every 2 levels, as before.
----------------------------------------------------------------------------------------------

local function ClassKey() local _, class = UnitClass("player"); return class or "?" end

local function TrainerList()
    local all = QuestweaverDB.trainerSpells
    return all and all[ClassKey()]
end

local function KnownSpells()
    local known = {}
    local getName = GetSpellBookItemName or (C_SpellBook and C_SpellBook.GetSpellBookItemName)
    if not (GetNumSpellTabs and GetSpellTabInfo and getName) then return known end
    for tab = 1, GetNumSpellTabs() do
        local _, _, offset, n = GetSpellTabInfo(tab)
        for i = (offset or 0) + 1, (offset or 0) + (n or 0) do
            local name, rank = getName(i, BOOKTYPE_SPELL or "spell")
            if name then
                known[name .. "|" .. (rank or "")] = true
                if not rank or rank == "" then known[name .. "|"] = true end
            end
        end
    end
    return known
end

-- Spells at `level` or below you don't know yet, cheapest level first, and what they cost.
-- nil when we don't have your trainer's list yet.
function Journey.SpellsToLearn(level)
    local list = TrainerList()
    if not list or not list.spells then return nil end
    local known, out, cost = KnownSpells(), {}, 0
    for key, e in pairs(list.spells) do
        if (e.level or 99) <= level and not known[key] then
            table.insert(out, e)
            cost = cost + (e.cost or 0)
        end
    end
    table.sort(out, function(a, b)
        if (a.level or 0) ~= (b.level or 0) then return (a.level or 0) < (b.level or 0) end
        return a.name < b.name
    end)
    return out, cost
end

-- Read the open class trainer's list (everything it teaches, also what you know or can't learn
-- yet). Your filter choices in the trainer window are put back.
function Journey.ScanTrainer()
    if not (GetNumTrainerServices and GetTrainerServiceInfo) then return false end
    local filters = {}
    local canFilter = GetTrainerServiceTypeFilter and SetTrainerServiceTypeFilter
    if canFilter then
        for _, f in ipairs({ "available", "unavailable", "used" }) do
            filters[f] = GetTrainerServiceTypeFilter(f)
            SetTrainerServiceTypeFilter(f, 1)
        end
    end
    local spells, n = {}, 0
    for i = 1, GetNumTrainerServices() do
        local name, rank, category = GetTrainerServiceInfo(i)
        if name and category ~= "header" then
            rank = (rank ~= "" and rank) or nil
            local lvl = GetTrainerServiceLevelReq and GetTrainerServiceLevelReq(i)
            local cost = GetTrainerServiceCost and GetTrainerServiceCost(i)
            spells[name .. "|" .. (rank or "")] = { name = name, rank = rank, level = lvl, cost = cost }
            n = n + 1
        end
    end
    if canFilter then
        for f, v in pairs(filters) do SetTrainerServiceTypeFilter(f, (v and v ~= 0) and 1 or 0) end
    end
    if n == 0 then return false end
    QuestweaverDB.trainerSpells = QuestweaverDB.trainerSpells or {}
    local list = QuestweaverDB.trainerSpells[ClassKey()] or { spells = {} }
    for k, e in pairs(spells) do list.spells[k] = e end
    list.t = time()
    QuestweaverDB.trainerSpells[ClassKey()] = list
    return true
end

function Journey.PlaceTraining()
    local plan = Journey.plan
    if not plan then return end
    local level = UnitLevel("player")
    local due = level - level % 2
    -- unknown (never saw you at a trainer): your level now counts as trained, from here on we know
    if State().trainedLevel == nil then State().trainedLevel = level end
    local trained = State().trainedLevel
    -- drop old training steps you haven't done (a new one is placed below if it's still due)
    local kept = {}
    for _, s in ipairs(plan.steps) do
        if not (s.kind == "train" and not s.done) then table.insert(kept, s) end
    end
    plan.steps = kept
    plan.trainHint, plan.trainSpells = nil, nil
    if State().trainSkipped == level then return end -- you skipped training at this level
    local todo, cost = Journey.SpellsToLearn(level)
    if todo then
        -- we know your trainer's list: only when something is missing
        if #todo == 0 then State().trainedLevel = level; return end
        due = level
    elseif due < 2 or due <= trained then
        return
    end
    -- Training never cuts in: it comes right after the first step that takes you to your trainer
    -- anyway (a turn-in at the camp where the trainer stands), measured as walking distance.
    -- Nothing on the way soon: a reminder in the tracker.
    local ZG, C = QCB.ZoneGuide, QCB.Catchup
    local function at_trainer(pos, reach)
        local tr = pos and ZG.NearTrainer(pos)
        if not tr then return nil end
        local d = (ZG.Walk and ZG.Walk(pos, tr.pos)) or C.Distance(pos, tr.pos)
        return d and d <= reach and tr or nil
    end
    local tr, at
    do
        local looked = 0
        for i = (Journey.Current() or 1), #plan.steps do
            local s = plan.steps[i]
            if not s.done then
                looked = looked + 1
                if looked > TRAINER_LOOKAHEAD then break end
                tr = s.place and at_trainer(C.WorldPos(s.place), TRAINER_AT)
                if tr then at = i + 1; break end
            end
        end
    end
    local names
    if todo then
        names = {}
        for _, e in ipairs(todo) do table.insert(names, e.rank and (e.name .. " (" .. e.rank .. ")") or e.name) end
    end
    if tr then
        table.insert(plan.steps, math.min(at, #plan.steps + 1), { kind = "train", level = due, place = ZG.Place(tr),
            who = tr.name, zone = QCB.ParentZone(tr.zone), spells = names, cost = cost })
        Diary("training", ("level %d at %s%s"):format(due, tostring(tr.name), names and (": " .. #names .. " spells") or ""))
    else
        -- no trainer on the way: a reminder in the tracker instead of a step
        plan.trainHint = due
        plan.trainSpells = names
    end
end

-- One continent per plan, like a hand-made guide (Kalimdor for a stretch of levels, then the
-- Eastern Kingdoms...): quests that belong on the other continent wait, listed with the reason,
-- and are done together once the journey takes you there. Goals stay wherever they are.
local function OneContinent(ids, firstZone, keepIds)
    local target = ContOf(firstZone)
    if not target then return ids, {} end
    local goal, locked = {}, keepIds or {}
    for _, g in ipairs(Journey.GoalQuests()) do goal[g] = true end
    local kept, waiting, acceptOnly = {}, {}, {}
    local nAcceptOnly = 0
    for _, id in ipairs(ids) do
        local q = QCB.quests[id]
        local off = q and not goal[id] and PlaceOffContinent(id, target)
        local away = off and (QCB.ContinentName(QCB.ParentZone(off) or off) or "the other continent")
        if not away then
            table.insert(kept, id)
        else
            -- given here, finished over there: picked up now (a few), done when you go there
            -- (a quest in the steps you see stays; what's left of it waits)
            local st = not QCB.IsOnQuest(id) and QCB.Catchup.StartLoc(id, q.zone)
            if locked[id] then
                acceptOnly[id] = true
                table.insert(kept, id)
            elseif st and ContOf(st.zone or q.zone) == target and nAcceptOnly < MAX_ACCEPT_ONLY
                and QCB.Status(id) == ST.AVAILABLE then
                nAcceptOnly = nAcceptOnly + 1
                acceptOnly[id] = true
                table.insert(kept, id)
            else
                table.insert(waiting, { id = id, reason = ("on %s: when your journey takes you there"):format(away) })
            end
        end
    end
    -- a quest that needs one you only pick up now waits too
    local out = {}
    for _, id in ipairs(kept) do
        local q = QCB.quests[id]
        local needs
        for _, list in ipairs({ q and q.preGroup or {}, q and q.preSingle or {} }) do
            for _, p in ipairs(list) do if acceptOnly[p] then needs = p end end
        end
        if needs and not goal[id] and not locked[id] then
            table.insert(waiting, { id = id, reason = ("needs %s first, finished on the other continent"):format(QCB.QuestName(needs)) })
        else
            table.insert(out, id)
        end
    end
    kept = out
    return kept, waiting, acceptOnly
end

-- Plan the next part: picked quests + `first` (the old route's) + your log + goals, on one
-- continent. When that comes out (almost) empty, once more without the quests that were left
-- out, then on the other continent; the fullest of these wins.
local MIN_NEW = 4
local function MakePart(first, lockedIds, opts)
    local best, avoid, flip
    for attempt = 1, 3 do
        local ids, zones, scores = Journey.Pick(avoid, flip)
        local picked = {}
        for _, id in ipairs(ids) do picked[id] = true end
        local have = {}
        for _, id in ipairs(ids) do have[id] = true end
        local function add(id)
            if id and not have[id] and not State().skipped[id] then have[id] = true; table.insert(ids, id) end
        end
        for _, id in ipairs(first or {}) do add(id) end
        for _, id in ipairs(LogQuests()) do add(id) end
        for _, id in ipairs(Journey.GoalQuests()) do add(id) end
        local waiting, acceptOnly
        ids, waiting, acceptOnly = OneContinent(ids, zones and zones[1], lockedIds)
        local o = {}
        for k, v in pairs(opts or {}) do o[k] = v end
        o.acceptOnly = acceptOnly
        local steps, excluded = QCB.ZoneGuide.PlanSteps(ids, o)
        for _, w in ipairs(waiting) do table.insert(excluded, w) end
        local new = 0
        for _, st in ipairs(steps) do
            if st.kind == "turnin" and picked[st.quest] then new = new + 1 end
        end
        if not best or new > best.new then
            best = { steps = steps, excluded = excluded, zones = zones, scores = scores, new = new }
        end
        if new >= MIN_NEW or #(zones or {}) == 0 then break end
        if attempt == 1 then
            avoid = {}
            for _, ex in ipairs(excluded) do if picked[ex.id] then avoid[ex.id] = true end end
            if not next(avoid) then flip = true end
        else
            flip = true
        end
        Diary("plan", ("only %d new quest(s) planned: %s"):format(new, flip and "trying the other continent" or "trying other quests"))
    end
    return best
end

-- A whole new route from where you stand (starting the journey, or "plan again")
function Journey.Replan(reason)
    if not (QCB.EnsureIndex and QCB.EnsureIndex()) then return false end
    lastReplan = GetTime()
    local ok, err = pcall(function()
        local part = MakePart(nil, nil, {})
        local steps, excluded, zones, scores = part.steps, part.excluded, part.zones, part.scores
        PullIntoPockets(steps, 1)
        Journey.plan = { steps = steps, excluded = excluded, zones = zones, scores = scores,
                         made = time(), level = UnitLevel("player"), reason = reason }
        State().zone = zones[1]
    end)
    if not ok then
        Journey.plan = { steps = {}, excluded = {}, zones = {}, error = tostring(err), made = time() }
        QCB.Print("Couldn't plan your journey: " .. tostring(err))
    end
    Journey.Update(true)
    Journey.PlaceTraining()
    NoteUnplanned(Journey.plan)
    Save()
    Diary("plan", ("%s: %d steps"):format(tostring(reason), #Journey.plan.steps))
    Journey.Update()
    return ok
end

-- Keep the steps you've done and the next LOCKED ones exactly as they are; plan only the rest,
-- starting where those steps leave you and assuming they've been done.
function Journey.Extend(reason, lockSteps)
    local plan = Journey.plan
    if not plan or #plan.steps == 0 then return Journey.Replan(reason) end
    if not (QCB.EnsureIndex and QCB.EnsureIndex()) then return false end
    lastReplan = GetTime()
    Journey.Update(true)
    local keep, assume = {}, { done = {}, accepted = {}, ready = {} }
    local doneKept, locked = 0, 0
    local lastPlace, lastZone = nil, QCB.PlayerZone()
    -- the last few steps you've done stay (for the Journey page), then the locked ones
    local doneTotal = 0
    for _, s in ipairs(plan.steps) do if s.done then doneTotal = doneTotal + 1 end end
    for _, s in ipairs(plan.steps) do
        if s.done then
            doneKept = doneKept + 1
            if doneTotal - doneKept < 20 or s.skipped then table.insert(keep, s) end -- skipped: always, to bring back
        elseif locked < (lockSteps or LOCKED) and s.kind ~= "train" then
            -- waiting steps (for a level, or a quest you skipped) stay where they are too, but the
            -- 12 locked steps are the ones you see
            table.insert(keep, s)
            if not s.waiting then locked = locked + 1 end
            if s.quest then
                if s.kind == "accept" then assume.accepted[s.quest] = true
                elseif s.kind == "objectives" then assume.ready[s.quest] = true
                elseif s.kind == "turnin" then assume.done[s.quest] = true end
            end
            if s.place then lastPlace = s.place end
            lastZone = s.toZone or s.zone or lastZone
        end
    end
    local ok, err = pcall(function()
        -- what the old route still had after the locked part (then your log and goals)
        local first = {}
        for _, s in ipairs(plan.steps) do if s.quest and not s.done then table.insert(first, s.quest) end end
        local startPos = lastPlace and QCB.Catchup.WorldPos(lastPlace) or nil
        local lockedIds = {}
        for _, ks in ipairs(keep) do if ks.quest and not ks.done then lockedIds[ks.quest] = true end end
        local part = MakePart(first, lockedIds, { assume = assume, startPos = startPos, startZone = lastZone })
        local tail, excluded = part.steps, part.excluded
        local tailFrom = #keep + 1
        -- a "reach level N" the kept steps already have isn't repeated
        local maxLevel = 0
        for _, s in ipairs(keep) do if s.kind == "level" and not s.done then maxLevel = math.max(maxLevel, s.level or 0) end end
        for _, s in ipairs(tail) do
            if not (s.kind == "level" and (s.level or 0) <= maxLevel) then table.insert(keep, s) end
        end
        local pulled = PullIntoPockets(keep, tailFrom)
        if pulled > 0 then Diary("pocket", ("%d quest(s) picked up on an earlier visit"):format(pulled)) end
        plan.steps = keep
        plan.excluded = excluded
        plan.extended = time()
        plan.level = UnitLevel("player")
        Diary("extend", ("%s: kept %d, planned %d more"):format(tostring(reason), locked, #tail))
    end)
    if not ok then
        Diary("error", "extend: " .. tostring(err))
        QCB.Print("Couldn't plan the rest of your journey: " .. tostring(err))
    end
    Journey.Update(true)
    Journey.PlaceTraining()
    NoteUnplanned(plan)
    Save()
    Journey.Update()
    return ok
end

-- After a /reload, relog or addon update: the route you had
function Journey.Resume()
    local saved = State().saved
    if type(saved) == "table" and type(saved.steps) == "table" and saved.version == PLAN_VERSION
        and #saved.steps > 0 and (QCB.EnsureIndex and QCB.EnsureIndex()) then
        Journey.plan = { steps = saved.steps, excluded = saved.excluded or {}, zones = saved.zones or {},
                         made = saved.made or time(), level = saved.level, unplanned = saved.unplanned or {},
                         reason = "resumed" }
        lastReplan = GetTime()
        Diary("resume", #saved.steps .. " steps")
        Journey.Update()
        return
    end
    Journey.Replan("login")
end

----------------------------------------------------------------------------------------------
-- 3) Following your progress
----------------------------------------------------------------------------------------------

local function Ready(id)
    if C_QuestLog.ReadyForTurnIn and C_QuestLog.ReadyForTurnIn(id) then return true end
    if C_QuestLog.IsComplete and C_QuestLog.IsComplete(id) then return true end
    return false
end

-- Is this step done right now?
local function StepDone(s, here)
    if s.skipped then return true end -- you skipped it (click its circle again to bring it back)
    local id = s.quest
    if s.kind == "accept" then return QCB.IsOnQuest(id) or QCB.IsCompleted(id) end
    if s.kind == "objectives" then return QCB.IsCompleted(id) or (QCB.IsOnQuest(id) and Ready(id)) end
    if s.kind == "turnin" then return QCB.IsCompleted(id) end
    if s.kind == "level" then return UnitLevel("player") >= s.level end
    if s.kind == "train" then return s.trained == true or s.reached == true end
    if s.kind == "fly" or s.kind == "travel" then
        if here == s.toZone then s.reached = true end
        return s.reached == true
    end
    return true
end

-- Steps that can't be done yet and must not hold up the route: training for a level you
-- don't have yet
local function Waiting(s, gated)
    if s.kind == "train" then return UnitLevel("player") < (s.level or 0) end
    if s.quest and Journey.plan and Journey.plan.blocked and Journey.plan.blocked[s.quest] then return true end
    if s.quest == nil then return false end
    -- mobs still above you: you can pick the quest up, its objectives and turn-in wait
    if gated[s.quest] == "mobs" then return s.kind ~= "accept" end
    return gated[s.quest] == true
end

-- Quests whose accept needs a higher level than you have: they wait (with their objectives and
-- turn-in) instead of showing as your step
local function LevelGated(plan)
    local gated, level = {}, UnitLevel("player")
    for _, s in ipairs(plan.steps) do
        if s.kind == "accept" and s.quest and not QCB.IsOnQuest(s.quest) and not QCB.IsCompleted(s.quest) then
            local q = QCB.quests and QCB.quests[s.quest]
            if q and (q.req or 0) > level then gated[s.quest] = true end
        end
    end
    -- objectives against mobs more than a level above you (unless they're done already)
    for _, s in ipairs(plan.steps) do
        local need = s.kind == "objectives" and s.quest
            and (s.needLevel or (QCB.ZoneGuide.MobNeed and QCB.ZoneGuide.MobNeed(s.quest))) or 0
        if s.kind == "objectives" and s.quest and not gated[s.quest] and need > level
            and not (C_QuestLog.IsComplete and C_QuestLog.IsComplete(s.quest)) then
            gated[s.quest] = "mobs"
        end
    end
    -- and the quests that need one of those first (the rest of the chain waits with it)
    local changed = next(gated) ~= nil
    while changed do
        changed = false
        for _, s in ipairs(plan.steps) do
            local id = s.kind == "accept" and s.quest
            -- ("mobs" only holds back the objectives: a quest whose earlier one waits, waits whole)
            local q = id and gated[id] ~= true and not QCB.IsOnQuest(id) and not QCB.IsCompleted(id) and QCB.quests and QCB.quests[id]
            if q then
                local wait = false
                for _, p in ipairs(q.preGroup or {}) do
                    if gated[p] and not QCB.IsCompleted(p) then wait = true end
                end
                if q.preSingle then
                    local open, blocked = false, false
                    for _, p in ipairs(q.preSingle) do
                        if QCB.IsCompleted(p) then open = true elseif gated[p] then blocked = true end
                    end
                    if blocked and not open then wait = true end
                end
                if wait then gated[id] = true; changed = true end
            end
        end
    end
    return gated
end

local current
function Journey.Current() return current end

-- The route check: an accept whose earlier quests are neither done nor handed in earlier in the
-- route can't happen (e.g. you abandoned the quest it needs). Such quests leave the route, and
-- quests that need them too, with a note in the diary. Runs on every update.
local function Repair(plan)
    -- quests waiting on one you skipped: they stay (and come back with it), they just wait
    local skipped = State().skipped or {}
    plan.blocked = {}
    local changed = true
    while changed do
        changed = false
        local turnedInBefore = {}
        for _, s in ipairs(plan.steps) do
            if s.kind == "accept" and s.quest and not s.skipped and not QCB.IsOnQuest(s.quest) and not QCB.IsCompleted(s.quest) then
                local q = QCB.quests and QCB.quests[s.quest]
                local function ok(p) return QCB.IsCompleted(p) or turnedInBefore[p] end
                local function held(p) return skipped[p] or plan.blocked[p] end
                local missing
                for _, p in ipairs(q and q.preGroup or {}) do
                    if not ok(p) then missing = p; break end
                end
                if not missing and q and q.preSingle then
                    local any = false
                    for _, p in ipairs(q.preSingle) do if ok(p) then any = true; break end end
                    if not any then
                        missing = q.preSingle[1]
                        for _, p in ipairs(q.preSingle) do if held(p) then missing = p end end
                    end
                end
                if missing and held(missing) then
                    if not plan.blocked[s.quest] then
                        plan.blocked[s.quest] = true
                        changed = true -- quests that need this one wait too (in any order)
                    end
                    missing = nil
                end
                -- what the game told us: the quest giver didn't offer it, it's removed, you're past it
                local can, why = ns.DB.CanTake(s.quest)
                if not missing and can == false then
                    Journey.RemoveQuest(s.quest)
                    Journey.Diary("dropped", ("%s: %s"):format(QCB.QuestName(s.quest), tostring(why)))
                    changed = true
                    break
                end
                if missing then
                    Journey.RemoveQuest(s.quest)
                    Journey.Diary("dropped", ("%s: needs %s, which isn't done or planned"):format(QCB.QuestName(s.quest), QCB.QuestName(missing)))
                    changed = true
                    break
                end
            end
            if s.kind == "turnin" and s.quest and not s.skipped and not plan.blocked[s.quest] then turnedInBefore[s.quest] = true end
        end
    end
end

local pendingFix
function Journey.Update(quiet)
    local plan = Journey.plan
    if not plan then return end
    Repair(plan)
    local here = QCB.PlayerZone()
    local steps = plan.steps
    -- a travel step counts as done once a quest step after it is done
    local laterDone = false
    for i = #steps, 1, -1 do
        local s = steps[i]
        if s.kind == "fly" or s.kind == "travel" then
            if laterDone then s.reached = true end
        elseif s.quest and StepDone(s, here) then
            laterDone = true
        end
    end
    local gated = LevelGated(plan)
    local left
    local function Walkthrough()
        current, left = nil, 0
        for i, s in ipairs(plan.steps) do
            s.done = StepDone(s, here)
            s.waiting = not s.done and Waiting(s, gated) or nil
            if not s.done and not s.waiting then
                current = current or i
                left = left + 1
            end
        end
    end
    Walkthrough()
    -- about to leave a valley, cave or camp while a quest there just opened up (the one you
    -- handed in unlocked it): pick it up before you go
    if current and current > 1 and QCB.ZoneGuide.PocketsAt then
        local ZG, C = QCB.ZoneGuide, QCB.Catchup
        -- every pocket a step is in (Spirit Rock is inside the Valley of Trials)
        local function pockets(s) return s and s.place and s.place.x and ZG.PocketsAt(C.WorldPos(s.place)) or {} end
        local function inside(s, P)
            for _, x in ipairs(pockets(s)) do if x == P then return true end end
            return false
        end
        -- where you are: the last step you finished (not the one before your current step: a
        -- step that waited for its mobs can come back as current further up the list)
        local prev
        for i = #plan.steps, 1, -1 do
            local s = plan.steps[i]
            if s.done and s.place and not s.skipped then prev = s; break end
        end
        local cur = plan.steps[current]
        -- the biggest place you're leaving: in it now, not with the next step
        local p
        if cur.place then
            for _, P in ipairs(pockets(prev)) do
                if not inside(cur, P) then p = P end
            end
        end
        if p then
            local level, moved = UnitLevel("player"), 0
            local j = current + 1
            while j <= #plan.steps do
                local a = plan.steps[j]
                local q = a.kind == "accept" and not a.done and a.quest and QCB.quests[a.quest]
                if q and (q.req or 0) <= level and QCB.Status(a.quest) == ST.AVAILABLE and inside(a, p) then
                    table.remove(plan.steps, j)
                    table.insert(plan.steps, current + moved, a)
                    moved = moved + 1
                    -- and what you do for it there (the objectives, handing it in), right after
                    local k = j + 1
                    while k <= #plan.steps do
                        local b = plan.steps[k]
                        if b.quest == a.quest and not b.done and not inside(b, p) then break end
                        if b.quest == a.quest and not b.done and inside(b, p)
                            and (b.kind == "objectives" or b.kind == "turnin") then
                            table.remove(plan.steps, k)
                            table.insert(plan.steps, current + moved, b)
                            moved = moved + 1
                        end
                        k = k + 1
                    end
                    Diary("pocket", ("%s: picked up before you leave %s"):format(QCB.QuestName(a.quest), p.name or "there"))
                end
                j = j + 1
            end
            if moved > 0 then Walkthrough() end
        end
    end
    -- training is up next but you're far from the trainer (the step at the trainer's camp was
    -- done out of order): it goes after the next step that takes you there
    local cs = current and plan.steps[current]
    if cs and cs.kind == "train" and cs.place then
        local C = QCB.Catchup
        local me, tp = C.PlayerWorldPos(), C.WorldPos(cs.place)
        local d = me and tp and C.Distance(me, tp)
        if d and d > 200 and d < 1e5 or (d and d >= 1e5) then
            Journey.PlaceTraining()
            Walkthrough()
        end
    end
    plan.left = left
    if quiet then return end
    if Journey.IsActive() and not pendingFix then
        -- a quest in your log that isn't in the route (you picked it up yourself, or the route
        -- lost it): fit it in after the locked steps
        local inRoute = InRoute(plan)
        local missing
        for _, id in ipairs(LogQuests()) do
            if not inRoute[id] and not State().skipped[id] and not (plan.unplanned and plan.unplanned[id]) then
                missing = id
                break
            end
        end
        if missing and GetTime() - lastReplan > 2 then
            pendingFix = true
            C_Timer.After(0.5, function()
                pendingFix = false
                Journey.Extend("in your log: " .. QCB.QuestName(missing))
            end)
        elseif left < MIN_AHEAD and GetTime() - lastReplan > REPLAN_COOLDOWN and not plan.exhausted then
            local before = left
            pendingFix = true
            C_Timer.After(0.2, function()
                pendingFix = false
                Journey.Extend("running low")
                if Journey.plan and (Journey.plan.left or 0) <= before then Journey.plan.exhausted = true end
            end)
        end
    end
    -- the saved route always is the route you see (abandoned quests, ticks, inserted training)
    if Journey.IsActive() then Save() end
    if Journey.OnChanged then Journey.OnChanged() end
end

function Journey.Start()
    -- starting it on purpose means this character levels with the journey
    if QCB.UseJourney and not QCB.UseJourney() then QCB.SetGuideMode("journey", true) end
    State().active = true
    -- the spells of the level you start at count as learned (we can't know otherwise)
    if State().trainedLevel == nil then State().trainedLevel = UnitLevel("player") end
    Journey.Replan("start")
    if Journey.ShowTracker then Journey.ShowTracker(true) end
    local plan = Journey.plan
    if plan and #plan.steps == 0 then
        QCB.Print("No quests to plan from here right now. Try again after you level up or move to another zone.")
    elseif plan then
        local names = {}
        for _, z in ipairs(plan.zones or {}) do table.insert(names, QCB.ZoneName(z)) end
        QCB.Print(("Journey started: %d steps in %s."):format(#plan.steps, table.concat(names, ", ")))
    end
end

function Journey.Pause()
    State().active = false
    if Journey.ShowTracker then Journey.ShowTracker(false) end
    Diary("pause")
    QCB.Print("Journey paused. /qw journey starts it again.")
end

-- Take a quest out of the route, all its steps (nothing else moves)
local function RemoveQuest(questId)
    local plan = Journey.plan
    if not plan then return end
    local kept = {}
    for _, s in ipairs(plan.steps) do
        if s.quest ~= questId then table.insert(kept, s) end
    end
    plan.steps = kept
end
Journey.RemoveQuest = RemoveQuest

-- Leave a quest out of your journey (until you put it back)
function Journey.Skip(questId)
    if not questId then return end
    State().skipped[questId] = true
    RemoveQuest(questId)
    if Journey.plan and Journey.plan.unplanned then Journey.plan.unplanned[questId] = nil end
    Journey.PlaceTraining()
    Diary("leave out", QCB.QuestName(questId))
    QCB.Print(("Left out of your journey: %s."):format(QCB.QuestName(questId)))
    Save()
    Journey.Update()
end

-- A step in a few words (diary, history, undo)
function Journey.StepLabel(s)
    if not s then return "" end
    local q = s.quest and QCB.QuestName(s.quest)
    if s.kind == "accept" then return "Accept " .. q end
    if s.kind == "turnin" then return "Turn in " .. q end
    if s.kind == "objectives" then return q .. " (objectives)" end
    if s.kind == "train" then return "Train new spells" end
    if s.kind == "travel" then return "Travel to " .. tostring(QCB.ZoneName(s.toZone)) end
    if s.kind == "fly" then return "Fly to " .. tostring(s.dest or QCB.ZoneName(s.toZone)) end
    if s.kind == "level" then return "Reach level " .. tostring(s.level) end
    return s.kind or ""
end

-- What skipping a step does (the circle's tooltip)
function Journey.SkipMeaning(s)
    if not s then return "" end
    if s.kind == "accept" and not (s.quest and QCB.IsOnQuest(s.quest)) then
        return "The quest is left out of your journey, with its later steps."
    elseif s.kind == "turnin" then
        return "The quest stays in your log but leaves the route until you bring it back."
    elseif s.kind == "objectives" then
        return "Moves on to handing it in."
    elseif s.kind == "train" then
        return "No training until your next level."
    end
    return "Marks it done."
end

-- Skip one step (its circle). Skipped steps stay in the route, marked: click again to bring
-- them back where they were.
local lastSkip
function Journey.SkipStep(s)
    local plan = Journey.plan
    if not (plan and s) or s.done then return end
    local whole = s.quest and ((s.kind == "accept" and not QCB.IsOnQuest(s.quest)) or s.kind == "turnin")
    if whole then
        State().skipped[s.quest] = true
        for _, x in ipairs(plan.steps) do
            if x.quest == s.quest and not x.done then x.skipped = true end
        end
    else
        s.skipped = true
        if s.kind == "train" then State().trainSkipped = UnitLevel("player") end
    end
    lastSkip = { step = s, time = GetTime() }
    Diary("skipped", Journey.StepLabel(s))
    Save()
    if whole then
        -- your choice changes the plan: the open route is planned again from here (the lock is
        -- only for the automatic planner); what you've done and skipped stays
        Journey.Extend("skipped " .. (QCB.QuestName(s.quest) or ""), 0)
    else
        Journey.Update()
    end
end

function Journey.UnskipStep(s)
    local plan = Journey.plan
    if not (plan and s and s.skipped) then return end
    local whole = s.quest and State().skipped[s.quest]
    if whole then
        State().skipped[s.quest] = nil
        for _, x in ipairs(plan.steps) do
            if x.quest == s.quest then x.skipped = nil end
        end
    else
        s.skipped = nil
    end
    if s.quest then
        -- planned again meanwhile (a goal, a new plan): one of each step; the one you brought
        -- back stays, and of the others the first
        local seen, out = {}, {}
        for _, x in ipairs(plan.steps) do
            local mine = x.quest == s.quest and not x.done and not x.skipped
            if mine and x.kind == s.kind then
                if x == s then table.insert(out, x) end
            elseif mine then
                if not seen[x.kind] then seen[x.kind] = true; table.insert(out, x) end
            else
                table.insert(out, x)
            end
        end
        plan.steps = out
    end
    if s.kind == "train" then State().trainSkipped = nil end
    if lastSkip and lastSkip.step == s then lastSkip = nil end
    Diary("brought back", Journey.StepLabel(s))
    Save()
    if whole then
        -- it's back where it was; the quests that need it come back after it
        Journey.Extend("brought back " .. (QCB.QuestName(s.quest) or ""))
    else
        Journey.Update()
    end
end

-- The step you skipped in the last few seconds (for "Undo")
function Journey.RecentSkip(seconds)
    if lastSkip and GetTime() - lastSkip.time <= (seconds or 10) and lastSkip.step.skipped then return lastSkip.step end
    return nil
end

-- The steps you've finished or skipped, newest first (up to n)
function Journey.History(n)
    local out = {}
    local plan = Journey.plan
    if not plan then return out end
    for i = (Journey.Current() or (#plan.steps + 1)) - 1, 1, -1 do
        local s = plan.steps[i]
        if s.done and (s.quest or s.kind == "train" or s.skipped) then
            table.insert(out, s)
            if #out >= (n or 8) then break end
        end
    end
    return out
end

function Journey.ClearSkipped()
    if Journey.plan then
        for _, x in ipairs(Journey.plan.steps) do if x.quest and State().skipped[x.quest] then x.skipped = nil end end
    end
    wipe(State().skipped)
    Diary("put back", "all")
    Journey.Extend("put back")
end

-- You move a quest: "next" = right now, "later" = after the next LOCKED steps. Its remaining
-- steps move together (accept, objectives, turn-in in their order). Quests it needs first, or
-- that need it, keep their order: when that's not possible, it says why and nothing moves.
function Journey.MoveQuest(questId, where)
    local plan = Journey.plan
    if not (plan and questId) then return end
    Journey.Update(true)
    local mine, rest = {}, {}
    for _, s in ipairs(plan.steps) do
        if s.quest == questId and not s.done then table.insert(mine, s) else table.insert(rest, s) end
    end
    if #mine == 0 then return end
    local q = QCB.quests[questId]
    local function openSteps(id)
        for _, s in ipairs(rest) do if s.quest == id and not s.done then return true end end
        return false
    end
    -- first open step in the rest
    local first = #rest + 1
    for i, s in ipairs(rest) do if not s.done then first = i; break end end
    local at
    if where == "next" then
        if q and mine[1].kind == "accept" then
            for _, list in ipairs({ q.preGroup or {}, q.preSingle or {} }) do
                for _, p in ipairs(list) do
                    if not QCB.IsCompleted(p) and openSteps(p) then
                        QCB.Print(("%s needs %s first. Move that one first."):format(QCB.QuestName(questId), QCB.QuestName(p)))
                        return
                    end
                end
            end
        end
        at = first
    else
        local n = 0
        at = #rest + 1
        for i = first, #rest do
            if not rest[i].done then
                n = n + 1
                if n > LOCKED then at = i; break end
            end
        end
        -- quests that need this one must stay after it
        for i = first, at - 1 do
            local o = rest[i].quest and QCB.quests[rest[i].quest]
            if o and rest[i].kind == "accept" then
                for _, list in ipairs({ o.preGroup or {}, o.preSingle or {} }) do
                    for _, p in ipairs(list) do
                        if p == questId then at = i; break end
                    end
                end
            end
        end
    end
    for k, s in ipairs(mine) do table.insert(rest, at + k - 1, s) end
    plan.steps = rest
    Journey.PlaceTraining()
    Diary(where == "next" and "do next" or "do later", QCB.QuestName(questId))
    Save()
    Journey.Update()
end

----------------------------------------------------------------------------------------------
-- Your goals: a quest you want (for a reward, a bag, a chain) added to the journey with the
-- quests it needs first. "fits": planned after the locked steps where the route suits it best.
-- "next": right now, from where you stand (your own choice, so it may change the next steps).
--  State().goals[questId] = { mode, item, added }
----------------------------------------------------------------------------------------------

local function Goals()
    local s = State()
    s.goals = s.goals or {}
    return s.goals
end
Journey.Goals = Goals

-- The quests your goals need, in order: each goal's path that isn't done yet
function Journey.GoalQuests()
    local out, seen = {}, {}
    for qid in pairs(Goals()) do
        if QCB.IsCompleted(qid) then
            Goals()[qid] = nil
        else
            for _, id in ipairs(QCB.UnlockPath(qid) or { qid }) do
                if not seen[id] and not QCB.IsCompleted(id) then seen[id] = true; table.insert(out, id) end
            end
        end
    end
    return out
end

function Journey.IsGoal(questId) return questId ~= nil and Goals()[questId] ~= nil end

-- Is this quest on your route? Returns how many steps ahead its first open step is (1 = the
-- step you're on), or nil. Waiting steps count too (they come when you can do them).
function Journey.PlannedStep(questId)
    local plan, cur = Journey.plan, Journey.Current()
    if not (questId and plan and Journey.IsActive()) then return nil end
    local n = 0
    for i, s in ipairs(plan.steps) do
        if not s.done and not s.skipped then
            if not cur or i >= cur then n = n + 1 end
            if s.quest == questId then return math.max(n, 1) end
        end
    end
    return nil
end

function Journey.AddGoal(questId, mode, itemId)
    if not questId then return end
    if QCB.IsCompleted(questId) then QCB.Print(("You've already done %s."):format(QCB.QuestName(questId))); return end
    if not QCB.UnlockPath(questId) then
        local _, why = QCB.FindBlocker(questId)
        QCB.Print(("%s can't be unlocked from here%s."):format(QCB.QuestName(questId), why and (": " .. why) or ""))
        return
    end
    State().skipped[questId] = nil
    Goals()[questId] = { mode = mode or "fits", item = itemId, added = time() }
    Diary("goal", ("%s (%s)"):format(QCB.QuestName(questId), mode or "fits"))
    if not Journey.IsActive() then
        Journey.Start()
    elseif mode == "next" then
        -- plan just this goal's quests from where you stand and put them first
        local ids = {}
        for _, id in ipairs(QCB.UnlockPath(questId) or { questId }) do
            if not QCB.IsCompleted(id) then table.insert(ids, id) end
        end
        local ok, steps, excl = pcall(QCB.ZoneGuide.PlanSteps, ids)
        -- left out (an elite you'd need a group for...): say why, and list it with the reason
        if ok and Journey.plan and type(excl) == "table" then
            Journey.plan.excluded = Journey.plan.excluded or {}
            for _, e in ipairs(excl) do
                table.insert(Journey.plan.excluded, e)
                if e.id == questId then
                    QCB.Print(("%s can't go in your journey yet: %s."):format(QCB.QuestName(questId), e.reason or "?"))
                end
            end
        end
        if ok and Journey.plan then
            local set = {}
            for _, id in ipairs(ids) do set[id] = true end
            local rest = {}
            for _, s in ipairs(Journey.plan.steps) do
                if not (s.quest and set[s.quest]) then table.insert(rest, s) end
            end
            Journey.Update(true)
            local at = #rest + 1
            for i, s in ipairs(rest) do if not s.done then at = i; break end end
            for k, s in ipairs(steps) do table.insert(rest, at + k - 1, s) end
            Journey.plan.steps = rest
            Journey.PlaceTraining() -- the goal moved what comes after: training goes where it fits again
            Journey.Update()
        end
    else
        Journey.Extend("goal " .. QCB.QuestName(questId))
    end
    local item = itemId and ((C_Item and C_Item.GetItemNameByID and C_Item.GetItemNameByID(itemId)) or ("item " .. itemId))
    QCB.Print(("Added to your journey: %s%s%s."):format(QCB.QuestName(questId), item and (" for " .. item) or "",
        mode == "next" and ", starting now" or ", where it fits your route"))
end

function Journey.RemoveGoal(questId)
    Goals()[questId] = nil
    Diary("goal removed", QCB.QuestName(questId))
    Journey.Update()
end

-- Text for a step, plus the progress of its objectives
function Journey.StepText(s)
    local name = s.quest and ("|cffffd100" .. QCB.QuestName(s.quest) .. "|r") or ""
    if s.kind == "accept" then
        if s.fromItem then
            local from = s.mobs and #s.mobs > 0 and (" from |cffff7060" .. table.concat(s.mobs, ", ") .. "|r") or ""
            return ("Loot |cff7db8ff%s|r%s, use it: %s"):format(s.fromItem, from, name)
        end
        local need = s.object and QCB.StartNeedsItem and QCB.StartNeedsItem(s.quest)
        if need and not need.have then
            return ("Get |cff7db8ff%s|r%s, then accept %s"):format(need.name, need.from and (" (" .. need.from .. ")") or "", name)
        end
        return ("Accept %s%s"):format(name, s.who and ("  |cff9c8f76" .. s.who .. "|r") or "")
    elseif s.kind == "objectives" then
        local progress
        if s.quest and C_QuestLog.GetQuestObjectives then
            local objs = C_QuestLog.GetQuestObjectives(s.quest)
            for _, o in ipairs(type(objs) == "table" and objs or {}) do
                if not o.finished and o.text and o.text ~= "" then progress = o.text; break end
            end
        end
        if progress then return ("%s  |cff9c8f76%s|r"):format(progress, QCB.QuestName(s.quest)) end
        if s.mobs and #s.mobs > 0 then
            return ("Kill |cffff7060%s|r  |cff9c8f76%s|r"):format(table.concat(s.mobs, ", "), QCB.QuestName(s.quest))
        end
        if s.things and #s.things > 0 then
            return ("Loot/use |cff7db8ff%s|r  |cff9c8f76%s|r"):format(table.concat(s.things, ", "), QCB.QuestName(s.quest))
        end
        if s.text and s.text ~= "" then return ("%s  |cff9c8f76%s|r"):format(s.text, QCB.QuestName(s.quest)) end
        return "Do " .. name
    elseif s.kind == "turnin" then
        return ("Turn in %s%s"):format(name, s.who and ("  |cff9c8f76" .. s.who .. "|r") or "")
    elseif s.kind == "fly" then
        return ("Fly to %s  |cff9c8f76%s|r"):format(s.dest or "?", QCB.ZoneName(s.toZone))
    elseif s.kind == "travel" then
        return ("Travel to %s%s"):format(QCB.ZoneName(s.toZone), s.hint and ("  |cff9c8f76" .. s.hint .. "|r") or "")
    elseif s.kind == "train" then
        return ("Train new spells at %s  |cff9c8f76level %d|r"):format(s.who or "your class trainer", s.level)
    elseif s.kind == "level" then
        return ("Reach level %d  |cff9c8f76kill mobs on the way|r"):format(s.level)
    end
    return "?"
end

-- Where the step happens (zone, x, y in 0-100), or nil
function Journey.StepPlace(s) return s and s.place end

----------------------------------------------------------------------------------------------
-- Events
----------------------------------------------------------------------------------------------

-- You picked a quest up before the route got there (A Peon's Burden from Ukor on the road), or
-- finished its objectives on the way: hand it in on the first visit you already make near its
-- NPC, instead of where it was planned. Never before its own objectives.
local FIT_NEAR = 100 -- yards walking
function Journey.FitEarly(questId)
    local plan = Journey.plan
    if not (plan and questId) then return false end
    Journey.Update(true)
    local cur = Journey.Current()
    if not cur then return false end
    local steps = plan.steps
    local ti, oi
    for i, s in ipairs(steps) do
        if s.quest == questId and not s.done then
            if s.kind == "turnin" then ti = i elseif s.kind == "objectives" then oi = i end
        end
    end
    if not ti or not steps[ti].place then return false end
    local ZG, C = QCB.ZoneGuide, QCB.Catchup
    local target = C.WorldPos(steps[ti].place)
    if not target then return false end
    local from = oi and (oi + 1) or cur
    for i = from, ti - 1 do
        local s = steps[i]
        if not s.done and s.place and s.place.x then
            local p = C.WorldPos(s.place)
            local d = p and ((ZG.Walk and ZG.Walk(p, target)) or C.Distance(p, target))
            if d and d <= FIT_NEAR then
                local t = table.remove(steps, ti)
                table.insert(steps, i + 1, t)
                Journey.Diary("fitted", ("%s: handed in at step %d, a visit you already make"):format(QCB.QuestName(questId), i + 1))
                return true
            end
        end
    end
    return false
end

local readySeen = {}
local ev = CreateFrame("Frame")
for _, e in ipairs({ "QUEST_ACCEPTED", "QUEST_TURNED_IN", "QUEST_REMOVED", "QUEST_LOG_UPDATE", "PLAYER_LEVEL_UP",
                     "ZONE_CHANGED_NEW_AREA", "PLAYER_ENTERING_WORLD", "TRAINER_SHOW", "TRAINER_CLOSED",
                     "LEARNED_SPELL_IN_TAB" }) do pcall(ev.RegisterEvent, ev, e) end

-- Training is done when nothing you can learn at your level is missing (with the trainer's list),
-- or when you opened the trainer (without it)
local function MarkTrained(why)
    if not Journey.plan then return end
    local changed = false
    for _, s in ipairs(Journey.plan.steps) do
        if s.kind == "train" and not s.done and UnitLevel("player") >= (s.level or 0) then s.trained = true; changed = true end
    end
    State().trainedLevel = UnitLevel("player")
    Journey.plan.trainHint, Journey.plan.trainSpells = nil, nil
    if changed then Journey.Diary("trained", "level " .. UnitLevel("player") .. (why and (", " .. why) or "")) end
end
local pendingUpdate
ev:SetScript("OnEvent", function(_, event, a1, a2)
    if not QuestweaverDB then return end
    if event == "PLAYER_ENTERING_WORLD" then
        if (a1 or a2) and Journey.IsActive() then -- login or /reload
            -- resume after login, once the quest log is there
            C_Timer.After(3, function()
                if Journey.IsActive() then Journey.Resume(); if Journey.ShowTracker then Journey.ShowTracker(true) end end
            end)
        end
        return
    end
    -- a class trainer (not a profession trainer): learn its list; without one, opening it counts
    local classTrainer = (event == "TRAINER_SHOW" or event == "TRAINER_CLOSED") and not (IsTradeskillTrainer and IsTradeskillTrainer())
    if event == "TRAINER_SHOW" and classTrainer then
        local scanned = Journey.ScanTrainer()
        if not scanned and not Journey.SpellsToLearn(UnitLevel("player")) then State().trainedLevel = UnitLevel("player") end
    end
    if not Journey.IsActive() or not Journey.plan then return end
    if event == "TRAINER_SHOW" or event == "TRAINER_CLOSED" or event == "LEARNED_SPELL_IN_TAB" then
        if (event == "TRAINER_SHOW" or event == "TRAINER_CLOSED") and not classTrainer then return end
        local todo = Journey.SpellsToLearn(UnitLevel("player"))
        if todo == nil then
            if event == "TRAINER_SHOW" then MarkTrained() end -- no list: opening the trainer counts
        elseif #todo == 0 then
            MarkTrained("nothing left to learn")
        elseif event == "TRAINER_CLOSED" then
            Journey.Diary("training", ("%d spell(s) still to learn"):format(#todo))
        end
        Journey.PlaceTraining()
        Journey.Update()
        return
    end
    if event == "PLAYER_LEVEL_UP" then
        -- new quests may have opened up: plan them after the locked steps; training if it's due
        local level = a1
        C_Timer.After(1.5, function()
            if not Journey.plan then return end
            Journey.plan.exhausted = nil
            Journey.Diary("level up", tostring(level))
            Journey.Extend("level " .. tostring(level))
        end)
        return
    end
    if event == "QUEST_ACCEPTED" then
        -- picked up before the route got there: fit its hand-in into a visit you already make
        local id = type(a2) == "number" and a2 > 0 and a2 or a1
        local cur = Journey.Current()
        local early = false
        for i, s in ipairs(Journey.plan.steps) do
            if s.quest == id and s.kind == "accept" and not s.done and cur and i > cur then early = true end
        end
        if early then
            C_Timer.After(0.5, function()
                if Journey.FitEarly(id) then Journey.Update() end
            end)
        end
    end
    if event == "QUEST_LOG_UPDATE" then
        -- objectives finished on the way (not the step you were on): same
        local cur = Journey.Current()
        for i, s in ipairs(Journey.plan.steps) do
            if s.kind == "objectives" and s.quest and not s.done and not readySeen[s.quest] and cur and i > cur
                and QCB.IsOnQuest(s.quest) and C_QuestLog.IsComplete and C_QuestLog.IsComplete(s.quest) then
                readySeen[s.quest] = true
                local id = s.quest
                C_Timer.After(0.5, function() if Journey.FitEarly(id) then Journey.Update() end end)
            end
        end
    end
    if event == "QUEST_REMOVED" then
        -- abandoned (not handed in): its steps leave the route, nothing else moves
        local id = a1
        C_Timer.After(0.5, function()
            if type(id) == "number" and Journey.plan and not QCB.IsCompleted(id) and not QCB.IsOnQuest(id) then
                Journey.RemoveQuest(id)
                Journey.Diary("abandoned", QCB.QuestName(id))
                Journey.Update()
            end
        end)
    end
    if pendingUpdate then return end
    pendingUpdate = true
    C_Timer.After(0.3, function() pendingUpdate = false; Journey.Update() end)
end)

----------------------------------------------------------------------------------------------
-- Optional automation (each off unless you turn it on in settings; hold Shift to skip it once):
-- accept the quests your journey plans, turn them in (when there's no reward to choose), and
-- take the flight your journey plans when you open the flight map. Only while a journey is on.
----------------------------------------------------------------------------------------------

-- Is this quest's accept / turn-in in the journey's remaining steps?
local function Planned(id, kind)
    local plan = Journey.plan
    if not (id and plan and Journey.IsActive()) then return false end
    for _, s in ipairs(plan.steps) do
        if s.quest == id and s.kind == kind and not s.done then return true end
    end
    return false
end

local function PlannedByTitle(title, kind)
    local plan = Journey.plan
    if not (title and plan and Journey.IsActive()) then return nil end
    for _, s in ipairs(plan.steps) do
        if s.quest and s.kind == kind and not s.done and QCB.QuestName(s.quest) == title then return s.quest end
    end
    return nil
end

local function On(key) return QCB.db and QCB.db[key] == true and Journey.IsActive() and not IsShiftKeyDown() end

local auto = CreateFrame("Frame")
for _, e in ipairs({ "QUEST_DETAIL", "QUEST_PROGRESS", "QUEST_COMPLETE", "GOSSIP_SHOW", "QUEST_GREETING", "TAXIMAP_OPENED" }) do
    auto:RegisterEvent(e)
end
auto:SetScript("OnEvent", function(_, event)
    if not QuestweaverDB then return end
    if event == "QUEST_DETAIL" then
        local id = GetQuestID and GetQuestID()
        if On("autoAccept") and Planned(id, "accept") then AcceptQuest() end
    elseif event == "QUEST_PROGRESS" then
        local id = GetQuestID and GetQuestID()
        if On("autoTurnIn") and Planned(id, "turnin") and IsQuestCompletable() then CompleteQuest() end
    elseif event == "QUEST_COMPLETE" then
        local id = GetQuestID and GetQuestID()
        if On("autoTurnIn") and Planned(id, "turnin") then
            local choices = GetNumQuestChoices and GetNumQuestChoices() or 0
            if choices <= 1 then
                -- nothing to choose: take the reward. With a choice, you pick.
                if not pcall(GetQuestReward, choices == 1 and 1 or nil) then pcall(GetQuestReward, 1) end
            end
        end
    elseif event == "GOSSIP_SHOW" then
        if not C_GossipInfo then return end
        if On("autoTurnIn") and C_GossipInfo.GetActiveQuests then
            for _, q in ipairs(C_GossipInfo.GetActiveQuests() or {}) do
                if q.isComplete and Planned(q.questID, "turnin") then C_GossipInfo.SelectActiveQuest(q.questID); return end
            end
        end
        if On("autoAccept") and C_GossipInfo.GetAvailableQuests then
            for _, q in ipairs(C_GossipInfo.GetAvailableQuests() or {}) do
                if Planned(q.questID, "accept") then C_GossipInfo.SelectAvailableQuest(q.questID); return end
            end
        end
    elseif event == "QUEST_GREETING" then
        if On("autoTurnIn") and GetNumActiveQuests then
            for i = 1, GetNumActiveQuests() do
                local title, complete = GetActiveTitle(i)
                if complete and PlannedByTitle(title, "turnin") then SelectActiveQuest(i); return end
            end
        end
        if On("autoAccept") and GetNumAvailableQuests then
            for i = 1, GetNumAvailableQuests() do
                if PlannedByTitle(GetAvailableTitle(i), "accept") then SelectAvailableQuest(i); return end
            end
        end
    elseif event == "TAXIMAP_OPENED" then
        if not On("autoFlight") then return end
        local cur = Journey.Current()
        local s = cur and Journey.plan.steps[cur]
        if not (s and s.kind == "fly" and s.dest and NumTaxiNodes) then return end
        local want = s.dest:lower()
        C_Timer.After(0.2, function()
            for i = 1, NumTaxiNodes() do
                local name = TaxiNodeName(i)
                if type(name) == "string" and name:lower():find(want, 1, true) and TaxiNodeGetType(i) == "REACHABLE" then
                    QCB.Print(("Flying to %s."):format(s.dest))
                    TakeTaxiNode(i)
                    return
                end
            end
        end)
    end
end)
