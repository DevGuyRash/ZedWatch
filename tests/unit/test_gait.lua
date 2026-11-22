local T = require "helper"
local Model = require "ZedWatch/Model"
local Threat = require "ZedWatch/Threat"
local Gait = require "ZedWatch/Gait"
local Planner = require "ZedWatch/Planner"

local opts = { allowSprint = true, minSprintEndurance = 0.25, allowSneak = true }
local fresh = { endurance = 1, canSprint = true, canRun = true }

local function summaryFor(zeds)
    local model = Model.new()
    return Threat.assess({ t = 0, me = { x = 0, y = 0, z = 0 }, zeds = zeds }, model, Threat.newMemory()), model
end

T.case("fast shambler is outwalked", function()
    -- walk 1.9 > fast 1.3: the gap never closes, so walking is enough.
    local s, model = summaryFor({ T.zed(1, 8, 0, Model.FAST, { targetsMe = true }) })
    T.eq((Gait.choose(Gait.newState(), s, fresh, model, opts, 0)), "walk", "gait")
end)

T.case("distant sprinter needs a jog, not a sprint", function()
    -- walk: gap 20-1.05-1.2=17.75 at closing 4.1-1.9=2.2 -> 8.1 s < 14 s horizon.
    -- run:  closing 4.1-3.7=0.4 -> 44.4 s >= 5 s horizon.
    local s, model = summaryFor({ T.zed(1, 20, 0, Model.SPRINTER, { targetsMe = true }) })
    T.eq((Gait.choose(Gait.newState(), s, fresh, model, opts, 0)), "run", "gait")
end)

T.case("close sprinter forces a sprint", function()
    -- run: gap 4-2.25=1.75 at closing 0.4 -> 4.4 s < 5 s; sprint 4.6 > 4.1 never closes.
    local s, model = summaryFor({ T.zed(1, 4, 0, Model.SPRINTER, { targetsMe = true }) })
    T.eq((Gait.choose(Gait.newState(), s, fresh, model, opts, 0)), "sprint", "gait")
end)

T.case("tired survivor jogs while jogging still buys two seconds", function()
    -- Endurance 0.1 < 0.25 and the run margin 4.4 s >= 2 s, so sprinting is not permitted.
    local s, model = summaryFor({ T.zed(1, 4, 0, Model.SPRINTER, { targetsMe = true }) })
    local tired = { endurance = 0.1, canSprint = true, canRun = true }
    T.eq((Gait.choose(Gait.newState(), s, tired, model, opts, 0)), "run", "gait")
end)

T.case("tired survivor still sprints when a sprinter is on top of them", function()
    -- dist 2.8: run margin (2.8-2.25)/0.4 = 1.4 s < 2 s, so the endurance reserve is spent.
    local s, model = summaryFor({ T.zed(1, 2.8, 0, Model.SPRINTER, { targetsMe = true }) })
    local tired = { endurance = 0.1, canSprint = true, canRun = true }
    T.eq((Gait.choose(Gait.newState(), s, tired, model, opts, 0)), "sprint", "gait")
end)

T.case("sprinting disabled falls back to jogging", function()
    local s, model = summaryFor({ T.zed(1, 4, 0, Model.SPRINTER, { targetsMe = true }) })
    local noSprint = { allowSprint = false, minSprintEndurance = 0.25 }
    T.eq((Gait.choose(Gait.newState(), s, fresh, model, noSprint, 0)), "run", "gait")
end)

T.case("slowing down waits for the hold time", function()
    local model = Model.new()
    local state = Gait.newState()
    local close = summaryFor({ T.zed(1, 4, 0, Model.SPRINTER, { targetsMe = true }) })
    T.eq((Gait.choose(state, close, fresh, model, opts, 0)), "sprint", "first")
    local calm = summaryFor({ T.zed(2, 8, 0, Model.FAST, { targetsMe = true }) })
    T.eq((Gait.choose(state, calm, fresh, model, opts, 1.0)), "sprint", "held at 1.0 s")
    T.eq((Gait.choose(state, calm, fresh, model, opts, 1.6)), "sprint", "hold starts counting at 1.0 s")
    T.eq((Gait.choose(state, calm, fresh, model, opts, 2.6)), "walk", "released after 1.5 s")
end)

T.case("unseen with no close pursuer sneaks", function()
    local s, model = summaryFor({})
    T.eq((Gait.choose(Gait.newState(), s, fresh, model, opts, 0, true)), "sneak", "gait")
end)

local function routeFor(zed)
    local model = Model.new()
    local me = { x = 0.5, y = 0.5, z = 0 }
    local dx, dy = zed.x - me.x, zed.y - me.y
    zed.dist = math.sqrt(dx * dx + dy * dy)
    local s = Threat.assess({ t = 0, me = me, zeds = { zed } }, model, Threat.newMemory())
    return (Gait.forRoute(s, me, { x = 10.5, y = 0.5 }, model, opts, true, true))
end

T.case("route with only a chaser behind is walkable", function()
    -- Fast shambler 4 tiles behind: every route point is reached long before it can get there.
    T.eq(routeFor(T.zed(1, -3.5, 0.5, Model.FAST, { targetsMe = true })), "walk", "gait")
end)

T.case("route crossing in front of a fast shambler needs a sprint", function()
    -- Zombie at (6.5, 5.5), 5 tiles off the route: at (6.5, 0.5) it needs (5-1.05)/1.3 = 3.04 s.
    -- walk 6/1.9 = 3.16 s and jog 6/3.7 = 1.62 s leave less than the 1.6 s safety margin;
    -- sprint 6/4.6 = 1.30 s and every later point stay within it.
    T.eq(routeFor(T.zed(1, 6.5, 5.5, Model.FAST, { targetsMe = true })), "sprint", "gait")
end)

T.case("a tired survivor keeps the reserve when the route is only mildly contested", function()
    -- Same crossing as above but with endurance 0.1: jogging leaves risk below 1.0, so the
    -- reserve holds and the route asks for a jog, not a sprint.
    local model = Model.new()
    local me = { x = 0.5, y = 0.5, z = 0, endurance = 0.1 }
    local zed = T.zed(1, 6.5, 5.5, Model.FAST, { targetsMe = true })
    zed.dist = math.sqrt(36 + 25)
    local s = Threat.assess({ t = 0, me = me, zeds = { zed } }, model, Threat.newMemory())
    local runRisk = Planner.interception(me, { x = 10.5, y = 0.5 }, s.all, model:playerSpeed("run"))
    T.truthy(runRisk < 1.0, "jog risk below 1.0 (" .. runRisk .. ")")
    T.eq((Gait.forRoute(s, me, { x = 10.5, y = 0.5 }, model, opts, true, true)), "run", "gait")
end)
