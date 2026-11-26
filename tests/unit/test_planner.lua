local T = require "helper"
local Model = require "ZedWatch/Model"
local Threat = require "ZedWatch/Threat"
local Planner = require "ZedWatch/Planner"

local me = { x = 0.5, y = 0.5, z = 0 }

local function summaryFor(zeds)
    for _, z in ipairs(zeds) do
        local dx, dy = z.x - me.x, z.y - me.y
        z.dist = math.sqrt(dx * dx + dy * dy)
    end
    return Threat.assess({ t = 0, me = me, zeds = zeds }, Model.new(), Threat.newMemory())
end

local function plan(world, zeds, extra)
    local ctx = { me = me, summary = summaryFor(zeds), world = world, mySpeed = 1.9 }
    for k, v in pairs(extra or {}) do ctx[k] = v end
    return Planner.plan(ctx)
end

T.case("flees away from a single pursuer", function()
    local best = plan(T.world(), { T.zed(1, 6.5, 0.5, Model.FAST, { targetsMe = true }) })
    T.truthy(best.x < me.x, "best destination is on the far side (x=" .. best.x .. ")")
end)

T.case("route past a zombie is an interception", function()
    local summary = summaryFor({ T.zed(1, 6.5, 0.5, Model.FAST, { targetsMe = true }) })
    -- Toward the zombie at x=10.5 the route crosses it; away at x=-9.5 nobody can cut in.
    T.truthy(Planner.interception(me, { x = 10.5, y = 0.5 }, summary.all, 1.9) > 0.5, "toward")
    T.near(Planner.interception(me, { x = -9.5, y = 0.5 }, summary.all, 1.9), 0, 1e-9, "away")
end)

T.case("with sprinters at its heels it does not run through them", function()
    -- Two sprinters 0.7 and 1.0 tiles to the south-west: whichever way it runs one could be on it at once, and far enough
    -- off every way ends as far from them. Straight over them each counts by how near the way passes (0: in full); to
    -- the north-east nothing is ahead; due west both are, 0.5 and 0.7 tiles aside: 1 - 0.5 / 1.2 and 1 - 0.7 / 1.2.
    local zeds = { T.zed(1, 0, 0, Model.SPRINTER, { targetsMe = true, engaged = true }), T.zed(2, -0.2, -0.2, Model.SPRINTER, { targetsMe = true, engaged = true }) }
    local prepared = Planner.prepare(summaryFor(zeds).all)
    T.near(Planner.through(me, { x = -9.5, y = -9.5 }, prepared), 2, 1e-6, "over them")
    T.near(Planner.through(me, { x = 10.5, y = 10.5 }, prepared), 0, 1e-9, "away")
    T.near(Planner.through(me, { x = -9.5, y = 0.5 }, prepared), 2 - 0.5 / 1.2 - 0.7 / 1.2, 1e-6, "past them")
    local best = plan(T.world(), zeds, { mySpeed = 4.6 })
    T.truthy((best.x - me.x) + (best.y - me.y) > 0, "away from them, best=(" .. best.x .. "," .. best.y .. ")")
end)

T.case("does not walk into an idle cluster", function()
    -- Pursuer to the east; idle cluster to the west. The planner should leave north or south.
    local zeds = { T.zed(1, 7.5, 0.5, Model.FAST, { targetsMe = true }) }
    for i = 1, 6 do zeds[#zeds + 1] = T.zed(10 + i, -8.5 + (i % 3), 0.5 + (i - 3), Model.SHAMBLER, {}) end
    local best = plan(T.world(), zeds)
    T.truthy(math.abs(best.y - me.y) > math.abs(best.x - me.x) * 0.5, "leaves sideways, best=(" .. best.x .. "," .. best.y .. ")")
    T.truthy(best.terms.crowd < 1.0, "low crowding at destination")
end)

T.case("never targets blocked squares", function()
    local world = T.world({ blocked = function(x) return x > 3 end })
    local _, list = plan(world, { T.zed(1, -6.5, 0.5, Model.FAST, { targetsMe = true }) })
    for _, c in ipairs(list) do T.truthy(c.x <= 3, "candidate at x=" .. c.x) end
end)

T.case("prefers open ground to forest when the open route is nearly as good", function()
    -- Pursuer due south; everything north of y=2 is forest. Sideways escapes stay open.
    local world = T.world({ cover = function(_, y) return y > 2 and 1 or 0 end })
    local best = plan(world, { T.zed(1, 0.5, -5.5, Model.FAST, { targetsMe = true }) })
    T.truthy(best.terms.tree < 0.5, "tree term " .. best.terms.tree)
end)

T.case("hidden destinations are recognised", function()
    -- A wall along x=3 for |y|<=4 blocks sight from the pursuer to the west of it.
    local wall = function(x0, y0, x1, y1)
        if (x0 - 3) * (x1 - 3) >= 0 then return false end
        local t = (3 - x0) / (x1 - x0)
        return math.abs(y0 + (y1 - y0) * t) <= 4
    end
    local _, list = plan(T.world({ wall = wall }), { T.zed(1, -5.5, 0.5, Model.FAST, { targetsMe = true, sees = true }) })
    local sawHidden, sawExposed = false, false
    for _, c in ipairs(list) do
        if c.terms.hidden == 1 then sawHidden = true; T.truthy(c.x > 3, "hidden candidate behind the wall") end
        if c.terms.hidden and c.terms.hidden < 0 then sawExposed = true end
    end
    T.truthy(sawExposed, "some candidates are exposed")
end)

T.case("recently failed goals are avoided", function()
    local zeds = { T.zed(1, 6.5, 0.5, Model.FAST, { targetsMe = true }) }
    local first = plan(T.world(), zeds)
    local second = plan(T.world(), zeds, { avoid = { { x = first.x, y = first.y } } })
    T.truthy(Planner.dist(first.x, first.y, second.x, second.y) >= 2, "picked a different destination")
end)

T.case("the centre of a ring is enclosed, its outside is not", function()
    -- Eight zombies at radius 5, 45 degrees apart, each blocking +-35 degrees: no gap at the
    -- centre. From (8, 0) only three are within 9 tiles, all to the west: about 147 degrees.
    local zeds = {}
    for i = 0, 7 do
        local a = i * math.pi / 4
        zeds[#zeds + 1] = { x = 5 * math.cos(a), y = 5 * math.sin(a) }
    end
    T.truthy(Planner.enclosure(0, 0, zeds, 9) >= 0.95, "centre fully enclosed")
    local outside = Planner.enclosure(8, 0, zeds, 9)
    T.truthy(outside > 0.3 and outside < 0.5, "outside about 0.41, got " .. outside)
end)

T.case("from outside, rooms behind walls are not destinations", function()
    -- A building occupies x >= 4; outdoors, ring candidates inside it are skipped.
    local world = T.world()
    function world:indoors(x) return x >= 4 end
    local _, list = plan(world, { T.zed(1, -5.5, 0.5, Model.FAST, { targetsMe = true }) })
    for _, c in ipairs(list) do T.truthy(c.x < 4 or c.kind ~= "ring", "candidate inside at x=" .. c.x) end
end)

T.case("inside, rooms of the building stay available", function()
    local world = T.world()
    function world:indoors(x) return x >= 0 end
    local indoorMe = { x = 0.5, y = 0.5, z = 0, indoors = true }
    local s = summaryFor({ T.zed(1, -5.5, 0.5, Model.FAST, { targetsMe = true }) })
    local _, list = Planner.plan({ me = indoorMe, summary = s, world = world, mySpeed = 1.9 })
    local inside = 0
    for _, c in ipairs(list) do if c.x >= 0 then inside = inside + 1 end end
    T.truthy(inside > 0, "interior candidates kept")
end)

T.case("horde mass on a bearing counts its sector and half of each neighbour", function()
    local sectors = {}
    for k = 1, 16 do sectors[k] = 0 end
    sectors[1], sectors[2], sectors[16], sectors[9] = 10, 4, 6, 30
    -- Due east: (10 + 0.5 * (4 + 6)) / 10 = 1.5; due west: (30 + 0) / 10 = 3.
    T.near(Planner.mass(me, { x = me.x + 20, y = me.y }, sectors), 1.5, 1e-9, "east")
    T.near(Planner.mass(me, { x = me.x - 20, y = me.y }, sectors), 3.0, 1e-9, "west")
    T.near(Planner.mass(me, { x = me.x, y = me.y + 20 }, sectors), 0, 1e-9, "north")
end)

-- The interception term written out plainly: every zombie checked at every route sample,
-- each chasing where we are.
local function bruteInterception(c, zeds, mySpeed)
    local length = Planner.dist(me.x, me.y, c.x, c.y)
    local steps = math.max(1, math.ceil(length / Planner.SAMPLE_STEP))
    local total = 0
    for _, z in ipairs(zeds) do
        if not z.down then
            local worst = 0
            local delay = z.engaged and 0 or Planner.IDLE_NOTICE_DELAY
            local speed = math.max(z.speed, 0.05)
            local zx, zy = z.x, z.y
            local ux, uy, tPrev = me.x, me.y, 0
            for k = 1, steps do
                local f = k / steps
                local px, py = me.x + (c.x - me.x) * f, me.y + (c.y - me.y) * f
                local tk = length * f / mySpeed
                local moving = tk - math.max(tPrev, delay)
                if moving > 0 then
                    local d = Planner.dist(zx, zy, ux, uy)
                    if d > 1e-6 then
                        local len = math.min(d, speed * moving)
                        zx, zy = zx + (ux - zx) / d * len, zy + (uy - zy) / d * len
                    end
                end
                local r = math.max(0, Planner.dist(zx, zy, px, py) - Model.REACH)
                local after = math.max(0, delay - tk) + r / speed
                worst = math.max(worst, (Planner.SAFETY - after) / Planner.SAFETY)
                ux, uy, tPrev = px, py, tk
            end
            if worst > 0 then total = total + math.min(worst, 2) * (z.engaged and 1 or Planner.IDLE_WEIGHT) end
        end
    end
    return total
end

T.case("skipping zombies that cannot reach a route changes no interception value", function()
    -- A fixed pseudo-random crowd, every candidate of a horde plan: same totals as checking
    -- every zombie at every sample.
    local seed = 7
    local function rnd() seed = (seed * 1103515245 + 12345) % 2147483648; return seed / 2147483648 end
    local zeds = {}
    for i = 1, 40 do
        local class = (i % 3 == 0) and Model.FAST or Model.SHAMBLER
        zeds[i] = T.zed(i, (rnd() - 0.5) * 60, (rnd() - 0.5) * 60, class, { targetsMe = i % 4 ~= 0 })
    end
    local s = summaryFor(zeds)
    for _, c in ipairs(Planner.candidates(me, T.world(), nil, nil, true)) do
        T.near(Planner.interception(me, c, s.all, 3.7), bruteInterception(c, s.all, 3.7), 1e-9,
            string.format("candidate %.1f,%.1f", c.x, c.y))
    end
end)

T.case("inside a closing horde the way out leads through the gap, past the ring", function()
    -- Forty shamblers on a ring of 24 tiles, all after us, leave a gap from 60 to 120
    -- degrees (north). Every destination inside the ring is one the ring closes on; the
    -- way out is north and beyond 24 tiles.
    local zeds = {}
    for i = 1, 40 do
        local a = math.rad(120 + (i - 0.5) * 300 / 40)
        zeds[i] = T.zed(i, me.x + 24 * math.cos(a), me.y + 24 * math.sin(a), Model.SHAMBLER, { targetsMe = true })
    end
    local best = plan(T.world(), zeds, { mySpeed = 3.7 })
    local bearing = math.deg(math.atan2(best.y - me.y, best.x - me.x))
    T.truthy(bearing > 60 and bearing < 120, "bearing " .. bearing)
    T.truthy(Planner.dist(me.x, me.y, best.x, best.y) > 24, "past the ring, best=(" .. best.x .. "," .. best.y .. ")")
end)

T.case("a closing ring is told from pursuers on a few sides", function()
    -- Each pursuer blocks +-35 degrees: six around us block all 360, four 280 (0.78), three
    -- only 210 (0.58), and three is too few for a ring anyway.
    local function around(n)
        local zeds = {}
        for i = 1, n do
            local a = (i - 1) * 2 * math.pi / n
            zeds[i] = T.zed(i, me.x + 7 * math.cos(a), me.y + 7 * math.sin(a), Model.FAST, { targetsMe = true })
        end
        return summaryFor(zeds)
    end
    T.truthy(Planner.closingRing(me, around(6)), "six")
    T.truthy(Planner.closingRing(me, around(4)), "four")
    T.eq(Planner.closingRing(me, around(3)), false, "three")
end)

T.case("in a closing ring of six fast zombies the way out runs between two, past the ring", function()
    -- Six fast pursuers 7 tiles out, 60 degrees apart, judged at a jog. Every destination
    -- inside the ring is one it closes on within seconds; the widest ways out run midway
    -- between neighbours (30 + k x 60 degrees), and lead beyond 7 tiles.
    local zeds = {}
    for i = 1, 6 do
        local a = (i - 1) * math.pi / 3
        zeds[i] = T.zed(i, me.x + 7 * math.cos(a), me.y + 7 * math.sin(a), Model.FAST, { targetsMe = true })
    end
    local best = plan(T.world(), zeds, { mySpeed = 3.7 })
    local bearing = math.deg(math.atan2(best.y - me.y, best.x - me.x))
    local off = math.abs(((bearing - 30) % 60 + 60) % 60)
    if off > 30 then off = 60 - off end
    T.truthy(off <= 15, "between two zombies, bearing " .. bearing)
    T.truthy(Planner.dist(me.x, me.y, best.x, best.y) > 7, "past the ring, best=(" .. best.x .. "," .. best.y .. ")")
end)

-- A walled yard nine squares by nine (`world:step`, Route) with a gate one square wide in the middle of its south side;
-- or a fenced one, whose fence takes `climb` s to get over.
local function yard(climb)
    local w = T.world()
    local function inside(x, y) return math.abs(x) <= 4 and y >= -4 and y <= 4 end
    function w:step(x0, y0, x1, y1)
        if inside(x0, y0) ~= inside(x1, y1) and not (x0 == 0 and x1 == 0 and math.max(y0, y1) == 5) then
            if climb then return climb, "wall" end
            return nil
        end
        return 0
    end
    return w
end

T.case("a goal beyond a wall is judged by the way there", function()
    -- Two fast shamblers at the yard's gate, 5 and 6 tiles south. On open ground it runs north. Here the one way out
    -- leads through them (the first is on it as the survivor gets there: 1), so nothing out there is as good as the
    -- yard itself.
    local function pursuers() return { T.zed(1, 0.5, 5.5, Model.FAST, { targetsMe = true }), T.zed(2, 1.5, 6.5, Model.FAST, { targetsMe = true }) } end
    local open = plan(T.world(), pursuers(), { mySpeed = 3.7 })
    T.truthy(open.y < -5, "open ground: north, best=(" .. open.x .. "," .. open.y .. ")")
    local best, list = plan(yard(), pursuers(), { mySpeed = 3.7 })
    T.truthy(math.abs(best.x) < 5 and best.y > -4 and best.y < 5, "in the yard, best=(" .. best.x .. "," .. best.y .. ")")
    local judged = 0
    for _, c in ipairs(list) do
        if math.abs(c.x) < 3 and c.y < -5 and c.y > -12 then
            judged = judged + 1
            T.truthy(c.way and c.way.length > 15, "north of it, round by the south: " .. tostring(c.way and c.way.length))
            T.truthy(c.terms.intercept >= 1, "through them: " .. c.terms.intercept)
        end
    end
    T.truthy(judged > 0, "some lie north of it")
end)

T.case("with nobody in its way it leaves the yard by its gate", function()
    -- One fast shambler 7 tiles off in the north-east, beyond the wall: out by the south and away, or nothing.
    local best = plan(yard(), { T.zed(1, 5.5, -7.5, Model.FAST, { targetsMe = true }) }, { mySpeed = 3.7 })
    T.truthy(best.y > 0, "south, best=(" .. best.x .. "," .. best.y .. ")")
end)

T.case("along a way a zombie's arrival is judged where the way leads", function()
    -- Round a wall's end: 4 tiles north, across, 4 south. A zombie by the wall's end cuts it off; one beyond the goal,
    -- 3 tiles on and slow, does not in the time the way takes at 3.7 tiles/s (8 tiles: 2.2 s; 0.5 tiles/s: 1.1 tiles).
    local way = { n = 9, length = 9, x = {}, y = {}, at = {} }
    for k = 1, 4 do way.x[k], way.y[k], way.at[k] = 0.5, 0.5 - k, k end
    for k = 5, 9 do way.x[k], way.y[k], way.at[k] = 1.5, 0.5 - (9 - k), k end
    local c = { x = 1.5, y = 0.5 }
    local function cut(x, y) return Planner.interception(me, c, summaryFor({ T.zed(1, x, y, Model.SHAMBLER, { targetsMe = true }) }).all, 3.7, Planner.along(way, me, 3.7)) end
    T.truthy(cut(1.5, -4.5) > 0.5, "at the wall's end: " .. cut(1.5, -4.5))
    T.near(cut(1.5, 9.5), 0, 1e-9, "far beyond the goal")
    -- Half the way gone, only what is left counts.
    local half = Planner.along(way, { x = 0.5, y = -3.5 }, 3.7)
    T.near(half.length, 5, 1e-9, "five tiles left")
    T.near(half.t[half.n], 5 / 3.7, 1e-9, "in their time")
end)

T.case("trapped in a yard with a fence it can climb, it goes over it", function()
    -- The same yard, the pursuers as slow as they come and 12 tiles down the way through its gate: a fence of 3 s is
    -- climbed long before they are there (12 tiles at 0.64 tiles/s). One beyond climbing is not.
    local function pursuers() return { T.zed(1, 0.5, 9.5, Model.SHAMBLER, { targetsMe = true }), T.zed(2, 1.5, 9.5, Model.SHAMBLER, { targetsMe = true }) } end
    local best = plan(yard(3), pursuers(), { mySpeed = 3.7 })
    T.truthy(best.way and best.way.wall, "over the fence, best=(" .. best.x .. "," .. best.y .. ")")
    T.eq(best.way.wall.dy, -1, "the north one")
    local shut = plan(yard(), pursuers(), { mySpeed = 3.7 })
    T.truthy(not (shut.way and shut.way.wall), "no fence to climb")
end)

T.case("what stays in a pocket loses by how much its ways out are cut off", function()
    -- Candidates 3 tiles off with nothing in their way, and one 12 tiles off, cut off by 1.5: with all but a tenth of the
    -- ground's rim out of sight (0.9, and 0.3 is nothing yet: 0.6 of 0.7 counts) the near ones lose 6 x 0.857 x 1.5. A way
    -- out with nothing in it leaves them as they were; so does open ground.
    local function list(cut) return { { length = 3, score = 0, terms = { noway = 0, intercept = 0 } }, { length = 12, score = 0, terms = { noway = 0, intercept = cut } },
        { length = 12, score = 0, terms = { noway = 1, intercept = 0 } } } end
    local l = list(1.5)
    T.eq(Planner.pocket(l, 0.9), true, "trapped")
    T.near(l[1].score, -6 * (0.6 / 0.7) * 1.5, 1e-9, "the near one")
    T.near(l[2].score, 0, 1e-9, "the way out")
    l = list(0)
    T.eq(Planner.pocket(l, 0.9), false, "not trapped")
    T.near(l[1].score, 0, 1e-9, "a way out")
    l = list(1.5)
    T.eq(Planner.pocket(l, 0.2), false, "open ground")
    T.near(l[1].score, 0, 1e-9, "open ground")
end)
