-- ZedWatch close-combat world: a hermetic model of the engine's combat. Pure Lua over plain
-- tables, no game API, no decisions of its own.
--
-- A world holds the survivor and the zombies near it and advances in steps of DT seconds by
-- the rules of a Rules profile (Rules.lua is the single source of truth for every timing and
-- reach used here). Callers start the survivor's actions on it; the zombies act by
-- themselves: they walk and, within lunge range, lunge at the survivor, start a bite once in
-- reach, have it decided and landed on the engine's schedule, reel from hits, shoves and the
-- survivor running into them, get up, and climb over fences and in through windows. The same
-- world serves:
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
--            strikeIn, shoveIn (s until a strike, and a shove, may be pressed again; default busy),
--            guard (s of a guarding strike left), shoving (that strike is a shove), floorUntil
--            (s a strike aimed at the floor still keeps the body from turning), idleFrom (when it
--            came to stand idle, so negative), carry (s its body may still carry on an earlier turn),
--            moving, vx, vy (under way, or setting off, its velocity: default standing), goIn (setting off, s
--            until it is under way), stopIn (s until it gets where it goes), gait (it moves at: 0 a walk, 1 a run,
--            2 a sprint; default as fast as its velocity is), bumpFor (s since it last bumped a zombie), bumps (how
--            many it had bumped by then, bumpAgain between none of them), walk, run, sprint (tiles/s; run no faster
--            than walk: it may not run) }
--   zeds = { { x, y, speed, crawling, downLeft, staggerLeft, staggerKind, noticeIn,
--              seen, health, biteAt (s since its bite started), outcome, pauseAt, pauseFor } }
--          climbs: what is left of its climb over a fence or in through a window (Rules.climbing), climbOf: which
--          one it is
--          fence: what it must climb to come straight at us (Sense.fence): { kind, x, y (a point where its climb starts),
--          nx, ny (a unit vector across it, away from where we are), lunges (false where the sandbox lets no climber
--          lunge: ZombiesFenceLunge) }: planning plays that it does, not knowing
--          what will become of its climb, and that it does not (opts.open)
--          mayStay: it may come as the Sim has it, or not at all (it has not noticed the survivor,
--          or stands off): planning plays both (opts.hold: it stays where it is)
--          lean, leanMost: as it lunges, how much farther off than a blow's reach its own place may be,
--          and how much nearer its nearest part may be (Rules.lean; default as most lean)
--          lunge: how fast it lunges (tiles/s; default the rules' lungeSpeed), hits: the blows it
--          has taken (Rules.hitWeight), takes, takesHead, takesLegs: the share of a blow its clothes
--          let through to its body, head and legs (default all), pose, hx, hy: how one on the
--          floor lies and where its head is toward (default: a crawler's toward the survivor, one
--          knocked down on its back, its head away from it)
--          slowPace: the slow end of how it comes on (tiles/s, measured; nil: as the Sim moves
--          it), slowLean: how it leans then (default none): planning counts a blow timed for its arrival
--          only if it lands at that end too
--          prone: whether it counts as on the floor now, as the game shows it (default: as the rules have it),
--          proneIn: falling and not on it yet, s until it is at the latest
--          kneels: it does though it is not down (it eats), until it notices
--          pauseAt/pauseFor/pauseAround/pauseWake (tests): the first time it comes within
--          pauseAt tiles it stops coming for pauseFor seconds, as a zombie finding its way round
--          something does, meanwhile going pauseAround radians round the survivor, then (or once
--          the survivor is within pauseWake tiles) comes on
--   prof = { range, minRange, crit (0..1: dice only), damage (per hit), hits (the most zombies a blow takes: the weapon's
--            MaxHitcount where the sandbox allows several, else one), shoveHits (a shove's), angle, unarmed, endurance, length (the
--            weapon's, which decides where its floor blow lands), stomp (a stomp's damage, bare-handed), and
--            the timing of its strikes (Rules.timing): swing, hitAt, hitEarly, floorSwing,
--            floorHitAt, floorHitEarly, shove, shoveHitAt (seconds from the engine starting the move), delay, floorDelay,
--            shoveDelay (from its end until the next may be pressed) }
--   shoveKnock = chance a shove knocks the zombie down (before the profile's knockdown share)
--   bumpBase = what the chance that a bump ends in a fall starts from (Rules.bumpBase)
--   sight = function(x0, y0, x1, y1): can a blow pass from the survivor to a zombie there (default: yes)
--   proneIgnore = how near in front a standing zombie keeps the press from aiming at the floor (tiles, 0
--                 or less: never; default the rules')
-- Actions: { kind = "swing"|"shove"|"stomp"|"ambush"|"engage"|"move"|"wait", target = index,
--            x, y, speed, dur, triggered (a strike fired as its zombie came into reach), near (an ambush or a
--            close-in strikes only where the next blow reaches the zombie too, as it reels), head (a close-in on
--            one on the floor goes on until the blow meets its head) }.

local Rules = require "ZedWatch/Rules"
local Model = require "ZedWatch/Model"
local Order = require "ZedWatch/Order"

local Sim = {}

local sqrt, floor = math.sqrt, math.floor

Sim.DT = 0.1
Sim.HORIZON = 2.0
Sim.AHEAD = math.cos(math.rad(45)) -- a move within this dot of the look needs no turning round
Sim.BACK = math.cos(math.rad(120))  -- ... and one under this dot of where the survivor is going is back, or nearly

local function dist(ax, ay, bx, by)
    local dx, dy = ax - bx, ay - by
    return sqrt(dx * dx + dy * dy)
end
Sim.dist = dist

-- The gait survivor `me` goes `speed` at: 0 a walk, 1 a run, 2 a sprint.
function Sim.gaitOf(me, speed)
    if me.run <= me.walk + 0.1 or speed <= (me.walk + me.run) / 2 then return 0 end
    return (me.sprint > me.run + 0.1 and speed > (me.run + me.sprint) / 2) and 2 or 1
end

-- A new world from `state` under rules `R` (default: the doom profile).
-- opts: { rng = function() -> [0, 1), jitter = seconds an action may start late (rolled),
--         latency = seconds every action starts late (planning: the profile's latency), horizon,
--         hold = zombies that may stay (mayStay) do,
--         lose = { radius, forget } (a world played long: a zombie kept beyond `radius` of the survivor for `forget` s has
--         lost it and stops coming, until it is within `radius` again: Rules.visionRadius, Rules.forget) }
function Sim.world(state, R, opts)
    R = R or Rules.doom
    opts = opts or {}
    local m0 = state.me
    local w = {
        R = R, prof = Sim.timed(state.prof, R), t = 0, H = opts.horizon or Sim.HORIZON, shoveKnock = state.shoveKnock or 0,
        rng = opts.rng, jitter = opts.jitter or 0, latency = opts.latency or 0, lose = opts.lose,
        me = {
            x = m0.x, y = m0.y, z = m0.z or 0, endurance = m0.endurance, fx = m0.fx or 1, fy = m0.fy or 0,
            -- `free`: committed until then (a strike, a shove, a stomp, recoiling, falling);
            -- `till`: the current action's own end (moves, holds, ambushes are interruptible).
            -- `strikeFrom`, `shoveFrom`: when the next strike, and a shove, may be pressed (the melee delay).
            free = m0.busy or 0, till = m0.busy or 0, strikeFrom = m0.strikeIn or m0.busy or 0,
            shoveFrom = m0.shoveIn or m0.strikeIn or m0.busy or 0, guard = m0.guard or 0, shoving = m0.shoving or false, floor = false,
            -- Where it looks (lx, ly) as of lookT: from there it turns after the facing, not at
            -- all until a strike aimed at the floor is over (floorUntil).
            lx = m0.lx or m0.fx or 1, ly = m0.ly or m0.fy or 0, lookT = 0, floorUntil = m0.floorUntil or 0,
            -- Carrying on an earlier turn until carryUntil, up to carryAngle farther off (setFacing).
            carryUntil = m0.carry or 0, carryAngle = (m0.carry or 0) > 0 and (R.turnCarryAngle or 0) or 0,
            -- When it comes (came) to stand idle: once free, or as given, or long ago.
            idleFrom = ((m0.busy or 0) > 0 and m0.busy) or m0.idleFrom or -math.huge,
            moving = m0.moving or false, vx = m0.moving and m0.vx or 0, vy = m0.moving and m0.vy or 0,
            go = (m0.goIn or 0) > 0 and m0.goIn or ((m0.moving and m0.vx) and -1 or 0),
            stopAt = (m0.moving and m0.vx) and (m0.stopIn or math.huge) or 0,
            walk = m0.walk or Model.playerPrior.walk, run = m0.run or Model.playerPrior.run, sprint = m0.sprint or Model.playerPrior.sprint,
            -- Its last bump (when, the how manieth of its row), until when that keeps it busy, and whom it bumps.
            bumpT = -(m0.bumpFor or math.huge), bumpN = m0.bumps or 0, bumpUntil = -math.huge, bumped = nil,
            -- From when it is on the run, and the ways it has gone lately (meAt).
            runsFrom = -math.huge, legs = { n = 0 },
        },
        zs = {}, sight = state.sight, proneIgnore = state.proneIgnore or R.proneIgnore,
        out = { bites = 0, firstBite = nil, kills = 0, damage = 0, value = 0, killValue = 0, stun = 0, knock = 0,
            reels = 0, lunge = false, crowd = 0, effort = 0, progress = 0, danger = 0, moved = 0, bumps = 0, falls = 0,
            dead = false },
        x0 = m0.x, y0 = m0.y, bumpBase = state.bumpBase or Rules.bumpBase(),
    }
    local me = w.me
    me.gait = m0.gait or (me.moving and Sim.gaitOf(me, sqrt(me.vx * me.vx + me.vy * me.vy)) or 0)
    for i, z in ipairs(state.zeds) do
        Sim.add(w, z, i)
        if opts.hold and z.mayStay then w.zs[i].notice = math.huge end
        if opts.open then w.zs[i].fence = nil end
    end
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

-- How long into its fall a knocked-down zombie (a state's) counts as on the floor, and how long before it
-- comes on again no more: as the rules have it, and as the game shows it now (`prone`).
function Sim.floorTimes(R, z)
    local falls, rises, down = math.min(R.fallStands, R.downFall), R.riseStands, z.downLeft or 0
    if z.prone == nil or down <= 0 or z.crawling then return falls, rises end
    if z.prone then return math.min(falls, R.down - down), math.min(rises, down - 1e-6) end
    if down > R.downGetUp then return R.down - down + (z.proneIn or 1e-6), rises end
    return falls, math.max(rises, down)
end

-- Zombie z climbs, `c` left of it (Rules.climbing): what is left of it (`climb`) as it lies on the floor (flops)
-- and as it no longer does (ups), as its hand is checked, at the soonest and the latest (with dice, at one moment
-- between them), and from when until when it comes on, and how fast.
local function climbs(w, z, c)
    local over, from, by = math.max(0, c.over), math.max(0, c.from or 0), math.max(0, c.by)
    z.climb, z.climbFor, z.flops, z.ups = over, over, c.over - c.flop, c.over - c.up
    z.comeFrom, z.comeBy, z.comePace = c.over - from, c.over - c.by, by > from and c.come / (by - from) or 0
    z.restBy, z.restPace = c.over - c.still, c.still > by and c.rest / (c.still - by) or 0
    z.hand, z.handTo = 0, 0
    if c.check and c.checkTo > 0 then
        z.hand, z.handTo = c.over - math.max(0, c.check), c.over - c.checkTo
        if w.rng then z.hand = z.hand - w.rng() * (z.hand - z.handTo); z.handTo = z.hand end
    end
end

-- Add a zombie to the world (fields as in the state's zeds). Returns it.
function Sim.add(w, z, i)
    i = i or (#w.zs + 1)
    local falls, rises = Sim.floorTimes(w.R, z)
    local biteT0, outcome, landed
    if z.biteAt then
        biteT0 = w.t - z.biteAt
        if z.outcome and z.outcome ~= "start" then outcome = z.outcome end
        if outcome == "interrupted" then outcome = "fail" end
        landed = outcome == "success" and z.biteAt >= landsAt(w.R, z)
    end
    w.zs[i] = {
        x = z.x, y = z.y, z = z.z or 0, speed = z.speed or 0.6, crawling = z.crawling or false, sprinter = z.class == Model.SPRINTER,
        down = z.downLeft or 0, falls = falls, rises = rises, kneels = z.kneels, stagger = z.staggerLeft or 0, staggerKind = z.staggerKind or "hit",
        climb = 0, flops = 0, ups = 0, hand = 0, climbOf = z.climbOf, fence = z.fence, notice = z.noticeIn or 0, seen = z.seen or 1, health = z.health or Rules.zombieHealth(w.R),
        lunge = z.lunge or w.R.lungeSpeed, lean = z.lean or w.R.lungeLean, leanMost = z.leanMost or w.R.leanMost, hits = z.hits or 0, takes = z.takes or 1, takesHead = z.takesHead or z.takes or 1,
        takesLegs = z.takesLegs or z.takes or 1, pose = z.pose, hx = z.hx, hy = z.hy,
        biteT0 = biteT0, outcome = outcome, landed = landed or false, dead = false, i = i, stateT = w.t,
        -- How much farther away it may be than it is kept, after a blow (hitPushMost).
        loose = 0,
        -- How long it goes on within the reach of its bite before it starts it (the engine looks once a frame).
        near = (w.rng and 2 * w.rng() or 1) * w.R.biteNear,
        pauseAt = z.pauseAt, pauseFor = z.pauseFor or 0, pauseAround = z.pauseAround or 0, pauseWake = z.pauseWake, pause = 0, paused = false,
        slowPace = z.slowPace, slowLean = z.slowLean or 0, stays = z.mayStay,
        -- Distance to the survivor, kept current at the end of every step (and between steps,
        -- when actions start, nothing has moved since).
        d = dist(z.x, z.y, w.me.x, w.me.y),
    }
    if z.climbs then climbs(w, w.zs[i], z.climbs) end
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

-- Does it lie on the floor, having come over a fence or in through a window?
local function flopped(z)
    return z.climb > z.ups and z.climb <= z.flops
end

-- Does zombie z count as on the floor (the engine's isProne): a crawler, one that kneels, one that climbing has laid
-- there, or one knocked down, from part way through its fall until part way through getting up (Sim.floorTimes)?
local function prone(w, z)
    return z.crawling or z.kneels or (z.down > z.rises and z.down <= w.R.down - z.falls) or flopped(z)
end
Sim.prone = prone

-- Is it meant to be struck on the floor: a crawler, one that kneels, one that climbing has laid there, or one
-- knocked down that is not yet rising?
local function floored(z)
    return z.crawling or z.kneels or z.down > z.rises or flopped(z)
end

-- Is it on its way over, where a blow may not pass?
local function comesOver(z)
    return z.climb > 0 and z.climb > z.flops
end

-- Does a standing strike take it: upright as the engine has it, though it may be falling or rising?
local function upright(w, z)
    return not z.dead and not comesOver(z) and not prone(w, z)
end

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
-- without that. (With w.turned, where it looks once it has come all the way round.)
local function lookAt(w, t, base)
    local me = w.me
    if w.turned then return me.fx, me.fy end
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

-- Would turning to face (nx, ny) from (fx, fy), the survivor looking (lx, ly), make its body carry on
-- an earlier turn first? The engine keeps a turn animation's own rotation for a while
-- (AnimationPlayer.interpolateBodyAngle's deferred rotation): a body still turning about (its
-- look over turnAboutGoesOn off the facing it turns to) whose facing jumps to the other side
-- of its look turns on away from it first.
function Sim.startsCarry(R, lx, ly, fx, fy, nx, ny)
    if (R.turnCarry or 0) <= 0 then return false end
    local c = lx * fx + ly * fy
    local off = math.acos(c > 1 and 1 or (c < -1 and -1 or c))
    return off > R.turnAboutGoesOn and (lx * fy - ly * fx) * (lx * ny - ly * nx) < 0
end

local function startsCarry(w, lx, ly, nx, ny)
    return Sim.startsCarry(w.R, lx, ly, w.me.fx, w.me.fy, nx, ny)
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

-- How long the survivor, setting off toward (nx, ny) at time t from standing, takes to get under way: longer
-- when it must turn round to go there.
local function setOff(w, nx, ny, t)
    local lx, ly = lookAt(w, t)
    return (lx * nx + ly * ny < Sim.AHEAD) and w.R.moveTurn or w.R.moveStart
end

-- Stop moving at time t (standing idle from then, or once free).
local function halt(w, t)
    local me = w.me
    rebase(w, t)
    if me.moving then me.idleFrom = math.max(t, me.free) end
    me.moving, me.vx, me.vy, me.engage, me.goal, me.gait = false, 0, 0, nil, nil, 0
end

-- How long (s) the survivor, under way, still goes on at its pace if it stops at time t inside the current
-- step: as far as it has got by then (positions are kept at the step's start), and the moment it takes to come
-- to a stand (measured: Rules.MEASURED), as far as it was going.
local function stopsIn(w, t)
    local me = w.me
    if not me.moving then return 0 end
    local run = math.max(0, math.min(t, me.stopAt) - math.max(w.t, me.go))
    if t > me.go then run = run + math.max(0, math.min(w.R.moveStop or 0, me.stopAt - t)) end
    return run
end

-- The way the survivor goes from `from` until t (meAt).
local function leg(w, from, t)
    local me, legs = w.me, w.me.legs
    -- (Those gone by are over.)
    if legs.n > 0 and legs[legs.n].till <= w.t then legs.n = 0 end
    legs.n = legs.n + 1
    local l = legs[legs.n]
    if not l then l = {}; legs[legs.n] = l end
    l.from, l.till, l.x, l.y, l.vx, l.vy = from, t, me.x, me.y, me.vx, me.vy
end

local function place(w, actor, x, y, player)
    if w.ground then return w.ground:move(actor, x, y, player) end
    actor.x, actor.y = x, y
    return true
end

local function advance(w, from, till)
    local me = w.me
    local run = till - from
    leg(w, from, till)
    if not place(w, me, me.x + me.vx * run, me.y + me.vy * run, true) then
        me.legs.n = me.legs.n - 1
        return false
    end
    w.out.moved = w.out.moved + run
    return true
end

-- Stop there: once stopped the step's own move does not run. (Actions start before that move, so it is never
-- counted twice.)
local function standAt(w, t)
    local me = w.me
    local run = stopsIn(w, t)
    if run > 0 then
        local from = math.max(w.t, me.go)
        advance(w, from, from + run)
    end
    halt(w, t)
end

-- Go on as it went until t, before what it does changes where it goes from then on (Actions start before the
-- step's own move, so it is never counted twice.)
local function goesOn(w, t)
    local me = w.me
    local from = math.max(w.t, me.go)
    local run = me.moving and math.min(t, me.stopAt) - from or 0
    local legs = me.legs
    for k = 1, legs.n do if legs[k].till > t then legs[k].till = t end end
    if run > 0 then
        advance(w, from, from + run)
    end
end

-- The survivor, on its way, sets off at t toward (nx, ny), or standing: when it is under way that way. Back the way it
-- came, or nearly, it comes to a stand first and turns (moveBack).
local function underWay(w, nx, ny, t)
    local me, R = w.me, w.R
    if not me.moving then return t + setOff(w, nx, ny, t) end
    local v = sqrt(me.vx * me.vx + me.vy * me.vy)
    if t > me.go and v > 1e-6 and me.vx * nx + me.vy * ny < Sim.BACK * v then
        local coast = math.max(0, math.min(R.moveStop or 0, me.stopAt - t))
        advance(w, t, t + coast)
        return t + R.moveBack
    end
    return math.max(t, me.go)
end

-- What `fn(w)` returns with the survivor where it would stand if it stopped now (a strike stops it).
function Sim.stopped(w, fn)
    local me = w.me
    local run = stopsIn(w, w.t)
    if run <= 0 then return fn(w) end
    local x, y, kept = me.x, me.y, {}
    me.x, me.y = x + me.vx * run, y + me.vy * run
    for i, z in ipairs(w.zs) do kept[i], z.d = z.d, dist(z.x, z.y, me.x, me.y) end
    local a, b = fn(w)
    me.x, me.y = x, y
    for i, z in ipairs(w.zs) do z.d = kept[i] end
    return a, b
end

local STRIKES = { swing = true, shove = true, stomp = true }

-- How near the line from (ax, ay) to (bx, by) comes to (0, 0).
local function nearest(ax, ay, bx, by)
    local dx, dy = bx - ax, by - ay
    local l2 = dx * dx + dy * dy
    local u = l2 > 1e-12 and -(ax * dx + ay * dy) / l2 or 0
    if u < 0 then u = 0 elseif u > 1 then u = 1 end
    local x, y = ax + dx * u, ay + dy * u
    return sqrt(x * x + y * y)
end

-- Is zombie z in the way of a survivor (IsoZombie.isSolidForSeparate): on its feet, and not reeling from a blow, unless
-- it is a sprinter (speedType 1), which reeling is as solid as ever.
local function solid(z)
    return standing(z) and not (z.stagger > 0 and z.staggerKind == "hit" and not z.sprinter)
end

-- The engine applies a fraction of the overlap to each pushable zombie's proposed position.
-- A solid biter or thumper can push a moving zombie aside without moving itself.
local function separate(w, dt)
    local zs, gap = w.zs, w.R.zombieGap
    local rule = Rules.facts.formulas["IsoMovingObject.separate"]
    local ticks = dt * w.frames
    local remains = 1 - 1 / rule[46]
    local one = 1 - remains ^ ticks
    local both = (1 - remains ^ (2 * ticks)) / (1 + remains)
    for i, a in ipairs(zs) do
        if solid(a) then
            for j = i + 1, #zs do
                local b = zs[j]
                local dx, dy = a.x - b.x, a.y - b.y
                if math.abs(dx) < gap and math.abs(dy) < gap and solid(b)
                    and math.abs((a.height or a.z) - (b.height or b.z)) <= rule[4] then
                    local d = sqrt(dx * dx + dy * dy)
                    if d < gap and (not w.ground or w.ground:unblocked(a, b)) then
                        if d == 0 then dx, dy = 1, 0 else dx, dy = dx / d, dy / d end
                        local pushA = not (a.biteT0 or a.thump)
                        local pushB = not (b.biteT0 or b.thump)
                        local overlap = gap - d
                        local amount = overlap * (pushA and pushB and both or one)
                        if pushA then
                            local x, y = a.x + dx * amount, a.y + dy * amount
                            place(w, a, x, y)
                        end
                        if pushB then
                            local move = pushA and amount * remains or amount
                            local x, y = b.x - dx * move, b.y - dy * move
                            place(w, b, x, y)
                        end
                    end
                end
            end
        end
    end
end

local bumpZombie -- (below)

-- How near zombie z must be for the survivor, on the run, to bump it: with dice, the engine's reach; planning, as near
-- as it may already do harm: its place is not known that well, nor how near it comes to bite.
local function bumpsFrom(w, z)
    local R = w.R
    if w.rng then return R.bumpReach end
    return R.bumpReach + R.rangeMargin + math.max(0, R.biteNearMost - R.biteNear) * (z.lunge > z.speed and z.lunge or z.speed)
end

-- The survivor, on the run at time t, has come within reach of zombie z, as near as d, `within` of them in all.
local function runsInto(w, t, z, d, within)
    local me, R, out = w.me, w.R, w.out
    local again = me.bumped ~= nil or t - me.bumpT < R.bumpAgain or me.gait == 2
    local n = again and me.bumpN + 1 or 0
    local fall = me.gait == 2 or within > 1 or (again and chance(w, Rules.bumpFall(w.bumpBase, n) * R.bumpFall))
    -- (Counted on only well inside the reach.)
    local sure = d < R.bumpReach - (w.rng and 0 or R.rangeMargin)
    if not fall and not sure then return end
    out.bumps = out.bumps + 1
    me.bumpT, me.bumpN, me.bumped = t, n, z
    if sure then bumpZombie(w, z, t) end
    -- What it was about is over.
    if w.late and STRIKES[w.late.a.kind] then w.late = nil end
    w.pending, w.ambush, me.engage, me.guard, me.shoving = nil, nil, nil, 0, false
    if fall then
        out.falls = out.falls + 1
        halt(w, t)
        me.bumpUntil, me.bumped = -math.huge, nil
        me.free = t + R.fallTime
        me.till, me.idleFrom = me.free, me.free
        return
    end
    -- It goes on as its body faces.
    rebase(w, t)
    local lx, ly = lookAt(w, t, true)
    me.fx, me.fy, me.lx, me.ly, me.carryUntil = lx, ly, lx, ly, t
    me.vx, me.vy = lx * R.bumpPace, ly * R.bumpPace
    me.bumpUntil = t + R.bumpTime
    me.go, me.stopAt = math.min(me.go, t), math.max(me.stopAt, me.bumpUntil)
    me.free = math.max(me.free, me.bumpUntil)
    me.till = math.max(me.till, me.free)
    me.strikeFrom, me.shoveFrom = math.max(me.strikeFrom, me.free), math.max(me.shoveFrom, me.free)
end

-- The survivor, on the run at time t, bumps what it has come within the two bodies' widths of, whichever way it goes
-- (Rules.engine.bumpReach): the zombie reels (bumpZombie), and the survivor goes on as its body faces, busy for
-- bumpTime, or falls: sprinting; with two within reach at once (it bumps the one and the other in turn, frame after
-- frame, and each in a row makes a fall likelier); or, its last bump not over for bumpAgain, with a chance
-- (Rules.bumpFall). Planning, how near they are is not known that well: a bump that only may come is worth nothing,
-- unless it would fell the survivor. A walk bumps nobody: it comes to a stand at one ahead of it.
local function bump(w, t)
    local me, R = w.me, w.R
    if me.gait == 0 then
        local v = sqrt(me.vx * me.vx + me.vy * me.vy)
        for _, z in ipairs(w.zs) do
            if standing(z) then
                local dx, dy = z.x - me.x, z.y - me.y
                local d = sqrt(dx * dx + dy * dy)
                if d <= R.bodyGap and dx * me.vx + dy * me.vy > 0.5 * d * v then halt(w, t); return end
            end
        end
        return
    end
    if t < me.runsFrom - 1e-9 then return end
    local within, new, nd = 0, nil, nil
    for _, z in ipairs(w.zs) do
        if solid(z) then
            local d = dist(z.x, z.y, me.x, me.y)
            if d < bumpsFrom(w, z) then
                within = within + 1
                if z ~= me.bumped and (not new or d < nd) then new, nd = z, d end
            end
        end
    end
    if new then runsInto(w, t, new, nd, within) end
end

-- The bump over at t, the survivor goes on to where it was going.
local function bumpOver(w, t)
    local me, g = w.me, w.me.goal
    me.bumped = nil
    if not g then halt(w, t); return end
    local dx, dy = g.x - me.x, g.y - me.y
    local d = sqrt(dx * dx + dy * dy)
    if d < 0.1 then halt(w, t); return end
    me.vx, me.vy = dx / d * g.speed, dy / d * g.speed
    me.stopAt = t + d / g.speed
    setFacing(w, dx / d, dy / d, t)
end

-- The survivor's own way in a step, from t until t1.
local function travel(w, t, t1)
    local me = w.me
    local from = t
    while me.moving and from < t1 - 1e-9 do
        if from >= me.stopAt - 1e-9 then halt(w, me.stopAt); return end
        bump(w, from)
        if not me.moving then return end
        local to = t1 < me.stopAt and t1 or me.stopAt
        local bumping = me.bumpUntil > from + 1e-9
        if bumping and me.bumpUntil < to then to = me.bumpUntil end
        if from < me.go - 1e-9 then
            -- Not under way yet; on the run, it bumps what is at hand all the same as soon as it runs.
            if me.go < to then to = me.go end
            if me.gait > 0 and me.runsFrom > from + 1e-9 and me.runsFrom < to then to = me.runsFrom end
        elseif to > from and not advance(w, from, to) then
            halt(w, from)
            return
        end
        if bumping and to >= me.bumpUntil - 1e-9 then bumpOver(w, me.bumpUntil) end
        from = to
    end
    if me.moving then
        if t1 >= me.stopAt - 1e-9 then halt(w, me.stopAt) else bump(w, t1) end
    end
end

-- Not committed: the survivor can start something now (moving never commits; a strike
-- commits from the moment it is pressed, even while the engine has not started it yet; one that
-- waits to be pressed does not).
function Sim.isFree(w)
    if w.late and STRIKES[w.late.a.kind] and w.t >= w.late.pressed - 1e-9 then return false end
    return w.t >= w.me.free - 1e-9
end

-- When a strike of `kind` may be pressed (the melee delay of the last one).
function Sim.readyAt(w, kind)
    return kind == "shove" and w.me.shoveFrom or w.me.strikeFrom
end

-- May it be pressed now?
function Sim.canPress(w, kind)
    return w.t >= Sim.readyAt(w, kind) - 1e-9
end

-- The current action has run its course too: a plan's next action may start.
function Sim.ready(w)
    return w.t >= math.max(w.me.free, w.me.till) - 1e-9
end

-- A weapon profile with its strikes timed (Rules.timing's fields), as a new table: fields the
-- profile carries are kept; missing ones come from its weapon type under rules R, and when
-- only a swing time is given (learned in game, or a bare table) the blow is scaled to it.
local TIMES = { "swing", "hitAt", "hitEarly", "floorSwing", "floorHitAt", "floorHitEarly", "shove", "shoveHitAt", "delay", "floorDelay", "shoveDelay" }

function Sim.timed(prof, R)
    local complete = true
    for _, k in ipairs(TIMES) do if prof[k] == nil then complete = false; break end end
    if complete then return prof end   -- worlds never change their profile: no copy needed
    local p = {}
    for k, v in pairs(prof) do p[k] = v end
    local t = Rules.timing({ weaponType = p.weaponType, unarmed = p.unarmed }, R or Rules.doom)
    local scale = (p.swing and not p.hitAt) and p.swing / t.swing or 1
    for _, k in ipairs({ "hitAt", "hitEarly", "floorSwing", "floorHitAt", "floorHitEarly" }) do
        if p[k] == nil then p[k] = t[k] * scale end
    end
    for _, k in ipairs({ "swing", "shove", "shoveHitAt", "delay", "floorDelay", "shoveDelay" }) do
        if p[k] == nil then p[k] = t[k] end
    end
    return p
end

local function timingOf(w) return w.prof end

-- How near zombie z comes, at pace v: one that has seen us long enough stops to bite as it has us in reach.
local function bitesFrom(R, z, v)
    if z.seen < R.seenToBite then return R.bodyGap end
    return math.max(R.bodyGap, (z.crawling and R.crawlerReach or R.biteReach) - v * z.near)
end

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
    if not z.crawling and d <= R.lungeRange and v < z.lunge then v = z.lunge end
    local closer, least = d - v * (at - w.t), bitesFrom(R, z, v)
    return closer > least and closer or (d < least and d or least)
end

-- Is zombie z coming at the survivor on its feet, near enough to lunge? Then its head leans toward it, and
-- the engine reaches a little farther for it (Rules.lean).
local function lunges(w, z)
    return z.d <= w.R.lungeRange and z.stagger <= 0 and z.notice <= 0 and z.pause <= 0 and not z.biteT0 and standing(z)
end

-- How zombie z, reeling from a blow (Rules.reelLean) or from a bump, leans.
local function reelLean(w, z)
    if z.stagger <= 0 or z.staggerKind == "shove" or not standing(z) then return 0, 0 end
    if z.staggerKind == "bump" then return w.R.bumpLean, w.R.bumpLeanMost end
    return Rules.reelLean(w.R.hitReaction - z.stagger, w.R)
end

-- How much farther off than a blow's reach zombie z's own place may be: it leans as it lunges, and again
-- as it reels from a blow.
function Sim.leanOf(w, z)
    if lunges(w, z) then return z.lean end
    return (reelLean(w, z))
end

-- ... and as the soonest next blow with this weapon (a Sim profile) at one just struck lands.
function Sim.nextLean(prof, R)
    local tm = Sim.timed(prof, R)
    local t = tm.swing + tm.delay + (R.latency or 0) + (R.jitter or 0)
    return t < R.hitReaction and (Rules.reelLean(t, R)) or 0
end

-- How far off zombie z's nearest part may be, its own place `d` tiles off (default: where it is now): the
-- nearest, which is what brings it inside a weapon's MinRange.
function Sim.nearestPart(w, z, d)
    local R = w.R
    d = d or z.d
    if lunges(w, z) then return d - z.leanMost end
    if z.biteT0 then return d - R.biteLeanMost[w.t - z.biteT0 >= R.biteDecide and "success" or "start"] end
    local _, most = reelLean(w, z)
    return d - most
end

-- Can a blow pass from the survivor to zombie z, where each is now?
local function sees(w, z)
    return (not w.ground or w.ground:melee(w.me, z)) and (not w.sight or w.sight(w.me.x, w.me.y, z.x, z.y))
end
Sim.sees = sees

-- A weapon blow's reach on a zombie on the floor: a little further than on a standing one.
Sim.floorReach = Rules.floorReach

-- How zombie z on the floor lies: its pose and where its head is toward, seen from a survivor to
-- whom it is toward (ux, uy).
local function lying(z, ux, uy)
    if z.hx then return z.pose or (z.crawling and "crawl") or "back", z.hx, z.hy end
    if z.crawling then return "crawl", -ux, -uy end
    return "back", ux, uy
end

-- Does the survivor (`me`: where it stands and faces) stand on zombie z, lying on the floor, by the engine's test
-- (Rules.pinReach): a point of its step, ahead of it along its facing, near enough one of the bones it looks for?
local function standsOn(R, me, z)
    local dx, dy = z.x - me.x, z.y - me.y
    local d = sqrt(dx * dx + dy * dy)
    local ux, uy = me.fx or 1, me.fy or 0
    if d > 1e-6 then ux, uy = dx / d, dy / d end
    local pose, hx, hy = lying(z, ux, uy)
    local bones = Rules.facts.poses[pose] or Rules.facts.poses.back
    local scale, n, ahead = R.modelScale, R.pinSamples, R.pinAhead
    for b = 1, #R.pinReach do
        local bone, r = bones[b], R.pinReach[b]
        local bx = z.x + (hx * bone[2] - hy * bone[3]) * scale
        local by = z.y + (hy * bone[2] + hx * bone[3]) * scale
        for k = 1, n do
            local px, py = me.x + me.fx * ahead * k / n - bx, me.y + me.fy * ahead * k / n - by
            if px * px + py * py < r * r then return true end
        end
    end
    return false
end
Sim.standsOn = standsOn

-- The farthest off a floor blow (bare-handed, a stomp) on zombie z, coming at it along (ux, uy), meets
-- its head or its body, or its head alone (Rules.floorPart's line, the pose's bones taken on its axis).
local function meets(prof, R, z, ux, uy, headOnly)
    local length = prof.unarmed and R.stompLength or (prof.length or Sim.LENGTH) + R.floorLength
    local pose, hx, hy = lying(z, ux, uy)
    local bones = Rules.facts.poses[pose] or Rules.facts.poses.back
    local c, sn = hx * ux + hy * uy, hx * uy - hy * ux
    local best = 0
    for i, bone in ipairs(bones) do
        if bone[1] == "head" or (bone[1] ~= "legs" and not headOnly) then
            local along = bone[2] * R.modelScale
            local side, r = along * sn, R.boneReach[i]
            if side * side < r * r then
                local far = length + sqrt(r * r - side * side) - along * c
                if far > best then best = far end
            end
        end
    end
    return best
end

-- The farthest off a floor blow on zombie z meets its head or its body, coming at it along (ux, uy):
-- beyond it, it hits the legs, for a twentieth of the damage, or nothing; and within the strike's own reach.
function Sim.floorReachOf(prof, R, z, ux, uy)
    local reach = prof.unarmed and R.stompReach or Sim.floorReach(prof, R)
    return math.min(reach, math.max(0.3, meets(prof, R, z, ux, uy) - R.rangeMargin))
end

-- The same for its head, which takes three times as much; nil when that cannot be met from there.
Sim.HEAD_NEAREST = 0.05
function Sim.headReachOf(prof, R, z, ux, uy)
    local reach = prof.unarmed and R.stompReach or Sim.floorReach(prof, R)
    local far = math.min(reach, meets(prof, R, z, ux, uy, true) - R.rangeMargin)
    return far >= Sim.HEAD_NEAREST and far or nil
end

-- A weapon's length when its own is not known: the item script's default.
Sim.LENGTH = 0.4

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
    if distAt(w, z, d0, t) > reach or not sees(w, z) then return false end
    if d0 < 1e-6 then return true end
    local lx, ly = lookAt(w, t)
    return (dx * lx + dy * ly) / d0 >= cone - 1e-9
end

-- How near the nearest part of the nearest standing zombie is that a press at time t finds (in reach and
-- cone of where the survivor looks: the weapon's, or bare hands' for a shove or a stomp, `hand`), or nil when
-- it finds none.
local function standingFound(w, t, hand)
    local R, prof, me = w.R, w.prof, w.me
    hand = hand or prof.unarmed
    local cone = Sim.cone(R, prof, hand and "shove" or "swing", false)
    local range = hand and R.shoveReach + R.rangeMargin or prof.range
    local lx, ly, best
    for _, z in ipairs(w.zs) do
        if upright(w, z) then
            local dx, dy = z.x - me.x, z.y - me.y
            local d0 = sqrt(dx * dx + dy * dy)
            local d = distAt(w, z, d0, t)
            local near = Sim.nearestPart(w, z, d)
            if d <= range + Sim.leanOf(w, z) and (not best or near < best) then
                if not lx then lx, ly = lookAt(w, t) end
                if (d0 < 1e-6 or (dx * lx + dy * ly) / d0 >= cone - 1e-9) and sees(w, z) then best = near end
            end
        end
    end
    return best
end

-- Does the press at time t pass over whatever lies on the floor, a standing zombie with a target near in
-- front of the survivor (CombatManager.shouldIgnoreProneZombies)?
local function ignoresProne(w, t)
    local me, range = w.me, w.proneIgnore
    if range <= 0 then return false end
    local lx, ly
    for _, z in ipairs(w.zs) do
        if z.notice <= 0 and upright(w, z) then
            local dx, dy = z.x - me.x, z.y - me.y
            local d0 = sqrt(dx * dx + dy * dy)
            if Sim.nearestPart(w, z, distAt(w, z, d0, t)) <= range then
                if not lx then lx, ly = lookAt(w, t) end
                if dx * lx + dy * ly >= 0 then return true end
            end
        end
    end
    return false
end

-- May a strike pressed at time t (`hand`: a shove or a stomp) be aimed at the floor at all: no standing zombie
-- for it to take instead, and none near in front?
local function floorOpen(w, t, hand)
    return not ignoresProne(w, t) and standingFound(w, t, hand) == nil
end
Sim.floorOpen = floorOpen

-- The zombie on the floor that a blow aimed at it takes, of those within `reach` and `cone` of where the
-- survivor looks at time t: the engine's first (MeleeTargetComparator), one getting up before a crawler
-- before the others, the nearest of its kind. `taken`: ones already hit.
local function floorFirst(w, t, reach, cone, taken)
    local best, bestRank, bestD
    for _, z in ipairs(w.zs) do
        if not z.dead and prone(w, z) and not (taken and taken[z]) and pressFinds(w, z, t, reach, cone) then
            local rank = z.crawling and 1 or (z.down <= w.R.downGetUp and 0 or 2)
            local d = dist(z.x, z.y, w.me.x, w.me.y)
            if not best or rank < bestRank or (rank == bestRank and d < bestD) then best, bestRank, bestD = z, rank, d end
        end
    end
    return best
end

-- The zombie on the floor that a strike of `kind` pressed at time t would be aimed at (a shove, then, is a
-- stomp), whatever it is meant for, or nil when it is a standing one.
local function floorAim(w, t, kind)
    local R, prof = w.R, w.prof
    local hand = kind ~= "swing"
    local reach = hand and R.stompReach or Sim.floorReach(prof, R)
    local z = floorFirst(w, t, reach, Sim.cone(R, prof, hand and "stomp" or "swing", true))
    return z and floorOpen(w, t, hand) and z or nil
end
Sim.floorAim = floorAim

-- Start action `a` now (or at time `at` within the current step: an action the engine
-- answered late, pressed at `pressed`). A strike at a zombie that is gone becomes a short
-- hold.
function Sim.act(w, a, at, pressed)
    local R, me, out, t = w.R, w.me, w.out, at or w.t
    local prof = timingOf(w)
    w.late = nil
    -- Waiting for the same zombie, or walking up to it, goes on as it is: nothing is asked of the engine anew.
    if w.ambush and not w.ambush.dead and w.ambush.i == a.target
        and (a.kind == "ambush" and not me.moving or a.kind == "engage" and me.engage == w.ambush) then
        w.near, w.head = a.near, a.head
        me.till = t + (a.dur or (a.kind == "ambush" and 1.2 or w.H))
        if a.kind == "ambush" then face(w, w.ambush, t) end
        return
    end
    -- A strike waits for the melee delay of the last one, and is pressed the moment it is over.
    local press = STRIKES[a.kind] and math.max(t, Sim.readyAt(w, a.kind)) or t
    if press > t + 1e-9 or (w.jitter > 0 and w.rng) or w.latency > 0 then
        -- The engine answers late: the action only starts after a delay.
        local late = press - t + w.latency + ((w.jitter > 0 and w.rng) and w.rng() * w.jitter or 0)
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
                    if press <= t + 1e-9 then me.free = math.max(me.free, t + late) end
                end
            end
            w.late = { a = a, at = t + late, pressed = press }; me.till = t + late; return
        end
    end
    pressed = pressed or t
    w.ambush = nil
    local z = a.target and w.zs[a.target] or nil
    if (a.kind == "swing" or a.kind == "shove" or a.kind == "stomp" or a.kind == "ambush" or a.kind == "engage")
        and (not z or z.dead) then
        a = { kind = "wait", dur = 0.2 }
    end
    -- The press aims the strike at the floor only at a zombie on it that it finds there: in reach and
    -- in the cone of where the survivor looks as the engine starts it (the facing turns to the zombie at
    -- once, the look after it), with no standing one to take instead. Planning without dice, how far the look has
    -- come round by then is not known: not at all (answered at once), as the rules have it at the latest, or all
    -- the way. Meant for one on the floor, the strike must find it whichever it is, and one that only may is
    -- worth nothing (`void`: it guards no bite, and takes nobody); meant for a standing one, none of them may be
    -- found. Otherwise the strike is a standing one, which no zombie on the floor takes. With bare hands that
    -- tells a stomp from a shove (calculateAttackVars).
    local floor, void = nil, nil
    if STRIKES[a.kind] then
        local kind = a.kind == "swing" and "swing" or "stomp"
        floor = floorAim(w, t, kind)
        if not w.rng and pressed < t - 1e-9 then
            local early = floorAim(w, pressed, kind)
            w.turned = true
            local round = floorAim(w, t, kind)
            w.turned = nil
            void = floored(z) and not (floor and early and round) or nil
            floor = floor or early or round
            if not floor then void = nil end
        end
        if a.kind == "stomp" and not floor then
            a = { kind = "shove", target = a.target, triggered = a.triggered }
        elseif a.kind == "shove" and floor then
            a = { kind = "stomp", target = floor.i }
            void = nil
        elseif a.kind == "swing" and not floor and (prof.minRange or 0) > 0 and (standingFound(w, t) or math.huge) < prof.minRange then
            -- A standing zombie it finds nearer than the weapon's MinRange makes a swing a shove.
            a = { kind = "shove", target = a.target, triggered = a.triggered }
        end
    end
    if a.kind == "swing" then
        standAt(w, t); face(w, z, t)
        local hitAt = floor and prof.floorHitAt or prof.hitAt
        local hitEarly = floor and (prof.floorHitEarly or hitAt) or prof.hitEarly
        if w.rng and hitEarly < hitAt then
            -- The engine rolls each swing's speed: the blow lands somewhere in its window.
            hitAt = hitEarly + w.rng() * (hitAt - hitEarly)
        end
        me.free = t + (floor and prof.floorSwing or prof.swing)
        me.till, me.idleFrom = me.free, me.free
        me.strikeFrom, me.shoveFrom = me.free + (floor and prof.floorDelay or prof.delay), me.free + R.shoveAfter / R.delayRate
        -- It guards from the press until the swing is over, unless aimed at the floor (and then
        -- the body does not turn either).
        me.guard = floor and 0 or me.free
        me.floor, me.shoving = floor ~= nil, false
        if floor then me.floorUntil = me.free end
        -- `early`: the soonest the blow could have landed (pressed and answered at once, the
        -- fastest roll). Planning without dice, a blow counts only if it reaches then too.
        w.pending = { t = t + hitAt, kind = "swing", z = z, floor = floor ~= nil, void = void,
            early = (not w.rng) and math.min(t + hitAt, pressed + hitEarly) or nil,
            slow = not a.triggered and Sim.slowAt(w) or nil }
        out.effort = out.effort + (prof.endurance or 0.01)
    elseif a.kind == "shove" then
        -- A shove guards as a swing does (by the shove flag), and voids a share of side bites
        -- too. Turned toward its zombie, it hits whatever is in its cone and reach when it
        -- lands (see resolve).
        standAt(w, t); face(w, z, t)
        me.free, me.floor, me.shoving = t + prof.shove, false, true
        me.strikeFrom, me.shoveFrom = me.free + prof.shoveDelay, me.free + prof.shoveDelay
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
        me.strikeFrom, me.shoveFrom = me.free + R.stompDelay / R.delayRate, me.free + R.stompDelay / R.delayRate
        me.till = me.free
        w.pending = { t = t + R.stompHit, kind = "stomp", z = floor, void = void, early = (not w.rng) and pressed + R.stompHit or nil }
        out.effort = out.effort + (prof.endurance or 0.01)
    elseif a.kind == "ambush" then
        -- Hold still facing it; the blow starts the moment it would land inside reach and the
        -- cone of where the survivor looks (see the trigger in Sim.step).
        standAt(w, t); face(w, z, t)
        w.ambush, w.ambushFrom, w.near, w.head = z, t, a.near, a.head
        me.till = t + (a.dur or 1.2)
    elseif a.kind == "engage" then
        -- Walk at it (steering to where it is) and strike the moment it is in reach.
        goesOn(w, t)
        rebase(w, t)
        w.ambush, w.ambushFrom, w.near, w.head, me.engage, me.engageSpeed = z, t, a.near, a.head, z, a.speed or me.walk
        -- Toward it from now on, not on as it was going.
        local dx, dy = z.x - me.x, z.y - me.y
        local d = math.sqrt(dx * dx + dy * dy)
        me.go = d > 1e-6 and underWay(w, dx / d, dy / d, t) or (me.moving and math.max(t, me.go) or t + R.moveStart)
        me.moving, me.stopAt, me.guard, me.goal, me.gait = true, 1e9, 0, nil, 0
        me.till = t + (a.dur or w.H)
        if d > 1e-6 then
            me.vx, me.vy = dx / d * me.engageSpeed, dy / d * me.engageSpeed
            setFacing(w, dx / d, dy / d, t)
        end
    elseif a.kind == "move" then
        goesOn(w, t)
        local dx, dy = a.x - me.x, a.y - me.y
        local d = math.sqrt(dx * dx + dy * dy)
        me.guard, me.engage = 0, nil
        if d > 1e-6 then
            local gait = a.gait or Sim.gaitOf(me, a.speed)
            if gait > 0 and not (me.moving and me.gait > 0 and t >= me.runsFrom) then me.runsFrom = t + R.bumpStart end
            me.go = underWay(w, dx / d, dy / d, t)
            me.vx, me.vy = dx / d * a.speed, dy / d * a.speed
            setFacing(w, dx / d, dy / d, t)
            me.stopAt = me.go + d / a.speed
            me.moving, me.gait, me.goal = true, gait, { x = a.x, y = a.y, speed = a.speed, gait = gait,
                pace = w.physiology and w.physiology.paces(me.endurance)[gait] }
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
    -- (Where critical blows are rolled, the others do what the formula says, and not a share measured over both.)
    local share = (w.rng and (R.crits or 0) > 0) and 1 or R.damage
    return prof.damage * share * (w.damageShare or 1) * Rules.rangeDel(d, maxRange) / Rules.rangeDel(at, maxRange) / (k or 1)
end

-- The damage a floor blow (bare-handed, a stomp) does zombie z, `d` tiles off, the k-th it takes, pressed
-- facing it: as the part it hits has it (Rules.floorPart), planning without dice the worst of the pose's two
-- sides and of a little farther off; by its clothes there, and by the blows it has taken.
function Sim.floorBlow(w, z, d, k)
    local R, me, prof = w.R, w.me, w.prof
    local dx, dy = z.x - me.x, z.y - me.y
    local l = sqrt(dx * dx + dy * dy)
    local ux, uy = me.fx, me.fy
    if l > 1e-6 then ux, uy = dx / l, dy / l end
    local pose, hx, hy = lying(z, ux, uy)
    local length = not prof.unarmed and (prof.length or Sim.LENGTH) or nil
    local least
    local function part(off, mirror)
        local p = Rules.floorPart(pose, hx, hy, ux * off, uy * off, ux, uy, length, mirror, R)
        local v = 0
        if p then v = R.partDamage[p] * (p == "head" and z.takesHead or p == "legs" and z.takesLegs or z.takes) end
        if not least or v < least then least = v end
    end
    part(d, 1)
    if not w.rng then
        part(d, -1); part(d + R.rangeMargin, 1); part(d + R.rangeMargin, -1)
    end
    local dmg
    if prof.unarmed then
        dmg = (prof.stomp or Rules.stomp(nil, R)) * (w.damageShare or 1) * Rules.rangeDel(d, prof.maxRange or prof.range or 1)
    else
        dmg = blowDamage(w, d, k) * math.max(R.floorBonus, prof.critMultiplier or 0)
    end
    return dmg * least * Rules.hitWeight(z.hits + 1, R)
end

-- The damage a standing blow does zombie z, `d` tiles off, the k-th in its hit list: by what its
-- clothes let through and the blows it has taken.
local function standingBlow(w, z, d, k)
    return blowDamage(w, d, k) * z.takes * Rules.hitWeight(z.hits + 1, w.R)
end

-- Zombie z falls at `at`, on its back, away from the survivor.
local function fell(w, z, at)
    local R = w.R
    z.down, z.stateT, z.pose, z.hx, z.hy, z.stagger = R.down + (at - w.t), at, nil, nil, nil, 0
    z.falls, z.rises = math.min(R.fallStands, R.downFall), R.riseStands
end

-- Zombie z reels for `s` from a blow at `at`: the zombies' step below takes the whole step off, so
-- what the blow is into the step is added back. A bite not (nearly) landed yet is over.
local function reelFrom(w, z, s, at)
    z.stagger, z.staggerKind, z.stateT = math.max(z.stagger, s + (at - w.t)), "hit", at
    if interrupts(w, z, at) then z.biteT0, z.outcome, z.landed = nil, nil, false end
end

-- A bite of zombie z under way that a blow or a shove landing at `at` is too late to stop is settled on its
-- own schedule first (blows are resolved at the start of a step, bites later in it, so a bite due just
-- after the blow would otherwise be lost).
local function settleBite(w, z, at)
    if z.biteT0 and not z.landed and not interrupts(w, z, at) then biteStep(w, z, w.t, z.biteT0 + landsAt(w.R, z) + 1e-6) end
end

local function hit(w, z, dmg, standingHit, at, knocks, floorShove)
    if z.dead then return end
    if w.physiology then
        local prof = w.prof
        local cost = floorShove and prof.stompCost or prof.hitCost
        local maxDamage = floorShove and prof.handDamage or prof.maxDamage
        local share = dmg > 0 and maxDamage and math.min(dmg, z.health, maxDamage) / maxDamage or 1
        w.me.endurance = math.max(0, w.me.endurance - (cost or 0) * share)
    end
    local out = w.out
    -- A blow too late to stop a bite under way does not stop it, even one that kills.
    settleBite(w, z, at)
    local dealt = math.min(dmg, math.max(z.health, 0))
    z.hits = z.hits + 1
    out.damage = out.damage + dealt
    out.value = out.value + dealt * soon(w, at)
    z.health = z.health - dmg
    if z.health <= 1e-6 then
        z.dead = true
        out.kills = out.kills + 1
        out.killValue = out.killValue + soon(w, at)
        return
    end
    -- A crawler that lives through a floor blow reels too, and its attack is over.
    if z.crawling and not standingHit then
        reelFrom(w, z, w.R.crawlerHit, at)
        out.stun = out.stun + 1
    end
    -- One struck as it lies from its climb is knocked down there (traced).
    if not standingHit and flopped(z) then
        local R = w.R
        z.climb, z.down, z.stateT = 0, R.climbStruck + R.downLie + R.downGetUp + (at - w.t), at
        z.falls, z.rises = 0, R.riseStands
        out.stun = out.stun + 1
    end
    -- One still falling falls on; one rising (from the floor, or from its climb) is up, and reels.
    if standingHit and z.down <= z.rises then
        z.down, z.climb = 0, 0
        reelFrom(w, z, w.R.hitReaction, at)
        local d = dist(z.x, z.y, w.me.x, w.me.y)
        if d > 1e-6 then
            local x = z.x + (z.x - w.me.x) / d * w.R.hitPush
            local y = z.y + (z.y - w.me.y) / d * w.R.hitPush
            place(w, z, x, y)
            if not w.rng then z.loose = math.max(0, w.R.hitPushMost - w.R.hitPush) end
        end
        out.stun = out.stun + 1
        -- A critical blow knocks it down (IsoZombie.hitConsequences).
        if knocks then fell(w, z, at) end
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
            slow[z] = { d = z.d, v = z.slowPace, lean = z.slowLean }
        end
    end
    return slow
end

-- Coming on at the slow end, would z (`s`: as a strike started at `from`) be within `reach`, and as far
-- beyond it as it leans then, at time `at`?
local function slowReaches(s, from, at, reach)
    return not s or s.d - s.v * math.max(0, at - from) <= reach + s.lean
end

-- A shove landing at `at` on zombie z, whose place is d0 tiles off now.
local function shoved(w, z, d0, at)
    local R, me, out = w.R, w.me, w.out
    -- One still falling falls on; one rising is up, and staggers.
    if z.down > z.rises then return end
    z.down, z.climb = 0, 0
    -- A bite it is too late to stop lands first, from where the zombie stood: the push comes after.
    settleBite(w, z, at)
    -- A shove replaces what it was reeling from (traced: the stagger starts a tenth of a second after it,
    -- and the zombie comes on once that is over): it buys time only if it lasts longer.
    local knock = w.shoveKnock * R.knockdown
    if R.shoveStagger > z.stagger - (at - w.t) then out.stun = out.stun + 1 end
    z.stagger, z.staggerKind, z.stateT = R.shoveStagger + (at - w.t), "shove", at
    if w.rng then
        if chance(w, knock) then fell(w, z, at) end
    else
        out.knock = out.knock + knock
    end
    if interrupts(w, z, at) then z.biteT0, z.outcome, z.landed = nil, nil, false end
    if d0 > 1e-6 then
        place(w, z, z.x + (z.x - me.x) / d0 * R.shovePush, z.y + (z.y - me.y) / d0 * R.shovePush)
    end
end

-- The survivor bumps zombie z at time `at`: it reels from that (from a shove, anew; not from another bump), and what
-- it was about is over, but a bite that is as good as landed.
function bumpZombie(w, z, at)
    settleBite(w, z, at)
    if z.stagger > 0 and z.staggerKind == "bump" then return end
    z.stagger, z.staggerKind, z.stateT = w.R.bumpStagger + (at - w.t), "bump", at
    if interrupts(w, z, at) then z.biteT0, z.outcome, z.landed = nil, nil, false end
    w.out.stun = w.out.stun + 1
end

-- The zombies that a strike `p` (`w.pending`) landing at time `at`, within the step, would find: standing ones in
-- its cone around where the survivor looks and within its reach of their nearest part then; aimed at the floor,
-- those it would take there. Each with how far off it is.
local function finds(w, p, at)
    local R, me, prof = w.R, w.me, w.prof
    if p.kind == "stomp" then
        local z = p.z
        local d = distAt(w, z, dist(z.x, z.y, me.x, me.y), at)
        return (not z.dead and prone(w, z) and d <= R.stompReach and sees(w, z)) and { [z] = d } or {}
    elseif p.floor then
        -- In reach and in the look's cone (which has not turned since the press), in the engine's order, up to
        -- its most hits.
        local taken, left = {}, prof.hits or 1
        while left > 0 do
            local z = floorFirst(w, at, Sim.floorReach(prof, R), Sim.cone(R, prof, "swing", true), taken)
            if not z then break end
            taken[z], left = distAt(w, z, dist(z.x, z.y, me.x, me.y), at), left - 1
        end
        return taken
    end
    local swing = p.kind == "swing"
    local cone = Sim.cone(R, prof, p.kind, false)
    local lx, ly = lookAt(w, at)
    local found = {}
    for _, z in ipairs(w.zs) do
        if upright(w, z) then
            local dx, dy = z.x - me.x, z.y - me.y
            local d0 = sqrt(dx * dx + dy * dy)
            local d = distAt(w, z, d0, at)
            local upTo = swing and prof.range - R.rangeMargin - z.loose or R.shoveReach
            if d <= upTo + Sim.leanOf(w, z) and (d0 < 1e-6 or (dx * lx + dy * ly) / d0 >= cone - 1e-9) and sees(w, z) then
                found[z] = d
            end
        end
    end
    return found
end

local function resolve(w, p)
    local R, me, prof = w.R, w.me, w.prof
    if w.physiology then
        local cost = p.kind == "swing" and prof.swingCost or prof.handCost
        me.endurance = math.max(0, me.endurance - (cost or 0))
        w.damageShare = Rules.enduranceDamage(me.endurance)
    end
    if p.void then return end
    if p.kind == "swing" then
        if p.floor then
            -- Those on the floor it takes as it lands; planning, one it would also have had it landed soonest.
            local taken = {}
            for k = 1, prof.hits or 1 do
                local z = floorFirst(w, p.t, Sim.floorReach(prof, R), Sim.cone(R, prof, "swing", true), taken)
                if not z then return end
                taken[z] = true
                local soonest = p.found and p.found[z]
                if soonest or not p.found then
                    -- (Coming nearer or not, it may land on another part of it.)
                    local dmg = Sim.floorBlow(w, z, distAt(w, z, dist(z.x, z.y, me.x, me.y), p.t), k)
                    hit(w, z, soonest and math.min(dmg, Sim.floorBlow(w, z, soonest, k)) or dmg, false, p.t)
                end
            end
            return
        end
        -- Every standing zombie it finds as it lands, nearest first, up to its most hits; planning, one
        -- it finds also had it landed soonest (`early`: it had come less near by then, the look turned less).
        local list = {}
        local found = finds(w, p, p.t)
        for _, z in ipairs(w.zs) do
            local d = found[z]
            if d and (not p.found or p.found[z])
                and slowReaches(p.slow and p.slow[z], p.slow and p.slow.t, p.t, prof.range - R.rangeMargin - z.loose) then
                list[#list + 1] = { z = z, d = d }
            end
        end
        Order.sort(list, function(a, b) return a.d < b.d end)
        for k = 1, math.min(#list, prof.hits or 1) do
            local crit = w.rng ~= nil and chance(w, (prof.crit or 0) * (R.crits or 0))
            local z = list[k].z
            local dmg = standingBlow(w, z, list[k].d, k)
            if p.found then dmg = math.min(dmg, standingBlow(w, z, p.found[z], k)) end
            hit(w, z, dmg * (crit and math.max(R.critLeast, prof.critMultiplier or 0) or 1), true, p.t, crit)
        end
    elseif p.kind == "shove" then
        -- The nearest standing zombies (its most hits) it finds, as a swing does.
        local list = {}
        local found = finds(w, p, p.t)
        for _, z in ipairs(w.zs) do
            local d = found[z]
            if d and (not p.found or p.found[z]) and slowReaches(p.slow and p.slow[z], p.slow and p.slow.t, p.t, R.shoveReach) then
                list[#list + 1] = { z = z, d = d }
            end
        end
        Order.sort(list, function(a, b) return a.d < b.d end)
        for k = 1, math.min(#list, prof.shoveHits or 1) do
            shoved(w, list[k].z, dist(list[k].z.x, list[k].z.y, me.x, me.y), p.t)
        end
    elseif p.kind == "stomp" then
        local z = p.z
        local d = dist(z.x, z.y, me.x, me.y)
        if not z.dead and prone(w, z) and d <= R.stompReach and sees(w, z) and (not p.found or p.found[z]) then
            hit(w, z, Sim.floorBlow(w, z, d), false, p.t, nil, true)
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

-- Our position at time tau inside the current step (positions are kept at its end; one that came to a stand, at
-- where it stands).
local function meAt(w, tau)
    local me = w.me
    local legs = me.legs
    for k = 1, legs.n do
        local l = legs[k]
        if tau < l.till then
            local run = tau > l.from and tau - l.from or 0
            return l.x + l.vx * run, l.y + l.vy * run
        end
    end
    return me.x, me.y
end

-- Zombies on the survivor (IsoGameCharacter.getSurroundingAttackingZombies): within dragNear
-- (0.9 tiles), upright, and lunging or biting. Enough of them (dragDown) when a bite lands drag it
-- down.
local function attackers(w)
    local me, R, n = w.me, w.R, 0
    for _, z in ipairs(w.zs) do
        if not z.dead and not z.crawling and z.climb <= 0 and z.down <= 0
            and (z.biteT0 or (z.stagger <= 0 and z.notice <= 0)) and dist(z.x, z.y, me.x, me.y) < R.dragNear
            and (not w.ground or w.ground:contact(me, z)) then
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

-- A lunging climber's hand reaches the survivor at `at`: it staggers, or falls.
local function lunged(w, at)
    local R, out = w.R, w.out
    out.lunge = true
    local fall
    if w.rng then fall = chance(w, R.lungeFall) else fall = R.lungeFall >= 1 end
    if fall then out.falls = out.falls + 1 end
    reels(w, at, fall and R.fallTime or R.lungeStagger)
end

-- A bite under way runs on the engine's schedule, whatever else happens to the zombie
-- meanwhile (a blow too late to stop it, a knock-down): its outcome is decided at the end of
-- the start clip, it lands part way into the success clip unless the guard voids it, and the
-- clip runs out (but of one that reels or falls meanwhile, which goes on to that: traced). A crawler's attack takes hold at once, as the survivor's reaction to it shows,
-- and no guard is counted on against it: the engine skips a guarded attack when it checks for
-- the hit (AttackState.animEvent), but the reactions traced come before that check, and none of
-- the attacks traced met a guard.
function biteStep(w, z, t, t1)
    local R, me, out = w.R, w.me, w.out
    local reach = z.crawling and R.crawlerReach or R.biteReach
    local decides, lands, done, failDone = schedule(R, z)
    local decide = z.biteT0 + decides
    -- (Planning, when a crawler's is decided is not known to the last moment: it comes off if it would at any.)
    local latest = (z.crawling and not w.rng) and z.biteT0 + R.crawlerReactLate or decide
    if not z.outcome and decide < t1 then
        local mx, my = meAt(w, math.max(decide, t))
        local comes = (not w.ground or w.ground:contact(me, z, mx, my)) and dist(z.x, z.y, mx, my) <= reach
        if not comes and latest > decide and latest < t1 then
            decide = math.max(latest, t)
            mx, my = meAt(w, decide)
            comes = (not w.ground or w.ground:contact(me, z, mx, my)) and dist(z.x, z.y, mx, my) <= reach
        end
        if comes or latest < t1 then z.outcome = comes and "success" or "fail" end
        -- A crawler's attack that comes off puts the survivor into a hit reaction as it takes
        -- hold, wound or not.
        if z.crawling and z.outcome == "success" then
            out.reels = out.reels + 1
            reels(w, math.max(decide, t), R.crawlerReel)
        end
    end
    local land = z.biteT0 + lands
    if z.outcome == "success" and not z.landed and land < t1 then
        z.landed = true
        -- It misses a survivor out of its reach as it lands (a standing zombie's is longer
        -- than the one it decided from), and does nothing the guard covers.
        local mx, my = meAt(w, math.max(land, t))
        local inReach = (not w.ground or w.ground:contact(me, z, mx, my)) and dist(z.x, z.y, mx, my) <= (z.crawling and R.crawlerLandReach or R.landReach)
        if inReach and not (z.due and land >= z.due) and (z.crawling and chance(w, R.crawlerWound) or not z.crawling and not guarded(w, z, land)) then
            out.bites = out.bites + 1
            if not out.firstBite then out.firstBite = math.max(0, land) end
            if attackers(w) >= R.dragDown then out.dead = true end
            -- Bitten, the survivor recoils and cannot act for a while.
            if not z.crawling then reels(w, land, R.recoil) end
        end
    end
    local over = z.biteT0 + (z.outcome == "fail" and failDone or done)
    local cut = not z.crawling and (z.stagger > 0 or z.down > 0) and (z.landed or z.outcome == "fail")
    if over < t1 or cut then
        z.biteT0, z.outcome, z.landed = nil, nil, false
        if z.stagger <= 0 and z.down <= 0 then z.stateT = t1 end
    end
end

-- Advance the world one step of DT seconds.
-- The survivor climbs over what is in its way (a fence, a tall fence: the arena's ground), as the game's own climb
-- does it: standing, able to do nothing else for `seconds`, and on the far side at (x, y) then.
function Sim.vault(w, x, y, seconds)
    standAt(w, w.t)
    w.me.free = math.max(w.me.free, w.t + seconds)
    w.vault = { x = x, y = y, at = w.t + seconds }
end

-- Motor forces either run or sprint. The engine treats a denied gait as walking until it
-- receives another command or the moodle clears.
function Sim.movingGait(gait, endurance)
    if (gait == 2 and not Rules.enduranceCanSprint(endurance)) or (gait == 1 and not Rules.enduranceCanRun(endurance)) then
        return 0
    end
    return gait
end

-- Re-evaluate the commanded gait when endurance crosses a limit or changes pace.
local function repace(w, t)
    local me, p = w.me, w.physiology
    local goal = me.goal
    if not goal or me.bumpUntil > t then return end
    local dx, dy = goal.x - me.x, goal.y - me.y
    local d = sqrt(dx * dx + dy * dy)
    if d <= 1e-6 then return end
    local gait = Sim.movingGait(goal.gait, me.endurance)
    local pace = p.paces(me.endurance)[gait]
    local speed = gait == goal.gait and goal.speed * pace / goal.pace or pace
    me.gait, me.stopAt = gait, math.max(t, me.go) + d / speed
    me.vx, me.vy = dx / d * speed, dy / d * speed
end

local function exert(w, dt, moved, gait)
    local me = w.me
    local r = w.physiology.rates
    local rate = gait == 2 and r.sprint or gait == 1 and r.run or r.walk
    if gait == 0 and not r.loaded and not Rules.enduranceCanSprint(me.endurance) then
        rate = r.exhausted * w.frames
    end
    me.endurance = math.max(0, math.min(1, me.endurance + moved * rate + (dt - moved) * r.stop))
    me.minEndurance = math.min(me.minEndurance or 1, me.endurance)
end

function Sim.step(w)
    local R, me, prof, out = w.R, w.me, w.prof, w.out
    local t = w.t
    local dt = Sim.DT
    local t1 = t + dt
    local moved = out.moved
    -- Losing the survivor (opts.lose): beyond where it finds the survivor again (IsoZombie.spottedNew, within the vision
    -- radius) for as long as it remembers it (its memory: updateInternal drops the target), a zombie stops coming; within
    -- that again, it finds it and comes.
    if w.lose then
        for _, z in ipairs(w.zs) do
            if not z.dead then
                if dist(z.x, z.y, me.x, me.y) > w.lose.radius then
                    if not z.lost and z.notice <= 0 then
                        z.beyond = (z.beyond or 0) + dt
                        if z.beyond >= w.lose.forget then z.lost, z.notice = true, math.huge end
                    end
                else
                    z.beyond = 0
                    if z.lost then z.lost, z.notice = false, 0 end
                end
            end
        end
    end
    if w.vault and t1 >= w.vault.at - 1e-9 then
        me.x, me.y = w.vault.x, w.vault.y
        if w.ground then w.ground:place(me) end
        w.vault = nil
    end
    -- (Bumping, it takes up nothing until that is over.)
    if w.late and w.late.at < me.bumpUntil - 1e-9 then w.late.at = me.bumpUntil end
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
    if amb and not amb.dead and not comesOver(amb) and t < me.till and Sim.isFree(w) then
        local d = dist(amb.x, amb.y, me.x, me.y)
        -- (Not before it is at it: taken up inside the step.)
        local since = math.max(0, (w.ambushFrom or t) - t)
        -- Walking up to it (from `go` s into the step on), the survivor goes on a little as it comes to a stand
        -- (standAt): the strike is pressed that much sooner, once under way.
        local walk = (me.engage == amb and me.moving and t1 > me.go) and me.engageSpeed or 0
        local go = math.max(0, me.go - t)
        local function coasts(s) return (walk > 0 and t + s > me.go) and (R.moveStop or 0) * walk or 0 end
        -- When within the step a gap closing at `closing`, and by the walk, is gone (nil: never).
        local function closes(gap, closing)
            if gap <= coasts(0) then return 0 end
            if closing > 0 and gap <= closing * go then return gap / closing end
            if walk <= 0 then return closing > 0 and gap / closing or nil end
            local start = go + 1e-6
            local rest = gap - closing * go - coasts(start)
            return rest <= 0 and start or go + rest / (closing + walk)
        end
        if floored(amb) then
            -- A floor blow reaches a little further than a standing one (see resolve). We close
            -- in on it (engaging) and a crawler crawls at us, as far as it stops to attack:
            -- strike the moment it is in reach, and in the cone of where the survivor looks (the
            -- press must find it there).
            local kind = prof.unarmed and "stomp" or "swing"
            local ux, uy = me.fx, me.fy
            if d > 1e-6 then ux, uy = (amb.x - me.x) / d, (amb.y - me.y) / d end
            local meets = w.head and Sim.headReachOf(prof, R, amb, ux, uy) or Sim.floorReachOf(prof, R, amb, ux, uy)
            -- (The press must find it in the strike's own reach.)
            local most = math.max(meets, prof.unarmed and R.stompReach or Sim.floorReach(prof, R))
            local function reach(s) return math.min(meets + coasts(s), most) end
            local crawl = (amb.crawling and amb.stagger <= 0 and amb.notice <= 0 and amb.pause <= 0 and not amb.biteT0) and amb.speed or 0
            local tau
            if d <= reach(0) then
                tau = 0
            elseif d - (walk + crawl) * dt <= reach(dt) and walk + crawl > 0 then
                -- When each gets how far: the walk starts at me.go, the crawl ends where it attacks.
                local stop = (crawl > 0 and amb.seen >= R.seenToBite) and R.crawlerReach or 0
                for k = 1, 10 do
                    local s = dt * k / 10
                    local gap = d - walk * math.max(0, s - go)
                    local near = math.max(math.min(gap, stop), gap - crawl * s)
                    if near <= reach(s) then tau = s; break end
                end
            end
            if tau then tau = math.max(tau, since, me.strikeFrom - t) end
            if tau and tau < dt and Sim.strikeLands(w, amb, kind, true, t + tau) and floorAim(w, t + tau, kind) == amb then
                Sim.act(w, { kind = kind, target = amb.i }, t + tau)
            end
        elseif prof.unarmed then
            -- Bare hands: shove so that it lands as the zombie comes into reach.
            local v = amb.speed
            if d <= R.lungeRange and v < amb.lunge then v = amb.lunge end
            local closing = (amb.stagger > 0 or amb.notice > 0 or amb.pause > 0 or amb.biteT0 or amb.down > 0 or amb.climb > 0) and 0 or v
            -- Pressed so that even the soonest answer finds it in reach.
            local lead, hi = (R.latency or 0) + timingOf(w).shoveHitAt, R.shoveReach - 0.05 + Sim.leanOf(w, amb)
            local tau = closes(d - closing * lead - hi, closing)
            if tau then tau = math.max(tau, since, me.shoveFrom - t) end
            if tau and tau < dt and Sim.strikeLands(w, amb, "shove", false, t + tau) and sees(w, amb) and not floorAim(w, t + tau, "shove") then
                Sim.act(w, { kind = "shove", target = amb.i, triggered = true }, t + tau)
            end
        else
            local v = amb.speed
            if d <= R.lungeRange and v < amb.lunge then v = amb.lunge end
            local closing = (amb.stagger > 0 or amb.notice > 0 or amb.pause > 0 or amb.biteT0 or amb.down > 0 or amb.climb > 0) and 0 or v
            -- Where it will be when the blow lands: soonest (answered at once, the fastest
            -- roll) it must already be in reach. One nearer than the weapon's MinRange is shoved.
            local tp = timingOf(w)
            -- (Waiting for it nearer: where the next blow still reaches it as it reels.)
            local hi = prof.range - R.rangeMargin - 0.05 + (w.near and Sim.nextLean(prof, R) - R.hitPushMost or Sim.leanOf(w, amb))
            local tau = closes(d - closing * tp.hitEarly - hi, closing)
            -- How far off it is where the survivor comes to a stand, stopping s into the step.
            local function at(s) return d - closing * s - walk * math.max(0, s - go) - coasts(s) end
            if tau then
                tau = math.max(tau, since, me.shoveFrom - t)
                if Sim.nearestPart(w, amb, at(tau)) >= (prof.minRange or 0) then tau = math.max(tau, me.strikeFrom - t) end
            end
            if tau and tau < dt and sees(w, amb) then
                local at = at(tau)
                local kind = Sim.nearestPart(w, amb, at) < (prof.minRange or 0) and "shove" or "swing"
                -- ... and the look come round far enough that the blow lands in its cone.
                -- (Not while it would be aimed at one on the floor instead.)
                if (kind == "shove" or at - closing * tp.hitEarly <= hi + 1e-9) and Sim.strikeLands(w, amb, kind, false, t + tau)
                    and not floorAim(w, t + tau, kind) then
                    Sim.act(w, { kind = kind, target = amb.i, triggered = true }, t + tau)
                end
            end
        end
    end
    -- Planning: what a blow finds had it landed soonest, as it is then.
    if w.pending and w.pending.early and not w.pending.found and w.pending.early < t1 then
        w.pending.found = finds(w, w.pending, math.max(w.pending.early, t))
    end
    if w.pending and w.pending.t < t1 then
        local p = w.pending
        -- Bites due before it land first, and one the survivor reels from cuts the strike short.
        for _, z in ipairs(w.zs) do
            if z.biteT0 and not z.landed and not z.dead then
                local land = z.biteT0 + landsAt(R, z)
                if land < p.t then biteStep(w, z, t, land + 1e-6) end
            end
        end
        if w.pending == p then
            w.pending = nil
            resolve(w, p)
        end
    end
    if me.engage then
        local z = me.engage
        local dx, dy = z.x - me.x, z.y - me.y
        local d = math.sqrt(dx * dx + dy * dy)
        if z.dead or d < (w.head and Sim.HEAD_NEAREST or 0.3) then
            halt(w, t)
        else
            me.vx, me.vy = dx / d * me.engageSpeed, dy / d * me.engageSpeed
            setFacing(w, dx / d, dy / d, t)
        end
    end
    if w.physiology and me.moving then repace(w, t) end
    local px, py, gait, ran = me.x, me.y, me.gait, me.moving and me.gait > 0
    if me.moving then travel(w, t, t1) end
    if w.physiology then exert(w, dt, math.min(dt, math.max(0, out.moved - moved)), gait) end
    ran = ran and me.moving and me.gait > 0 and t1 > me.runsFrom
    local passed, passedAt, passing = nil, nil, 0
    -- The zombies.
    local close = 0
    local mx, my = me.x, me.y
    local biteReach, crawlerReach, seenToBite = R.biteReach, R.crawlerReach, R.seenToBite
    local lungeRange, bodyGap = R.lungeRange, R.bodyGap
    local zs = w.zs
    for i = 1, #zs do
        local z = zs[i]
        if not z.dead then
            local zx, zy = z.x, z.y
            if z.stagger > 0 or z.down > 0 or z.biteT0 then z.thump = nil end
            if z.biteT0 then biteStep(w, z, t, t1) end
            local dx, dy = z.x - mx, z.y - my
            local d = sqrt(dx * dx + dy * dy)
            if z.climb > 0 then
                -- It comes on as it falls over, and its hand, lunging, is checked against us once.
                local left = z.climb
                z.climb = left - dt
                local pace = left > z.comeBy and z.comePace or (left > z.restBy and z.restPace or 0)
                local len = math.min(pace * math.max(0, dt - math.max(0, left - z.comeFrom)), d - bodyGap)
                if len > 0 then
                    if place(w, z, z.x - dx / d * len, z.y - dy / d * len) then d = d - len end
                end
                if z.hand > 0 and z.climb <= z.hand then
                    if left >= z.handTo and d <= R.handOff + R.lungeHand and (not w.ground or w.ground:contact(me, z)) then
                        lunged(w, t)
                        z.hand = 0
                    elseif z.climb < z.handTo then z.hand = 0 end
                end
                if z.climb <= 0 then z.climb, z.stateT = 0, t1 end
            elseif z.down > 0 and not z.crawling then
                -- Stood on as it lies there, it lies on: its timer is started again each time it is all but out, and
                -- once stepped off it is up when what it has left is (Rules.offRise: at the worst at once).
                -- (The hold binds only as its lying ends, so it lies, whatever its timer started at.)
                local lies = z.down > R.downGetUp
                local hold = R.downGetUp + math.max(R.offRise, dt)
                z.down = z.down - dt
                if lies and z.down < hold and standsOn(R, me, z) and (not w.ground or w.ground:contact(me, z)) then z.down = hold end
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
                        place(w, z, mx + dx * c - dy * sn, my + dx * sn + dy * c)
                        dx, dy = z.x - mx, z.y - my
                    end
                    z.pause = (z.pauseWake and d <= z.pauseWake) and 0 or z.pause - dt
                    if z.pause <= 0 then z.stateT = t1 end
                elseif z.pauseAt and not z.paused and not z.biteT0 and d <= z.pauseAt then
                    z.paused, z.pause, z.stateT = true, z.pauseFor, t1
                else
                    z.seen = z.seen + dt
                    z.kneels = nil
                    if z.biteT0 then
                        -- biting: it stands still
                    else
                        -- Where it goes: straight at the survivor, or, in a world with ground (`w.ground`: the arena's), the
                        -- way round what stands between them; `barred` then, it neither lunges nor bites across it.
                        local ux, uy, barred = 0, 0, false
                        if d > 1e-6 then
                            ux, uy = -dx / d, -dy / d
                        end
                        if w.ground then ux, uy, barred = w.ground:steer(w, z, ux, uy, t1) end
                        local v = z.speed
                        if not z.crawling and d <= lungeRange and v < z.lunge and not barred then v = z.lunge end
                        -- It closes in at its pace, up to a body's width from us, or to bite: having had us in reach
                        -- as the step began, it goes on no longer than z.near.
                        z.loose = 0
                        local reach = z.crawling and crawlerReach or biteReach
                        local bites = z.seen >= seenToBite and not barred
                        local least = bitesFrom(R, z, v)
                        local len, room = v * dt, d - least
                        if barred then room = len end
                        if bites and (z.d <= reach or d <= reach) then
                            -- (As a plan begins it is not known for how long it has: bites at once.)
                            local goes = (v > 1e-6 and d > least and (t > 0 or w.rng)) and math.max(0, math.min(z.near, (z.d - least) / v)) or 0
                            len = math.min(v * goes, d - bodyGap)
                            z.biteT0, z.outcome, z.landed, z.stateT = t + goes, nil, false, t + goes
                        elseif room < len then
                            len = room > 0 and room or 0
                            if bites then
                                local starts = t + (v > 1e-6 and len / v or 0)
                                z.biteT0, z.outcome, z.landed, z.stateT = starts, nil, false, starts
                            end
                        end
                        if len > 0 and (ux ~= 0 or uy ~= 0) then
                            local x, y = z.x + ux * len, z.y + uy * len
                            local f = z.fence
                            -- The fence's own crossing starts its climb. Other movement still checks the ground.
                            if f and (x - f.x) * f.nx + (y - f.y) * f.ny <= 0 then
                                z.x, z.y = x, y
                                if w.ground then w.ground:place(z) end
                            else
                                place(w, z, x, y)
                            end
                            dx, dy = z.x - mx, z.y - my
                            d = sqrt(dx * dx + dy * dy)
                        end
                        local f = z.fence
                        if f and (z.x - f.x) * f.nx + (z.y - f.y) * f.ny <= 0 then
                            -- It has come up to it: it climbs, and, near enough, may lunge (the engine's dice).
                            z.fence = nil
                            local outcome = "success"
                            if d < R.climbLunge.within and f.lunges ~= false then
                                if not w.rng then outcome = nil elseif chance(w, R.climbLunge.chance) then outcome = "lunge" end
                            end
                            z.climbOf = { kind = f.kind, outcome = outcome, started = false }
                            climbs(w, z, Rules.climbing(z.climbOf, 0, R))
                            z.stateT = t1
                        end
                    end
                end
                if not z.crawling and d <= R.dragNear and (not w.ground or w.ground:contact(me, z)) then close = close + 1 end
            end
            z.d = d
            -- How near the two came on their ways, the survivor on the run (bump sees them at its ends only).
            if ran and solid(z) and (not w.ground or w.ground:contact(me, z)) then
                local n = nearest(zx - px, zy - py, z.x - me.x, z.y - me.y)
                if n < bumpsFrom(w, z) then
                    passing = passing + 1
                    if z ~= me.bumped and (not passed or n < passedAt) then passed, passedAt = z, n end
                end
            end
        end
    end
    if w.separation then
        separate(w, dt)
        for _, z in ipairs(zs) do z.d = dist(z.x, z.y, mx, my) end
    end
    if passed and me.moving then runsInto(w, t1, passed, passedAt, passing) end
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
    if not z.crawling and d <= R.lungeRange and speed < z.lunge then speed = z.lunge end
    local approach = math.max(0, d - reach) / math.max(speed, 0.05)
    return wait + math.max(approach, R.seenToBite - z.seen) + (z.crawling and decides or lands)
end

-- The next blow the survivor, standing as world w has it, has open on the zombie that reaches it first: what a
-- swing does it that is pressed once the survivor may (the melee delay over, the engine answering at its
-- latest, the look turned to it) and before the zombie is inside the weapon's MinRange, where it would be a
-- shove; 0 when there is none.
local function opening(w)
    local R, me, prof = w.R, w.me, w.prof
    if prof.unarmed then return 0 end
    local first, firstIn
    for _, z in ipairs(w.zs) do
        if not z.dead and not floored(z) and z.climb <= 0 and not z.fence then
            local speed = z.speed
            if z.d <= R.lungeRange and speed < z.lunge then speed = z.lunge end
            local comes = math.max(z.stagger, z.notice, z.pause, z.down)
                + math.max(0, z.d - R.biteReach) / math.max(speed, 0.05)
            if not firstIn or comes < firstIn then first, firstIn = z, comes end
        end
    end
    -- (One that may not come is not worth waiting for.)
    if not first or first.notice > 0 or first.stays then return 0 end
    local z = first
    local speed = z.speed
    if z.d <= R.lungeRange and speed < z.lunge then speed = z.lunge end
    local inside = math.max(z.stagger, z.notice, z.pause, z.down)
        + math.max(0, z.d - (prof.minRange or 0) - z.leanMost) / math.max(speed, 0.05)
    local gap = math.max(0, Sim.lookGap(w, z) - math.acos(Sim.cone(R, prof, "swing", false)))
    local ready = math.max(me.free, me.strikeFrom, me.moving and w.t or 0) - w.t + (R.latency or 0) + (R.jitter or 0) + gap / R.turnRate
    if ready >= inside then return 0 end
    return math.min(standingBlow(w, z, prof.range - R.rangeMargin, 1), z.health)
end

-- When zombie z, climbing or (by its `fence`) about to, may lunge at the survivor: how soon its hand is checked, at
-- the soonest, and how much nearer it may have come by then; nil when it will not.
local function lungeDue(w, z)
    if z.climb > 0 then
        if z.hand <= 0 then return nil end
        local left = math.max(0, z.climb - z.hand)
        return left, z.comePace * math.max(0, math.min(z.climb, z.comeFrom) - math.max(z.climb - left, z.comeBy))
    end
    local f, R = z.fence, w.R
    if not f or z.stagger > 0 or z.notice > 0 or z.down > 0 then return nil end
    local off = math.max(0, (z.x - f.x) * f.nx + (z.y - f.y) * f.ny)
    if z.d - off >= R.climbLunge.within or f.lunges == false then return nil end
    local speed = z.speed
    if z.d <= R.lungeRange and speed < z.lunge then speed = z.lunge end
    local kind = Rules.facts.climbs[f.kind]
    return off / math.max(speed, 0.05) + kind.start + kind.lunge.check, off + kind.lunge.reached
end

-- Will a lunging climber's hand reach the survivor, do what it will from here: out of its way only once it is free,
-- has thought again, turned round and is under way; on the move, going on as it goes?
local function lungeComes(w)
    local me, R = w.me, w.R
    for _, z in ipairs(w.zs) do
        if not z.dead then
            local left, comes = lungeDue(w, z)
            if left and me.moving then
                local run = math.max(0, left - math.max(0, me.go - w.t))
                if dist(z.x, z.y, me.x + me.vx * run, me.y + me.vy * run) - comes < R.handOff + R.lungeHand then return true end
            elseif left then
                local short = R.handOff + R.lungeHand - (z.d - comes)
                local runs = left - math.max(0, me.free - w.t) - R.think - (R.latency or 0) - (R.jitter or 0) - R.moveTurn
                if short > 0 and math.max(0, runs) * me.run < short then return true end
            end
        end
    end
    return false
end

-- How soon (s) the survivor, as a plan leaves it, could have an answer to zombie z: a strike that guards against its
-- bite (a crawler's, which no guard stops, a blow that lands on it), or, standing, a way out of its reach before its
-- bite is decided.
local function answerIn(w, z)
    local me, R, prof = w.me, w.R, w.prof
    local late = (R.latency or 0) + (R.jitter or 0)
    local free = math.max(0, me.free - w.t)
    local strike
    if z.crawling then
        strike = math.max(free, me.strikeFrom - w.t) + late + (prof.unarmed and R.stompHit or prof.floorHitAt)
    else
        strike = math.max(free, me.shoveFrom - w.t) + late + Sim.turnTime(R, Sim.lookGap(w, z))
    end
    if me.moving then return strike end
    local decides, lands = schedule(R, z)
    local out = math.max(0, (z.crawling and R.crawlerReach or R.biteReach) - z.d)
    return math.min(strike, free + late + R.moveStart + out / me.run + lands - decides)
end

-- The time after a plan, in which the survivor can do nothing more about what is about to bite it: the bites that land
-- on it, going on as it goes, before it could have an answer to them (answerIn) are the plan's too. Nothing else of
-- it counts.
Sim.AFTER = 1.5 -- (s: no longer)
local function after(w, opts, till)
    local me, out = w.me, w.out
    local kept = {}
    for k, v in pairs(out) do kept[k] = v end
    if me.moving and not me.engage then me.stopAt = math.huge end
    till = math.min(till, w.t + Sim.AFTER) + Sim.DT
    while w.t < till and out.bites == 0 do
        Sim.step(w)
        if opts.watch then opts.watch(w) end
    end
    local bites, firstBite, dead = out.bites, out.firstBite, out.dead
    for k, v in pairs(kept) do out[k] = v end
    out.bites, out.firstBite, out.dead = bites, firstBite, dead
end

-- Where things stand: the outcome so far, plus `danger` (how soon anything could bite; the
-- most urgent one counts `answered` of its weight when we are free in time to answer it),
-- `overload` (zombies coming too fast to answer one at a time) and `progress` toward
-- opts.goal.
function Sim.result(w, opts, playAfter)
    opts = opts or {}
    local out = w.out
    local etas, till = {}, nil
    for _, z in ipairs(w.zs) do
        if not z.dead then
            local eta = Sim.eta(w, z, w.me.x, w.me.y)
            etas[#etas + 1] = eta
            if playAfter then
                local answer = answerIn(w, z)
                z.due = w.t + answer
                if eta < answer and (not till or w.t + eta > till) then till = w.t + eta end
            end
        end
    end
    table.sort(etas)
    local freeIn = math.max(0, math.max(w.me.free, w.me.shoveFrom) - w.t)
    out.danger = 0
    for k, e in ipairs(etas) do
        local weight = math.exp(-e / 0.7)
        if k == 1 and freeIn + timingOf(w).shoveHitAt < e - 0.05 then weight = weight * (opts.answered or 0.15) end
        out.danger = out.danger + weight
    end
    out.nearestEta = etas[1] or 1e9
    -- Overload: zombies coming faster than a survivor standing here could answer them one
    -- at a time (a shove each, the first as soon as it is free, the next once its melee delay is over), each
    -- counted by how soon it comes. Under doom an unanswered zombie is a bite. A survivor still on the move at the
    -- end is not standing and waiting for them, and is not counted.
    out.overload = 0
    if not w.me.moving then
        local R = w.R
        local tp = timingOf(w)
        local late = (R.latency or 0) + (R.jitter or 0)
        local first, each = freeIn + late + tp.shoveHitAt, tp.shove + (tp.shoveDelay or 0) + late
        for k, e in ipairs(etas) do
            if first + (k - 1) * each > e - R.timing then out.overload = out.overload + math.exp(-e) end
        end
    end
    out.opening = opts.opening and opening(w) or 0
    -- A lunge that can no longer be got out of the way of is as good as met.
    if not out.lunge and lungeComes(w) then out.lunge = true end
    if opts.goal then
        local gx, gy = opts.goal.x - w.x0, opts.goal.y - w.y0
        local gl = math.sqrt(gx * gx + gy * gy)
        if gl > 1e-6 then out.progress = ((w.me.x - w.x0) * gx + (w.me.y - w.y0) * gy) / gl end
    end
    out.x, out.y = w.me.x, w.me.y
    if till then after(w, opts, till) end
    return out
end

local HOLD = { kind = "wait", dur = Rules.engine.think }

-- Play `plan` (a list of actions) forward from `state` and return the outcome. The first
-- action starts at once; while the survivor is free, opts.control(w, nextAction, onThinkStep)
-- picks what starts (nil: hold). Without a control, the plan's actions start at think steps.
-- opts: { rules, horizon, goal, control, stopOnBite, answered, latency (default: the latest
-- the rules let the engine answer, latency + jitter; every action of ours starts that late),
-- hold (Sim.world), watch = function(world) called after every step (traces) }.
function Sim.play(state, plan, opts)
    opts = opts or {}
    local R = opts.rules or Rules.doom
    local w = Sim.world(state, R, { horizon = opts.horizon, latency = opts.latency or ((R.latency or 0) + (R.jitter or 0)), hold = opts.hold })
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
        if opts.watch then opts.watch(w) end
        if stopOnBite and out.bites > 0 then break end
    end
    return Sim.result(w, opts, out.bites == 0)
end

-- What a sensor sees of the world: entries shaped like Sense's snapshot entries, so decision
-- code reads a simulated fight exactly as it reads the game.
function Sim.observe(w)
    local me, R = w.me, w.R
    local entries = {}
    for _, z in ipairs(w.zs) do
        if not z.dead then
            local d = dist(z.x, z.y, me.x, me.y)
            local coming = z.notice <= 0 and z.stagger <= 0 and z.down <= 0 and z.climb <= 0 and z.pause <= 0 and not z.thump
            local state = "WalkTowardState"
            local held = w.t - (z.stateT or 0)
            local climb
            if z.climb > 0 then
                -- (Tests may give no climb's kind.)
                local of = z.climbOf or { kind = "window" }
                local since = z.climbFor - z.climb
                local into = since - Rules.facts.climbs[of.kind].start
                climb = { kind = of.kind, outcome = of.outcome, started = into >= 0 }
                state, held = of.kind == "fence" and "ClimbOverFenceState" or "ClimbThroughWindowState", into >= 0 and into or since
            elseif z.down > 0 and not z.crawling then
                -- It falls, lies, gets up.
                held = R.down - z.down
                state = "ZombieFallDownState"
                if held >= R.downFall then state, held = "ZombieOnGroundState", held - R.downFall end
                if state == "ZombieOnGroundState" and held >= R.downLie then state, held = "ZombieGetUpState", held - R.downLie end
            elseif z.stagger > 0 then state = z.staggerKind == "shove" and "StaggerBackState" or z.staggerKind == "bump" and "BumpedState" or "ZombieHitReactionState"
            elseif z.biteT0 then state, held = "AttackState", w.t - z.biteT0
            elseif z.notice > 0 then state = "ZombieIdleState"
            elseif z.thump then state = "ThumpState"
            elseif z.pause > 0 then state = "PathFindState"
            elseif not z.crawling and d <= R.lungeRange then state = "LungeState" end
            entries[#entries + 1] = {
                id = z.i, x = z.x, y = z.y, z = z.z, dist = d, speed = z.speed, crawling = z.crawling,
                down = not z.crawling and (z.down > z.rises or flopped(z)), prone = prone(w, z) and true or false, climbing = climb ~= nil, climb = climb,
                staggered = z.stagger > 0,
                state = state, stateFor = held, health = z.health,
                seen = z.notice <= 0 and z.seen or 0, targetsMe = z.notice <= 0, engaged = true,
                biting = z.biteT0 ~= nil, outcome = z.biteT0 and (z.outcome or "start") or nil,
                -- How fast it closes in, as Sense measures it: the lunge speed once lunging.
                lunging = coming and not z.crawling and d <= R.lungeRange,
                approach = coming and ((not z.crawling and d <= R.lungeRange) and math.max(z.speed, z.lunge) or z.speed) or 0,
                lunge = z.lunge, lean = z.lean, leanMost = z.leanMost, hits = z.hits, takes = z.takes, takesHead = z.takesHead, takesLegs = z.takesLegs,
                pose = z.pose, hx = z.hx, hy = z.hy, fence = z.fence,
                -- How long it has come no nearer.
                stalledFor = z.pause > 0 and w.t - (z.stateT or 0) or 0,
            }
        end
    end
    return entries
end

return Sim
