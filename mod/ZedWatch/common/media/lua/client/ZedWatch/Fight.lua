-- ZedWatch fighting: carries out Combat's decisions in the world.
--   fight    the crowd is beatable (or there is no way out): swing, shove and stomp one
--            zombie at a time, stepping back to keep them from arriving together (kiting)
--   rest     nothing close and endurance low: sit on the ground to recover faster
--   arm      safe moment: equip the best melee weapon carried, replace a broken one
-- Combat (pure) decides; Fight reads the controller's snapshot and acts through Motor.

local Log = require "ZedWatch/Log"
local Rollout = require "ZedWatch/Rollout"
local Model = require "ZedWatch/Model"
local Combat = require "ZedWatch/Combat"
local Sim = require "ZedWatch/Sim"
local Brain = require "ZedWatch/Brain"
local Threat = require "ZedWatch/Threat"
local Rules = require "ZedWatch/Rules"
local Planner = require "ZedWatch/Planner"
local Route = require "ZedWatch/Route"
local Gait = require "ZedWatch/Gait"
local Sense = require "ZedWatch/Sense"
local Motor = require "ZedWatch/Motor"

local Fight = {}

Fight.NEAR = 20 -- zombies within this radius take part in fight decisions
Fight.APPROACH_PATIENCE = 3  -- seconds an approach may come no nearer its zombie ...
Fight.UNREACHABLE = 20       -- ... before it is left alone this long
Fight.ARM_INTERVAL = 8
Fight.REST_FULL = 0.95
-- The engine's own combat speed is checked against Rules' formula at most this often (and
-- when the weapon changes): each check rolls the game's dice. Outside the formula's range by
-- more than SPEED_TOLERANCE, the drift is logged and reported in ZedWatch.status.
Fight.SPEED_CHECK_EVERY, Fight.SPEED_TOLERANCE = 10, 0.05

local function log(...) Log.line(Log.join(...)) end

function Fight.newState()
    return { stats = {}, struck = {}, struckT = {}, notViable = 0, unreachable = {} }
end

-- Walking up to zombie entry `e` at time t: one that the survivor comes no nearer to for a while
-- (no way to it) is left alone for a time (the planner walks up to none such: Rollout.cast).
local function approaching(f, e, t)
    local a = f.approach
    if not a or a.id ~= e.id or t - a.seenT > 1 or e.dist < a.d - 0.3 then
        f.approach = { id = e.id, d = e.dist, t = t, seenT = t }
        return
    end
    a.seenT = t
    if t - a.t > Fight.APPROACH_PATIENCE then
        f.unreachable[e.id] = t + Fight.UNREACHABLE
        f.approach = nil
        log(string.format("no way to a zombie %.1f tiles off: leaving it alone", e.dist))
    end
end

-- Mark the snapshot's entries of zombies lately found unreachable.
local function markUnreachable(f, entries, t)
    for id, untilT in pairs(f.unreachable) do
        if untilT <= t then f.unreachable[id] = nil end
    end
    for _, e in ipairs(entries) do e.unreachable = f.unreachable[e.id] ~= nil or nil end
end

local function statsFor(f, name)
    local st = f.stats[name]
    if not st then st = Combat.newStats(); f.stats[name] = st end
    return st
end

-- Walking up to it, striking it: the timing of both ------------------------------------

-- The distance at which a strike timed for zombie entry `e` is pressed (Brain.ambushRange, or
-- for bare hands Brain.shoveRange), from what the game shows it doing this frame: lunging,
-- coming on at the pace Sense measured, or not coming at all (finding its way round, idling,
-- turning), when nothing is pressed ahead of it; and whether a swing at it would be a shove, it being
-- inside the weapon's MinRange (Brain.inside).
local function liveRange(e, zombie, d, prof, near)
    local st = zombie:getCurrentStateName() or ""
    local live = {
        speed = e.speed, approach = e.approach, dist = d, crawling = zombie:isCrawling(), down = e.down,
        lunge = e.lunge, lean = e.lean, leanMost = e.leanMost, outcome = zombie:getAttackOutcome(),
        lunging = st:find("Lunge", 1, true) ~= nil,
        staggered = Sense.reeling(st), state = st,
        biting = st:find("Attack", 1, true) ~= nil and st:find("Vehicle", 1, true) == nil,
    }
    if prof.unarmed then return Brain.shoveRange(live, Rules.doom, d, prof), false end
    return (near and Brain.nearRange or Brain.ambushRange)(prof, live, Rules.doom, d), Brain.inside(prof, live, Rules.doom, d)
end

-- The snapshot's entries as the zombies near are this frame (speed, pursuit, how long each has seen us as
-- the snapshot has them), the survivor with them, and whether one is at hand (within the reflex's reach, a
-- crawler within its own attack's): what the reflex and the trigger weigh.
Fight.LIVE_NEAR = Sense.WATCH_NEAR
local function liveEntries(ctl, player, t)
    local snap = ctl.snap
    local live, atHand = {}, false
    local px, py = player:getX(), player:getY()
    for _, e in ipairs(snap.zeds) do
        if e.dist <= Fight.LIVE_NEAR then
            local z = e.id
            local st = z:getCurrentStateName() or ""
            local zx, zy = z:getX(), z:getY()
            -- A crawler is at hand from as far as its attack reaches (Brain.floorAction weighs it).
            local hand = z:isCrawling() and math.max(Brain.REFLEX_REACH, Rules.engine.crawlerReach) or Brain.REFLEX_REACH
            if (zx - px) * (zx - px) + (zy - py) * (zy - py) <= hand * hand then atHand = true end
            local l = {}
            for k, v in pairs(e) do l[k] = v end
            l.x, l.y, l.dead, l.crawling = zx, zy, z:isDead(), z:isCrawling()
            l.down, l.prone = Sense.isDown(z), z:isProne()
            l.staggered = Sense.reeling(st)
            l.climbing = st:find("Climb", 1, true) ~= nil
            l.climb = l.climbing and Sense.climb(z, st) or nil
            -- A bite under way, a reel: timed to the frame (Sense.watch).
            l.biting = st:find("Attack", 1, true) ~= nil and st:find("Vehicle", 1, true) == nil
            l.outcome = z:getAttackOutcome()
            l.state = st
            local w = ctl.watched and ctl.watched[z]
            l.stateFor = w and t - w.since or t - snap.t
            live[#live + 1] = l
        end
    end
    -- Facing and look this frame: a strike lands only in its cone around where we look.
    local lx, ly = Sense.look(player)
    return live, { x = px, y = py, fx = player:getForwardDirectionX(), fy = player:getForwardDirectionY(), lx = lx, ly = ly }, atHand
end

-- Is zombie entry e to be struck on the floor: down, a crawler, kneeling, or climbing and about to lie there?
local function onFloor(e)
    return e.down or e.crawling or e.prone or (e.climbing and Brain.willLie(e)) or false
end

-- The zombie on the floor (its entry) that a strike of `kind` pressed now would be aimed at, whatever it is
-- meant for, or nil when it is a standing one (Brain.floorAim).
local function floorAim(ctl, player, prof, kind, t)
    local live, me = liveEntries(ctl, player, t)
    local snap = ctl.snap
    return Brain.floorAim(me, live, prof, kind, { carry = ctl.fight.carry, sight = Sense.sight(snap.me.z), proneIgnore = snap.me.proneIgnore })
end

-- Is the survivor walking or running where the fight sent it?
local function underWay(ctl, player)
    return ctl.moving and player:isPlayerMoving()
end

-- How it goes: at a walk, a run or a sprint (Sim's gait; nil: not going).
local GAITS = { sneak = 0, walk = 0, run = 1, sprint = 2 }
local function gaitOf(ctl)
    return ctl.moving and GAITS[ctl.gait or "walk"] or nil
end

-- The step of the fight's under way, while it is.
local function stepUnder(ctl, t)
    local s = ctl.fight.step
    return (s and t < s.till and ctl.moving) and s or nil
end

-- ... and if it has been sent and is not yet, how long until it is (at its latest: it may be turning round to).
local function goIn(ctl, player, t)
    if not ctl.moving or player:isPlayerMoving() then return 0 end
    return math.max(0, Rules.doom.moveTurn - (t - (ctl.fight.sentT or t)))
end

-- How long until it is where it has been sent, at the pace it has now (nil: not going, or not yet at any pace).
local function stopIn(ctl, player)
    local g, m = ctl.goal, ctl.motion
    if not ctl.moving or not g or not m or not m.vx then return nil end
    local speed = math.sqrt(m.vx * m.vx + m.vy * m.vy)
    if speed < 0.5 then return nil end
    return Planner.dist(player:getX(), player:getY(), g.x, g.y) / speed
end

-- Is the survivor's look turning away from zombie z this frame (f.lookTurn, from Fight.frame)?
-- A body carrying on an earlier turn does, for a while, after its facing jumps to the other
-- side of its look (Sim's setFacing): a blow pressed then may land far off.
local function turningAway(f, player, z)
    local lx, ly = Sense.look(player)
    local dx, dy = z:getX() - player:getX(), z:getY() - player:getY()
    return (f.lookTurn or 0) * (lx * dy - ly * dx) < -1e-6
end

-- Can a strike of `kind` (nil: the weapon's swing) pressed now at zombie z, d tiles off, land
-- in its cone around where the survivor looks (Sim.inCone, under doom)? The facing turns to
-- it at the press and the look after it, unless it is turning away from it; a blow at a
-- zombie on the floor (the engine's isProne) must find it there at once. Bare hands stomp on
-- one on the floor, else shove.
local function lookAllows(f, player, z, d, prof, kind)
    if d < 1e-6 then return true end
    if turningAway(f, player, z) then return false end
    local lx, ly = Sense.look(player)
    local c = ((z:getX() - player:getX()) * lx + (z:getY() - player:getY()) * ly) / d
    local gap = math.acos(c > 1 and 1 or (c < -1 and -1 or c))
    local prone = z:isProne()
    if prof.unarmed then kind = prone and "stomp" or "shove" end
    return Sim.inCone(Rules.doom, prof, kind or "swing", prone, gap)
end

-- Compare the engine's combat speed with Rules' formula for the weapon in hand, sparingly.
local function checkSpeed(f, player, item, prof)
    local t = Sense.now()
    local last = f.speedCheck
    if prof.unarmed or (last and last.name == prof.name and t - last.t < Fight.SPEED_CHECK_EVERY) then return end
    local c = Sense.character(player, item)
    c.engineSpeed = nil -- the formula's own
    local live, least, most = Sense.combatSpeedCheck(player, c)
    local check = { name = prof.name, t = t, live = live, least = least, most = most }
    if live and (live < least * (1 - Fight.SPEED_TOLERANCE) or live > most * (1 + Fight.SPEED_TOLERANCE)) then
        check.drift = live / (live < least and least or most)
        log(string.format("combat speed drift: the engine's %.3f is outside the formula's %.3f-%.3f for %s (x%.3f)",
            live, least, most, tostring(prof.name), check.drift))
    end
    f.speedCheck = check
end

-- The held weapon's profile, and what its blows have done of what is expected of them this session
-- (Combat.learned).
function Fight.profile(ctl, player)
    local item = player:getPrimaryHandItem()
    local prof = Sense.weaponProfile(player, item)
    local f = ctl.fight
    checkSpeed(f, player, item, prof)
    local chasing = 0
    for _, e in ipairs(ctl.snap and ctl.snap.zeds or {}) do if e.targetsMe then chasing = chasing + 1 end end
    prof.minRange = Combat.minRange(prof, chasing)
    return prof, Combat.learned(statsFor(f, prof.name))
end

-- Per frame: watch our own strikes, and fire a pending "wait for it"
-- strike the moment the zombie walks into range (a 0.2 s think step is too coarse).
function Fight.frame(ctl, player, t)
    local f = ctl.fight
    local m = ctl.motor
    ctl.player = player
    Sense.watch(ctl, t)
    Sense.motion(ctl, player, t)
    if not ctl.moving then f.sentT = nil elseif not f.sentT then f.sentT = t end
    Fight.learnBlow(f, t)
    Sense.idleFor(player, t)
    -- Which way the look turned since the last frame (the cross of then and now), for the
    -- reflex and the trigger (turningAway).
    local lx, ly = Sense.look(player)
    local prev = f.lookPrev
    f.lookTurn = (prev and t - prev.t <= Rules.engine.think) and (prev.x * ly - prev.y * lx) or 0
    f.lookPrev = { x = lx, y = ly, t = t }
    -- How long the body may still carry on an earlier turn, as the look shows it.
    f.turning = f.turning or {}
    f.carry = Brain.carryLeft(f.turning, lx, ly, player:getForwardDirectionX(), player:getForwardDirectionY(), t)
    -- When the survivor last bumped a zombie, and the how manieth in a row it was (Sim's bump). That over, what comes
    -- next is thought about at once.
    local bumping, at = Sense.bumping(player), Sense.lastBump(player)
    if at and not (f.bump and f.bump.t == at) then
        local last = f.bump
        f.bump = { t = at, n = (last and at - last.t < Rules.engine.bumpAgain) and last.n + 1 or 0 }
    end
    if f.bumping and not bumping then ctl.lastThinkT = -1e9 end
    f.bumping = bumping
    -- What the strike under way is: a shove or a stomp (the next one's melee delay is then not cut).
    if Sense.attacking(player) then f.handLast = player:isDoShove() end
    -- Any attack cancels the action queue; never strike during a climb, tie or window escape.
    if ctl.climb or ctl.tie or ctl.window then f.waitFor = nil end
    if f.swingStart then
        if not Sense.attacking(player) and t - f.swingStart > 0.15 then f.swingStart = nil end
        return
    end
    -- An attack request the engine could not start leaves "attack started" set, and then
    -- every later request is ignored: clear it once nothing is actually happening.
    if player:isAttackStarted() and not Sense.attacking(player) then
        f.stuckSince = f.stuckSince or t
        if t - f.stuckSince > 0.6 then
            player:setAttackStarted(false)
            player:setInitiateAttack(false)
            f.stuckSince = nil
        end
    else
        f.stuckSince = nil
    end
    if Fight.reflex(ctl, player, t) then return end
    local w = f.waitFor
    if not w or t > w.untilT then f.waitFor = nil; return end
    local z = w.target
    if z:isDead() then f.waitFor = nil; return end
    local d = Planner.dist(z:getX(), z:getY(), player:getX(), player:getY())
    -- A strike timed to land as the zombie arrives follows what it is doing now: its state
    -- this frame, and its closing speed as the latest snapshot measured it (over a think step:
    -- frame-to-frame positions in multiplayer arrive in bursts).
    local range, inside = w.range, false
    if w.entry and w.prof then
        local latest = w.entry
        for _, e in ipairs(ctl.snap and ctl.snap.zeds or {}) do
            if e.id == z then latest = e; break end
        end
        range, inside = liveRange(latest, z, d, w.prof, w.near)
    end
    -- Walking up to it, the survivor goes on a little as it comes to a stand: pressed that much sooner (in
    -- the strike's own reach, for one on the floor).
    if w.engage and underWay(ctl, player) and w.prof then
        local R, coast = Rules.doom, Rules.doom.moveStop * ctl.model:playerSpeed("walk")
        range = w.floor and math.min(range + coast, math.max(range, w.prof.unarmed and R.stompReach or Sim.floorReach(w.prof, R))) or range + coast
    end
    -- Inside the weapon's minimum range a swing would be a shove: shove it off, then. Until the look
    -- has come round far enough for the strike to land in its cone, or the line to it is clear (and it would
    -- be aimed at one on the floor only if that is what it is meant for), keep facing it.
    -- A strike that only waits for the last one's melee delay (`now`) is pressed wherever it is; a shove
    -- after a weapon's blow waits little (Motor.readyShove).
    if (w.kind == "shove" or inside) and Sense.canAct(player) then Motor.readyShove(player, f.handLast) end
    local kind = inside and "shove" or w.kind or (w.prof and w.prof.unarmed and (w.floor and "stomp" or "shove")) or "swing"
    if (w.now or d <= range) and Sense.canStrike(player) and lookAllows(f, player, z, d, w.prof, inside and "shove" or w.kind)
        and Sense.sightClear(getCell(), player:getX(), player:getY(), z:getX(), z:getY(), math.floor(player:getZ()))
        and (not ctl.snap or not w.prof or (w.floor or false) == (floorAim(ctl, player, w.prof, kind, t) ~= nil)) then
        f.waitFor = nil
        if w.kind then f.last = { kind = w.kind, why = "in reach" } end
        if inside then f.last = { kind = "shove", why = "inside minimum range" } end
        Fight.strike(ctl, player, z, w.name, t)
    else
        Motor.face(player, z)
    end
end

-- The frame-rate reflex Brain counts on (Brain.REFLEX_REACH): standing or closing in, and free, a zombie at
-- hand that is upright and not reeling is struck at once, without waiting for the next think
-- step. Only a shove when fighting is switched off (self-defence).
function Fight.reflex(ctl, player, t)
    local snap = ctl.snap
    -- Standing, or walking up to a zombie to strike it (Brain.control: plans count on that).
    local engaging = ctl.fight.waitFor and ctl.fight.waitFor.engage
    if not snap or (ctl.moving and not engaging) or ctl.climb or ctl.tie or ctl.window then return false end
    if t - (ctl.fight.reflexT or -1e9) < 0.3 or not Sense.canAct(player) then return false end
    -- The reflex weighs every zombie that could bite before a strike is over, so it reads them as far out
    -- as the planner does, as they are this frame.
    local live, me, atHand = liveEntries(ctl, player, t)
    -- Nothing at hand: no strike to weigh (and no world to build this frame).
    if not atHand then return false end
    local prof = Fight.profile(ctl, player)
    local level = ctl.opts.combatLevel or Combat.WINNABLE
    local strikeIn, shoveIn = Sense.strikeIn(player, ctl.fight.handLast)
    -- (A shove that only waits for a weapon's melee delay to be cut is as good as ready.)
    if not ctl.fight.handLast then shoveIn = 0 end
    local kind, target, d = Brain.reflex(me, live, prof, { onlyShove = level == Combat.NEVER, carry = ctl.fight.carry,
        moving = ctl.moving, vx = ctl.motion and ctl.motion.vx, vy = ctl.motion and ctl.motion.vy, goIn = goIn(ctl, player, t),
        stopIn = stopIn(ctl, player), gait = gaitOf(ctl),
        strikeIn = strikeIn, shoveIn = shoveIn, sight = Sense.sight(snap.me.z), proneIgnore = snap.me.proneIgnore })
    -- The look turning away from it (carrying on an earlier turn): the moment is the planner's.
    if kind and turningAway(ctl.fight, player, target.id) then kind, target = nil, "plan" end
    if not kind then
        -- Another zombie could bite before a strike is over: the planner weighs the moment,
        -- and the controller thinks again within half a think step instead of a whole one.
        if target == "plan" then ctl.thinkSoon = true end
        return false
    end
    ctl.fight.last = { kind = kind, why = "reflex" }
    ctl.fight.reflexT = t
    ctl.fight.waitFor = nil
    Fight.press(ctl, player, target, kind, prof, t)
    ctl.planWhy = string.format("reflex %s d=%.2f", kind, d)
    return true
end

-- Press a strike of `kind` at zombie entry `e`, or have the frame trigger press it the moment the last
-- one's melee delay is over.
function Fight.press(ctl, player, e, kind, prof, t)
    if kind == "shove" then Motor.readyShove(player, ctl.fight.handLast) end
    if Sense.canStrike(player) then return Fight.strike(ctl, player, e.id, prof.name, t) end
    if ctl.moving then Motor.stop(ctl.motor, player); ctl.moving = false end
    ctl.goal = nil
    ctl.fight.waitFor = { target = e.id, name = prof.name, untilT = t + 0.6, now = true, kind = kind, prof = prof,
        range = math.huge, entry = not onFloor(e) and e or nil, floor = onFloor(e) }
    Motor.face(player, e.id)
end

function Fight.strike(ctl, player, z, name, t)
    local f = ctl.fight
    local fx0, fy0 = player:getForwardDirectionX(), player:getForwardDirectionY()
    local started = Motor.strike(ctl.motor, player, z, f.last ~= nil and f.last.kind == "shove")
    ctl.moving = false
    f.swingStart, f.approach = t, nil
    f.prof = Fight.profile(ctl, player)
    f.struck[z] = (f.struck[z] or 0) + 1
    f.lastStrikeT = t
    if ctl.opts.debug then
        -- Alignment of the facing with the target before and after turning to it, and of
        -- where the survivor looks (the body and twist, which turn after the facing): a blow
        -- only lands inside the weapon's cone around the look.
        local dx, dy = z:getX() - player:getX(), z:getY() - player:getY()
        local d = math.sqrt(dx * dx + dy * dy)
        local lx, ly = Sense.look(player)
        local before = d > 1e-6 and (dx * fx0 + dy * fy0) / d or 1
        local after = d > 1e-6 and (dx * player:getForwardDirectionX() + dy * player:getForwardDirectionY()) / d or 1
        local look = d > 1e-6 and (dx * lx + dy * ly) / d or 1
        log(string.format("strike %s d=%.2f aim=%.2f->%.2f look=%.2f started=%s", tostring(f.last and f.last.kind), d, before, after, look, tostring(started)))
    end
end

-- A zombie died: if we had been hitting it lately, count the kill. Zombies hit long ago (the game
-- reuses zombie objects) do not count.
Fight.CREDIT_SECONDS = 10

-- The game reports a blow that landed (OnHitZombie): only zombies actually hit count. What a standing
-- weapon blow is expected to do this one is kept until the zombie's health shows what it did.
function Fight.onZombieHit(ctl, zombie)
    local f = ctl.fight
    Sense.struck(ctl, zombie, Sense.now())
    if not f.struck[zombie] then return end
    f.struckT[zombie] = Sense.now()
    f.blow = nil
    local player, prof = ctl.player, f.prof
    if not player or not prof or prof.unarmed or player:isDoShove() or player:isAimAtFloor() then return end
    local d = Planner.dist(zombie:getX(), zombie:getY(), player:getX(), player:getY())
    local expected = prof.damage * Rules.rangeDel(d, prof.maxRange) / Rules.rangeDel(prof.damageAt, prof.maxRange)
        * Combat.damageFactor(ctl.snap and ctl.snap.me.endurance) * Rules.hitWeight(zombie:getHitTime() + 1)
        * Sense.armour(ctl, zombie, Sense.now()).body
    f.blow = { zombie = zombie, health = zombie:getHealth(), expected = expected, t = Sense.now(), name = prof.name }
end

-- What the last blow did, once the zombie's health shows it (Combat.observeBlow); a killing blow, or
-- one nothing shows of, tells nothing.
function Fight.learnBlow(f, t)
    local b = f.blow
    if not b then return end
    if b.zombie:isDead() or t - b.t > 1 then f.blow = nil; return end
    local health = b.zombie:getHealth()
    if health < b.health - 1e-4 and health > 0 then
        Combat.observeBlow(statsFor(f, b.name), b.health - health, b.expected)
        f.blow = nil
    end
end

function Fight.onZombieDead(ctl, zombie)
    local f = ctl.fight
    local n = f.struck[zombie]
    if not n then return end
    local recent = (f.struckT[zombie] or -1e9) > Sense.now() - Fight.CREDIT_SECONDS
    f.struck[zombie], f.struckT[zombie] = nil, nil
    if f.blow and f.blow.zombie == zombie then f.blow = nil end
    if recent then f.kills = (f.kills or 0) + 1 end
end

-- Closest approach of zombie z to the segment from (x0, y0) to (x1, y1).
local function passDistance(x0, y0, x1, y1, z)
    local dx, dy = x1 - x0, y1 - y0
    local l2 = dx * dx + dy * dy
    local f = l2 > 0 and math.max(0, math.min(1, ((z.x - x0) * dx + (z.y - y0) * dy) / l2)) or 0
    return Planner.dist(x0 + dx * f, y0 + dy * f, z.x, z.y)
end

-- Step-back destination: the nearby open square that keeps every zombie farthest away in
-- time, away from walls, corners and trees that would pin or slow us, reached without
-- brushing past a standing zombie.
function Fight.retreatPoint(me, zeds, world)
    local best, bestScore
    for _, r in ipairs({ 1.6, 3.0 }) do
        for k = 0, 15 do
            local a = k * math.pi / 8
            local x, y = me.x + math.cos(a) * r, me.y + math.sin(a) * r
            local brushes = false
            for _, z in ipairs(zeds) do
                if not z.down and passDistance(me.x, me.y, x, y, z) < 1.0 then brushes = true; break end
            end
            if not brushes and world:walkable(x, y, me.z) and Motor.lineClear(me.x, me.y, x, y, me.z) then
                local p = { x = x, y = y }
                local worst = Combat.othersTime(p, zeds, nil)
                local open = 0
                for _, o in ipairs({ { 1, 0 }, { -1, 0 }, { 0, 1 }, { 0, -1 } }) do
                    if world:walkable(x + o[1], y + o[2], me.z) then open = open + 1 end
                end
                local score = math.min(worst, 8) + open * 0.35 - r * 0.1 - world:cover(x, y, me.z) * 1.5
                if not bestScore or score > bestScore then best, bestScore = p, score end
            end
        end
    end
    return best
end

-- A knocked-down zombie close enough to finish off.
function Fight.downedNear(s)
    for _, z in ipairs(s.all) do
        if z.down and z.dist < 4 then return true end
    end
    return false
end

-- Zombies that matter for the next few seconds of fighting.
local function nearby(s)
    local out = {}
    for _, z in ipairs(s.all) do
        if z.dist <= Fight.NEAR then out[#out + 1] = z end
    end
    return out
end
Fight.nearby = nearby

-- Close combat (Brain.closeQuarters over the snapshot).
function Fight.closeQuarters(s)
    return Brain.closeQuarters(s.all)
end

-- One line with everything Brain saw, positions relative to the survivor, so a decision can
-- be replayed in a unit test.
function Fight.describeSim(state, mode)
    local me, p = state.me, state.prof
    local parts = { string.format("mode=%s me=f%.2f,%.2f/b%.2f/m%s prof=r%.2f,m%.2f,s%.2f,d%.2f,h%d,a%.2f%s knock=%.2f",
        mode, me.fx, me.fy, me.busy, tostring(me.moving), p.range, p.minRange, p.swing, p.damage, p.hits, p.angle,
        p.unarmed and ",hands" or "", state.shoveKnock or 0) }
    for _, z in ipairs(state.zeds) do
        parts[#parts + 1] = string.format("z=%.2f,%.2f/v%.2f/n%.1f/s%.1f/st%.1f%s/dn%.1f/cl%.1f/b%s/%s/h%.2f%s",
            z.x - me.x, z.y - me.y, z.speed, z.noticeIn, z.seen, z.staggerLeft, z.staggerKind == "shove" and "s" or z.staggerKind == "bump" and "b" or "h",
            z.downLeft, z.climbs and math.max(0, z.climbs.over) or 0, z.biteAt and string.format("%.2f", z.biteAt) or "-", tostring(z.outcome), z.health,
            z.crawling and "/crawl" or z.fence and "/" .. z.fence.kind or z.climbOf and "/" .. tostring(z.climbOf.outcome) or "")
    end
    return table.concat(parts, " ")
end

-- Steps the simulator may take: open ground, a clear line, no trees at a jog or faster, and above the ground floor room
-- (EDGE, tiles) to come to a stand in before an edge it would fall over.
Fight.EDGE = 0.3
local function canMove(z)
    local world = Sense.world()
    return function(x0, y0, x1, y1, speed)
        if not world:walkable(x1, y1, z) or not Motor.lineClear(x0, y0, x1, y1, z) then return false end
        if speed > 2.5 and world:cover(x1, y1, z) >= 1 then return false end
        if z > 0 then
            local d = Planner.dist(x0, y0, x1, y1)
            local on = d > 1e-6 and (Rules.doom.moveStop * speed + Fight.EDGE) / d or 0
            if not Sense.floor(x1 + (x1 - x0) * on, y1 + (y1 - y0) * on, z) then return false end
        end
        return true
    end
end

-- The escape planner's current way out, for close combat while escaping: its next point
-- and the speed of the gait it runs at.
function Fight.routeGoal(ctl)
    local g = ctl.routeGoal
    if not g or (ctl.routeGoalT or -1e9) < Sense.now() - 2 then return nil end
    g = g.way and ctl.snap and Route.next(g.way, ctl.snap.me.x, ctl.snap.me.y) or g
    return { x = g.x, y = g.y, speed = ctl.model:playerSpeed(Gait.clear(ctl.routeGait or "run", ctl.summary and ctl.summary.all or {})) }
end

-- Brain's view of the moment (see Brain.lua): the snapshot, the survivor's state, the
-- weapon as this session knows it, the character, the fighting level, the escape route.
function Fight.view(ctl, player, snap, s, t, exit)
    local f = ctl.fight
    markUnreachable(f, s.all, t)
    local prof, learned = Fight.profile(ctl, player)
    local R = Rules.doom
    local busy = 0
    local recoil, free = Sense.recoilLeft(player), Sense.canAct(player)
    -- A strike under way guards for as long as it keeps us busy (a recoil does not); one aimed
    -- at the floor keeps the body from turning instead.
    local up, shoving, floor = Sense.guarding(player)
    local strikeIn, shoveIn = Sense.strikeIn(player, f.handLast)
    if recoil then
        busy = recoil
        strikeIn, shoveIn = math.max(busy, strikeIn), math.max(busy, shoveIn)
    elseif not free then
        -- What is under way takes its time, and its melee delay after that.
        local shove = player:isDoShove()
        local takes = shove and (floor and R.stompTime or prof.shove) or floor and prof.floorSwing or prof.swing or 0.95
        busy = f.swingStart and math.max(0.05, takes - (t - f.swingStart)) or 0.3
        local delay = shove and (floor and R.stompDelay / R.delayRate or prof.shoveDelay) or floor and prof.floorDelay or prof.delay
        strikeIn = busy + (delay or 0)
        shoveIn = busy + (shove and (delay or 0) or R.shoveAfter / R.delayRate)
    end
    local step = stepUnder(ctl, t)
    local trees = player:isInTrees() and Rules.facts.trees or { walk = 1, run = 1 }
    -- Seated, the survivor does nothing else before it is up (Rules.getUpTime: quick where it panics, as PlayerGetUpState
    -- has it, the run key being the player's) or out of the car it is in (the game's exit, Rules.engine.carExit, after a
    -- change of seats where it gets out by another's: carSwitch), which it leaves from that seat's outside place (`exit`,
    -- one of Sense.vehicle's exits: by default the first), where the car holds nothing off any more. With no way out of
    -- it at all, it goes nowhere.
    local me = snap.me
    local car = me.vehicle
    local rising = 0
    if car then
        exit = exit or car.exits[1]
        rising = exit and Rules.engine.carExit + (exit.switch and Rules.engine.carSwitch or 0) or math.huge
        local m = {}
        for k, val in pairs(me) do m[k] = val end
        if exit then m.x, m.y = exit.x, exit.y end
        m.vehicle = nil
        me = m
    elseif me.sitting then
        rising = Rules.getUpTime(player:isSittingOnFurniture(), (me.panic or 0) > 1, R)
    end
    if rising > busy then
        busy = rising
        strikeIn, shoveIn = math.max(busy, strikeIn), math.max(busy, shoveIn)
    end
    return {
        me = me, summary = s, prof = prof, learned = learned, toughness = Combat.toughness, rising = rising > 0 and rising or nil,
        step = step and { x = step.x, y = step.y, speed = step.speed, left = step.till - t } or nil,
        character = Sense.character(player, prof.item),
        level = ctl.opts.combatLevel or Combat.WINNABLE, plan = ctl.plan, fighting = ctl.tactic == "fight",
        free = free, busy = busy, strikeIn = strikeIn, shoveIn = shoveIn, guard = (up and not recoil) and busy or 0, shoving = shoving,
        floor = (floor and not recoil) and busy or 0, idleFor = Sense.idleFor(player, t), carry = f.carry,
        moving = ctl.moving or false, vx = ctl.motion and ctl.motion.vx, vy = ctl.motion and ctl.motion.vy, goIn = goIn(ctl, player, t),
        stopIn = stopIn(ctl, player), gait = gaitOf(ctl), bumpFor = f.bump and t - f.bump.t or nil, bumps = f.bump and f.bump.n or nil,
        -- (One that may not run only walks; among trees, at its in-trees clips' pace.)
        walk = ctl.model:playerSpeed("walk") * trees.walk, run = ctl.model:playerSpeed(snap.me.canRun == false and "walk" or "run") * trees.run,
        sprint = ctl.model:playerSpeed(snap.me.canRun == false and "walk" or "sprint") * trees.run,
        routeGoal = Fight.routeGoal(ctl), canMove = canMove(snap.me.z), near = Fight.NEAR, sight = Sense.sight(snap.me.z),
    }
end

-- From how far off a floor blow on zombie entry `e` meets its head or body, or its head alone, coming at
-- it from where we are (Sim.floorReachOf, Sim.headReachOf).
local function floorRange(me, e, prof, R, head)
    local dx, dy = e.x - me.x, e.y - me.y
    local d = math.max(1e-6, math.sqrt(dx * dx + dy * dy))
    return head and Sim.headReachOf(prof, R, e, dx / d, dy / d) or Sim.floorReachOf(prof, R, e, dx / d, dy / d)
end

-- Where to walk to strike zombie entry `e` from `stop` tiles off: at the zombie itself when the way to
-- it is clear; else (it stands in a tree's square, say, which nothing walks into) the nearest open
-- square's point that far from it with nothing between the two.
local function strikingPoint(me, e, stop)
    if Motor.lineClear(me.x, me.y, e.x, e.y, me.z) then return e.x, e.y, stop end
    local world = Sense.world()
    local bearing = math.atan2(me.y - e.y, me.x - e.x)
    for k = 0, 8 do
        -- From our side first, then round it either way.
        local a = bearing + math.ceil(k / 2) * (k % 2 == 0 and 1 or -1) * math.pi / 4
        local x, y = e.x + math.cos(a) * stop, e.y + math.sin(a) * stop
        if world:walkable(x, y, me.z) and Sense.sightClear(getCell(), x, y, e.x, e.y, me.z) then return x, y, 0.3 end
    end
    return e.x, e.y, stop
end

-- Carry out one of Brain's actions in the game.
function Fight.execute(ctl, player, snap, a, t, prof, why)
    local f = ctl.fight
    local me = snap.me
    local e = a.entry
    -- A pending ambush trigger belongs to an earlier decision.
    if a.kind ~= "ambush" and not a.trigger then f.waitFor = nil end
    if a.kind ~= "move" then f.step = nil end
    if (a.kind == "swing" or a.kind == "shove" or a.kind == "stomp") and e then
        f.last = { kind = a.kind, target = e, why = why }
        Fight.press(ctl, player, e, a.kind, prof, t)
    elseif a.kind == "ambush" and e then
        f.last = { kind = "wait", target = e, why = why }
        if ctl.moving then Motor.stop(ctl.motor, player); ctl.moving = false end
        ctl.goal = nil
        -- Bare hands meet it with a shove timed to land as it comes into reach; a zombie on the
        -- floor is struck once it is in reach (and the look on it: see the trigger).
        local floor = onFloor(e)
        local R = Rules.doom
        f.waitFor = { target = e.id, name = prof.name, untilT = t + 0.6, entry = (not floor) and e or nil, floor = floor, prof = prof, near = a.near,
            range = floor and floorRange(me, e, prof, R) or (prof.unarmed and Brain.shoveRange(e, R, nil, prof) or Brain.ambushRange(prof, e)),
            kind = (prof.unarmed and not floor) and "shove" or nil }
        Motor.face(player, e.id)
    elseif a.kind == "engage" and e then
        -- Walk at it and let the per-frame trigger strike the moment it is in reach.
        local floor = onFloor(e)
        local R = Rules.doom
        local reach = floor and floorRange(me, e, prof, R, a.head)
            or (prof.unarmed and Brain.shoveRange(e, R, nil, prof) or Brain.ambushRange(prof, e))
        f.last = { kind = "wait", target = e, why = why }
        approaching(f, e, t)
        ctl.gait = "walk"
        local x, y, arrive = strikingPoint(me, e, a.head and math.max(0.03, reach - 0.05) or math.max(0.3, reach - 0.15))
        ctl.goal = { x = x, y = y, z = me.z, why = "close combat: " .. why }
        Motor.goTo(ctl.motor, player, x, y, me.z, t, arrive)
        ctl.moving = true
        f.waitFor = { target = e.id, range = reach, name = prof.name, untilT = t + 0.6, engage = true,
            entry = (not floor) and e or nil, floor = floor, prof = prof,
            kind = (prof.unarmed and not floor) and "shove" or nil }
    elseif a.kind == "move" and (a.step or a.retreat) and stepUnder(ctl, t) then
        -- A step under way goes on: the planner keeps it, or steps back once more.
        f.last = { kind = "step", why = why .. " (continuing)" }
    elseif a.kind == "move" then
        local x, y = a.x, a.y
        -- A step back goes where the world allows (walls, corners, trees, zombies to brush past).
        if a.retreat and not canMove(me.z)(me.x, me.y, x, y, a.speed) then
            local p = Fight.retreatPoint(me, Fight.nearby(ctl.summary), Sense.world())
            if p then x, y = p.x, p.y end
        end
        f.last = { kind = "step", why = why }
        f.step = not a.trigger and { x = x, y = y, speed = a.speed, till = t + (a.dur or 0.6) } or nil
        ctl.gait = a.speed > ((ctl.model:playerSpeed("walk") + ctl.model:playerSpeed("run")) / 2) and "run" or "walk"
        ctl.goal = { x = x, y = y, z = me.z, why = "close combat: " .. why }
        -- (It goes on a little as it comes to a stand. Running into a zombie, the steering bends round none.)
        Motor.goTo(ctl.motor, player, x, y, me.z, t, math.max(0.1, Rules.normal.moveStop * a.speed))
        ctl.motor.through = a.charge
        ctl.moving = true
        if a.trigger and e then
            -- Walking out to meet it: strike the moment it is in reach.
            f.waitFor = { target = e.id, range = Brain.ambushRange(prof, e), name = prof.name, untilT = t + 0.6, entry = e, prof = prof }
        end
    else
        f.last = { kind = "wait", why = why }
        if ctl.moving then Motor.stop(ctl.motor, player); ctl.moving = false end
        ctl.goal = nil
        local n
        for _, z in ipairs(ctl.summary.all) do
            if not z.down and (not n or z.dist < n.dist) then n = z end
        end
        if n then Motor.face(player, n.id) end
    end
end

-- Fight when the plan is a fight (Planner.decide: ctl.plan). Returns true while the fight owns the turn.
function Fight.step(ctl, player, snap, s, t)
    local f = ctl.fight
    local me = snap.me
    Combat.toughness = Sense.lore().toughness
    local v = Fight.view(ctl, player, snap, s, t)
    local t0 = getTimestampMs()
    local r = Brain.fightStep(v, f)
    if not r.own then
        if r.over then log("fight over:", r.why) end
        if not ctl.tactic or ctl.tactic == "fight" then f.waitFor = nil end
        return false
    end
    if ctl.tactic ~= "fight" then log("fighting:", r.fightWhy or r.why, "with", v.prof.name) end
    ctl.tactic, ctl.fightWhy = "fight", r.fightWhy or r.why
    if me.sitting then Motor.standUp(player); return true end
    if ctl.opts.debug and r.state then log("sim state", Fight.describeSim(r.state, r.mode)) end
    if r.action then
        local why = string.format("%s, %d ms", r.why, getTimestampMs() - t0)
        Fight.execute(ctl, player, snap, r.action, t, v.prof, why)
        ctl.planWhy = why
    end
    return true
end

-- While running away: a strike, shove or step at close quarters when Brain finds it clearly
-- better than running the escape route. Returns true when the move was taken instead.
function Fight.opportunity(ctl, player, snap, s, t)
    local v = Fight.view(ctl, player, snap, s, t)
    local t0 = getTimestampMs()
    local a, why, st = Brain.escapeStep(v)
    if ctl.opts.debug and st then log("sim state", Fight.describeSim(st, "escape")) end
    if not a then return false end
    why = string.format("while escaping: %s, %d ms", why, getTimestampMs() - t0)
    Fight.execute(ctl, player, snap, a, t, v.prof, why)
    ctl.planWhy = why
    return true
end

-- Sit down to recover when nothing is close; stand when rested. Returns true while resting.
function Fight.rest(ctl, player, snap, s, t)
    local me = snap.me
    if not ctl.opts.rest then return false end
    local sitting = me.sitting
    if sitting and (me.endurance or 1) >= Fight.REST_FULL then
        Motor.standUp(player)
        return false
    end
    if not sitting and (me.endurance or 1) >= Combat.REST_ENDURANCE then return false end
    -- It stays down while nothing is coming at it (Threat.coming: attacking, chasing, closing in, on its way to a noise it
    -- made or to where it lost it) and no zombie not after it could see it where it sits (Threat.mightSee, its line to the
    -- survivor clear: Sense.sightClear). One standing about that has not noticed it, or has lost it and stands, does not get
    -- it up.
    local why
    for _, z in ipairs(s.engaged) do
        -- (Within what a plan looks at: one that could not be at it within the planner's horizon changes no plan yet.)
        if Threat.coming(z) and (z.ttc or 0) <= Rollout.HORIZON then why = "a zombie " .. tostring(z.activity or "coming"); break end
    end
    if not why then
        local radius = me.seeRadius and me.seeRadius.normal
        for _, z in ipairs(s.all) do
            if not z.engaged and Threat.mightSee(z, me, radius) and Sense.lineClear(z.x, z.y, me.x, me.y, me.z) then
                why = "a zombie that could see it"; break
            end
        end
    end
    if why then
        if sitting then
            Motor.standUp(player)
            log("getting up from resting: " .. why)
        end
        return false
    end
    if not sitting and not Motor.actionBusy(ctl.motor, player) then
        Motor.sit(ctl.motor, player)
        log(string.format("resting (endurance %.2f)", me.endurance or 0))
    end
    ctl.tactic = "rest"
    ctl.moving = false
    return true
end

-- Bandage the worst open wound when there is time: an escape that ends bleeding out is
-- not an escape. Bleeding parts first, then any unbandaged injury. Uses any item the game
-- accepts as a bandage, from the main inventory or a worn bag (vanilla actions).
Fight.TREAT_MARGIN = 9       -- s a zombie must still be away once it is done

function Fight.treat(ctl, player, s, t)
    if t < (ctl.fight.treatRetryT or 0) then return false end
    if #s.engaged > 0 and s.minTtc < Fight.TREAT_MARGIN then return false end
    if s.nearest < 6 then return false end
    local parts = player:getBodyDamage():getBodyParts()
    local part, bleeding
    for i = 0, parts:size() - 1 do
        local p = parts:get(i)
        if not p:bandaged() then
            if p:bleeding() and not bleeding then part, bleeding = p, true
            elseif not part and (p:scratched() or p:isCut() or p:bitten() or p:isDeepWounded()) then part = p end
        end
    end
    if not part then return false end
    ctl.fight.treatRetryT = t + 3
    local inv = player:getInventory()
    local bandage
    local function look(container)
        local items = container:getItems()
        for i = 0, items:size() - 1 do
            local item = items:get(i)
            if item:isCanBandage() and (not bandage or item:getBandagePower() > bandage:getBandagePower()) then bandage = item end
        end
    end
    look(inv)
    if not bandage then
        local worn = player:getWornItems()
        for i = 0, worn:size() - 1 do
            local item = worn:getItemByIndex(i)
            if item and instanceof(item, "InventoryContainer") then look(item:getInventory()) end
        end
    end
    if not bandage then ctl.fight.treatRetryT = t + 20; return false end
    -- The game's own actions, and how long they take.
    local move = bandage:getContainer() ~= inv and ISInventoryTransferAction:new(player, bandage, bandage:getContainer(), inv) or nil
    local apply = ISApplyBandage:new(player, player, bandage, part, true)
    if #s.engaged > 0 and s.minTtc < Motor.seconds(apply) + (move and Motor.seconds(move) or 0) + Fight.TREAT_MARGIN then return false end
    Motor.stop(ctl.motor, player)
    ctl.moving = false
    if move then
        move.zedwatch = true
        ISTimedActionQueue.add(move)
    end
    Motor.queue(ctl.motor, player, apply, "treat")
    ctl.tactic = "treat"
    log("bandaging", tostring(part:getType()), bleeding and "(bleeding)" or "")
    return true
end

-- With nothing after the survivor, a weapon is judged against as many zombies as the most this session has had after it at
-- once (ctl.mostEngaged, one at the least), of the sandbox's own kind (Sense.lore: a random lore's as Sense.zombieClass
-- takes an unknown one, fast), coming from one side a tile apart from the edge of close combat (Brain.CLOSE) on. Against
-- one, bare hands do about as well as most weapons; what a weapon is worth shows against several.
function Fight.reference(ctl, snap, t)
    local me, lore = snap.me, Sense.lore()
    local class = (lore.speed and lore.speed >= Model.SPRINTER and lore.speed <= Model.SHAMBLER) and lore.speed or Model.FAST
    local memory, zeds = Threat.newMemory(), {}
    for k = 1, math.max(1, ctl.mostEngaged or 1) do
        local id, d = "reference" .. k, Brain.CLOSE + (k - 1)
        memory.engagedUntil[id] = t + 60
        zeds[k] = { id = id, x = me.x + d, y = me.y + ((k % 2 == 0) and 1 or -1) * math.floor(k / 2), z = me.z, dist = d,
            class = class, down = false, targetsMe = true, seen = 1 }
    end
    return Threat.assess({ t = t, me = me, zeds = zeds }, ctl.model, memory)
end

-- Equip the weapon the survivor fares best with (Planner.betterWeapon over Planner.weaponPlay: the fight played out with
-- each, from wherever it is, Sense.weaponSources), when getting it into the hands, the game's own way (Motor.fetchSeconds),
-- is done before anything could reach the survivor. Bare hands are the one to beat when the hands are empty, the weapon
-- held otherwise; only a better one is taken. With nothing after the survivor (zombies about that have not noticed it
-- would only stand in the play), it is judged against what may come (Fight.reference), and getting it is done before
-- any of that arrives. Returns true when an equip was queued.
function Fight.arm(ctl, player, snap, s, t)
    if not ctl.opts.swapWeapons or t < (ctl.fight.armRetryT or 0) then return false end
    ctl.fight.armRetryT = t + Fight.ARM_INTERVAL
    local v = Fight.view(ctl, player, snap, s, t)
    local quiet = #(s.engaged or {}) == 0
    if quiet then v = setmetatable({ summary = Fight.reference(ctl, snap, t) }, { __index = v }) end
    local held = player:getPrimaryHandItem()
    local hands = { prof = Sense.unarmed(player), source = 0, seconds = 0 }
    hands.play = Planner.weaponPlay(v, hands.prof)
    local incumbent, best = hands, hands
    local time = (s.minTtc or math.huge) - Rules.engine.think
    local judged = Sense.weaponSources(player)
    for _, c in ipairs(judged) do
        local both
        if c.item == held then c.seconds = 0 else c.seconds, both = Motor.fetchSeconds(player, c.item) end
        if c.seconds < time then
            -- (One not in the hands is judged as it would be held: both hands for a two-hander.)
            c.prof = Sense.weaponProfile(player, c.item, both)
            c.play = Planner.weaponPlay(v, c.prof, Sense.hitsLeft(player, c.item), (not quiet) and c.seconds or 0)
            if c.item == held then incumbent = c end
            if Planner.betterWeapon(c, best) then best = c end
        end
    end
    if ctl.opts.debug or ctl.opts.decisionLog then
        local parts = {}
        for _, c in ipairs(judged) do
            parts[#parts + 1] = string.format("%s@%d %.1fs%s", tostring(c.item:getType()), c.source, c.seconds or -1,
                c.play and string.format(" %s/%d/%.2f/%.1f", tostring(c.play.safe), c.play.kills, c.play.dealt, c.play.cleared) or " (no time)")
        end
        log(string.format("arm: hands %s/%d/%.1f, best %s (%s, %.1fs: %s/%d/%.1f), to contact %.1fs, %s", tostring(hands.play.safe),
            hands.play.kills, hands.play.cleared, best.prof.name or "hands", tostring(best.source), best.seconds or 0,
            tostring(best.play.safe), best.play.kills, best.play.cleared, time, table.concat(parts, " ")))
    end
    if best == incumbent or not best.item or not Planner.betterWeapon(best, incumbent) then return false end
    Motor.stop(ctl.motor, player)
    ctl.moving = false
    if not Motor.equip(ctl.motor, player, best.item, best.source == Sense.SOURCES.attached) then return false end
    ctl.tactic = "arm"
    log(string.format("equipping %s from %s (%.1fs)%s", best.prof.name or "?", best.source, best.seconds,
        held and (" over " .. tostring(held:getDisplayName())) or " (empty-handed)"))
    return true
end

return Fight
