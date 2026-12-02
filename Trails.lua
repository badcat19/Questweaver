-- Questweaver - trails
-- The game gives addons no terrain data, so the journey's arrow can only point in a straight
-- line. Trails fix that from experience: while the journey is on, Questweaver records the path
-- you actually walk to a step's place (a point every SAMPLE yards), and when you get there by a
-- clearly longer way than a straight line (around a cliff, through a gate, into a cave), it keeps
-- that path. Next time you head there from that side, the arrow walks you along it.
--
-- Learned trails stay on your computer (QuestweaverDB.trails, shared by your characters). Trails
-- players share (/qw share, Discord) ship with the addon in Data\Trails.lua. Only map positions
-- are stored: no names, no character.
--
--  QuestweaverDB.trails[key] = { { pts = { x1, y1, x2, y2, ... }, len = yards, t = time() }, ... }
--  key = "<area>:<x>:<y>" of the place (map coordinates rounded to whole numbers)

local ADDON, ns = ...
local QCB = ns.QCB

local Trails = {}
QCB.Trails = Trails

local SAMPLE = 18          -- yards between recorded points
local REACHED = 30         -- yards: you've reached the place
local MIN_STRAIGHT = 60    -- shorter trips need no trail
local DETOUR = 1.15        -- keep a trail only when it's at least 15% longer than a straight line
local JUMP = 250           -- yards between two samples: a teleport, hearth or flight - start over
local FOLLOW_NEAR = 70     -- yards: you're on (or next to) a trail
local LOOKAHEAD = 22       -- yards: the arrow points at the trail point this far ahead
local MAX_PER_PLACE = 3
local LOOP = 10            -- yards: back where you already were - the part in between was a detour

function Trails.Key(place)
    if not place or not place.zone or not place.x then return nil end
    return ("%d:%d:%d"):format(place.zone, math.floor(place.x + 0.5), math.floor(place.y + 0.5))
end

local function World(zone, x, y) return QCB.Catchup.WorldPos({ zone = zone, x = x, y = y }) end
local function Dist(a, b) return QCB.Catchup.Distance(a, b) end

-- Drops the detours: when the walk comes back within LOOP yards of an earlier point (you went
-- looking somewhere, then came back), everything in between goes. Returns the points and the
-- new length in yards. The first and last points always stay.
local function CutLoops(zone, pts)
    local n = #pts / 2
    local w = {}
    for i = 1, n do w[i] = World(zone, pts[2 * i - 1], pts[2 * i]) end
    local keep, i = {}, 1
    while i <= n do
        table.insert(keep, i)
        local back
        if w[i] and i < n then
            for j = n, i + 3, -1 do
                if w[j] and (Dist(w[i], w[j]) or 1e9) < LOOP then back = j; break end
            end
        end
        i = back and (back == n and n or back + 1) or i + 1
        if back == n then table.insert(keep, n); break end
    end
    if keep[#keep] ~= n then table.insert(keep, n) end
    local out, len = {}, 0
    for k, idx in ipairs(keep) do
        table.insert(out, pts[2 * idx - 1]); table.insert(out, pts[2 * idx])
        if k > 1 then len = len + (Dist(w[keep[k - 1]], w[idx]) or 0) end
    end
    return out, len
end
Trails.CutLoops = CutLoops

local function Learned()
    QuestweaverDB.trails = QuestweaverDB.trails or {}
    if not QuestweaverDB.trailsLoopsCut then
        -- trails learned before 5.7.4 kept their detours: clean them once
        for key, list in pairs(QuestweaverDB.trails) do
            local zone = tonumber(key:match("^(%d+):"))
            for _, tr in ipairs(list) do
                if zone and tr.pts and #tr.pts >= 6 then
                    local pts, len = CutLoops(zone, tr.pts)
                    if len > 0 then tr.pts, tr.len = pts, math.floor(len) end
                end
            end
        end
        QuestweaverDB.trailsLoopsCut = true
    end
    return QuestweaverDB.trails
end

local function Shipped() return ns.Data and ns.Data.trails or {} end

-- Where you are on the map of the place's zone (0-100), or nil when you're elsewhere
local function HereOn(place)
    if not (C_Map and C_Map.GetBestMapForUnit) then return nil end
    local uiMap = QCB.UiMapForArea(place.zone)
    if not uiMap or C_Map.GetBestMapForUnit("player") ~= uiMap then return nil end
    local pos = C_Map.GetPlayerMapPosition(uiMap, "player")
    if not pos then return nil end
    local x, y = pos.x, pos.y
    if type(pos.GetXY) == "function" then x, y = pos:GetXY() end
    if not x or x <= 0 then return nil end
    return x * 100, y * 100
end

-- Douglas-Peucker on map points, tolerance in yards (keeps the corners, drops straight runs)
local function Simplify(zone, pts, tol)
    local n = #pts / 2
    if n <= 2 then return pts end
    local w = {}
    for i = 1, n do w[i] = World(zone, pts[2 * i - 1], pts[2 * i]) end
    local keep = { [1] = true, [n] = true }
    local function seg(a, b)
        local best, bi = 0, nil
        local A, B = w[a], w[b]
        if not (A and B) then return end
        local dx, dy = B.x - A.x, B.y - A.y
        local len2 = dx * dx + dy * dy
        for i = a + 1, b - 1 do
            local P = w[i]
            if P then
                local t = len2 > 0 and math.max(0, math.min(1, ((P.x - A.x) * dx + (P.y - A.y) * dy) / len2)) or 0
                local qx, qy = A.x + t * dx - P.x, A.y + t * dy - P.y
                local d = math.sqrt(qx * qx + qy * qy)
                if d > best then best, bi = d, i end
            end
        end
        if bi and best > tol then
            keep[bi] = true
            seg(a, bi)
            seg(bi, b)
        end
    end
    seg(1, n)
    local out = {}
    for i = 1, n do
        if keep[i] then table.insert(out, pts[2 * i - 1]); table.insert(out, pts[2 * i]) end
    end
    return out
end

----------------------------------------------------------------------------------------------
-- Recording
----------------------------------------------------------------------------------------------

local rec -- { key, place, pts = {}, len, last = world pos }

local function Save(r, target)
    local pts = r.pts
    table.insert(pts, target.x)
    table.insert(pts, target.y)
    local first = World(target.zone, pts[1], pts[2])
    local straight = Dist(first, World(target.zone, target.x, target.y))
    local cut, len = CutLoops(target.zone, pts)
    if len <= 0 then len = r.len end
    if not straight or straight < MIN_STRAIGHT or #cut < 6 or len < straight * DETOUR then return end
    local trail = { pts = Simplify(target.zone, cut, 6), len = math.floor(len), t = time() }
    local list = Learned()[r.key] or {}
    -- one trail per starting area: a shorter one replaces a longer one from about the same spot
    for i, old in ipairs(list) do
        local s = World(target.zone, old.pts[1], old.pts[2])
        if (Dist(s, first) or 1e9) < FOLLOW_NEAR then
            if trail.len < old.len then list[i] = trail end
            Learned()[r.key] = list
            return
        end
    end
    table.insert(list, trail)
    while #list > MAX_PER_PLACE do table.remove(list, 1) end
    Learned()[r.key] = list
    if QCB.Journey and QCB.Journey.Diary then QCB.Journey.Diary("trail", ("%s, %d yards"):format(r.key, trail.len)) end
end

-- Called a few times a second by the journey with the place you're heading to
function Trails.Record(place)
    if not (QCB.db and QCB.db.journeyTrails ~= false) then rec = nil; return end
    if not place or (UnitOnTaxi and UnitOnTaxi("player")) or (UnitIsDeadOrGhost and UnitIsDeadOrGhost("player")) then
        rec = nil
        return
    end
    local key = Trails.Key(place)
    local x, y = HereOn(place)
    if not key or not x then rec = nil; return end
    local here = World(place.zone, x, y)
    if not rec or rec.key ~= key then
        rec = { key = key, pts = { x, y }, len = 0, last = here }
        return
    end
    local step = Dist(rec.last, here) or 0
    if step > JUMP then
        rec = { key = key, pts = { x, y }, len = 0, last = here }
        return
    end
    if step >= SAMPLE then
        table.insert(rec.pts, x)
        table.insert(rec.pts, y)
        rec.len = rec.len + step
        rec.last = here
    end
    local toTarget = Dist(here, World(place.zone, place.x, place.y))
    if toTarget and toTarget < REACHED then
        rec.len = rec.len + toTarget
        Save(rec, place)
        rec = nil
    end
end

----------------------------------------------------------------------------------------------
-- Following
----------------------------------------------------------------------------------------------

-- Where the arrow should point on the way to `place`: a point on a trail when you're on one,
-- else nil (straight to the place). Also says whether it's your trail or a shipped one.
function Trails.Waypoint(place)
    local key = Trails.Key(place)
    if not key then return nil end
    local lists = { Learned()[key], Shipped()[key] }
    if not lists[1] and not lists[2] then return nil end
    local x, y = HereOn(place)
    if not x then return nil end
    local here = World(place.zone, x, y)
    local target = World(place.zone, place.x, place.y)
    local toTarget = Dist(here, target) or 0
    local best, bestD, bestI, bestSrc
    for src, list in ipairs(lists) do
        for _, tr in ipairs(list or {}) do
            local n = #tr.pts / 2
            for i = 1, n do
                local d = Dist(here, World(place.zone, tr.pts[2 * i - 1], tr.pts[2 * i])) or 1e9
                if not bestD or d < bestD then best, bestD, bestI, bestSrc = tr, d, i, src end
            end
        end
    end
    if not best or bestD > FOLLOW_NEAR or toTarget < REACHED * 2 then return nil end
    -- the first point ahead that is LOOKAHEAD yards away
    local n = #best.pts / 2
    for i = bestI, n do
        local px, py = best.pts[2 * i - 1], best.pts[2 * i]
        if (Dist(here, World(place.zone, px, py)) or 0) >= LOOKAHEAD then
            if i == n then return nil end
            return { zone = place.zone, x = px, y = py, name = place.name }, bestSrc == 1 and "your trail" or "trail"
        end
    end
    return nil
end

-- For /qw share: every learned trail as text lines
function Trails.ShareLines()
    local out = {}
    for key, list in pairs(Learned()) do
        for _, tr in ipairs(list) do
            local pts = {}
            for i = 1, #tr.pts, 2 do table.insert(pts, ("%.1f,%.1f"):format(tr.pts[i], tr.pts[i + 1])) end
            table.insert(out, ("TRAIL %s %d %s"):format(key, tr.len or 0, table.concat(pts, " ")))
        end
    end
    table.sort(out)
    return out
end

function Trails.Count()
    local n = 0
    for _, list in pairs(Learned()) do n = n + #list end
    local s = 0
    for _, list in pairs(Shipped()) do s = s + #list end
    return n, s
end
