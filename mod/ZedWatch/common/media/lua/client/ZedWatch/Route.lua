-- ZedWatch routes: where the survivor's feet can take it from where it stands, and by which way. Pure Lua: what the
-- ground is like comes through `world` (Sense implements it over the live cell; tests use a grid double):
--   world:walkable(x, y, z)        -> boolean
--   world:step(x0, y0, x1, y1, z)  -> what getting from a square to the one beside it takes on top of the walk (s): 0
--                                     where nothing lies between, a shut door's opening, a fence's vault (nil: no way),
--                                     and "wall" where a tall fence must be climbed, which the path finder never does
--                                     (and, second, "hop" where it is a low fence's vault)
--
-- The planner's goals lie in every direction, and the game's path finder finds a way to any that can be reached: maybe
-- a long one, back among the pursuers, and none out of a yard whose tall fence can be climbed. So the ground about the
-- survivor is flooded once a plan, and a goal the straight line does not lead to is judged by the way that does.

local Route = {}

Route.RADIUS = 12      -- tiles to each side of the survivor that are flooded
Route.DETOUR = 1.5     -- tiles: a way longer than the straight one by no more counts as it
Route.LONGEST = 36     -- tiles: no longer ways are looked for
Route.STEP = 1.5       -- tiles between the points of a way beyond the flooded ground
Route.THERE = 0.7      -- tiles: this near a point it has been got to

local floor, abs, sqrt = math.floor, math.abs, math.sqrt

-- Tenths of a tile between two squares with nothing in the way: 10 to the one beside, 14 to the one across a corner.
local function octile(dx, dy)
    dx, dy = abs(dx), abs(dy)
    return dx > dy and 10 * dx + 4 * dy or 10 * dy + 4 * dx
end

-- The ground about `me` as it can be walked: each square's cost (tenths of a tile, what a step takes on top counted at
-- `speed`) and the square before it on the way there.
function Route.flood(me, world, speed, pause)
    local R = Route.RADIUS
    local w, z = 2 * R + 1, me.z
    local x0, y0 = floor(me.x) - R, floor(me.y) - R
    local cost, from, open, east, south = {}, {}, {}, {}, {}
    local walls, hops = { [east] = {}, [south] = {} }, { [east] = {}, [south] = {} }
    local g = { x0 = x0, y0 = y0, w = w, x = floor(me.x), y = floor(me.y), cost = cost, from = from, east = walls[east], south = walls[south],
        hopEast = hops[east], hopSouth = hops[south] }
    local start, all = R * w + R + 1, w * w
    local limit = Route.LONGEST * 10
    local unseen = limit + 1

    local function walkable(i)
        local v = open[i]
        if v == nil then
            local canWalk, loaded = world:walkable(x0 + (i - 1) % w, y0 + floor((i - 1) / w), z)
            if loaded == false then g.incomplete = true end
            v = canWalk and true or false
            open[i] = v
        end
        return v
    end
    -- Between square i and the one east (`side` is `east`) or south of it, j: what it costs on top, or false.
    local function between(side, i, j)
        local v = side[i]
        if v == nil then
            v = false
            if walkable(i) and walkable(j) then
                local x, y = x0 + (i - 1) % w, y0 + floor((i - 1) / w)
                local extra, kind = world:step(x, y, side == east and x + 1 or x, side == east and y or y + 1, z)
                if extra then v = floor(extra * speed * 10 + 0.5) end
                if kind == "wall" then walls[side][i] = true elseif kind == "hop" then hops[side][i] = true end
            end
            side[i] = v
        end
        return v
    end

    open[start], cost[start] = true, 0
    local buckets, last, c = { [0] = { start } }, 0, 0
    local function relax(i, j, to)
        local old = cost[j]
        if to > limit and not old then g.incomplete = true end
        if to <= limit and (not old or to < old) then
            cost[j], from[j] = to, i
            local b = buckets[to]
            if b then b[#b + 1] = j else buckets[to] = { j } end
            if to > last then last = to end
        end
    end
    while c <= last do
        local b = buckets[c]
        if b then
            for k = 1, #b do
                if pause then pause() end
                local i = b[k]
                if cost[i] == c then
                    local cx = (i - 1) % w
                    if cx == 0 or cx == w - 1 or i <= w or i > all - w then g.frontier = true end
                    local e, u, s, n = false, false, false, false
                    if cx < w - 1 then e = east[i]; if e == nil then e = between(east, i, i + 1) end end
                    if cx > 0 then u = east[i - 1]; if u == nil then u = between(east, i - 1, i) end end
                    if i <= all - w then s = south[i]; if s == nil then s = between(south, i, i + w) end end
                    if i > w then n = south[i - w]; if n == nil then n = between(south, i - w, i) end end
                    if e then relax(i, i + 1, c + 10 + e) end
                    if u then relax(i, i - 1, c + 10 + u) end
                    if s then relax(i, i + w, c + 10 + s) end
                    if n then relax(i, i - w, c + 10 + n) end
                    -- Across a corner only where nothing lies between any two of its four squares (and no shorter way
                    -- there is known yet).
                    local to = c + 14
                    if s == 0 then
                        if e == 0 and (cost[i + w + 1] or unseen) > to and (south[i + 1] or between(south, i + 1, i + 1 + w)) == 0
                            and (east[i + w] or between(east, i + w, i + w + 1)) == 0 then relax(i, i + w + 1, to) end
                        if u == 0 and (cost[i + w - 1] or unseen) > to and (south[i - 1] or between(south, i - 1, i - 1 + w)) == 0
                            and (east[i + w - 1] or between(east, i + w - 1, i + w)) == 0 then relax(i, i + w - 1, to) end
                    end
                    if n == 0 then
                        if e == 0 and (cost[i - w + 1] or unseen) > to and (south[i - w + 1] or between(south, i - w + 1, i + 1)) == 0
                            and (east[i - w] or between(east, i - w, i - w + 1)) == 0 then relax(i, i - w + 1, to) end
                        if u == 0 and (cost[i - w - 1] or unseen) > to and (south[i - w - 1] or between(south, i - w - 1, i - 1)) == 0
                            and (east[i - w - 1] or between(east, i - w - 1, i - w)) == 0 then relax(i, i - w - 1, to) end
                    end
                end
            end
            buckets[c] = nil
        end
        c = c + 1
    end
    return g
end

-- How far one at (x, y) walks to the flood's start by the ground (`g`): tiles, false where no way within the flood's
-- reach leads there, nil beyond the flood.
function Route.walkFrom(g, x, y)
    local cx, cy = floor(x) - g.x0, floor(y) - g.y0
    if cx < 0 or cy < 0 or cx >= g.w or cy >= g.w then return nil end
    local k = g.cost[cy * g.w + cx + 1]
    if not k then return false end
    return k / 10
end

-- The ground as zombies walk it: as `world` has it, but for the tall fences, which they do not climb (a step's time on
-- top counted as near enough a tile's walk for them).
function Route.zombieWorld(world)
    local z = setmetatable({}, { __index = world })
    function z:step(x0, y0, x1, y1, floor_)
        local extra, kind = world:step(x0, y0, x1, y1, floor_)
        if kind == "wall" then return nil end
        return extra
    end
    return z
end

local function index(g, x, y)
    local cx, cy = floor(x) - g.x0, floor(y) - g.y0
    if cx < 0 or cy < 0 or cx >= g.w or cy >= g.w then return nil end
    return cy * g.w + cx + 1
end

local function edgeDistance(g, x, y)
    return math.min(x - g.x0, y - g.y0, g.x0 + g.w - x, g.y0 + g.w - y)
end

-- One step down a distance field flooded from the destination. When the search
-- is incomplete, also return a lower bound on an unsearched route's length.
function Route.toward(g, x, y, targetX, targetY)
    local i = index(g, x, y)
    if not i then return targetX, targetY, nil, 0 end
    local next_ = g.from[i]
    if next_ then return g.x0 + (next_ - 1) % g.w + 0.5, g.y0 + floor((next_ - 1) / g.w) + 0.5 end
    if g.cost[i] then return targetX, targetY end
    local detour
    if g.incomplete then
        detour = 0
    elseif g.frontier then
        detour = edgeDistance(g, x, y) + edgeDistance(g, targetX, targetY)
    end
    return x, y, false, detour
end

-- The way to square i, from the survivor's own (left out): its squares' centres, each with how far on it is (tiles), and
-- the first tall fence across it: the square it is climbed from, and which way.
local function way(g, i)
    local n, at = 0, i
    while g.from[at] do n, at = n + 1, g.from[at] end
    local out = { n = n, x = {}, y = {}, at = {}, length = g.cost[i] / 10 }
    at = i
    for k = n, 1, -1 do
        local before = g.from[at]
        out.x[k], out.y[k] = g.x0 + (at - 1) % g.w + 0.5, g.y0 + floor((at - 1) / g.w) + 0.5
        out.at[k] = g.cost[at] / 10
        local step = at - before
        if (step == 1 and g.east[before]) or (step == -1 and g.east[at]) or (step == g.w and g.south[before]) or (step == -g.w and g.south[at]) then
            local bx, by = g.x0 + (before - 1) % g.w + 0.5, g.y0 + floor((before - 1) / g.w) + 0.5
            if out.wall then out.moreWalls = true end
            out.wall = { k = k, x = bx, y = by, dx = out.x[k] - bx, dy = out.y[k] - by }
        end
        at = before
    end
    return out
end

-- Whether the flood's way to `c` goes over a low fence: false where it does not, and where it is out of the flood's
-- reach. Beyond the flood, the way to the square where the straight line to `c` leaves it.
function Route.hops(g, c)
    local i = index(g, c.x, c.y)
    if not i then
        local dx, dy = floor(c.x) - g.x, floor(c.y) - g.y
        local R = (g.w - 1) / 2
        local f = R / math.max(abs(dx), abs(dy), 1)
        i = index(g, g.x + floor(dx * f + 0.5), g.y + floor(dy * f + 0.5))
    end
    if not i or not g.cost[i] then return false end
    local at = i
    while g.from[at] do
        local before = g.from[at]
        local step = at - before
        if (step == 1 and g.hopEast[before]) or (step == -1 and g.hopEast[at])
            or (step == g.w and g.hopSouth[before]) or (step == -g.w and g.hopSouth[at]) then
            return true
        end
        at = before
    end
    return false
end

-- The squares on the rim of the flood it has reached: their indices, middles and costs.
local function rim(g)
    if g.rim then return g.rim end
    local out, w = { n = 0, at = {}, x = {}, y = {}, cost = {} }, g.w
    local function add(i)
        if g.cost[i] then
            local n = out.n + 1
            out.n, out.at[n], out.cost[n] = n, i, g.cost[i]
            out.x[n], out.y[n] = g.x0 + (i - 1) % w + 0.5, g.y0 + floor((i - 1) / w) + 0.5
        end
    end
    for k = 0, w - 1 do
        add(k + 1)
        add((w - 1) * w + k + 1)
        if k > 0 and k < w - 1 then
            add(k * w + 1)
            add(k * w + w)
        end
    end
    g.rim = out
    return out
end

-- How open the ground is: the share of the flood's rim that nothing is in the way to.
function Route.openness(g)
    local r, straight = rim(g), 0
    for n = 1, r.n do
        if r.cost[n] <= octile(r.x[n] - 0.5 - g.x, r.y[n] - 0.5 - g.y) + Route.DETOUR * 10 then straight = straight + 1 end
    end
    return straight / (4 * (g.w - 1))
end

-- The way to `c`: nil where the straight line is as good, false where there is none, else the way: its n points (x[k],
-- y[k]), how far on each is (at[k]) and how long it is.
function Route.to(g, c, exact)
    local dx, dy = floor(c.x) - g.x, floor(c.y) - g.y
    local straight = octile(dx, dy) + Route.DETOUR * 10
    local i = index(g, c.x, c.y)
    if i then
        local k = g.cost[i]
        if not k then return false end
        if not exact and k <= straight then return nil end
        return way(g, i)
    end
    if exact then return false end
    -- Beyond the flood: straight on where the line leaves it, else on from whichever square of its rim makes the whole
    -- way shortest.
    local R = (g.w - 1) / 2
    local f = R / math.max(abs(dx), abs(dy))
    local lx, ly = floor(dx * f + 0.5), floor(dy * f + 0.5)
    local leaves = g.cost[index(g, g.x + lx, g.y + ly)]
    if leaves and leaves <= octile(lx, ly) + Route.DETOUR * 10 then return nil end
    local best, at
    local r = rim(g)
    local rx, ry, rc, cx, cy = r.x, r.y, r.cost, c.x, c.y
    for n = 1, r.n do
        local ex, ey = cx - rx[n], cy - ry[n]
        local whole = rc[n] + 10 * sqrt(ex * ex + ey * ey)
        if not best or whole < best then best, at = whole, r.at[n] end
    end
    if not best then return false end
    if best <= straight then return nil end
    local out = way(g, at)
    local n, from = out.n, out.length
    local fx, fy = out.x[n] or g.x + 0.5, out.y[n] or g.y + 0.5
    local rest = best / 10 - from
    local steps = math.max(1, math.ceil(rest / Route.STEP))
    for k = 1, steps do
        out.x[n + k], out.y[n + k], out.at[n + k] = fx + (c.x - fx) * k / steps, fy + (c.y - fy) * k / steps, from + rest * k / steps
    end
    out.n, out.length = n + steps, best / 10
    return out
end

-- The point of `way` nearest to (x, y), and how far off it is.
function Route.near(way, x, y)
    local at, least = 1, nil
    for k = 1, way.n do
        local dx, dy = way.x[k] - x, way.y[k] - y
        local d = dx * dx + dy * dy
        if not least or d < least then at, least = k, d end
    end
    return at, sqrt(least or 0)
end

-- Where a survivor at (x, y) goes next on `way`: as far on as it goes straight, nothing in the way.
function Route.next(way, x, y)
    local first, off = Route.near(way, x, y)
    if off < Route.THERE and first < way.n then first = first + 1 end
    local k = first
    while k < way.n do
        if way.at[k + 1] - way.at[first] > octile(way.x[k + 1] - way.x[first], way.y[k + 1] - way.y[first]) / 10 + 1e-6 then break end
        k = k + 1
    end
    return { x = way.x[k], y = way.y[k] }
end

return Route
