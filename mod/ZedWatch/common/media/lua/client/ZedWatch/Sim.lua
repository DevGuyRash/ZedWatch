-- ZedWatch close-combat world: a hermetic model of the engine's combat. Pure Lua over plain
-- tables, no game API, no decisions of its own.
--
-- A world holds the survivor and the zombies near it and advances in steps of DT seconds by
-- the rules of a Rules profile (Rules.lua is the single source of truth for every timing and
-- reach used here). Callers start the survivor's actions on it; the zombies act by
-- themselves: they walk and, within lunge range, lunge at the survivor, start a bite once in
-- reach, have it decided and landed on the engine's schedule, reel from hits and shoves, get
-- up, and climb in through windows. The same world serves:
--   planning  Brain plays each candidate move forward on a copy of the present (Sim.play);
--   testing   the arena runs whole fights in it with Brain in the loop (Sim.world, Sim.act,
--             Sim.step, Sim.observe), and future tests and features can do the same.
-- Deterministic unless given a random source (`rng`, arena only): then the dice the profile
-- leaves to chance (knock-downs, falls) are rolled, and actions start up to `jitter` seconds
-- late. Without one, chance resolves to the profile's own worst case.
--
-- State (built by Brain.state from what Sense or the arena sees):
--   me   = { x, y, fx, fy (facing), lx, ly (where it looks: its body follows the facing at the
--            pace of what it does, Sim's `turned`; default the facing), busy (s until free),
--            guard (s of a guarding strike left), shoving (that strike is a shove), floorUntil
--            (s a strike aimed at the floor still keeps the body from turning), idleFrom (when it
--            came to stand idle, so negative), moving, walk, run, sprint (tiles/s) }
--   zeds = { { x, y, speed, crawling, downLeft, staggerLeft, staggerKind, climbLeft, noticeIn,
--              seen, health, biteAt (s since its bite started), outcome, pauseAt, pauseFor } }
--          slowPace: the slow end of how it comes on (tiles/s, measured; nil: as the Sim moves
--          it): planning counts a blow timed for its arrival only if it lands at that end too
--          pauseAt/pauseFor/pauseAround (tests): the first time it comes within pauseAt tiles
--          it stops coming for pauseFor seconds, as a zombie finding its way round something
--          does, meanwhile going pauseAround radians round the survivor, then comes on
--   prof = { range, minRange, damage (per hit), hits, angle, unarmed, endurance, and the
--            timing of its strikes (Rules.timing): swing, hitAt, hitEarly, floorSwing,
--            floorHitAt, shove, shoveHitAt (seconds from the engine starting the move) }
--   shoveKnock = chance a shove knocks the zombie down (before the profile's knockdown share)
-- Actions: { kind = "swing"|"shove"|"stomp"|"ambush"|"engage"|"move"|"wait", target = index,
--            x, y, speed, dur, triggered (a strike fired as its zombie came into reach) }.

local Rules = require "ZedWatch/Rules"

local Sim = {}

local sqrt, floor = math.sqrt, math.floor

Sim.DT = 0.1
Sim.HORIZON = 2.0
Sim.DOWN_SECONDS = 6       -- a zombie we knock down stays down (measured about 7 s, getting up included)

local function dist(ax, ay, bx, by)
    local dx, dy = ax - bx, ay - by
    return sqrt(dx * dx + dy * dy)
end
Sim.dist = dist

-- A new world from `state` under rules `R` (default: the doom profile).
-- opts: { rng = function() -> [0, 1), jitter = seconds an action may start late (rolled),
--         latency = seconds every action starts late (planning: the profile's latency), horizon }
function Sim.world(state, R, opts)
    R = R or Rules.doom
    opts = opts or {}
    local m0 = state.me
    local w = {
        R = R, prof = Sim.timed(state.prof, R), t = 0, H = opts.horizon or Sim.HORIZON, shoveKnock = state.shoveKnock or 0,
        rng = opts.rng, jitter = opts.jitter or 0, latency = opts.latency or 0,
        me = {
            x = m0.x, y = m0.y, fx = m0.fx or 1, fy = m0.fy or 0,
            -- `free`: committed until then (a strike, a shove, a stomp, recoiling, falling);
            -- `till`: the current action's own end (moves, holds, ambushes are interruptible).
            free = m0.busy or 0, till = m0.busy or 0, guard = m0.guard or 0, shoving = m0.shoving or false, floor = false,
            -- Where it looks (lx, ly) as of lookT: from there it turns after the facing, not at
            -- all until a strike aimed at the floor is over (floorUntil).
            lx = m0.lx or m0.fx or 1, ly = m0.ly or m0.fy or 0, lookT = 0, floorUntil = m0.floorUntil or 0,
            -- Carrying on an earlier turn until carryUntil, up to carryAngle farther off (setFacing).
            carryUntil = 0, carryAngle = 0,
            -- When it comes (came) to stand idle: once free, or as given, or long ago.
            idleFrom = ((m0.busy or 0) > 0 and m0.busy) or m0.idleFrom or -math.huge,
            moving = m0.moving or false, vx = 0, vy = 0, go = 0, stopAt = 0,
            walk = m0.walk or 1.9, run = m0.run or 3.7, sprint = m0.sprint or 4.6,
        },
        zs = {},
        out = { bites = 0, firstBite = nil, kills = 0, damage = 0, value = 0, killValue = 0, stun = 0, knock = 0,
            reels = 0, lunge = false, crowd = 0, effort = 0, progress = 0, danger = 0, moved = 0, bumps = 0, falls = 0,
            dead = false },
        x0 = m0.x, y0 = m0.y,
    }
    for i, z in ipairs(state.zeds) do Sim.add(w, z, i) end
    return w
end

-- When zombie z's attack, from its start, does what (the engine's clocks, a crawler's its own:
-- Rules): its outcome is decided, its bite lands, and it is over (after a hit, or a miss).
local function schedule(R, z)
    if z.crawling then return R.crawlerReact, R.crawlerReact, R.crawlerAgain, R.crawlerAgain end
    return R.biteDecide, R.biteLand, R.biteDone, R.biteFailDone
end

-- How long after its start z's attack lands its bite.
local function landsAt(R, z)
    local _, land = schedule(R, z)
    return land
end

-- Add a zombie to the world (fields as in the state's zeds). Returns it.
function Sim.add(w, z, i)
    i = i or (#w.zs + 1)
    local biteT0, outcome, landed
    if z.biteAt then
        biteT0 = w.t - z.biteAt
        if z.outcome and z.outcome ~= "start" then outcome = z.outcome end
        if outcome == "interrupted" then outcome = "fail" end
        landed = outcome == "success" and z.biteAt >= landsAt(w.R, z)
    end
    w.zs[i] = {
        x = z.x, y = z.y, speed = z.speed or 0.6, crawling = z.crawling or false,
        down = z.downLeft or 0, stagger = z.staggerLeft or 0, staggerKind = z.staggerKind or "hit",
        climb = z.climbLeft or 0, notice = z.noticeIn or 0, seen = z.seen or 1, health = z.health or 1,
        biteT0 = biteT0, outcome = outcome, landed = landed or false, dead = false, i = i, stateT = w.t,
        pauseAt = z.pauseAt, pauseFor = z.pauseFor or 0, pauseAround = z.pauseAround or 0, pause = 0, paused = false,
        slowPace = z.slowPace,
        -- Distance to the survivor, kept current at the end of every step (and between steps,
        -- when actions start, nothing has moved since).
        d = dist(z.x, z.y, w.me.x, w.me.y),
    }
    return w.zs[i]
end

-- Does a chance come true? Rolled with a random source; otherwise only a certainty does.
local function chance(w, p)
    if p <= 0 then return false end
    if p >= 1 then return true end
    return w.rng ~= nil and w.rng() < p
end

local function standing(z)
    return not z.dead and z.down <= 0 and not z.crawling and z.climb <= 0
end
Sim.standing = standing

-- The nearest standing zombie within maxD tiles of (x, y) (default: the survivor; between
-- steps, the kept distances answer that without recomputing them).
function Sim.nearestStanding(w, maxD, x, y)
    local zs = w.zs
    local best, bestD
    if not x then
        for i = 1, #zs do
            local z = zs[i]
            local d = z.d
            if d <= maxD and (not bestD or d < bestD) and standing(z) then best, bestD = z, d end
        end
        return best, bestD
    end
    for i = 1, #zs do
        local z = zs[i]
        if standing(z) then
            local d = dist(z.x, z.y, x, y)
            if d <= maxD and (not bestD or d < bestD) then best, bestD = z, d end
        end
    end
    return best, bestD
end

-- How far (radians) the survivor's look turns toward its facing from time a to b, at the pace
-- of what it is doing then (as the engine turns the body, IsoGameCharacter.shouldBeTurning):
-- not at all during a strike aimed at the floor, the profile's turnRate during any other
-- strike, a recoil or a move, and standing idle, after the wait of a body just come to
-- stand (idleWait, or idleWaitAbout when it is more than turnAround off: it turns about),
-- turnIdleRate (all measured: Rules.MEASURED); and not at all while carrying on an earlier
-- turn (setFacing). `gap`: how far off the look is at a.
local function turned(w, a, b, gap)
    local me, R = w.me, w.R
    local total, t = 0, a
    local function span(untilT, rate)
        if t < b and untilT > t then
            local e = untilT < b and untilT or b
            total = total + (e - t) * rate
            t = e
        end
    end
    span(me.carryUntil, 0)
    span(me.floorUntil, 0)
    span(me.free, R.turnRate)
    local idleFrom = me.idleFrom
    if me.moving then
        span(me.stopAt, R.turnRate)
        idleFrom = math.max(me.stopAt, me.free)
    end
    local wait = (gap - total > R.turnAround) and R.idleWaitAbout or R.idleWait
    span(idleFrom + (wait or 0), 0)
    span(math.huge, R.turnIdleRate or R.turnRate)
    return total
end

-- Where the survivor looks at time t: its animated body and twist (the engine's look, which
-- decides the guard, a blow's cone and the side a bite comes from) close on the facing
-- (`turned`) from where they were at lookT. Carrying on an earlier turn (setFacing), it may be
-- as much as carryAngle farther off until carryUntil, the worst the game has shown; `base`:
-- without that.
local function lookAt(w, t, base)
    local me = w.me
    local fx, fy, lx, ly = me.fx, me.fy, me.lx, me.ly
    local c = lx * fx + ly * fy
    local gap = math.acos(c > 1 and 1 or (c < -1 and -1 or c))
    local left = gap - turned(w, me.lookT, t, gap)
    if not base and t < me.carryUntil then left = math.min(math.pi, math.max(0, left) + me.carryAngle) end
    if left <= 0 then return fx, fy end
    -- The facing turned back by what is left, toward the side the look is on.
    local s = (fx * ly - fy * lx) >= 0 and 1 or -1
    local cs, sn = math.cos(left), s * math.sin(left)
    return fx * cs - fy * sn, fx * sn + fy * cs
end
Sim.lookAt = lookAt

-- Seconds until the guard covers a zombie `angle` radians off where the survivor looks: the
-- look closes on it at the profile's turnRate until it is inside the guard's cone.
function Sim.turnTime(R, angle)
    return math.max(0, angle - math.acos(R.guardDot)) / R.turnRate
end

-- Take the look up to time t, before what the survivor does changes its pace from then on.
local function rebase(w, t)
    local me = w.me
    if t > me.lookT then
        me.lx, me.ly = lookAt(w, t, true)
        me.lookT = t
    end
end

-- Would turning to face (nx, ny), the survivor looking (lx, ly), make its body carry on an
-- earlier turn first? The engine keeps a turn animation's own rotation for a while
-- (AnimationPlayer.interpolateBodyAngle's deferred rotation): a body still turning about (its
-- look over turnAboutGoesOn off the facing it turns to) whose facing jumps to the other side
-- of its look turns on away from it first.
local function startsCarry(w, lx, ly, nx, ny)
    local me, R = w.me, w.R
    if (R.turnCarry or 0) <= 0 then return false end
    local c = lx * me.fx + ly * me.fy
    local off = math.acos(c > 1 and 1 or (c < -1 and -1 or c))
    return off > R.turnAboutGoesOn and (lx * me.fy - ly * me.fx) * (lx * ny - ly * nx) < 0
end

-- Turn to face (nx, ny) at time t: the look goes on from where it has got to, gaining
-- nothing on the new facing for the profile's turnCarry when its body carries on an earlier
-- turn first, and up to turnCarryAngle farther off meanwhile (both measured: Rules.MEASURED).
local function setFacing(w, nx, ny, t)
    local me, R = w.me, w.R
    rebase(w, t)
    if startsCarry(w, me.lx, me.ly, nx, ny) then
        me.carryUntil, me.carryAngle = t + R.turnCarry, R.turnCarryAngle or 0
    end
    me.fx, me.fy = nx, ny
end

local function face(w, z, t)
    local me = w.me
    local dx, dy = z.x - me.x, z.y - me.y
    local d = math.sqrt(dx * dx + dy * dy)
    if d > 1e-6 then setFacing(w, dx / d, dy / d, t or w.t) end
end

-- Stop moving at time t (standing idle from then, or once free).
local function halt(w, t)
    local me = w.me
    rebase(w, t)
    if me.moving then me.idleFrom = math.max(t, me.free) end
    me.moving, me.vx, me.vy, me.engage = false, 0, 0, nil
end

-- Stop at time t inside the current step where the survivor has got to by then: positions
-- are kept at the step's start, and once stopped the step's own move does not run. (Actions
-- start before that move, so it is never counted twice.)
local function standAt(w, t)
    local me = w.me
    if me.moving and t > w.t then
        local run = math.min(t, me.stopAt) - math.max(w.t, me.go)
        if run > 0 then
            me.x, me.y = me.x + me.vx * run, me.y + me.vy * run
            w.out.moved = w.out.moved + run
        end
    end
    halt(w, t)
end

local STRIKES = { swing = true, shove = true, stomp = true }

-- Not committed: the survivor can start something now (moving never commits; a strike
-- commits from the moment it is pressed, even while the engine has not started it yet).
function Sim.isFree(w)
    if w.late and STRIKES[w.late.a.kind] then return false end
    return w.t >= w.me.free - 1e-9
end

-- The current action has run its course too: a plan's next action may start.
function Sim.ready(w)
    return w.t >= math.max(w.me.free, w.me.till) - 1e-9
end

-- A weapon profile with its strikes timed (Rules.timing's fields), as a new table: fields the
-- profile carries are kept; missing ones come from its weapon type under rules R, and when
-- only a swing time is given (learned in game, or a bare table) the blow is scaled to it.
local TIMES = { "swing", "hitAt", "hitEarly", "floorSwing", "floorHitAt", "shove", "shoveHitAt" }

function Sim.timed(prof, R)
    local complete = true
    for _, k in ipairs(TIMES) do if prof[k] == nil then complete = false; break end end
    if complete then return prof end   -- worlds never change their profile: no copy needed
    local p = {}
    for k, v in pairs(prof) do p[k] = v end
    local t = Rules.timing({ weaponType = p.weaponType, unarmed = p.unarmed }, R or Rules.doom)
    local scale = (p.swing and not p.hitAt) and p.swing / t.swing or 1
    for _, k in ipairs({ "hitAt", "hitEarly", "floorSwing", "floorHitAt" }) do
        if p[k] == nil then p[k] = t[k] * scale end
    end
    for _, k in ipairs({ "swing", "shove", "shoveHitAt" }) do
        if p[k] == nil then p[k] = t[k] end
    end
    return p
end

local function timingOf(w) return w.prof end

-- Where zombie z is (its distance d from us now) at time `at` within the current step: one
-- that is closing in keeps closing at its pace, up to a body's width (positions are kept at
-- the step's start, and a lunging zombie covers a quarter tile in a step). One that will stop
-- at the step's start instead, to bite (in reach, having watched us long enough) or to find
-- its way round, stays where it is, as the zombies' own step below keeps it.
local function distAt(w, z, d, at)
    local R = w.R
    if z.dead or z.biteT0 or z.stagger > 0 or z.notice > 0 or z.pause > 0 or z.climb > 0 or (z.down > 0 and not z.crawling) then return d end
    if d <= (z.crawling and R.crawlerReach or R.biteReach) and z.seen >= R.seenToBite then return d end
    if z.pauseAt and not z.paused and d <= z.pauseAt then return d end
    local v = z.speed
    if not z.crawling and d <= R.lungeRange and v < R.lungeSpeed then v = R.lungeSpeed end
    local closer = d - v * (at - w.t)
    return closer > R.bodyGap and closer or (d < R.bodyGap and d or R.bodyGap)
end

-- A weapon blow's reach on a zombie on the floor: a little further than on a standing one.
function Sim.floorReach(prof, R)
    return prof.range - R.rangeMargin + 0.1
end

-- The least dot with where the survivor looks that a strike of `kind` ("swing", "shove" or
-- "stomp") takes a zombie at (Rules.engine.proneCone): the weapon's MinAngle, bare hands' for
-- a shove or a stomp, divided by proneCone for a zombie on the floor.
function Sim.cone(R, prof, kind, prone)
    local c = kind == "swing" and (prof.angle or 0.7) or R.shoveCone
    return prone and c / R.proneCone or c
end

-- Would a strike of `kind` pressed now find its zombie, `gap` radians off where the survivor
-- looks, inside its cone (Sim.cone)? Turned to it at the press, the look closes on it at the
-- profile's turnRate until the blow lands, at its soonest (hitEarly), once `carry` seconds of
-- an earlier turn carried on (setFacing) are over; a blow aimed at the floor must find it
-- there as it is pressed, and the body does not turn during it.
function Sim.inCone(R, prof, kind, prone, gap, carry)
    local turn = 0
    if not prone then
        local tm = Sim.timed(prof, R)
        turn = R.turnRate * math.max(0, (kind == "swing" and tm.hitEarly or tm.shoveHitAt) - (carry or 0))
    end
    return math.cos(math.max(0, gap - turn)) >= Sim.cone(R, prof, kind, prone) - 1e-9
end

-- How far (radians) zombie z is off where the survivor looks at time t (default: now).
function Sim.lookGap(w, z, t)
    local me = w.me
    local dx, dy = z.x - me.x, z.y - me.y
    local d = sqrt(dx * dx + dy * dy)
    if d < 1e-6 then return 0 end
    local lx, ly = lookAt(w, t or w.t)
    local c = (dx * lx + dy * ly) / d
    return math.acos(c > 1 and 1 or (c < -1 and -1 or c))
end

-- Would a strike of `kind` pressed at zombie z at time t (default: now) land in its cone
-- (Sim.inCone)? Counting an earlier turn carried on then (setFacing), or the one turning to z
-- would start: the look gains nothing meanwhile, up to turnCarryAngle farther off.
function Sim.strikeLands(w, z, kind, prone, t)
    local me, R = w.me, w.R
    t = t or w.t
    local gap = Sim.lookGap(w, z, t)
    local carry = math.max(0, me.carryUntil - t)
    local dx, dy = z.x - me.x, z.y - me.y
    local d = sqrt(dx * dx + dy * dy)
    if carry <= 0 and d > 1e-6 then
        local lx, ly = lookAt(w, t, true)
        if startsCarry(w, lx, ly, dx / d, dy / d) then
            carry = R.turnCarry
            gap = math.min(math.pi, gap + (R.turnCarryAngle or 0))
        end
    end
    return Sim.inCone(R, w.prof, kind, prone, gap, carry)
end

-- Does a strike pressed at time t find zombie z where the engine looks for a target as it
-- starts (CombatManager.calculateAttackVars): within `reach` then, and inside a cone `cone`
-- of where the survivor looks then?
local function pressFinds(w, z, t, reach, cone)
    local me = w.me
    local dx, dy = z.x - me.x, z.y - me.y
    local d0 = sqrt(dx * dx + dy * dy)
    if distAt(w, z, d0, t) > reach then return false end
    if d0 < 1e-6 then return true end
    local lx, ly = lookAt(w, t)
    return (dx * lx + dy * ly) / d0 >= cone - 1e-9
end

-- Start action `a` now (or at time `at` within the current step: an action the engine
-- answered late, pressed at `pressed`). A strike at a zombie that is gone becomes a short
-- hold.
function Sim.act(w, a, at, pressed)
    local R, me, out, t = w.R, w.me, w.out, at or w.t
    local prof = timingOf(w)
    if (w.jitter > 0 and w.rng) or w.latency > 0 then
        -- The engine answers late: the action only starts after a delay.
        local late = w.latency + ((w.jitter > 0 and w.rng) and w.rng() * w.jitter or 0)
        if late > 1e-6 then
            -- A strike or an ambush stops the survivor and turns it to its zombie as it is
            -- pressed (Motor.strike, Motor.face); the look follows from then, standing idle
            -- until the engine starts the strike. Planning without dice, the look at its worst
            -- whenever the engine answers: still for the wait a body come to stand takes before
            -- it turns (while the engine has not answered), then at a strike's pace, the slower.
            local z = a.target and w.zs[a.target] or nil
            if (STRIKES[a.kind] or a.kind == "ambush") and z and not z.dead then
                standAt(w, t); face(w, z, t)
                if not w.rng and STRIKES[a.kind] then
                    local c = me.lx * me.fx + me.ly * me.fy
                    local about = math.acos(c > 1 and 1 or (c < -1 and -1 or c)) > R.turnAround
                    local waitEnd = me.idleFrom + ((about and R.idleWaitAbout or R.idleWait) or 0)
                    me.floorUntil = math.max(me.floorUntil, math.min(waitEnd, t + late))
                    me.free = math.max(me.free, t + late)
                end
            end
            w.late = { a = a, at = t + late, pressed = t }; me.till = t + late; return
        end
    end
    pressed = pressed or t
    w.ambush = nil
    local z = a.target and w.zs[a.target] or nil
    if (a.kind == "swing" or a.kind == "shove" or a.kind == "stomp" or a.kind == "ambush" or a.kind == "engage")
        and (not z or z.dead) then
        a = { kind = "wait", dur = 0.2 }
    end
    -- A press that finds zombie z within `reach` and `cone` as the engine starts the strike:
    -- planning without dice, also had it answered at once (the look turned least).
    local function finds(reach, cone)
        return pressFinds(w, z, t, reach, cone) and (w.rng ~= nil or pressFinds(w, z, pressed, reach, cone))
    end
    -- Bare hands stomp only on a zombie on the floor that the press finds within the stomp's
    -- reach and the look's cone; otherwise they shove, standing (calculateAttackVars).
    if a.kind == "stomp" and not ((z.down > 0 or z.crawling) and finds(R.stompReach, Sim.cone(R, prof, "stomp", true))) then
        a = { kind = "shove", target = a.target, triggered = a.triggered }
    end
    if a.kind == "swing" then
        -- The press aims the blow at the floor only at a zombie on it that it finds there: in
        -- reach and in the cone of where the survivor looks as it starts (the facing turns to
        -- the zombie at once, the look after it). Otherwise the blow is a standing one, which
        -- no zombie on the floor takes.
        local floor = (z.down > 0 or z.crawling) and finds(Sim.floorReach(prof, R), Sim.cone(R, prof, "swing", true))
        standAt(w, t); face(w, z, t)
        local hitAt = floor and prof.floorHitAt or prof.hitAt
        if w.rng and not floor and prof.hitEarly < hitAt then
            -- The engine rolls each swing's speed: the blow lands somewhere in its window.
            hitAt = prof.hitEarly + w.rng() * (hitAt - prof.hitEarly)
        end
        me.free = t + (floor and prof.floorSwing or prof.swing)
        me.till, me.idleFrom = me.free, me.free
        -- It guards from the press until the swing is over, unless aimed at the floor (and then
        -- the body does not turn either).
        me.guard = floor and 0 or me.free
        me.floor, me.shoving = floor, false
        if floor then me.floorUntil = me.free end
        -- `early`: the soonest the blow could have landed (pressed and answered at once, the
        -- fastest roll). Planning without dice, a blow counts only if it reaches then too.
        w.pending = { t = t + hitAt, kind = "swing", z = z, floor = floor,
            early = (not w.rng and not floor) and math.min(t + hitAt, pressed + prof.hitEarly) or nil,
            slow = not a.triggered and Sim.slowAt(w) or nil }
        out.effort = out.effort + (prof.endurance or 0.01)
    elseif a.kind == "shove" then
        -- A shove guards as a swing does (by the shove flag), and voids a share of side bites
        -- too. Turned toward its zombie, it hits whatever is in its cone and reach when it
        -- lands (see resolve).
        standAt(w, t); face(w, z, t)
        me.free, me.floor, me.shoving = t + prof.shove, false, true
        me.guard, me.idleFrom = me.free, me.free
        me.till = me.free
        -- `early`: when it would have landed answered at once; planning without dice, the look
        -- must have come round by then too.
        w.pending = { t = t + prof.shoveHitAt, kind = "shove", z = z, slow = not a.triggered and Sim.slowAt(w) or nil,
            early = (not w.rng) and pressed + prof.shoveHitAt or nil }
        out.effort = out.effort + (prof.endurance or 0.01) * 0.5
    elseif a.kind == "stomp" then
        standAt(w, t); face(w, z, t)
        me.free, me.guard, me.floor, me.shoving = t + R.stompTime, 0, true, false
        me.floorUntil, me.idleFrom = me.free, me.free
        me.till = me.free
        w.pending = { t = t + R.stompHit, kind = "stomp", z = z }
        out.effort = out.effort + (prof.endurance or 0.01)
    elseif a.kind == "ambush" then
        -- Hold still facing it; the blow starts the moment it would land inside reach and the
        -- cone of where the survivor looks (see the trigger in Sim.step).
        standAt(w, t); face(w, z, t)
        w.ambush = z
        me.till = t + (a.dur or 1.2)
    elseif a.kind == "engage" then
        -- Walk at it (steering to where it is) and strike the moment it is in reach.
        rebase(w, t)
        w.ambush, me.engage, me.engageSpeed = z, z, a.speed or me.walk
        me.go = me.moving and t or t + R.moveStart
        me.moving, me.stopAt, me.guard = true, 1e9, 0
        me.till = t + (a.dur or w.H)
    elseif a.kind == "move" then
        local dx, dy = a.x - me.x, a.y - me.y
        local d = math.sqrt(dx * dx + dy * dy)
        me.guard, me.engage = 0, nil
        if d > 1e-6 then
            me.vx, me.vy = dx / d * a.speed, dy / d * a.speed
            setFacing(w, dx / d, dy / d, t)
            me.go = me.moving and t or t + R.moveStart
            me.stopAt = me.go + d / a.speed
            me.moving = true
        end
        me.till = t + (a.dur or w.H)
        if a.speed > me.run * 0.9 then out.effort = out.effort + 0.02 * math.min(a.dur or w.H, 2) end
    else
        standAt(w, t)
        local n = Sim.nearestStanding(w, 6)
        if n then face(w, n, t) end
        me.till = t + (a.dur or 0.2)
    end
end

-- A blow landing at `at` stops z's bite only if the bite has not (nearly) landed.
local function interrupts(w, z, at)
    return not z.biteT0 or at < z.biteT0 + landsAt(w.R, z) - w.R.timing
end

-- Sooner is better: a blow or a kill counts less the later it lands in the horizon.
local function soon(w, at)
    return 1 - 0.4 * math.min(1, math.max(0, at or 0) / w.H)
end

local biteStep -- (below)

-- What a blow does a zombie `d` tiles off, the k-th in its hit list (Rules.damage, Rules
-- .rangeDel): the weapon profile's damage is a first target's at damageAt (the doom reach's
-- edge, where a planned blow lands), so a blow landing nearer does less and a later target a
-- k-th of the first's.
local function blowDamage(w, d, k)
    local prof, R = w.prof, w.R
    local maxRange = prof.maxRange or prof.range
    local at = prof.damageAt or (prof.range - R.rangeMargin)
    return prof.damage * R.damage * Rules.rangeDel(d, maxRange) / Rules.rangeDel(at, maxRange) / (k or 1)
end

-- The damage a floor blow (bare-handed, a stomp) does zombie z, `d` tiles off. A crawler's
-- head is toward the survivor, whom it faces, and a head hit does three times the damage: the
-- share of the formula a kill takes (Rules.damage, measured on standing zombies, where no blow
-- hits the head by aim) is not taken off it. In the lab's traces a blow on it did at least what
-- the formula says of it: all 18 crowbar blows killed a crawler, and 6 of 8 axe blows (the other
-- two were a leg hit, a twentieth of the damage, and one of 1.01 times the formula's).
function Sim.floorBlow(w, z, d)
    if w.prof.unarmed then return w.R.stompDamage end
    local dmg = blowDamage(w, d, 1)
    if z.crawling then dmg = dmg / w.R.damage end
    return dmg * math.max(w.R.floorBonus, w.prof.critMultiplier or 0)
end

local function hit(w, z, dmg, standingHit, at)
    if z.dead then return end
    local out = w.out
    -- A blow too late to stop a bite under way does not stop it, even one that kills: the
    -- bite is settled on its own schedule first (blows are resolved at the start of a step,
    -- bites later in it, so a bite due just before the blow would otherwise be lost).
    if z.biteT0 and not z.landed and not interrupts(w, z, at) then biteStep(w, z, w.t, z.biteT0 + landsAt(w.R, z) + 1e-6) end
    local dealt = math.min(dmg, math.max(z.health, 0))
    out.damage = out.damage + dealt
    out.value = out.value + dealt * soon(w, at)
    z.health = z.health - dmg
    if z.health <= 1e-6 then
        z.dead = true
        out.kills = out.kills + 1
        out.killValue = out.killValue + soon(w, at)
        return
    end
    if standingHit then
        -- It reels from the blow's moment: the zombies' step below takes the whole step off,
        -- so what the blow is into the step is added back.
        z.stagger, z.staggerKind, z.stateT = math.max(z.stagger, w.R.hitReaction + (at - w.t)), "hit", at
        if interrupts(w, z, at) then z.biteT0, z.outcome, z.landed = nil, nil, false end
        local d = dist(z.x, z.y, w.me.x, w.me.y)
        if d > 1e-6 then
            z.x = z.x + (z.x - w.me.x) / d * w.R.hitPush
            z.y = z.y + (z.y - w.me.y) / d * w.R.hitPush
        end
        out.stun = out.stun + 1
    end
end

-- Planning (no dice), each zombie with a slow end to how it comes on (slowPace) as a strike
-- starts: a blow counts on one only if it would be in reach coming that slowly too (at none,
-- if it was in reach then), as a plan must work at both ends. Not kept for a strike an ambush
-- or a close-in fires as a zombie comes into reach (it fires only once it is there), nor with
-- dice (the arena), where the world knows how each zombie comes.
function Sim.slowAt(w)
    if w.rng then return nil end
    local slow
    for _, z in ipairs(w.zs) do
        if z.slowPace and not z.dead then
            slow = slow or { t = w.t }
            slow[z] = { d = z.d, v = z.slowPace }
        end
    end
    return slow
end

-- Coming on at the slow end, would z (`s`: as a strike started at `from`) be within `reach`
-- at time `at`?
local function slowReaches(s, from, at, reach)
    return not s or s.d - s.v * math.max(0, at - from) <= reach
end

local function resolve(w, p)
    local R, me, prof, out = w.R, w.me, w.prof, w.out
    if p.kind == "swing" then
        if p.floor then
            -- Its zombie still on the floor, in reach and in the look's cone (which has not
            -- turned since the press) as the blow lands.
            local z = p.z
            local dx, dy = z.x - me.x, z.y - me.y
            local d0 = math.sqrt(dx * dx + dy * dy)
            local lx, ly = lookAt(w, p.t)
            local dz = distAt(w, z, d0, p.t)
            if not z.dead and (z.down > 0 or z.crawling) and dz <= Sim.floorReach(prof, R)
                and (d0 < 1e-6 or (dx * lx + dy * ly) / d0 >= Sim.cone(R, prof, "swing", true) - 1e-9) then
                hit(w, z, Sim.floorBlow(w, z, dz), false, p.t)
            end
            return
        end
        -- Every standing zombie in the weapon's cone around where the survivor looks, between
        -- MinRange and MaxRange when the blow lands, nearest first, up to MaxHitcount;
        -- planning, also when it could have landed soonest (the look turned less by then).
        local list = {}
        local reach = prof.range - R.rangeMargin
        local cone = Sim.cone(R, prof, "swing", false)
        local lx, ly = lookAt(w, p.t)
        local ex, ey = lx, ly
        if p.early then ex, ey = lookAt(w, p.early) end
        for _, z in ipairs(w.zs) do
            if standing(z) then
                local dx, dy = z.x - me.x, z.y - me.y
                local d0 = math.sqrt(dx * dx + dy * dy)
                local d = distAt(w, z, d0, p.t)
                local dEarly = p.early and distAt(w, z, d0, p.early) or d
                local slow = p.slow and p.slow[z]
                if d0 > 1e-6 and d >= R.swingMinReach and d <= reach and dEarly >= R.swingMinReach and dEarly <= reach
                    and slowReaches(slow, p.slow and p.slow.t, p.t, reach)
                    and (dx * lx + dy * ly) / d0 >= cone - 1e-9 and (dx * ex + dy * ey) / d0 >= cone - 1e-9 then
                    list[#list + 1] = { z = z, d = d }
                end
            end
        end
        table.sort(list, function(a, b) return a.d < b.d end)
        -- Planning without dice, only the nearest is counted on unless the rules allow more (doom
        -- does not): a second zombie in the cone is hit only if it is in reach at that very moment.
        local maxHits = (w.rng or R.multiHit) and (prof.hits or 1) or 1
        for k = 1, math.min(#list, maxHits) do hit(w, list[k].z, blowDamage(w, list[k].d, k), true, p.t) end
    elseif p.kind == "shove" then
        -- The nearest standing zombie in the shove's cone (around where the survivor looks)
        -- and reach as it lands; planning, the look also as it could have landed soonest.
        local best, bestD
        local lx, ly = lookAt(w, p.t)
        local ex, ey = lx, ly
        if p.early then ex, ey = lookAt(w, p.early) end
        for _, o in ipairs(w.zs) do
            if standing(o) then
                local dx, dy = o.x - me.x, o.y - me.y
                local d0 = math.sqrt(dx * dx + dy * dy)
                local d = distAt(w, o, d0, p.t)
                local slow = p.slow and p.slow[o]
                if d >= R.shoveTooClose and d <= R.shoveReach and slowReaches(slow, p.slow and p.slow.t, p.t, R.shoveReach)
                    and (d0 < 1e-6 or ((dx * lx + dy * ly) / d0 >= R.shoveCone - 1e-9 and (dx * ex + dy * ey) / d0 >= R.shoveCone - 1e-9))
                    and (not bestD or d < bestD) then
                    best, bestD = o, d0
                end
            end
        end
        if best then
            -- A bite it is too late to stop lands first, from where the zombie stood (as for
            -- blows): the push comes after.
            if best.biteT0 and not best.landed and not interrupts(w, best, p.t) then
                biteStep(w, best, w.t, best.biteT0 + landsAt(R, best) + 1e-6)
            end
            local knock = w.shoveKnock * R.knockdown
            out.stun = out.stun + 1
            if w.rng then
                if chance(w, knock) then best.down, best.stateT = Sim.DOWN_SECONDS + (p.t - w.t), p.t end
            else
                out.knock = out.knock + knock
            end
            best.stagger, best.staggerKind, best.stateT = math.max(best.stagger, R.shoveStagger + (p.t - w.t)), "shove", p.t
            if interrupts(w, best, p.t) then best.biteT0, best.outcome, best.landed = nil, nil, false end
            if bestD > 1e-6 then
                best.x = best.x + (best.x - me.x) / bestD * R.shovePush
                best.y = best.y + (best.y - me.y) / bestD * R.shovePush
            end
        end
    elseif p.kind == "stomp" then
        local z = p.z
        if not z.dead and (z.down > 0 or z.crawling) and dist(z.x, z.y, me.x, me.y) <= R.stompReach then
            hit(w, z, R.stompDamage, false, p.t)
        end
    end
end

-- What covers zombie z's bite landing at time `at` (AttackState): "front" when a strike not
-- aimed at the floor is under way and z is in front of where the survivor looks then, "side"
-- when that strike is a shove and z is on a side of it, else nil.
local function covers(w, z, at)
    local me, R = w.me, w.R
    if me.guard <= at or me.floor then return nil end
    local dx, dy = z.x - me.x, z.y - me.y
    local d = math.sqrt(dx * dx + dy * dy)
    if d < 1e-6 then return "front" end
    local lx, ly = lookAt(w, at)
    local dot = (dx * lx + dy * ly) / d
    if dot > R.guardDot then return "front" end
    if me.shoving and dot >= R.behindDot then return "side" end
    return nil
end

-- Does the guard void z's bite? It must cover the bite from when its clips say it lands
-- (`land`) to the latest it may (the profile's biteLate on): from the front, or from a side
-- of a shove when the engine's roll voids it (the profile's share of that chance).
local function guarded(w, z, land)
    local early, late = covers(w, z, land), covers(w, z, land + (w.R.biteLate or 0))
    if early == "front" and late == "front" then return true end
    return early ~= nil and late ~= nil and chance(w, w.R.shoveSide * (w.R.shoveSideShare or 0))
end

-- Our position at time tau inside the current step (positions are kept at its end).
local function meAt(w, tau, t1)
    local me = w.me
    if not me.moving and me.stopAt <= tau then return me.x, me.y end
    local back = math.max(0, math.min(t1, me.stopAt) - math.max(tau, me.go))
    return me.x - me.vx * back, me.y - me.vy * back
end

-- Zombies on the survivor (IsoGameCharacter.getSurroundingAttackingZombies): within 0.9
-- tiles, upright, and lunging or biting. Three of them when a bite lands drag it down.
local function attackers(w)
    local me, R, n = w.me, w.R, 0
    for _, z in ipairs(w.zs) do
        if not z.dead and not z.crawling and z.climb <= 0 and z.down <= 0
            and (z.biteT0 or (z.stagger <= 0 and z.notice <= 0)) and dist(z.x, z.y, me.x, me.y) < 0.9 then
            n = n + 1
        end
    end
    return n
end

-- The survivor, put into a hit reaction at `at`, cannot act for `s` (a floor strike is cut short).
local function reels(w, at, s)
    local me = w.me
    halt(w, at)
    w.pending, w.ambush = nil, nil
    if me.floorUntil > at then me.floorUntil = at end
    me.free = math.max(me.free, at + s)
    me.till, me.guard, me.shoving, me.idleFrom = me.free, 0, false, me.free
end

-- A bite under way runs on the engine's schedule, whatever else happens to the zombie
-- meanwhile (a blow too late to stop it, a knock-down): its outcome is decided at the end of
-- the start clip, it lands part way into the success clip unless the guard voids it, and the
-- clip runs out. A crawler's attack takes hold at once, as the survivor's reaction to it shows,
-- and no guard is counted on against it: the engine skips a guarded attack when it checks for
-- the hit (AttackState.animEvent), but the reactions traced come before that check, and none of
-- the attacks traced met a guard.
function biteStep(w, z, t, t1)
    local R, me, out = w.R, w.me, w.out
    local reach = z.crawling and R.crawlerReach or R.biteReach
    local decides, lands, done, failDone = schedule(R, z)
    local decide = z.biteT0 + decides
    if not z.outcome and decide < t1 then
        local mx, my = meAt(w, math.max(decide, t), t1)
        z.outcome = dist(z.x, z.y, mx, my) <= reach and "success" or "fail"
        -- A crawler's attack that comes off puts the survivor into a hit reaction as it takes
        -- hold, wound or not.
        if z.crawling and z.outcome == "success" then
            out.reels = out.reels + 1
            reels(w, decide, R.crawlerReel)
        end
    end
    local land = z.biteT0 + lands
    if z.outcome == "success" and not z.landed and land < t1 then
        z.landed = true
        -- It misses a survivor out of its reach as it lands (a standing zombie's is longer
        -- than the one it decided from), and does nothing the guard covers.
        local mx, my = meAt(w, math.max(land, t), t1)
        local inReach = dist(z.x, z.y, mx, my) <= (z.crawling and R.crawlerLandReach or R.landReach)
        if inReach and (z.crawling and chance(w, R.crawlerWound) or not z.crawling and not guarded(w, z, land)) then
            out.bites = out.bites + 1
            if not out.firstBite then out.firstBite = math.max(0, land) end
            if attackers(w) >= R.dragDown then out.dead = true end
            -- Bitten, the survivor recoils and cannot act for a while.
            if not z.crawling then reels(w, land, R.recoil) end
        end
    end
    local over = z.biteT0 + (z.outcome == "fail" and failDone or done)
    if over < t1 then
        z.biteT0, z.outcome, z.landed = nil, nil, false
        if z.stagger <= 0 and z.down <= 0 then z.stateT = t1 end
    end
end

-- Advance the world one step of DT seconds.
function Sim.step(w)
    local R, me, prof, out = w.R, w.me, w.prof, w.out
    local t = w.t
    local dt = Sim.DT
    local t1 = t + dt
    if w.late and w.late.at < t1 then
        -- It starts when the engine got to it, not at the step's start.
        local a, j, l, at, pressed = w.late.a, w.jitter, w.latency, w.late.at, w.late.pressed
        w.late, w.jitter, w.latency = nil, 0, 0
        Sim.act(w, a, at, pressed)
        w.jitter, w.latency = j, l
    end
    -- An ambush (or engage) strikes the moment the blow would land inside reach, and inside the
    -- cone of where the survivor looks (Sim.inCone): as the game checks every frame, at that
    -- moment within the step, not at the step's start.
    local amb = w.ambush
    if amb and not amb.dead and t < me.till and Sim.isFree(w) then
        local d = dist(amb.x, amb.y, me.x, me.y)
        if amb.down > 0 or amb.crawling then
            -- A floor blow reaches a little further than a standing one (see resolve). We close
            -- in on it (engaging) and a crawler crawls at us: strike the moment it is in reach,
            -- and in the cone of where the survivor looks (the press must find it there).
            local kind = prof.unarmed and "stomp" or "swing"
            local reach = prof.unarmed and R.stompReach or Sim.floorReach(prof, R)
            local closing = (me.engage == amb and me.moving and t1 > me.go) and me.engageSpeed or 0
            if amb.crawling and amb.stagger <= 0 and amb.notice <= 0 and amb.pause <= 0 and not amb.biteT0 then closing = closing + amb.speed end
            local tau
            if d <= reach then tau = 0 elseif closing > 0 then tau = (d - reach) / closing end
            if tau and tau < dt and Sim.strikeLands(w, amb, kind, true, t + tau) then
                Sim.act(w, { kind = kind, target = amb.i }, t + tau)
            end
        elseif prof.unarmed then
            -- Bare hands: shove so that it lands as the zombie comes into reach.
            local v = amb.speed
            if d <= R.lungeRange and v < R.lungeSpeed then v = R.lungeSpeed end
            local closing = (amb.stagger > 0 or amb.notice > 0 or amb.pause > 0 or amb.biteT0) and 0 or v
            -- Pressed so that even the soonest answer finds it in reach.
            local lead, hi = (R.latency or 0) + timingOf(w).shoveHitAt, R.shoveReach - 0.05
            local tau
            if closing > 0 then tau = math.max(0, (d - closing * lead - hi) / closing)
            elseif d <= hi then tau = 0 end
            if tau and tau < dt and d - closing * tau >= R.shoveTooClose
                and Sim.strikeLands(w, amb, "shove", false, t + tau) then
                Sim.act(w, { kind = "shove", target = amb.i, triggered = true }, t + tau)
            end
        else
            local v = amb.speed
            if d <= R.lungeRange and v < R.lungeSpeed then v = R.lungeSpeed end
            local closing = (amb.stagger > 0 or amb.notice > 0 or amb.pause > 0) and 0 or v
            -- Where it will be when the blow lands: soonest (answered at once, the fastest
            -- roll) it must already be in reach; latest (latency, on average half the jitter,
            -- the slowest roll) not yet inside the blow's least reach.
            local tp = timingOf(w)
            local hi, lo = prof.range - R.rangeMargin - 0.05, R.swingMinReach + 0.05
            local latest = w.latency + w.jitter + tp.hitAt
            local tau
            if closing > 0 then tau = math.max(0, (d - closing * tp.hitEarly - hi) / closing)
            elseif d <= hi then tau = 0 end
            if tau and tau < dt then
                local at = d - closing * tau
                -- ... and the look come round far enough that the blow lands in its cone.
                if at - closing * tp.hitEarly <= hi + 1e-9 and at - closing * latest >= lo
                    and Sim.strikeLands(w, amb, "swing", false, t + tau) then
                    Sim.act(w, { kind = "swing", target = amb.i, triggered = true }, t + tau)
                end
            end
        end
    end
    if w.pending and w.pending.t < t1 then
        local p = w.pending
        w.pending = nil
        resolve(w, p)
    end
    if me.engage then
        local z = me.engage
        local dx, dy = z.x - me.x, z.y - me.y
        local d = math.sqrt(dx * dx + dy * dy)
        if z.dead or d < 0.3 then
            halt(w, t)
        else
            me.vx, me.vy = dx / d * me.engageSpeed, dy / d * me.engageSpeed
            setFacing(w, dx / d, dy / d, t)
        end
    end
    if me.moving and t1 > me.go then
        local stop, go = me.stopAt, me.go
        local run = (t1 < stop and t1 or stop) - (t > go and t or go)
        if run > 0 then
            me.x, me.y = me.x + me.vx * run, me.y + me.vy * run
            out.moved = out.moved + run
            -- Moving into a standing zombie bumps us to a halt, and maybe over.
            local n = Sim.nearestStanding(w, R.bumpReach, me.x, me.y)
            if n and n.stagger <= 0 and (n.x - me.x) * me.vx + (n.y - me.y) * me.vy > 0 then
                out.bumps = out.bumps + 1
                halt(w, t1)
                w.pending, w.ambush = nil, nil
                local fall
                if w.rng then fall = chance(w, R.bumpFall) else fall = R.bumpFall > 0 end
                if fall then out.falls = out.falls + 1 end
                me.free = t1 + (fall and R.fallTime or R.bumpTime)
                me.till, me.guard, me.idleFrom = me.free, 0, me.free
            end
        end
        if t1 >= me.stopAt then halt(w, me.stopAt) end
    end
    -- The zombies.
    local close = 0
    local mx, my = me.x, me.y
    local biteReach, crawlerReach, seenToBite = R.biteReach, R.crawlerReach, R.seenToBite
    local lungeRange, lungeSpeed, bodyGap = R.lungeRange, R.lungeSpeed, R.bodyGap
    local zs = w.zs
    for i = 1, #zs do
        local z = zs[i]
        if not z.dead then
            if z.biteT0 then biteStep(w, z, t, t1) end
            local dx, dy = z.x - mx, z.y - my
            local d = sqrt(dx * dx + dy * dy)
            if z.climb > 0 then
                z.climb = z.climb - dt
                if z.climb <= 0 then z.stateT = t1 end
                if z.climb <= R.windowLungeLead and d < R.windowLunge then out.lunge = true end
            elseif z.down > 0 and not z.crawling then
                z.down = z.down - dt
                if z.down <= 0 then z.stateT = t1 end
            else
                if z.down > 0 then z.down = z.down - dt end
                if z.stagger > 0 then
                    z.stagger = z.stagger - dt
                    if z.stagger <= 0 then z.stateT = t1 end
                elseif z.notice > 0 then
                    z.notice = z.notice - dt
                elseif z.pause > 0 then
                    -- finding its way round: it comes no nearer for now, going round the
                    -- survivor as far as its way round takes it
                    if z.pauseAround ~= 0 and z.pauseFor > 0 then
                        local turn = z.pauseAround * math.min(dt, z.pause) / z.pauseFor
                        local c, sn = math.cos(turn), math.sin(turn)
                        z.x, z.y = mx + dx * c - dy * sn, my + dx * sn + dy * c
                        dx, dy = z.x - mx, z.y - my
                    end
                    z.pause = z.pause - dt
                    if z.pause <= 0 then z.stateT = t1 end
                elseif z.pauseAt and not z.paused and not z.biteT0 and d <= z.pauseAt then
                    z.paused, z.pause, z.stateT = true, z.pauseFor, t1
                else
                    z.seen = z.seen + dt
                    if z.biteT0 then
                        -- biting: it stands still
                    elseif d <= (z.crawling and crawlerReach or biteReach) and z.seen >= seenToBite then
                        z.biteT0, z.outcome, z.landed, z.stateT = t, nil, false, t
                    else
                        local v = z.speed
                        if not z.crawling and d <= lungeRange and v < lungeSpeed then v = lungeSpeed end
                        -- It closes in at its pace, up to a body's width from us.
                        local len, room = v * dt, d - bodyGap
                        if room < len then len = room end
                        if d > 1e-6 and len > 0 then
                            z.x = z.x - dx / d * len
                            z.y = z.y - dy / d * len
                            dx, dy = z.x - mx, z.y - my
                            d = sqrt(dx * dx + dy * dy)
                        end
                    end
                end
                if not z.crawling and d <= 0.9 then close = close + 1 end
            end
            z.d = d
        end
    end
    if close > out.crowd then out.crowd = close end
    w.t = t1
end

-- How soon zombie z could land a bite on a survivor standing at (x, y), from now.
function Sim.eta(w, z, x, y)
    local R = w.R
    if z.dead then return 1e9 end
    local d = dist(z.x, z.y, x, y)
    local reach = z.crawling and R.crawlerReach or R.biteReach
    local wait = math.max(z.stagger, z.climb, z.notice, z.pause, z.crawling and 0 or z.down)
    local decides, lands, done, failDone = schedule(R, z)
    if z.biteT0 then
        local into = w.t - z.biteT0
        if z.outcome == "fail" then
            wait = math.max(wait, failDone - into)
        elseif not z.landed and (z.outcome == "success" or d <= reach) then
            return math.max(0, (z.crawling and not z.outcome and decides or lands) - into)
        else
            wait = math.max(wait, done - into)
        end
    end
    local speed = z.speed
    if not z.crawling and d <= R.lungeRange and speed < R.lungeSpeed then speed = R.lungeSpeed end
    local approach = math.max(0, d - reach) / math.max(speed, 0.05)
    return wait + math.max(approach, R.seenToBite - z.seen) + (z.crawling and decides or lands)
end

-- Where things stand: the outcome so far, plus `danger` (how soon anything could bite; the
-- most urgent one counts `answered` of its weight when we are free in time to answer it),
-- `overload` (zombies coming too fast to answer one at a time) and `progress` toward
-- opts.goal.
function Sim.result(w, opts)
    opts = opts or {}
    local out = w.out
    local etas = {}
    for _, z in ipairs(w.zs) do
        if not z.dead then etas[#etas + 1] = Sim.eta(w, z, w.me.x, w.me.y) end
    end
    table.sort(etas)
    local freeIn = math.max(0, w.me.free - w.t)
    out.danger = 0
    for k, e in ipairs(etas) do
        local weight = math.exp(-e / 0.7)
        if k == 1 and freeIn + timingOf(w).shoveHitAt < e - 0.05 then weight = weight * (opts.answered or 0.15) end
        out.danger = out.danger + weight
    end
    out.nearestEta = etas[1] or 1e9
    -- Overload: zombies coming faster than a survivor standing here could answer them one
    -- at a time (a shove each, the first as soon as it is free), each counted by how soon it
    -- comes. Under doom an unanswered zombie is a bite. A survivor still on the move at the
    -- end is not standing and waiting for them, and is not counted.
    out.overload = 0
    if not w.me.moving then
        local R = w.R
        local tp = timingOf(w)
        local first = freeIn + R.latency + tp.shoveHitAt
        for k, e in ipairs(etas) do
            if first + (k - 1) * tp.shove > e - R.timing then out.overload = out.overload + math.exp(-e) end
        end
    end
    if opts.goal then
        local gx, gy = opts.goal.x - w.x0, opts.goal.y - w.y0
        local gl = math.sqrt(gx * gx + gy * gy)
        if gl > 1e-6 then out.progress = ((w.me.x - w.x0) * gx + (w.me.y - w.y0) * gy) / gl end
    end
    out.x, out.y = w.me.x, w.me.y
    return out
end

local HOLD = { kind = "wait", dur = Rules.engine.think }

-- Play `plan` (a list of actions) forward from `state` and return the outcome. The first
-- action starts at once; while the survivor is free, opts.control(w, nextAction, onThinkStep)
-- picks what starts (nil: hold). Without a control, the plan's actions start at think steps.
-- opts: { rules, horizon, goal, control, stopOnBite, answered, latency (default: the latest
-- the rules let the engine answer, latency + jitter; every action of ours starts that late) }.
function Sim.play(state, plan, opts)
    opts = opts or {}
    local R = opts.rules or Rules.doom
    local w = Sim.world(state, R, { horizon = opts.horizon, latency = opts.latency or ((R.latency or 0) + (R.jitter or 0)) })
    local step = 1
    local me, out, control, think = w.me, w.out, opts.control, R.think
    local H, stopOnBite = w.H - 1e-9, opts.stopOnBite
    -- Think steps fall every `every` world steps (or, if the think step is no multiple of
    -- the world's, whenever the time is a multiple of it).
    local every = think / Sim.DT
    if math.abs(every - floor(every + 0.5)) < 1e-9 then every = floor(every + 0.5) else every = nil end
    local k = 0
    while w.t < H do
        local t = w.t
        -- Free (Sim.isFree): not committed, and no strike waiting to start.
        local late = w.late
        local free, till = me.free, me.till
        if t >= free - 1e-9 and not (late and STRIKES[late.a.kind]) then
            local onTick = step == 1
            if not onTick then
                if every then onTick = k % every == 0 else onTick = math.abs(t / think - floor(t / think + 0.5)) < 1e-6 end
            end
            local ready = t >= (free > till and free or till) - 1e-9
            local planned = ready and plan[step] or nil
            local a
            if control then
                a = control(w, planned, onTick)
            elseif onTick then
                a = planned
            end
            if a then
                if a == plan[step] then step = step + 1 end
                Sim.act(w, a)
            elseif ready and onTick and not me.moving then
                -- Past the plan: hold, facing the nearest, until the next think step (the
                -- controller turns to face only when it thinks, not every frame).
                Sim.act(w, HOLD)
            end
        end
        Sim.step(w)
        k = k + 1
        if stopOnBite and out.bites > 0 then break end
    end
    return Sim.result(w, opts)
end

-- What a sensor sees of the world: entries shaped like Sense's snapshot entries, so decision
-- code reads a simulated fight exactly as it reads the game.
function Sim.observe(w)
    local me, R = w.me, w.R
    local entries = {}
    for _, z in ipairs(w.zs) do
        if not z.dead then
            local d = dist(z.x, z.y, me.x, me.y)
            local coming = z.notice <= 0 and z.stagger <= 0 and z.down <= 0 and z.climb <= 0 and z.pause <= 0
            local state = "WalkTowardState"
            if z.climb > 0 then state = "ClimbThroughWindowState"
            elseif z.down > 0 and not z.crawling then state = "ZombieOnGroundState"
            elseif z.stagger > 0 then state = z.staggerKind == "shove" and "StaggerBackState" or "ZombieHitReactionState"
            elseif z.biteT0 then state = "AttackState"
            elseif z.notice > 0 then state = "ZombieIdleState"
            elseif z.pause > 0 then state = "PathFindState"
            elseif not z.crawling and d <= R.lungeRange then state = "LungeState" end
            entries[#entries + 1] = {
                id = z.i, x = z.x, y = z.y, z = 0, dist = d, speed = z.speed, crawling = z.crawling,
                down = z.down > 0 and not z.crawling, climbing = z.climb > 0, staggered = z.stagger > 0,
                state = state, stateFor = w.t - (z.stateT or 0), health = z.health,
                seen = z.notice <= 0 and z.seen or 0, targetsMe = z.notice <= 0, engaged = true,
                biting = z.biteT0 ~= nil, outcome = z.biteT0 and (z.outcome or "start") or nil,
                -- How fast it closes in, as Sense measures it: the lunge speed once lunging.
                lunging = coming and not z.crawling and d <= R.lungeRange,
                approach = coming and ((not z.crawling and d <= R.lungeRange) and math.max(z.speed, R.lungeSpeed) or z.speed) or 0,
            }
        end
    end
    return entries
end

return Sim
