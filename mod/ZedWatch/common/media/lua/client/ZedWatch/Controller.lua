-- ZedWatch controller: one per local player. Two layers run from OnPlayerUpdate:
--   every frame  - explicit-reclaim detection, gait assertion, path stepping, doors behind us
--   every 0.2 s  - sense, assess, decide whether to take over, choose a tactic, plan a route
-- Once engaged, ZedWatch keeps control until the player takes it back on purpose.

local Log = require "ZedWatch/Log"
local Model = require "ZedWatch/Model"
local Threat = require "ZedWatch/Threat"
local Gait = require "ZedWatch/Gait"
local Rules = require "ZedWatch/Rules"
local Planner = require "ZedWatch/Planner"
local Trigger = require "ZedWatch/Trigger"
local Sense = require "ZedWatch/Sense"
local Motor = require "ZedWatch/Motor"
local Options = require "ZedWatch/Options"
local Tactics = require "ZedWatch/Tactics"
local Score = require "ZedWatch/Score"
local Fight = require "ZedWatch/Fight"
local Order = require "ZedWatch/Order"

local Controller = {}

Controller.THINK_INTERVAL = 0.2
Controller.AIM_RELEASE = 0.6
-- (The decision log's roster of zombies: written when it changes, at most this often, and this often regardless: s.)
Controller.ROSTER_GAP = 2
Controller.ROSTER_EVERY = 15

function Controller.new(player)
    -- (A new controller for this player: marks an old one left are taken down.)
    Tactics.unmarkAll(player:getPlayerNum())
    local t = Sense.now()
    return {
        mode = "armed", tactic = "standby", gait = "walk", reason = "watching",
        model = Model.new(), memory = Threat.newMemory(),
        motor = Motor.new(), opts = Options.values(),
        lastThinkT = 0, lastPlanT = -1e9, entriesT = -1e9, entries = {},
        lastInputT = t, lastAttackT = -1e9, moveSince = nil, aimSince = nil,
        moving = false, assist = false, advice = nil, closed = {}, badGoals = {},
        badWindows = {}, badDoors = {}, badClimbs = {}, fight = Fight.newState(),
    }
end

local function log(ctl, ...) Log.line(Log.join(...)) end
Controller.log = log

-- Per-engagement state that must never leak into the next engagement.
local function clearTransient(ctl)
    ctl.goal, ctl.moving, ctl.window, ctl.hideUnsafe = nil, false, nil, nil
    ctl.climb, ctl.tie, ctl.wall, ctl.throw, ctl.throwAt = nil, nil, nil, nil, nil
    ctl.holdGait, ctl.progress, ctl.badGoals, ctl.climbPending = nil, nil, {}, nil
    ctl.hideFailed = nil
    ctl.lastPlanT = -1e9
    ctl.fight.waitFor, ctl.plan, ctl.planning = nil, nil, nil
    ctl.fight.arming, ctl.fight.armUntil = nil, nil
    ctl.watch, ctl.blockedT, ctl.motor.noSteerUntil = nil, nil, nil
    ctl.fight.struck, ctl.fight.struckT, ctl.fight.step = {}, {}, nil
    ctl.fight.approach, ctl.fight.unreachable = nil, {}
end

function Controller.engage(ctl, player, reason)
    if ctl.mode == "engaged" then return end
    -- (Never while the car the survivor is in is driven: that is the player's; a seat in a car at rest is not.)
    local car = player:getVehicle()
    if car and not car:isStopped() then return end
    ctl.mode, ctl.engageReason = "engaged", reason
    clearTransient(ctl)
    ctl.fight.killsAtEngage = ctl.fight.kills or 0
    ctl.tactic = "evade"
    -- A key or aim already held when control is taken (fleeing, aiming in a fight) is not a
    -- request to give it back: only a fresh press after this moment counts.
    ctl.moveSince, ctl.aimSince = nil, nil
    ctl.needFreshMove, ctl.needFreshAim = player:pressedMovement(false), player:isAiming()
    Motor.wake(player)
    -- A survivor sitting or resting is left to it (resting is the game's own timed action, which clearing the queue
    -- would end): the plan says whether it stays put, and Tactics gets it up for any plan but rest.
    if not Sense.resting(player) then
        Motor.clearActions(player)
        Motor.standUp(player)
    end
    -- Single player fast-forward makes walking refuse to run; escape at normal speed.
    if not isClient() and getGameSpeed() > 1 then setGameSpeed(1) end
    log(ctl, "engaged:", reason)
end

function Controller.release(ctl, player, reason)
    if ctl.mode ~= "engaged" then return end
    Motor.stop(ctl.motor, player)
    Motor.cancelAction(ctl.motor, player)
    Motor.releaseGait(player)
    -- (Getting out of a car is the game's own actions, queued as they are: Tactics.carStep. Given back, they go too.)
    if ctl.leavingCar then ISTimedActionQueue.clear(player) end
    ctl.leavingCar = nil
    ctl.mode = "armed"
    clearTransient(ctl)
    ctl.reclaimT = Sense.now()
    ctl.reason = reason
    log(ctl, "released:", reason)
end

function Controller.toggle(ctl, player)
    if ctl.mode == "engaged" then
        Controller.release(ctl, player, "key pressed")
    else
        Controller.engage(ctl, player, "key pressed")
    end
end

-- Movement or aiming held long enough is an explicit request for control.
local function checkReclaim(ctl, player, t)
    local moving, aiming = player:pressedMovement(false), player:isAiming()
    -- Our own attacks can raise the aiming flag; they are not the player's input. So does a throw of its own, for as long
    -- as it is under way (the game aims for one as it begins: CombatManager.pressedAttack).
    if ctl.mode == "engaged" and (t - (ctl.fight.lastStrikeT or -1e9) < 1.5 or ctl.throw) then aiming = false end
    -- Movement and aiming are player input on keyboard and gamepad alike.
    if moving or aiming then ctl.lastInputT = t end
    if not moving then ctl.needFreshMove = false end
    if not aiming then ctl.needFreshAim = false end
    if moving and not ctl.needFreshMove then ctl.moveSince = ctl.moveSince or t else ctl.moveSince = nil end
    if aiming and not ctl.needFreshAim then ctl.aimSince = ctl.aimSince or t else ctl.aimSince = nil end
    if ctl.mode ~= "engaged" then return end
    local hold = ctl.opts.holdRelease
    if hold and hold > 0 and ctl.moveSince and t - ctl.moveSince >= hold then
        Controller.release(ctl, player, "movement held")
    elseif ctl.opts.aimRelease and ctl.aimSince and t - ctl.aimSince >= Controller.AIM_RELEASE then
        -- (What the game said as it was taken for the player's aim, so a release nobody asked for can be traced.)
        log(ctl, string.format("aim held %.1fs: attack started %s, shove %s, at the floor %s, last strike %.1fs ago, tactic %s, a strike waiting %s",
            t - ctl.aimSince, tostring(player:isAttackStarted()), tostring(player:isDoShove()), tostring(player:isAimAtFloor()),
            t - (ctl.fight.lastStrikeT or -1e9), tostring(ctl.tactic), tostring(ctl.fight.waitFor ~= nil)))
        Controller.release(ctl, player, "aiming")
    end
end

-- Close a door we just passed when a pursuer is behind it but not in the doorway.
local function doorsBehind(ctl, player, t)
    local sq = player:getCurrentSquare()
    local prev = ctl.prevSq
    ctl.prevSq = sq
    if not (ctl.opts.closeDoors and prev and sq and prev ~= sq and ctl.summary) then return end
    if #ctl.summary.engaged == 0 then return end
    local door = Sense.doorBetween(prev, sq)
    if not door or not door:isOpen() then return end
    local dx, dy = door:getX() + 0.5, door:getY() + 0.5
    for _, z in ipairs(ctl.summary.engaged) do
        if Planner.dist(z.x, z.y, dx, dy) < 1.7 then return end
    end
    if Motor.closeDoor(player, door) then
        ctl.closed[#ctl.closed + 1] = { door = door, t = t }
        log(ctl, "closed door behind us")
    end
end

-- Moving into something that stops us (an edge the straight line did not show, a trunk): told by the
-- survivor getting nowhere, every frame, rather than by the slower stuck test. What stopped a
-- straight line is left to the path finder for a while.
Controller.BLOCKED_SECONDS, Controller.BLOCKED_SHARE, Controller.NO_STEER_SECONDS = 0.45, 0.25, 3

local function watchBlocked(ctl, player, t)
    local m = ctl.motor
    local going = ctl.moving and m.status == "working" and player:getCurrentStateName() == "PlayerMovementState"
        and (m.mode == "steer" or player:getPath2() ~= nil)
    local x, y = player:getX(), player:getY()
    local w = ctl.watch
    if not going then ctl.watch = nil; return end
    if not w then ctl.watch = { x = x, y = y, t = t }; return end
    if t - w.t < Controller.BLOCKED_SECONDS then return end
    local went = Planner.dist(x, y, w.x, w.y)
    if went < Controller.BLOCKED_SHARE * ctl.model:playerSpeed(ctl.gait) * (t - w.t) then
        if not ctl.blockedT or t - ctl.blockedT > 1 then
            log(ctl, string.format("blocked at %.2f,%.2f going to %.1f,%.1f (%s)", x, y, m.goal and m.goal.x or 0, m.goal and m.goal.y or 0, tostring(m.mode)))
        end
        ctl.blockedT = t
        if m.mode == "steer" then m.noSteerUntil = t + Controller.NO_STEER_SECONDS end
    end
    ctl.watch = { x = x, y = y, t = t }
end

local function calibrate(ctl, player, snap, t)
    -- (The legs as the game has them now, before anything is planned or learned of a gait: Model.limpShare.)
    local injury, walkSpeed = Sense.walkInjury(player)
    ctl.model:setLimp(injury, walkSpeed, ctl.gait)
    local last = ctl.lastSample
    ctl.lastSample = { x = snap.me.x, y = snap.me.y, t = t, gait = ctl.gait, moving = ctl.moving and ctl.motor.status == "working" }
    if not (last and last.moving and ctl.lastSample.moving and last.gait == ctl.gait) then return end
    if t - (ctl.motor.requestT or t) < 1.5 then return end
    local dt = t - last.t
    if dt <= 0.05 then return end
    ctl.model:observePlayer(ctl.gait, Planner.dist(snap.me.x, snap.me.y, last.x, last.y) / dt)
end

-- What each zombie is doing about the survivor (Threat.activity), logged as it changes: which one (a short number of
-- this session's), its kind, how far and which way it is, and from what to what.
local CLASS_NAME = { [Model.SPRINTER] = "sprinter", [Model.FAST] = "fast", [Model.SHAMBLER] = "shambler", [Model.CRAWLER] = "crawler" }
local COMPASS = { "E", "SE", "S", "SW", "W", "NW", "N", "NE" }
local function bearing(me, z)
    -- (Screen-wise: the game's y grows to the south-east of the screen; these are the world's compass points.)
    -- (Threat.sector wraps the angle itself: the game's % keeps a negative number's sign, unlike Lua's.)
    return COMPASS[Threat.sector(z.x - me.x, z.y - me.y, #COMPASS)]
end
-- Why a zombie's activity reads as it does (Threat.activity's evidence), in words for the decision log.
local function reasonOf(z)
    local a = z.activity
    local seen = z.visible and "in your sight" or "out of your sight"
    if a == "attack" then return (z.biting and "biting" or "lunging") .. ", " .. seen end
    if a == "chase" then
        return "after you, " .. ((z.sees and "sees you") or (z.knows and "knows where you are") or (z.pathToMe and "walking to you") or "on you") .. ", " .. seen
    end
    if a == "search" then return "after you but lost you, " .. seen end
    if a == "noise" then return (z.noiseFromPlayer and "coming to a noise a player made, " or "coming to a noise where you are, ") .. seen end
    if a == "closing" then return string.format("its target unknown here, coming your way at %.1f tiles/s, %s", z.approach or 0, seen) end
    if a == "elsewhere" then return "after " .. (z.targetWho or "a sound no player made") .. ", " .. seen end
    if a == "down" then return "on the floor" end
    return "not after anyone, " .. seen
end

-- (A change is logged once the new activity has held for two looks, so one flickering at the edge of sight writes nothing.)
local function logActivity(ctl, snap)
    ctl.roster = ctl.roster or { ids = {}, next = 0, last = {}, pending = {} }
    local R, seen, keys = ctl.roster, {}, {}
    for _, z in ipairs(snap.zeds) do
        local key = z.track or z.id
        keys[key] = true
        local id = R.ids[key]
        if not id then R.next = R.next + 1; id = R.next; R.ids[key] = id end
        seen[id] = true
        local a = z.activity or "?"
        if R.last[id] == a then
            R.pending[id] = nil
        elseif R.pending[id] ~= a then
            R.pending[id] = a
        else
            R.pending[id] = nil
            if R.last[id] ~= nil or a ~= "idle" then
                Log.line(string.format("zombie #%d %s %.1f tiles %s%s: %s -> %s%s: %s", id, CLASS_NAME[z.class] or "?", z.dist, bearing(snap.me, z),
                    (z.z ~= snap.me.z) and string.format(" (floor %d)", z.z) or "", R.last[id] or "new", a,
                    z.remote and " (remote)" or "", reasonOf(z)))
            end
            R.last[id] = a
        end
    end
    for id in pairs(R.last) do if not seen[id] then R.last[id] = nil end end
    for id in pairs(R.pending) do if not seen[id] then R.pending[id] = nil end end
    for key in pairs(R.ids) do if not keys[key] then R.ids[key] = nil end end
    -- The whole picture, so a reader can see every zombie it knows and not only those that change: how many by what they
    -- are doing, how many in the survivor's own sight, and the nearest few with why each reads as it does. Written when
    -- the counts or the nearest few change (at most every ROSTER_GAP s), and every ROSTER_EVERY s regardless.
    local t = snap.t or 0
    if t - (R.rosterT or -1e9) < Controller.ROSTER_GAP then return end
    local counts, sees, near = { coming = 0, searching = 0, noise = 0, other = 0 }, 0, {}
    for _, z in ipairs(snap.zeds) do
        local a = z.activity
        if a == "attack" or a == "chase" or a == "closing" then counts.coming = counts.coming + 1
        elseif a == "search" then counts.searching = counts.searching + 1
        elseif a == "noise" then counts.noise = counts.noise + 1
        else counts.other = counts.other + 1 end
        if z.visible then sees = sees + 1 end
        near[#near + 1] = z
    end
    Order.sort(near, function(a, b) return a.dist < b.dist end)
    local parts, keyParts = {}, { counts.coming, counts.searching, counts.noise, counts.other, sees }
    for i = 1, math.min(5, #near) do
        local z = near[i]
        local id = R.ids[z.track or z.id] or 0
        parts[#parts + 1] = string.format("#%d %s %.1f %s %s (%s)", id, CLASS_NAME[z.class] or "?", z.dist, bearing(snap.me, z), z.activity or "?", reasonOf(z))
        keyParts[#keyParts + 1] = id .. (z.activity or "?")
    end
    local key = table.concat(keyParts, ",")
    if key ~= R.rosterKey or (#snap.zeds > 0 and t - (R.rosterT or -1e9) >= Controller.ROSTER_EVERY) then
        R.rosterKey, R.rosterT = key, t
        Log.line(string.format("zombies: %d known: %d coming, %d searching, %d to a noise, %d not after you; %d in your sight%s%s",
            #snap.zeds, counts.coming, counts.searching, counts.noise, counts.other, sees, #parts > 0 and "; nearest " or "", table.concat(parts, "; ")))
    end
end

local function think(ctl, player, t)
    ctl.opts = Options.values()
    Log.setEnabled(ctl.opts.decisionLog == true)
    local snap = Sense.snapshot(player, ctl)
    -- In a refuge reached by rope or ladder, zombies on other floors are not coming (they
    -- cannot climb); one that reaches our floor some other way ends the refuge.
    -- Every zombie, on every floor: a climb must know who waits where it ends.
    snap.allZeds = snap.zeds
    local refuge = ctl.refuge
    if refuge and snap.me.z ~= refuge.z then ctl.refuge, refuge = nil, nil end
    if refuge then
        local kept = {}
        for _, z in ipairs(snap.zeds) do
            if z.z == snap.me.z then kept[#kept + 1] = z end
        end
        snap.zeds = kept
    end
    local proof = ctl.fight.arming and ctl.fight.arming.proof
    local arming = ctl.mode == "engaged" and (ctl.opts.swapWeapons or ctl.fight.armUntil)
    local s = Threat.assess(snap, ctl.model, ctl.memory, proof and proof.done and proof or nil, arming)
    ctl.snap, ctl.summary = snap, s
    if ctl.opts.decisionLog then logActivity(ctl, snap) end
    -- The tally of this session's encounters, the player's own and ZedWatch's (Score.lua): one line as each ends.
    local biting = false
    for _, z in ipairs(s.all) do
        if z.biting and z.dist < Score.AT_HAND then biting = true; break end
    end
    local health, wounds = Sense.body(player)
    ctl.score = ctl.score or Score.new()
    if Score.note(ctl.score, t, { engaged = #s.engaged, auto = ctl.mode == "engaged", health = health, wounds = wounds, biting = biting,
        kills = ctl.fight.kills or 0 }) then
        log(ctl, "score", Score.line(ctl.score))
    end
    -- Zombies the steering bends around (standing ones close by).
    local obstacles = {}
    for _, z in ipairs(s.all) do
        if not z.down and z.dist < 4 then obstacles[#obstacles + 1] = { x = z.x, y = z.y } end
    end
    ctl.motor.obstacles = obstacles
    calibrate(ctl, player, snap, t)
    ctl.activity = Sense.activity(player, ctl, t)
    if ctl.mode == "armed" then
        local d = Trigger.evaluate({
            level = s.level, minTtc = s.minTtc, engaged = #s.engaged, coverage = s.coverage,
            enclosure = s.enclosure,
            endurance = snap.me.endurance, activity = ctl.activity,
            sinceReclaim = ctl.reclaimT and (t - ctl.reclaimT) or nil,
        }, ctl.opts)
        ctl.assist, ctl.reason = d.assist, d.reason
        if d.engage then Controller.engage(ctl, player, d.reason) end
        if ctl.assist and ctl.opts.hud and t - (ctl.adviceT or -1e9) > 1.0 then
            ctl.advice = Tactics.choose(ctl, player, snap, s, t, true)
            ctl.adviceT = t
        end
    end
    -- Getting into a car, or driving the one it is in, is the player's: control goes back to them. (Taken while seated in
    -- one at rest, it stays: Tactics.carStep.)
    local car = player:getVehicle()
    if ctl.mode == "engaged" and car and (ctl.outOfCar or not car:isStopped()) then
        Controller.release(ctl, player, ctl.outOfCar and "entered a vehicle" or "driving")
    end
    ctl.outOfCar = car == nil
    if ctl.mode == "engaged" then
        local before = ctl.tactic
        Tactics.decide(ctl, player, snap, s, t)
        ctl.used = ctl.used or {}
        ctl.used[ctl.tactic] = true
        if ctl.opts.decisionLog and ctl.tactic ~= before then
            log(ctl, string.format("tactic %s -> %s: %s (pursuers %d, nearest %.1f, contact in %.1fs)", tostring(before), tostring(ctl.tactic),
                tostring(ctl.planWhy or ctl.gaitReason or ""), #s.engaged, math.min(s.nearestEngaged, 999), math.min(s.minTtc, 999)))
        end
    end
    if ctl.opts.debug then
        local line = string.format("%s/%s/%s level=%s pursuers=%d nearest=%.1f ttc=%.1f %s", ctl.mode,
            tostring(ctl.tactic), ctl.moving and ctl.gait or "stop", Threat.LEVEL_NAME[s.level], #s.engaged,
            math.min(s.nearestEngaged, 999), math.min(s.minTtc, 999), tostring(ctl.gaitReason or ""))
        if line ~= ctl.lastDebug then
            ctl.lastDebug = line
            log(ctl, "debug", line, ctl.planWhy or "")
        end
    end
end

-- The zombies near, as far off as they are this frame.
local function atHand(ctl, player)
    local out = {}
    local px, py = player:getX(), player:getY()
    for _, e in ipairs(ctl.snap and ctl.snap.zeds or {}) do
        if e.dist < 4 and not e.id:isDead() then
            out[#out + 1] = { dist = Planner.dist(e.id:getX(), e.id:getY(), px, py), down = Sense.isDown(e.id), crawling = e.crawling, climbing = e.climbing }
        end
    end
    return out
end

-- Run `fn` and report, never die silently: a broken step must be visible in console.txt (every 5 s at most).
local function guarded(ctl, t, what, fn, ...)
    local ok, err = pcall(fn, ...)
    if ok then return end
    ctl.errors = (ctl.errors or 0) + 1
    if t - (ctl.lastErrorT or -1e9) > 5 then
        ctl.lastErrorT = t
        log(ctl, "error in " .. what .. " (" .. ctl.errors .. " so far):", tostring(err))
    end
end

function Controller.update(ctl, player)
    local t = Sense.now()
    -- How long a frame takes here (smoothed): what a plan in the making may take of one is a share of it.
    local stamp = getTimestampMs()
    if ctl.frameStamp then ctl.frameMs = (ctl.frameMs or 16) * 0.8 + math.min(200, stamp - ctl.frameStamp) * 0.2 end
    ctl.frameStamp = stamp
    checkReclaim(ctl, player, t)
    if t - (ctl.flushT or -1e9) >= 1 then
        ctl.flushT = t
        guarded(ctl, t, "writing the log", Log.flush)
    end
    -- A broken weapon's parts are noted as they fall, whoever has the controls, and their marks kept true.
    if t - (ctl.watchT or -1e9) >= Controller.THINK_INTERVAL / 2 then
        ctl.watchT = t
        guarded(ctl, t, "watching the weapon", Tactics.watchParts, ctl, player, t)
    end
    if ctl.salvage and #ctl.salvage.parts > 0 and t - (ctl.pruneT or -1e9) >= 1 then
        ctl.pruneT = t
        guarded(ctl, t, "keeping the marks", Tactics.prune, ctl)
    end
    -- A moment the fight reflex leaves to the planner is thought about sooner.
    if t - ctl.lastThinkT >= (ctl.thinkSoon and Controller.THINK_INTERVAL / 2 or Controller.THINK_INTERVAL) then
        ctl.lastThinkT, ctl.thinkSoon = t, false
        guarded(ctl, t, "think step", think, ctl, player, t)
    end
    if ctl.mode == "engaged" and player:getVehicle() then
        -- In a car (Tactics.carStep) a plan is still made a slice a frame, but nothing moves, runs or strikes from a seat.
        if ctl.planning then
            local choice = Tactics.planStep(ctl)
            if choice then ctl.plan = choice end
        end
    elseif ctl.mode == "engaged" then
        local share = Tactics.SLICE_SHARE / (ctl.planning and ctl.fight.arming and 2 or 1)
        Fight.armStep(ctl, t, math.max(2, (ctl.frameMs or 16) * share))
        -- A plan being made goes on a slice a frame, and takes over when it is done.
        if ctl.planning then
            local choice = Tactics.planStep(ctl, share)
            if choice then
                ctl.plan = choice
                if ctl.opts.debug or ctl.opts.decisionLog then log(ctl, "plan: " .. choice.kind .. " " .. choice.why) end
                Tactics.noteRest(ctl)
            end
        end
        local gait = ctl.moving and ctl.gait or ctl.holdGait or "walk"
        if gait == "sprint" and ctl.tactic == "evade" and ctl.routeGoal then
            local endurance, allowed = Sense.sprintStatus(player)
            if not allowed or endurance <= Rules.sprintLimit(ctl.opts.minSprintEndurance) then
                gait = ctl.snap and ctl.snap.me.canRun == false and "walk" or "run"
                ctl.gait, ctl.routeGait = gait, gait
            end
        end
        -- A running vault can trip the survivor; walk over fences unless a zombie is so close
        -- that the slower vault is the bigger risk.
        if (gait == "run" or gait == "sprint") and ctl.snap and Gait.vaultRisk(ctl.snap.me, gait) > 0
            and (ctl.summary and ctl.summary.minTtc or 1e9) > 2.5 and Motor.fenceAhead(player) then
            gait = "walk"
        end
        -- Sprinting into a tree square always trips the survivor; jog through trees. So does sprinting into a zombie.
        if gait == "sprint" and (Motor.treeAhead(player) or Gait.clear(gait, atHand(ctl, player)) ~= gait) then gait = "run" end
        Motor.applyGait(player, gait)
        if ctl.moving then
            local status = Motor.update(ctl.motor, player)
            if status ~= "working" then ctl.moving = false end
        end
        watchBlocked(ctl, player, t)
        doorsBehind(ctl, player, t)
        Fight.frame(ctl, player, t)
        -- Debug: every player state change, to see what puts the survivor on the ground.
        if ctl.opts.debug then
            local state = player:getCurrentStateName()
            if state ~= ctl.lastState then
                local nearest = ctl.summary and ctl.summary.nearest or 999
                log(ctl, string.format("state %s -> %s bump=%s fall=%s gait=%s nearest=%.1f", tostring(ctl.lastState), tostring(state),
                    tostring(player:getBumpType()), tostring(player:getBumpFallType()), tostring(gait), math.min(nearest, 999)))
                ctl.lastState = state
            end
        end
    end
end

return Controller
