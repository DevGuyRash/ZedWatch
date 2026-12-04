-- ZedWatch tactics: carrying out the plan once in control. What to do is the planner's (Planner.decide: every option
-- played forward, Tactics.choose); how it is done in the game is here.
--   fight    the plan is a fight: close combat (Fight.step)
--   evade    the plan is a way out: along it at its gait
--   hide     zombies nearby have not noticed us but could see us: slip out of their sight
--   lurk     zombies nearby cannot see us: stay still and low
--   standby  nothing around: hold position; tidy the inventory if over-encumbered
--   window   a window is the best way out: approach, open or break, clear glass, climb
--   shelter  inside a building the pursuers have not entered: close and lock its doors from
--            inside, then wait somewhere no pursuer can see; leave if the building is breached
-- Tactics.decide is called from the controller's think step.

local Log = require "ZedWatch/Log"
local Rules = require "ZedWatch/Rules"
local Model = require "ZedWatch/Model"
local Threat = require "ZedWatch/Threat"
local Gait = require "ZedWatch/Gait"
local Planner = require "ZedWatch/Planner"
local Rollout = require "ZedWatch/Rollout"
local Route = require "ZedWatch/Route"
local Order = require "ZedWatch/Order"
local Sense = require "ZedWatch/Sense"
local Motor = require "ZedWatch/Motor"
local Fight = require "ZedWatch/Fight"
local Combat = require "ZedWatch/Combat"
local Climb = require "ZedWatch/Climb"
local Brain = require "ZedWatch/Brain"

local Tactics = {}

Tactics.PLAN_INTERVAL = 0.6
Tactics.ENTRY_INTERVAL = 2.0
Tactics.BAD_GOAL_SECONDS = 8
Tactics.STEP_GAP = 0.3   -- s from one of the game's actions to the next
Tactics.FOOT = 0.35       -- tiles from the middle of the square at a tall fence's foot: there

local function log(...) Log.line(Log.join(...)) end

function Tactics.entries(ctl, player, t, pause)
    if t - (ctl.entriesT or -1e9) >= Tactics.ENTRY_INTERVAL then
        ctl.entries = Sense.entries(player, 14, pause)
        ctl.entriesT = t
    end
    return ctl.entries
end

-- Candidates near recently failed goals are skipped so a blocked route is not retried at once.
local function avoidList(ctl, t)
    local keep = {}
    for _, g in ipairs(ctl.badGoals or {}) do
        if g.until_ > t then keep[#keep + 1] = g end
    end
    ctl.badGoals = keep
    return keep
end

-- What became of what the game offered, for the log (debugging): a rope or a window that is never taken says here why.
local function logOffers(ctl, options)
    if not (ctl.opts.debug or ctl.opts.decisionLog) then return end
    -- (And the leading fight and way out, with what the play foretold of each: why one won.)
    local fight, go
    for _, o in ipairs(options) do
        if o.kind == "fight" and not fight then fight = o end
        if o.kind == "go" and not go then go = o end
    end
    for _, o in ipairs({ fight, go }) do
        log(string.format("option: %s %s: %s%s, kills %d, cleared %s, harm %d, bitten at %s at the worst", o.kind, o.name or o.gait,
            o.safe and "safe" or "not safe", o.exit and " (a way out stays open)" or "", o.kills or 0,
            (o.cleared or math.huge) < math.huge and string.format("%.1fs", o.cleared) or "-", o.harm or 0,
            o.doom and o.doom.at and string.format("%.1fs", o.doom.at) or "never"))
    end
    for _, o in ipairs(options) do
        if o.kind == "extra" then
            log(string.format("offer: %s: %s, bitten at %s at the worst, slack %.1fs, falls %.2f", o.extra.name or "?", o.safe and "safe" or "not safe",
                o.doom.at and string.format("%.1fs", o.doom.at) or "never", math.min(o.doom.slack, 99), o.fall or 0))
        end
    end
end

-- The plan (Planner.decide): the moment as close combat sees it (Fight.view), the ground, and what the game offers
-- here (Tactics.offers), every option played forward. A whole plan in one frame is a hitch the player sees, so with a plan
-- in hand the next is made in slices, one a frame (the planner pauses between its stages; Tactics.planStep takes it
-- up again), and takes over when it is done; the first, and one asked for `now`, is made at once.
-- Returns the choice, or nil while it is being made.
function Tactics.choose(ctl, player, snap, s, t, now)
    if ctl.planning and not now then return Tactics.planStep(ctl) end
    Combat.toughness = Sense.lore().toughness
    local sliced = not now and coroutine ~= nil and (ctl.plan ~= nil or (snap.me.building and ctl.opts.closeDoors))
    -- What crossing fences may cost this survivor as it is now: a tall fence's climb fails and struggles by its strength,
    -- fitness and moodles, a vault at a jog or a sprint trips by its endurance and load (the engine's own rolls).
    local wallFail, wallStruggle = Climb.wall(Sense.climber(player), Sense.lore().easyClimbing)
    local ctx = {
        risks = { wallFail = wallFail, wallStruggle = wallStruggle,
            vault = { walk = 0, run = Gait.vaultRisk(snap.me, "run") / 100, sprint = Gait.vaultRisk(snap.me, "sprint") / 100 } },
        view = Fight.view(ctl, player, snap, s, t), world = Sense.world(player, ctl.opts.climb), pois = Tactics.entries(ctl, player, t),
        current = ctl.plan, avoid = avoidList(ctl, t), extras = Tactics.offers(ctl, player, snap, s, t),
        canSit = ctl.opts.rest and not snap.me.vehicle,
        throwables = ctl.opts.throw ~= false and Tactics.throwables(ctl, player, snap) or nil,
        interval = Tactics.PLAN_INTERVAL + Rules.engine.think,
        -- (Only gaits it will be let take: with a zombie on its feet at hand, a sprint is a jog: Gait.clear. A plan that
        -- counted on a sprint it could not have was safe on paper and caught on the way.)
        sprint = ctl.opts.allowSprint ~= false and Gait.clear("sprint", s.population or s.all) == "sprint", sprintLeast = ctl.opts.minSprintEndurance,
        -- (It is put down once it has taken its share of a frame: Tactics.planStep.)
        pause = sliced and function()
            if getTimestampMs() - ctl.planning.t0 >= ctl.planning.budget then coroutine.yield() end
        end or nil,
    }
    -- (Kept for the decision log: what the plan found of resting, Planner's restOption.)
    ctl.planCtx = ctx
    -- (A way out at arm's length is close combat's to judge: Brain.leaves.)
    ctx.leaves = function(c, speed)
        local me = ctx.view.me
        return Brain.leaves(ctx.view, c.way and Route.next(c.way, me.x, me.y) or c, speed)
    end
    ctl.lastPlanT = t
    local decide = function()
        for _, offer in ipairs(ctx.extras) do
            if offer.refuge then
                local gait = ctl.opts.allowSneak and "sneak" or "walk"
                local speed = ctl.model:playerSpeed(gait)
                local steps = setmetatable({indoors = false}, {__index = snap.me.steps or {}})
                local spot, watchers = Sense.hideSight(player, snap.zeds, speed * Rollout.HORIZON, ctx.pause, ctl.model,
                    Rules.footstepRadius(gait, steps), Rollout.HORIZON, snap.me.forget or Rules.forget())
                ctx.shelter = {view = ctx.view, world = ctx.world, watchers = watchers, spot = spot, gait = gait, speed = speed,
                    avoid = ctx.avoid, refuge = offer.refuge, pause = ctx.pause}
            end
        end
        return Planner.decide(ctx)
    end
    -- In a car, every way out of it is weighed: getting out by its own seat's door, and by each free seat's it could
    -- change to (Sense.vehicle's exits), each decided from where that leaves the survivor and as late as it then is, and
    -- the best of those decisions taken (Planner.better), with the seat it gets out by.
    local car = snap.me.vehicle
    if car and #car.exits > 1 then
        decide = function()
            local best, bestOptions
            for _, e in ipairs(car.exits) do
                ctx.view = Fight.view(ctl, player, snap, s, t, e)
                local choice, options = Planner.decide(ctx)
                choice.carExit = e
                if not best or Planner.better(choice.option, best.option) then best, bestOptions = choice, options end
            end
            return best, bestOptions
        end
    elseif car then
        local decideOne = decide
        decide = function()
            local choice, options = decideOne()
            choice.carExit = car.exits[1]
            return choice, options
        end
    end
    if not sliced then
        local t0 = getTimestampMs()
        local choice, options = decide()
        choice.why = string.format("%s, %d options, %d ms", choice.why, #options, getTimestampMs() - t0)
        logOffers(ctl, options)
        return choice
    end
    ctl.planning = { co = coroutine.create(decide), ms = 0, most = 0, slices = 0, t0 = 0, budget = 0 }
    return Tactics.planStep(ctl)
end

-- The share of a frame's own time a plan in the making may take of each frame: so a plan is ready in a few frames
-- whatever the frame rate, and costs no machine more than that share of its frames meanwhile.
Tactics.SLICE_SHARE = 0.5

-- One more slice of the plan being made. Returns the choice once it is done.
function Tactics.planStep(ctl, share)
    local p = ctl.planning
    if not p then return nil end
    local t0 = getTimestampMs()
    p.t0, p.budget = t0, math.max(2, (ctl.frameMs or 16) * (share or Tactics.SLICE_SHARE))
    -- Leave headroom for a non-interruptible engine call and the millisecond clock.
    if p.hide then p.budget = math.max(1, p.budget / 2) end
    local ok, choice, options = coroutine.resume(p.co)
    local ms = getTimestampMs() - t0
    p.ms, p.slices = p.ms + ms, p.slices + 1
    if ms > p.most then p.most = ms end
    if not ok then
        ctl.planning = nil
        log("error in the plan:", tostring(choice))
        return nil
    end
    if coroutine.status(p.co) ~= "dead" then return nil end
    ctl.planning = nil
    if p.hide then ctl.lastPlanT = Sense.now() end
    choice.why = string.format("%s, %d options, %d ms in %d slices (most %d)", choice.why, #options, p.ms, p.slices, p.most)
    if p.started then choice.why = choice.why .. string.format(", %.0f ms elapsed", (ctl.lastPlanT - p.started) * 1000) end
    logOffers(ctl, options)
    return choice
end

local HIDE_ARRIVE = 0.5 -- a goal at tile centre must be reached on that tile
local function onHideRoute(plan, me)
    if plan.way then
        local _, off = Route.near(plan.way, me.x, me.y)
        return off <= Route.THERE
    end
    local origin = plan.origin
    local dx, dy = plan.x - origin.x, plan.y - origin.y
    local length2 = dx*dx + dy*dy
    local f = length2 > 0 and ((me.x-origin.x)*dx + (me.y-origin.y)*dy) / length2 or 0
    f = math.max(0, math.min(1, f))
    return Planner.dist(origin.x + f*dx, origin.y + f*dy, me.x, me.y) <= Route.THERE
end

local function go(ctl, player, goal, t)
    ctl.goal = goal
    -- The way out, for close combat while escaping (Fight.routeGoal).
    ctl.routeGoal, ctl.routeGoalT, ctl.routeGait = goal, t, ctl.gait
    ctl.planWhy = goal.why
    -- Over a tall fence, which the path finder never leads: to its foot, and Tactics.wallStep climbs it.
    local wall = goal.way and goal.way.wall
    ctl.wall, ctl.wallT = wall, t
    if wall then
        Motor.goTo(ctl.motor, player, wall.x, wall.y, goal.z, t, Tactics.FOOT, goal.way)
    else
        Motor.goTo(ctl.motor, player, goal.x, goal.y, goal.z, t, (goal.hide or goal.precise) and HIDE_ARRIVE or nil, goal.way)
    end
    ctl.moving = true
end

local function stopMoving(ctl, player)
    if ctl.moving or ctl.motor.status == "working" then Motor.stop(ctl.motor, player) end
    ctl.moving, ctl.goal = false, nil
end

local function rest(ctl, player, me)
    stopMoving(ctl, player)
    ctl.tactic, ctl.holdGait = "rest", "walk"
    ctl.routeGoal, ctl.routeGait = nil, nil
    local f = ctl.fight
    f.waitFor, f.step = nil, nil
    if not (me.sitting or me.resting) and not Motor.actionBusy(ctl.motor, player) then
        -- A weapon search under way is finished on its feet, once, before the survivor sits: seated it is never armed
        -- (Fight.arm waits for it to stand), and in the game it sat out a long rest holding a broken handle with axes in
        -- its bag.
        -- (Until its first proof no longer holds: a zombie wandering in sight can keep a proof from holding, and the
        -- survivor would never sit.)
        local job = f.arming
        if job and not job.outcome and not job.proofFailed and not f.restArmed then
            if not f.restArmNoted then f.restArmNoted = true; log("rest: the weapon search first, then sitting") end
            return
        end
        f.restArmed = true
        Motor.sit(ctl.motor, player)
    end
end

-- Why the last plan did or did not have the survivor sit down to rest (Planner's restOption), in the decision log each
-- time that changes, wherever the plan is taken up: a rest refused is a choice too.
function Tactics.noteRest(ctl)
    local note = ctl.planCtx and ctl.planCtx.restNote
    if (ctl.opts.debug or ctl.opts.decisionLog) and note ~= ctl.restNoted then
        ctl.restNoted = note
        if note then log(note) end
    end
end

local function needsReplan(ctl, t)
    local status = ctl.motor.status
    if status == "failed" and ctl.goal then
        ctl.badGoals = ctl.badGoals or {}
        table.insert(ctl.badGoals, { x = ctl.goal.x, y = ctl.goal.y, until_ = t + Tactics.BAD_GOAL_SECONDS, failed = true })
    end
    return t - (ctl.lastPlanT or -1e9) >= Tactics.PLAN_INTERVAL or (status == "failed" and ctl.goal ~= nil)
end

-- Window escape -----------------------------------------------------------------------------

-- Earliest time any non-downed zombie could reach (x, y).
-- (`heard`: a sound the survivor makes on its way, { radius, x, y, z, room, at }: one that hears it comes from then,
-- noticed or not: Rules.hears.)
local function heardBy(heard, z, delay)
    if heard and delay > heard.at and Rules.hears(heard.radius, heard.x, heard.y, heard.z, heard.room, z) then return heard.at end
    return delay
end

local function arrival(s, x, y, heard)
    local best = 1e9
    for _, z in ipairs(s.population or s.all) do
        if not z.down then
            local delay = heardBy(heard, z, z.engaged and 0 or Threat.NOTICE)
            local tz = delay + math.max(0, Planner.dist(z.x, z.y, x, y) - Model.REACH) / math.max(z.speed, 0.05)
            -- (Into the room the survivor is shut in, no sooner than it gives: Threat's shutFor.)
            if z.shutOut and s.shut and s.shut.inside(x, y) then tz = math.max(tz, s.shutFor) end
            if tz < best then best = tz end
        end
    end
    return best
end

-- How long (s) each step through `window` takes the survivor: the game's own actions (Motor.seconds) and the
-- animations it plays after them (GameFacts.windows).
function Tactics.windowTimes(player, window)
    local W, gap = Rules.facts.windows, Tactics.STEP_GAP
    return {
        open = Motor.seconds(ISOpenCloseWindow:new(player, window)) + W.open + gap,
        smash = Motor.seconds(ISSmashWindow:new(player, window)) + W.smash + gap,
        glass = Motor.seconds(ISRemoveBrokenGlass:new(player, window)) + gap,
        climb = Motor.seconds(ISClimbThroughWindow:new(player, window, 0)) + W.climb + gap,
    }
end

-- What breaking `window` is heard by (IsoWindow.WeaponHit: a sound of `radius` at it) and how soon after the smash
-- starts: where this client plays it, as its animation strikes the pane (GameFacts.windows.smashHit); in multiplayer, as
-- the server finishes the action (ISSmashWindow:complete). The sooner of the two.
function Tactics.smashSound(player, window)
    local W = Rules.facts.windows
    return { radius = Rules.windowSound, at = math.min(W.smashHit, Motor.seconds(ISSmashWindow:new(player, window))) }
end

-- Steps needed to get through `window`, given how much time we have.
local function windowSteps(player, window, budget, emergencyOk)
    local T = Tactics.windowTimes(player, window)
    local steps, time = {}, 0
    if window:isBarricaded() then return nil end
    -- isSmashed() and isDestroyed() read the same engine flag: a broken pane.
    if window:isSmashed() then
        if not window:isGlassRemoved() then
            if budget >= time + T.glass + T.climb then
                steps[#steps + 1] = "glass"; time = time + T.glass
            elseif not emergencyOk then
                return nil
            end
        end
    elseif window:IsOpen() then
        -- nothing to do before climbing
    elseif not window:isLocked() and not window:isPermaLocked() then
        steps[#steps + 1] = "open"; time = time + T.open
    else
        steps[#steps + 1] = "smash"; time = time + T.smash
        if budget >= time + T.glass + T.climb then
            steps[#steps + 1] = "glass"; time = time + T.glass
        elseif not emergencyOk then
            return nil
        end
    end
    steps[#steps + 1] = "climb"; time = time + T.climb
    return steps, time
end

-- First arrival of any zombie on floor `z` at (x, y), from the raw snapshot (other floors
-- are not in the threat summary).
local function arrivalOnFloor(snap, model, x, y, z, heard)
    local best = 1e9
    for _, zed in ipairs(snap.allZeds or snap.zeds) do
        if zed.z == z and not zed.down then
            local delay = heardBy(heard, zed, (zed.hunting or zed.targetsMe or zed.pathToMe or zed.hears) and 0 or Threat.NOTICE)
            local tz = delay + math.max(0, Planner.dist(zed.x, zed.y, x, y) - Model.REACH) / model:zombieSpeed(zed.class, zed.walk)
            if tz < best then best = tz end
        end
    end
    return best
end

-- The middle of the square on the far side of window `w` from (x, y): a window lies on the north or west edge of its own
-- square. Worked out, not looked up: above the ground the square of open air beyond a window may not exist at all, and
-- so a window the building's entries pair with no outside square (Sense.entries) is found from the object itself.
local function otherSide(w, x, y)
    local sq = w:getSquare()
    local wx, wy = sq:getX(), sq:getY()
    local bx, by = wx, wy - 1
    if not w:getNorth() then bx, by = wx - 1, wy end
    if math.floor(x) == wx and math.floor(y) == wy then return bx + 0.5, by + 0.5 end
    return wx + 0.5, wy + 0.5
end

-- The floor (z) one falls to from (x, y) on floor `z`: the first solid one below, as the engine finds it.
local function groundBelow(x, y, z)
    local cell = getCell()
    local bottom = z - 1
    while bottom > 0 do
        local below = cell:getGridSquare(math.floor(x), math.floor(y), bottom)
        if not below or below:TreatAsSolidFloor() then break end
        bottom = bottom - 1
    end
    return math.max(0, bottom)
end

-- The windows here as options for the planner: gone to, worked at standing still for as long as their steps take, and
-- on the far side then whatever could be there by then. From an upper floor a window whose far side has no floor is a
-- drop to the floor below (FallingConstants): what the landing does is counted (Rules.fall, for this survivor as it is
-- now: Sense.faller), one that could kill it at the worst is no way at all, and on landing what could be at the foot by
-- then is what counts, with those on this floor after it through the window in their own time.
local function windowOffers(ctl, player, snap, s, t, out)
    local me = snap.me
    local mySpeed = ctl.model:playerSpeed("run")
    -- (The building's entries, and on an upper floor its windows over open air too.)
    local list, seen = {}, {}
    for _, e in ipairs(Tactics.entries(ctl, player, t)) do
        if e.kind == "window" then list[#list + 1] = e; seen[e.obj] = true end
    end
    if me.z > 0 and me.indoors then
        for _, e in ipairs(Tactics.upperWindows(player, me, 6)) do
            if not seen[e.obj] then
                local ox, oy = otherSide(e.obj, e.x, e.y)
                list[#list + 1] = { kind = "window", obj = e.obj, x = e.x, y = e.y, outX = ox, outY = oy }
                seen[e.obj] = true
            end
        end
    end
    for _, e in ipairs(list) do
        if (ctl.badWindows[e.obj] or -1) < t then
            local nearX, nearY, farX, farY = e.outX, e.outY, e.x, e.y
            if me.indoors then nearX, nearY, farX, farY = e.x, e.y, e.outX, e.outY end
            -- (Shut in a room, a window beyond its doors is got to only through what is behind them.)
            if me.shut and not me.shut.inside(nearX, nearY) then nearX = nil end
            local walk = nearX and Planner.dist(me.x, me.y, nearX, nearY) / mySpeed
            local steps, time
            if nearX then steps, time = windowSteps(player, e.obj, arrival(s, nearX, nearY) - walk, ctl.opts.glassEmergency) end
            if steps then
                -- (A pane broken is heard: what hears it comes from then, on this floor and the one below.)
                local sound = steps[1] == "smash" and Tactics.smashSound(player, e.obj) or nil
                -- (Heard from the window's own square and its room, as IsoWindow.WeaponHit makes it.)
                local wsq = sound and e.obj:getSquare()
                local heard = wsq and { radius = sound.radius, x = wsq:getX() + 0.5, y = wsq:getY() + 0.5, z = me.z,
                    room = wsq:getRoom() or false, at = Planner.dist(me.x, me.y, nearX, nearY) / mySpeed + sound.at } or nil
                local x = { name = "window (" .. table.concat(steps, ",") .. ")", kind = "window", x = nearX, y = nearY, z = me.z,
                    window = { entry = e, steps = steps, near = { x = nearX, y = nearY }, far = { x = farX, y = farY } },
                    act = { seconds = time, landing = arrival(s, farX, farY, heard), sound = sound } }
                local far = me.z > 0 and Sense.squareAt(farX, farY, me.z)
                if me.z > 0 and not (far and far:TreatAsSolidFloor()) then
                    local bottom = groundBelow(farX, farY, me.z)
                    local floors = me.z - bottom
                    local faller = Sense.faller(player, Sense.squareAt(farX, farY, bottom))
                    local worst, kills, knees = Rules.fall(floors, faller, Rules.doom)
                    local health = player:getBodyDamage():getOverallBodyHealth()
                    x.name = string.format("%s, down %d floor(s)", x.name, floors)
                    x.deadly = kills or worst >= health
                    x.hurt = (Rules.fall(floors, faller, Rules.normal))
                    -- (Down on its knees after more than a light landing, as long as a fall keeps it down.)
                    if knees then x.act.seconds = x.act.seconds + Rules.doom.fallTime end
                    -- Out of this floor's reach, until one of them is through the window after it.
                    local follow = arrival(s, nearX, nearY, heard) + math.max(0, Rules.climbing({ kind = "window" }, 0, Rules.doom).over)
                    local ground = arrivalOnFloor(snap, ctl.model, farX, farY, bottom, heard)
                    x.act.away, x.act.holds, x.act.landing = true, follow, math.min(ground, follow)
                end
                out[#out + 1] = x
            end
        end
    end
end

local function takeWindow(ctl, player, snap, x, t)
    ctl.window = { plan = x.window, stage = "approach", started = t, wasIndoors = snap.me.indoors }
    ctl.tactic = "window"
    Motor.goTo(ctl.motor, player, x.x, x.y, snap.me.z, t)
    ctl.moving = true
    log("window escape:", table.concat(x.window.steps, ","))
end

local function queueWindowSteps(ctl, player, plan)
    local window = plan.entry.obj
    local last
    for _, step in ipairs(plan.steps) do
        local action
        if step == "open" then action = ISOpenCloseWindow:new(player, window)
        elseif step == "smash" then action = ISSmashWindow:new(player, window)
        elseif step == "glass" then action = ISRemoveBrokenGlass:new(player, window)
        elseif step == "climb" then action = ISClimbThroughWindow:new(player, window, 0)
        end
        action.zedwatch = true
        ISTimedActionQueue.add(action)
        last = action
    end
    ctl.motor.action = { action = last, label = "window" }
end

-- Advance a window escape. Returns true while the window plan owns the turn.
local function giveUpWindow(ctl, t, why)
    local w = ctl.window
    if w then ctl.badWindows[w.plan.entry.obj] = t + 15 end
    ctl.window = nil
    log("window escape abandoned:", why)
end

function Tactics.windowStep(ctl, player, snap, s, t)
    local w = ctl.window
    if not w then return false end
    local me = snap.me
    if w.stage == "approach" then
        local status = ctl.motor.status
        if status == "failed" or t - w.started > 8 then giveUpWindow(ctl, t, "no way to the window"); return false end
        -- Abort if a zombie will reach the window side before us after all.
        if arrival(s, w.plan.near.x, w.plan.near.y) < 0.5 then giveUpWindow(ctl, t, "cut off"); return false end
        if Planner.dist(me.x, me.y, w.plan.near.x, w.plan.near.y) < 1.3 or status == "arrived" then
            Motor.stop(ctl.motor, player)
            ctl.moving = false
            queueWindowSteps(ctl, player, w.plan)
            w.stage, w.acted = "acting", t
        elseif status ~= "working" then
            Motor.goTo(ctl.motor, player, w.plan.near.x, w.plan.near.y, me.z, t)
            ctl.moving = true
        end
        return true
    end
    if w.stage == "acting" then
        -- A zombie at arm's length while we stand at the window: give up, fight or run.
        if not me.indoors == not w.wasIndoors and s.nearest < 1.2 then
            Motor.cancelAction(ctl.motor, player)
            giveUpWindow(ctl, t, "a zombie reached us at the window")
            return false
        end
        if Motor.actionBusy(ctl.motor, player) and t - w.acted < 12 then return true end
        Motor.cancelAction(ctl.motor, player)
        -- Success means we ended up on the other side of the wall.
        if me.indoors ~= w.wasIndoors then
            ctl.window = nil
            log("window escape done")
        else
            giveUpWindow(ctl, t, "could not get through")
        end
        return false
    end
    return false
end

-- Ropes and ladders -------------------------------------------------------------------------

Tactics.CLIMB_INTERVAL = 2.0

function Tactics.climbs(ctl, player, t)
    if t - (ctl.climbsT or -1e9) >= Tactics.CLIMB_INTERVAL then
        ctl.climbOptions = Sense.climbs(player, 10)
        ctl.climbsT = t
    end
    return ctl.climbOptions or {}
end

-- The ropes and ladders here as options for the planner (zombies climb neither): gone to; going up, out of reach once
-- the first moments at the foot are over; going down, away from this floor once past the sill; and at the far end
-- then whatever could be there by then. Each with its chance to end in a fall (a ladder has none).
local function climbOffers(ctl, player, snap, s, t, out)
    local climber = Sense.climber(player)
    for _, opt in ipairs(Tactics.climbs(ctl, player, t)) do
        local key = opt.x .. "," .. opt.y .. "," .. opt.z
        -- Never climb back down out of a refuge while nothing is up here with us: those below are still after the
        -- survivor, but they cannot follow, and going down is going back to them (run p6: up the ladder and down again).
        local here = 0
        for _, z in ipairs(s.engaged) do
            if not z.otherFloor then here = here + 1 end
        end
        local leavesRefuge = opt.down and (ctl.refuge or ctl.climbedUpT and t - ctl.climbedUpT < 3) and here == 0
        -- (Shut in a room, a climb beyond its doors is got to only through what is behind them.)
        local beyond = snap.me.shut and not snap.me.shut.inside(opt.x, opt.y)
        if (ctl.badClimbs[key] or -1) < t and not leavesRefuge and not beyond then
            local up = not opt.down
            local seconds = Climb.seconds(climber, opt.floors or 1, up)
            if opt.window then opt.exposed = Rules.facts.windows.climb + Tactics.STEP_GAP end
            local exposed = up and Climb.exposedSeconds(climber) or (opt.exposed or 0)
            -- Zombies waiting at the far end, on the floor the climb ends on (up or down).
            local landing = arrivalOnFloor(snap, ctl.model, opt.bottomX or opt.x, opt.bottomY or opt.y, opt.toZ)
            local fall = opt.kind == "ladder" and 0 or Climb.fallRisk(climber, opt.floors or 1, up)
            -- (A fall off a rope is a landing from as high as it goes: what that usually costs, by its chance.)
            local hurt = fall > 0 and fall * Rules.fall(opt.floors or 1, Sense.faller(player, nil), Rules.normal) or 0
            out[#out + 1] = { name = string.format("%s %s, %d floor(s)", opt.kind, up and "up" or "down", opt.floors or 1), kind = "climb",
                x = opt.x, y = opt.y, z = opt.z, climb = opt, key = key, fall = fall, hurt = hurt,
                act = { seconds = exposed, away = true, landing = landing < 1e9 and landing - (seconds - exposed) or nil } }
        end
    end
end

local function takeClimb(ctl, player, snap, x, t)
    ctl.climb = { opt = x.climb, stage = "approach", started = t, z = snap.me.z, key = x.key }
    ctl.tactic = "climb"
    ctl.gait = "run"
    Motor.goTo(ctl.motor, player, x.x, x.y, x.z, t, 0.35)
    ctl.moving = true
    log(x.name, "escape")
end

local function giveUpClimb(ctl, t, why)
    if ctl.climb then ctl.badClimbs[ctl.climb.key] = t + 20 end
    ctl.climb = nil
    log("climb abandoned:", why)
end

-- Advance a climb. Returns true while the climb owns the turn.
function Tactics.climbStep(ctl, player, snap, s, t)
    local c = ctl.climb
    if not c then return false end
    local me = snap.me
    if me.z ~= c.z then
        ctl.climb = nil
        ctl.climbsT, ctl.entriesT = -1e9, -1e9
        -- Up a rope or ladder is a refuge: zombies below cannot follow that way.
        if me.z > c.z then ctl.refuge, ctl.climbedUpT = { z = me.z }, t else ctl.refuge = nil end
        log("climbed to floor " .. me.z)
        return false
    end
    if c.stage == "approach" then
        local gap = Planner.dist(me.x, me.y, c.opt.x, c.opt.y)
        if (ctl.motor.status == "failed" and gap >= 4.5) or t - c.started > 8 then
            giveUpClimb(ctl, t, string.format("no way to it (motor %s, %.1f tiles, %.1fs)", tostring(ctl.motor.status),
                Planner.dist(me.x, me.y, c.opt.x, c.opt.y), t - c.started))
            return false
        end
        if arrival(s, c.opt.x, c.opt.y) < 0.4 then giveUpClimb(ctl, t, "cut off"); return false end
        -- The last few steps go through vanilla's own walk-to (as the context menu does): it
        -- gets onto squares that steering against an object's collision cannot.
        local target = getCell():getGridSquare(math.floor(c.opt.x), math.floor(c.opt.y), c.opt.z)
        local onIt = target ~= nil and player:getCurrentSquare() == target
        -- A clear straight line is steered (the path finder can fail toward a window's square,
        -- and a failed vanilla walk empties the queue, climb included).
        local steerable = target and not onIt and gap < 2.5 and Motor.lineClear(me.x, me.y, c.opt.x, c.opt.y, me.z)
        if steerable then
            if ctl.motor.status ~= "working" or ctl.motor.mode ~= "steer" then
                Motor.goTo(ctl.motor, player, c.opt.x, c.opt.y, c.opt.z, t, 0.3)
            end
            ctl.moving = true
        elseif target and (onIt or gap < 4.5) then
            Motor.stop(ctl.motor, player)
            ctl.moving = false
            ctl.fight.waitFor = nil
            if not onIt then
                local walk = ISWalkToTimedAction:new(player, target)
                walk.zedwatch = true
                ISTimedActionQueue.add(walk)
            end
            local action
            if c.opt.kind == "rope" and c.opt.window then
                action = ISClimbThroughWindow:new(player, c.opt.window, 0)
            elseif c.opt.kind == "rope" then
                action = ISClimbSheetRopeAction:new(player, c.opt.down)
            else
                action = ISClimbLadderAction:new(player, c.opt.down, c.opt.ladder)
            end
            Motor.queue(ctl.motor, player, action, "climb")
            c.stage, c.acted = "acting", t
        elseif ctl.motor.status ~= "working" then
            Motor.goTo(ctl.motor, player, c.opt.x, c.opt.y, c.opt.z, t, 0.35)
            ctl.moving = true
        end
        return true
    end
    -- Acting: the engine's climb state runs until we reach the other floor. Still on the
    -- ground with a zombie at arm's length: the climb came too late; fight or run instead.
    if not player:isClimbing() and s.nearest < 1.1 and t - c.acted > 0.3 then
        Motor.cancelAction(ctl.motor, player)
        giveUpClimb(ctl, t, "a zombie reached us before the climb began")
        return false
    end
    if player:isClimbing() or Motor.actionBusy(ctl.motor, player) then
        if t - c.acted < 30 then return true end
    end
    -- Not climbing yet: queue it once more (an interrupted action leaves nothing queued).
    if t - c.acted > 1.5 and not c.retried then
        c.retried, c.stage = true, "approach"
        return true
    end
    if t - c.acted > 1.5 then giveUpClimb(ctl, t, "the climb did not start or failed") end
    return ctl.climb ~= nil
end

-- Windows of our building on our floor, with the square to stand on inside. Building
-- entries pair each window with the square outside it, which on an upper floor is open air
-- and often does not exist, so upper windows are found from the window objects themselves.
function Tactics.upperWindows(player, me, radius)
    local out, seen = {}, {}
    local cell = getCell()
    local px, py = math.floor(me.x), math.floor(me.y)
    for dy = -radius, radius do
        for dx = -radius, radius do
            local sq = cell:getGridSquare(px + dx, py + dy, me.z)
            if sq then
                local objects = sq:getObjects()
                for i = 0, objects:size() - 1 do
                    local w = objects:get(i)
                    if instanceof(w, "IsoWindow") and not seen[w] then
                        seen[w] = true
                        -- Where the game itself would stand the survivor to use it (as its context menu does): a bed
                        -- or shelves under a window are stood on, not in the way.
                        local inside = AdjacentFreeTileFinder.FindWindowOrDoor(sq, w, player)
                        -- (From either side of its own edge only: the finder may give a square diagonal to it, from which
                        -- no way lies straight through it.)
                        local across = inside and (inside == sq or (w:getNorth() and inside:getX() == sq:getX() and inside:getY() == sq:getY() - 1)
                            or (not w:getNorth() and inside:getY() == sq:getY() and inside:getX() == sq:getX() - 1))
                        if across and inside:getZ() == me.z and inside:getBuilding() == me.building then
                            out[#out + 1] = { kind = "window", obj = w, x = inside:getX() + 0.5, y = inside:getY() + 0.5, z = me.z }
                        end
                    end
                end
            end
        end
    end
    return out
end

-- Tying a rope of its own to a window and going down it, the game's own way (ISAddSheetRope, then out through the
-- window and down the rope): from an upper floor, at a window of its building (in the room it is shut in, if it is)
-- that a rope can go on (open, broken, or one it can open; somewhere to tie it, or a hammer and nails), with rope
-- enough. An option for the planner, played as a climb is: gone to, then the window opened if it is shut, the rope and
-- the nails moved into the main inventory, the rope tied and the climb out (the game's own actions, timed:
-- Motor.seconds), then down out of this floor's reach; at the foot whatever could be there by then. The rope's chance
-- to drop the survivor (Climb.fallRisk) counts against it, with what that landing costs (Rules.fall).
local function tieOffers(ctl, player, snap, s, t, out)
    local me = snap.me
    if me.z < 1 then return end
    local inv = player:getInventory()
    local sheets, ropes = inv:getCountTypeRecurse("Base.SheetRope"), inv:getCountTypeRecurse("Base.Rope")
    if math.max(sheets, ropes) < 1 then return end
    local hammer = inv:getFirstTagEvalRecurse(ItemTag.HAMMER, function(i) return not i:isBroken() end)
    local nails = inv:getFirstTypeRecurse("Nails")
    local climber = Sense.climber(player)
    local cell = getCell()
    local function moving(item)
        if not item or item:getContainer() == inv then return 0 end
        return Motor.seconds(ISInventoryTransferAction:new(player, item, item:getContainer(), inv)) + Tactics.STEP_GAP
    end
    for _, e in ipairs(Tactics.upperWindows(player, me, 6)) do
        local w = e.obj
        local key = string.format("tie %d,%d,%d", math.floor(e.x), math.floor(e.y), me.z)
        local usable = not w:isBarricaded() and not w:haveSheetRope()
            and (w:IsOpen() or w:isSmashed() or (ctl.opts.windows and not w:isLocked() and not w:isPermaLocked()))
        local need = usable and IsoWindow.countAddSheetRope(w:getSquare(), w:getNorth()) or 0
        local tied = w:getSprite():getProperties():has("TieSheetRope")
        if usable and need > 0 and need <= math.max(sheets, ropes) and (tied or (hammer and nails))
            and (ctl.badClimbs[key] or -1) < t and not (me.shut and not me.shut.inside(e.x, e.y)) then
            local useSheets = sheets >= need
            local seconds = 0
            local some = inv:getSomeTypeRecurse(useSheets and "SheetRope" or "Rope", need)
            for i = 0, some:size() - 1 do seconds = seconds + moving(some:get(i)) end
            if not tied then seconds = seconds + moving(hammer) + moving(nails) end
            if not w:IsOpen() and not w:isSmashed() then
                seconds = seconds + Motor.seconds(ISOpenCloseWindow:new(player, w)) + Rules.facts.windows.open + Tactics.STEP_GAP
            end
            seconds = seconds + Motor.seconds(ISAddSheetRope:new(player, w, useSheets)) + Tactics.STEP_GAP
            -- Outside the window, and the floor below it the rope goes down to.
            do
                local ox, oy = otherSide(w, e.x, e.y)
                local bottom = groundBelow(ox, oy, me.z)
                local floors = math.max(1, me.z - bottom)
                local exposed = Rules.facts.windows.climb + Tactics.STEP_GAP
                local down = Climb.seconds(climber, floors, false)
                local landing = arrivalOnFloor(snap, ctl.model, ox, oy, bottom)
                local fall = Climb.fallRisk(climber, floors, false)
                out[#out + 1] = { name = string.format("tie a rope, down %d floor(s)", floors), kind = "tie", x = e.x, y = e.y, z = me.z,
                    tie = e, key = key, fall = fall, hurt = fall * Rules.fall(floors, Sense.faller(player, cell:getGridSquare(math.floor(ox), math.floor(oy), bottom)), Rules.normal),
                    act = { seconds = seconds + exposed, away = true, landing = landing < 1e9 and landing - down or nil } }
            end
        end
    end
end

local function takeTie(ctl, player, snap, x, t)
    ctl.tie = { entry = x.tie, started = t, key = x.key }
    ctl.tactic = "climb"
    ctl.gait = "run"
    Motor.goTo(ctl.motor, player, x.x, x.y, snap.me.z, t, 0.6)
    ctl.moving = true
    log(x.name)
end

function Tactics.tieStep(ctl, player, snap, s, t)
    local tie = ctl.tie
    if not tie then return false end
    local me = snap.me
    if t - tie.started > 12 or s.nearest < 1.2 then
        ctl.tie = nil
        Motor.cancelAction(ctl.motor, player)
        if tie.key then ctl.badClimbs[tie.key] = t + 20 end
        log("rope tying abandoned")
        return false
    end
    local w = tie.entry.obj
    if w.haveSheetRope and w:haveSheetRope() then
        -- (Tied: the rope is there for the next plan to take.)
        ctl.tie = nil
        ctl.climbsT, ctl.lastPlanT = -1e9, -1e9
        return false
    end
    if Motor.actionBusy(ctl.motor, player) then return true end
    if Planner.dist(me.x, me.y, tie.entry.x, tie.entry.y) < 1.0 and not tie.queued then
        Motor.stop(ctl.motor, player)
        ctl.moving = false
        local inv = player:getInventory()
        local need = IsoWindow.countAddSheetRope(w:getSquare(), w:getNorth())
        local useSheets = inv:getCountTypeRecurse("Base.SheetRope") >= need
        -- Rope, hammer and nails must be in the main inventory (vanilla moves them there too).
        local carried = {}
        local ropes = inv:getSomeTypeRecurse(useSheets and "SheetRope" or "Rope", need)
        for i = 0, ropes:size() - 1 do carried[#carried + 1] = ropes:get(i) end
        if not w:getSprite():getProperties():has("TieSheetRope") then
            carried[#carried + 1] = inv:getFirstTagEvalRecurse(ItemTag.HAMMER, function(i) return not i:isBroken() end)
            carried[#carried + 1] = inv:getFirstTypeRecurse("Nails")
        end
        for _, item in pairs(carried) do
            if item and item:getContainer() ~= inv then
                local move = ISInventoryTransferAction:new(player, item, item:getContainer(), inv)
                move.zedwatch = true
                ISTimedActionQueue.add(move)
            end
        end
        if not w:IsOpen() and not w:isSmashed() then
            local open = ISOpenCloseWindow:new(player, w)
            open.zedwatch = true
            ISTimedActionQueue.add(open)
        end
        Motor.queue(ctl.motor, player, ISAddSheetRope:new(player, w, useSheets), "tie")
        tie.queued = true
    elseif ctl.motor.status ~= "working" and not tie.queued then
        Motor.goTo(ctl.motor, player, tie.entry.x, tie.entry.y, me.z, t, 0.6)
        ctl.moving = true
    end
    return true
end

-- Throwing ---------------------------------------------------------------------------------

-- What the survivor carries to throw (Sense.throwables), with what getting each into the hands takes (Motor.fetchSeconds:
-- none for one in them), getting the weapon back after (the same of the one in the hands now, from the inventory it
-- goes to: as long as getting the thrown one took from there), and how fast a zombie burns (read live).
function Tactics.throwables(ctl, player, snap)
    local list = Sense.throwables(player)
    local held = player:getPrimaryHandItem()
    for _, tw in ipairs(list) do
        tw.fetch = tw.item == held and 0 or Motor.fetchSeconds(player, tw.item)
        tw.back = (held and held ~= tw.item and Sense.usable(held)) and Motor.fetchSeconds(player, tw.item) or 0
        tw.burn = snap.fireKillRate
    end
    return list
end

-- A throw (the planner's): the throwable into the hands, the game's own way (Motor.equip), then thrown as the attack
-- button throws it, at the square the plan aims at (ZedWatch_Main sets it as it leaves the hand: OnWeaponSwingHitPoint),
-- and the weapon back in the hands after.
local function takeThrow(ctl, player, snap, plan, t)
    local th = plan.throw
    local held = player:getPrimaryHandItem()
    ctl.throw = { plan = th, started = t, stage = "equip", held = held ~= th.item and held or nil }
    stopMoving(ctl, player)
    if held ~= th.item and not Motor.equip(ctl.motor, player, th.item, false) then
        ctl.throw = nil
        log("throw abandoned: it could not be got into the hands")
        return
    end
    -- (A throw under way only once it is being got into the hands: one abandoned before is no throw.)
    ctl.tactic = "throw"
    log(string.format("throwing %s at %d,%d (%s)", tostring(th.name), th.x, th.y, plan.why or ""))
end

Tactics.THROW_PATIENCE = 2   -- s beyond the throw's own time and the fetch that a throw is waited for

function Tactics.throwStep(ctl, player, snap, s, t)
    local th = ctl.throw
    if not th then return false end
    local item = th.plan.item
    if th.stage == "equip" then
        if Motor.actionBusy(ctl.motor, player) then
            if t - th.started > Motor.fetchSeconds(player, item) + Tactics.THROW_PATIENCE then
                Motor.cancelAction(ctl.motor, player)
                ctl.throw = nil
                log("throw abandoned: getting it took too long")
                return false
            end
            return true
        end
        if player:getPrimaryHandItem() ~= item then
            ctl.throw = nil
            log("throw abandoned: it is not in the hands")
            return false
        end
        ctl.throwAt = { x = th.plan.x, y = th.plan.y, z = th.plan.z, item = item }
        player:faceLocation(th.plan.x + 0.5, th.plan.y + 0.5)
        -- (Its own swing, not the player's: ZedWatch_Main's OnWeaponSwing tells them apart by this.)
        ctl.fight.lastStrikeT = Sense.now()
        player:setDoShove(false)
        player:DoAttack(0)
        th.stage, th.thrown = "throwing", t
        return true
    end
    -- Thrown once it has left the hands; then the weapon back.
    if player:getPrimaryHandItem() == item and t - th.thrown < Rules.engine.throwTime + Tactics.THROW_PATIENCE then return true end
    ctl.throwAt = nil
    ctl.throw = nil
    if player:getPrimaryHandItem() == item then
        log("throw abandoned: it was never thrown")
        return false
    end
    log("thrown")
    if th.held and th.held:getContainer() == player:getInventory() and Sense.usable(th.held) then
        Motor.equip(ctl.motor, player, th.held, false)
        ctl.tactic = "arm"
    end
    return false
end

-- Shelter ----------------------------------------------------------------------------------

local function breached(s)
    for _, z in ipairs(s.engaged) do
        if z.inside then return true end
    end
    return false
end

-- Doors of our building that are open or unlocked, with whether we can reach each before
-- the first zombie reaches its outside.
local function doorWork(ctl, player, snap, s, t)
    local me = snap.me
    local runSpeed = ctl.model:playerSpeed("run")
    local work = {}
    if not ctl.opts.closeDoors then return work end
    for _, e in ipairs(Tactics.entries(ctl, player, t)) do
        if e.kind == "door" and e.building == me.building and (ctl.badDoors[e.obj] or -1) < t then
            local door = e.obj
            local open = door:isOpen()
            local unlocked = not open and not door:isLockedByKey() and not door:isLocked()
            if open or (unlocked and ctl.opts.closeDoors) then
                local mine = Planner.dist(me.x, me.y, e.x, e.y) / runSpeed + 0.8
                local theirs = arrival(s, e.outX, e.outY)
                work[#work + 1] = { entry = e, open = open, mine = mine, theirs = theirs, reachable = mine + 1.0 < theirs }
            end
        end
    end
    Order.sort(work, function(a, b) return a.theirs < b.theirs end)
    return work
end

-- Once the doors are secured the offer is the interior itself. The planner plays the
-- approach and the wait behind its weakest entry for each candidate hiding place.
local function shelterOffers(ctl, player, snap, s, t, out)
    local me = snap.me
    -- Shut in a room (Sense.shutIn) with nothing after the survivor in it: staying is the option, for as long as the room
    -- holds against all those outside it (Rules.shutHolds). (Nothing to carry out, so a rope being tied there is tied on:
    -- played as hiding, moving about the room broke off a tie half done and the room gave, the lab's trapped-upstairs-rope.)
    if me.shut then
        local k = 0
        for _, z in ipairs(s.engaged) do
            if not z.shutOut then return end
            if not z.down then k = k + 1 end
        end
        out[#out + 1] = { name = "stay behind shut doors", kind = "shelter", x = me.x, y = me.y, z = me.z,
            act = { seconds = 0, away = true, holds = Rules.shutHolds(me.shut, k, Rules.doom) } }
        return
    end
    if not me.building then return end
    local refuge
    do
        if breached(s) then return end
        local work = doorWork(ctl, player, snap, s, t)
        -- (The first open door the survivor reaches before they do, whichever is first for them.)
        local door
        for _, w in ipairs(work) do
            if w.reachable then door = w; break end
        end
        local memo = ctl.refugeEntries
        if not memo or memo.building ~= me.building or memo.z ~= me.z or t - memo.t >= Tactics.ENTRY_INTERVAL then
            local entries, missing, openings = Sense.buildingEntries(player, me.building, me.z)
            memo = { building = me.building, z = me.z, t = t, entries = entries, missing = missing, openings = openings }
            ctl.refugeEntries = memo
        end
        refuge = Sense.buildingShelter(me, memo.entries, memo.missing, memo.openings)
        if door then
            local k = 0
            for _, z in ipairs(s.population or s.all) do
                if z.engaged or z.hunting or z.targetsMe then k = k + 1 end
            end
            out[#out + 1] = { name = "secure the door", kind = "shelter", door = door.entry,
                x = door.entry.x, y = door.entry.y, z = me.z,
                -- (Where a way in has nothing to shut, shutting this door leaves the survivor no more out of reach.)
                act = {seconds = Tactics.STEP_GAP, away = #work == 1 and not refuge.leaky,
                    holds = not refuge.leaky and Rules.shutHolds(refuge, k, Rules.doom) or nil} }
            return
        end
        if refuge.open then return end
    end
    out[#out + 1] = { name = "hide inside", kind = "shelter", refuge = refuge, building = me.building, z = me.z }
end

-- What the game offers here, as options for the planner (Planner.decide's extras).
function Tactics.offers(ctl, player, snap, s, t)
    local out = {}
    -- In a car, staying in it is what it offers (Threat's carFor: Rules.carHolds); every other option is played from
    -- where getting out leaves the survivor, once it is out (Fight.view).
    local car = snap.me.vehicle
    if car then
        out[1] = { name = "stay in the car", kind = "shelter", x = car.exitX or snap.me.x, y = car.exitY or snap.me.y,
            z = snap.me.z, act = { seconds = 0, away = true, stays = true, holds = s.carFor or math.huge } }
        return out
    end
    if ctl.opts.climb then
        climbOffers(ctl, player, snap, s, t, out)
        tieOffers(ctl, player, snap, s, t, out)
    end
    if ctl.opts.windows then windowOffers(ctl, player, snap, s, t, out) end
    if ctl.opts.closeDoors then shelterOffers(ctl, player, snap, s, t, out) end
    return out
end

function Tactics.shelter(ctl, player, snap, s, t, plan)
    ctl.tactic = "shelter"
    local me, offer = snap.me, plan.extra
    -- Behind a shut room's doors there is nothing to do but stay: the plan stands until the next.
    if not offer.door and not offer.refuge then
        if ctl.moving then stopMoving(ctl, player) end
        ctl.holdGait = ctl.opts.allowSneak and "sneak" or "walk"
        return
    end
    if offer.door then
        ctl.gait = plan.gait
        local e = offer.door
        if Planner.dist(me.x, me.y, e.x, e.y) < 1.4 then
            stopMoving(ctl, player)
            local door = e.obj
            if door:isOpen() then
                if Motor.closeDoor(player, door) then
                    log("closed a door of our shelter")
                else
                    ctl.badDoors[door] = t + 20
                    log("a door of our shelter is obstructed")
                end
            end
            if not door:isOpen() and not door:isLockedByKey() then
                local lock = ISLockDoor:new(player, door, true)
                if lock:isValid() then
                    Motor.queue(ctl.motor, player, lock, "lock")
                    log("locking a door of our shelter")
                else
                    ctl.badDoors[door] = t + 20
                end
            end
            ctl.plan = nil
            ctl.entriesT = -1e9
        elseif ctl.motor.status ~= "working" or not ctl.goal or ctl.goal.x ~= e.x or ctl.goal.y ~= e.y then
            go(ctl, player, { x = e.x, y = e.y, z = me.z, why = "securing door" }, t)
        end
        return
    end
    local goal = offer.goal
    local function sameTile(x, y)
        return math.floor(x) == math.floor(me.x) and math.floor(y) == math.floor(me.y)
    end
    if not goal or offer.z ~= me.z or offer.building ~= me.building or not offer.refuge.inside(me.x, me.y)
        or (goal.kind == "hold" and not sameTile(goal.origin.x, goal.origin.y)) then
        ctl.plan = nil
        stopMoving(ctl, player)
        return
    end
    ctl.gait, ctl.holdGait = plan.gait, plan.gait
    if goal.kind == "go" then
        -- Walk the interior legs that were played. A shortcut to the final square can
        -- cross an exposed doorway or take the pathfinder out of the room.
        local way = goal.way
        local k = goal.leg or 1
        if not goal.leg and not sameTile(goal.origin.x, goal.origin.y) then
            while k <= way.n and not sameTile(way.x[k], way.y[k]) do k = k + 1 end
            if k > way.n then
                ctl.plan = nil
                stopMoving(ctl, player)
                return
            end
        end
        while k <= way.n and Planner.dist(me.x, me.y, way.x[k], way.y[k]) < HIDE_ARRIVE do k = k + 1 end
        goal.leg = k
        if k <= way.n then
            if ctl.motor.status ~= "working" or not ctl.goal or ctl.goal.x ~= way.x[k] or ctl.goal.y ~= way.y[k] then
                go(ctl, player, {x = way.x[k], y = way.y[k], z = goal.z, precise = true, why = plan.why}, t)
            end
            return
        end
    end
    stopMoving(ctl, player)
end

-- Inventory ---------------------------------------------------------------------------------

local function wornBags(player)
    local bags = {}
    local worn = player:getWornItems()
    for i = 0, worn:size() - 1 do
        local item = worn:getItemByIndex(i)
        if item and instanceof(item, "InventoryContainer") then bags[#bags + 1] = item:getInventory() end
    end
    return bags
end

Tactics.PACK_MARGIN = 6          -- seconds of separation kept while packing

-- A broken weapon's parts. A weapon that breaks leaves its head or blade on the square of the zombie the breaking blow
-- struck (B42's OnBreak.HeadHandler), or the survivor's, and its handle in the hands; the game does that where the item
-- is handled (on a multiplayer server, not this client, and the parts arrive from it a moment apart), so it is seen here,
-- not hooked: the weapon gone from the hands broken, then what comes to lie for a moment after that within its reach of
-- where the survivor stood, all but the game's junk (splinters), clothes (a hat the blow knocked off), the handle and the
-- weapon itself. Each is marked on the ground while it lies there (Options.markDrops). Those left while ZedWatch had the
-- controls are gone back for once nothing is after the survivor, no zombie lies near, and the walk and the pickup are
-- safe at the worst (Tactics.salvage). Blades the game sticks into the zombie are not followed.
Tactics.PARTS_WINDOW = 2         -- s after a break that what comes to lie there is its: a search's breadth, not a judgement

local function melee(item)
    return item ~= nil and instanceof(item, "HandWeapon") and not item:isRanged()
end

local marks = {}                 -- by player number: every ground mark this mod made, to take down whatever happens

local function unmark(part)
    if part.marker then pcall(function() part.marker:remove() end) end
    part.marker = nil
end

-- The squares a break's parts can come to lie on: the survivor's and every one within the weapon's reach of it and a tile
-- more (the struck zombie stands within the reach, and the server's zombie a little off this client's), on its floor.
local function around(player, item)
    local squares, cell, z = {}, getCell(), math.floor(player:getZ())
    local px, py = math.floor(player:getX()), math.floor(player:getY())
    local r = math.ceil(item:getMaxRange(player) * (item:getRangeMod(player) or 1)) + 1
    for x = px - r, px + r do
        for y = py - r, py + r do
            local sq = cell:getGridSquare(x, y, z)
            if sq then squares[sq] = sq end
        end
    end
    return squares
end

-- Take down every mark made for player number `n` (a new controller, a death).
function Tactics.unmarkAll(n)
    for _, part in ipairs(marks[n] or {}) do unmark(part) end
    marks[n] = {}
end

-- What lies on `squares`, by item id.
local function lying(squares)
    local found = {}
    for _, sq in pairs(squares) do
        local objects = sq:getWorldObjects()
        for i = 0, objects:size() - 1 do
            local w = objects:get(i)
            local item = w and w:getItem()
            if item then found[item:getID()] = { world = w, item = item, square = sq } end
        end
    end
    return found
end

local function state(ctl)
    ctl.salvage = ctl.salvage or { parts = {}, squares = {}, seen = {} }
    return ctl.salvage
end

-- A look at the hands and the ground (every other think step's time): while a melee weapon is in the hands, what lies
-- within its reach (around), each with when it came to lie there; the weapon broken, for a moment after, what has come
-- to lie there since the look before the break (a part whose news is a look ahead of the hands' is still the break's).
function Tactics.watchParts(ctl, player, t)
    local w, o = state(ctl), ctl.opts
    if not (o.salvage or o.markDrops or o.dropBroken) then w.held, w.until_ = nil, nil; return end
    local held = player:getPrimaryHandItem()
    local was = w.held
    if was and (held ~= was or was:isBroken()) then
        -- A weapon breaks where it is handled; on a multiplayer server, which takes it out of the game in the step its
        -- last point goes, so this client may see it leave the hands with its last points and go nowhere (not into the
        -- inventory, not onto the ground), never at nought. Either is a break: gone with no more points left than one
        -- swing takes (one each zombie it strikes, HandWeapon.getMaxHitCount). One whose break leaves it in the hands
        -- (a head off and no handle to give, OnBreak.SledgehammerNoShaft) is seen broken there.
        local gone = not player:getInventory():containsRecursive(was) and was:getWorldItem() == nil
        local broke = was:isBroken() or was:getCondition() <= 0 or (gone and w.last <= math.max(1, was:getMaxHitCount()))
        if o.debug then
            log(string.format("hands: %s left them (condition %d, last %d, %s), now %s", tostring(was:getFullType()),
                was:getCondition(), w.last, gone and "gone" or "kept", held and tostring(held:getFullType()) or "empty"))
        end
        -- (Taken once: the window runs from the break, and what is watched next is what the hands hold after it.)
        if broke then
            w.until_, w.since, w.broke, w.auto = t + Tactics.PARTS_WINDOW, w.lookT, was:getFullType(), ctl.mode == "engaged"
            -- (The handle is what the hands came to hold instead; a weapon broken in the hands is no handle.)
            w.left = held ~= was and held or nil
            w.handle = w.auto and w.left or nil
        end
        w.held = nil
    end
    if w.until_ and t <= w.until_ then
        local n = player:getPlayerNum()
        local found, ids = lying(w.squares), {}
        for id in pairs(found) do ids[#ids + 1] = id end
        Order.sort(ids, function(a, b) return a < b end)
        for _, id in ipairs(ids) do
            local part, came = found[id], w.seen[id]
            local item = part.item
            if (came == nil or came >= w.since) and item ~= w.left and item:getFullType() ~= w.broke
                and item:getDisplayCategory() ~= "Junk" and not instanceof(item, "Clothing") and item:getCondition() > 0 then
                w.seen[id] = -math.huge
                part.auto = w.auto
                if o.markDrops then
                    pcall(function() part.marker = getWorldMarkers():addGridSquareMarker(part.square, 0.9, 0.75, 0.2, true, 0.6) end)
                    marks[n] = marks[n] or {}
                    marks[n][#marks[n] + 1] = part
                end
                w.parts[#w.parts + 1] = part
                log("a broken weapon left " .. item:getFullType() .. " at " .. part.square:getX() .. "," .. part.square:getY())
            end
        end
        return
    end
    w.until_ = nil
    if melee(held) and not held:isBroken() then
        -- (What was there already keeps its time; what has come since onto a square already watched came now; what
        -- comes into view as the survivor moves was there before.)
        local squares, seen = around(player, held), {}
        for id, part in pairs(lying(squares)) do
            seen[id] = w.seen[id] or (w.squares[part.square] and t) or -math.huge
        end
        w.squares, w.seen, w.lookT = squares, seen, t
        w.held, w.last = held, held:getCondition()
    else
        w.held = nil
    end
end

-- Forget the parts no longer lying where they fell (taken, by anyone: the game clears the item's world item as it takes it
-- off its square) or spent, and their marks. However far the survivor has gone, the rest are kept, and marked.
function Tactics.prune(ctl)
    local w = ctl.salvage
    if not w then return end
    local kept = {}
    for _, part in ipairs(w.parts) do
        local lies = part.item:getWorldItem() == part.world and part.world:getSquare() ~= nil
        if lies and part.item:getCondition() > 0 then kept[#kept + 1] = part else unmark(part) end
    end
    w.parts = kept
end

-- The game's own pickup of world item `wi`, as its menu makes it (ISWorldObjectContextMenu.onGrabWItem): a maker of the
-- timed action, and the seconds it takes by its own ticks (Motor.seconds: its time as the game adjusts it, for the
-- moodles, the hands' pain and the cold). On a multiplayer client the game moves the item by a transfer, timed by its
-- weight; the longer of that and the menu's grab is counted.
local function pickup(player, wi)
    local item, time = wi:getItem(), ISWorldObjectContextMenu.grabItemTime(player, wi)
    -- (Not made to be timed: a grab made merges into one already queued, ISGrabItemAction.checkQueueList.)
    local grab = Motor.seconds(setmetatable({ maxTime = time, character = player }, { __index = ISGrabItemAction }))
    if isClient() then
        local function make()
            return ISInventoryTransferUtil.newInventoryTransferAction(player, item, item:getContainer(), player:getInventory())
        end
        return make, math.max(grab, Motor.seconds(make()))
    end
    return function() return ISGrabItemAction:new(player, wi, time) end, grab
end

-- Is what lies on `sq` within the survivor's reach, as the game has it: on its square or the next, no wall between
-- (AdjacentFreeTileFinder.isTileOrAdjacent, as its click handler asks), and not blocked (ISGrabItemAction.isValid)?
local function reaches(player, sq)
    local here = player:getSquare()
    return here ~= nil and AdjacentFreeTileFinder.isTileOrAdjacent(sq, here) and not sq:isBlockedTo(here)
end

-- Go back for a part a break left while ZedWatch had the controls, still good, with room for it, once nothing is after
-- the survivor and no zombie lies near (one down is finished first: Fight.downedNear): the nearest whose fetching is
-- safe. The walk to it, by the way the ground gives (Route) to its square or, where none can stand on it, the free one
-- beside it the game's own walk picks (AdjacentFreeTileFinder.Find), and the pickup (the game's own, timed as the game
-- times it) are played forward under the worst (Rollout, as every option is: downed zombies get up in it), as often as a
-- plan is made, and a part is gone for only while that leaves the survivor unbitten with time to decide again, all
-- within what a play covers. Walked by ZedWatch's own steering, which danger stops. A part with no way to it, or one the
-- game's pickup ran for and did not take, or would not start for, is not tried again.
function Tactics.salvage(ctl, player, snap, s, t)
    local w = ctl.salvage
    if not w or #w.parts == 0 or not ctl.opts.salvage or #s.engaged > 0 or Fight.downedNear(s) then return false end
    local going = ctl.goal and ctl.goal.salvage
    -- (Thought over as often as a plan is made; a walk under way goes on between.)
    if going and ctl.motor.status == "working" and t - (w.checkT or -1e9) < Tactics.PLAN_INTERVAL then return true end
    if not going and t - (w.checkT or -1e9) < Tactics.PLAN_INTERVAL then return false end
    w.checkT = t
    Tactics.prune(ctl)
    local inv, px, py = player:getInventory(), player:getX(), player:getY()
    local v = Fight.view(ctl, player, snap, s, t)
    local walk = v.walk or Model.playerPrior.walk
    -- The parts worth thinking of, nearest first. (No way to one is shorter than the straight line: one beyond what a
    -- play covers even so is not worked out.)
    local list = {}
    for _, part in ipairs(w.parts) do
        local sq = part.world:getSquare()
        if sq and part.auto and not part.unreachable and inv:hasRoomFor(player, part.item) then
            part.d = math.sqrt((sq:getX() + 0.5 - px) ^ 2 + (sq:getY() + 0.5 - py) ^ 2)
            if part.d / walk <= Rollout.HORIZON then list[#list + 1] = part end
        end
    end
    Order.sort(list, function(a, b) return a.d < b.d end)
    local function giveUp(part, why)
        part.unreachable = true
        log("giving up on " .. part.item:getFullType() .. ": " .. why)
    end
    local world, flood
    for _, part in ipairs(list) do
        local wi = part.world
        local sq = wi:getSquare()
        local near = reaches(player, sq)
        if going == wi and not near and (ctl.motor.status == "failed" or ctl.motor.status == "arrived") then
            giveUp(part, "no way to it")
        elseif near and part.grab and (part.grab.started or not w.cleared) then
            -- (What the game's own pickup ran for and did not take, or would not start for, it would not take again;
            -- one danger called off is tried again.)
            giveUp(part, part.grab.started and "the game's pickup did not take it" or "the game's pickup would not start")
        else
            part.grab = nil
            local dest = near and player:getSquare() or (sq:canStand() and sq or AdjacentFreeTileFinder.Find(sq, player))
            if not dest then giveUp(part, "nowhere to stand by it") else
                local target = { x = dest:getX() + 0.5, y = dest:getY() + 0.5, z = dest:getZ() }
                world = world or Sense.world(player, ctl.opts.climb)
                local way
                if not near and world.step then
                    flood = flood or Route.flood(snap.me, world, walk)
                    way = Route.to(flood, target)
                end
                if way == false then giveUp(part, "no way to it") else
                    local make, grab = pickup(player, wi)
                    local path = Planner.path(snap.me, target, way, walk, "walk", world, walk)
                    local takes = (path.t[path.n] or 0) + grab
                    local out = Rollout.play(Rollout.cast(v, Rules.doom), { path = path, gait = "walk", speed = walk, act = { seconds = grab } })
                    if takes <= Rollout.HORIZON and out.bites == 0 and out.slack >= Rules.engine.think then
                        ctl.tactic = "salvage"
                        if not near then
                            if going ~= wi or ctl.motor.status ~= "working" then
                                ctl.goal = { x = target.x, y = target.y, z = target.z, salvage = wi, why = "going back for " .. part.item:getFullType() }
                                ctl.gait = "walk"
                                -- (There once within the square stood for: half a tile from its middle.)
                                Motor.goTo(ctl.motor, player, target.x, target.y, target.z, t, 0.5, way)
                                ctl.moving = true
                                log(string.format("going back for %s, %.1f tiles off", part.item:getFullType(), part.d))
                            end
                            return true
                        end
                        stopMoving(ctl, player)
                        part.grab, w.cleared = make(), false
                        Motor.queue(ctl.motor, player, part.grab, "salvage")
                        log("taking " .. part.item:getFullType())
                        return true
                    end
                end
            end
        end
    end
    if going then stopMoving(ctl, player) end
    return false
end

-- Drop the handle a break left (Options.dropBroken; a break while ZedWatch had the controls), as the game's own drop
-- does it: out of the hands if it is still in them, then onto the floor. The game takes a handle at nought out of the
-- hands as the swing that broke the weapon ends (SwipeStatePlayer), so it is looked for in the inventory; one that
-- still strikes, or is marked a favourite, is kept.
function Tactics.dropBroken(ctl, player, t)
    local w = ctl.salvage
    if not ctl.opts.dropBroken or not w or not w.handle or (w.until_ and t <= w.until_) then return false end
    local handle = w.handle
    w.handle = nil
    local inv = player:getInventory()
    if not inv:containsRecursive(handle) or handle:isFavorite()
        or (melee(handle) and not handle:isBroken() and handle:getCondition() > 0) then return false end
    stopMoving(ctl, player)
    if player:getPrimaryHandItem() == handle or player:getSecondaryHandItem() == handle then
        Motor.queue(ctl.motor, player, ISUnequipAction:new(player, handle, 1, "drop"), "drop")
    end
    Motor.queue(ctl.motor, player, ISInventoryTransferUtil.newInventoryTransferAction(player, handle, handle:getContainer(),
        ISInventoryPage.GetFloorContainer(player:getPlayerNum())), "drop")
    ctl.tactic = "drop"
    log("dropping " .. tostring(handle:getFullType()) .. ", left by a break")
    return true
end

-- Move loose, unequipped items into worn bags (heaviest first) using vanilla transfers, as
-- many as fit in `budget` seconds.
function Tactics.organize(ctl, player, t, budget)
    if not ctl.opts.organize or t < (ctl.organizeRetryT or 0) then return false end
    if player:getInventoryWeight() <= player:getMaxWeight() then return false end
    local left = budget or 1e9
    if left <= 0 then return false end
    ctl.organizeRetryT = t + 30
    local bags = wornBags(player)
    local inv = player:getInventory()
    local loose = {}
    local items = inv:getItems()
    for i = 0, items:size() - 1 do
        local item = items:get(i)
        if not player:isEquipped(item) and not player:isEquippedClothing(item) and not player:isAttachedItem(item)
            and not item:isFavorite() and item:getUnequippedWeight() >= 0.1 then
            loose[#loose + 1] = item
        end
    end
    table.sort(loose, function(a, b) return a:getUnequippedWeight() > b:getUnequippedWeight() end)
    local last, queued, noTime = nil, 0, false
    for _, item in ipairs(loose) do
        for _, bag in ipairs(bags) do
            if bag:hasRoomFor(player, item) then
                local action = ISInventoryTransferAction:new(player, item, inv, bag)
                local takes = Motor.seconds(action) + Tactics.STEP_GAP
                if takes <= left then
                    action.zedwatch = true
                    ISTimedActionQueue.add(action)
                    last, queued, left = action, queued + 1, left - takes
                else
                    noTime = true
                end
                break
            end
        end
    end
    -- Time for none of them: later.
    if not last and noTime then ctl.organizeRetryT = t + 5; return false end
    -- No room in bags: an item held in a hand weighs 30% (the game's equipped-weight rule), so
    -- the heaviest loose item goes into a free second hand when the weapon leaves one free.
    if not last then
        local primary, secondary = player:getPrimaryHandItem(), player:getSecondaryHandItem()
        local item = loose[1]
        if secondary or (primary and primary:isTwoHandWeapon()) or not item or item:getUnequippedWeight() < 1 then
            return false
        end
        last = ISEquipWeaponAction:new(player, item, 50, false, false)
        last.zedwatch = true
        ISTimedActionQueue.add(last)
        log(string.format("holding %s in the free hand (%.1f kg loose)", item:getType(), item:getUnequippedWeight()))
    end
    -- Bags may fill before the load is light enough: look again soon, and the free hand is
    -- used once no bag has room.
    if queued > 0 then ctl.organizeRetryT = t + 5 end
    stopMoving(ctl, player)
    ctl.motor.action = { action = last, label = "organize" }
    ctl.tactic = "organize"
    if queued > 0 then log("moving " .. queued .. " loose item(s) into bags") end
    return true
end

-- Getting unstuck ----------------------------------------------------------------------------

Tactics.STUCK_SECONDS = 1.6
Tactics.STUCK_DISTANCE = 0.4

local CARDINALS = {
    { dir = "N", dx = 0, dy = -1 }, { dir = "S", dx = 0, dy = 1 },
    { dir = "E", dx = 1, dy = 0 }, { dir = "W", dx = -1, dy = 0 },
}

-- True when we mean to move but have barely moved, or the path finder keeps failing.
local function stuck(ctl, snap, t)
    local me = snap.me
    ctl.stuckGoal = ctl.goal and ctl.goal.why ~= "unsticking" and ctl.goal or ctl.stuckGoal
    local p = ctl.progress
    if not p or Planner.dist(me.x, me.y, p.x, p.y) >= Tactics.STUCK_DISTANCE then
        ctl.progress = { x = me.x, y = me.y, t = t }
        return false
    end
    -- An unstick manoeuvre gets time to work before it can be judged stuck again.
    if t < (ctl.unstickGraceT or -1) then return false end
    -- Just stopped by something (the controller's watchBlocked): no need to wait and see.
    if ctl.blockedT and t - ctl.blockedT < 0.5 then
        ctl.blockedT = nil
        return true
    end
    local failures = 0
    for _, g in ipairs(ctl.badGoals or {}) do
        if g.failed and g.until_ > t + Tactics.BAD_GOAL_SECONDS - 4 then failures = failures + 1 end
    end
    return t - p.t >= Tactics.STUCK_SECONDS or failures >= 2
end

-- Climb the tall fence on the way out, from the square at its foot, unless a zombie could be at hand before the survivor
-- is half way over (the planner has weighed what may reach it while it climbs).
function Tactics.wallStep(ctl, player, snap, s, t)
    local w, me = ctl.wall, snap.me
    if (not (ctl.goal and ctl.goal.hide) and t - (ctl.wallT or -1e9) > 2) or math.floor(me.x) ~= math.floor(w.x) or math.floor(me.y) ~= math.floor(w.y) then return false end
    if arrival(s, me.x, me.y) < Rules.facts.vaults.wall / 2 then return false end
    local dir
    for _, c in ipairs(CARDINALS) do
        if c.dx == w.dx and c.dy == w.dy then dir = c.dir end
    end
    -- (Climbing is refused while sprinting.)
    if player:isSprinting() then
        stopMoving(ctl, player)
        ctl.holdGait = "walk"
        return true
    end
    ctl.wall = nil
    if not dir or not player:canClimbOverWall(IsoDirections[dir]) then
        if ctl.goal and ctl.goal.hide then ctl.motor.status = "failed"; return true end
        table.insert(ctl.badGoals, { x = ctl.goal and ctl.goal.x or w.x, y = ctl.goal and ctl.goal.y or w.y, until_ = t + Tactics.BAD_GOAL_SECONDS, failed = true })
        return false
    end
    stopMoving(ctl, player)
    ctl.holdGait = "walk"
    player:climbOverWall(IsoDirections[dir])
    ctl.lastClimb = { dx = w.dx, dy = w.dy, t = t }
    ctl.unstickGraceT = t + 2.5
    ctl.progress = nil
    log("climbing over a fence on the way out (" .. dir .. ")")
    return true
end

-- Directions ordered by how directly they lead away from the pursuers.
local function awayOrder(snap, s)
    local me = snap.me
    local ax, ay = 0, 0
    for _, z in ipairs(s.engaged) do
        local dx, dy = me.x - z.x, me.y - z.y
        local d = math.max(0.5, math.sqrt(dx * dx + dy * dy))
        ax, ay = ax + dx / (d * d), ay + dy / (d * d)
    end
    local order = {}
    for _, c in ipairs(CARDINALS) do
        order[#order + 1] = { dir = c.dir, dx = c.dx, dy = c.dy, score = c.dx * ax + c.dy * ay }
    end
    table.sort(order, function(a, b) return a.score > b.score end)
    return order
end

-- Vault a low fence or climb a tall one (the moves the path finder will not plan), else
-- push toward the most open neighbouring square.
function Tactics.unstick(ctl, player, snap, s, t)
    if player:isSprinting() then
        -- Climbing is refused while sprinting, and a running vault can trip: slow to a walk
        -- for a moment and climb next step.
        ctl.climbPending = t + 2.5
        ctl.holdGait = "walk"
        stopMoving(ctl, player)
        return true
    end
    for _, o in ipairs(awayOrder(snap, s)) do
        local dir = IsoDirections[o.dir]
        if o.score > 0 and player:hopFence(dir, true) then
            stopMoving(ctl, player)
            -- Vault at a walk: only running or sprinting vaults can trip.
            ctl.holdGait = "walk"
            Motor.releaseGait(player)
            player:hopFence(dir, false)
            ctl.unstickGraceT = t + 2.5
            log("vaulting a fence to get unstuck (" .. o.dir .. ")")
            ctl.progress = nil
            return true
        end
        local opposite = ctl.lastClimb and ctl.lastClimb.t > t - 10 and o.dx == -ctl.lastClimb.dx and o.dy == -ctl.lastClimb.dy
        if o.score > 0.02 and not opposite and player:canClimbOverWall(dir) then
            stopMoving(ctl, player)
            player:climbOverWall(dir)
            ctl.lastClimb = { dx = o.dx, dy = o.dy, t = t }
            ctl.unstickGraceT = t + 2.5
            log("climbing over a wall to get unstuck (" .. o.dir .. ")")
            ctl.progress = nil
            return true
        end
    end
    local world = Sense.world()
    for _, o in ipairs(awayOrder(snap, s)) do
        local x, y = snap.me.x + o.dx * 2, snap.me.y + o.dy * 2
        if world:walkable(x, y, snap.me.z) and Motor.lineClear(snap.me.x, snap.me.y, x, y, snap.me.z) then
            go(ctl, player, { x = x, y = y, z = snap.me.z, why = "unsticking" }, t)
            ctl.unstickGraceT = t + 2.5
            ctl.progress = nil
            return true
        end
    end
    return false
end

-- Decision -----------------------------------------------------------------------------------

-- In a car: stay in it, or get out (the planner's choice: Tactics.choose, with staying the one thing it offers and every
-- other option played from where getting out leaves the survivor). Nothing else is done from a seat: a move would drive
-- the car, and no blow is struck from one. Getting out is the game's own (ISVehicleMenu.onExit: another seat first where
-- this one's way out is blocked, the door unlocked and opened, out, the door shut behind), and once out what comes after
-- is planned afresh.
function Tactics.carStep(ctl, player, snap, s, t)
    stopMoving(ctl, player)
    ctl.tactic = "car"
    -- (Getting out under way: the game's actions are carried out; were they called off, it is planned anew.)
    if ctl.leavingCar then
        if ISTimedActionQueue.isPlayerDoingAction(player)
            or t - ctl.leavingCar < Rules.engine.carSwitch + Rules.engine.carExit + Tactics.STEP_GAP then
            return
        end
        ctl.leavingCar = nil
    end
    -- (With nothing after it, it stays where it is: there is nothing to get out for.)
    if s.level < Threat.THREAT then
        ctl.plan, ctl.planning = nil, nil
        return
    end
    if not ctl.plan or ctl.planning or needsReplan(ctl, t) then
        local choice = Tactics.choose(ctl, player, snap, s, t)
        if choice then ctl.plan = choice end
    end
    local plan = ctl.plan
    if plan and plan.kind ~= "hold" and not (plan.kind == "extra" and plan.extra.kind == "shelter") then
        local exit = plan.carExit
        if not exit then return end
        ctl.leavingCar = t
        log("getting out of the car" .. (exit.switch and " by seat " .. exit.seat or "") .. ":", plan.why)
        if exit.switch then
            -- (As the game itself does where a seat's way out is blocked: change seats, shut that seat's door if it is
            -- open, and out by it.)
            local car = player:getVehicle()
            ISTimedActionQueue.add(ISSwitchVehicleSeat:new(player, exit.seat))
            local door = car:getPassengerDoor(exit.seat)
            if door and door:getDoor() and door:getDoor():isOpen() then
                ISTimedActionQueue.add(ISCloseVehicleDoor:new(player, car, door))
            end
            ISVehicleMenu.onExitAux(player, exit.seat)
        else
            ISVehicleMenu.onExit(player)
        end
    end
end

function Tactics.decide(ctl, player, snap, s, t)
    -- In a car (Sense.vehicle): its own step, until the survivor is out of it.
    if snap.me.vehicle then
        if ctl.planning and ctl.planning.hide then ctl.planning = nil end
        if ctl.plan and ctl.plan.hide then ctl.plan = nil end
        Tactics.carStep(ctl, player, snap, s, t)
        return
    end
    ctl.leavingCar = nil
    -- On the floor (a failed vault, a knock-down): nothing works until we are up again.
    if snap.me.down then
        if ctl.tactic ~= "recover" then
            log("on the ground:", player:getCurrentStateName(), "knockedDown=" .. tostring(player:isKnockedDown()),
                "bumpType=" .. tostring(player:getBumpType()), "fall=" .. tostring(player:getVariableString("BumpFallType")))
        end
        ctl.tactic = "recover"
        stopMoving(ctl, player)
        return
    end
    -- On a rope or ladder: the engine's climb state owns the survivor until it ends.
    if snap.me.climbing then
        ctl.tactic = "climb"
        return
    end
    -- So does its climb over a fence or a wall (the path finder takes up its way after one).
    local state = player:getCurrentStateName()
    if state == "ClimbOverFenceState" or state == "ClimbOverWallState" then return end
    -- Our own timed actions (window, inventory) own the turn while they run.
    if Motor.actionBusy(ctl.motor, player) then
        local arming = ctl.tactic == "arm" and ctl.fight.armUntil
        local remaining = arming and Motor.equipRemaining(ctl.motor, player)
        local margin = arming and (remaining or math.max(0, arming - t)) + Rules.engine.think or Tactics.PACK_MARGIN
        -- (Sitting down is given up at once for a pursuer, however far: the seat is the plan's to weigh, Planner's
        -- restOption, which takes none with one after the survivor.)
        if (ctl.tactic == "rest" and #s.engaged > 0) or (ctl.tactic == "organize" or ctl.tactic == "arm" or ctl.tactic == "rest" or ctl.tactic == "treat"
            or ctl.tactic == "salvage" or ctl.tactic == "drop")
            and (arming and Fight.armContact(snap, s, margin, nil,
                getTimestampMs() + math.max(2, (ctl.frameMs or 16) * Tactics.SLICE_SHARE)) or s.minTtc) < margin then
            Motor.clearActions(player)
            ctl.motor.action = nil
            -- (A pickup danger calls off is no sign the game would not hand the part over.)
            if ctl.salvage then ctl.salvage.cleared = true end
        elseif ctl.window then
            Tactics.windowStep(ctl, player, snap, s, t)
            return
        elseif ctl.climb then
            Tactics.climbStep(ctl, player, snap, s, t)
            return
        elseif ctl.tie then
            -- (Its own steps watch their actions, and give up on one that takes too long: so does a throw's.)
            Tactics.tieStep(ctl, player, snap, s, t)
            return
        elseif ctl.throw then
            Tactics.throwStep(ctl, player, snap, s, t)
            return
        else
            return
        end
    end
    if ctl.window and Tactics.windowStep(ctl, player, snap, s, t) then return end
    if ctl.climb and Tactics.climbStep(ctl, player, snap, s, t) then return end
    if ctl.tie and Tactics.tieStep(ctl, player, snap, s, t) then return end
    if ctl.throw and Tactics.throwStep(ctl, player, snap, s, t) then return end
    -- A strike under way keeps the survivor where it is, looking where it strikes: it cannot move until the strike is
    -- over, and going on with an escape would only turn it away before the blow lands.
    if ctl.fight.swingStart then return end
    -- Lighten the load whenever there is time: nobody pursuing, or contact far enough away
    -- and no ring forming (a closing ring needs the time for getting out).
    ctl.fight.armUntil = nil
    local resting = snap.me.sitting or snap.me.resting
    if not resting then
        local packing = s.minTtc > Tactics.PACK_MARGIN + 4 and (s.enclosure or 0) < 0.3
        if packing then
            local budget = (#s.engaged == 0) and 1e9 or (s.minTtc - Tactics.PACK_MARGIN)
            if Fight.treat(ctl, player, s, t) then return end
            if Tactics.organize(ctl, player, t, budget) then return end
            if Tactics.dropBroken(ctl, player, t) then return end
        end
        if Fight.arm(ctl, player, snap, s, t) then return end
        if packing and Tactics.salvage(ctl, player, snap, s, t) then return end
    end
    -- One plan for the moment (Planner.decide): fight, leave along a way at a gait, or take what the game offers here.
    -- Anew every PLAN_INTERVAL and whenever the way under way has failed, never in the middle of a strike.
    local level = ctl.opts.combatLevel or Combat.WINNABLE
    local threatened = s.level >= Threat.THREAT or Fight.downedNear(s)
    -- (With the area to be cleared, or a zombie as good as on it, one that has not noticed is a matter for the plan too.)
    local recovering = ctl.opts.rest and s.level < Threat.AWARE and (snap.me.endurance or 1) < 1
    local planned = threatened or resting or recovering or (s.level == Threat.AWARE and level >= Combat.WINNABLE
        and (level >= Combat.CLEAR or s.nearest <= Rules.engine.lungeRange + 1))
    -- Where hiding found nothing safe (the hide plan's own play), the whole planner decides, every way out and what the
    -- game offers with it, until the level changes: a sprint to a climb may be safe where no hold or creep is.
    if s.level ~= Threat.AWARE then ctl.hideUnsafe = nil end
    if ctl.plan and ctl.plan.hide and ctl.plan.safe == false then ctl.hideUnsafe = true end
    planned = planned or (s.level == Threat.AWARE and ctl.hideUnsafe) or false
    if not planned and s.level == Threat.AWARE then
        local gait = ctl.opts.allowSneak and "sneak" or "walk"
        if ctl.goal and ctl.goal.hide and ctl.goal.z ~= snap.me.z then
            stopMoving(ctl, player)
        end
        if ctl.goal and ctl.goal.hide and ctl.motor.status == "failed" then
            ctl.hideFailed = ctl.hideFailed or {}
            ctl.hideFailed[#ctl.hideFailed + 1] = ctl.goal
            ctl.plan, ctl.planning = nil, nil
            stopMoving(ctl, player)
        end
        ctl.holdGait = gait
        if ctl.plan and (not ctl.plan.hide or ctl.plan.holdGait ~= gait or (ctl.plan.kind == "go" and ctl.plan.z ~= snap.me.z)) then ctl.plan = nil end
        if ctl.planning and (not ctl.planning.hide or ctl.planning.gait ~= gait or ctl.planning.floor ~= snap.me.z) then ctl.planning = nil end
        if ctl.plan and ctl.plan.origin then
            local origin = ctl.plan.origin
            if origin.z ~= snap.me.z then
                ctl.plan = nil
            elseif (math.floor(origin.x) ~= math.floor(snap.me.x) or math.floor(origin.y) ~= math.floor(snap.me.y))
                and (ctl.plan.kind == "hold" or not onHideRoute(ctl.plan, snap.me)) then
                ctl.plan = ctl.goal and ctl.goal.hide and ctl.goal or nil
                ctl.lastPlanT = -math.huge
            elseif ctl.plan.kind == "go" then
                ctl.plan.origin = nil
            end
        end
        if not ctl.planning and (not ctl.plan or needsReplan(ctl, t)) then
            local function pause()
                if getTimestampMs() - ctl.planning.t0 >= ctl.planning.budget then coroutine.yield() end
            end
            local function decide()
                local view = Fight.view(ctl, player, snap, s, t)
                local speed = ctl.model:playerSpeed(gait)
                local walkSpeed = ctl.model:playerSpeed("walk")
                local steps = setmetatable({ indoors = false }, { __index = snap.me.steps })
                local spot, watchers = Sense.hideSight(player, snap.allZeds or snap.zeds, math.max(speed, walkSpeed) * Rollout.HORIZON, pause, ctl.model,
                    math.max(Rules.footstepRadius(gait, steps), Rules.footstepRadius("walk", steps)), Rollout.HORIZON)
                local risks
                if ctl.opts.climb then
                    local fail, struggle = Climb.wall(Sense.climber(player), Sense.lore().easyClimbing)
                    risks = {wallFail = fail, wallStruggle = struggle}
                end
                local avoid = {}
                for _, g in ipairs(avoidList(ctl, t)) do avoid[#avoid+1] = g end
                for _, g in ipairs(ctl.hideFailed or {}) do
                    if g.z == snap.me.z then avoid[#avoid+1] = g end
                end
                local hideCtx = { view = view, world = Sense.world(player, ctl.opts.climb),
                    risks = risks, avoid = avoid, current = ctl.goal, canSit = ctl.opts.rest,
                    interval = Tactics.PLAN_INTERVAL + Rules.engine.think,
                    pois = Tactics.entries(ctl, player, t, pause), watchers = watchers, spot = spot, gait = gait,
                    speed = speed, walkSpeed = walkSpeed, pause = pause }
                -- (Kept for the decision log as the ordinary plan's is: what it found of resting, Tactics.noteRest.)
                ctl.planCtx = hideCtx
                local choice = Planner.decide(hideCtx)
                choice.hide, choice.origin, choice.holdGait = true, snap.me, gait
                return choice, {}
            end
            ctl.planning = { hide = true, floor = snap.me.z, started = t, gait = gait, co = coroutine.create(decide), ms = 0, most = 0, slices = 0 }
            ctl.lastPlanT = t
        end
        local choice = ctl.plan
        if choice then ctl.planWhy = choice.why; Tactics.noteRest(ctl) end
        if choice and choice.kind == "go" then
            ctl.tactic, ctl.gait = "hide", choice.gait
            local sameGoal = ctl.goal and ctl.goal.hide and ctl.goal.x == choice.x and ctl.goal.y == choice.y and ctl.goal.z == choice.z
            if sameGoal and ctl.goal ~= choice then
                local old = ctl.goal.way and ctl.goal.way.wall
                local new = choice.way and choice.way.wall
                sameGoal = old == new or (old and new and old.x == new.x and old.y == new.y and old.dx == new.dx and old.dy == new.dy)
                if sameGoal then
                    ctl.goal, ctl.routeGoal, ctl.routeGoalT, ctl.routeGait = choice, choice, t, choice.gait
                    ctl.motor.way, ctl.motor.viaT = choice.way, nil
                end
            end
            if sameGoal and ctl.wall and Tactics.wallStep(ctl, player, snap, s, t) then return end
            if not sameGoal or (ctl.motor.status ~= "working"
                and Planner.dist(snap.me.x, snap.me.y, choice.x, choice.y) >= HIDE_ARRIVE) then
                go(ctl, player, choice, t)
            end
        elseif choice and choice.kind == "rest" then
            rest(ctl, player, snap.me)
        else
            ctl.tactic = choice and choice.safe and "lurk" or "hide"
            stopMoving(ctl, player)
        end
        return
    end
    ctl.hideFailed = nil
    if ctl.plan and ctl.plan.hide then ctl.plan = nil end
    if ctl.planning and ctl.planning.hide then ctl.planning = nil end
    if planned then
        -- (A rest planned from an older look is never sat down to, nor sat on, once a pursuer is known: decided anew now.)
        local staleRest = ctl.plan ~= nil and ctl.plan.kind == "rest" and #s.engaged > 0
        if not ctl.plan or ctl.planning or needsReplan(ctl, t) or (resting and ctl.plan.kind ~= "rest") or staleRest then
            if resting or staleRest then ctl.planning = nil end
            local choice = Tactics.choose(ctl, player, snap, s, t, resting or staleRest)
            if choice then
                ctl.plan = choice
                if ctl.opts.debug or ctl.opts.decisionLog then log("plan:", choice.kind, choice.why) end
                Tactics.noteRest(ctl)
            end
        end
    else
        ctl.plan, ctl.planning = nil, nil
    end
    local plan = ctl.plan
    if plan then
        ctl.planWhy = plan.why
        if plan.kind == "rest" then rest(ctl, player, snap.me); return end
        ctl.fight.restArmed, ctl.fight.restArmNoted = nil, nil
        if resting then Motor.standUp(player) end
        if plan.kind == "extra" then
            local x = plan.extra
            -- (A climb and a window are carried out by their own steps, and what comes after them is planned afresh; behind
            -- shut doors the plan stands until the next.)
            if x.kind == "shelter" then Tactics.shelter(ctl, player, snap, s, t, plan); return end
            ctl.plan = nil
            if x.kind == "climb" then takeClimb(ctl, player, snap, x, t); return end
            if x.kind == "tie" then takeTie(ctl, player, snap, x, t); return end
            if x.kind == "window" then takeWindow(ctl, player, snap, x, t); return end
        end
        if plan.kind == "throw" then
            ctl.plan = nil
            takeThrow(ctl, player, snap, plan, t)
            return
        end
        -- The way out: the plan's own, or the best there is while a fight is on (close combat weighs its moves against it).
        local route = plan.kind == "go" and plan or plan.route
        ctl.routeGoal, ctl.routeGoalT, ctl.routeGait = route, t, route and route.gait or nil
        if Fight.step(ctl, player, snap, s, t) then return end
        if plan.kind == "hold" then
            ctl.tactic = "lurk"
            stopMoving(ctl, player)
            ctl.holdGait = ctl.opts.allowSneak and "sneak" or "walk"
            return
        end
        if not route then return end
        ctl.tactic = "evade"
        if s.nearest > 1.5 and (ctl.moving or #(ctl.badGoals or {}) > 0) and stuck(ctl, snap, t) and Tactics.unstick(ctl, player, snap, s, t) then
            -- The goal that got us stuck is not worth chasing again for a while.
            if ctl.stuckGoal then
                table.insert(ctl.badGoals, { x = ctl.stuckGoal.x, y = ctl.stuckGoal.y, until_ = t + Tactics.BAD_GOAL_SECONDS })
            end
            return
        end
        -- (With a zombie at hand it does not sprint on; nor into a wall's climb, which is refused sprinting.)
        ctl.gait, ctl.gaitReason = Gait.clear(route.gait, s.population or s.all), plan.why
        if (ctl.climbPending or -1) > t and ctl.gait == "sprint" then ctl.gait = "run" end
        if ctl.wall and Tactics.wallStep(ctl, player, snap, s, t) then return end
        -- A zombie at arm's length gets shoved; a lone leader gets hit (kiting).
        if Fight.opportunity(ctl, player, snap, s, t) then return end
        if not ctl.goal or ctl.motor.status ~= "working" or Planner.dist(ctl.goal.x, ctl.goal.y, route.x, route.y) > Motor.SAME_GOAL then
            go(ctl, player, { x = route.x, y = route.y, z = route.z or snap.me.z, way = route.way, why = plan.why }, t)
        end
    else
        ctl.tactic = "standby"
        stopMoving(ctl, player)
        ctl.holdGait = "walk"
    end
end

return Tactics
