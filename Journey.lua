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
-- At the top level you choose the zone, so the plan takes (nearly) all of it: 32 of Mount Hyjal's
-- hundred quests, best XP first, were mostly later parts of chains whose first quest didn't fit
local MAX_CHOSEN = 100
local STAY_BONUS = 1.35    -- keep questing where you are unless elsewhere is clearly better
-- capital cities (area ids): Stormwind, Ironforge, Darnassus, Orgrimmar, Thunder Bluff, Undercity
local CAPITALS = { [1519] = true, [1537] = true, [1657] = true, [1637] = true, [1638] = true, [1497] = true }
local MIX_SHARE = 0.6      -- a neighbouring zone this close to the best one is mixed in
-- another continent counts for this share of its score: you stay on your continent until the
-- other one is clearly better (the hand-made Forever guides cross 16-19 times from 1 to 60; the
-- 1-60 test runs cross 10-24 times). The offline tests can try other values (QW_AWAY).
-- One continent at a time: you stay on yours while it still has this many quests for your
-- level (cities not counted); then the journey crosses to the one with the most.
local STAY_WORK = 20
-- "Plan again" in a zone with this many quests for you: those first, before any other zone
local HERE_WORK = 3
local MAX_ZONES = 3 -- zones in one plan
local STRONG_OFF = os and os.getenv and tonumber(os.getenv("QW_STRONG") or "")
local SPARE = (os and os.getenv and tonumber(os.getenv("QW_SPARE") or "")) or 1
local FOREIGN_HOME = (os and os.getenv and tonumber(os.getenv("QW_FHOME") or "")) or 0.5
local LEAD_MIN = (os and os.getenv and tonumber(os.getenv("QW_LEADMIN") or "")) or 4 -- quests a zone needs to lead a plan
local SETTLE = (os and os.getenv and tonumber(os.getenv("QW_SETTLE") or "")) or 2 -- levels you stay after crossing the sea
local SETTLE_WORK = 8 -- unless there are fewer quests than this to do now
local EASIER = (os and os.getenv and tonumber(os.getenv("QW_EASIER") or "")) or 0.4 -- of the best zone's score
local LOW_BY = (os and os.getenv and tonumber(os.getenv("QW_LOWBY") or "")) or 5 -- a quest this many levels below you isn't picked for you (hand-made guides: 1 in 10)
local BETTER_MIN = 8 -- a zone needs this many quests to count as better than the one you're in
local MAX_ACCEPT_ONLY = 4  -- quests picked up for the other continent in one plan
local AWAY_FACTOR = (os and os.getenv and tonumber(os.getenv("QW_AWAY") or "")) or 0.6
-- From level 20 (when the hand-made guides start switching every few levels): a plan that makes
-- you grind within GRIND_SOON steps is compared with one on the other continent (a night elf
-- hunter stayed in Kalimdor 40-60 and ground 18 levels while the Plaguelands waited).
-- CROSS_RATIO (cross whenever the other side has that many times more work) was tried at 1.5:
-- 3 points less agreement with RestedXP's guides and no less grinding, so it is off.
local CROSS_RATIO = (os and os.getenv and tonumber(os.getenv("QW_CROSSRATIO") or "")) or nil
local CROSS_FROM = (os and os.getenv and tonumber(os.getenv("QW_CROSSFROM") or "")) or 20
local GRIND_SOON = (os and os.getenv and tonumber(os.getenv("QW_GRINDSOON") or "")) or 30
if GRIND_SOON == 0 then GRIND_SOON = nil end
local FLIP_WAIT = (os and os.getenv and tonumber(os.getenv("QW_FLIPWAIT") or "")) or 2 -- levels before it may send you back
local NO_BEHIND = os and os.getenv and os.getenv("QW_NOBEHIND") -- (offline tests only)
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

-- Mobs a level or two below you are the ones to fight; stronger ones make a zone worth less (the owner,
-- 2026-12-31: 27s and 28s in Ashenvale at 25)
local COMFORT_OFF = os and os.getenv and os.getenv("QW_NOCOMFORT")
local function Comfort(id, level)
    if COMFORT_OFF then return 1 end
    local f = level >= 10 and QCB.ZoneGuide.FightLevel(id)
    local d = f and f - level or -1
    -- (and well below you they pay little: a level 18 quest at 25)
    if d <= -4 then return (d == -4 and 0.85) or (d == -5 and 0.65) or 0.35 end
    return (d < 0 and 1) or (d == 0 and 0.85) or (d == 1 and 0.55) or (d == 2 and 0.3) or 0.15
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

-- The quests in your log with their next part in this zone (mobs, or the one who takes it back) that
-- you can do now. kept: quests in steps that stay as they are, done by then.
local function LogHere(zone, kept)
    local C, ZG = QCB.Catchup, QCB.ZoneGuide
    local level, out, n = UnitLevel("player"), {}, 0
    local green = GetQuestGreenRange and GetQuestGreenRange() or 8
    for id, q in pairs(zone and QCB.quests or {}) do
        if QCB.IsOnQuest(id) and not (kept and kept[id]) and not State().skipped[id] then
            local ready = (C_QuestLog.ReadyForTurnIn and C_QuestLog.ReadyForTurnIn(id))
                or (C_QuestLog.IsComplete and C_QuestLog.IsComplete(id))
            local loc, count
            if not ready then
                local _
                loc, _, count = C.ObjectiveInfo(id, q.zone)
                if (count or 0) == 0 then loc = nil end
            end
            loc = loc or C.EndLoc(id, q.zone)
            local z = loc and loc.zone
            local can = ready or (level - QuestLevel(id) <= green and not ZG.EliteFor(id, level) and (not ZG.MobNeed or ZG.MobNeed(id) <= level))
            if z and can and (QCB.ParentZone(z) or z) == zone and not PlaceOffContinent(id, ContOf(zone)) then
                out[id], n = true, n + 1
            end
        end
    end
    return out, n
end

-- The quests the next plan is made of. Returns ids, chosen zones, and the zone scores.
-- avoid: quests to leave out (a plan made of them came out empty); flip: go to the other
-- continent (this one has nothing left that can be planned); fromPos/fromZone: where the steps
-- kept before this part leave you (Extend), instead of where you stand; kept: the quests of those
-- steps; leave: cross even with quests in your log to do here. The last result: those quests, when
-- the plan is only this zone, to finish them before crossing.
function Journey.Pick(avoid, flip, peek, fromPos, fromZone, kept, leave)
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
    -- Left out below, but doable: they still count for staying on this continent (without them the sea was
    -- crossed twice as often: 485 times in the 18 long runs instead of 274)
    local spare = {}
    local function Spare(id)
        local c = pool[id] == ST.AVAILABLE and not CAPITALS[QCB.quests[id].zone] and ContOf(QCB.quests[id].zone)
        if c and SPARE > 0 then spare[c] = (spare[c] or 0) + SPARE end
    end
    -- Quests 5 or more levels below you: out, unless they lead to at least two at your level for
    -- each low one on the way (Goblin Invaders, 19, opens four, behind four low ones: not worth it), or there's hardly
    -- anything else on this continent (Stolen Silver, 18, the end of its chain, at 25: the owner, 2026-12-31).
    -- Class quests stay.
    if level >= 12 and not Journey.Manual() then
        local low, need, cont, left = {}, {}, ContOf(fromZone or QCB.PlayerZone()), 0
        for id, st in pairs(pool) do
            local class = get(ns.DB.Quest, "requiredClasses", id)
            local lv = math.max(QuestLevel(id), QCB.ZoneGuide.MobLevel and QCB.ZoneGuide.MobLevel(id) or 0)
            if level - lv >= LOW_BY and not (type(class) == "number" and class ~= 0) then low[id] = true
            elseif st == ST.AVAILABLE and ContOf(QCB.quests[id].zone) == cont then left = left + 1 end
        end
        local function mark(id, seen, id0)
            local q = QCB.quests[id]
            for _, l in ipairs({ q and q.preGroup or {}, q and q.preSingle or {} }) do
                for _, x in ipairs(l) do
                    if pool[x] and not seen[x] then
                        seen[x] = true
                        need[x] = (need[x] or 0) + (low[id0] and -2 or 1)
                        mark(x, seen, id0)
                    end
                end
            end
        end
        for id in pairs(pool) do mark(id, {}, id) end
        for id in pairs(left >= BETTER_MIN and low or {}) do
            if (need[id] or 0) < 2 then Spare(id); pool[id] = nil end -- (itself is one of the low ones)
        end
    end
    -- Mobs up to your own level; only when this continent has too little of that, up to three above.
    -- (Locked ones two: you'll have grown by then. Below 10 and at the top level: as they come.)
    local strong = {} -- the fights left out, by zone: how strong it is there
    if level >= 10 and not Journey.Manual() then
        local fight, cont, nAt = {}, ContOf(fromZone or QCB.PlayerZone()), { [0] = 0, 0, 0, 0 }
        for id, st in pairs(pool) do
            fight[id] = QCB.ZoneGuide.FightLevel(id) or 0
            -- (another race's starting zone doesn't make it enough: its easy quests emptied the Barrens for an orc at 12)
            if st == ST.AVAILABLE and ContOf(QCB.quests[id].zone) == cont and not QCB.ZoneGuide.IsForeignHome(QCB.quests[id].zone) then
                for d = 0, 3 do if fight[id] <= level + d then nAt[d] = nAt[d] + 1 end end
            end
        end
        local above = STRONG_OFF or (nAt[0] >= STAY_WORK and 0) or (nAt[1] >= STAY_WORK and 1)
            or (nAt[2] >= STAY_WORK and 2) or 3
        -- (below 20 and at the end a zone is made of quests a level or two above you: the Barrens at 12, Winterspring at 58)
        if not STRONG_OFF and (level < 20 or level >= 55) then above = math.max(above, 2) end
        for id, f in pairs(fight) do
            if f > level + math.max(above, pool[id] == ST.LOCKED and 2 or 0) then
                local z = QCB.quests[id].zone
                strong[z] = strong[z] or {}
                table.insert(strong[z], f)
                Spare(id)
                pool[id] = nil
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
        zones[z].xp = zones[z].xp + XPAt(id, level) * KillShare(id) * Comfort(id, level)
    end
    for id in pairs(inLog) do
        local z = zoneOf(id)
        if z and not QCB.IsDungeon(z) then
            zones[z] = zones[z] or { zone = z, ids = {}, log = {}, xp = 0 }
            table.insert(zones[z].log, id)
            zones[z].xp = zones[z].xp + XPAt(id, level) * KillShare(id) * Comfort(id, level) * 1.5 -- already started: worth more
        end
    end
    local C = QCB.Catchup
    local here, herePos = QCB.PlayerZone(), C.PlayerWorldPos()
    if fromZone and (fromPos or fromZone ~= here) then
        here = fromZone
        herePos = fromPos or C.WorldPos({ zone = fromZone, x = 50, y = 50 })
        -- (the kept steps end with a boat: you'll be in that zone, on the other continent)
        if herePos and ContOf(fromZone) and herePos.cont ~= ContOf(fromZone) then
            herePos = C.WorldPos({ zone = QCB.ParentZone(fromZone) or fromZone, x = 50, y = 50 })
        end
    end
    local speed = level >= 40 and 10 or 7
    -- below level 10 you don't go to another race's starting zone (a gnome to Teldrassil):
    -- unless you're there already or have quests from there
    local _, raceFile = UnitRace("player")
    local myHome = HOME_ZONE[raceFile or ""]
    local list = {}
    for _, z in pairs(zones) do
      if not (level < 10 and HOME_ZONES[z.zone] and z.zone ~= myHome and z.zone ~= here and #z.log == 0) then
        local count = #z.ids + #z.log
        -- (the rest of its quests too strong for you: so are the mobs you meet on the way)
        z.strong = strong[z.zone] or {}
        z.xp = z.xp * (1 - 0.5 * #z.strong / math.max(1, #z.strong + count))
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
        -- another race's starting zone: you have outgrown most of it, and your own next zone waits
        if level >= 10 and HOME_ZONES[z.zone] and z.zone ~= myHome and z.zone ~= here and #z.log == 0 then z.score = z.score * FOREIGN_HOME end
        z.rate = z.score -- (XP for the time, the way there counted)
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
    local fullList = list -- (every zone, for "Quest in a zone")
    -- Zones you chose ("Quest here next"): they lead, in your order, while they have quests for
    -- you (one with nothing left drops out). At the top level nothing is picked for you: only what
    -- you chose (zones, dungeons, endgame goals, your log if you asked).
    local st = State()
    local focusList
    if st.focus and #st.focus > 0 then
        local byZone = {}
        for _, z in ipairs(list) do byZone[z.zone] = z end
        local keep = {}
        focusList = {}
        for _, zid in ipairs(st.focus) do
            -- (only quests in your log there that are still too strong: nothing to do there now)
            local z = byZone[zid]
            if z and #z.ids == 0 and not Journey.Manual() then
                local _, n = LogHere(zid, kept)
                if n == 0 then z = nil end
            end
            if z then
                table.insert(focusList, byZone[zid]); table.insert(keep, zid)
            elseif avoid == nil and not peek then
                Journey.Diary("zone done", QCB.ZoneName(zid) or tostring(zid))
            else
                table.insert(keep, zid)
            end
        end
        if avoid == nil and not peek then st.focus = keep end
        if #focusList == 0 then focusList = nil end
    end
    if Journey.Manual() and not focusList then
        return {}, {}, list, fullList
    end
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
    for c, w in pairs(spare) do work[c] = (work[c] or 0) + w end
    -- (when both are thin, you cross only for clearly more: no going back and forth)
    local goCont = herePos and herePos.cont
    -- below level 10 you stay on your race's continent (a goal can take you away for a moment)
    local homeCont = level < 10 and myHome and ContOf(myHome)
    if homeCont then goCont = homeCont end
    local hereWork = goCont and (work[goCont] or 0) or -1
    -- Just crossed: you stay a while, until there's next to nothing left (a troll crossed four times at 30;
    -- hand-made routes stay a few levels)
    local crossed = State().crossed
    local settled = not (crossed and goCont and crossed.cont == goCont and level >= crossed.level
        and level - crossed.level < SETTLE)
    if homeCont then
        -- stays
    elseif flip and goCont then
        local best, from = 0, goCont
        for c, w in pairs(work) do
            if c ~= from and w > best then goCont, best = c, w end
        end
    elseif not goCont or hereWork < ((settled and STAY_WORK) or SETTLE_WORK) then
        local best = hereWork
        for c, w in pairs(work) do
            if c ~= goCont and w > best and (hereWork < 0 or w >= math.max(STAY_WORK, hereWork * 1.5)) then
                goCont, best = c, w
            end
        end
    elseif CROSS_RATIO and level >= CROSS_FROM then
        local best = hereWork * CROSS_RATIO
        for c, w in pairs(work) do
            if c ~= goCont and w >= best then goCont, best = c, w end
        end
    end
    if not peek and level >= 10 and goCont and herePos and goCont ~= herePos.cont then
        State().crossed = { cont = goCont, level = level }
    end
    -- About to cross with quests in your log you can do right here: this zone first, then the sea
    -- (the owner stood in front of the mobs in Silverpine and was sent to the Barrens, 2026-12-29)
    local finish
    local hereCont = herePos and herePos.cont
    -- Is this zone worth staying in? Not when another one is clearly better at your level, the way there
    -- counted (Silverpine at 25: half of what Hillsbrad gives). A zone with a handful of quests is no
    -- reason to leave (5 in Mulgore at 30).
    local bestRate, worth = 0, false
    for _, z in ipairs(list) do
        if not z.city and z.zone ~= here and z.count >= BETTER_MIN then bestRate = math.max(bestRate, z.rate) end
    end
    worth = zones[here] and (zones[here].rate or 0) * STAY_BONUS >= bestRate or false
    -- You pressed "Plan again" in this zone: its quests to pick up count too, and it goes before the
    -- zones next to it as well (Hillsbrad at 25, 18 quests on this continent against 54, and it sent
    -- the owner to Ashenvale, 2026-12-30; from Stonetalon it went to Ashenvale, from Desolace to Mulgore)
    local asked = st.hereZone and st.hereZone == here and not CAPITALS[here]
    if not homeCont and not focusList and hereCont and (asked or goCont ~= hereCont) then
        local log, n = LogHere(here, kept)
        local take, m = {}, 0
        for _, id in ipairs(asked and worth and zones[here].ids or {}) do
            if pool[id] == ST.AVAILABLE and not (kept and kept[id]) and not ZG.EliteFor(id, level)
                and (not ZG.MobNeed or ZG.MobNeed(id) <= level) then
                take[id], m = true, m + 1
            end
        end
        if n + m >= (st.hereBusy and 1 or HERE_WORK) then
            for id in pairs(take) do log[id], n = true, n + 1 end
        elseif goCont == hereCont then
            n = 0 -- (hardly anything here: the usual plan, this zone in it by distance)
        end
        if asked and not worth and goCont == hereCont then n = 0 end
        if n > 0 and not leave then
            goCont, finish = hereCont, log
            if asked and not peek then st.hereBusy = true end
        elseif asked and not peek then
            st.hereZone, st.hereBusy = nil, nil -- nothing left here
        end
    end
    if os and os.getenv and os.getenv("QW_WORKLOG") and not peek then
        local out, elite = {}, {}
        for _, z in ipairs(list) do
            if z.cont and not z.city then
                for _, id in ipairs(z.ids) do
                    if pool[id] == ST.AVAILABLE and QCB.ZoneGuide.EliteFor(id, level) then elite[z.cont] = (elite[z.cont] or 0) + 1 end
                end
            end
        end
        for c, w in pairs(work) do out[#out + 1] = ("%s=%.1f(elite %d)"):format(tostring(c), w, elite[c] or 0) end
        local rates = {}
        for _, z in ipairs(list) do
            if (z.rate and not z.city and #rates < 9) or z.zone == here then
                rates[#rates + 1] = ("%s%s=%.2f/%d"):format(z.zone == here and "*" or "", tostring(z.zone), z.rate, z.count)
            end
        end
        print("  RATES " .. table.concat(rates, " "))
        print(("  WORK L%d here %s go %s: %s"):format(level, tostring(herePos and herePos.cont), tostring(goCont), table.concat(out, " ")))
    end
    if focusList then
        -- yours: any continent, in your order; when they have few quests for you, the best zones around go on
        list = {}
        for _, z in ipairs(focusList) do table.insert(list, z) end
        for _, z in ipairs(Journey.Manual() and {} or fullList) do
            if not z.city and z.cont == focusList[1].cont and not Journey.IsFocusZone(z.zone) then table.insert(list, z) end
        end
    elseif goCont then
        local only = {}
        for _, z in ipairs(list) do
            if finish then
                -- (another zone is clearly better: just what's in your log here, nothing new)
                if z.zone == here then
                    table.insert(only, worth and z or setmetatable({ ids = {} }, { __index = z }))
                end
            elseif z.cont == nil or z.cont == goCont then table.insert(only, z) end
        end
        if finish and #only == 0 then only[1] = { zone = here, ids = {}, log = {}, xp = 0, score = 0, count = 0, cont = goCont } end
        if #only > 0 then list = only end
    end
    -- cities never lead: the best non-city zone first, a city can follow as the mixed-in one
    -- nor does a zone with a quest or two (one good quest in Mulgore led an orc's plan in Stranglethorn at 34)
    local enough = false
    for _, z in ipairs(list) do if not z.city and z.count >= LEAD_MIN then enough = true end end
    for i, z in ipairs(focusList and {} or list) do
        if not z.city and (not enough or z.count >= LEAD_MIN) then
            if i > 1 then table.remove(list, i); table.insert(list, 1, z) end
            break
        end
    end

    -- A neighbouring zone almost as good (same continent, at least MIX_SHARE of the best score):
    -- some of its best quests go in too, so the route can mix them by distance (Barrens and
    -- Stonetalon at 17-22) instead of emptying one zone first.
    local manual = Journey.Manual()
    local maxQuests = manual and MAX_CHOSEN or MAX_QUESTS
    local mix = not focusList and list[2] and list[1] and list[2].cont == list[1].cont and list[2].score >= MIX_SHARE * list[1].score
    local ids, chosen, n = {}, {}, 0
    -- An easier zone nearby goes in too (Stonetalon before Ashenvale at 25): the route does it first,
    -- the harder one is still there a level later
    local avgs, hardest = {}, nil
    local function Avg(z)
        if avgs[z] == nil then
            local sum, c = 0, 0
            for _, id in ipairs(z.ids) do
                local fight = QCB.ZoneGuide.FightLevel(id)
                if fight and fight <= level + 3 then sum, c = sum + fight, c + 1 end
            end
            avgs[z] = c >= 3 and sum / c or false
        end
        return avgs[z]
    end
    local function Easier(z)
        local a = EASIER > 0 and level >= 12 and not manual and #z.ids >= BETTER_MIN and not z.city and list[1]
            and z.cont == list[1].cont and z.score >= EASIER * list[1].score and Avg(z)
        return a and hardest and a <= hardest - 0.5 or false
    end
    for i, z in ipairs(list) do
        local keepGoing = (mix and i == 2) or (focusList ~= nil and i <= #focusList) or Easier(z)
        if #chosen >= MAX_ZONES and not Journey.Manual() then break end
        if n >= TARGET_QUESTS and #chosen > 0 and not keepGoing then break end
        if n >= maxQuests then break end -- a zone that doesn't fully fit gives its best quests
        local cap = (mix and i == 1) and math.floor(maxQuests * 0.65) or maxQuests
        table.insert(chosen, z.zone)
        if Avg(z) and (not hardest or Avg(z) > hardest) then hardest = Avg(z) end
        for _, id in ipairs(z.log) do table.insert(ids, id) end
        table.sort(z.ids, function(a, b) return XPAt(a, level) > XPAt(b, level) end)
        if manual then
            -- a quest goes in only together with the ones it still needs, so no place is wasted on
            -- a follow-up you can't reach. Group quests are handed on without taking a place: the
            -- planner lists them with the reason (or plans them, for a goal).
            local inZone, took = {}, {}
            for _, id in ipairs(z.ids) do
                if QCB.ZoneGuide.EliteFor(id, level) then table.insert(ids, id) else inZone[id] = true end
            end
            local picked = {}
            for _, id in ipairs(ids) do picked[id] = true end
            local function have(p) return QCB.IsCompleted(p) or inLog[p] or picked[p] or took[p] end
            -- the quests `id` needs first, then `id`, added to `out`; false when one can't be had
            local function path(id, out, seen)
                if seen[id] then return true end
                if not inZone[id] then return false end
                seen[id] = true
                local q = QCB.quests[id]
                for _, p in ipairs(q.preGroup or {}) do
                    if not have(p) and not path(p, out, seen) then return false end
                end
                if q.preSingle and #q.preSingle > 0 then
                    local ok = false
                    for _, p in ipairs(q.preSingle) do if have(p) then ok = true; break end end
                    for _, p in ipairs(ok and {} or q.preSingle) do
                        local try, trySeen = {}, {}
                        for k in pairs(seen) do trySeen[k] = true end
                        if path(p, try, trySeen) then
                            for _, x in ipairs(try) do table.insert(out, x); seen[x] = true end
                            ok = true
                            break
                        end
                    end
                    if not ok then return false end
                end
                table.insert(out, id)
                return true
            end
            for _, id in ipairs(z.ids) do
                local out = {}
                if not took[id] and path(id, out, {}) then
                    local new = {}
                    for _, x in ipairs(out) do if not took[x] then table.insert(new, x) end end
                    if n + #new <= cap then
                        for _, x in ipairs(new) do took[x] = true; table.insert(ids, x); n = n + 1 end
                    end
                end
            end
        else
            -- best XP first, each together with the quests it still needs: a small one that pays
            -- little (Jorn Skyseer, 135 XP) would be cut, and the big one behind it (Ishamuhale,
            -- 1800 XP) dropped later because it can't be reached
            local picked = {}
            for _, id in ipairs(ids) do picked[id] = true end
            local function have(p) return QCB.IsCompleted(p) or inLog[p] or picked[p] end
            -- adds what `id` needs, then `id`, to `out`; false when one can't be had here
            local function path(id, out, seen)
                if have(id) or seen[id] then return true end
                if not pool[id] or (z.cont and ContOf(QCB.quests[id].zone) ~= z.cont) then return false end
                seen[id] = true
                local q = QCB.quests[id]
                for _, p in ipairs(q.preGroup or {}) do
                    if not path(p, out, seen) then return false end
                end
                if q.preSingle and #q.preSingle > 0 then
                    local ok = false
                    for _, p in ipairs(q.preSingle) do if have(p) or seen[p] then ok = true; break end end
                    for _, p in ipairs(ok and {} or q.preSingle) do
                        local try, trySeen = {}, {}
                        for k in pairs(seen) do trySeen[k] = true end
                        if path(p, try, trySeen) then
                            for _, x in ipairs(try) do table.insert(out, x); seen[x] = true end
                            ok = true
                            break
                        end
                    end
                    if not ok then return false end
                end
                table.insert(out, id)
                return true
            end
            for _, id in ipairs(z.ids) do
                local out = {}
                if n < cap and not picked[id] and path(id, out, {}) then
                    for _, x in ipairs(out) do picked[x] = true; table.insert(ids, x) end
                    n = n + 1 -- (the small ones come on top of the limit)
                end
            end
        end
    end

    if finish then
        local have = {}
        for _, id in ipairs(ids) do have[id] = true end
        for id in pairs(finish) do if not have[id] then table.insert(ids, id) end end
        return ids, chosen, list, fullList, finish
    end
    -- (at the top level only the zones you chose: no pick-ups or class quests on the side)
    if Journey.Manual() then return ids, chosen, list, fullList end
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
    return ids, chosen, list, fullList
end

-- At the top level the journey plans only what you choose
function Journey.Manual()
    local max = (GetMaxPlayerLevel and GetMaxPlayerLevel()) or 60
    return (UnitLevel("player") or 1) >= max
end

-- Zones you chose to quest in next, in order
function Journey.FocusZones() return State().focus or {} end
function Journey.IsFocusZone(z)
    for _, f in ipairs(State().focus or {}) do if f == z then return true end end
    return false
end

-- "Quest here next": the zone goes first and the route is planned again from where you are. While you level
-- it takes the place of the one you chose before; at the top level they add up.
function Journey.QuestHere(z)
    if not z then return end
    local st = State()
    st.focus = Journey.Manual() and st.focus or {}
    for i = #st.focus, 1, -1 do if st.focus[i] == z then table.remove(st.focus, i) end end
    table.insert(st.focus, 1, z)
    if st.focusBeen then st.focusBeen[z] = nil end
    Journey.Diary("zone chosen", QCB.ZoneName(z) or tostring(z))
    if Journey.IsActive() then Journey.Replan("zone: " .. (QCB.ZoneName(z) or tostring(z))) else Journey.Start() end
end

function Journey.StopZone(z)
    local st = State()
    for i = #(st.focus or {}), 1, -1 do if st.focus[i] == z then table.remove(st.focus, i) end end
    Journey.Diary("zone taken out", QCB.ZoneName(z) or tostring(z))
    if Journey.IsActive() then Journey.Replan("zone out: " .. (QCB.ZoneName(z) or tostring(z))) end
end

-- At the top level: the quests in your log go in only when you ask
function Journey.UsesLog() return not Journey.Manual() or State().useLog == true end
function Journey.SetUseLog(on)
    State().useLog = on and true or nil
    Journey.Diary("quest log", on and "in" or "out")
    if Journey.IsActive() then Journey.Replan(on and "your quest log" or "quest log out") end
end

-- Zones with quests for you now, best first (for "Quest in a zone"); kept a few seconds
local choicesCache, choicesAt, choicesLevel
-- How hard a zone's quests are for you now: lowest and highest level (the mobs count), and in words
-- ("hard": two in three above you; "easy": half of them 5 or more below)
local function ZoneFit(z, level)
    local ZG = QCB.ZoneGuide
    local lo, hi
    local n, hard, easy, fine, sum = 0, 0, 0, 0, 0
    for _, l in ipairs({ z.ids, z.log }) do
        for _, id in ipairs(l) do
            local ql = QuestLevel(id)
            local fight = ql > 0 and ql <= level + 8 and not ZG.EliteFor(id, level) and ZG.FightLevel(id)
            if fight then
                lo, hi, n = math.min(lo or fight, fight), math.max(hi or fight, fight), n + 1
                if fight > level then hard = hard + 1
                elseif fight <= level - LOW_BY then easy = easy + 1
                else fine, sum = fine + 1, sum + fight end
            end
        end
    end
    for _, fight in ipairs(z.strong or {}) do
        lo, hi, n, hard = math.min(lo or fight, fight), math.max(hi or fight, fight), n + 1, hard + 1
    end
    if n == 0 then return nil end
    local fit = (hard > fine * 2 and "hard") or (easy * 2 >= n and "easy") or (hard * 10 >= n * 3 and "mixed") or "good"
    return fit, lo, hi, fine, fine > 0 and sum / fine or nil
end

function Journey.ZoneChoices()
    local level = UnitLevel("player")
    if choicesCache and choicesLevel == level and GetTime() - choicesAt < 20 then return choicesCache end
    local ok, _, _, _, list = pcall(Journey.Pick, nil, nil, true)
    local out = {}
    local here = QCB.PlayerZone()
    for _, z in ipairs(ok and list or {}) do
        if not z.city and z.count > 0 then
            local fit, lo, hi, fine, avg = ZoneFit(z, level)
            local c = { zone = z.zone, count = z.count, log = #z.log, cont = z.cont, away = z.away,
                fit = fit, lo = lo, hi = hi, fine = fine or 0, avg = avg, here = z.zone == here or nil }
            table.insert(out, c)
        end
    end
    -- zones at your level first, the ones too strong for you last (best first within each)
    local ORDER, at = { good = 1, easy = 2, mixed = 3, hard = 4 }, {}
    for i, c in ipairs(out) do at[c] = i end
    table.sort(out, function(a, b)
        local x, y = ORDER[a.fit] or 2, ORDER[b.fit] or 2
        if a.count < BETTER_MIN then x = x + 2 end
        if b.count < BETTER_MIN then y = y + 2 end
        if x ~= y then return x < y end
        -- the easier one first: the other is still there a level later
        if a.avg and b.avg and math.abs(a.avg - b.avg) >= 0.1 then return a.avg < b.avg end
        return at[a] < at[b]
    end)
    -- the next zone your route works in is the one suggested (list and route say the same)
    local work, nextZone = {}, nil
    for _, s in ipairs(Journey.plan and not Journey.Manual() and Journey.plan.steps or {}) do
        if s.kind == "objectives" and not s.done and not s.dungeon and s.zone and s.zone ~= here then
            work[s.zone] = (work[s.zone] or 0) + 1
            if work[s.zone] >= 3 then nextZone = s.zone; break end
        end
    end
    for i, c in ipairs(out) do
        if c.zone == nextZone and c.fit ~= "hard" and not Journey.IsFocusZone(c.zone) then
            c.suggested = true
            table.insert(out, 1, table.remove(out, i))
            choicesCache, choicesAt, choicesLevel = out, GetTime(), level
            return out
        end
    end
    for _, c in ipairs(out) do
        if not c.here and c.count >= BETTER_MIN and (c.fit == "good" or c.fit == "mixed") and not Journey.IsFocusZone(c.zone) then
            c.suggested = true
            break
        end
    end
    choicesCache, choicesAt, choicesLevel = out, GetTime(), level
    return out
end
function Journey.ForgetChoices() choicesCache = nil end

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
-- 5, 6, 7: quests at your level, one zone at a time
local PLAN_VERSION = 10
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
                      unplanned = p.unplanned, runsDone = p.runsDone, manual = p.manual, version = PLAN_VERSION, collects = true, buys = true }
end

-- Every quest in your log that the data knows
local function LogQuests()
    local out = {}
    for id, q in pairs(QCB.quests or {}) do
        if QCB.IsOnQuest(id) then table.insert(out, id) end -- repeatable too: you picked it up
    end
    return out
end

-- The ones the journey should hold: all of them, or at the top level (unless you added your log)
-- those of the zones you chose
local function WantedLog()
    local all = LogQuests()
    if Journey.UsesLog() then return all end
    local out = {}
    for _, id in ipairs(all) do
        if Journey.IsFocusZone(QCB.quests[id].zone) then table.insert(out, id) end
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
    for _, id in ipairs(WantedLog()) do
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
    -- the game wants true/false here (GitHub issue #1: "Missing on/off parameter" with 1)
    local function SetFilter(f, on)
        if not pcall(SetTrainerServiceTypeFilter, f, on) then pcall(SetTrainerServiceTypeFilter, f, on and 1 or 0) end
    end
    if canFilter then
        for _, f in ipairs({ "available", "unavailable", "used" }) do
            filters[f] = GetTrainerServiceTypeFilter(f)
            SetFilter(f, true)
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
        for f, v in pairs(filters) do SetFilter(f, (v and v ~= 0) and true or false) end
    end
    if n == 0 then return false end
    QuestweaverDB.trainerSpells = QuestweaverDB.trainerSpells or {}
    local list = QuestweaverDB.trainerSpells[ClassKey()] or { spells = {} }
    for k, e in pairs(spells) do list.spells[k] = e end
    list.t = time()
    QuestweaverDB.trainerSpells[ClassKey()] = list
    return true
end

-- Farm runs (Endgame page, Tier 0): a dungeon run for pieces that only drop, no quest. One step
-- per dungeon: right after that dungeon's quest run when the route has one (same visit),
-- else at the end of the route. Done when every piece is in your bags (or you skip it).
--  State().farm[dungeonId] = { added, items = { itemId, ... } }
local function FarmState()
    local s = State()
    s.farm = s.farm or {}
    return s.farm
end
Journey.FarmGoals = FarmState
local function FarmLeft(f)
    local left = {}
    local handedIn = {}
    for _, p in ipairs(Journey.Tier0Pieces and Journey.Tier0Pieces() or {}) do
        if p.handedIn then handedIn[p.item] = true end
    end
    for _, item in ipairs(f.items or {}) do
        if not (handedIn[item] or (GetItemCount and (GetItemCount(item, true) or 0) > 0) or (IsEquippedItem and IsEquippedItem(item))) then
            table.insert(left, item)
        end
    end
    return left
end
local function PlaceFarm(plan)
    local kept = {}
    for _, s in ipairs(plan.steps) do
        if not (s.kind == "farm" and not s.done) then table.insert(kept, s) end
    end
    plan.steps = kept
    for d, f in pairs(FarmState()) do
        local left = FarmLeft(f)
        if #left == 0 then
            FarmState()[d] = nil
            Diary("farm done", QCB.DungeonName(d) or tostring(d))
        else
            local e = QCB.DungeonEntrance(d)
            e = type(e) == "table" and e[1]
            local at
            for i, s in ipairs(plan.steps) do
                if s.dungeon == d and not s.done then at = i + 1 end
            end
            -- no quest run there: when the route first passes through the zone of its entrance
            local ez = e and QCB.ParentZone and (QCB.ParentZone(e[1]) or e[1]) or (e and e[1])
            if not at and ez then
                local cur = Journey.Current and Journey.Current() or 1
                for i = cur, #plan.steps do
                    local s = plan.steps[i]
                    local sz = s.zone and ((QCB.ParentZone and QCB.ParentZone(s.zone)) or s.zone)
                    if not s.done and sz == ez then
                        at = i + 1
                        local nx = plan.steps[at]
                        while nx and nx.zone and ((QCB.ParentZone and QCB.ParentZone(nx.zone)) or nx.zone) == ez do
                            at = at + 1
                            nx = plan.steps[at]
                        end
                        break
                    end
                end
            end
            at = at or (#plan.steps + 1)
            table.insert(plan.steps, at, { kind = "farm", dungeon = d, items = left, group = true,
                zone = e and e[1], place = e and { zone = e[1], x = e[2], y = e[3] } })
        end
    end
end

function Journey.FarmText(s)
    local names = {}
    for _, item in ipairs(s.items or {}) do
        local name = (C_Item and C_Item.GetItemNameByID and C_Item.GetItemNameByID(item))
            or (ns.DB.Item.name and ns.DB.Item.name(item)) or ("item " .. item)
        table.insert(names, name)
    end
    return ("Run %s with a group for %s"):format(QCB.DungeonName(s.dungeon) or "the dungeon", table.concat(names, ", "))
end

-- Add a dungeon's Tier 0 pieces you don't have as a farm run
function Journey.AddFarm(d, items)
    local f = { added = time(), items = items }
    if #FarmLeft(f) == 0 then QCB.Print("You have those pieces already."); return end
    FarmState()[d] = f
    Diary("farm", ("%s: %d piece(s)"):format(QCB.DungeonName(d) or tostring(d), #items))
    if not Journey.IsActive() then
        Journey.Start()
    else
        if Journey.plan then PlaceFarm(Journey.plan) end
        Journey.Update()
    end
    QCB.Print(("Added to your journey: %s."):format(Journey.FarmText({ dungeon = d, items = FarmLeft(f) })))
end
function Journey.RemoveFarm(d)
    FarmState()[d] = nil
    if Journey.plan then PlaceFarm(Journey.plan) end
    Journey.Update()
end
function Journey.IsFarm(d) return d ~= nil and FarmState()[d] ~= nil end
-- How many steps ahead a dungeon's farm run is (like PlannedStep), or nil
function Journey.FarmStep(d)
    local plan, cur = Journey.plan, Journey.Current and Journey.Current()
    if not (plan and Journey.IsActive()) then return nil end
    local n = 0
    for i, s in ipairs(plan.steps) do
        if not s.done and not s.skipped then
            if not cur or i >= cur then n = n + 1 end
            if s.kind == "farm" and s.dungeon == d then return math.max(n, 1) end
        end
    end
end

-- The row number (as the Journey list shows it) and the step where a quest's open work starts,
-- or a dungeon's farm run (farmDungeon). Used by "> step N" labels so they match the list.
function Journey.StepRow(questId, farmDungeon)
    local plan = Journey.plan
    if not (plan and Journey.IsActive()) then return nil end
    for i, s in ipairs(plan.steps) do
        if not s.done and not s.skipped then
            if (questId and s.quest == questId) or (farmDungeon and s.kind == "farm" and s.dungeon == farmDungeon) then
                return i, s
            end
        end
    end
end

-- "step 13: Turn in X, Dustwallow Marsh" for labels
function Journey.StepRowText(questId, farmDungeon)
    local i, s = Journey.StepRow(questId, farmDungeon)
    if not i then return nil end
    local what = s.kind == "farm" and "group run" or (s.kind == "accept" and "accept") or (s.kind == "turnin" and "turn in")
        or (s.kind == "objectives" and "objectives") or (s.kind == "collect" and (s.buy and "buy " or "get ") .. Journey.ItemNames(s)) or Journey.StepLabel(s)
    local z = s.zone or s.toZone
    return ("step %d: %s%s"):format(i, what, z and (", " .. QCB.ZoneName(z)) or ""), i
end

function Journey.PlaceTraining()
    local plan = Journey.plan
    if not plan then return end
    PlaceFarm(plan)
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
            -- (a step waiting for a level is no visit: training after it would come first)
            if not s.done and not s.waiting then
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
-- How soon the plan makes you grind: the step number of its first "reach level N" (none: past the end)
local function GrindAt(steps)
    local lvl = UnitLevel("player")
    for i, s in ipairs(steps) do
        if s.kind == "level" and (s.level or 0) > lvl then return i end
    end
    return #steps + 1
end
local function MakePart(first, lockedIds, opts)
    local best, avoid, flip, leave
    local attempt = 0
    while attempt < 4 do
        attempt = attempt + 1
        if attempt == 4 then
            -- The plan here makes you grind soon (a night elf in Kalimdor at 46, the Plaguelands
            -- full of quests): the other continent is planned too, and wins if it keeps you
            -- questing clearly longer
            -- (not again within 2 levels of the last time: an orc went Thousand Needles,
            -- Stranglethorn, Thousand Needles, Stranglethorn at 28-30)
            local lvl = UnitLevel("player")
            local soon = best and GRIND_SOON and lvl >= CROSS_FROM and not Journey.Manual()
                and #Journey.FocusZones() == 0 and GrindAt(best.steps) <= GRIND_SOON
                and lvl >= (State().grindFlip or -99) + FLIP_WAIT
                and not (SETTLE > 0 and State().crossed and lvl - State().crossed.level < 1 and lvl >= State().crossed.level)
            if not soon or best.flipped then break end
            avoid, flip = nil, true
        end
        local ids, zones, scores, _, finish = Journey.Pick(avoid, flip, nil, opts and opts.startPos, opts and opts.startZone, lockedIds, leave)
        local picked = {}
        for _, id in ipairs(ids) do picked[id] = true end
        local have = {}
        for _, id in ipairs(ids) do have[id] = true end
        local function add(id)
            if id and not have[id] and not State().skipped[id] then have[id] = true; table.insert(ids, id) end
        end
        for _, id in ipairs(first or {}) do add(id) end
        if Journey.UsesLog() then for _, id in ipairs(LogQuests()) do add(id) end end
        for _, id in ipairs(Journey.GoalQuests()) do add(id) end
        local waiting, acceptOnly
        ids, waiting, acceptOnly = OneContinent(ids, zones and zones[1], lockedIds)
        local o = {}
        for k, v in pairs(opts or {}) do o[k] = v end
        o.acceptOnly = acceptOnly
        o.dungeons = Journey.DungeonQuestSet()
        if Journey.Manual() and #Journey.FocusZones() > 0 then
            o.stayIn, o.goals = {}, {}
            for _, z in ipairs(Journey.FocusZones()) do o.stayIn[z] = true end
            for _, id in ipairs(Journey.GoalQuests()) do o.goals[id] = true end
        end
        -- (a zone you chose leads until the route has worked in it and moved on: quests that open there
        -- later don't pull you back out of the next zone)
        if not Journey.Manual() then
            local been = State().focusBeen or {}
            for _, z in ipairs(Journey.FocusZones()) do
                if not been[z] then o.first = o.first or {}; table.insert(o.first, z) end
            end
        end
        -- quests that pay little for the way there are left out, not what you added yourself
        if not Journey.Manual() then
            o.dropPoor = {}
            for _, id in ipairs(Journey.GoalQuests()) do o.dropPoor[id] = true end
            for id in pairs(lockedIds or {}) do o.dropPoor[id] = true end
        end
        local steps, excluded = QCB.ZoneGuide.PlanSteps(ids, o)
        for _, w in ipairs(waiting) do table.insert(excluded, w) end
        local new = 0
        for _, st in ipairs(steps) do
            if st.kind == "turnin" and picked[st.quest] then new = new + 1 end
        end
        -- your log here first: a short plan is fine, the crossing comes when it runs low. None of them
        -- planned: this attempt again, crossing.
        local planned = false
        for _, st in ipairs(finish and steps or {}) do
            if st.quest and finish[st.quest] then planned = true end
        end
        if planned then
            Diary("plan", ("quests to finish in %s before you move on"):format(QCB.ZoneName(zones[1]) or "this zone"))
            return { steps = steps, excluded = excluded, zones = zones, scores = scores, new = new }
        end
        if finish then
            leave, attempt = true, attempt - 1
        elseif attempt == 4 then
            if new >= MIN_NEW and GrindAt(steps) >= GrindAt(best.steps) + GRIND_SOON / 2 then
                Diary("plan", ("grinding soon here (step %d): the other continent has quests (first grind at step %d)")
                    :format(GrindAt(best.steps), GrindAt(steps)))
                best = { steps = steps, excluded = excluded, zones = zones, scores = scores, new = new, flipped = true }
                State().grindFlip = UnitLevel("player")
            end
            break
        end
        if not finish and (not best or new > best.new) then
            best = { steps = steps, excluded = excluded, zones = zones, scores = scores, new = new, flipped = flip }
        end
        if finish then
            -- (again)
        elseif new >= MIN_NEW or #(zones or {}) == 0 then
            -- (a good plan: one more look only if it makes you grind soon)
            attempt = 3
        elseif attempt < 3 then
            if attempt == 1 then
                avoid = {}
                for _, ex in ipairs(excluded) do if picked[ex.id] then avoid[ex.id] = true end end
                if not next(avoid) then flip = true end
            else
                flip = true
            end
            Diary("plan", ("only %d new quest(s) planned: %s"):format(new, flip and "trying the other continent" or "trying other quests"))
        end
    end
    return best
end

-- A whole new route from where you stand (starting the journey, or "plan again")
function Journey.Replan(reason)
    if not (QCB.EnsureIndex and QCB.EnsureIndex()) then return false end
    lastReplan = GetTime()
    if reason == "button" then State().hereZone, State().hereBusy = QCB.PlayerZone(), nil end
    -- chains you put on top come first, the rest is planned from where they end
    if #Journey.TopQuests() > 0 then
        local plan = { steps = {}, excluded = {}, zones = {}, made = time(), level = UnitLevel("player"),
                       reason = reason, manual = Journey.Manual() }
        if Journey.PlaceTop(plan) and #plan.steps > 0 then
            Journey.plan = plan
            Diary("plan", ("%s: your chain first"):format(tostring(reason)))
            return Journey.Extend(reason, 0)
        end
    end
    local ok, err = pcall(function()
        local part = MakePart(nil, nil, {})
        local steps, excluded, zones, scores = part.steps, part.excluded, part.zones, part.scores
        PullIntoPockets(steps, 1)
        Journey.plan = { steps = steps, excluded = excluded, zones = zones, scores = scores,
                         made = time(), level = UnitLevel("player"), reason = reason, manual = Journey.Manual() }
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
-- Quests a giver offers after all, that an earlier visit had marked "didn't offer it" (and the
-- route dropped): planned again from where you stand
function Journey.OfferedAgain(ids)
    if not (Journey.IsActive() and Journey.plan) then return end
    local planned = {}
    for _, s in ipairs(Journey.plan.steps) do if s.quest and not s.done then planned[s.quest] = true end end
    local names = {}
    for _, id in ipairs(ids) do if not planned[id] then table.insert(names, QCB.QuestName(id)) end end
    if #names == 0 then return end
    QCB.InvalidateStatus()
    C_Timer.After(0.5, function() Journey.Extend("offered again: " .. table.concat(names, ", "), 0) end)
end

function Journey.Extend(reason, lockSteps)
    local plan = Journey.plan
    if not plan or #plan.steps == 0 then return Journey.Replan(reason) end
    if not (QCB.EnsureIndex and QCB.EnsureIndex()) then return false end
    lastReplan = GetTime()
    Journey.Update(true)
    if Journey.PlaceTop(plan) then
        lockSteps = 0 -- the rest starts somewhere else now
        Journey.Update(true)
    end
    local keep, assume = {}, { done = {}, accepted = {}, ready = {}, collected = {} }
    local doneKept, locked = 0, 0
    local logShift = 0 -- (your log was full, two hand-ins were kept, and it still left a quest next door behind)
    local lastPlace, lastZone = nil, QCB.PlayerZone()
    -- the last few steps you've done stay (for the Journey page), then the locked ones
    local doneTotal = 0
    for _, s in ipairs(plan.steps) do if s.done then doneTotal = doneTotal + 1 end end
    -- a dungeon run is never cut in two: the locked part takes the rest of it too
    -- nor is a quest you started in it: right after step 12, the rest of a quest begun in the locked
    -- part (its objectives, its hand-in) in the same zone stays with it (it used to leave Azshara
    -- with Betrayed done and come back for it after Dustwallow and Tanaris)
    local lastDungeon, closed = nil, false
    local zoneOfLast, extra, started = nil, 0, {}
    -- Steps left behind on the other continent (they waited for a level while the journey moved
    -- on): not kept at the front, they'd be your next step the moment you level, with no boat
    -- (a troll in Desolace at 32 was sent to Arathi and Stranglethorn and back). They go back to
    -- the planner, which keeps them for when the journey takes you there.
    local behind = {}
    do
        local lastDone, doneCont
        for i, s in ipairs(plan.steps) do
            if s.done then
                lastDone = i
                local p = s.place and QCB.Catchup.WorldPos(s.place)
                if p then doneCont = p.cont end
            end
        end
        for i, s in ipairs(plan.steps) do
            if lastDone and i < lastDone and doneCont and not s.done and not s.top and s.quest and s.kind ~= "train"
                and not (plan.blocked and plan.blocked[s.quest]) and not s.skipped then
                local p = s.place and QCB.Catchup.WorldPos(s.place)
                if p and p.cont ~= doneCont then behind[s.quest] = true end
            end
            -- you bought what it waited for, somewhere else: planned for when you're back there
            if s.needsItem and not s.waiting and not s.done then
                if lastDone and i < lastDone and not s.top and not s.skipped and s.zone ~= QCB.PlayerZone() then
                    behind[s.quest] = true
                end
                s.needsItem = nil
            end
        end
        -- (the whole quest goes back: a hand-in kept further on without its accept is a step
        -- for a quest you never picked up)
        for _, s in ipairs(plan.steps) do
            if not s.done and s.quest and behind[s.quest] then behind[s] = true end
        end
    end
    for _, s in ipairs(plan.steps) do
        local lockIt = false
        if behind[s] and not NO_BEHIND then
            -- (left out: planned again below)
        elseif s.top and not s.done then
            lockIt = true -- your chain: always, and the next steps count after it
        elseif not s.done and s.kind ~= "train" and not closed then
            if locked < (lockSteps or LOCKED) then
                lockIt = true
            elseif lastDungeon and s.dungeon == lastDungeon then
                lockIt = true
            elseif zoneOfLast and s.quest and started[s.quest] and (s.kind == "collect" or s.kind == "objectives" or s.kind == "turnin")
                and s.zone == zoneOfLast and extra < 8 then
                lockIt, extra = true, extra + 1
            else
                closed = true
            end
            if lockIt and not s.waiting then
                lastDungeon = s.dungeon
                if s.quest and (s.kind == "accept" or s.kind == "collect" or s.kind == "objectives") then started[s.quest] = true end
                if s.quest then zoneOfLast = s.zone
                elseif s.kind == "fly" or s.kind == "travel" then zoneOfLast = nil end
            end
        end
        if s.done then
            doneKept = doneKept + 1
            if doneTotal - doneKept < 20 or s.skipped then table.insert(keep, s) end -- skipped: always, to bring back
        elseif lockIt then
            -- waiting steps (for a level, or a quest you skipped) stay where they are too, but the
            -- 12 locked steps are the ones you see
            table.insert(keep, s)
            if not s.waiting and not s.top then locked = locked + 1 end
            if s.top then s.held = s.waiting or nil end
            if s.quest then
                if s.kind == "accept" then assume.accepted[s.quest] = true
                elseif s.kind == "collect" then for _, it in ipairs(s.items or {}) do
                    if s.buy then assume.collected[s.quest .. ":" .. it.id] = true else assume.collected[it.id] = true end
                end
                elseif s.kind == "objectives" then assume.ready[s.quest] = true
                elseif s.kind == "turnin" then assume.done[s.quest] = true end
            end
            if not s.waiting then -- (a step that waits isn't where you'll be)
                if s.kind == "accept" and s.quest and not QCB.IsOnQuest(s.quest) then logShift = logShift + 1
                elseif s.kind == "turnin" then logShift = logShift - 1 end
                if s.place then lastPlace = s.place end
                lastZone = s.toZone or s.zone or lastZone
            end
        end
    end
    local ok, err = pcall(function()
        -- what the old route still had after the locked part (then your log and goals)
        local first = {}
        for _, s in ipairs(plan.steps) do if s.quest and not s.done then table.insert(first, s.quest) end end
        local startPos = lastPlace and QCB.Catchup.WorldPos(lastPlace) or nil
        local lockedIds = {}
        for _, ks in ipairs(keep) do if ks.quest and not ks.done then lockedIds[ks.quest] = true end end
        for _, s in ipairs(keep) do
            if s.kind == "objectives" and s.zone and s.zone ~= lastZone and Journey.IsFocusZone(s.zone) then
                State().focusBeen = State().focusBeen or {}
                State().focusBeen[s.zone] = true
            end
        end
        local part = MakePart(first, lockedIds, { assume = assume, startPos = startPos, startZone = lastZone, logShift = logShift })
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
        if #(plan.zones or {}) == 0 and part.zones then -- (a new route with your chain first)
            plan.zones, plan.scores = part.zones, part.scores
            State().zone = part.zones[1]
        end
        plan.extended = time()
        plan.manual = Journey.Manual()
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
                         made = saved.made or time(), level = saved.level, unplanned = saved.unplanned or {}, runsDone = saved.runsDone, manual = saved.manual,
                         reason = "resumed" }
        lastReplan = GetTime()
        Diary("resume", #saved.steps .. " steps")
        if Journey.PruneEndgame then pcall(Journey.PruneEndgame) end
        PlaceFarm(Journey.plan) -- farm runs you added (they may have been added before a reload)
        -- a top-level character whose route was made for levelling: only what you choose from now
        if Journey.Manual() and not Journey.plan.manual then Journey.Replan("top level"); return end
        Journey.Update()
        -- a route saved before "get the item first" steps existed: planned again from here
        if not saved.collects then Journey.Extend("items to get first", 0)
        elseif not saved.buys then
            -- and one saved before "buy it" steps, when a quest in it has something to buy
            for _, s in ipairs(Journey.plan.steps) do
                if s.kind == "objectives" and not s.done and QCB.ZoneGuide.BuyItems(s.quest) then
                    Journey.Extend("items to buy", 0)
                    break
                end
            end
        end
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

local function ItemCount(id)
    local f = (C_Item and C_Item.GetItemCount) or GetItemCount
    return f and f(id) or 0
end

-- How many of each item a "get it first" step needs: one, or one per objective still open
function Journey.CollectNeed(s, it)
    if s.buy and it then return QCB.ZoneGuide.BuyNeed(s.quest, it.name) end
    if not s.each then return it and it.n or 1 end
    local n = 0
    local objs = C_QuestLog.GetQuestObjectives and C_QuestLog.GetQuestObjectives(s.quest)
    for _, o in ipairs(type(objs) == "table" and objs or {}) do if not o.finished then n = n + 1 end end
    return math.max(1, n)
end

-- "Samuel's Remains" / "Dull Iron Key, Burnished Gold Key" (leftOnly: the ones you don't have)
function Journey.ItemNames(s, leftOnly)
    local out = {}
    for _, it in ipairs(s.items or {}) do
        local n, need = ItemCount(it.id), Journey.CollectNeed(s, it)
        if not leftOnly or n < need then
            table.insert(out, it.name .. ((leftOnly and need > 1) and (" (%d/%d)"):format(n, need) or ""))
        end
    end
    return table.concat(out, ", ")
end

-- " from Samuel Fipps" / " from Crate of Candles" (nothing when the thing is the item itself)
function Journey.CollectFrom(s)
    if s.buy then return " from |cff40ff40" .. (s.who or "a vendor") .. "|r" end
    if s.mobs and #s.mobs > 0 then return " from |cffff7060" .. table.concat(s.mobs, ", ") .. "|r" end
    local things = {}
    for _, t in ipairs(s.things or {}) do
        local same = false
        for _, it in ipairs(s.items or {}) do if t:find(it.name, 1, true) then same = true end end
        if not same then table.insert(things, t) end
    end
    return #things > 0 and (" from |cff7db8ff" .. table.concat(things, ", ") .. "|r") or ""
end

-- Is this step done right now?
local function StepDone(s, here, isNext)
    if s.skipped then return true end -- you skipped it (click its circle again to bring it back)
    local id = s.quest
    if s.kind == "accept" then return QCB.IsOnQuest(id) or QCB.IsCompleted(id) end
    if s.kind == "objectives" then return QCB.IsCompleted(id) or (QCB.IsOnQuest(id) and Ready(id)) end
    if s.kind == "collect" then
        if QCB.IsCompleted(id) or (QCB.IsOnQuest(id) and Ready(id)) then return true end
        if s.got then return true end
        for _, it in ipairs(s.items or {}) do if ItemCount(it.id) < Journey.CollectNeed(s, it) then return false end end
        -- it stays done: using the item (burying the remains) takes it out of your bags
        if QCB.IsOnQuest(id) then s.got = true end
        return true
    end
    if s.kind == "turnin" then return QCB.IsCompleted(id) end
    if s.kind == "level" then return UnitLevel("player") >= s.level end
    if s.kind == "train" then return s.trained == true or s.reached == true end
    if s.kind == "farm" then return #FarmLeft({ items = s.items }) == 0 end
    if s.kind == "fly" or s.kind == "travel" then
        -- being there counts only for the next step: a later "Fly to X" while you happen to stand in X
        -- is still ahead of you (it used to tick itself off, and each replan added another one)
        if isNext and here == s.toZone then s.reached = true end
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

-- A trip of a chain on top whose quests there all wait for a level waits with them: "Travel to the
-- Barrens" for Weapons of Choice (level 23) was the next step for the owner's level 19 priest in
-- Silverpine, and the rest was planned from the Barrens (2026-12-29)
-- The same for any trip: You're Hired! (mobs of level 30, in the log at 25) sent the owner from the camp in
-- Ashenvale to the Barrens and straight back, with nothing to do there (2026-12-30)
local function TripWaits(steps, at, gated)
    local seen, top = false, steps[at].top
    for i = at + 1, #steps do
        local s = steps[i]
        if (s.top or not top) and not s.done and not s.skipped then
            if s.kind == "fly" or s.kind == "travel" then
                if seen then break end -- the next trip
            else
                if not Waiting(s, gated) then return false end
                seen = true
            end
        end
    end
    return seen
end

-- Raptors and plainstriders live all over: no trip of their own while something else in your log is
-- close by. The nearest such step goes first and you kill them on the way (the tracker says "While
-- you walk"). The owner hunted plainstriders next to the mushrooms of Fungal Spores, planned as
-- another trip after handing in the plainstriders (2026-12-27).
local RIDE_NEAR = 400 -- yards, as ZoneGuide.Walk counts them (1000: more walking, it left work behind)
local function RideAlong(plan, current)
    local ZG, C = QCB.ZoneGuide, QCB.Catchup
    local s = current and plan.steps[current]
    if not (s and s.kind == "objectives" and s.quest and not s.dungeon and not s.asked and ZG.RoamFor and ZG.RoamFor(s.quest)
        and QCB.IsOnQuest(s.quest) and not Ready(s.quest)) then return false end
    local here = C.PlayerWorldPos()
    if not here then return false end
    local best, bestD, first = nil, RIDE_NEAR, {}
    for i = current, #plan.steps do
        local x = plan.steps[i]
        if not x.done and (x.kind == "travel" or x.kind == "fly") then break end
        if x.quest and not x.done then
            -- (its own first step left: not something you still have to loot or buy before it)
            if not first[x.quest] and x.kind == "objectives" and not x.waiting and not x.skipped and not x.group and not x.dungeon
                and x.place and QCB.IsOnQuest(x.quest) and not Ready(x.quest) and not ZG.RoamFor(x.quest) then
                local d = ZG.Walk(here, C.WorldPos(x.place))
                if d and d < bestD then best, bestD = i, d end
            end
            first[x.quest] = true
        end
    end
    if not best then return false end
    local x = table.remove(plan.steps, best)
    table.insert(plan.steps, current, x)
    Diary("on the way", ("%s first, %s while you walk"):format(QCB.QuestName(x.quest), QCB.QuestName(s.quest)))
    return true
end

-- At an NPC (or a few steps from one) with something planned for later that you can do now: do it now, not
-- on another trip. A hand-in or a new level opens quests the route had further on (Gar'Thok in Razor
-- Hill: back three times).
local AT_NPC = 30 -- yards (60 and 100: a little less walking, but it reshuffled the next steps)
local LOG_ROOM = 18 -- quests in your log; with more, those far ahead stay where they are
local SOON = 12 -- steps
local function AskHere(plan, current)
    local C, steps = QCB.Catchup, plan.steps
    if not current then return false end
    if steps[current].asked or steps[current].top then return false end -- (you put that one next yourself)
    -- (where you really are: you may have done steps in another order than the route)
    local me, at, prev = C.PlayerWorldPos(), nil, nil
    local best = AT_NPC
    for _, s in ipairs(me and steps or {}) do
        if s.done and s.who and s.place and (s.kind == "accept" or s.kind == "turnin") then
            local p = C.WorldPos(s.place)
            local d = p and C.Distance(me, p) or 1e9
            if d < best then best, at, prev = d, p, s end
        end
    end
    if not at then return false end
    local level, room, found = UnitLevel("player"), #LogQuests() < LOG_ROOM, {}
    local mine = {} -- quests with a step of their own before it (something to loot first)
    local open = 0 -- how many open steps ahead
    for i = current, #steps do
        local s = steps[i]
        if not s.done and not s.waiting then open = open + 1 end
        if s.quest and not s.done then
            local p = (s.kind == "accept" or s.kind == "turnin") and not mine[s.quest] and not s.waiting and not s.skipped
                and not s.dungeon and not s.fromItem and s.who and s.place and C.WorldPos(s.place)
            local ok = false
            if p and (C.Distance(at, p) or 1e9) <= AT_NPC then
                if s.kind == "turnin" then ok = Ready(s.quest)
                else
                    local q = QCB.quests[s.quest]
                    ok = (room or i - current < SOON) and q and (q.req or 0) <= level and QCB.Status(s.quest) == ST.AVAILABLE
                        and ns.DB.CanTake(s.quest) ~= false
                end
            end
            if ok then
                table.insert(found, { s = s, i = i, open = open, d = s.who == prev.who and 0 or C.Distance(at, p) })
            else
                mine[s.quest] = true
            end
        end
    end
    -- all of it comes next anyway: the steps you see stay as they are (TidyStop looks at the way round)
    if #found == 0 or found[#found].open == #found then return false end
    -- the NPC you're at first, then the nearest one, whole, before the next
    table.sort(found, function(a, b) if a.d ~= b.d then return a.d < b.d end return a.i < b.i end)
    local changed = false
    for k, f in ipairs(found) do
        local to = current + k - 1
        if steps[to] ~= f.s then
            for i = to + 1, #steps do if steps[i] == f.s then table.remove(steps, i); break end end
            table.insert(steps, to, f.s)
            changed = true
            if f.open > #found then
                Diary("while here", ("%s: %s now, not on another trip"):format(QCB.QuestName(f.s.quest), f.s.kind == "accept" and "picked up" or "handed in"))
            end
        end
    end
    return changed
end

-- A stop in a town: the hand-ins and pickups at NPCs close together that come next. Quests finished early
-- are put in one by one, so together they can zigzag (Ratchet, 2026-12-28: Wrenix, Mebok, Gazlowe,
-- Dizzywig, Gazlowe, 541 yards where 450 do). The fewest visits, then the shortest walk from where you
-- come from to where you go next.
local STOP_NEAR = 150 -- yards from one NPC to the next
local STOP_SAVES = 30 -- yards: less isn't worth changing the steps you see
local function TidyStop(plan, current)
    local C, steps = QCB.Catchup, plan.steps
    if not current then return false end
    local acts, npcs, slots, picked, last = {}, {}, {}, {}, nil
    local next_
    for i = current, #steps do
        local s = steps[i]
        -- (the objectives of a quest picked up in this stop, waiting for a level: the pickup can't move past
        -- them. The Monster Surfaces at 39: "kill" came before "accept")
        if s.waiting and not s.done and s.quest and picked[s.quest] then next_ = i; break end
        if not s.done and not s.waiting then
            local p = (s.kind == "accept" or s.kind == "turnin") and s.quest and s.who and s.place and not s.asked and not s.top
                and not s.skipped and not s.dungeon and not s.fromItem and C.WorldPos(s.place)
            if not p or (last and (C.Distance(last, p) or 1e9) > STOP_NEAR) or #acts >= 20 then next_ = i; break end
            last = p
            table.insert(acts, { s = s, pos = p, who = s.who, need = {} })
            table.insert(slots, i)
            if s.kind == "accept" then picked[s.quest] = true end
        end
    end
    if #acts < 2 then return false end
    local at = {}
    for i, a in ipairs(acts) do
        at[a.s.kind .. a.s.quest] = i
        if not npcs[a.who] then npcs[a.who] = true; table.insert(npcs, a) end
    end
    if #npcs < 3 or #npcs > 8 then return false end -- (two: nothing to choose)
    for _, a in ipairs(acts) do
        if a.s.kind == "turnin" then
            table.insert(a.need, at["accept" .. a.s.quest])
        else
            local q = QCB.quests[a.s.quest] or {}
            for _, x in ipairs(q.preGroup or {}) do table.insert(a.need, at["turnin" .. x]) end
            local open, first = not q.preSingle or #q.preSingle == 0, nil
            for _, x in ipairs(q.preSingle or {}) do
                if QCB.IsCompleted(x) then open = true end
                first = first or at["turnin" .. x]
            end
            if not open then table.insert(a.need, first) end
        end
    end
    local from = C.PlayerWorldPos()
    local goal = next_ and steps[next_].place and C.WorldPos(steps[next_].place)
    local function dist(a, b)
        local d = a and b and C.Distance(a, b)
        return d and d < 1e5 and d or 0
    end
    -- every state: what's done (a string of 0 and 1) and where you are; one more visit per round
    local n = #acts
    local function visit(done, who)
        local new, order = {}, {}
        for i = 1, n do new[i] = done[i] end
        local more = true
        while more do
            more = false
            for i, a in ipairs(acts) do
                if a.who == who and not new[i] then
                    local ok = true
                    for _, k in pairs(a.need) do if not new[k] then ok = false end end
                    if ok then new[i] = true; table.insert(order, i); more = true end
                end
            end
        end
        return new, order
    end
    local function key(done, who)
        local t = {}
        for i = 1, n do t[i] = done[i] and "1" or "0" end
        return table.concat(t) .. who
    end
    -- what the steps do now
    local visits, yards, prev, who = 0, 0, from, nil
    for _, a in ipairs(acts) do
        yards = yards + dist(prev, a.pos)
        prev = a.pos
        if a.who ~= who then visits = visits + 1; who = a.who end
    end
    yards = yards + dist(prev, goal)
    local layer, best = { { done = {}, count = 0, yards = 0, pos = from } }, nil
    for round = 1, visits do
        local nextLayer, index = {}, {}
        for _, st in ipairs(layer) do
            for _, npc in ipairs(npcs) do
                if npc.who ~= st.who then
                    local done, order = visit(st.done, npc.who)
                    if #order > 0 then
                        local e = { done = done, count = st.count + #order, who = npc.who, pos = npc.pos, order = order, from = st,
                            yards = st.yards + dist(st.pos, npc.pos) }
                        local k = key(done, npc.who)
                        local old = index[k]
                        if not old then table.insert(nextLayer, e); index[k] = #nextLayer
                        elseif nextLayer[old].yards > e.yards then nextLayer[old] = e end
                    end
                end
            end
        end
        for _, e in ipairs(nextLayer) do
            if e.count == n then
                local y = e.yards + dist(e.pos, goal)
                if not best or y < best.total then best = e; best.total = y; best.visits = round end
            end
        end
        if best then break end
        layer = nextLayer
    end
    if not best then return false end
    if not (best.visits < visits or yards - best.total >= STOP_SAVES) then return false end
    local order, e = {}, best
    while e and e.order do
        for k = #e.order, 1, -1 do table.insert(order, 1, acts[e.order[k]].s) end
        e = e.from
    end
    for i, s in ipairs(order) do steps[slots[i]] = s end
    Diary("town order", ("%d NPCs, %d visits, %d yards less"):format(#npcs, best.visits, math.floor(yards - best.total)))
    return true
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
        local fight = s.kind == "objectives" or (s.kind == "collect" and not s.got)
        local need = fight and s.quest
            and (s.needLevel or (QCB.ZoneGuide.MobNeed and QCB.ZoneGuide.MobNeed(s.quest))) or 0
        if fight and s.quest and not gated[s.quest] and need > level
            and not (C_QuestLog.IsComplete and C_QuestLog.IsComplete(s.quest)) then
            gated[s.quest] = "mobs"
        end
    end
    -- something to buy first (the Deadly Blunderbuss Pixel wants for Warsong Supplies): the whole quest
    -- waits until it's in your bags, and the tracker says what to buy (the owner, 2026-12-30)
    plan.buyFirst = nil
    for _, s in ipairs(plan.steps) do
        local id = s.quest
        local buy = id and not s.done and not s.skipped and gated[id] ~= true
            and not (plan.blocked and plan.blocked[id]) and QCB.ZoneGuide.BuyFirst(id)
        if buy and ItemCount(buy.id) == 0 and ItemCount(buy.gives) == 0 and not QCB.IsCompleted(id)
            and not (C_QuestLog.IsComplete and C_QuestLog.IsComplete(id)) then
            if not gated[id] then
                plan.buyFirst = plan.buyFirst or {}
                table.insert(plan.buyFirst, { id = buy.id, name = buy.name, quest = id })
            end
            gated[id] = true
            for _, x in ipairs(plan.steps) do if x.quest == id and not x.done then x.needsItem = buy.name end end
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
    -- two trips to the same zone with no quest step between (left over from replans): keep the last one
    do
        local keep, n = {}, #plan.steps
        for i, s in ipairs(plan.steps) do
            local dup = false
            if (s.kind == "fly" or s.kind == "travel") and not s.skipped then
                for j = i + 1, n do
                    local t = plan.steps[j]
                    if t.quest or t.kind == "level" or t.kind == "farm" then break end
                    if (t.kind == "fly" or t.kind == "travel") and t.toZone == s.toZone then dup = true; break end
                end
            end
            if not dup then table.insert(keep, s) end
        end
        if #keep < n then plan.steps = keep end
    end

    -- quests waiting on one you skipped: they stay (and come back with it), they just wait
    local skipped = State().skipped or {}
    -- every quest before a goal in its chain (from the quest data, not from what's offered now:
    -- a quest "not offered" would cut the path there)
    local goalPath = {}
    local function before(id, depth)
        if goalPath[id] or depth > 60 then return end
        goalPath[id] = true
        local q = QCB.quests[id]
        for _, l in ipairs({ q and q.preGroup or {}, q and q.preSingle or {} }) do
            for _, pq in ipairs(l) do if not QCB.IsCompleted(pq) then before(pq, depth + 1) end end
        end
    end
    for id in pairs(State().goals or {}) do before(id, 0) end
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
                local can, why, final = ns.DB.CanTake(s.quest)
                -- a quest on the way to a goal you chose stays unless it's gone for good (a quest
                -- giver who "didn't offer it" may only have been hidden: Marduke, a ghost you see
                -- with the Spectral Essence, took Ras Frostwhisper's whole chain with him)
                if can == false and not final and goalPath[s.quest] then can = true end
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
    -- trips at the end with nothing to do after them (their quests were dropped): out, not "Travel to
    -- Arathi Highlands, Eastern Plaguelands, Western Plaguelands" with no quest between
    do
        local keep, ahead = {}, false
        for i = #plan.steps, 1, -1 do
            local s = plan.steps[i]
            if (s.kind == "fly" or s.kind == "travel") and not s.done and not s.skipped then
                if ahead then table.insert(keep, 1, s) end
            else
                if not s.done then ahead = true end
                table.insert(keep, 1, s)
            end
        end
        if #keep < #plan.steps then plan.steps = keep end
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
            s.laterDone = laterDone or nil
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
            if current and (s.kind == "fly" or s.kind == "travel") and not s.laterDone then s.reached = nil end
            s.done = StepDone(s, here, current == nil)
            s.waiting = not s.done and (Waiting(s, gated)
                or ((s.kind == "fly" or s.kind == "travel") and TripWaits(plan.steps, i, gated))) or nil
            if not s.done and not s.waiting then
                current = current or i
                left = left + 1
            end
        end
        -- in the middle of a dungeon run (some of its group steps done, some not): nothing from
        -- outside comes in between (a level-up inside used to bring back a step that waited for
        -- its mobs, and the run fell apart)
        -- (only steps that came back from before the run: what the run itself needs stays)
        local lastDone, open, needed = {}, {}, {}
        for i, s in ipairs(plan.steps) do
            if s.group and s.dungeon and s.kind == "objectives" and not s.skipped then
                if s.done then lastDone[s.dungeon] = i else open[s.dungeon] = true end
            end
            if s.dungeon and s.quest and not s.done then needed[s.quest] = true end
        end
        for d, last in pairs(lastDone) do
            if open[d] and current and current < last then
                local changed = false
                for i = current, last - 1 do
                    local s = plan.steps[i]
                    if not s.done and not s.waiting and s.dungeon ~= d and not (s.quest and needed[s.quest]) then
                        s.waiting, left, changed = true, left - 1, true
                    end
                end
                if changed then
                    current = nil
                    for i, s in ipairs(plan.steps) do
                        if not s.done and not s.waiting then current = i; break end
                    end
                end
            end
        end
    end
    Walkthrough()
    if RideAlong(plan, current) then Walkthrough() end
    if AskHere(plan, current) then Walkthrough() end
    if TidyStop(plan, current) then Walkthrough() end
    -- about to leave a valley, cave or camp while a quest there just opened up (the one you
    -- handed in unlocked it): pick it up before you go
    -- The same for a quest in your log with something left to do there (one you picked up yourself
    -- is planned after the next 12 steps, and those can lead through its valley).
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
            -- in your log, to be done in there now, and nothing of it left to do before it
            local function openHere(a, j)
                if a.done or a.waiting or a.group or a.dungeon or not a.quest or not inside(a, p) then return false end
                if not (a.kind == "collect" or a.kind == "objectives" or a.kind == "turnin") then return false end
                if not QCB.IsOnQuest(a.quest) or (a.kind == "turnin" and not Ready(a.quest)) then return false end
                for k = current + moved, j - 1 do
                    local b = plan.steps[k]
                    if b.quest == a.quest and not b.done then return false end
                end
                return true
            end
            local j = current + 1
            while j <= #plan.steps do
                local a = plan.steps[j]
                local q = a.kind == "accept" and not a.done and a.quest and QCB.quests[a.quest]
                local pickUp = q and (q.req or 0) <= level and QCB.Status(a.quest) == ST.AVAILABLE and inside(a, p)
                if pickUp or openHere(a, j) then
                    table.remove(plan.steps, j)
                    table.insert(plan.steps, current + moved, a)
                    moved = moved + 1
                    -- and what you do for it there (the objectives, handing it in), right after
                    local k = j + 1
                    while k <= #plan.steps do
                        local b = plan.steps[k]
                        if b.quest == a.quest and not b.done and not inside(b, p) then break end
                        if b.quest == a.quest and not b.done and inside(b, p)
                            and (b.kind == "collect" or b.kind == "objectives" or b.kind == "turnin") then
                            table.remove(plan.steps, k)
                            table.insert(plan.steps, current + moved, b)
                            moved = moved + 1
                        end
                        k = k + 1
                    end
                    Diary("pocket", ("%s: %s before you leave %s"):format(QCB.QuestName(a.quest), pickUp and "picked up" or "done", p.name or "there"))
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
    -- a dungeon run just finished (every quest's objectives inside are done): the levels you got
    -- there change what's worth doing next, so the route after its hand-ins is planned again now
    -- instead of keeping the next 12 steps
    plan.runsDone = plan.runsDone or {}
    local runOpen, runSeen = {}, {}
    for _, s in ipairs(plan.steps) do
        if s.kind == "objectives" and s.group and s.dungeon then
            runSeen[s.dungeon] = true
            if not s.done then runOpen[s.dungeon] = true end
        end
    end
    for d in pairs(runSeen) do
        if not runOpen[d] and not plan.runsDone[d] then
            plan.runsDone[d] = true
            -- keep the steps up to the last hand-in of a quest from that dungeon
            local runQuest, lock, n = {}, 0, 0
            for _, s in ipairs(plan.steps) do
                if s.kind == "objectives" and s.dungeon == d then runQuest[s.quest] = true end
            end
            for _, s in ipairs(plan.steps) do
                if not s.done and s.kind ~= "train" then
                    n = n + 1
                    if s.quest and runQuest[s.quest] then lock = n end
                end
            end
            local name = QCB.DungeonName(d) or QCB.ZoneName(d)
            C_Timer.After(1, function()
                if Journey.plan == plan and Journey.IsActive() then
                    Diary("dungeon run", name .. ": planned again from your new level")
                    Journey.Extend("after " .. name, lock)
                end
            end)
        end
    end
    if quiet then return end
    if Journey.IsActive() and not pendingFix then
        -- a quest in your log that isn't in the route (you picked it up yourself, or the route
        -- lost it): fit it in after the locked steps
        local inRoute = InRoute(plan)
        local missing
        for _, id in ipairs(WantedLog()) do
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
    if plan and #plan.steps == 0 and Journey.Manual() then
        QCB.Print("Your journey is empty: choose what to do on the Journey page (/qw).")
    elseif plan and #plan.steps == 0 then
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
    if s.kind == "collect" then return (s.buy and "Buy " or "Get ") .. Journey.ItemNames(s) .. " for " .. q end
    if s.kind == "objectives" then return q .. " (objectives)" end
    if s.kind == "train" then return "Train new spells" end
    if s.kind == "travel" then return "Travel to " .. tostring(QCB.ZoneName(s.toZone)) end
    if s.kind == "fly" then return "Fly to " .. tostring(s.dest or QCB.ZoneName(s.toZone)) end
    if s.kind == "level" then return "Reach level " .. tostring(s.level) end
    if s.kind == "farm" then return Journey.FarmText(s) end
    return s.kind or ""
end

-- What skipping a step does (the circle's tooltip)
function Journey.SkipMeaning(s)
    if not s then return "" end
    if s.kind == "accept" and not (s.quest and QCB.IsOnQuest(s.quest)) then
        return "The quest is left out of your journey, with its later steps."
    elseif s.kind == "turnin" then
        return "The quest stays in your log but leaves the route until you bring it back."
    elseif s.kind == "collect" then
        return "Moves on to the quest's objective."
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
        -- (a quest can have several items to get first, each its own step: Broken Alliances)
        local function key(x)
            local k = x.kind
            for _, it in ipairs(x.kind == "collect" and x.items or {}) do k = k .. ":" .. tostring(it.id) end
            return k
        end
        local seen, out, own = {}, {}, key(s)
        for _, x in ipairs(plan.steps) do
            local mine = x.quest == s.quest and not x.done and not x.skipped
            local k = mine and key(x)
            if mine and k == own then
                if x == s then table.insert(out, x) end
            elseif mine then
                if not seen[k] then seen[k] = true; table.insert(out, x) end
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
    -- a quest of a chain you added: the whole chain moves
    local g = Journey.ChainGoal(questId)
    local goal = g and State().goals[g]
    if goal and where == "next" and goal.mode ~= "next" then
        goal.mode, goal.added = "next", time()
        Diary("do next", QCB.QuestName(questId) .. ", with its chain")
        Journey.Extend("do next", 0)
        QCB.Print(("%s: its chain stays on top until it's done."):format(QCB.QuestName(questId)))
        return
    elseif goal and where ~= "next" and goal.mode == "next" then
        goal.mode = "fits"
        local ids, drop, was = QCB.UnlockPath(g) or { g }, {}, {}
        -- the next steps are planned without it, then it goes after them
        for _, id in ipairs(ids) do drop[id] = true; was[id] = State().skipped[id]; State().skipped[id] = true end
        local rest = {}
        for _, s in ipairs(plan.steps) do
            if s.done or not (s.quest and drop[s.quest]) then table.insert(rest, s) end
        end
        plan.steps = rest
        Diary("do later", QCB.QuestName(questId) .. ", with its chain")
        Journey.Extend("do later", 0)
        for _, id in ipairs(ids) do State().skipped[id] = was[id] end
        Journey.Extend("do later: its chain")
        return
    end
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
    for k, s in ipairs(mine) do
        s.asked = where == "next" or nil -- (you want it now: nothing goes before it)
        table.insert(rest, at + k - 1, s)
    end
    plan.steps = rest
    Journey.PlaceTraining()
    Diary(where == "next" and "do next" or "do later", QCB.QuestName(questId))
    Save()
    Journey.Update()
end

----------------------------------------------------------------------------------------------
-- Your goals: a quest you want (for a reward, a bag, a chain) added to the journey with the
-- quests it needs first. "fits": planned after the locked steps where the route suits it best.
-- "next": right now, from where you stand, and it stays on top until it's done (PlaceTop).
--  State().goals[questId] = { mode, item, added }
----------------------------------------------------------------------------------------------

local function Goals()
    local s = State()
    s.goals = s.goals or {}
    return s.goals
end
Journey.Goals = Goals

----------------------------------------------------------------------------------------------
-- Dungeons you chose to do. The journey levels you zone by zone; a dungeon goes in only when
-- you add it. Then its quests are planned like the others: picked up on the way first, one
-- visit to the dungeon (with a group), handed in after. Once the run is done the rest of the
-- route is planned again from your new level.
--  State().dungeons[dungeonId] = { added = time() }
----------------------------------------------------------------------------------------------

local function DungeonGoals()
    local s = State()
    s.dungeons = s.dungeons or {}
    return s.dungeons
end
Journey.DungeonGoals = DungeonGoals

-- How far above your level a dungeon quest may start and still be part of this visit (the
-- dungeon's quests for much later, Scarlet Monastery's Cathedral at 20, are a later visit)
local DUNGEON_REQ_ABOVE = 4

-- Given by an NPC of the other faction only, or one standing in the other faction's capital
-- (In Search of Thaelrid starts in Darnassus; the data says any race may take it)
local ENEMY_CAPITALS = {
    Horde = { [1519] = true, [1537] = true, [1657] = true },     -- Stormwind, Ironforge, Darnassus
    Alliance = { [1637] = true, [1638] = true, [1497] = true },  -- Orgrimmar, Thunder Bluff, Undercity
}
local function OtherFactionGiver(id)
    local sb = ns.DB.Quest.startedBy and ns.DB.Quest.startedBy(id)
    local npcs = type(sb) == "table" and sb[1]
    if type(npcs) ~= "table" or not npcs[1] then return false end
    local faction = UnitFactionGroup("player")
    local mine = (faction == "Horde") and "H" or "A"
    local enemy = ENEMY_CAPITALS[faction] or {}
    for _, n in ipairs(npcs) do
        local f = ns.DB.Npc.friendlyToFaction and ns.DB.Npc.friendlyToFaction(n)
        local friendly = type(f) ~= "string" or f == "" or f:find(mine)
        if friendly then
            local spawns = ns.DB.Npc.spawns and ns.DB.Npc.spawns(n)
            local inEnemyCity = type(spawns) == "table" and next(spawns) ~= nil
            for z in pairs(type(spawns) == "table" and spawns or {}) do
                if not enemy[z] then inEnemyCity = false end
            end
            if not inEnemyCity then return false end
        end
    end
    return true
end

-- A quest whose way there goes through another dungeon's quests (Blackrock Depths' The
-- Challenge comes after Stratholme and Scholomance quests): a goal of its own, not this visit
local function ThroughOtherDungeon(id, d)
    for _, p in ipairs(QCB.UnlockPath(id) or {}) do
        local pd = p ~= id and not QCB.IsCompleted(p) and QCB.DungeonOf(p)
        if pd and pd ~= d then return true end
    end
    return false
end

-- A quest on the way that starts on the other continent (The Power to Destroy... for
-- Ragefire Chasm starts in the Undercity): the run would wait for a boat trip
local function StartsAcrossSea(id, cont)
    local sb = ns.DB.Quest.startedBy and ns.DB.Quest.startedBy(id)
    if type(sb) ~= "table" then return false end
    local lists = { { sb[1], ns.DB.Npc }, { sb[2], ns.DB.Object } }
    for _, l in ipairs(lists) do
        for _, eid in ipairs(type(l[1]) == "table" and l[1] or {}) do
            local spawns = l[2] and l[2].spawns and l[2].spawns(eid)
            for z in pairs(type(spawns) == "table" and spawns or {}) do
                if not QCB.IsDungeon(z) then
                    local c = QCB.ContinentName(QCB.ParentZone(z) or z)
                    if c == cont or c == "Other" then return false end
                elseif QCB.DungeonId(z) then
                    return false
                end
            end
        end
    end
    return lists[1][1] ~= nil or lists[2][1] ~= nil
end
local function PathAcrossSea(id, d)
    local e = QCB.DungeonEntrance(d)
    e = type(e) == "table" and e[1]
    if not (type(e) == "table" and e[1]) then return false end
    local cont = QCB.ContinentName(QCB.ParentZone(e[1]) or e[1])
    for _, p in ipairs(QCB.UnlockPath(id) or { id }) do
        if not QCB.IsCompleted(p) and not QCB.IsOnQuest(p) and StartsAcrossSea(p, cont) then return true end
    end
    return false
end

-- A dungeon's quests you can still do: not done, for you, the way to them open, not for much
-- later, all on the dungeon's continent (sorted)
function Journey.DungeonQuests(d, level)
    local out = {}
    if not d then return out end
    level = level or UnitLevel("player")
    local skipped = State().skipped
    for id, q in pairs(QCB.quests or {}) do
        if not q.repeatable and not skipped[id] and not QCB.IsCompleted(id) and QCB.DungeonOf(id) == d
            and (q.req or 0) <= level + DUNGEON_REQ_ABOVE then
            local mine = QCB.IsOnQuest(id)
            if not mine then
                local can, _, past = ns.DB.CanTake(id)
                mine = can ~= false and not past and QCB.UnlockPath(id) ~= nil
                    and not OtherFactionGiver(id) and not ThroughOtherDungeon(id, d) and not PathAcrossSea(id, d)
            end
            if mine then table.insert(out, id) end
        end
    end
    table.sort(out)
    return out
end

-- { [questId] = dungeonId } for every dungeon you added (what the planner may plan inside one).
-- A dungeon with nothing left to do leaves your goals.
-- (the quests a dungeon had when you added it: what's left of those, so the visit is the one you
-- chose and doesn't grow as you level)
local function GoalDungeonQuests(d)
    local g = DungeonGoals()[d]
    if not (g and type(g.quests) == "table") then return Journey.DungeonQuests(d) end
    local open, skipped = {}, State().skipped
    for _, id in ipairs(g.quests) do
        if not QCB.IsCompleted(id) and not skipped[id] then
            local can, _, past = ns.DB.CanTake(id)
            if QCB.IsOnQuest(id) or (can ~= false and not past) then table.insert(open, id) end
        end
    end
    return open
end
Journey.GoalDungeonQuests = GoalDungeonQuests

function Journey.DungeonQuestSet()
    local set = {}
    for d in pairs(DungeonGoals()) do
        local ids = GoalDungeonQuests(d)
        if #ids == 0 then
            DungeonGoals()[d] = nil
            Diary("dungeon done", QCB.DungeonName(d) or tostring(d))
        end
        for _, id in ipairs(ids) do
            set[id] = d
            -- the quests before it too (Disharmony of Flame before Commander Gor'shak): with a
            -- group, their elites are fine
            for _, p in ipairs(QCB.UnlockPath(id) or {}) do if set[p] == nil then set[p] = d end end
        end
    end
    -- a quest you added for its reward (a ring from Stratholme): its dungeon steps are your choice
    -- too, so they go in like a dungeon you added (it was left out as "dungeon quest" before)
    for qid in pairs(Goals()) do
        local d = Journey.GoalDungeon(qid)
        if d then
            for _, p in ipairs(QCB.UnlockPath(qid) or { qid }) do
                if set[p] == nil then set[p] = QCB.DungeonOf(p) or d end
            end
        end
    end
    return set
end

-- The dungeon a goal's way leads through (its own quest's, else the first on its path), or nil
function Journey.GoalDungeon(qid)
    local d = QCB.DungeonOf(qid)
    if d then return d end
    for _, p in ipairs(QCB.UnlockPath(qid) or {}) do
        if not QCB.IsCompleted(p) and QCB.DungeonOf(p) then return QCB.DungeonOf(p) end
    end
    return nil
end

-- Dungeons an endgame goal added: its chain may need more than one visit
function Journey.MultiRunSet()
    local set
    for d, g in pairs(DungeonGoals()) do
        if g.endgame then
            set = set or {}
            set[d] = true
            for _, other in ipairs(QCB.DungeonGroup and QCB.DungeonGroup(d) or {}) do set[other] = true end
        end
    end
    -- a reward goal's chain may go in and out of its dungeon (Penelope's Rose: three quests in
    -- Scholomance, each handed in at Caer Darrow)
    for qid in pairs(Goals()) do
        for _, p in ipairs(QCB.UnlockPath(qid) or { qid }) do
            local d = not QCB.IsCompleted(p) and QCB.DungeonOf(p)
            if d then
                set = set or {}
                set[d] = true
                for _, other in ipairs(QCB.DungeonGroup and QCB.DungeonGroup(d) or {}) do set[other] = true end
            end
        end
    end
    return set
end

function Journey.IsDungeonGoal(d) return d ~= nil and DungeonGoals()[d] ~= nil end

-- Levels a dungeon is for, from its quests: lowest level to pick one up, highest quest level
-- (worked out once for every dungeon: the page asks on every refresh)
local dungeonLevels, dungeonLevelsFor
local function AllDungeonLevels()
    if dungeonLevelsFor ~= QCB.quests then
        dungeonLevels, dungeonLevelsFor = {}, QCB.quests
        for id, q in pairs(QCB.quests or {}) do
            local d = QCB.DungeonOf(id)
            if d and not q.repeatable then
                local req, ql = q.req or 1, q.level or 0
                if ql > 0 then
                    local e = dungeonLevels[d] or {}
                    e.lo = math.min(e.lo or req, req)
                    e.hi = math.max(e.hi or ql, ql)
                    dungeonLevels[d] = e
                end
            end
        end
    end
    return dungeonLevels
end
-- The usual levels for a group in each dungeon (its quests alone span too wide: Blackrock Depths
-- has quests from 40); dungeons not listed (Blackmaw Hold) keep the range of their quests
local DUNGEON_RANGE = {
    [2437] = { 13, 18 }, [718] = { 17, 24 }, [1581] = { 17, 26 }, [209] = { 22, 30 }, [719] = { 24, 32 },
    [717] = { 24, 32 }, [133] = { 29, 38 }, [721] = { 29, 38 }, [491] = { 30, 40 }, [796] = { 34, 45 }, [722] = { 37, 46 },
    [1337] = { 41, 51 }, [1176] = { 44, 54 }, [2100] = { 46, 55 }, [1477] = { 50, 56 }, [1584] = { 52, 60 },
    [1583] = { 55, 60 }, [2557] = { 55, 60 }, [2057] = { 58, 60 }, [2017] = { 58, 60 },
}
function Journey.DungeonLevels(d)
    local r = DUNGEON_RANGE[d]
    if r then return r[1], r[2] end
    local e = AllDungeonLevels()[d]
    if e then return e.lo, e.hi end
end

-- Dungeons worth a look at your level: { {id, name, quests, lo, hi}, ... }, closest first
-- Raids and battlegrounds aren't a run with a group of five: not in this list (raids come with
-- the endgame goals)
local NOT_A_DUNGEON_RUN = {
    [1977] = true, [2159] = true, [2677] = true, [2717] = true, [3428] = true, [3429] = true, [3456] = true,
    [2597] = true, [3277] = true, [3358] = true,
}
Journey.NOT_A_DUNGEON_RUN = NOT_A_DUNGEON_RUN
function Journey.DungeonsForLevel(level)
    level = level or UnitLevel("player")
    local list = {}
    for d, e in pairs(AllDungeonLevels()) do
        if not NOT_A_DUNGEON_RUN[d] then
            local lo, hi = Journey.DungeonLevels(d)
            if lo and hi and hi >= level - 2 and lo <= level + 3 then
                local n = #Journey.DungeonQuests(d)
                if n > 0 or DungeonGoals()[d] then
                    table.insert(list, { id = d, name = QCB.DungeonName(d) or QCB.ZoneName(d), quests = n, lo = lo, hi = hi })
                end
            end
        end
    end
    table.sort(list, function(a, b) return a.lo < b.lo or (a.lo == b.lo and a.name < b.name) end)
    return list
end

function Journey.AddDungeon(d)
    if not d then return end
    local ids = Journey.DungeonQuests(d)
    local name = QCB.DungeonName(d) or QCB.ZoneName(d)
    if #ids == 0 then QCB.Print(("Nothing left for you to do in %s."):format(name)); return end
    DungeonGoals()[d] = { added = time(), quests = ids }
    Diary("dungeon", ("%s: %d quest(s)"):format(name, #ids))
    if not Journey.IsActive() then
        Journey.Start()
    else
        Journey.Extend("dungeon " .. name)
    end
    QCB.Print(("Added to your journey: %s (%d quests). Pick them up on the way, then go with a group."):format(name, #ids))
end

function Journey.RemoveDungeon(d)
    if not (d and DungeonGoals()[d]) then return end
    DungeonGoals()[d] = nil
    local name = QCB.DungeonName(d) or QCB.ZoneName(d)
    Diary("dungeon removed", name)
    -- its quests leave the route unless you have them already
    if Journey.plan then
        for _, id in ipairs(GoalDungeonQuests(d)) do
            if not QCB.IsOnQuest(id) and not Journey.IsGoal(id) then RemoveQuest(id) end
        end
    end
    if Journey.IsActive() then Journey.Extend("dungeon removed: " .. name) end
end

----------------------------------------------------------------------------------------------
-- Endgame goals (owner's request, 2026-12-03): keys, attunements and Tier 0.5. Each is a quest
-- chain in QuestieDB, found by the name of its last quest (the version for your faction and
-- class); adding one puts the whole chain in your journey, with the dungeons it needs. Keys that
-- only drop (Stratholme, Dire Maul) add their dungeon. Raids WoW Forever hasn't opened yet are
-- listed as not open, and can't be added.
--  State().endgame[key] = { added, final = questId }
----------------------------------------------------------------------------------------------

-- Raids open on WoW Forever ([areaId] = true). None yet (2026-12): Nefarian, Ragnaros and
-- Onyxia aren't in the game.
local RAID_OPEN = {}

local ENDGAME = {
    { key = "ubrs", group = "key", title = "Upper Blackrock Spire", what = "Seal of Ascension", item = 12344,
      finals = { "Seal of Ascension" } },
    { key = "scholo", group = "key", title = "Scholomance", what = "Skeleton Key", item = 13704,
      finals = { "The Key to Scholomance" } },
    { key = "strat", group = "key", title = "Stratholme, the back gate", what = "Key to the City", item = 12382,
      dungeon = 2017, from = "Magistrate Barthilas" },
    { key = "dm", group = "key", title = "Dire Maul North and West", what = "Crescent Key", item = 18249,
      dungeon = 2557, from = "Pusillin" },
    { key = "t05", group = "tier", title = "Tier 0.5", what = "Dungeon Set 2, your class's chain",
      finals = { "Saving the Best for Last" } },
    { key = "ony", group = "raid", raid = 2159, title = "Onyxia's Lair", what = "Drakefire Amulet", item = 16309,
      finals = { "Blood of the Black Dragon Champion", "Drakefire Amulet" } },
    { key = "mc", group = "raid", raid = 2717, title = "Molten Core", what = "Attunement to the Core",
      finals = { "Attunement to the Core" } },
    { key = "bwl", group = "raid", raid = 2677, title = "Blackwing Lair", what = "Blackhand's Command",
      finals = { "Blackhand's Command" } },
}
Journey.ENDGAME = ENDGAME

local function EndgameState()
    local s = State()
    s.endgame = s.endgame or {}
    return s.endgame
end
Journey.EndgameGoals = EndgameState

local function EndgameDef(key)
    for _, g in ipairs(ENDGAME) do if g.key == key then return g end end
end

-- The whole chain to a quest, earlier quests first, done ones included (for "3 of 7")
local function FullChain(id, out, seen, depth)
    out, seen, depth = out or {}, seen or {}, depth or 0
    if seen[id] or depth > 40 then return out end
    seen[id] = true
    local q = QCB.quests and QCB.quests[id]
    if q then
        for _, p in ipairs(q.preGroup or {}) do FullChain(p, out, seen, depth + 1) end
        if q.preSingle and q.preSingle[1] then
            -- one of these: the one you did, else the one the route would take
            local pick
            for _, p in ipairs(q.preSingle) do if QCB.IsCompleted(p) then pick = p; break end end
            if not pick then
                for _, p in ipairs(q.preSingle) do if QCB.quests[p] and QCB.UnlockPath(p) then pick = p; break end end
            end
            if pick then FullChain(pick, out, seen, depth + 1) end
        end
    end
    table.insert(out, id)
    return out
end

-- Someone who gives this quest stands in the world (or it starts from an item). QuestieDB keeps
-- replaced versions of a quest, given by an NPC that isn't there any more.
local function GiverPlaced(id)
    local sb = ns.DB.Quest.startedBy and ns.DB.Quest.startedBy(id)
    if type(sb) ~= "table" then return false end
    if type(sb[3]) == "table" and next(sb[3]) then return true end
    for i, entity in ipairs({ ns.DB.Npc, ns.DB.Object }) do
        for _, eid in ipairs(type(sb[i]) == "table" and sb[i] or {}) do
            local spawns = entity and entity.spawns and entity.spawns(eid)
            if type(spawns) == "table" and next(spawns) then return true end
        end
    end
    return false
end

-- The last quest of a goal for you: one whose giver is in the world, then the original quests
-- (ids below 80000; Tier 0.5's were replaced by new ones), then the one with the longest chain
-- (Seal of Ascension has two quests by that name)
local finalCache, finalFor = {}, nil
local function EndgameFinal(g)
    if not g.finals then return nil end
    if finalFor ~= QCB.quests then finalCache, finalFor = {}, QCB.quests end
    if finalCache[g.key] ~= nil then return finalCache[g.key] or nil end
    local want = {}
    for _, n in ipairs(g.finals) do want[n] = true end
    local best, bestScore
    for id, q in pairs(QCB.quests or {}) do
        if want[q.name] and not ns.DB.IsHidden(id) then
            local score = #FullChain(id) + (id < 80000 and 1000 or 0) + (GiverPlaced(id) and 10000 or 0)
            if not bestScore or score > bestScore or (score == bestScore and id < best) then best, bestScore = id, score end
        end
    end
    finalCache[g.key] = best or false
    return best
end
Journey.EndgameFinal = function(key) local g = EndgameDef(key); return g and EndgameFinal(g) end

-- The dungeon a quest of a chain happens in: its zone or objectives (QCB.DungeonOf), a giver or
-- turn-in standing only inside (the Spirit of Lord Valthalak), or the items it asks for dropping
-- mostly inside (the Tier 0 pieces for Tier 0.5)
local function InsideOnly(list, entity)
    for _, eid in ipairs(type(list) == "table" and list or {}) do
        local spawns = entity and entity.spawns and entity.spawns(eid)
        local d, out = nil, false
        for z in pairs(type(spawns) == "table" and spawns or {}) do
            local dd = QCB.DungeonId(z)
            if dd then d = d or dd else out = true end
        end
        if d and not out then return d end
    end
end
local function QuestDungeon(id)
    local d = QCB.DungeonOf(id)
    if d then return d end
    local Q = ns.DB.Quest
    local sb, fb = Q.startedBy and Q.startedBy(id), Q.finishedBy and Q.finishedBy(id)
    d = (type(sb) == "table" and (InsideOnly(sb[1], ns.DB.Npc) or InsideOnly(sb[2], ns.DB.Object)))
        or (type(fb) == "table" and (InsideOnly(fb[1], ns.DB.Npc) or InsideOnly(fb[2], ns.DB.Object)))
    if d then return d end
    local obj = Q.objectives and Q.objectives(id)
    local count = {}
    for _, it in ipairs(type(obj) == "table" and obj[3] or {}) do
        for _, n in ipairs(ns.DB.Item.npcDrops and ns.DB.Item.npcDrops(it[1]) or {}) do
            local nd = InsideOnly({ n }, ns.DB.Npc)
            if nd then count[nd] = (count[nd] or 0) + 1 end
        end
    end
    local best
    for dd, n in pairs(count) do if not best or n > count[best] then best = dd end end
    return best
end
Journey.QuestDungeon = QuestDungeon

local function HasItem(item)
    return item and GetItemCount and (GetItemCount(item, true) or 0) > 0
end

-- Where you stand with a goal: { done, have, total, next = questId, level = level it opens,
-- blocked = reason, dungeons = { areaId, ... }, open = raid open, final, chain }
function Journey.EndgameStatus(key)
    local g = type(key) == "table" and key or EndgameDef(key)
    if not g then return nil end
    local st = { open = not g.raid or RAID_OPEN[g.raid] == true, dungeons = {} }
    if g.dungeon then
        st.done = HasItem(g.item)
        st.dungeons = { g.dungeon }
        st.level = Journey.DungeonLevels(g.dungeon)
        return st
    end
    local final = EndgameFinal(g)
    st.final = final
    if not final then st.blocked = "not in the quest data for your faction and class"; return st end
    st.chain = FullChain(final)
    st.total, st.have = #st.chain, 0
    local seenD = {}
    for _, id in ipairs(st.chain) do
        if QCB.IsCompleted(id) then
            st.have = st.have + 1
        else
            if not st.next then st.next = id end
            local d = QuestDungeon(id)
            if d and not seenD[d] then seenD[d] = true; table.insert(st.dungeons, d) end
        end
    end
    st.done = QCB.IsCompleted(final) or (g.group ~= "tier" and HasItem(g.item))
    if st.done then st.have = st.total; st.next = nil end
    if st.next then
        local q = QCB.quests[st.next]
        st.level = q and q.req
        local b, why = QCB.FindBlocker(final)
        if b then st.blocked = why end
    end
    return st
end

-- Tier 0 (Dungeon Set 1): the pieces your Tier 0.5 quests ask for, where they drop (QuestieDB
-- lists the drops because they are quest items) and whether you have them.
-- { { item, name, dungeon, from = boss or "trash", have }, ... } by dungeon
function Journey.Tier0Pieces()
    local final = Journey.EndgameFinal("t05")
    local out = {}
    if not final then return out end
    local seen = {}
    -- a piece only the quests you've done asked for is handed in already: nothing to farm
    local open = {}
    for _, id in ipairs(FullChain(final)) do
        if not QCB.IsCompleted(id) then
            local obj = ns.DB.Quest.objectives and ns.DB.Quest.objectives(id)
            for _, it in ipairs(type(obj) == "table" and obj[3] or {}) do open[it[1]] = true end
        end
    end
    for _, id in ipairs(FullChain(final)) do
        local obj = ns.DB.Quest.objectives and ns.DB.Quest.objectives(id)
        for _, it in ipairs(type(obj) == "table" and obj[3] or {}) do
            local item = it[1]
            local equip = GetItemInfoInstant and select(4, GetItemInfoInstant(item))
            local drops = ns.DB.Item.npcDrops and ns.DB.Item.npcDrops(item) or {}
            -- armour only (the chain also asks for amulet pieces and ores: "INVTYPE_NON_EQUIP")
            local cls = ns.DB.Item.class and ns.DB.Item.class(item)
            local wearable
            if cls then wearable = cls == 4 -- armour (QuestieDB's item class)
            else wearable = equip == nil or (equip ~= "" and not tostring(equip):find("NON_EQUIP")) end
            if not seen[item] and wearable and #drops > 0 then
                seen[item] = true
                local d, boss
                for _, n in ipairs(drops) do
                    local spawns = ns.DB.Npc.spawns and ns.DB.Npc.spawns(n)
                    for z in pairs(type(spawns) == "table" and spawns or {}) do d = d or QCB.DungeonId(z) end
                end
                if d then
                    if #drops == 1 then boss = ns.DB.Npc.name and ns.DB.Npc.name(drops[1]) end
                    table.insert(out, { item = item, name = ns.DB.Item.name and ns.DB.Item.name(item) or ("item " .. item),
                        dungeon = d, from = boss or "the dungeon's monsters",
                        have = HasItem(item) or (IsEquippedItem and IsEquippedItem(item)) or false,
                        handedIn = not open[item] or nil, quest = id })
                end
            end
        end
    end
    table.sort(out, function(a, b)
        local an, bn = QCB.DungeonName(a.dungeon) or "", QCB.DungeonName(b.dungeon) or ""
        return an < bn or (an == bn and a.name < b.name)
    end)
    return out
end

function Journey.IsEndgameGoal(key) return EndgameState()[key] ~= nil end

function Journey.AddEndgame(key)
    local g = EndgameDef(key)
    if not g then return end
    local st = Journey.EndgameStatus(g)
    if not st.open then QCB.Print(("%s isn't open on WoW Forever yet."):format(g.title)); return end
    if st.done then QCB.Print(("You have it already: %s."):format(g.what)); return end
    if g.dungeon then
        EndgameState()[key] = { added = time() }
        Diary("endgame", g.title)
        if not Journey.IsDungeonGoal(g.dungeon) then Journey.AddDungeon(g.dungeon) end
        QCB.Print(("%s: the %s drops from %s. Your journey goes to %s."):format(g.title, g.what, g.from,
            QCB.DungeonName(g.dungeon) or QCB.ZoneName(g.dungeon)))
        return
    end
    if st.blocked then QCB.Print(("%s can't go in your journey: %s."):format(g.title, st.blocked)); return end
    -- the chain's quests inside dungeons go with those dungeons' runs
    for _, id in ipairs(st.chain) do
        local d = not QCB.IsCompleted(id) and QuestDungeon(id)
        if d then
            local dg = DungeonGoals()[d]
            if not dg then
                dg = { added = time(), quests = {}, endgame = true }
                DungeonGoals()[d] = dg
            end
            dg.quests = dg.quests or {}
            local has = false
            for _, x in ipairs(dg.quests) do if x == id then has = true end end
            if not has then table.insert(dg.quests, id) end
        end
    end
    EndgameState()[key] = { added = time(), final = st.final }
    Diary("endgame", ("%s: %d quests"):format(g.title, st.total - st.have))
    Journey.AddGoal(st.final, "fits")
end

function Journey.RemoveEndgame(key)
    local g, e = EndgameDef(key), EndgameState()[key]
    if not (g and e) then return end
    EndgameState()[key] = nil
    Diary("endgame removed", g.title)
    if g.dungeon then Journey.RemoveDungeon(g.dungeon); return end
    if e.final then
        local inChain = {}
        for _, id in ipairs(FullChain(e.final)) do inChain[id] = true end
        for d, dg in pairs(DungeonGoals()) do
            if dg.endgame and type(dg.quests) == "table" then
                local keep = {}
                for _, id in ipairs(dg.quests) do if not inChain[id] then table.insert(keep, id) end end
                dg.quests = keep
                if #keep == 0 then DungeonGoals()[d] = nil end
            end
        end
        if Journey.IsGoal(e.final) then Journey.RemoveGoal(e.final) end
        if Journey.plan then
            for id in pairs(inChain) do
                if not QCB.IsOnQuest(id) then RemoveQuest(id) end
            end
        end
    end
    if Journey.IsActive() then Journey.Extend("endgame removed: " .. g.title) end
end

-- Every quest in the chains of your endgame goals: you do these with a group, so an elite in one
-- (Emberstrife for the Seal of Ascension) doesn't leave it out
function Journey.EndgameQuestSet()
    local set
    for _, e in pairs(EndgameState()) do
        if e.final then
            for _, id in ipairs(FullChain(e.final)) do set = set or {}; set[id] = true end
        end
    end
    -- reward goals in a dungeon: you go with a group, so elites on their way are fine too
    for qid in pairs(Goals()) do
        if Journey.GoalDungeon(qid) then
            for _, id in ipairs(QCB.UnlockPath(qid) or { qid }) do set = set or {}; set[id] = true end
        end
    end
    return set
end

-- An endgame goal you've finished (the key in your bags, the chain done) leaves your goals
function Journey.PruneEndgame()
    for key, e in pairs(EndgameState()) do
        local st = Journey.EndgameStatus(key)
        if st and st.done then
            EndgameState()[key] = nil
            if e.final then Goals()[e.final] = nil end
            local g = EndgameDef(key)
            if g and g.dungeon then DungeonGoals()[g.dungeon] = nil end
            Diary("endgame done", g and g.title or tostring(key))
        end
    end
end

-- The quests your goals need, in order: each goal's path that isn't done yet
-- The quests before a goal from the quest data alone, earliest first: the way to a goal you chose
-- when the game's answer says no for now (a quest giver who "didn't offer it" may only have been
-- hidden, like Magistrate Marduke without the Spectral Essence)
local function PathFromData(qid)
    local out, seen = {}, {}
    local function visit(id, depth)
        if seen[id] or depth > 60 or QCB.IsCompleted(id) then return end
        seen[id] = true
        local q = QCB.quests[id]
        for _, pq in ipairs(q and q.preGroup or {}) do visit(pq, depth + 1) end
        if q and q.preSingle then
            local any = false
            for _, pq in ipairs(q.preSingle) do if QCB.IsCompleted(pq) then any = true end end
            if not any then visit(q.preSingle[1], depth + 1) end
        end
        table.insert(out, id)
    end
    visit(qid, 0)
    return out
end

-- Is this quest on the way to one of your goals (from the quest data)? For DB.CanTake.
local needsCache, needsKey = {}, nil
function QCB.GoalNeeds(id)
    local sum = 0 -- (goals added or removed: a new key too)
    for g in pairs(State().goals or {}) do sum = sum + g end
    local key = QCB.statusEpoch .. ":" .. sum
    if key ~= needsKey then
        needsKey, needsCache = key, {}
        for g in pairs(State().goals or {}) do
            for _, q in ipairs(PathFromData(g)) do needsCache[q] = true end
        end
    end
    return needsCache[id] == true
end

function Journey.GoalQuests()
    local out, seen = {}, {}
    Journey.PruneEndgame()
    for d in pairs(DungeonGoals()) do
        for _, qid in ipairs(GoalDungeonQuests(d)) do
            for _, id in ipairs(QCB.UnlockPath(qid) or { qid }) do
                if not seen[id] and not QCB.IsCompleted(id) then seen[id] = true; table.insert(out, id) end
            end
        end
    end
    for qid in pairs(Goals()) do
        if QCB.IsCompleted(qid) then
            Goals()[qid] = nil
        else
            for _, id in ipairs(QCB.UnlockPath(qid) or PathFromData(qid)) do
                if not seen[id] and not QCB.IsCompleted(id) then seen[id] = true; table.insert(out, id) end
            end
        end
    end
    return out
end

-- The quests of the goals that stay on top ("next": a chain you added yourself), in order, up to one
-- you left out
function Journey.TopQuests()
    local top, out, seen = {}, {}, {}
    for qid, g in pairs(State().goals or {}) do
        if g.mode == "next" and not QCB.IsCompleted(qid) then table.insert(top, qid) end
    end
    local goals = State().goals
    table.sort(top, function(a, b)
        local x, y = goals[a].added or 0, goals[b].added or 0
        if x ~= y then return x < y end
        return a < b
    end)
    for _, qid in ipairs(top) do
        for _, id in ipairs(QCB.UnlockPath(qid) or PathFromData(qid)) do
            if State().skipped and State().skipped[id] then break end
            if not seen[id] and not QCB.IsCompleted(id) then seen[id] = true; table.insert(out, id) end
        end
    end
    return out
end

-- Puts those quests in front of everything else, planned from where you stand (step.top: every
-- later plan keeps them there). True when that changed the route: the rest is planned again after
-- them. A step you can't do yet (a level) waits, and the rest goes on meanwhile.
function Journey.PlaceTop(plan)
    local list, want, have, changed = Journey.TopQuests(), {}, {}, false
    for _, id in ipairs(list) do want[id] = true end
    for _, s in ipairs(plan.steps) do
        if s.top and not s.done and s.quest then
            if not want[s.quest] then s.top, changed = nil, true else have[s.quest] = true end
            if s.held and not s.waiting then -- its level came
                s.held, changed = nil, true
                Diary("chain on top", QCB.QuestName(s.quest) .. ": you can do it now")
            end
        end
    end
    -- trips of a chain that's no longer on top
    if not next(have) then
        for i = #plan.steps, 1, -1 do
            local s = plan.steps[i]
            if s.top and not s.done and not s.quest then table.remove(plan.steps, i); changed = true end
        end
    end
    local new, isNew = {}, {}
    for _, id in ipairs(list) do if not have[id] then table.insert(new, id); isNew[id] = true end end
    if #new == 0 then return changed end
    local opts = { dungeons = Journey.DungeonQuestSet(), assume = { done = have, accepted = {}, ready = {}, collected = {} } }
    for _, s in ipairs(plan.steps) do
        if s.top and not s.done and s.place then
            opts.startPos, opts.startZone = QCB.Catchup.WorldPos(s.place), s.zone
        end
    end
    local ok, steps = pcall(QCB.ZoneGuide.PlanSteps, new, opts)
    if not ok then Diary("error", "top: " .. tostring(steps)); return changed end
    local add, planned = {}, {}
    for _, s in ipairs(steps) do
        if s.kind ~= "level" and s.kind ~= "train" then
            s.top = true
            table.insert(add, s)
            if s.quest then planned[s.quest] = true end
        end
    end
    if not next(planned) then return changed end
    local rest, at = {}, nil
    for _, s in ipairs(plan.steps) do
        if s.done or not (s.quest and planned[s.quest]) then table.insert(rest, s) end
    end
    for i, s in ipairs(rest) do
        if not s.done and s.top then at = i + 1 end
    end
    if not at then
        at = #rest + 1
        for i, s in ipairs(rest) do if not s.done then at = i; break end end
    end
    for k, s in ipairs(add) do table.insert(rest, at + k - 1, s) end
    plan.steps = rest
    return true
end

-- The goal whose chain this quest is part of (nil for a quest on its own and endgame chains)
function Journey.ChainGoal(questId)
    local best
    for qid in pairs(State().goals or {}) do
        local final = false
        for _, e in pairs(State().endgame or {}) do if type(e) == "table" and e.final == qid then final = true end end
        local path = not final and (QCB.UnlockPath(qid) or PathFromData(qid)) or {}
        if #path > 1 then
            for _, id in ipairs(path) do if id == questId and (not best or qid < best) then best = qid end end
        end
    end
    return best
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
    else
        -- you added it yourself: the steps not done yet are planned again with it, from where you
        -- stand (the next steps are only kept for automatic updates; an Eastern Plaguelands goal
        -- added in Eastern Plaguelands came after a trip west to Scholomance)
        -- ("next": its quests go on top and stay there, PlaceTop)
        Journey.Extend("goal " .. QCB.QuestName(questId), 0)
        -- left out (an elite you'd need a group for...): say why
        for _, e in ipairs(mode == "next" and Journey.plan and Journey.plan.excluded or {}) do
            if e.id == questId then
                QCB.Print(("%s can't go in your journey yet: %s."):format(QCB.QuestName(questId), e.reason or "?"))
            end
        end
    end
    local item = itemId and ((C_Item and C_Item.GetItemNameByID and C_Item.GetItemNameByID(itemId)) or ("item " .. itemId))
    QCB.Print(("Added to your journey: %s%s%s."):format(QCB.QuestName(questId), item and (" for " .. item) or "",
        mode == "next" and ", on top until it's done" or ", where it fits your route"))
end

function Journey.RemoveGoal(questId)
    local onTop = Goals()[questId] and Goals()[questId].mode == "next"
    Goals()[questId] = nil
    Diary("goal removed", QCB.QuestName(questId))
    -- its quests leave the route too, unless you have them or another goal needs them
    if Journey.plan then
        local keep = {}
        for _, id in ipairs(Journey.GoalQuests()) do keep[id] = true end
        for _, id in ipairs(QCB.UnlockPath(questId) or { questId }) do
            if not keep[id] and not QCB.IsOnQuest(id) then RemoveQuest(id) end
        end
        -- (what came after it was planned from where it ended)
        if onTop and Journey.IsActive() then Journey.Extend("goal removed", 0) end
    end
    Journey.Update()
    Save()
end

-- Start over: take out everything you added (goals, dungeons, endgame goals, farm runs, zones,
-- your quest log at the top level) and plan again from where you stand. Quests you left out stay
-- out ("Put back" brings them back); the wish list stays.
function Journey.StartOver()
    local st = State()
    st.goals, st.dungeons, st.endgame, st.farm, st.focus, st.useLog, st.focusBeen, st.crossed = {}, {}, {}, {}, nil, nil, nil, nil
    st.grindFlip, st.hereZone, st.hereBusy = nil, nil, nil
    Diary("start over", "")
    if Journey.IsActive() then Journey.Replan("start over") else Journey.Start() end
end
----------------------------------------------------------------------------------------------
-- Wish list: rewards you ticked on the Quest rewards page. "Make my journey" adds them all as
-- goals at once, so the route is planned for the whole set (dungeon runs, chains back and forth).
--  State().wish[questId] = itemId
----------------------------------------------------------------------------------------------

local function Wish()
    local s = State()
    s.wish = s.wish or {}
    for qid in pairs(s.wish) do
        if QCB.IsCompleted(qid) or Goals()[qid] then s.wish[qid] = nil end
    end
    return s.wish
end
Journey.Wish = Wish

function Journey.IsWished(questId) return questId ~= nil and State().wish ~= nil and State().wish[questId] ~= nil end

function Journey.ToggleWish(questId, itemId)
    local w = Wish()
    if w[questId] then w[questId] = nil else w[questId] = itemId or true end
end

function Journey.ClearWish() State().wish = {} end

-- What the wish list takes: count, item names, quests to do, dungeons and zones on the way
function Journey.WishSummary()
    local out = { count = 0, quests = 0, dungeons = {}, zones = {}, names = "" }
    local names, seenQ, seenD, seenZ = {}, {}, {}, {}
    for qid, itemId in pairs(Wish()) do
        out.count = out.count + 1
        if type(itemId) == "number" then
            local n = (C_Item and C_Item.GetItemNameByID and C_Item.GetItemNameByID(itemId))
                or (QCB.Rewards and QCB.Rewards.ItemDisplay(itemId))
            if n then table.insert(names, n) end
        end
        for _, id in ipairs(QCB.UnlockPath(qid) or { qid }) do
            if not seenQ[id] and not QCB.IsCompleted(id) then
                seenQ[id] = true
                out.quests = out.quests + 1
                local d = QCB.DungeonOf(id)
                if d then
                    if not seenD[d] then seenD[d] = true; table.insert(out.dungeons, QCB.DungeonName(d) or QCB.ZoneName(d)) end
                else
                    local q = QCB.quests[id]
                    local z = q and q.zone and (QCB.ParentZone(q.zone) or q.zone)
                    if z and not QCB.IsDungeon(z) and not seenZ[z] then seenZ[z] = true; table.insert(out.zones, QCB.ZoneName(z)) end
                end
            end
        end
    end
    table.sort(names); table.sort(out.dungeons); table.sort(out.zones)
    if #out.zones > 4 then
        local more = #out.zones - 3
        out.zones = { out.zones[1], out.zones[2], out.zones[3], ("%d more zones"):format(more) }
    end
    out.names = table.concat(names, ", ")
    return out
end

-- Every reward on the wish list becomes a goal; the journey is planned once for all of them
function Journey.MakeWishJourney()
    local added, cant = {}, {}
    for qid, itemId in pairs(Wish()) do
        if QCB.UnlockPath(qid) then
            State().skipped[qid] = nil
            Goals()[qid] = { mode = "fits", item = type(itemId) == "number" and itemId or nil, added = time() }
            table.insert(added, QCB.QuestName(qid))
        else
            table.insert(cant, QCB.QuestName(qid))
        end
    end
    State().wish = {}
    if #added == 0 then
        if #cant > 0 then QCB.Print(("Can't be unlocked from here: %s."):format(table.concat(cant, ", "))) end
        return
    end
    Diary("goal", ("wish list: %s"):format(table.concat(added, ", ")))
    if not Journey.IsActive() then Journey.Start() else Journey.Extend("wish list") end
    QCB.Print(("Added to your journey: %s."):format(table.concat(added, ", ")))
    if #cant > 0 then QCB.Print(("Can't be unlocked from here: %s."):format(table.concat(cant, ", "))) end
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
    elseif s.kind == "collect" then
        local from = Journey.CollectFrom(s)
        return ("%s%s |cff7db8ff%s|r%s  |cff9c8f76%s|r"):format(s.group and "|cffff9a3aGroup|r: " or "", s.buy and "Buy" or "Get",
            Journey.ItemNames(s), from, QCB.QuestName(s.quest))
    elseif s.kind == "objectives" then
        local progress
        if s.quest and C_QuestLog.GetQuestObjectives then
            local objs = C_QuestLog.GetQuestObjectives(s.quest)
            for _, o in ipairs(type(objs) == "table" and objs or {}) do
                if not o.finished and o.text and o.text ~= "" then progress = o.text; break end
            end
        end
        if s.dungeon and s.group then
            -- inside a dungeon you chose: say where, and that it needs a group
            local dn = QCB.DungeonName(s.dungeon) or QCB.ZoneName(s.dungeon)
            return ("|cffff9a3a%s|r (group): %s  |cff9c8f76%s|r"):format(dn, progress or s.text
                or (s.mobs and #s.mobs > 0 and ("kill " .. table.concat(s.mobs, ", "))) or "objectives", QCB.QuestName(s.quest))
        end
        if s.group then
            -- elites on the way to a dungeon you chose
            return ("|cffff9a3aGroup|r: %s  |cff9c8f76%s|r"):format(progress or s.text
                or (s.mobs and #s.mobs > 0 and ("kill " .. table.concat(s.mobs, ", "))) or "objectives", QCB.QuestName(s.quest))
        end
        if progress then return ("%s  |cff9c8f76%s|r"):format(progress, QCB.QuestName(s.quest)) end
        local talk = s.quest and QCB.ZoneGuide.TalkTo(s.quest)
        if talk then
            local names = {}
            for n in pairs(talk) do table.insert(names, n) end
            table.sort(names)
            return ("Talk to |cff40ff40%s|r  |cff9c8f76%s|r"):format(table.concat(names, ", "), QCB.QuestName(s.quest))
        end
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
    elseif s.kind == "farm" then
        return "|cffff9a3aGroup|r: " .. Journey.FarmText(s)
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

-- The quests the same NPC gives once this one is handed in move along with the hand-in, or you'd
-- come back for them (Sarvis: The Mindless Ones, then Hallowed Scroll and Rattling the Rattlecages)
local function BringFollowUps(steps, at)
    local ti = steps[at]
    local lvl = UnitLevel("player")
    local function met(x) return x == ti.quest or QCB.IsCompleted(x) end
    local to = at
    for i = at + 1, #steps do
        local s = steps[i]
        local q = s.kind == "accept" and s.quest and not s.done and s.who ~= nil and s.who == ti.who
            and not s.fromItem and QCB.quests and QCB.quests[s.quest]
        if q and (s.needLevel or 0) <= lvl and (q.req or 0) <= lvl then
            local needs, ok = false, true
            for _, x in ipairs(q.preGroup or {}) do
                if x == ti.quest then needs = true end
                if not met(x) then ok = false end
            end
            if q.preSingle and #q.preSingle > 0 then
                local any = false
                for _, x in ipairs(q.preSingle) do
                    if x == ti.quest then needs = true end
                    if met(x) then any = true end
                end
                ok = ok and any
            end
            if needs and ok then
                table.remove(steps, i)
                to = to + 1
                table.insert(steps, to, s)
            end
        end
    end
end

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
                BringFollowUps(steps, i + 1)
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
                     "LEARNED_SPELL_IN_TAB", "BAG_UPDATE_DELAYED" }) do pcall(ev.RegisterEvent, ev, e) end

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
    -- a pet trainer's list (Bite, Growl) isn't your class spells
    local classTrainer = (event == "TRAINER_SHOW" or event == "TRAINER_CLOSED") and not (IsTradeskillTrainer and IsTradeskillTrainer())
    if classTrainer then
        local ok, sub = pcall(function()
            local npc = QCB.NpcIdOf and QCB.NpcIdOf("npc")
            return npc and QCB.get(ns.DB.Npc, "subName", npc)
        end)
        if ok and type(sub) == "string" and sub:lower():find("pet trainer") then classTrainer = false end
    end
    if event == "TRAINER_SHOW" and classTrainer then
        local scanned = Journey.ScanTrainer()
        if not scanned and not Journey.SpellsToLearn(UnitLevel("player")) then State().trainedLevel = UnitLevel("player") end
    end
    if not Journey.IsActive() or not Journey.plan then return end
    if event == "BAG_UPDATE_DELAYED" then
        -- bought what a quest waited for: it's back in the route
        for _, b in ipairs(Journey.plan.buyFirst or {}) do
            if ItemCount(b.id) > 0 then
                Journey.plan.buyFirst = nil
                Journey.Diary("bought", b.name .. ": " .. QCB.QuestName(b.quest) .. " can be done now")
                C_Timer.After(0.5, function() if Journey.plan then Journey.Extend("you have " .. b.name) end end)
                return
            end
        end
        -- looted the item your step asks for? (nothing to check on any other step)
        local s = Journey.plan.steps[Journey.Current() or 0]
        if not (s and s.kind == "collect") then return end
    end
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
            -- the top level: the levelling route is done; from here the journey holds what you choose
            if Journey.Manual() and not Journey.plan.manual then Journey.Replan("top level"); return end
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
        -- a quest the route had dropped (or that a goal waits for), now in your log: plan it again
        local planned = false
        for _, s in ipairs(Journey.plan.steps) do if s.quest == id and not s.done then planned = true; break end end
        if not planned and id then
            local wanted = false
            for _, g in ipairs(Journey.GoalQuests()) do if g == id then wanted = true; break end end
            for _, e in ipairs(Journey.plan.excluded or {}) do if e.id == id then wanted = true end end
            if wanted then
                C_Timer.After(0.5, function() Journey.Extend("picked up " .. QCB.QuestName(id)) end)
            end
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
-- How long each step took (State().times, next to the diary; it stays on your computer): seconds
-- walking, fighting, flying, standing still and dead since the step before, to find dead time.
----------------------------------------------------------------------------------------------

local TIMES_MAX = 600
local clock, seenDone, seenPlan, inFight, lastPos
local function NewClock() clock = { walk = 0, fight = 0, fly = 0, still = 0, dead = 0, yards = 0 } end
NewClock()

local function Flag(fn)
    if type(fn) ~= "function" then return false end
    local ok, v = pcall(fn, "player")
    return ok and not (issecretvalue and issecretvalue(v)) and v and true or false
end

-- once a second while a journey is on
function Journey.TimeTick()
    if not Journey.IsActive() or not Journey.plan then lastPos = nil; return end
    local ok, pos = pcall(QCB.Catchup.PlayerWorldPos)
    pos = ok and pos or nil
    local moved = pos and lastPos and pos.cont == lastPos.cont and QCB.Catchup.Distance(pos, lastPos) or 0
    lastPos = pos
    if Flag(UnitIsDeadOrGhost) then clock.dead = clock.dead + 1
    elseif Flag(UnitOnTaxi) then clock.fly = clock.fly + 1
    elseif inFight then clock.fight = clock.fight + 1
    elseif moved > 1 then
        clock.walk = clock.walk + 1
        if moved < 60 then clock.yards = clock.yards + moved end -- (more: a portal or your hearthstone)
    else clock.still = clock.still + 1 end
end

-- after every update: the steps done since the last one
local function LogTimes()
    local plan = Journey.plan
    if not plan then return end
    local fresh = seenPlan ~= plan
    if fresh then seenPlan, seenDone = plan, {}; NewClock() end
    for _, s in ipairs(plan.steps) do
        if s.done and not seenDone[s] then
            seenDone[s] = true
            if not fresh and not s.skipped and Journey.IsActive() then
                local st = State()
                st.times = st.times or {}
                local c = clock
                table.insert(st.times, { t = time(), lvl = UnitLevel("player"), k = s.kind, q = s.quest, z = s.zone or s.toZone,
                    walk = c.walk, fight = c.fight, fly = c.fly, still = c.still, dead = c.dead, yd = math.floor(c.yards) })
                while #st.times > TIMES_MAX do table.remove(st.times, 1) end
                NewClock()
            end
        elseif not s.done then
            seenDone[s] = nil
        end
    end
end

local UpdateSteps = Journey.Update
function Journey.Update(quiet)
    UpdateSteps(quiet)
    LogTimes()
end

local fightEv = CreateFrame("Frame")
fightEv:RegisterEvent("PLAYER_REGEN_DISABLED")
fightEv:RegisterEvent("PLAYER_REGEN_ENABLED")
fightEv:SetScript("OnEvent", function(_, event) inFight = event == "PLAYER_REGEN_DISABLED" end)
if C_Timer and C_Timer.NewTicker then C_Timer.NewTicker(1, function() pcall(Journey.TimeTick) end) end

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
