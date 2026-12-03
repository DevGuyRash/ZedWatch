-- ZedWatch close-combat brain. Pure Lua over plain tables: no game API.
--
-- Decides what the survivor does when zombies are close, by looking ahead in the Sim world
-- under the doom rules (Rules.lua): every candidate move (strike a zombie, strike it twice,
-- shove it, stomp it, ambush it as it walks into range, close in on it, run into it, step in one
-- of eight directions at a walk or a jog, hold, or run the escape route) is played two seconds
-- forward, and the outcome is scored. A landed bite outweighs everything; then come kills
-- and damage (damage counts as its share of a kill, sooner counting more), zombies left
-- reeling, bumps, and how soon anything could bite at the end. Planning with the worst case
-- means a move is only chosen if it still works when the engine's timing and dice go
-- against the survivor.
--
-- The same code decides in the game (Fight.lua adapts Sense's snapshot and carries the
-- choice out through Motor) and in the arena (tests/arena), which runs whole fights in the
-- Sim world. A think step is one call:
--   Brain.fightStep(view, memory)  fight when Combat says it can be won (or when cornered):
--                                  simulated moves at close quarters, positioning farther out
--   Brain.escapeStep(view)         while escaping: a strike, shove or step when clearly better
--                                  than running the escape route
-- and between think steps Brain.reflex strikes a zombie at hand. Underneath:
--   Brain.state(me, entries, prof, opts)   what the survivor sees -> a Sim state
--   Brain.choose(state, opts)              the best plan (and its outcome)
--   Brain.verdict(memory, ok, why, fighting)  hysteresis between fighting and leaving
-- Entries are shaped like Sense's snapshot entries (Sim.observe produces the same shape);
-- actions are Sim actions, with `entry` naming the zombie entry they aim at.

local Rules = require "ZedWatch/Rules"
local Sim = require "ZedWatch/Sim"
local Combat = require "ZedWatch/Combat"
local Model = require "ZedWatch/Model"
local Order = require "ZedWatch/Order"

local Brain = {}

-- Score weights per mode. "fight" values kills, "escape" ground covered along the escape
-- route, "survive" (cornered) only safety.
Brain.WEIGHTS = {
    fight = { bite = 1000, lunge = 600, drag = 400, fall = 150, kill = 15, damage = 35, stun = 2, danger = 40, progress = 0, effort = 0.5, move = 1, opening = 30, overload = 60 },
    escape = { bite = 1000, lunge = 600, drag = 400, fall = 150, kill = 4, damage = 8, stun = 3, danger = 60, progress = 12, effort = 0.2, move = 0 },
    survive = { bite = 1000, lunge = 600, drag = 400, fall = 150, kill = 6, damage = 12, stun = 4, danger = 70, progress = 0, effort = 0.2, move = 1 },
}
Brain.REFINE = 3               -- leading first moves refined with a second move
Brain.CLOSE = Rules.engine.lungeRange + 1   -- a pursuer this close (lunge range and a tile) is close combat ...
Brain.CLOSE_FIGHT = Rules.engine.lungeRange -- ... in a fight, one within lunge range: farther off the next two seconds decide
                               -- nothing, and weighing them only ever keeps the survivor stepping back
Brain.ARMS_LENGTH = 1.5        -- ... and any zombie this close
Brain.SIM_ZEDS = 8             -- the nearest few zombies are played out ...
Brain.AHEAD = 4                -- ... of those that could matter within the horizon: that could come
                               -- within lunge range of anywhere the survivor gets to (a step, a
                               -- close-in) or of the escape route's next stretch
Brain.STEP_DIRECTIONS = { 5, 3 } -- steps are tried at a walk in the five of eight directions that
                               -- keep clearest, at a jog in the three clearest ...
Brain.RUN_DIRECTIONS, Brain.RUN_SECONDS = 2, 1.5 -- ... and a run this long at a jog in the two that keep it clearest
Brain.CHARGE, Brain.CHARGE_PAST = 2.0, 1.0 -- a zombie this close may be run into, going on this far past it
Brain.ROUTE_SLACK = 10         -- the escape route is kept unless a move scores this much better
Brain.STEP_KEEP = 4            -- ... and a step under way finished unless another does by this much
-- The frame-rate reflex: a zombie this close is struck at once. Alone it gets a swing (both
-- strikes guard: a bite from the front of the look does nothing during either); when
-- another could bite before a swing is over and answered (Brain.clearFor), within
-- REFLEX_SHOVE, or bare-handed, a shove, which lands sooner and frees us sooner for the next.
-- Too close for a blow, a shove if that is clear. Farther out with another coming, a shove
-- only if that is clear. Otherwise the moment is the planner's: it plays the moves out.
Brain.SWING_AHEAD = 0.5        -- a swing is tried this much farther off than one timed for the arrival
Brain.REFLEX_REACH = 0.85
Brain.REFLEX_INSIDE = 0.05     -- this little beyond a blow's least reach still calls for a shove
Brain.REFLEX_SHOVE = 0.6        -- armed, the reflex shoves rather than swings (another near) only this close
Brain.REFLEX_CRAWLERS = true    -- the reflex strikes a crawler in reach of a floor blow too (judged in the arena)
Brain.MEASURED_LUNGE = 0.3      -- a lunging zombie measured closing faster than this is timed by that speed

-- What the search found of the weights and distances above (`zw-lab tune --write`: Tuned.lua, generated) is set over them.
for path, value in pairs(require "ZedWatch/Tuned") do
    local at, parts = Brain, {}
    for part in path:gmatch("[^%.]+") do parts[#parts + 1] = part end
    if parts[1] == "Brain" then
        for k = 2, #parts - 1 do at = at and at[parts[k]] end
        if type(at) == "table" and at[parts[#parts]] ~= nil then at[parts[#parts]] = value end
    end
end

local dist = Sim.dist

-- Is zombie z coming for us right now (Combat.coming)?
Brain.pursuing = Combat.coming

-- Close combat: is any zombie close enough that the next two seconds decide it? With `fighting`,
-- one standing off (Combat.standsOff) is not, until it is at arm's length: it is walked up to
-- (Combat.position), not waited for.
function Brain.closeQuarters(entries, fighting)
    local close = fighting and Brain.CLOSE_FIGHT or Brain.CLOSE
    for _, z in ipairs(entries) do
        if z.biting or z.climbing then
            if z.dist <= close then return true end
        elseif z.down and not z.crawling then
            if z.dist <= 2.5 then return true end
        elseif z.dist <= Brain.ARMS_LENGTH or (z.dist <= close and Brain.pursuing(z) and not (fighting and Combat.standsOff(z))) then
            return true
        end
    end
    return false
end

-- Distance from (px, py) to the segment from (ax, ay) to (bx, by).
local function segmentDist(px, py, ax, ay, bx, by)
    local vx, vy = bx - ax, by - ay
    local l2 = vx * vx + vy * vy
    local u = l2 > 1e-9 and math.max(0, math.min(1, ((px - ax) * vx + (py - ay) * vy) / l2)) or 0
    return dist(px, py, ax + vx * u, ay + vy * u)
end

-- Could zombie entry z matter within the horizon H? Only if, at its pace, it could come
-- within lunge range (a crawler: bite range) of anywhere the survivor gets to by then: a
-- step or a close-in (Brain.AHEAD tiles), or the escape route's next stretch.
function Brain.relevant(z, me, R, H, goal)
    local reach = z.crawling and R.crawlerReach or R.lungeRange
    local closes = (z.speed or 0.6) * H
    if z.dist - closes <= reach + Brain.AHEAD then return true end
    if goal then
        local gx, gy = goal.x - me.x, goal.y - me.y
        local gl = math.sqrt(gx * gx + gy * gy)
        if gl > 1e-6 then
            local run = math.min(gl, (goal.speed or Model.playerPrior.run) * H)
            local d = segmentDist(z.x, z.y, me.x, me.y, me.x + gx / gl * run, me.y + gy / gl * run)
            if d - closes <= reach + 1 then return true end
        end
    end
    return false
end

-- How far ahead plans are played for a weapon timed as `prof` (Sim.timed) under R: at least
-- Sim.HORIZON, and long enough to see a swing through and what follows it answered (a think
-- step, then a shove landing, R.timing before a bite would): a slow weapon's long swing must
-- not hide where it leaves the survivor.
function Brain.horizon(prof, R)
    R = R or Rules.doom
    local tm = Sim.timed(prof, R)
    local late = (R.latency or 0) + (R.jitter or 0)
    local strike = prof.unarmed and tm.shove or tm.swing
    return math.max(Sim.HORIZON, late + strike + R.think + late + tm.shoveHitAt + R.timing)
end

-- What is left of zombie entry z's climb under R, `held` seconds into what it does (Rules.climbing), nil when it does
-- not climb: with whether it lies on the floor as the game shows it.
function Brain.climbs(z, R, held)
    if not z.climbing then return nil end
    local c = Rules.climbing(z.climb or { kind = "window" }, held, R)
    if z.prone then c.flop, c.up = math.min(c.flop, 0), math.max(c.up, 0.05)
    elseif z.prone == false and c.flop <= 0 then c.up = math.min(c.up, 0) end
    return c
end

-- Is zombie entry z, climbing, about to lie on the floor (and to be struck there, not before)?
function Brain.willLie(z)
    local c = Brain.climbs(z, Rules.doom, z.stateFor or 0)
    return c ~= nil and c.flop > 0 and c.up > c.flop
end

-- Is zombie entry z getting up (as the game shows it: past its middle it no longer counts as down)?
local function rising(z)
    return (z.state or ""):find("GetUp", 1, true) ~= nil
end

-- How long (s) the survivor's body may still carry on an earlier turn, as its look shows it (each
-- frame: looking (lx, ly), facing (fx, fy) at time t): from when its facing jumps to the other side
-- of the look while it is turning about (Sim.startsCarry) until the look is nearer that facing than
-- it was then, at most the profile's turnCarry. `memory` keeps the last facing and the jump.
Brain.FACING_MOVED = math.rad(3)
function Brain.carryLeft(memory, lx, ly, fx, fy, t, R)
    R = R or Rules.doom
    local function angle(ax, ay, bx, by)
        local c = ax * bx + ay * by
        return math.acos(c > 1 and 1 or (c < -1 and -1 or c))
    end
    local gap = angle(lx, ly, fx, fy)
    local m = memory
    if m.fx and angle(m.fx, m.fy, fx, fy) > Brain.FACING_MOVED then
        m.since = Sim.startsCarry(R, lx, ly, m.fx, m.fy, fx, fy) and t or nil
        m.gap = gap
    elseif m.since and gap < m.gap - 1e-3 then
        m.since = nil
    end
    m.fx, m.fy = fx, fy
    return m.since and math.max(0, (R.turnCarry or 0) - (t - m.since)) or 0
end

-- The Sim state for what the survivor sees. `me` = { x, y, fx, fy, lx, ly (where it looks),
-- endurance }, `entries` as Sense's, `prof` = the weapon profile. opts: { rules, busy, guard
-- (s a strike under way still guards), strikeIn, shoveIn (s until a strike, and a shove, may be pressed), shoving (that strike is a shove), floor (s a strike aimed at
-- the floor keeps the body from turning), idleFor (s it has stood idle), carry (s its body may still
-- carry on an earlier turn), moving, walk, run, sprint,
-- vx, vy, goIn, stopIn (moving, its velocity, s until it is under way and until it is where it goes), gait, bumpFor,
-- bumps (Sim's: how it goes, and when it last bumped a zombie), learned (what a blow does of what is expected of it, as this session has seen: Combat.learned),
-- character, near, goal (the escape route's goal), sight, proneIgnore (Sim's),
-- horizon (default: Brain.horizon for the weapon) }. Returns the state (with the horizon it
-- was built for) and the entries it uses, in the state's order.
function Brain.state(me, entries, prof, opts)
    opts = opts or {}
    local R = opts.rules or Rules.doom
    -- The weapon's strikes timed for this character under R (Rules.timing): from its type's
    -- animations and the character's combat speed, or scaled to the swing time learned in game.
    local c = opts.character
    local timed, cw = Rules.timed(prof, c, R)
    local H = opts.horizon or Brain.horizon(timed, R)
    local refs = {}
    for _, z in ipairs(entries) do
        if z.dist <= (opts.near or 20) and not z.otherFloor and Brain.relevant(z, me, R, H, opts.goal) then
            refs[#refs + 1] = z
        end
    end
    Order.sort(refs, function(a, b) return a.dist < b.dist end)
    for i = #refs, Brain.SIM_ZEDS + 1, -1 do refs[i] = nil end
    local zeds = {}
    for i, z in ipairs(refs) do
        local held = z.stateFor or 0
        local stagger, kind = 0, "hit"
        if z.staggered then
            local st = z.state or ""
            kind = st:find("Stagger", 1, true) and "shove" or st:find("Bumped", 1, true) and "bump" or "hit"
            stagger = (kind == "shove" and R.shoveStagger or kind == "bump" and R.bumpStagger or z.crawling and R.crawlerHit or R.hitReaction) - held
        end
        local outcome = z.outcome
        if outcome == "interrupted" then outcome = "fail" end
        local coming = Brain.pursuing(z)
        zeds[i] = {
            x = z.x, y = z.y, speed = z.speed or 0.6, crawling = z.crawling,
            downLeft = (not z.crawling and not z.climbing and (z.down or rising(z))) and Rules.downLeft(z.state, held, R, z.lieLeft) or 0,
            prone = z.prone, kneels = (z.prone and not z.down and not z.crawling and not z.climbing and not rising(z)) or nil,
            proneIn = (z.prone == false and z.down and not rising(z)) and math.max(0.05, R.fallStands - held) or nil,
            staggerLeft = math.max(0, stagger), staggerKind = kind,
            climbs = Brain.climbs(z, R, held), climbOf = z.climb,
            fence = (not z.climbing and not z.crawling and not z.down) and z.fence or nil,
            -- Pursuers come at once; others need a moment to notice (and to have seen us half
            -- a second before they can bite). A remote zombie's seen time is not replicated.
            noticeIn = coming and 0 or 1.0,
            seen = coming and math.max(z.seen or 0, z.targetsMe and 0 or R.seenToBite) or 0,
            health = z.health or Rules.zombieHealth(R, opts.toughness),
            -- What the game shows of it that a blow's damage and where it lands depend on, and
            -- how fast it lunges.
            hits = z.hits, takes = z.takes, takesHead = z.takesHead, takesLegs = z.takesLegs, pose = z.pose, hx = z.hx, hy = z.hy,
            lunge = z.lunge and math.max(z.speed or 0, z.lunge * R.lungeShare) or nil,
            lean = z.lean, leanMost = z.leanMost,
            -- It may come as the Sim has it, or not at all: both are played (Brain.choose).
            mayStay = not z.down and not z.staggered and not z.biting and Combat.staying(z) or nil,
            biteAt = z.biting and held or nil, outcome = outcome,
            -- The slow end of how it comes on, for a blow timed for its arrival: the closing
            -- speed measured (none for one reeling, biting, finding its way round or idling, which
            -- may stay where it is), where the fast end is the Sim's lunge.
            slowPace = (z.lunging ~= nil and not z.climbing) and math.max(0, z.approach or 0) or nil,
            -- (Only one that lunges now leans for sure: one that reels may reel on.)
            slowLean = z.lunging and (z.lean or R.lungeLean) or 0,
        }
        -- A zombie that has watched us for under half a second waits in its attack state
        -- (the engine's grace period): its bite clip starts only once it has.
        if z.biting and (outcome == nil or outcome == "start") and (z.seen or 1) < R.seenToBite then
            zeds[i].biteAt = (z.seen or 0) - R.seenToBite
        end
    end
    -- Damage a hit does: the weapon's, by what this session has seen of it and the endurance
    -- moodle.
    -- Live weapon profiles carry their character. Advance their endurance
    -- during the play. Recorded arena fixtures supply their authored scale.
    local liveEndurance = prof.item and me.endurance or nil
    local scale = liveEndurance ~= nil and 1 or Rules.enduranceDamage(me.endurance)
    local perHit = (prof.damage or 0) * (opts.learned or 1) * scale
    local sp = {
        range = prof.range, minRange = prof.minRange or 0, damage = perHit, hits = prof.hits or 1, shoveHits = prof.shoveHits,
        angle = prof.angle or 0.7, maxAngle = prof.maxAngle, unarmed = prof.unarmed, weaponType = cw.weaponType,
        endurance = prof.endurance, hitEndurance = prof.hitEndurance,
        maxRange = prof.maxRange, damageAt = prof.damageAt, critMultiplier = prof.critMultiplier,
        length = prof.length, stomp = prof.stomp and prof.stomp * scale or nil,
    }
    for key, v in pairs(timed) do sp[key] = v end
    local state = {
        character = c,
        me = {
            endurance = liveEndurance,
            x = me.x, y = me.y, fx = me.fx or 1, fy = me.fy or 0, lx = me.lx, ly = me.ly,
            busy = opts.busy or 0, strikeIn = opts.strikeIn, shoveIn = opts.shoveIn, guard = opts.guard or 0, shoving = opts.shoving or false, floorUntil = opts.floor or 0,
            idleFrom = opts.idleFor and -opts.idleFor or nil, carry = opts.carry,
            moving = opts.moving or false, vx = opts.vx, vy = opts.vy, goIn = opts.goIn, stopIn = opts.stopIn,
            gait = opts.gait, bumpFor = opts.bumpFor, bumps = opts.bumps,
            walk = opts.walk or Model.playerPrior.walk, run = opts.run or Model.playerPrior.run, sprint = opts.sprint or Model.playerPrior.sprint,
        },
        zeds = zeds,
        prof = sp, sight = opts.sight, proneIgnore = opts.proneIgnore,
        shoveKnock = Rules.shoveKnock(c and c or { strength = me.strength, endurance = Rules.enduranceLevel(me.endurance), heavy = me.heavyLoad, panic = me.panic }),
        bumpBase = Rules.bumpBase(c or { strength = me.strength }),
        horizon = H,
    }
    return state, refs
end

-- How fast zombie z (`d` tiles off) closes in, for timing a strike to land as it arrives. An
-- entry (Sense's snapshot, Sim.observe's, or Fight's view of a target this frame) says
-- what the game shows it doing now and how fast it was measured to close (`approach`):
-- lunging, it comes at that measured speed (a lunge was seen at 1.4 tiles/s, half the doom
-- lunge speed), or at the lunge speed (its own pace if faster) until one is measured; coming
-- on otherwise, at the measured speed; not coming (finding its way round, idling, turning), not
-- at all, so no strike is timed ahead of it: a blow pressed for an arrival that is not coming
-- lands early and misses. A Sim state zombie closes as the Sim moves it: once it comes, at the
-- lunge speed within lunge range. Bite timing and the fight verdict still assume the fastest
-- arrival (Sim.eta, Combat.reachTime): there the fast end is the worse one.
function Brain.closingSpeed(z, R, d)
    R = R or Rules.doom
    local reeling = z.staggered or z.down or z.biting or z.biteAt or (type(z.staggerLeft) == "number" and z.staggerLeft > 0)
        or (type(z.downLeft) == "number" and z.downLeft > 0)
    if reeling then return 0 end
    local pace = z.speed or 0.6
    if z.lunging ~= nil then
        local measured = z.approach or 0
        if z.lunging and not z.crawling then
            if measured > Brain.MEASURED_LUNGE then return measured end
            return math.max(z.lunge or R.lungeSpeed, pace)
        end
        if measured > 0.1 then return measured end
        return 0
    end
    if (z.noticeIn or 0) > 0 then return 0 end
    local lunge = z.lunge or R.lungeSpeed
    if not z.crawling and (d or z.dist or 9) <= R.lungeRange and pace < lunge then return lunge end
    return pace
end

-- How much farther off than a blow's reach zombie z's own place may be as the blow lands (Rules.lean):
-- an entry lunging at us leans, a state zombie that lunges as it comes does.
function Brain.leanOf(z, R, d)
    if z.crawling or z.staggered or z.down or z.biting or z.biteAt or (z.staggerLeft or 0) > 0 or (z.downLeft or 0) > 0 then return 0 end
    local lunging = z.lunging
    if lunging == nil then lunging = (z.noticeIn or 0) <= 0 and (d or z.dist or 9) <= R.lungeRange end
    return lunging and (z.lean or R.lungeLean) or 0
end

-- Distance at which an ambush swing starts on zombie z (an entry, or a Sim zombie `d` tiles
-- off): z closes in (Brain.closingSpeed) until the blow lands, and even the soonest the blow
-- can land (answered at once, the engine's fastest roll) must find it inside reach.
function Brain.ambushRange(prof, z, R, d)
    R = R or Rules.doom
    return prof.range - R.rangeMargin - 0.05 + Brain.leanOf(z, R, d) + Brain.closingSpeed(z, R, d) * Sim.timed(prof, R).hitEarly
end

-- The same for one struck only where the next blow reaches it too, as it reels (a nearer ambush).
function Brain.nearRange(prof, z, R, d)
    R = R or Rules.doom
    return prof.range - R.rangeMargin - 0.05 + Sim.nextLean(prof, R) - R.hitPushMost + Brain.closingSpeed(z, R, d) * Sim.timed(prof, R).hitEarly
end

-- Would a swing pressed now at zombie z (an entry, or a state zombie), `d` tiles off, be a shove instead:
-- its nearest part inside the weapon's MinRange?
function Brain.inside(prof, z, R, d)
    R = R or Rules.doom
    local lean = 0
    if z.biting then lean = R.biteLeanMost[z.outcome == "success" and "success" or "start"]
    elseif z.staggered and (z.state or ""):find("Bumped", 1, true) then lean = R.bumpLeanMost
    elseif z.staggered then
        local _, most = Rules.reelLean(z.stateFor or 0, R)
        lean = most
    elseif Brain.leanOf(z, R, d) > 0 then lean = z.leanMost or R.leanMost end
    return d - lean < (prof.minRange or 0)
end

-- Distance at which a shove at zombie z (an entry, or a state zombie `d` tiles off) should be
-- pressed: it lands once the engine answers and the shove reaches out, by when z has closed
-- in (Brain.closingSpeed), and should land a little inside reach.
function Brain.shoveRange(z, R, d, prof)
    R = R or Rules.doom
    local hit = (prof and Sim.timed(prof, R) or Rules.timing({ unarmed = true }, R)).shoveHitAt
    return R.shoveReach - 0.05 + Brain.leanOf(z, R, d) + Brain.closingSpeed(z, R, d) * (R.latency + hit)
end

-- How long a strike of `kind` ("swing", "shove", "floor" or "stomp") keeps the survivor from
-- answering anything else, with the weapon's timing under R (Sim.timed): from the press, the engine
-- answering at its latest, until free again and the melee delay over, and then until a guard can be up toward a
-- zombie `angle` radians off the strike's facing (default: behind it), pressed at once,
-- answered at the latest, the look turned to it (Sim.turnTime).
function Brain.commitment(prof, kind, R, angle)
    R = R or Rules.doom
    local tm = Sim.timed(prof, R)
    local late = (R.latency or 0) + (R.jitter or 0)
    local busy = kind == "swing" and tm.swing or kind == "floor" and tm.floorSwing or kind == "stomp" and R.stompTime or tm.shove
    -- The next may be pressed once the melee delay is over: the soonest, a shove.
    local wait = kind == "shove" and tm.shoveDelay or kind == "stomp" and R.stompDelay / R.delayRate or R.shoveAfter / R.delayRate
    return late + busy + wait + late + Sim.turnTime(R, angle or math.pi)
end

-- Can the survivor in world w commit to a strike of `kind` at zombie n: could no other zombie
-- land a bite (Sim.eta, wherever it comes from: a guard is not counted on) before the
-- survivor is free to answer it, turned from n to it? A slow weapon commits longer, so fewer
-- moments are clear, and one from behind is answered later than one beside n.
function Brain.clearFor(w, n, kind)
    local me = w.me
    local nx, ny = n.x - me.x, n.y - me.y
    local nd = math.sqrt(nx * nx + ny * ny)
    for _, z in ipairs(w.zs) do
        if z ~= n and not z.dead then
            local zx, zy = z.x - me.x, z.y - me.y
            local zd = math.sqrt(zx * zx + zy * zy)
            local c = (nd > 1e-6 and zd > 1e-6) and (nx * zx + ny * zy) / (nd * zd) or 1
            local angle = math.acos(c > 1 and 1 or (c < -1 and -1 or c))
            if Sim.eta(w, z, me.x, me.y) < Brain.commitment(w.prof, kind, w.R, angle) then return false end
        end
    end
    return true
end

-- The reflex's strike on zombie n in world w, or nil when no strike can help, and nil,
-- "plan" when the moment is the planner's: a shove only connects within its reach when it
-- lands (Rules.shoveReach), so out of it an armed survivor swings (both guard: a bite from
-- the front of the look does nothing during either) and a bare-handed one does not strike at
-- all. Inside the weapon's MinRange a swing would be a shove (Sim.nearestPart), so it is a
-- shove that is weighed, if it is clear. With another zombie able to bite before a strike is over
-- and answered, the reflex does not commit to it blindly: the planner weighs the moment. A
-- strike lands only in its cone around where the survivor looks, which turns after the
-- facing and may first carry on an earlier turn (Sim.strikeLands): one the look cannot come
-- round for in time is the planner's too (it turns to the zombie first).
function Brain.reflexKind(w, n, onlyShove)
    local R, me, prof = w.R, w.me, w.prof
    local d = dist(n.x, n.y, me.x, me.y)
    if not Sim.sees(w, n) then return nil, "plan" end
    -- Not while the last strike's melee delay runs.
    local canShove, canSwing = Sim.canPress(w, "shove"), Sim.canPress(w, "swing")
    if not canShove then return nil end
    local shoveReach = d <= R.shoveReach + Sim.leanOf(w, n)
    local shoveOk = shoveReach and Sim.strikeLands(w, n, "shove", false)
    if prof.unarmed or onlyShove then
        if shoveOk then return "shove" end
        return nil, shoveReach and "plan" or nil
    end
    if shoveOk and Sim.nearestPart(w, n) < (prof.minRange or 0) + Brain.REFLEX_INSIDE then
        -- Unless another could bite before the shove is over and answered: then the planner
        -- weighs it (a swing that only guards guards longer).
        if Brain.clearFor(w, n, "shove") then return "shove" end
        return nil, "plan"
    end
    if canSwing and Sim.strikeLands(w, n, "swing", false) and Brain.clearFor(w, n, "swing") then return "swing" end
    -- Another could bite before a swing is over and answered: a shove frees us sooner.
    if shoveOk and (d <= Brain.REFLEX_SHOVE or Brain.clearFor(w, n, "shove")) then return "shove" end
    return nil, "plan"
end

-- The reflex at the nearest crawler within reach of a floor blow (bare-handed, a stomp) that
-- is not reeling: a blow at it is aimed at the floor only as the press finds it there, in reach
-- and inside the look's cone, the look come round to it (Sim.strikeLands); no other zombie
-- may be able to bite before the strike is over and answered (Brain.clearFor: a floor strike
-- guards nothing); the blow must land before the crawler's own attack puts the survivor into
-- its hit reaction (a strike cut short lands nothing), and be expected to kill it under the rules
-- (one that does not leaves the survivor under its attack: the planner may step away instead).
-- nil, "plan" when the moment is the planner's.
local function floorAction(w, planned)
    local R, prof, me = w.R, w.prof, w.me
    local n, nd
    for _, z in ipairs(w.zs) do
        if not z.dead and z.crawling and z.stagger <= 0 and (not nd or z.d < nd) then n, nd = z, z.d end
    end
    if not n or (planned and planned.target == n.i) then return nil end
    local kind = prof.unarmed and "stomp" or "swing"
    if not Sim.canPress(w, kind) then return nil end
    local ux, uy = (n.x - me.x) / math.max(nd, 1e-6), (n.y - me.y) / math.max(nd, 1e-6)
    if nd > Sim.floorReachOf(prof, R, n, ux, uy) then return nil end
    local tm = Sim.timed(prof, R)
    local lands = (R.latency or 0) + (R.jitter or 0) + (prof.unarmed and R.stompHit or tm.floorHitAt)
    if Sim.eta(w, n, me.x, me.y) < lands then return nil, "plan" end
    if Sim.floorBlow(w, n, nd) < n.health then return nil, "plan" end
    -- (The one it would be aimed at: the engine's order may put another first.)
    if not Sim.strikeLands(w, n, kind, true) or Sim.floorAim(w, w.t, kind) ~= n then return nil, "plan" end
    -- A blow is aimed at the floor as it is pressed, and the engine answers up to latency and jitter later. With the look
    -- still turning then (a turn carried on takes it farther off first) one at the rim of the cone is in it no longer,
    -- and the blow is a standing one, which hits nothing on the floor: the look must have it with that much to spare
    -- (the arena's crawler-stunlock, round 5: pressed 60 degrees off a cone of 61, bitten). A turn is carried on only
    -- where one is under way or the press starts one, as Sim.strikeLands has it: the measured carry is of strikes
    -- pressed while the look was still turning.
    local lx, ly = Sim.lookAt(w, w.t, true)
    local carried = me.carryUntil > w.t or Sim.startsCarry(R, lx, ly, me.fx, me.fy, ux, uy)
    local spare = Sim.lookGap(w, n) + math.max(R.turnRate, R.turnIdleRate) * ((R.latency or 0) + (R.jitter or 0))
        + (carried and (R.turnCarryAngle or 0) or 0)
    if math.cos(math.min(math.pi, spare)) < Sim.cone(R, prof, kind == "stomp" and "stomp" or "swing", true) then return nil, "plan" end
    if not Brain.clearFor(w, n, prof.unarmed and "stomp" or "floor") then return nil, "plan" end
    return { kind = kind, target = n.i }
end

-- The reflex in world w (the survivor standing and free): the nearest standing zombie at
-- hand that is not reeling, unless the plan's next action strikes it, else a crawler in reach
-- of a floor blow (floorAction). Returns the action or nil.
local function reflexStanding(w, onlyShove, planned)
    local n, nd
    for _, z in ipairs(w.zs) do
        if z.d <= Brain.REFLEX_REACH and z.stagger <= 0 and Sim.standing(z) and (not nd or z.d < nd) then n, nd = z, z.d end
    end
    if not n then
        if Brain.REFLEX_CRAWLERS and not onlyShove then return floorAction(w, planned) end
        return nil
    end
    if planned and planned.target == n.i then return nil end
    local kind, why = Brain.reflexKind(w, n, onlyShove)
    if kind then return { kind = kind, target = n.i } end
    return nil, why
end

-- ... as it would stand, if it is under way (a strike stops it).
local function reflexAction(w, onlyShove, planned)
    if not w.me.moving then return reflexStanding(w, onlyShove, planned) end
    return Sim.stopped(w, function(at) return reflexStanding(at, onlyShove, planned) end)
end

-- Continuation for Sim.play: the reflex every step (standing, or walking up to a zombie to
-- strike it: what comes to hand meanwhile is struck at once), the plan's next move at think
-- steps.
local function control(w, planned, onTick)
    if not w.me.moving or w.me.engage then
        local a = reflexAction(w, false, planned)
        if a then return a end
    end
    if onTick then return planned end
    return nil
end
Brain.control = control

-- Candidate first moves. opts: { goal = { x, y, speed }, step = { x, y, speed, left } (the step under way, and s
-- of it left), canMove(x0, y0, x1, y1, speed), allow(kind, distance) -> false to rule a strike out (the user's
-- fighting level) }
function Brain.candidates(state, opts)
    opts = opts or {}
    local me, prof = state.me, state.prof
    local R = opts.rules or Rules.doom
    local out = {}
    local allow = opts.allow or function() return true end
    local walk, run = me.walk or Model.playerPrior.walk, me.run or Model.playerPrior.run
    local runs = run > walk + 0.1
    for i, z in ipairs(state.zeds) do
        local d = dist(z.x, z.y, me.x, me.y)
        local _, rises = Sim.floorTimes(R, z)
        -- One climbing is on its way over, where a blow may not pass, then lies on the floor, then stands up.
        local c = z.climbs
        local comesOver = c ~= nil and c.over > 0 and c.flop > 0
        local floor = z.crawling or z.kneels or (z.downLeft or 0) > rises or (c ~= nil and not comesOver and c.up > 0)
        if comesOver then
            -- It is struck as it lies there: from where it will come, or walked up to.
            if c.up > c.flop and d <= Brain.CLOSE then
                local reach = Sim.floorReachOf(prof, R, z, (z.x - me.x) / math.max(d, 1e-6), (z.y - me.y) / math.max(d, 1e-6))
                if allow("ambush", d) then out[#out + 1] = { { kind = "ambush", target = i, dur = 1.5 } } end
                if d > reach and allow(prof.unarmed and "stomp" or "swing", reach) and (not opts.canMove or opts.canMove(me.x, me.y, z.x, z.y, walk)) then
                    out[#out + 1] = { { kind = "engage", target = i, speed = walk } }
                end
            end
        else
            if floor then
                local reach = Sim.floorReachOf(prof, R, z, (z.x - me.x) / math.max(d, 1e-6), (z.y - me.y) / math.max(d, 1e-6))
                if not prof.unarmed and d <= reach and allow("swing", d) then out[#out + 1] = { { kind = "swing", target = i } } end
                if prof.unarmed and d <= reach and allow("stomp", d) then out[#out + 1] = { { kind = "stomp", target = i } } end
                -- Face it and strike it on the floor once the look has come round to it (the
                -- press must find it in the look's cone) and a crawler has come into reach.
                if (d <= reach or z.crawling) and d <= Brain.CLOSE and allow("ambush", d) then
                    out[#out + 1] = { { kind = "ambush", target = i, dur = 1.5 } }
                end
                -- Close in on a crawler or a downed zombie and strike it on the floor the
                -- moment it is in reach (a crawler bites from 1.3 tiles: met, not waited for).
                if d > reach and d <= Brain.CLOSE and allow(prof.unarmed and "stomp" or "swing", reach)
                    and (not opts.canMove or opts.canMove(me.x, me.y, z.x, z.y, walk)) then
                    out[#out + 1] = { { kind = "engage", target = i, speed = walk } }
                end
                -- ... or go on until the blow meets the head of one knocked down.
                local head = not z.crawling and Sim.headReachOf(prof, R, z, (z.x - me.x) / math.max(d, 1e-6), (z.y - me.y) / math.max(d, 1e-6))
                if head and d > head and d <= Brain.CLOSE and allow(prof.unarmed and "stomp" or "swing", head)
                    and (not opts.canMove or opts.canMove(me.x, me.y, z.x, z.y, walk)) then
                    out[#out + 1] = { { kind = "engage", target = i, speed = walk, head = true } }
                end
                -- ... or, bare-handed, step onto one knocked down and stomp it there: stood on, it does not get up
                -- (Sim.standsOn). The step ends half a step's reach short of where it lies, facing it, so that the step
                -- meets its spine. (Offered with a weapon too, it cost the arena kills: normal-stragglers lost two rounds
                -- of ten and town-wave a tenth of its kills, under LuaJIT.)
                if prof.unarmed and not z.crawling and not z.kneels and d <= Brain.CLOSE and allow("stomp", reach) then
                    local ux, uy = (z.x - me.x) / math.max(d, 1e-6), (z.y - me.y) / math.max(d, 1e-6)
                    local back = math.min(d, R.pinAhead / 2)
                    local x, y = z.x - ux * back, z.y - uy * back
                    local len = d - back
                    if len > 0.05 and (not opts.canMove or opts.canMove(me.x, me.y, x, y, walk)) then
                        out[#out + 1] = { { kind = "move", x = x, y = y, speed = walk, dur = len / walk + R.moveStart, pin = i },
                            { kind = "stomp", target = i } }
                    end
                end
            else
                if not prof.unarmed and d <= Brain.ambushRange(prof, z, R, d) + Brain.SWING_AHEAD and allow("swing", d) then
                    out[#out + 1] = { { kind = "swing", target = i } }
                    -- Two blows in a row: a reeling zombie is hit again before it recovers.
                    out[#out + 1] = { { kind = "swing", target = i }, { kind = "swing", target = i } }
                end
                if d <= Brain.shoveRange(z, R, d, prof) + 0.3 and allow("shove", d) then out[#out + 1] = { { kind = "shove", target = i } } end
                if not prof.unarmed and d <= 5 and (z.noticeIn or 0) <= 0 and (z.staggerLeft or 0) < 1.5
                    and allow("ambush", d) then
                    out[#out + 1] = { { kind = "ambush", target = i, dur = 1.5 } }
                    out[#out + 1] = { { kind = "ambush", target = i, dur = 1.5, near = true } }
                end
                -- Close in and strike: a zombie that stands still (or comes slowly) is met
                -- rather than waited for, also one just out of the strike's reach that will
                -- not come into it by itself (one that has not noticed us closes at nothing,
                -- one that may stay perhaps too). Bare hands shove it, to stomp it once it is down.
                local reach = prof.unarmed and R.shoveReach or prof.range
                local strikes = prof.unarmed and Brain.shoveRange(z, R, d, prof) or Brain.ambushRange(prof, z, R, d)
                if z.mayStay then strikes = math.min(strikes, reach - R.rangeMargin - 0.05) end
                if (d > reach + 0.3 or d > strikes) and d <= Brain.CLOSE and allow(prof.unarmed and "shove" or "swing", reach)
                    and (not opts.canMove or opts.canMove(me.x, me.y, z.x, z.y, walk)) then
                    out[#out + 1] = { { kind = "engage", target = i, speed = walk } }
                end
                -- Run into it: it reels from that for longer than from a shove, its bite over, and the survivor,
                -- unless it has just bumped another, goes on past it (Sim's bump).
                if runs and d <= Brain.CHARGE and d > 1e-6 and (z.staggerLeft or 0) <= 0 then
                    local len = d + Brain.CHARGE_PAST
                    local x, y = me.x + (z.x - me.x) / d * len, me.y + (z.y - me.y) / d * len
                    if not opts.canMove or opts.canMove(me.x, me.y, x, y, run) then
                        out[#out + 1] = { { kind = "move", x = x, y = y, speed = run, dur = len / run + R.moveStart, charge = i } }
                    end
                end
            end
        end
    end
    out[#out + 1] = { { kind = "wait", dur = 0.3 } }
    -- Steps of 0.6 s at a walk and at a jog, and runs, in the directions that keep clearest of the
    -- zombies: by how near the step passes each upright one, less how far it closes in
    -- meanwhile (a step straight into one is not worth playing out).
    local function steps(speed, dur, most)
        local found = {}
        for k = 0, 7 do
            local a = k * math.pi / 4
            local len = speed * dur
            local x, y = me.x + math.cos(a) * len, me.y + math.sin(a) * len
            if not opts.canMove or opts.canMove(me.x, me.y, x, y, speed) then
                local clear = 1e9
                for _, z in ipairs(state.zeds) do
                    if (z.downLeft or 0) <= 0 then
                        local c = segmentDist(z.x, z.y, me.x, me.y, x, y) - (z.speed or 0.6) * dur
                        if c < clear then clear = c end
                    end
                end
                found[#found + 1] = { x = x, y = y, clear = clear, k = k }
            end
        end
        table.sort(found, function(p, q) return p.clear > q.clear or (p.clear == q.clear and p.k < q.k) end)
        for k = 1, math.min(#found, most) do
            out[#out + 1] = { { kind = "move", x = found[k].x, y = found[k].y, speed = speed, dur = dur } }
        end
    end
    steps(walk, 0.6, Brain.STEP_DIRECTIONS[1])
    if runs then
        steps(run, 0.6, Brain.STEP_DIRECTIONS[2])
        steps(run, Brain.RUN_SECONDS, Brain.RUN_DIRECTIONS)
    end
    if opts.goal then
        -- The escape route: its next point, and, the route going on from there, as far on as the plan is played,
        -- where the ground allows.
        local g = opts.goal
        local speed = g.speed or run
        local x, y, d = g.x, g.y, dist(g.x, g.y, me.x, me.y)
        local far = speed * ((state.horizon or Sim.HORIZON) + Sim.AFTER)
        if d > 1e-6 and d < far then
            local ex, ey = me.x + (g.x - me.x) / d * far, me.y + (g.y - me.y) / d * far
            if not opts.canMove or opts.canMove(g.x, g.y, ex, ey, speed) then x, y = ex, ey end
        end
        out[#out + 1] = { { kind = "move", x = x, y = y, speed = speed, route = true } }
        -- ... and that way at a run, where it would sprint (sprinting into a zombie fells the survivor).
        if runs and speed > run + 0.1 then
            local l = math.max(1e-6, dist(x, y, me.x, me.y))
            local len = math.min(l, run * Brain.RUN_SECONDS)
            out[#out + 1] = { { kind = "move", x = me.x + (x - me.x) / l * len, y = me.y + (y - me.y) / l * len, speed = run, dur = Brain.RUN_SECONDS } }
        end
    end
    if opts.step and opts.step.left > 1e-6 then
        out[#out + 1] = { { kind = "move", x = opts.step.x, y = opts.step.y, speed = opts.step.speed, dur = opts.step.left, step = true } }
    end
    return out
end

function Brain.score(out, W, H)
    local s = 0
    if out.bites > 0 then
        s = s - W.bite * out.bites - W.bite * 0.5 * (1 - (out.firstBite or 0) / (H or Sim.HORIZON))
    end
    if out.dead then s = s - W.bite * 5 end
    if out.lunge then s = s - W.lunge end
    s = s - (W.fall or 0) * out.falls
    if out.crowd >= 3 then s = s - W.drag * (out.crowd - 2) end
    s = s + W.kill * out.killValue + W.damage * out.value + W.stun * (out.stun + out.knock) + (W.opening or 0) * (out.opening or 0)
    s = s - W.danger * out.danger - (W.overload or 0) * (out.overload or 0) + W.progress * out.progress - W.effort * out.effort * 100
    -- Moving for nothing loses to standing still (and keeps the survivor from dithering).
    s = s - (W.move or 0) * out.moved
    return s
end

-- The best plan from `state`. opts: { mode, rules, goal, canMove, allow, horizon (default:
-- the state's), weights }. Returns plan, score, outcome (with .runnerUp), and the escape
-- route's own score.
function Brain.choose(state, opts)
    opts = opts or {}
    local W = opts.weights or Brain.WEIGHTS[opts.mode or "fight"] or Brain.WEIGHTS.fight
    local H = opts.horizon or state.horizon or Sim.HORIZON
    local playOpts = { rules = opts.rules, horizon = H, goal = opts.goal, control = control, stopOnBite = true, opening = (W.opening or 0) > 0 }
    -- A zombie that may come at once or not at all (mayStay), or over a fence, or through a window, across its way
    -- or by another (fence): a plan is worth what it is worth either way, the worse of the two.
    local ways = { playOpts }
    local function way(key)
        local opts = { [key] = true }
        for k, v in pairs(playOpts) do opts[k] = v end
        ways[#ways + 1] = opts
    end
    local stays, fenced = false, false
    for _, z in ipairs(state.zeds) do
        stays, fenced = stays or z.mayStay ~= nil, fenced or z.fence ~= nil
    end
    if stays then way("hold") end
    if fenced then way("open") end
    -- What a plan is worth the first way, and then the rest of them: a plan can only be worth less for those, so
    -- they are played for the leading ones alone (settled: played every way).
    local function first(plan)
        local out = Sim.play(state, plan, playOpts)
        return { plan = plan, out = out, score = Brain.score(out, W, H) + (plan[1].step and Brain.STEP_KEEP or 0), settled = #ways == 1 }
    end
    local function settle(c)
        if c.settled then return end
        c.settled = true
        for k = 2, #ways do
            local played = Sim.play(state, c.plan, ways[k])
            local worth = Brain.score(played, W, H) + (c.plan[1].step and Brain.STEP_KEEP or 0)
            if worth < c.score then c.out, c.score = played, worth end
        end
    end
    local scored = {}
    local routeScore
    for _, plan in ipairs(Brain.candidates(state, opts)) do
        local c = first(plan)
        scored[#scored + 1] = c
        if plan[1].route then settle(c); routeScore = c.score end
    end
    local function better(a, b) return a.score > b.score end
    Order.sort(scored, better)
    local k = 1
    while k <= math.min(Brain.REFINE, #scored) do
        if scored[k].settled then k = k + 1
        else
            settle(scored[k])
            Order.sort(scored, better)
            k = 1
        end
    end
    local best = scored[1]
    -- Second moves for the leading candidates: strike the same zombie again (or one run into), shove the
    -- nearest, step back from the nearest.
    local allow = opts.allow or function() return true end
    for k = 1, math.min(Brain.REFINE, #scored) do
        local move = scored[k].plan[1]
        if not scored[k].plan[2] then
            local seconds = {}
            if move.target and allow(state.prof.unarmed and "shove" or "swing", 0) then
                seconds[#seconds + 1] = { kind = state.prof.unarmed and "shove" or "swing", target = move.target }
            end
            -- Having run into one: turn to it and strike it as it comes on again, or as it reels.
            if move.charge and allow(state.prof.unarmed and "shove" or "swing", 0) then
                if not state.prof.unarmed then seconds[#seconds + 1] = { kind = "ambush", target = move.charge, dur = 1.5 } end
                seconds[#seconds + 1] = { kind = "engage", target = move.charge, speed = state.me.walk or Model.playerPrior.walk }
            end
            local n, nd
            for i, z in ipairs(state.zeds) do
                local d = dist(z.x, z.y, state.me.x, state.me.y)
                if not nd or d < nd then n, nd = i, d end
            end
            if n and allow("shove", nd) then
                local z = state.zeds[n]
                -- (Not a wait, then a strike at one on the floor: the plan counts the strike pressed as it waits, which
                -- the game never does, as close combat decides anew before the wait is over, and so waits on: it stood
                -- on a downed zombie for a minute in run p19. Striking one on the floor sooner is never worse; facing it
                -- and striking once the look has come round, `ambush`, is the plan for that.)
                local _, rises = Sim.floorTimes(opts.rules or Rules.doom, z)
                local lying = z.crawling or z.kneels or (z.downLeft or 0) > rises
                if not (move.kind == "wait" and lying) then seconds[#seconds + 1] = { kind = "shove", target = n } end
                local dx, dy = state.me.x - z.x, state.me.y - z.y
                local l = math.sqrt(dx * dx + dy * dy)
                if l > 1e-6 then
                    local speed = state.me.walk or Model.playerPrior.walk
                    local x, y = state.me.x + dx / l * speed * 0.6, state.me.y + dy / l * speed * 0.6
                    if not opts.canMove or opts.canMove(state.me.x, state.me.y, x, y, speed) then
                        seconds[#seconds + 1] = { kind = "move", x = x, y = y, speed = speed, dur = 0.6 }
                    end
                end
            end
            for _, second in ipairs(seconds) do
                local c = first({ move, second })
                if c.score > best.score then
                    settle(c)
                    if c.score > best.score then best = c end
                end
            end
        end
    end
    best.out.runnerUp = scored[2] and (scored[2].plan[1].kind .. string.format(" %.0f", scored[2].score)) or nil
    if opts.explain then
        -- The leading candidates and what their scores are made of (traces only).
        local lines = {}
        local shown = { best }
        for k = 1, math.min(6, #scored) do if scored[k] ~= best then shown[#shown + 1] = scored[k] end end
        for _, c in ipairs(shown) do
            local parts = {}
            for _, a in ipairs(c.plan) do
                parts[#parts + 1] = a.kind .. (a.target and ("@" .. a.target) or "")
                    .. (a.kind == "move" and string.format("(%.1f,%.1f v%.1f%s)", a.x - state.me.x, a.y - state.me.y, a.speed, a.route and " route" or a.charge and " charge" or a.pin and " pin" or "") or "")
            end
            local o = c.out
            lines[#lines + 1] = string.format("%7.0f %-34s bites=%d kills=%d dmg=%.2f stun=%d danger=%.2f eta=%.2f crowd=%d prog=%.1f moved=%.1f",
                c.score, table.concat(parts, "+"), o.bites, o.kills, o.damage, o.stun, o.danger, o.nearestEta or 0, o.crowd, o.progress, o.moved)
        end
        -- How the best of them plays out.
        local watched = {}
        for k, v in pairs(playOpts) do watched[k] = v end
        watched.watch = function(w)
            local near = {}
            for _, z in ipairs(w.zs) do
                if not z.dead and z.d < 4 then
                    near[#near + 1] = string.format("%d@%.2f%s%s%s", z.i, z.d, z.biteT0 and "b" or "", z.stagger > 0 and string.format("s%.1f", z.stagger) or "",
                        z.down > 0 and string.format("d%.1f", z.down) or "")
                end
            end
            lines[#lines + 1] = string.format("      %.1f me %.2f,%.2f free %.2f guard %.2f %s%s| %s", w.t, w.me.x - w.x0, w.me.y - w.y0, w.me.free, w.me.guard,
                w.pending and w.pending.kind .. string.format("@%.2f ", w.pending.t) or "", w.late and "(" .. w.late.a.kind .. ") " or "", table.concat(near, " "))
        end
        Sim.play(state, best.plan, watched)
        best.out.explain = lines
    end
    return best.plan, best.score, best.out, routeScore
end

-- The frame-rate reflex: standing and free, a zombie at hand that is upright and not reeling
-- is struck at once. `entries` are shaped like Sense's snapshot entries, with live positions;
-- they become a Sim world as for planning (Brain.state), so the reflex in the game is the one
-- every plan is played with. opts: { onlyShove, rules, character, carry, moving, vx, vy, goIn, stopIn, strikeIn, shoveIn, sight, proneIgnore }. Returns the action kind,
-- the entry to strike and its distance, or nil.
local function liveWorld(me, entries, prof, opts)
    local R = opts.rules or Rules.doom
    local seen, from = {}, {}
    for _, z in ipairs(entries) do
        if not z.dead then
            local e = {}
            for k, v in pairs(z) do e[k] = v end
            e.dist = dist(z.x, z.y, me.x, me.y)
            seen[#seen + 1] = e
            from[e] = z
        end
    end
    local state, refs = Brain.state(me, seen, prof, { rules = R, character = opts.character, carry = opts.carry,
        moving = opts.moving, vx = opts.vx, vy = opts.vy, goIn = opts.goIn, stopIn = opts.stopIn, gait = opts.gait, strikeIn = opts.strikeIn, shoveIn = opts.shoveIn, sight = opts.sight, proneIgnore = opts.proneIgnore })
    return Sim.world(state, R), refs, from
end

function Brain.reflex(me, entries, prof, opts)
    local w, refs, from = liveWorld(me, entries, prof, opts or {})
    local a, why = reflexAction(w, opts and opts.onlyShove)
    if not a then return nil, why end
    local e = refs[a.target]
    return a.kind, from[e], e.dist
end

-- The entry on the floor that a strike of `kind` pressed now would be aimed at, whatever it is meant for, or
-- nil when it is a standing strike (Sim.floorAim). Arguments as Brain.reflex's.
function Brain.floorAim(me, entries, prof, kind, opts)
    local w, refs, from = liveWorld(me, entries, prof, opts or {})
    local z = Sim.floorAim(w, w.t, kind)
    return z and from[refs[z.i]] or nil
end

-- Think steps ------------------------------------------------------------------------
-- A view of the moment, built by Fight from Sense (or by the arena from the Sim world):
--   { me = { x, y, fx, fy, endurance, strength, heavyLoad, canStomp, proneIgnore }, summary = Threat
--     summary (s.all are the entries), prof, learned, toughness, character, level (Combat level),
--     cornered, fighting (in a fight now), free (can act now), busy, strikeIn, shoveIn (s until a
--     strike, and a shove, may be pressed), moving, vx, vy, goIn, stopIn (its velocity then, s until it is under way and until it is where it goes), step (a step of
--     ours under way: { x, y, speed, left }), walk, run,
--     sprint, routeGoal = { x, y, speed } or nil, canMove(x0, y0, x1, y1, speed), sight (Sim's), rules }

local SIM_WHY = { swing = "strike", shove = "shove", stomp = "stomp", ambush = "ambush", engage = "close in", move = "step", wait = "hold" }

-- Strikes the fighting level allows while escaping: at "never" only a shove at bite range
-- (self-defence), "only when cornered" anything at arm's length.
function Brain.escapeAllow(level)
    return function(kind, d)
        if level == Combat.NEVER then return kind == "shove" and d <= Combat.GRAB end
        if level < Combat.WINNABLE then return d <= Model.REACH + 0.25 end
        return true
    end
end

-- The best close-combat move for the view: an action (with .entry), or one with .route
-- when running the escape route wins. Returns the action, a reason, the state and outcome.
function Brain.close(v, mode, goal, allow)
    local state, refs = Brain.state(v.me, v.summary.all, v.prof, {
        rules = v.rules, busy = v.busy, strikeIn = v.strikeIn, shoveIn = v.shoveIn, guard = v.guard, shoving = v.shoving, floor = v.floor, idleFor = v.idleFor, carry = v.carry,
        moving = v.moving, vx = v.vx, vy = v.vy, goIn = v.goIn, stopIn = v.stopIn, gait = v.gait, bumpFor = v.bumpFor, bumps = v.bumps,
        learned = v.learned, toughness = v.toughness,
        character = v.character,
        walk = v.walk, run = v.run, sprint = v.sprint, near = v.near, goal = goal,
        sight = v.sight, proneIgnore = v.me.proneIgnore,
    })
    local plan, score, out, routeScore = Brain.choose(state, { mode = mode, goal = goal, step = v.step, canMove = v.canMove,
        allow = allow, rules = v.rules, explain = v.explain })
    local a = plan[1]
    -- The escape route is the long-term plan: keep it unless another move is clearly better.
    if goal and routeScore and not a.route and routeScore >= score - Brain.ROUTE_SLACK then
        a, score = { kind = "move", route = true }, routeScore
    end
    local act = {}
    for k, val in pairs(a) do act[k] = val end
    if a.target then act.entry = refs[a.target] end
    local why = string.format("%s (sim %.0f, bites %d, kills %d, next %s%s)", a.charge and "run into" or a.pin and "stand on it" or SIM_WHY[a.kind] or a.kind, score, out.bites,
        out.kills, tostring(out.runnerUp), (routeScore and not a.route) and string.format(", route %.0f", routeScore) or "")
    return act, why, state, out
end

-- Zombies that matter for positioning.
local function nearby(s, near)
    local out = {}
    for _, z in ipairs(s.all) do
        if z.dist <= (near or 20) then out[#out + 1] = z end
    end
    return out
end

-- Where to be while they come (the planner's choice: Rollout's first move) as an action.
function Brain.positionAction(p, v)
    local first = p.first or {}
    local e = first.target
    local walk = v.walk or Model.playerPrior.walk
    if first.kind == "meet" and e then
        -- One that comes is met on the way, the blow pressed the moment it is in reach; one that does not is walked up to.
        if Combat.staying(e) or e.down or e.crawling then return { kind = "engage", entry = e, speed = walk } end
        return { kind = "move", x = e.x, y = e.y, speed = walk, entry = e, trigger = true }
    elseif first.kind == "back" and p.back then
        local fast = false
        for _, o in ipairs(v.summary.all) do
            if not o.down and (o.speed or 0) > walk then fast = true end
        end
        return { kind = "move", x = p.back.x, y = p.back.y, speed = fast and (v.run or Model.playerPrior.run) or walk, dur = 0.8, retreat = true }
    elseif e then
        return { kind = "ambush", entry = e, dur = 0.6 }
    end
    return { kind = "wait", dur = 0.2 }
end

-- One think step of a fight. `v.plan` is the planner's choice (Planner.decide): the fight is its to start and to
-- end. Returns { own (the fight owns the turn), action, why, fightWhy (why we fight), mode, over (a fight just ended) }.
function Brain.fightStep(v, memory)
    local p = v.plan
    if not p or p.kind ~= "fight" then return { own = false, why = p and p.why or "no plan", over = v.fighting } end
    local why = p.why
    -- With nothing safe the fight is one at arm's length: strike or step when that beats running, and
    -- otherwise leave moving to the way out and its gait.
    if not p.safe then
        if not v.free then return { own = v.fighting, why = why, fightWhy = why } end
        if not Brain.closeQuarters(v.summary.all) then return { own = false, why = why } end
        local a, sw, st, out = Brain.close(v, "survive", v.routeGoal)
        if a.route then return { own = false, why = why, state = st, out = out } end
        return { own = true, action = a, why = sw, fightWhy = why, mode = "survive", state = st, out = out }
    end
    if not v.free then return { own = true, why = why, fightWhy = why } end
    if Brain.closeQuarters(v.summary.all, true) then
        local a, sw, st, out = Brain.close(v, "fight")
        return { own = true, action = a, why = sw, fightWhy = why, mode = "fight", state = st, out = out }
    end
    -- Farther out: where to be while they come.
    return { own = true, action = Brain.positionAction(p, v), why = (p.first and p.first.kind or "wait") .. ": " .. why, fightWhy = why, mode = "position" }
end

-- One think step while escaping: an action when a strike, shove or step at close quarters
-- clearly beats running the route, otherwise nil (keep running).
-- Can close combat set off toward (x, y) at `speed` unbitten, playing its every move under the worst (the planner's
-- check on a way out at arm's length: Planner.decide's `leaves`)? Out of close quarters it is not asked. Returns
-- whether it can and, where it cannot, how soon it is bitten.
function Brain.leaves(v, x, y, speed)
    if not Brain.closeQuarters(v.summary.all) then return true end
    local _, _, _, out = Brain.close(v, "escape", { x = x, y = y, speed = speed }, Brain.escapeAllow(v.level or Combat.WINNABLE))
    return out.bites == 0, out.firstBite
end

function Brain.escapeStep(v)
    if not v.free or not Brain.closeQuarters(v.summary.all) then return nil end
    local a, why, st, out = Brain.close(v, "escape", v.routeGoal, Brain.escapeAllow(v.level or Combat.WINNABLE))
    if a.route then return nil, why, st, out end
    return a, why, st, out
end

return Brain
