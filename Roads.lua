-- Questweaver - walking distances
-- The game tells addons where things are, not how far the walk is. Data\Roads.lua holds points on
-- walkable ground (quest places, and more in between) with the yards you walk between neighbours,
-- worked out from the game's terrain: round mountains, through passes, by the lifts of Thunder Bluff.
-- Roads.Walk adds them up along the shortest way. Terrain: Shortest Path Forever by Cillian Berragan
-- (GPL-3.0-or-later, https://github.com/cjber/shortest-path-forever).

local ADDON, ns = ...
local QCB = ns.QCB

local Roads = {}
QCB.Roads = Roads

local floor, sqrt = math.floor, math.sqrt
local CELL = 300       -- yards: points are looked up in squares this big
local ROWS = 160       -- starting points remembered (the way from each to everywhere)
local NEAR = 100       -- yards: closer than this, the straight line is good enough
local maps = {}        -- [continent] = { n, x, y, links, grid, rows, order } or false

local function Load(cont)
    if maps[cont] ~= nil then return maps[cont] end
    local d = ns.Data and ns.Data.roads and ns.Data.roads[cont]
    if not d then maps[cont] = false; return false end
    local m = { n = 0, x = {}, y = {}, links = {}, grid = {}, rows = {}, order = {}, at = 0 }
    for x, y in d.points:gmatch("(%-?%d+),(%-?%d+)") do
        local i = m.n + 1
        m.n, m.x[i], m.y[i], m.links[i] = i, tonumber(x), tonumber(y), {}
        local k = floor(m.x[i] / CELL) * 1000 + floor(m.y[i] / CELL)
        m.grid[k] = m.grid[k] or {}
        table.insert(m.grid[k], i)
    end
    -- "2:120,7:310;..." = the links of point 1, then of point 2, ... (each link is listed once)
    local i = 0
    for list in d.links:gmatch("([^;]*);") do
        i = i + 1
        for j, yd in list:gmatch("(%d+):(%d+)") do
            j, yd = i + tonumber(j), tonumber(yd)
            local a, b = m.links[i], m.links[j]
            a[#a + 1], a[#a + 2] = j, yd
            b[#b + 1], b[#b + 2] = i, yd
        end
    end
    maps[cont] = m
    return m
end

-- The point nearest to a place (within two squares), remembered on the position
local function PointOf(m, pos)
    if pos.road ~= nil then return pos.road end
    local cx, cy, best, bestD = floor(pos.x / CELL), floor(pos.y / CELL), false, nil
    for r = 1, 2 do
        for x = cx - r, cx + r do
            for y = cy - r, cy + r do
                for _, i in ipairs(m.grid[x * 1000 + y] or {}) do
                    local dx, dy = m.x[i] - pos.x, m.y[i] - pos.y
                    local d = dx * dx + dy * dy
                    if not bestD or d < bestD then best, bestD = i, d end
                end
            end
        end
        if best then break end
    end
    pos.road = best
    return best
end

-- Yards from one point to every other
local function Row(m, from)
    local row = m.rows[from]
    if row then return row end
    row = { [from] = 0 }
    local links, done = m.links, {}
    local hk, hv, hn = { 0 }, { from }, 1
    while hn > 0 do
        local d, at = hk[1], hv[1]
        local ld, lv = hk[hn], hv[hn]
        hn = hn - 1
        local i = 1
        while true do
            local c = i * 2
            if c > hn then break end
            if c < hn and hk[c + 1] < hk[c] then c = c + 1 end
            if hk[c] >= ld then break end
            hk[i], hv[i] = hk[c], hv[c]
            i = c
        end
        hk[i], hv[i] = ld, lv
        if not done[at] then
            done[at] = true
            local l = links[at]
            for k = 1, #l, 2 do
                local to, nd = l[k], d + l[k + 1]
                local old = row[to]
                if not old or nd < old then
                    row[to] = nd
                    hn = hn + 1
                    local j = hn
                    while j > 1 do
                        local p = floor(j / 2)
                        if hk[p] <= nd then break end
                        hk[j], hv[j] = hk[p], hv[p]
                        j = p
                    end
                    hk[j], hv[j] = nd, to
                end
            end
        end
    end
    m.at = m.at % ROWS + 1
    if m.order[m.at] then m.rows[m.order[m.at]] = nil end
    m.order[m.at], m.rows[from] = from, row
    return row
end

-- Yards on foot between two positions of one continent, or nil when we don't know the ground
function Roads.Walk(a, b)
    if not (a and b and a.cont and a.cont == b.cont) then return nil end
    local dx, dy = a.x - b.x, a.y - b.y
    local straight = sqrt(dx * dx + dy * dy)
    if straight < NEAR then return straight end
    local m = Load(a.cont)
    if not m then return nil end
    local i, j = PointOf(m, a), PointOf(m, b)
    if not i or not j then return nil end
    if i == j then return straight end
    local yd = m.rows[i] and m.rows[i][j]
    if not yd and m.rows[j] then yd = m.rows[j][i] end
    if not yd and not m.rows[i] and not m.rows[j] then yd = Row(m, i)[j] end
    if not yd then return nil end
    -- the places are a little off their points: closer or further by as much as in a straight line
    dx, dy = m.x[i] - m.x[j], m.y[i] - m.y[j]
    return math.max(straight, yd + straight - sqrt(dx * dx + dy * dy))
end
