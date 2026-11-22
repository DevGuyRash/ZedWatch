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
