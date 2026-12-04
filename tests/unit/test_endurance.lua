local T = require "helper"
local Combat = require "ZedWatch/Combat"
local Fight = require "ZedWatch/Fight"
local Model = require "ZedWatch/Model"
local Planner = require "ZedWatch/Planner"
local Rollout = require "ZedWatch/Rollout"
local Rules = require "ZedWatch/Rules"
local Sense = require "ZedWatch/Sense"

-- defines.lua uses 0.000093 / 3 for idle recovery. Fitness 5 gives 1.2,
-- sitting multiplies by 5, and the nominal clock supplies 48 units per second.
local seatedRate = (0.000093 / 3) * 1.2 * 5 * 48

local function decide(me, z)
    me.x, me.y, me.z = 0.5, 0.5, 0
    me.fx, me.fy = 1, 0
    return Planner.decide({
        view = {
            me = me, prof = { unarmed = true, range = 1.1, angle = 0.5 }, level = Combat.WINNABLE,
            summary = { all = { z }, engaged = z.engaged and { z } or {} },
            character = { fitness = 5 }, rising = 1, busy = 1,
        },
        world = T.world(), interval = 0.8,
    })
end

T.case("stay seated or resting when an idle zombie four tiles away cannot reach the survivor in time", function()
    local idle = { x = 4.5, y = 0.5, z = 0, dist = 4, speed = 0.6, lunge = 2.7, health = 1, activity = "idle" }
    for _, posture in ipairs({ "sitting", "resting" }) do
        local choice = decide({ [posture] = true, endurance = 0.76, heavyLoad = 2 }, idle)
        T.eq(choice.kind, "rest")
        T.eq(choice.doom.bites, 0)
        T.near(choice.normal.endurance, 0.76 + 0.8 * seatedRate, 1e-8, "0.7671424 after sitting under load")
    end
    T.eq(decide({ sitting = true, endurance = 1 }, idle).kind, "rest", "full endurance does not end a safe seat")
end)

T.case("a bite before the survivor can leave rules out rest", function()
    local z = { x = 1, y = 0.5, z = 0, dist = 0.5, speed = 0.6, lunge = 2.7, health = 1,
        engaged = true, targetsMe = true, attacking = true }
    local choice, options = decide({ sitting = true, endurance = 0.76 }, z)
    T.truthy(choice.kind ~= "rest", "do not stay seated in bite reach")
    for _, option in ipairs(options) do T.truthy(option.kind ~= "rest", "doom rejected the rest option") end
end)

T.case("starting to rest between decisions cancels a pending strike", function()
    for _, name in ipairs({ "watch", "motion", "idleFor", "bumping", "lastBump", "attacking" }) do
        Sense[name] = function() end
    end
    Sense.look = function() return 1, 0 end
    local reflexes = 0
    Fight.reflex = function() reflexes = reflexes + 1; return true end
    for _, posture in ipairs({ "isSitting", "isResting" }) do
        local player = {
            getForwardDirectionX = function() return 1 end,
            getForwardDirectionY = function() return 0 end,
            isAttackStarted = function() return false end,
            isSitting = function() return posture == "isSitting" end,
            isResting = function() return posture == "isResting" end,
        }
        local ctl = { tactic = "fight", snap = { me = {} }, fight = { waitFor = { untilT = 2 } } }
        Fight.frame(ctl, player, 1)
        T.eq(ctl.fight.waitFor, nil, "a stale strike does not survive the change in posture")
    end
    T.eq(reflexes, 0, "the previous fight does not interrupt recovery")
end)

T.case("sprint spending stops at the engine moodle and the path continues at a jog", function()
    local run, sprint = Model.playerPrior.run, Model.playerPrior.sprint
    local me = { x = 0, y = 0, fx = 1, fy = 0, endurance = 0.51 }
    local profile = { unarmed = true, range = 1.1, angle = 0.5 }
    local rules = Rules.with("doom", { moveStart = 0, moveTurn = 0 })
    local cast = Rollout.cast({ me = me, prof = profile, summary = { all = {} }, character = { fitness = 5 } }, rules)
    local out = Rollout.play(cast, { path = { n = 1, x = { 100 }, y = { 0 }, t = { 100 / sprint } },
        gait = "sprint", speed = sprint, then_ = run, horizon = 2 })
    -- Fitness 5, neither weight trait, no asthma, heat, or load.
    local common = 1.4 * 2.3 * 0.6 * 0.5 * 0.7 * 48
    local s = (0.51 - 0.50) / (0.000455 * common)
    T.near(out.x, s * sprint + (2 - s) * run, 1e-8, "the engine does not keep sprinting below 0.50")
    T.near(out.endurance, 0.50 - (2 - s) * 0.000052 * common, 1e-8, "the remaining time costs a jog")
end)

T.case("tired walking spends the unscaled cost once per update", function()
    local c = Rules.exertion({ exertion = { updates = 60 } })
    T.near(Rules.travel(c, "walk", 0.5, 3), 0.5 - 3 * 60 * 0.000052 / 7, 1e-8)
end)

T.case("taking control leaves a seated or resting survivor to the plan, and gets a standing one going", function()
    local Controller = require "ZedWatch/Controller"
    local cleared, gotUp = 0, 0
    local queue = ISTimedActionQueue
    ISTimedActionQueue = { clear = function() cleared = cleared + 1 end }
    local client, speed = isClient, getGameSpeed
    isClient, getGameSpeed = function() return false end, function() return 1 end
    local function engage(posture)
        local player = {
            getVehicle = function() return nil end,
            pressedMovement = function() return false end,
            isAiming = function() return false end,
            isAsleep = function() return false end,
            isSitting = function() return posture == "sitting" end,
            isResting = function() return posture == "resting" end,
            isSitOnGround = function() return posture == "sitting" end,
            isSittingOnFurniture = function() return posture == "resting" end,
            setVariable = function(_, name, value) if name == "forceGetUp" and value then gotUp = gotUp + 1 end end,
        }
        cleared, gotUp = 0, 0
        Controller.engage({ mode = "armed", fight = {}, opts = {}, motor = {} }, player, "test")
        return cleared, gotUp
    end
    for _, posture in ipairs({ "sitting", "resting" }) do
        local c, u = engage(posture)
        T.eq(c, 0, posture .. ": the game's rest action is not cleared")
        T.eq(u, 0, posture .. ": not made to get up")
    end
    local c = engage("standing")
    T.eq(c, 1, "standing: what it was doing is cleared, as before")
    ISTimedActionQueue, isClient, getGameSpeed = queue, client, speed
end)

T.case("standing, it does not sit down while a seat could not pay off before a zombie elsewhere could arrive", function()
    -- Not yet seated: seated from the start of sitting down and recovering five times what standing does, the seat must
    -- last get up 1 * 1 / (5 - 1) - sit down 2.3333 = none past sitting down; after settling 1 s and sitting down
    -- 2.3333 s it must still leave the interval 0.8 and rising 1 before anything could reach the survivor: 1 + 2.3333 +
    -- 0 + 0.8 + 1 = 5.13 s. A fast one after something else eight tiles off covers them at 2 tiles a second in 4 s: no
    -- seat. Forty tiles off, 20 s: sitting pays. (The old check looked 2.8 s ahead and would have sat with it eight tiles
    -- away.)
    local function standing(dist)
        local z = { x = 0.5 + dist, y = 0.5, z = 0, dist = dist, speed = 2, lunge = 2.7, health = 1, activity = "elsewhere",
            otherTarget = true }
        local me = { endurance = 0.6, x = 0.5, y = 0.5, z = 0, fx = 1, fy = 0 }
        local ctx = {
            view = { me = me, prof = { unarmed = true, range = 1.1, angle = 0.5 }, level = Combat.WINNABLE,
                summary = { all = { z }, engaged = {} }, character = { fitness = 5 }, rising = 1, busy = 1 },
            world = T.world(), interval = 0.8, canSit = true,
        }
        return Planner.decide(ctx), ctx
    end
    local near, ctx = standing(8)
    T.truthy(near.kind ~= "rest", "a fast one eight tiles off rules out sitting down")
    T.truthy(ctx.restNote and ctx.restNote:find("no rest", 1, true), "and the log says why")
    T.eq(standing(40).kind, "rest", "forty tiles off, the seat pays off first")
end)

T.case("seated, it gets up for a zombie coming at it and stays for one that is not", function()
    -- The player's two asks together: a zombie chasing it ten tiles off ends the seat however long it would take to
    -- arrive; one standing idle there leaves it seated.
    local chasing = { x = 10.5, y = 0.5, z = 0, dist = 10, speed = 0.6, lunge = 2.7, health = 1, activity = "chase",
        targetsMe = true, engaged = true }
    local idle = { x = 10.5, y = 0.5, z = 0, dist = 10, speed = 0.6, lunge = 2.7, health = 1, activity = "idle" }
    T.truthy(decide({ sitting = true, endurance = 0.6 }, chasing).kind ~= "rest", "a pursuer ends the seat")
    T.eq(decide({ sitting = true, endurance = 0.6 }, idle).kind, "rest", "an idle one does not")
end)

T.case("a pursuer on the stairs ends a seat, and a zombie someone else felled does not", function()
    -- Threat counts one coming up the stairs among the pursuers (summary.engaged) though it is not on this floor's list.
    local function seated(z, engaged)
        local me = { sitting = true, endurance = 0.6, x = 0.5, y = 0.5, z = 0, fx = 1, fy = 0 }
        return Planner.decide({
            view = { me = me, prof = { unarmed = true, range = 1.1, angle = 0.5 }, level = Combat.WINNABLE,
                summary = { all = z and { z } or {}, engaged = engaged or {} }, character = { fitness = 5 }, rising = 1, busy = 1 },
            world = T.world(), interval = 0.8 })
    end
    local stairs = { x = 4.5, y = 0.5, z = 1, dist = 4, speed = 0.6, lunge = 2.7, health = 1, activity = "chase", targetsMe = true }
    T.truthy(seated(nil, { stairs }).kind ~= "rest", "a pursuer on the stairs ends the seat")
    -- One down ten tiles off that another player struck (the engine's blow count says 1, Fight's own says none), after
    -- that player: the seat stays. Struck by the survivor: it gets up to finish it.
    local felled = { x = 10.5, y = 0.5, z = 0, dist = 10, speed = 0.6, lunge = 2.7, health = 1, activity = "down", down = true,
        hits = 1, otherTarget = true }
    T.eq(seated(felled).kind, "rest", "felled by someone else")
    felled.struckByMe = true
    T.truthy(seated(felled).kind ~= "rest", "felled by the survivor")
end)
