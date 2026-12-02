local T = require "helper"
local Model = require "ZedWatch/Model"
local Threat = require "ZedWatch/Threat"
local Tactics = require "ZedWatch/Tactics"
local Fight = require "ZedWatch/Fight"
local Motor = require "ZedWatch/Motor"
local Sense = require "ZedWatch/Sense"

T.case("the motor reaches the forecast tile and a hold is reconsidered when its stance or tile changes", function()
    local ctl = { motor = Motor.new(), fight = {}, model = Model.new(), opts = { allowSneak = true } }
    local player = { getCurrentStateName = function() return "" end }
    local me = { x = .5, y = .5, z = 0 }
    local watcher = T.zed(1, -14.5, .5, Model.SHAMBLER, { speed = .05, lx = 1, ly = 0, radius = 20 })
    local snap = { me = me, zeds = {watcher} }
    local s = { all = snap.zeds, engaged = {}, nearest = 15, minTtc = math.huge, level = Threat.AWARE }
    local function idle() return false end
    Fight.treat, Fight.arm, Tactics.organize, Tactics.dropBroken, Tactics.salvage = idle, idle, idle, idle, idle
    getTimestampMs = function() return 0 end
    Fight.view = function() return { me = snap.me, summary = s, prof = { unarmed = true } } end
    Sense.hideSight = function() return { view = 40, viewMax = 40 }, snap.zeds end
    local world = T.world({ blocked = function() return true end })
    function world:spotTile(x) return { light = .001, W = x >= 1 and 100 or nil } end
    Sense.world = function() return world end
    Tactics.entries = function() return {{x = 1.5, y = .5}} end
    local commands, tolerance, targetX = 0, nil, nil
    Motor.goTo = function(m, _, x, _, _, _, arrive)
        targetX = x
        commands, tolerance, m.status = commands + 1, arrive, "working"
    end
    Motor.stop = function(m) m.status = "idle" end

    local function think(t) Tactics.decide(ctl, player, snap, s, t) end
    think(0)
    ctl.plan = Tactics.planStep(ctl)
    think(.1)
    T.eq(ctl.tactic, "hide")
    T.eq(ctl.goal.x, 1.5)
    T.truthy(tolerance <= .5, "a centred goal requires entering its tile")
    T.eq(ctl.holdGait, "sneak")

    ctl.plan.origin = {x=-.5, y=.5, z=0}
    think(.15)
    T.eq(ctl.motor.status, "working", "crossing a tile while planning keeps the walk under way")
    T.eq(commands, 1, "the existing movement command continues")

    local direct = ctl.plan
    local crossing = {}
    for k, value in pairs(direct) do crossing[k] = value end
    crossing.way = {wall = {x=.5, y=.5, dx=1, dy=0}}
    ctl.plan = crossing
    think(.16)
    T.eq(targetX, .5, "a new wall on the way to the same destination changes the motor target to its foot")
    ctl.plan = direct
    think(.17)
    T.eq(targetX, 1.5, "a replacement direct route releases the old wall approach")
    snap.me = { x=.5, y=.5, z=1 }
    think(.18)
    T.eq(ctl.goal, nil, "an adopted move no longer applies upstairs")
    T.eq(ctl.planning.floor, 1, "the replacement plan starts on the current floor")
    snap.me = me
    think(.19)
    T.eq(ctl.planning.floor, 0, "discard a pending upper-floor search after coming downstairs")
    ctl.plan = Tactics.planStep(ctl)
    think(.195)
    local beforeArrival = commands

    -- Pathfinding reports success 0.6 tiles away, still on the exposed tile.
    snap.me = { x = .9, y = .5, z = 0 }
    ctl.motor.status, ctl.moving = "arrived", false
    think(.2)
    T.eq(commands, beforeArrival + 1, "resume the final approach")
    snap.me = { x = 1.5, y = .5, z = 0 }
    ctl.motor.status, ctl.moving = "arrived", false
    think(2)
    ctl.plan = Tactics.planStep(ctl)
    think(2.1)
    T.eq(ctl.tactic, "lurk")
    T.eq(ctl.holdGait, "sneak")

    ctl.opts.allowSneak = false
    think(2.2)
    T.eq(ctl.plan, nil, "reconsider the hold before standing upright")
    ctl.opts.allowSneak = true
    think(2.3)
    ctl.plan = Tactics.planStep(ctl)
    think(2.4)
    T.eq(ctl.tactic, "lurk")
    snap.me = { x = .9, y = .5, z = 0 }
    think(2.5)
    T.eq(ctl.plan, nil, "the accepted hold no longer describes the survivor's tile")
    ctl.plan = Tactics.planStep(ctl)
    think(2.6)
    ctl.motor.status = "failed"
    think(2.7)
    local afterFailure = commands
    ctl.plan = Tactics.planStep(ctl)
    think(2.8)
    T.eq(commands, afterFailure, "a refused goal is excluded from the replacement plan")
    T.eq(ctl.plan.kind, "hold", "the refused POI was the only candidate")
end)

T.case("sheltering carries out the planner's interior leg at the forecast gait", function()
    local function inside(x, y) return x >= 0 and x < 2 and math.floor(y) == 0 end
    local room = {inside = inside, entries = {}}
    local me = {x=.5, y=.5, z=0, building="home", indoors=true, endurance=1}
    local z = {x=-10, y=.5, z=0, lx=1, ly=0, hunting=true, engaged=true, shutOut=true,
        radius=20, speed=1, known=true, dist=10.5}
    local snap, s = {me=me, zeds={z}}, {all={z}, engaged={z}}
    local ctl = {motor=Motor.new(), model=Model.new(), opts={allowSneak=true, closeDoors=true, throw=false}}
    local world = T.world({blocked=function(x,y) return not inside(x,y) end, wall=function(_,_,x) return x >= 1 end})
    function world:step() return 0 end
    function world:spotTile() return {light=1, indoors=true} end
    Sense.climber = function() return {} end
    Sense.lore = function() return {easyClimbing=true} end
    Sense.world = function() return world end
    Sense.hideSight = function() return {view=40,viewMax=40}, snap.zeds end
    Fight.view = function() return {me=me, summary=s, prof={unarmed=true}, level=0} end
    Tactics.entries = function() return {} end
    -- (The whole building is the room: its entries all shut.)
    Sense.buildingEntries = function() return {}, 0 end
    Sense.buildingShelter = function() return room end
    getTimestampMs = function() return 0 end
    local goalX, arrival
    Motor.goTo = function(m, _, x, _, _, _, tolerance)
        m.status, goalX, arrival = "working", x, tolerance
    end
    local plan = Tactics.choose(ctl, {}, snap, s, 0)
    T.eq(plan.extra.kind, "shelter")
    Tactics.shelter(ctl, {}, snap, s, 0, plan)
    T.eq(goalX, 1.5, "the tile behind the corner")
    T.eq(ctl.gait, "sneak")
    T.truthy(arrival <= .5)
end)
