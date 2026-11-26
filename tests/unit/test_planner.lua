local T = require "helper"
local Model = require "ZedWatch/Model"
local Threat = require "ZedWatch/Threat"
local Combat = require "ZedWatch/Combat"
local Planner = require "ZedWatch/Planner"

-- The one decision (Planner.decide). Expected choices follow from the objective (docs/direction.md): never bitten, and
-- within that what threatens removed soonest at the least cost; and from the paces: a walk 1.9, a jog 3.7, a sprint
-- 4.6 tiles/s; a shambler about 0.6, a fast one 1.3, a sprinter 4.1.

local me = { x = 0.5, y = 0.5, z = 0, fx = 1, fy = 0, endurance = 1 }
local axe = { range = 1.2, minRange = 0.61, swing = 0.95, damage = 0.35, hits = 2, angle = 0.72, endurance = 0.01, weaponType = "2handed" }

local function summaryFor(zeds)
    for _, z in ipairs(zeds) do
        local dx, dy = z.x - me.x, z.y - me.y
        z.dist = math.sqrt(dx * dx + dy * dy)
    end
    return Threat.assess({ t = 0, me = me, zeds = zeds }, Model.new(), Threat.newMemory())
end

local function decide(world, zeds, extra, view)
    local v = { me = me, summary = summaryFor(zeds), prof = axe, level = Combat.WINNABLE, walk = 1.9, run = 3.7, sprint = 4.6 }
    for k, val in pairs(view or {}) do v[k] = val end
    local ctx = { view = v, world = world, interval = 0.8, sprint = true }
    for k, val in pairs(extra or {}) do ctx[k] = val end
    return Planner.decide(ctx)
end

local function pursuer(id, x, y, class) return T.zed(id, x, y, class, { targetsMe = true, seen = 1 }) end
local leaving = { level = Combat.NEVER }

T.case("a lone shambler is fought: safe at the worst, and it removes it", function()
    local c = decide(T.world(), { pursuer(1, 6.5, 0.5, Model.SHAMBLER) })
    T.eq(c.kind, "fight", "kind")
    T.truthy(c.safe, "safe")
    T.eq(c.normal.kills, 1, "it usually kills it")
end)

T.case("with fighting off it leaves instead: away, and at no more than a walk", function()
    local c = decide(T.world(), { pursuer(1, 6.5, 0.5, Model.SHAMBLER) }, nil, leaving)
    T.eq(c.kind, "go", "kind")
    T.truthy(c.safe, "safe")
    T.eq(c.gait, "walk", "a shambler is outwalked")
    T.truthy(c.x < me.x, "away from it, to=(" .. c.x .. "," .. c.y .. ")")
end)

T.case("a fast shambler is outwalked too, a sprinter behind takes a sprint", function()
    -- (A walk at 1.9 leaves a fast one at 1.3 behind; nothing short of a sprint leaves a sprinter at 4.1.)
    local c = decide(T.world(), { pursuer(1, 9.5, 0.5, Model.FAST) }, nil, leaving)
    T.eq(c.gait, "walk", "from a fast shambler")
    c = decide(T.world(), { pursuer(1, 14.5, 0.5, Model.SPRINTER) }, nil, leaving)
    T.eq(c.gait, "sprint", "from a sprinter")
    T.truthy(c.safe, "the sprint is safe")
end)

T.case("with sprinting not allowed nothing leaves a sprinter behind: no way is safe", function()
    local c = decide(T.world(), { pursuer(1, 14.5, 0.5, Model.SPRINTER) }, { sprint = false }, leaving)
    T.truthy(not c.safe, "not safe")
    T.truthy(c.trapped, "no way out")
end)

T.case("between two sprinters it leaves sideways, not toward either", function()
    local c = decide(T.world(), { pursuer(1, 12.5, 1.5, Model.SPRINTER), pursuer(2, -10.5, -1.5, Model.SPRINTER) }, nil, leaving)
    T.eq(c.kind, "go", "kind")
    T.truthy(math.abs(c.y - me.y) > math.abs(c.x - me.x), "sideways, to=(" .. c.x .. "," .. c.y .. ")")
end)

T.case("never targets blocked squares", function()
    local world = T.world({ blocked = function(x) return x < -2 end })
    local c = decide(world, { pursuer(1, 6.5, 0.5, Model.FAST) }, nil, leaving)
    T.truthy(c.x >= -2, "to=(" .. c.x .. "," .. c.y .. ")")
end)

T.case("recently failed goals are avoided", function()
    local zeds = function() return { pursuer(1, 6.5, 0.5, Model.FAST) } end
    local first = decide(T.world(), zeds(), nil, leaving)
    local second = decide(T.world(), zeds(), { avoid = { { x = first.x, y = first.y } } }, leaving)
    T.truthy(Planner.dist(first.x, first.y, second.x, second.y) >= Planner.NEAR_BAD, "another goal, to=(" .. second.x .. "," .. second.y .. ")")
end)

T.case("a way under way is kept while it is safe", function()
    local zeds = function() return { pursuer(1, 6.5, 0.5, Model.FAST) } end
    -- A goal that is safe but not what a fresh plan would take: north-west, where the best is west.
    local kept = decide(T.world(), zeds(), { current = { kind = "go", x = -8.5, y = -8.5 } }, leaving)
    T.near(kept.x, -8.5, 0.01, "x")
    T.near(kept.y, -8.5, 0.01, "y")
end)

T.case("only when cornered: it leaves a fight it could win while a way is safe", function()
    local c = decide(T.world(), { pursuer(1, 6.5, 0.5, Model.SHAMBLER) }, nil, { level = Combat.CORNERED })
    T.eq(c.kind, "go", "kind")
end)

T.case("what ends out of reach beats a way that only keeps ahead", function()
    -- A ladder two tiles off, three fast shamblers ten tiles away: up it long before they are there.
    local zeds = { pursuer(1, 10.5, 0.5, Model.FAST), pursuer(2, 10.5, 2.5, Model.FAST), pursuer(3, 10.5, -1.5, Model.FAST) }
    local ladder = { name = "ladder up", kind = "climb", x = -1.5, y = 0.5, z = 0, fall = 0, act = { seconds = 1, away = true } }
    local c = decide(T.world(), zeds, { extras = { ladder } }, leaving)
    T.eq(c.kind, "extra", "kind")
    T.eq(c.extra, ladder, "the ladder")
    -- A rope that may drop it is not safe: it walks away instead.
    local rope = { name = "rope up", kind = "climb", x = -1.5, y = 0.5, z = 0, fall = 0.3, act = { seconds = 1, away = true } }
    zeds = { pursuer(1, 10.5, 0.5, Model.FAST), pursuer(2, 10.5, 2.5, Model.FAST), pursuer(3, 10.5, -1.5, Model.FAST) }
    c = decide(T.world(), zeds, { extras = { rope } }, leaving)
    T.eq(c.kind, "go", "kind")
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

T.case("with nobody in its way it leaves the yard by its gate", function()
    -- One sprinter 9 tiles off in the north-east, beyond the wall: out by the south and away, or nothing.
    local c = decide(yard(), { pursuer(1, 5.5, -7.5, Model.FAST) }, nil, leaving)
    T.eq(c.kind, "go", "kind")
    T.truthy(c.y > 0 or (math.abs(c.x) <= 4 and c.y >= -4), "south or in the yard, to=(" .. c.x .. "," .. c.y .. ")")
end)

T.case("cornered in a yard with a fence it can climb, it goes over it; with a wall it cannot, nothing is safe", function()
    -- Two fast shamblers in the gate, the only way out on foot. A fence of 3 s is climbed before they are across the
    -- yard (5 tiles at 1.3 tiles/s) and leaves them behind for good.
    local function pursuers() return { pursuer(1, 0.5, 5.5, Model.FAST), pursuer(2, 1.5, 6.5, Model.FAST) } end
    local c = decide(yard(3), pursuers(), nil, leaving)
    T.eq(c.kind, "go", "kind")
    T.truthy(c.way and c.way.wall, "over the fence, to=(" .. c.x .. "," .. c.y .. ")")
    T.truthy(c.safe, "safe")
end)

T.case("a path's times are its length at the pace, slower among trees, and waits where a step costs", function()
    local open = Planner.path(me, { x = 6.5, y = 0.5 }, nil, 2, "walk", T.world())
    T.eq(open.n, 4, "a point every tile and a half")
    T.near(open.t[4], 3, 1e-6, "six tiles at two a second")
    local Rules = require "ZedWatch/Rules"
    local trees = Planner.path(me, { x = 6.5, y = 0.5 }, nil, 2, "walk", T.world({ cover = function() return 1 end }))
    T.near(trees.t[4], 3 / Rules.facts.trees.walk, 1e-6, "among trees")
end)

T.case("safe beats unsafe, then what removes more, then what is done sooner", function()
    local function o(t) local out = { safe = true, kills = 0, cleared = math.huge, spent = 0, away = false, rank = 2, close = 5, slack = 10, harm = 0, at = math.huge, order = 1 }
        for k, v in pairs(t) do out[k] = v end
        return out end
    T.truthy(Planner.better(o({}), o({ safe = false, kills = 3 })), "safe first")
    T.truthy(Planner.better(o({ kills = 2, cleared = 20 }), o({ kills = 1, cleared = 5 })), "more removed")
    T.truthy(Planner.better(o({ kills = 2, cleared = 10 }), o({ kills = 2, cleared = 20 })), "sooner")
    T.truthy(Planner.better(o({ away = true, rank = 3 }), o({ rank = 2 })), "out of reach")
    T.truthy(Planner.better(o({ rank = 2 }), o({ rank = 3, slack = 30 })), "the slower gait")
    T.truthy(Planner.better(o({ safe = false, at = 9 }), o({ safe = false, at = 3 })), "bitten later")
    T.truthy(Planner.better(o({ safe = false, harm = 0, at = 3 }), o({ safe = false, harm = 1, at = 9 })), "usually unbitten")
end)

T.case("a plan made in slices is the plan made at once", function()
    -- In the game a plan is spread over frames: the planner pauses between its stages (a coroutine's yield).
    local function zeds() return { pursuer(1, 6.5, 0.5, Model.FAST), pursuer(2, -7.5, 2.5, Model.SHAMBLER), pursuer(3, 1.5, 9.5, Model.SHAMBLER) } end
    local whole = decide(T.world(), zeds())
    local co = coroutine.create(function() return decide(T.world(), zeds(), { pause = coroutine.yield }) end)
    local slices, ok, sliced = 0, nil, nil
    repeat
        ok, sliced = coroutine.resume(co)
        T.truthy(ok, "no error: " .. tostring(sliced))
        slices = slices + 1
    until coroutine.status(co) == "dead"
    T.truthy(slices >= 3, "in several slices: " .. slices)
    T.eq(sliced.kind, whole.kind, "kind")
    T.eq(sliced.why, whole.why, "why")
end)
