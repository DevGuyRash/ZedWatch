local T = require "helper"
local Route = require "ZedWatch/Route"

local me = { x = 0.5, y = 0.5, z = 0 }

-- Ground where `between(x0, y0, x1, y1)` says what lies between two squares beside one another (nil: nothing, false:
-- no way, a number: s on top), and nothing else is in the way but what `blocked` says.
local function ground(between, blocked)
    local w = T.world({ blocked = blocked })
    function w:step(x0, y0, x1, y1)
        local v = between and between(x0, y0, x1, y1)
        if v == nil then return 0 end
        return v or nil
    end
    return w
end

-- Something between the columns x = 2 and x = 3, from row `from` to row `to`.
local function column(what, from, to)
    return function(x0, y0, x1, y1)
        if y0 == y1 and math.min(x0, x1) == 2 and y0 >= from and y0 <= to then return what end
        return nil
    end
end

T.case("on open ground every way is the straight one", function()
    local g = Route.flood(me, ground(), 2)
    -- Three across and one down: one corner (14) and two sides (10).
    T.eq(g.cost[(0 - g.y0 + 1) * g.w + (3 - g.x0) + 1], 34, "three across, one down")
    for _, c in ipairs({ { 6.5, 0.5 }, { -3.5, 8.5 }, { 12.5, -11.5 }, { 22.5, 0.5 }, { -15.5, 15.5 } }) do
        T.eq(Route.to(g, { x = c[1], y = c[2] }), nil, "to " .. c[1] .. "," .. c[2])
    end
end)

T.case("a wall is gone round by its nearer end", function()
    -- Between x = 2 and x = 3 from y = -3 to 5. To (5, 0): to (2, -4) by two corners and two sides (48), across (10), and
    -- from (3, -4) to (5, 0) by two corners and two sides again (48): 10.6 tiles, straight on as far as (2, -4).
    local g = Route.flood(me, ground(column(false, -3, 5)), 2)
    local way = Route.to(g, { x = 5.5, y = 0.5 })
    T.near(way.length, 10.6, 1e-9, "length")
    local first = Route.next(way, me.x, me.y)
    T.near(first.x, 2.5, 1e-9, "first to x")
    T.near(first.y, -3.5, 1e-9, "first to y")
    -- Once there, across, and then down to the goal: from (3, -4) to (5, 0) nothing is in the way.
    local second = Route.next(way, 2.5, -3.5)
    T.near(second.x, 5.5, 1e-9, "then to x")
    T.near(second.y, 0.5, 1e-9, "then to y")
    T.near(way.x[way.n], 5.5, 1e-9, "it ends there")
    T.near(way.at[way.n], 10.6, 1e-9, "after 10.6 tiles")
    -- What is on this side of it is as straight as ever.
    T.eq(Route.to(g, { x = 2.5, y = 0.5 }), nil, "before the wall")
end)

T.case("beyond the flooded ground the way goes on from where it is shortest", function()
    -- The same wall, and a goal 22 tiles east: round the wall to (12, -4), 48 + 10 + 90 = 14.8 tiles, and on to it,
    -- 10 across and 4 down: 10.77.
    local g = Route.flood(me, ground(column(false, -3, 5)), 2)
    local way = Route.to(g, { x = 22.5, y = 0.5 })
    T.near(way.length, 14.8 + math.sqrt(116), 1e-6, "length")
    T.near(way.x[way.n], 22.5, 1e-9, "to the goal")
    T.near(way.at[way.n], way.length, 1e-9, "at its end")
    -- The other way nothing is in the way.
    T.eq(Route.to(g, { x = -21.5, y = 0.5 }), nil, "west")
end)

T.case("a fence costs its vault", function()
    -- One second at 2 tiles/s is two tiles on top of five; half a second one, which is no detour.
    local g = Route.flood(me, ground(column(1, -40, 40)), 2)
    local way = Route.to(g, { x = 5.5, y = 0.5 })
    T.near(way.length, 7, 1e-9, "length")
    T.near(Route.next(way, me.x, me.y).x, 2.5, 1e-9, "straight as far as the fence")
    T.eq(Route.to(Route.flood(me, ground(column(0.5, -40, 40)), 2), { x = 5.5, y = 0.5 }), nil, "half a second")
    -- No corner is cut where a fence is.
    T.near(Route.to(g, { x = 5.5, y = 3.5 }).length, (3 * 14 + 2 * 10 + 20) / 10, 1e-9, "across, aslant")
end)

T.case("what cannot be got to has no way", function()
    -- A room of five squares by five.
    local function room(x0, y0, x1, y1)
        local function inside(x, y) return math.abs(x) <= 2 and math.abs(y) <= 2 end
        if inside(x0, y0) ~= inside(x1, y1) then return false end
        return nil
    end
    local g = Route.flood(me, ground(room), 2)
    T.eq(Route.to(g, { x = 2.5, y = -1.5 }), nil, "in the room")
    T.eq(Route.to(g, { x = 5.5, y = 0.5 }), false, "beside it")
    T.eq(Route.to(g, { x = 22.5, y = 0.5 }), false, "far off")
    -- A car's width in the way is walked round: no detour to speak of.
    local past = Route.flood(me, ground(nil, function(x, y) return x >= 3 and x <= 4 and y == 0 end), 2)
    T.eq(Route.to(past, { x = 8.5, y = 0.5 }), nil, "past two squares")
end)

T.case("a tall fence is crossed where the way leads over it, and nothing else is", function()
    -- The room of five squares by five again, its walls tall fences that take 3 s each: at 2 tiles/s six tiles on top. To (5, 0):
    -- five tiles and six.
    local function room(x0, y0, x1, y1)
        local function inside(x, y) return math.abs(x) <= 2 and math.abs(y) <= 2 end
        return inside(x0, y0) ~= inside(x1, y1)
    end
    local w = T.world()
    function w:step(x0, y0, x1, y1)
        if room(x0, y0, x1, y1) then return 3, "wall" end
        return 0
    end
    local g = Route.flood(me, w, 2)
    local way = Route.to(g, { x = 5.5, y = 0.5 })
    T.near(way.length, 11, 1e-9, "length")
    T.near(way.wall.x, 2.5, 1e-9, "climbed from x")
    T.near(way.wall.y, 0.5, 1e-9, "climbed from y")
    T.eq(way.wall.dx, 1, "east")
    T.eq(way.wall.dy, 0, "not south")
    T.eq(Route.next(way, me.x, me.y).x, 2.5, "first to its foot")
    T.eq(Route.to(g, { x = 2.5, y = 1.5 }), nil, "no way round in the room")
    -- The way the other way about: north.
    local north = Route.to(g, { x = 0.5, y = -5.5 }).wall
    T.eq(north.dx, 0, "not east")
    T.eq(north.dy, -1, "north")
    T.near(north.y, -1.5, 1e-9, "from the room's edge")
end)

T.case("how open the ground is: the share of its rim that nothing is in the way to", function()
    T.near(Route.openness(Route.flood(me, ground(), 2)), 1, 1e-9, "open ground")
    -- Beyond a wall along the whole east side of x = 2 lie the 25 squares of the rim's east side and 9 (x = 3 to 11) on its
    -- north and on its south side, of 96 in all.
    local g = Route.flood(me, ground(column(false, -40, 40)), 2)
    T.near(Route.openness(g), (96 - 25 - 2 * 9) / 96, 1e-9, "a wall to the east")
end)

T.case("zombies go round a tall fence they cannot climb: the ground as they walk it", function()
    -- A tall fence between x = 0 and x = 1 for y from -2 to 2. Flooded from (1, 0) on its far side, one at (0, 0) walks
    -- up to y = 3, across and back down: seven straight steps (no diagonal may cut a fence's corner), 7 tiles.
    local w = {}
    function w:walkable() return true end
    function w:step(x0, y0, x1, y1)
        if y0 == y1 and math.min(x0, x1) == 0 and math.max(x0, x1) == 1 and math.abs(y0) <= 2 then return 1.0, "wall" end
        return 0
    end
    local g = Route.flood({ x = 1.5, y = 0.5, z = 0 }, Route.zombieWorld(w), 1)
    T.near(Route.walkFrom(g, 0.5, 0.5), 7, 1e-9, "round the fence")
    T.near(Route.walkFrom(g, 1.5, 3.5), 3, 1e-9, "one on the far side walks straight")
end)

T.case("the way over a low fence is known as one: Route.hops", function()
    local w = { }
    function w:walkable() return true end
    function w:step(x0, y0, x1, y1)
        if (x0 < 3) ~= (x1 < 3) then return 1.48, "hop" end
        return 0
    end
    local g = Route.flood({ x = 0.5, y = 0.5, z = 0 }, w, 2)
    T.truthy(Route.hops(g, { x = 6.5, y = 0.5 }), "east of the fence: over it")
    T.truthy(not Route.hops(g, { x = -4.5, y = 0.5 }), "west of it: not")
end)

T.case("the way to one beyond the flood goes over a low fence where the straight line to it does", function()
    local w = { }
    function w:walkable() return true end
    function w:step(x0, y0, x1, y1)
        if (x0 < 3) ~= (x1 < 3) then return 1.48, "hop" end
        return 0
    end
    local g = Route.flood({ x = 0.5, y = 0.5, z = 0 }, w, 2)
    T.truthy(Route.hops(g, { x = 30.5, y = 0.5 }), "thirty tiles east, beyond the flood: over the fence")
    T.truthy(not Route.hops(g, { x = -30.5, y = 0.5 }), "thirty tiles west: not")
end)

T.case("a diagonal can finish a route exactly at the flood limit", function()
    -- Pay 33.6 extra tiles on the only first step. One diagonal later the cost is 33.6 + 1 + 1.4 = 36.
    for _, dx in ipairs({ -1, 1 }) do
        for _, dy in ipairs({ -1, 1 }) do
            local function blocked(x, y)
                return not ((x == 0 and y == 0) or ((x == dx or x == 2 * dx) and (y == 0 or y == dy)))
            end
            local w = ground(function(x0, y0, x1, y1)
                if (x0 == 0 and y0 == 0) or (x1 == 0 and y1 == 0) then return 33.6 end
            end, blocked)
            local g = Route.flood(me, w, 1)
            T.eq(Route.walkFrom(g, 2 * dx + 0.5, dy + 0.5), 36, "diagonal at the limit")
        end
    end
end)
