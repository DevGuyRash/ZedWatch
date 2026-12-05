-- ZedWatch rollout: one option played forward in a coarse world. Pure Lua over plain tables: no game API.
--
-- The planner (Planner.lua) has options: fight where it stands, walk out to meet what comes, fight backing off along a
-- way, leave along a way at a gait, leave and climb, hide behind a door. Each is played here over the next seconds
-- in the same model close combat is played in (Rules, Model), only coarser: zombies are points that come at the
-- survivor at their own paces, lunge within lunge range, start a bite within its reach and land it after its clips'
-- time; the survivor's strikes take what Rules.timed says, land where its look has turned to, hold what they hit for
-- the reaction the profile measured, and guard its front while they last. Nothing here is a threshold: every number
-- is the engine's (Rules.engine), measured (the profile) or the survivor's own (the weapon, the character, Model).
--
--   Rollout.cast(view, R)     the moment as a coarse world under rules R (doom: the worst measured; normal: the median)
--   Rollout.play(cast, option) -> outcome
--
-- An option: { fight (it strikes what comes into reach), meet (it walks up to what it means to strike), kite (it
--   backs off along `path` while two would be on it at once), path = { n, x, y, t (s until it is at each point),
--   bars = { { t, holds, round, fence (a low one: Sense.fence's record, which those behind climb) } } }, gait, speed (its pace), then_ (the pace left once a sprint's endurance is spent, down to
--   sprintLeast), delay (s it stays before it sets off), act = { seconds, away, landing, holds }, horizon, say (a function told what happens, for tracing a play), leave (s
--   after which a fight is broken off, once the strike under way is over, and the path taken), hold (s its hands are
--   busy from the start: a throw), blast = { at (s), x, y, kill (tiles from where it goes off that it kills or burns
--   within), reach (... that it hurts the survivor within), damage, clear (by zombie: false where its line from the
--   blast is not), burn (the fire kill rate, for one it sets alight) } (what is thrown goes off) }.
--   Without `fight` the survivor goes along the path, then does `act` if supplied. A `settle` play continues at the
--   destination for the rest of the horizon. A bar is a fence, a wall or a door put between it and what follows. Once it is
--   across (at path time t), those behind need `holds` seconds more (math.huge: they do not get across at all).
-- An outcome: { bites, at (s, the first bite), kills, dealt (kills and the shares of kills its blows did), cleared (s
--   until nothing was left to kill), time (s played),
--   spent (endurance), endurance, slack (s until anything could touch the survivor where the play left it), caught (s
--   until, going on as it went, a faster zombie has caught it up), close (tiles: how near anything that could bite
--   came), left
--   (zombies still coming), away (out of every zombie's reach), blasted (its own blast hurt it), blastKills (of the kills,
--   those its blast made: killed by it, or burnt to death by the fire it set within the play), first = { kind = "strike"|"meet"|"back"|"wait", target (the entry), x, y } (what
--   the survivor did first: positioning, for the controller) }.

local Rules = require "ZedWatch/Rules"
local Model = require "ZedWatch/Model"
local Threat = require "ZedWatch/Threat"
local Combat = require "ZedWatch/Combat"
local Order = require "ZedWatch/Order"

local Rollout = {}

Rollout.DT = 0.25        -- s a step of the coarse world while anything is near ...
Rollout.FAR_DT = 0.5     -- ... and while nothing is
Rollout.HORIZON = 30     -- s an option is played at most
Rollout.ZEDS = 24        -- maximum initial cast before the crowd screen is used
Rollout.SCREEN = 8       -- first arrivals in a crowd, with representatives from the other bearings
Rollout.APPROACH = 60    -- s at most that a fight's horizon waits for its first blow: it runs from when the fight begins

local sqrt, acos, huge, max, min = math.sqrt, math.acos, math.huge, math.max, math.min

local function dist(ax, ay, bx, by)
    local dx, dy = ax - bx, ay - by
    return sqrt(dx * dx + dy * dy)
end

local function rising(z)
    return (z.state or ""):find("GetUp", 1, true) ~= nil
end

-- A climb over a fence or through a window from `t` s into it (Rules.climbing), when what becomes of it is known
-- (`outcome`); when it is not, over at the soonest any of its outcomes is, with no time on the floor counted on.
local OUTCOMES = { "success", "lunge", "obstacle" }
local function climbOf(climb, t, R)
    local cl = Rules.climbing(climb, t, R)
    if Rules.facts.climbs[climb.kind or "fence"] and Rules.facts.climbs[climb.kind or "fence"][climb.outcome or ""] then return cl end
    for _, o in ipairs(OUTCOMES) do
        if Rules.facts.climbs[climb.kind or "fence"][o] then
            local each = Rules.climbing({ kind = climb.kind, outcome = o, started = climb.started }, t, R)
            if each.over < cl.over then cl.over = each.over end
        end
    end
    cl.flop, cl.up = cl.over, cl.over
    return cl
end

-- The moment as a coarse world. `v` is a view (Brain's: me, summary, prof, character, learned, toughness, walk, run,
-- sprint, busy).
function Rollout.cast(v, R, pursuit, full)
    local pause = type(pursuit) == "table" and pursuit.pause
    local me, prof = v.me, v.prof
    local tm = Rules.timed(prof, v.character, R)
    local doom = R.name == "doom"
    local clear = (v.level or Combat.WINNABLE) >= Combat.CLEAR
    local angle = prof.unarmed and R.shoveCone or prof.angle or R.shoveCone
    local c = {
        R = R, pursuit = type(pursuit) == "table" and pursuit, x = me.x, y = me.y, fx = me.lx or me.fx or 1, fy = me.ly or me.fy or 0,
        endurance = me.endurance or 1, busy = v.busy or 0,
        walk = v.walk or Model.playerPrior.walk, run = v.run or Model.playerPrior.run, sprint = v.sprint or Model.playerPrior.sprint,
        unarmed = prof.unarmed or false, canStomp = me.canStomp ~= false,
        range = prof.unarmed and R.shoveReach or (prof.range or 1) - R.rangeMargin,
        cone = acos(max(-1, min(1, angle))),
        swing = prof.unarmed and tm.shove or tm.swing, hitAt = prof.unarmed and tm.shoveHitAt or tm.hitAt,
        delay = prof.unarmed and tm.shoveDelay or tm.delay,
        shove = tm.shove, shoveHitAt = tm.shoveHitAt, shoveDelay = tm.shoveDelay,
        floorSwing = prof.unarmed and R.stompTime or tm.floorSwing, floorHitAt = prof.unarmed and R.stompHit or tm.floorHitAt,
        floorDelay = prof.unarmed and R.stompDelay / R.delayRate or tm.floorDelay,
        floorReach = prof.unarmed and R.stompReach or Rules.floorReach(prof, R),
        cost = prof.endurance or 0,
        perBlow = prof.unarmed and 0 or (prof.damage or 0) * (v.learned or 1) * R.damage,
        -- A blow at the floor lands on the part of the body its line meets (Rules.floorPart): close combat aims it at
        -- the head where it can (Brain's close-in "head"), which takes three times as much; at the worst on the body.
        floorBlow = (prof.unarmed and (prof.stomp or Rules.stomp(v.character, R))
            or (prof.damage or 0) * (v.learned or 1) * R.damage * max(R.floorBonus, R.crits > 0 and prof.critMultiplier or 0))
            * (doom and R.partDamage.body or R.partDamage.head),
        -- How often a strike knocks its zombie over: a shove by the game's roll, a weapon's blow when it is critical
        -- (each by the share of that the profile lets come true: none at the worst).
        knock = prof.unarmed and Rules.shoveKnock(v.character or { strength = me.strength, endurance = Rules.enduranceLevel(me.endurance),
            heavy = me.heavyLoad, panic = me.panic }) * R.knockdown or (prof.crit or 0) * R.crits,
        zx = {}, zy = {}, zv = {}, zl = {}, zw = {}, zh = {}, zk = {}, zt = {}, zc = {}, zf = {}, zs = {}, zm = {}, zb = {}, ref = {},
        zd = {}, zg = {}, zstandoff = {},
        -- A climber over a fence or through a window: on the floor from zfa until zfb (s; where that can be counted on),
        -- out of reach of any blow until zno (still on its way over), and, for one that still has its fence ahead of it
        -- (Sense.fence), that fence: zcr.
        zfa = {}, zfb = {}, zno = {}, zcr = {}, zgx = {}, zgy = {}, zn = {}, zdw = {},
        -- How far its steps carry at each gait (Rules.footstepRadius): one that has not noticed it and stays where it is comes
        -- once it hears them.
        -- (The room the survivor fights in and its floor: where its blows are heard from, Rules.hears.)
        room = me.room, floor0 = me.z or 0,
        noise = { sneak = Rules.footstepRadius("sneak", me.steps), walk = Rules.footstepRadius("walk", me.steps),
            run = Rules.footstepRadius("run", me.steps), sprint = Rules.footstepRadius("sprint", me.steps) },
    }
    -- Shut in a room (Sense.shutIn), those outside it come in only once its weakest door or window gives to all of them
    -- (Rules.shutHolds), by that one, one body after another, and none before its own walk to it; none at all where the
    -- room does not give.
    local shut, opens, gate = v.refuge or me.shut, huge, nil
    local population = v.summary.population or v.summary.all
    if c.pursuit then
        local all, included = {}, {}
        for _, z in ipairs(c.pursuit.entries or {}) do all[#all + 1], included[z] = z, true end
        for _, z in ipairs(population) do
            if not included[z] then all[#all + 1] = z end
        end
        population = all
    end
    local function outside(z)
        return z.shutOut or (v.refuge and not v.refuge.inside(z.x,z.y))
    end
    if shut then
        local k = 0
        for _, z in ipairs(population) do
            if outside(z) and not z.dead and not z.down and (not pursuit or not z.z or z.z == me.z) then k = k + 1 end
        end
        opens, gate = Rules.shutHolds(shut, v.outsideCount or k, R)
        c.inside, c.gate = shut.inside, gate
    end
    local list
    local cache = c.pursuit and not shut and c.pursuit
    if cache and cache.sortedView == v then
        list = cache.sortedZombies
    else
        local key = {}
        list = {}
        for j, z in ipairs(population) do
            if pause and j % Rollout.SCREEN == 0 then pause() end
            if (pursuit or not z.otherFloor) and not z.dead and (pursuit or not z.shutOut or gate) then
                list[#list + 1] = z
                key[z] = Combat.reachTime(me, z) + (z.shutOut and opens or 0)
            end
        end
        if pause then pause() end
        Order.sort(list, function(a, b) return key[a] < key[b] end, pause)
        if cache then cache.sortedView, cache.sortedZombies = v, list end
    end
    local limit = c.pursuit and #list > Rollout.ZEDS and Rollout.SCREEN or Rollout.ZEDS
    local n = min(#list, limit)
    if #list > n then
        -- The first arrivals can all come from the same street. Keep the first arrival
        -- from each remaining bearing as well, so leaving down it plays that zombie, and
        -- each bearing's fastest where it outpaces all kept from it: a sprinter behind
        -- two dozen nearer shamblers catches a survivor they never would.
        local covered, fastest, quickest, soonest, selected = {}, {}, {}, {}, {}
        local ordered = {}
        local total = #list
        for i = 1, total do
            if pause and i % Rollout.SCREEN == 0 then pause() end
            local z = list[i]
            local k = Threat.sector(z.x - me.x, z.y - me.y)
            local v = z.speed or 0
            if i <= limit then
                covered[k], fastest[k] = true, max(fastest[k] or 0, v)
                ordered[i], selected[z] = z, true
            elseif not covered[k] then
                n = n + 1
                ordered[n], covered[k], fastest[k], selected[z] = z, true, v, true
            elseif v > (fastest[k] or 0) then
                -- (The soonest of those that outpace all kept from its bearing, and the fastest of them.)
                soonest[k] = soonest[k] or z
                if not quickest[k] or v > (quickest[k].speed or 0) then quickest[k] = z end
            end
        end
        for k = 1, Threat.SECTORS do
            if soonest[k] then n = n + 1; ordered[n], selected[soonest[k]] = soonest[k], true end
            if quickest[k] and quickest[k] ~= soonest[k] then n = n + 1; ordered[n], selected[quickest[k]] = quickest[k], true end
        end
        if full then
            for _, z in ipairs(list) do
                if not selected[z] then n = n + 1; ordered[n] = z end
            end
        end
        c.omitted = n < total
        list = ordered
    end
    local queued = -huge   -- (when the last one came in through the gate)
    local queuedDoor = -huge  -- (... were its noticing cut short: Rollout.play's wake)
    for i = 1, n do
        if pause and i % Rollout.ZEDS == 0 then pause() end
        local z = list[i]
        local held = z.stateFor or 0
        local wait, floor, stays = 0, false, false
        if z.climbing then
            local cl = climbOf(z.climb or { kind = "window" }, held, R)
            wait = max(0, cl.over)
            if cl.up > cl.flop and cl.up > 0 then c.zfa[i], c.zfb[i] = max(0, cl.flop), cl.up end
            c.zno[i] = cl.up > cl.flop and max(0, cl.flop) or wait
        elseif not z.crawling and (z.down or rising(z)) then
            wait, floor = Rules.downLeft(z.state, held, R, z.lieLeft), z.down and true or false
        elseif z.staggered then
            local st = z.state or ""
            local kind = st:find("Stagger", 1, true) and R.shoveStagger or st:find("Bumped", 1, true) and R.bumpStagger
                or z.crawling and R.crawlerHit or R.hitReaction
            wait = max(0, kind - held)
        end
        -- One that has not noticed the survivor, or stands off: at the worst it comes in the moment noticing takes; as
        -- likely as not it stays where it is until the survivor is on it.
        -- (A pursuer knocked down is still one: it comes again once it is up.)
        local after = z.engaged or z.hunting or (pursuit and z.targetsMe)
        if not after then
            if doom then
                -- A wander can close the distance and acquire on the way, even out of sight now.
                -- Give it the entire approach in the adverse play; ordinary acquisition ranks cover.
                if not pursuit then wait, c.zn[i] = wait + Threat.NOTICE, Threat.NOTICE end
            else
                stays = true
            end
        elseif not pursuit and not doom and not z.down and not z.staggered and Combat.staying(z) then
            stays = true
        end
        c.zx[i], c.zy[i], c.zv[i] = z.x, z.y, max(z.speed or 0.6, 0.05)
        if shut and outside(z) and (not pursuit or not z.z or z.z == me.z) then
            -- (At the gate once it has walked there and those before it are through, and in when the gate gives. The
            -- survivor going out of the room opens the door on it where it is: `zg`, the wait it has of its own.)
            c.zd[i], c.zg[i] = true, wait
            if gate then
                -- (`zdw`: what the door alone holds it, its own walk there and those before it through: a sound it hears
                -- cuts its noticing short, never this.)
                c.zdw[i] = max(dist(z.x, z.y, gate.outX, gate.outY) / c.zv[i], opens, queuedDoor + R.zombieGap / c.zv[i])
                queuedDoor = c.zdw[i]
                wait = max(wait, dist(z.x, z.y, gate.outX, gate.outY) / c.zv[i], opens, queued + R.zombieGap / c.zv[i])
                queued = wait
                c.zx[i], c.zy[i] = gate.x, gate.y
            else
                wait = huge
            end
        end
        c.zl[i] = z.crawling and 0 or max(z.speed or 0, z.lunge and z.lunge * R.lungeShare or R.lungeSpeed or 0)
        if z.fence and not z.climbing then c.zcr[i] = z.fence end
        c.zw[i], c.zf[i], c.zs[i] = wait, floor, stays
        c.zstandoff[i] = pursuit and not doom and (z.stationary or Combat.standsOff(z)) or false
        -- (One that has not noticed the survivor but is on its way to a sound elsewhere goes on there meanwhile.)
        if stays and z.soundElsewhere and z.goalX then c.zgx[i], c.zgy[i] = z.goalX, z.goalY end
        -- One that stays is walked up to (an option's `meet`) when it stands off, when it is as good as on the survivor
        -- already, or when the player wants the area cleared.
        -- Never one behind a wall, a fence or a window (it comes over by itself, and walking up to it is walking out of
        -- shelter or into its hands), nor one the path finder found no way to.
        local apart = (z.z and z.z ~= c.floor0) or z.inside == false or (me.indoors or false) ~= (z.indoors or false) or z.fence ~= nil or z.across or z.unreachable or z.shutOut
        c.zm[i] = not apart and (not stays or after or clear or dist(me.x, me.y, z.x, z.y) <= R.lungeRange + 1) or false
        c.zh[i] = z.health or Rules.zombieHealth(R, v.toughness)
        c.zk[i], c.zt[i], c.zc[i] = z.hits or 0, z.takes or 1, z.crawling and true or false
        -- (A bite under way lands when what is left of its time is over.)
        if z.biting then c.zb[i] = math.max(0, (z.crawling and R.crawlerReact or R.biteLand) - held) end
        c.ref[i] = z
    end
    if c.pursuit then
        c.outdoorNoise, c.indoorNoise = {}, {}
        local steps = setmetatable({ indoors = false }, { __index = me.steps or {} })
        for _, gait in ipairs(Model.GAITS) do
            steps.indoors = false
            c.outdoorNoise[gait] = Rules.footstepRadius(gait, steps)
            steps.indoors = true
            c.indoorNoise[gait] = Rules.footstepRadius(gait, steps)
        end
    end
    c.n = n
    return c
end

-- Where a path is at path time `pt` (from segment k on): x, y, k.
local function along(path, pt, k)
    local n, pts = path.n, path.t
    while k < n and pts[k] < pt do k = k + 1 end
    local t1 = pts[k]
    if pt >= t1 then return path.x[k], path.y[k], k end
    local t0, x0, y0 = 0, path.x0, path.y0
    if k > 1 then t0, x0, y0 = pts[k - 1], path.x[k - 1], path.y[k - 1] end
    local f = t1 > t0 and (pt - t0) / (t1 - t0) or 1
    return x0 + (path.x[k] - x0) * f, y0 + (path.y[k] - y0) * f, k
end

-- First time a linear survivor segment meets an expanding circle. Squaring
-- |offset + velocity*t| = radius + speed*t gives the smaller nonnegative root.
local function intercept(dx, dy, vx, vy, radius, speed)
    local c = dx*dx + dy*dy - radius*radius
    if c <= 0 then return 0 end
    local b = dx*vx + dy*vy - radius*speed
    local disc = b*b - (vx*vx + vy*vy - speed*speed)*c
    if disc < 0 then return huge end
    local denom = sqrt(disc) - b
    return denom > 0 and c/denom or huge
end

local function wanderContact(w, t, dt, sx, sy, x, y, reach, bumpReach, speed, lunge, lungeRange)
    local start = max(0, w.at - t)
    if start >= dt then return huge, huge end
    local vx, vy = (x - sx)/dt, (y - sy)/dt
    local dx, dy = sx - w.x + vx*start, sy - w.y + vy*start
    local radius = w.radius
    if w.lunging then
        speed = lunge
    elseif lunge > speed then
        local into = intercept(dx, dy, vx, vy, radius + lungeRange, speed)
        if into <= dt - start then
            radius, start = radius + speed*into, start + into
            dx, dy = dx + vx*into, dy + vy*into
            w.lunging, speed = true, lunge
        end
    end
    local touch = intercept(dx, dy, vx, vy, radius + reach, speed)
    local bump = bumpReach and intercept(dx, dy, vx, vy, radius + bumpReach, speed) or huge
    w.radius = radius + speed*(dt - start)
    return touch <= dt - start and t + start + touch or huge, bump <= dt - start and t + start + bump or huge
end

local function moveDelay(R, dot)
    return dot < 0.7 and R.moveTurn or R.moveStart
end

local function heardAt(track, p, z, ear, radius, sx, sy, floor, room, ox, oy, at, doom, zombieFloor)
    if at <= track.listen or (z.otherTarget and not track.target) then return end
    if doom and track.target and at < track.bonus then return end
    ear.x, ear.y, ear.z, ear.hearing, ear.room = ox, oy, zombieFloor or z.z, z.hearing, z.room
    if Rules.hears(radius, sx, sy, floor, room, ear) then
        track.x, track.y, track.floor, track.sound, track.playerGoal = sx, sy, floor, true, true
        track.listen = at + p.soundInterval
    end
end

local median = math.log(2)
local function updatePursuit(track, p, R, z, ox, oy, sx, sy, x, y, floor, t, t1, gait, clear, out)
    local moving = x ~= sx or y ~= sy
    local recent = t < track.bonus
    local last = track.observation
    if not last then last = {}; track.observation = last end
    local doom = R.name == "doom"
    local view2 = p.view * p.view
    local rate = 0
    if not moving and last.x == x and last.y == y and last.ox == ox and last.oy == oy
        and last.floor == floor and last.gait == gait and last.recent == recent and last.target == track.target
        and last.lx == track.lx and last.ly == track.ly then
        rate = last.rate
    elseif (ox - x)^2 + (oy - y)^2 <= view2 then
        rate = p.observe(z, ox, oy, x, y, floor, moving, gait, recent, false, track.lx, track.ly, track.target, doom, track.z)
        if not moving then
            last.x, last.y, last.ox, last.oy, last.floor = x, y, ox, oy, floor
            last.gait, last.recent, last.target, last.rate = gait, recent, track.target, rate
            last.lx, last.ly = track.lx, track.ly
        end
    end
    if moving and doom and rate == 0 and (ox - sx)^2 + (oy - sy)^2 <= view2 then
        rate = p.observe(z, ox, oy, sx, sy, floor, moving, gait, recent, false, track.lx, track.ly, track.target, doom, track.z)
    end
    local dt = t1 - t
    track.ordinary = track.ordinary + rate * dt
    track.maySee = rate > 0
    local ordinary = (doom and rate > 0) or track.ordinary >= median
    local forced = false
    if recent and not ordinary and (ox - x)^2 + (oy - y)^2 <= view2 then
        rate = p.observe(z, ox, oy, x, y, floor, moving, gait, true, true, track.lx, track.ly, track.target, doom, track.z)
        track.forced = track.forced + rate * min(dt, track.bonus - t)
        forced = (doom and rate > 0) or track.forced >= median
    end
    local touch = clear and (ox - x)^2 + (oy - y)^2 <= (z.crawling and R.crawlerReach or R.biteReach)^2
    if not track.target and not ordinary then out.exposure = out.exposure + (1 - math.exp(-rate * dt)) end
    if ordinary or touch then
        if not track.target then out.noticed = out.noticed + 1 end
        track.target, track.forget, track.listen = true, t1 + p.memory, t1 + p.listen
        if ordinary then
            track.ordinary = 0
            track.bonus = max(t1 + p.bonus, track.knownFor or 0, p.goalUntilForgotten and track.forget or 0)
        end
    end
    if ordinary or forced or touch then
        track.forced, track.x, track.y = 0, math.floor(x) + 0.5, math.floor(y) + 0.5
        track.floor, track.sound, track.playerGoal = floor, false, true
    end
    if t1 > track.forget then
        track.target, track.bonus = false, 0
    elseif track.target and (ordinary or touch or t1 < track.bonus) and not track.sound then
        -- WalkTowardState uses the actual target while isTargetLocationKnown is true.
        -- When that clock ends, only the last successful sighting's square remains.
        return x, y, floor
    end
    return track.x, track.y, track.floor
end

function Rollout.play(c, opt)
    local R = c.R
    local doom = R.name == "doom"
    local H = opt.horizon or Rollout.HORIZON
    local H0 = H
    local p = c.pursuit
    local pause = p and p.pause
    local n = c.n
    local zx, zy, zw, zh, zk, zs, zf = {}, {}, {}, {}, {}, {}, {}
    local held, bite, dead, drop, lands, fair, door, walls = {}, {}, {}, {}, {}, {}, {}, {}
    -- (How many blows have landed, for how far they are heard, and one zombie's ear at a time: Rules.hears.)
    local blows, listener, heardNow = 0, {}, {}
    local tracks
    local floor = c.floor0
    -- Every one that has not noticed the survivor and hears a sound of `radius` made where it stands comes (Rules.hears:
    -- from where each stands now, its hearing, floor and room).
    -- (At the worst one that has not noticed comes anyway, once noticing takes (`zn`): hearing it, it comes now.)
    local function wake(radius, sx, sy, now, sourceFloor, sourceRoom)
        sourceFloor = sourceFloor or floor
        if sourceRoom == nil then
            if p then sourceRoom = p.tile(sx, sy, sourceFloor).room else sourceRoom = c.room end
        end
        for j = 1, n do
            if pause and j % Rollout.SCREEN == 0 then pause() end
            local unspent = c.zn[j] and not heardNow[j] and not dead[j] and c.zn[j] - min(c.zn[j], now) or 0
            if not dead[j] and (tracks or zs[j] or unspent > 0) then
                local z = c.ref[j]
                -- (One still outside the door it waits at hears from where it stands, not from the door.)
                local ex, ey = zx[j], zy[j]
                if door[j] then ex, ey = z.x, z.y end
                listener.x, listener.y, listener.z, listener.hearing, listener.room = ex, ey, z.z, z.hearing, z.room
                if tracks then
                    heardAt(tracks[j], p, z, listener, radius, sx, sy, sourceFloor, sourceRoom, ex, ey, now, doom, tracks[j].z)
                elseif Rules.hears(radius, sx, sy, sourceFloor, sourceRoom, listener) then
                    zs[j] = false
                    -- (One held behind a door or a window still waits for it to give.)
                    if unspent > 0 then zw[j], heardNow[j] = max(0, zw[j] - unspent, (c.zdw[j] or 0) - now), true end
                end
            end
        end
    end
    local zfa, zfb, zno, zcr = {}, {}, {}, {}
    for i = 1, n do
        if pause and i % Rollout.SCREEN == 0 then pause() end
        zx[i], zy[i], zw[i], zh[i], zk[i], zs[i], zf[i] = c.zx[i], c.zy[i], c.zw[i], c.zh[i], c.zk[i], c.zs[i], c.zf[i]
        held[i], drop[i] = 0, 0
        bite[i] = (not opt.seat or opt.seat <= 0) and c.zb[i] or nil
        door[i] = c.zd[i]
        zfa[i], zfb[i], zno[i], zcr[i] = c.zfa[i], c.zfb[i], c.zno[i], c.zcr[i]
    end
    -- (Shut in a room: still in it, the survivor has those outside it behind the door.)
    local inRoom = c.inside ~= nil
    local zv, zl, zt, zc, zm = c.zv, c.zl, c.zt, c.zc, c.zm
    local x, y, fx, fy, e = c.x, c.y, c.fx, c.fy, c.endurance
    local t, free, strikeFrom = 0, max(c.busy, opt.hold or 0), max(c.busy, opt.hold or 0)
    local guardFrom, guardTill, guardX, guardY = 0, -1, 1, 0
    local blowAt, blowOn, blowKind
    local path = opt.path
    local pt, pk, pathEnd = 0, 1, path and path.t[path.n] or 0
    local bars, bar = path and path.bars, 1
    local going, goFrom, gvx, gvy = false, 0, 0, 0
    local act, actTill, soundAt = opt.act, nil, nil
    -- (What it is committed to keeps it where it is until it is free.)
    local fight, kite, meet, delay = opt.fight, opt.kite, opt.meet, max(opt.delay or 0, c.busy)
    local lungeRange, bodyGap = R.lungeRange, R.bodyGap
    local late = (R.latency or 0) + (R.jitter or 0)
    -- When both clocks outlast a short, moving doom play, a new sighting
    -- cannot change the target's movement during the play.
    local knownThrough = p and doom and path and not fight and not opt.settle
        and min(H, delay + pathEnd + max(R.moveStart, R.moveTurn, R.moveBack) + (act and act.seconds or 0) + 2 * Rollout.FAR_DT)
    -- A bite lands this long after its zombie is within reach (a crawler's attack takes hold), and what stops it must
    -- land R.timing sooner; after a strike the soonest answer to another is a shove.
    local biteLead, crawlLead = R.biteNear + R.biteLand, R.biteNear + R.crawlerReact
    local shoveIn = R.shoveAfter / R.delayRate + c.shoveHitAt + R.timing
    local gaitCost = Model.enduranceCost[opt.gait or "walk"] or 0
    local out = { noticed = 0, exposure = 0, bites = 0, kills = 0, spent = 0, swings = 0, dealt = 0, blastKills = 0,
        hunting = 0, targets = 0, huntTime = 0, pursuit = p ~= nil, complete = not c.omitted }
    local skipped, endSlack, closestBound = 0, huge, huge
    if n > Rollout.ZEDS and knownThrough and opt.through and not act and not path.bars and not opt.blast then
        -- The bounding box contains the whole simulated way. Keep every zombie
        -- that can reach it before the play ends, and every one that could catch
        -- the survivor after the play. The others still bound the ending slack.
        local left, right, bottom, top = x, x, y, y
        for k = 1, path.n do
            left, right = min(left, path.x[k]), max(right, path.x[k])
            bottom, top = min(bottom, path.y[k]), max(top, path.y[k])
        end
        local px, py = path.x[path.n], path.y[path.n]
        local pace = opt.gait == "sprint" and min(opt.speed or 0, opt.then_ or 0) or opt.speed or 0
        local reach = max(R.bumpReach, R.landReach, R.crawlerLandReach, Model.REACH)
        for i = 1, n do
            if pause and i % Rollout.SCREEN == 0 then pause() end
            local speed = max(zv[i], zl[i])
            if speed <= pace and not bite[i] and not zcr[i] and not zno[i] then
                local dx, dy = max(left - zx[i], zx[i] - right, 0), max(bottom - zy[i], zy[i] - top, 0)
                local moves = knownThrough * speed
                local gap2 = dx*dx + dy*dy
                if gap2 > (moves + reach)^2 then
                    local remaining = dist(px, py, zx[i], zy[i]) - moves
                    local slack = (remaining - reach) / speed
                    if slack >= (opt.interval or 0) then
                        dead[i], skipped = true, skipped + 1
                        closestBound, endSlack = min(closestBound, sqrt(gap2) - moves), min(endSlack, slack)
                        local ref = c.ref[i]
                        if ref.engaged or ref.targetsMe or ref.hunting then out.hunting = out.hunting + 1 end
                    end
                end
            end
        end
    end
    if p then
        tracks = {}
        for i = 1, n do
            if pause and i % Rollout.SCREEN == 0 then pause() end
            local z = c.ref[i]
            local w = p.watchers[z] or {}
            local after = z.hunting or z.targetsMe or z.engaged
            local remote = z.remote and doom and after and not z.otherTarget
            local sound = z.hears or z.soundElsewhere
            local target = remote or z.targetsMe or (after and w.target ~= false and not sound and not z.otherTarget)
            local known = target and (remote or w.known == true or (w.known == nil and doom))
            if known and doom then sound = false end
            local unseen = w.unseen or (not known and not doom and min(p.bonus, p.memory) or 0)
            if remote then unseen = 0
            elseif not known and w.unknownFor then unseen = max(unseen, w.unknownFor) end
            local bonus = known and max(Rollout.DT, p.bonus - unseen, w.knownFor or 0) or 0
            local gx, gy = w.goalX or z.lastKnownX, w.goalY or z.lastKnownY
            if known and not gx then gx, gy = x, y end
            if sound and not gx then gx, gy = z.goalX, z.goalY end
            tracks[i] = { original = after, sound = sound, target = target, knownFor = w.knownFor, playerGoal = z.hears or target or (after and not z.soundElsewhere),
                bonus = bonus, forget = target and max(bonus, p.memory - unseen) or -huge,
                listen = (target or w.unseen) and p.listen - unseen or -huge, ordinary = 0, forced = 0,
                x = gx, y = gy, floor = w.goalZ or z.z or floor, standoff = c.zstandoff[i], z = z.z or floor }
            if z.pathLength and z.pathX and z.pathY and z.pathZ == floor and tracks[i].z ~= floor then
                local pace = doom and max(zv[i], zl[i]) or zv[i]
                tracks[i].stairsAt = zw[i] + max(z.pathLength, dist(z.x, z.y, z.pathX, z.pathY)) / pace
            end
            local wander = doom and not z.otherTarget and not (z.z and z.z ~= floor)
            zs[i] = not bite[i] and (not (gx or known or wander) or (z.z and z.z ~= floor))
        end
    end
    local close, nearestStep, alternateBite = closestBound, huge, huge
    local burnAt = {}
    local blast, blastDone = opt.blast, false
    if path then path.x0, path.y0 = c.x, c.y end

    local function setOff(ux, uy, t0)
        if going and gvx * ux + gvy * uy > 0 then gvx, gvy = ux, uy; return end
        local turn = going and R.moveBack or moveDelay(R, fx * ux + fy * uy)
        going, goFrom, gvx, gvy = true, t0 + turn, ux, uy
    end

    local leave = opt.leave
    while t < H - 1e-9 do
        if pause then pause() end
        -- Out of the room, its door is open to those behind it: they come on from where they are.
        if inRoom and not c.inside(x, y) then
            inRoom = false
            for i = 1, n do
                if door[i] then
                    door[i], zw[i] = false, min(zw[i], max(0, c.zg[i] - t))
                    zx[i], zy[i] = c.ref[i].x, c.ref[i].y
                end
            end
        end
        -- A fight that is left at `leave`: once free of what it is committed to, the survivor goes, along the path (on
        -- from where backing off has brought it, or from where it stands).
        if fight and leave and t >= leave - 1e-9 and t >= free - 1e-9 and not blowAt then
            fight, kite, meet = false, false, false
            if path and pt <= 0 then path.x0, path.y0 = x, y end
            going = false
        end
        -- Who is where: the nearest that could bite (`near`), the bite soonest to land (`urgent`), one reeling or
        -- on the floor in reach (`lying`), the one soonest in reach (`first`), the nearest that will not come by
        -- itself (`stayer`), and when each one's bite could land at the soonest (`lands`).
        -- A climber lies on the floor from its flop until it is up.
        for i = 1, n do
            if zfa[i] then
                if t >= zfb[i] - 1e-9 then zfa[i], zfb[i], zf[i] = nil, nil, false
                elseif t >= zfa[i] - 1e-9 then zf[i] = true end
            end
        end
        local near, nearD, urgent, urgentAt, lying, lyingD, stayer, stayerD
        local first, firstIn, nearest = nil, huge, huge
        local coming = 0
        for i = 1, (fight or not p) and n or 0 do
            if not dead[i] then
                local dx, dy = zx[i] - x, zy[i] - y
                local d = sqrt(dx * dx + dy * dy)
                local reach = (zc[i] or zf[i]) and c.floorReach or c.range
                if zs[i] then
                    lands[i] = huge
                    if zm[i] and (not stayerD or d < stayerD) then stayer, stayerD = i, d end
                    if p and meet and zm[i] and zw[i] <= 0 and held[i] <= t and d <= reach
                        and (not zf[i] or c.canStomp) and (not nearD or d < nearD)
                        and p.clear(zx[i], zy[i], x, y, floor, c.ref[i], tracks[i].z) then
                        near, nearD = i, d
                    end
                else
                    coming = coming + 1
                    if d < nearest then nearest = d end
                    local away = zw[i] > 0 and zw[i] or (held[i] > t and held[i] - t or 0)
                    local clear = not p or (tracks[i].z == floor
                        and (d > reach or p.clear(zx[i], zy[i], x, y, floor, c.ref[i], floor)))
                    if away <= 0 and clear then
                        if d < close then close = d end
                        if bite[i] and (not urgentAt or bite[i] < urgentAt) then urgent, urgentAt = i, bite[i] end
                        if d <= reach and (not nearD or d < nearD) then near, nearD = i, d end
                    elseif clear and d <= reach and not door[i] and (not lyingD or d < lyingD) and (c.canStomp or not zf[i])
                        and not (zno[i] and t < zno[i] - 1e-9)
                        and away > late + max(zf[i] and c.floorHitAt or c.hitAt, (zf[i] and c.floorSwing or c.swing) + c.shoveHitAt + R.timing - biteLead) then
                        -- (Struck as it reels or lies only where the blow lands before it is up, and the strike is over in time
                        -- to answer its first bite with a shove: a stomp begun as it rises leaves the survivor stamping as it
                        -- bites.)
                        lying, lyingD = i, d
                    end
                    local pace = max(zv[i], d <= lungeRange and zl[i] or 0)
                    local comes = away + max(0, d - reach) / pace
                    if comes < firstIn then first, firstIn = i, comes end
                    lands[i] = bite[i] and bite[i] - t
                        or away + max(0, d - (zc[i] and R.crawlerReach or R.biteReach)) / pace + (zc[i] and crawlLead or biteLead)
                end
            end
        end
        if fight and coming == 0 and not (meet and stayer) and (not p or out.kills == n) then out.cleared = out.cleared or t; break end
        -- A fight's horizon runs from its first blow: with what comes still far off, a horizon counted from now ends
        -- before the fight does, the fight seems to remove nothing, and the survivor walks away from one it would win
        -- (in the game a lone shambler eleven tiles off was walked away from for a whole round: run p7).
        if fight and out.swings == 0 and H < t + H0 then H = math.min(t + H0, H0 + Rollout.APPROACH) end

        local dt = (min(nearest, nearestStep) < lungeRange + 2 or blowAt or urgent) and Rollout.DT or Rollout.FAR_DT
        nearestStep = huge
        if p then dt = min(dt, H - t) end
        if path and not fight and pt < pathEnd and pathEnd - pt < dt then dt = max(0.05, pathEnd - pt) end
        -- (The survivor acts the moment it is free, not a step later.)
        if fight and free > t + 0.05 and free < t + dt then dt = free - t end
        -- (... and strikes what comes into reach as it does.)
        if fight and firstIn > 0.05 and firstIn < dt then dt = firstIn end
        -- (A step ends as a sound the survivor makes is heard, so what hears it starts then.)
        if soundAt and soundAt > t + 1e-9 and soundAt < t + dt then dt = soundAt - t end
        local t1 = t + dt
        local move, tx, ty, treach

        if fight then
            if not blowAt and t >= free - 1e-9 then
                local target, kind, d
                if urgent then
                    target, d = urgent, sqrt((zx[urgent] - x) ^ 2 + (zy[urgent] - y) ^ 2)
                    -- A bite under way is answered with what lands before it: a blow, else a shove.
                    kind = (zc[urgent] or zf[urgent]) and "floor" or (c.unarmed or not fair[urgent] and max(t, strikeFrom) + c.hitAt > urgentAt - R.timing) and "shove" or "swing"
                elseif near then
                    target, d, kind = near, nearD, (zc[near] or zf[near]) and "floor" or c.unarmed and "shove" or "swing"
                elseif lying then
                    target, d, kind = lying, lyingD, (zc[lying] or zf[lying]) and "floor" or (c.unarmed and "shove" or "swing")
                end
                local press, hitAt, takes, ux, uy
                if target then
                    ux, uy = (zx[target] - x) / max(d, 1e-6), (zy[target] - y) / max(d, 1e-6)
                    local dot = fx * ux + fy * uy
                    local off = acos(dot > 1 and 1 or (dot < -1 and -1 or dot))
                    hitAt = kind == "floor" and c.floorHitAt or kind == "shove" and c.shoveHitAt or c.hitAt
                    takes = kind == "floor" and c.floorSwing or kind == "shove" and c.shove or c.swing
                    local turn = max(0, (off - c.cone) / R.turnRate - hitAt)
                    local from = kind == "shove" and min(strikeFrom, free + R.shoveAfter / R.delayRate) or strikeFrom
                    press = max(t, from) + (going and R.moveStop or 0) + turn + late
                    -- Backing off is open: is striking this one now leaving another's bite unanswered? One whose bite
                    -- would land before this strike is over and a shove after it has landed, unless the strike guards
                    -- against it (from the front, landing while it lasts).
                    if kite and path and pt < pathEnd and target ~= urgent then
                        local answered = press - t + takes + shoveIn
                        for i = 1, n do
                            if i ~= target and not dead[i] and lands[i] < answered then
                                local ox, oy = zx[i] - x, zy[i] - y
                                local od = max(1e-6, sqrt(ox * ox + oy * oy))
                                local guarded = kind ~= "floor" and (ox * ux + oy * uy) / od >= R.guardDot and lands[i] + R.biteLate <= press - t + takes
                                if not guarded then target = nil; break end
                            end
                        end
                        if not target then move = "path" end
                    end
                end
                if target then
                    blowAt, blowOn, blowKind = press + hitAt, target, kind
                    free = press + takes
                    if opt.say then opt.say(string.format("%.2f press %s on z%d d=%.2f lands %.2f free %.2f%s", t, kind, target, d, blowAt, free, fair[target] and " (fair)" or "")) end
                    strikeFrom = free + (kind == "floor" and c.floorDelay or kind == "shove" and c.shoveDelay or c.delay)
                    if kind ~= "floor" then guardFrom, guardTill, guardX, guardY = press, free, ux, uy end
                    fx, fy, going = ux, uy, false
                    e, out.spent, out.swings = e - c.cost, out.spent + c.cost, out.swings + 1
                    if not out.first then out.first = { kind = "strike", target = c.ref[target] } end
                elseif move == "path" then
                    if not out.first then out.first = { kind = "back" } end
                elseif kite and path and pt < pathEnd and first then
                    -- Nothing in reach yet: with two coming so close together that the second's bite would be on it
                    -- before the first's blow is over and answered, it backs off now.
                    local answered = firstIn + c.swing + shoveIn
                    for i = 1, n do
                        if i ~= first and not dead[i] and lands[i] < answered then move = "path"; break end
                    end
                    if move and not out.first then out.first = { kind = "back" } end
                end
                if not target and not move and meet and ((first and zm[first]) or stayer) then
                    local m = (first and zm[first]) and first or stayer
                    local reach = (zc[m] or zf[m]) and c.floorReach or c.range
                    if sqrt((zx[m] - x) ^ 2 + (zy[m] - y) ^ 2) > reach then
                        move, tx, ty, treach = "to", zx[m], zy[m], reach
                        if not out.first then out.first = { kind = "meet", target = c.ref[m] } end
                    end
                end
                if not target and not move then
                    going = false
                    if first then
                        local fd = max(1e-6, sqrt((zx[first] - x) ^ 2 + (zy[first] - y) ^ 2))
                        fx, fy = (zx[first] - x) / fd, (zy[first] - y) / fd
                    end
                    if not out.first then out.first = { kind = "wait", target = first and c.ref[first] or nil } end
                end
            end
        elseif t < delay - 1e-9 then
            -- (It stays where it is for now: a way out judged for later.)
            if delay < t1 then t1 = delay; dt = t1 - t end
        elseif path and pt < pathEnd then
            move = "path"
        elseif act and not actTill then
            actTill = t + act.seconds
            -- (What it does there may be heard: a pane broken, `act.sound`, so far, so long after it starts.)
            if act.sound then
                soundAt = t + act.sound.at
                if soundAt > t + 1e-9 and soundAt < t1 then t1 = soundAt; dt = t1 - t end
            end
            going = false
        elseif (not act or t >= actTill - 1e-9) and not opt.settle then
            break
        end

        -- The survivor goes (from sx, sy: where a bite that lands within the step finds it, below).
        local sx, sy = x, y
        if move == "path" then
            local nx, ny = along(path, pt + dt, pk)
            local ux, uy = nx - x, ny - y
            local len = sqrt(ux * ux + uy * uy)
            if len > 1e-6 then
                if fight or not going then
                    setOff(ux / len, uy / len, t)
                    if t1 > goFrom then pt = pt + (t1 - max(t, goFrom)) end
                else
                    gvx, gvy = ux / len, uy / len
                    if p and t < goFrom then
                        t1 = min(t1, goFrom)
                        dt = t1 - t
                    else
                        pt = pt + dt
                    end
                end
                x, y, pk = along(path, pt, pk)
                fx, fy = gvx, gvy
            else
                pt = pt + dt
            end
            e, out.spent = e - gaitCost * dt, out.spent + max(0, gaitCost * dt)
            while bars and bars[bar] and bars[bar].t <= pt do
                local holds, round, fence = bars[bar].holds, bars[bar].round, bars[bar].fence
                local wall = p and bars[bar].wall
                for i = 1, n do
                    if not dead[i] and (not wall or (zx[i]-wall.x)*wall.dx + (zy[i]-wall.y)*wall.dy < 0.5) then
                        -- (One a tall fence cuts off is out of the play, as a dead one is, but no kill; one that goes
                        -- round it, `round` tiles more, is that much later at its own pace. A low fence, each on the side
                        -- the survivor came from climbs as it comes up to it.)
                        if fence then
                            if not zcr[i] and (zx[i] - fence.x) * fence.nx + (zy[i] - fence.y) * fence.ny > 0 then zcr[i] = fence end
                        elseif wall then walls[i] = wall
                        elseif round then zw[i] = zw[i] + round / max(zv[i], 0.05)
                        elseif holds == huge then
                            if not p then dead[i] = true end
                        else
                            zw[i] = zw[i] + holds
                        end
                    end
                end
                bar = bar + 1
            end
        elseif move == "to" then
            local ux, uy = tx - x, ty - y
            local d = sqrt(ux * ux + uy * uy)
            setOff(ux / d, uy / d, t)
            if t1 > goFrom then
                local len = min(c.walk * (t1 - max(t, goFrom)), max(0, d - treach * 0.9))
                x, y = x + gvx * len, y + gvy * len
                fx, fy = gvx, gvy
            end
        end

        -- A blow lands: on what is still in reach, from where the survivor now stands.
        if blowAt and blowAt <= t1 then
            local i, kind = blowOn, blowKind
            if not dead[i] then
                local dx, dy = zx[i] - x, zy[i] - y
                local d = sqrt(dx * dx + dy * dy)
                if fair[i] or d <= (kind == "floor" and c.floorReach or c.range) + ((bite[i] or d <= lungeRange) and kind ~= "floor" and R.lungeBonus or 0) then
                    if kind == "shove" then
                        held[i] = blowAt + R.shoveStagger
                        if d > 1e-6 then zx[i], zy[i] = zx[i] + dx / d * R.shovePush, zy[i] + dy / d * R.shovePush end
                        drop[i] = drop[i] + c.knock
                        if drop[i] >= 1 then drop[i], zw[i], zf[i], held[i] = 0, R.downFall + R.downLie + R.downGetUp, true, 0 end
                    else
                        local dmg = (kind == "floor" and c.floorBlow or c.perBlow) * Rules.enduranceDamage(e) * zt[i] * Rules.hitWeight(zk[i] + 1, R)
                        -- (What it does of a kill: for telling apart fights that have not finished one yet.)
                        out.dealt = out.dealt + math.min(dmg, max(zh[i], 0)) / c.zh[i]
                        zh[i], zk[i] = zh[i] - dmg, zk[i] + 1
                        if zh[i] <= 1e-9 then
                            dead[i] = true
                            out.kills = out.kills + 1
                        elseif zc[i] then
                            held[i] = blowAt + R.crawlerHit
                        elseif kind ~= "floor" then
                            held[i] = blowAt + R.hitReaction
                            -- (Knock-downs come as often as the chance says: every so many blows, not by dice.)
                            drop[i] = drop[i] + c.knock
                            if drop[i] >= 1 then drop[i], zw[i], zf[i], held[i] = drop[i] - 1, R.downFall + R.downLie + R.downGetUp, true, 0 end
                        end
                    end
                    zs[i] = false
                    if tracks then
                        local tr = tracks[i]
                        tr.target, tr.x, tr.y, tr.floor, tr.forget = true, x, y, floor, blowAt + p.memory
                        tr.sound, tr.playerGoal = false, true
                    end
                    if bite[i] and (fair[i] or blowAt <= bite[i] - R.timing) then bite[i], fair[i] = nil, nil end
                    -- It is heard as far as the loudest of the fight's blows so far, as R's luck has their rolls
                    -- (Rules.blowHeard).
                    blows = blows + 1
                    wake(Rules.blowHeard(blows, kind == "floor" and c.unarmed, R), x, y, blowAt)
                end
            end
            if opt.say then opt.say(string.format("%.2f blow %s on z%d: health %.2f held %.2f dead=%s", blowAt, kind, i, zh[i], held[i], tostring(dead[i]))) end
            blowAt = nil
        end

        -- What was thrown goes off: those within its reach, its line to them clear, take its damage (at the worst its
        -- least, and its reach less the scatter that may put it off its mark), or are set alight and burn to death in
        -- their time; the survivor within the reach that may hurt it is hurt, as bad as a bite.
        if blast and not blastDone and blast.at <= t1 then
            blastDone = true
            for i = 1, n do
                -- (One whose bite lands before the blast does within this step bites first: the bite stands.)
                if not dead[i] and not (bite[i] and bite[i] < blast.at) and dist(zx[i], zy[i], blast.x, blast.y) <= blast.kill
                    and (p and p.clear(zx[i], zy[i], blast.x, blast.y, floor, c.ref[i])
                        or not p and not (blast.clear and blast.clear[i] == false)) then
                    if blast.burn then
                        burnAt[i] = blast.at + Rules.burnSeconds(max(zh[i], 0), blast.burn)
                    elseif (blast.damage or 0) >= zh[i] then
                        out.dealt = out.dealt + max(zh[i], 0) / c.zh[i]
                        dead[i] = true
                        out.kills, out.blastKills = out.kills + 1, out.blastKills + 1
                    else
                        out.dealt = out.dealt + (blast.damage or 0) / c.zh[i]
                        zh[i] = zh[i] - (blast.damage or 0)
                    end
                end
            end
            if dist(x, y, blast.x, blast.y) <= blast.reach then
                out.bites, out.at, out.blasted = 1, blast.at, true
            end
        end
        for i = 1, n do
            if burnAt[i] and not dead[i] and burnAt[i] <= t1 then
                dead[i] = true
                out.kills, out.blastKills = out.kills + 1, out.blastKills + 1
            end
        end

        -- The zombies come. (Those that stay where they are come once the survivor is on them, or its steps reach them.)
        local heard = (move == "path" and going and c.noise[opt.gait or "walk"]) or (move == "to" and c.noise.walk) or 0
        local gait = move == "path" and opt.gait or move == "to" and "walk" or (not fight and opt.gait or "walk")
        local moving = x ~= sx or y ~= sy
        local tile = p and moving and p.tile(x, y, floor)
        local stepRadius = tile and (tile.indoors and c.indoorNoise[gait or "walk"] or c.outdoorNoise[gait or "walk"]) or 0
        local running = move == "path" and going and t1 > goFrom and (opt.gait == "run" or opt.gait == "sprint")
        local activity, pursuing = false, false
        for i = 1, n do
            if pause and i % Rollout.SCREEN == 0 then pause() end
            local track, gx, gy, gz, clear
            local wall = walls[i]
            local walled = wall and (zx[i] - wall.x)*wall.dx + (zy[i] - wall.y)*wall.dy < 0.5
                and (x - wall.x)*wall.dx + (y - wall.y)*wall.dy >= 0.5
            local z = c.ref[i]
            if tracks and not dead[i] then
                track = tracks[i]
                if track.stairsAt and track.stairsAt <= t1 then
                    zx[i], zy[i], track.z, track.stairsAt = z.pathX, z.pathY, z.pathZ, nil
                end
                local ox, oy = zx[i], zy[i]
                local outside = door[i] and zw[i] > 0
                if outside then ox, oy = z.x, z.y end
                local same = track.z == floor
                local d2 = (ox - x)^2 + (oy - y)^2
                if same and not outside and not walled and d2 <= lungeRange^2 then clear = p.clear(ox, oy, x, y, floor, z, track.z) end
                local idle = not track.x and t >= track.bonus and not bite[i]
                if knownThrough and track.target and not track.sound and min(track.bonus, track.forget) > knownThrough then
                    gx, gy, gz = x, y, floor
                else
                    gx, gy, gz = updatePursuit(track, p, R, z, ox, oy, sx, sy, x, y, floor, t, t1, gait, clear, out)
                end
                if stepRadius > 0 and t1 > track.listen then
                    local dx, dy = x - sx, y - sy
                    local f = max(0, min(1, ((ox - sx)*dx + (oy - sy)*dy) / (dx*dx + dy*dy)))
                    heardAt(track, p, z, listener, stepRadius, sx + f*dx, sy + f*dy, floor, tile.room, ox, oy, t1, doom, track.z)
                    if track.sound then gx, gy, gz = track.x, track.y, track.floor end
                end
                if not track.target and gx and outside and zw[i] == huge and c.inside(gx, gy) then
                    track.x, track.y, track.sound, gx = nil, nil, false, nil
                end
                if track.standoff and d2 <= (z.resumeWithin or R.biteReach)^2 then track.standoff = false end
                if track.standoff and not clear then gx, gy, gz = nil, nil, nil
                elseif track.standoff then gx, gy, gz = ox, oy, floor end
                if doom and same and not z.otherTarget then
                    if path and (idle or not gx) and not outside and not track.wander then
                        track.wander = { x = ox, y = oy, at = max(t + zw[i], held[i]), radius = 0 }
                    end
                    if not gx then gx, gy, gz = x, y, floor end
                end
                if track.target or (track.x and track.playerGoal) then
                    out.huntTime, pursuing = out.huntTime + dt, true
                end
                activity = activity or track.maySee or track.target or gx ~= nil or bite[i] ~= nil or track.stairsAt ~= nil
                    or (fight and meet and zm[i])
                zs[i] = not bite[i] and not (gx and track.z == gz) and not clear
                if not bite[i] and not same and not gx then zs[i] = true end
                local reachable, detour
                if not zs[i] and gx and not outside and not zcr[i] then
                    local goalX, goalY = gx, gy
                    if p.toward then
                        gx, gy, reachable, detour = p.toward(ox, oy, gx, gy, gz, z, walled)
                    elseif walled then
                        gx, gy, reachable = ox, oy, false
                    end
                    if reachable == false and not detour and not track.target and track.x == goalX and track.y == goalY then
                        track.x, track.y, track.sound = nil, nil, false
                    end
                end
                if doom and same and not outside and not zcr[i] then
                    local reach = zc[i] and R.crawlerReach or R.biteReach
                    local lead = zc[i] and crawlLead or biteLead
                    if detour then
                        track.uncertainAt = track.uncertainAt or max(t + zw[i], held[i])
                        local speed = max(zv[i], zl[i])
                        local gap = min(sqrt(d2), dist(ox, oy, sx, sy)) - dist(sx, sy, x, y)
                        local at = track.uncertainAt + max(0, detour - reach, gap - reach) / speed
                        track.detourAt = max(at, t, opt.seat or 0) + lead
                        if at <= t1 then alternateBite = min(alternateBite, track.detourAt) end
                    else
                        track.detourAt = nil
                    end
                    if track.wander then
                        local bumpReach = running and not zc[i] and R.bumpFall > 0 and R.bumpReach
                        local at, bump = wanderContact(track.wander, t, dt, sx, sy, x, y, reach, bumpReach, zv[i], zl[i], lungeRange)
                        if reachable ~= false and (not fight or moving) then
                            if bump < huge then out.bites, out.at, out.bumped = 1, min(bump, out.at or huge), true end
                            alternateBite = min(alternateBite, max(at, opt.seat or 0) + lead)
                        end
                    end
                end
            end
            local same = not p or (track and track.z == floor)
            if not dead[i] and not zs[i] and (not p or bite[i] or track.z == (gz or floor)) then
                local dx, dy = x - zx[i], y - zy[i]
                local d = sqrt(dx * dx + dy * dy)
                if p and not fight and zw[i] <= 0 and held[i] <= t and same then
                    close = min(close, dist(sx, sy, zx[i], zy[i]))
                end
                if zw[i] > 0 then
                    zw[i] = zw[i] - dt
                    if zw[i] <= 0 then zf[i] = false end
                elseif bite[i] then
                    if bite[i] <= t1 then
                        local at = bite[i]
                        -- (Judged from where the survivor is as it lands, not where the step leaves it: in a quarter of a
                        -- second a survivor getting under way covers the last tenths of a tile of a bite's reach, and a
                        -- bite that lands on it counted as one it had walked out of: the arena's normal-trio, round 4.)
                        local from = max(t, min(goFrom, t1))
                        local f = t1 > from and min(1, max(0, (at - from) / (t1 - from))) or 0
                        dx, dy = sx + (x - sx) * f - zx[i], sy + (y - sy) * f - zy[i]
                        d = sqrt(dx * dx + dy * dy)
                        local guarded = guardFrom <= at and guardTill >= at + R.biteLate and (-dx * guardX - dy * guardY) / max(d, 1e-6) >= R.guardDot
                        if fair[i] and blowAt and blowOn == i then
                            -- (Its answer is on its way: the blow that lands settles it.)
                        elseif d > (zc[i] and R.crawlerLandReach or R.landReach) or guarded
                            or not same
                            or (p and p.biteClear and not p.biteClear(zx[i], zy[i], sx + (x - sx)*f, sy + (y - sy)*f, floor)) then
                            bite[i], fair[i] = nil, nil
                            held[i] = at + (zc[i] and R.crawlerAgain - R.crawlerReact or R.biteFailDone - R.biteLand)
                        elseif held[i] > at then
                            -- (A blow landed on it first, too late to stop the bite by the engine's rule, but one on one.)
                            bite[i] = nil
                            if not fair[i] then out.bites, out.at = 1, at end
                            fair[i] = nil
                        else
                            bite[i] = nil
                            out.bites, out.at = 1, min(at, out.at or huge)
                            if opt.say then opt.say(string.format("%.2f BITE by z%d d=%.2f free %.2f guard %.2f..%.2f fair=%s blowOn=%s", at, i, d, free, guardFrom, guardTill, tostring(fair[i]), tostring(blowAt and blowOn))) end
                        end
                    end
                elseif held[i] > t then
                    -- it reels
                else
                    local reach = zc[i] and R.crawlerReach or R.biteReach
                    local v = zv[i]
                    local oldX, oldY = zx[i], zy[i]
                    local gx, gy = gx or (not track and x) or oldX, gy or (not track and y) or oldY
                    local ax, ay = gx - zx[i], gy - zy[i]
                    local direct = gx == x and gy == y
                    local gap = direct and d or sqrt(ax*ax + ay*ay)
                    if d <= lungeRange and zl[i] > v and (not track or (track.target and clear)) then v = zl[i] end
                    local lens = direct and (not track or clear) and bodyGap or 0
                    local len = min(v * dt, gap - lens)
                    if len > 0 then
                        zx[i], zy[i] = zx[i] + ax/gap*len, zy[i] + ay/gap*len
                        if track then track.lx, track.ly = ax/gap, ay/gap end
                    end
                    if track and track.x == gx and track.y == gy and gap <= max(0,len) then
                        track.x, track.y, track.sound = nil, nil, false
                    end
                    local remaining = direct and d - max(len, 0) or dist(x, y, zx[i], zy[i])
                    -- One come up to the fence ahead of it climbs it (Rules.climbing), as close combat plays it
                    -- (Sim): it lands on this side, lies on the floor where that can be counted on, no blow reaching
                    -- it until it lies there, and bites only once its climb is over. What becomes of the climb is known
                    -- only where it may not lunge (the sandbox says none do, or it is too far off).
                    local f, climbed = zcr[i], false
                    if f and (zx[i] - f.x) * f.nx + (zy[i] - f.y) * f.ny <= 0 then
                        zcr[i], climbed = nil, true
                        local lunges = f.lunges ~= false and sqrt((x - zx[i]) ^ 2 + (y - zy[i]) ^ 2) < R.climbLunge.within
                        local cl = climbOf({ kind = f.kind, outcome = not lunges and "success" or nil }, 0, R)
                        zw[i] = max(0, cl.over)
                        if cl.up > cl.flop then zfa[i], zfb[i] = t1 + max(0, cl.flop), t1 + cl.up end
                        zno[i] = t1 + (cl.up > cl.flop and max(0, cl.flop) or zw[i])
                        zx[i], zy[i] = zx[i] - f.nx * (cl.come + cl.rest), zy[i] - f.ny * (cl.come + cl.rest)
                    end
                    -- On the run the survivor bumps one on its feet this near, and may fall (Rules.bumpFall: at the worst it
                    -- does; sprinting it always does): a way that leads into one is no way.
                    local contact = not track or same and remaining <= max(reach, R.bumpReach)
                        and (zc[i] or (not p.attackClear or p.attackClear(zx[i], zy[i], x, y, floor)))
                    if p and same and not climbed then
                        nearestStep = min(nearestStep, remaining)
                        if contact or clear then close = min(close, remaining) end
                    end
                    if running and not climbed and not zc[i] and R.bumpFall > 0
                        and same then
                        local at
                        if contact and remaining <= R.bumpReach then
                            at = t1
                        elseif doom and d <= R.bumpReach + dist(sx, sy, x, y) + v * dt then
                            local rx, ry = sx - oldX, sy - oldY
                            local dx, dy = (x - zx[i]) - rx, (y - zy[i]) - ry
                            local length2 = dx*dx + dy*dy
                            if length2 > 0 then
                                local u = max(0, min(1, -(rx*dx + ry*dy) / length2))
                                if (rx + u*dx)^2 + (ry + u*dy)^2 <= R.bumpReach^2
                                    and (not p or not p.attackClear or p.attackClear(
                                        oldX + u*(zx[i] - oldX), oldY + u*(zy[i] - oldY),
                                        sx + u*(x - sx), sy + u*(y - sy), floor)) then
                                    at = t + u*dt
                                end
                            end
                        end
                        if at then out.bites, out.at, out.bumped = 1, min(at, out.at or huge), true end
                    end
                    if contact and not climbed and remaining <= reach and (not opt.seat or t1 >= opt.seat) then
                        local comes = t + max(0, d - reach) / v
                        bite[i] = comes + (zc[i] and crawlLead or biteLead)
                        -- One on one, the survivor free as it comes, close combat has it: its blow lands before the bite
                        -- (Brain plays that exchange move by move under the worst, and the arena's worst world has never
                        -- shown it lost). What can go wrong at this grain is another whose bite could land before that
                        -- exchange is over.
                        local mine = fight and ((not blowAt and free <= comes + 1e-9) or blowOn == i and blowAt ~= nil)
                        if mine then
                            local over = comes - t + c.swing + shoveIn
                            for j = 1, n do
                                if j ~= i and not dead[j] and not zs[j] and (lands[j] or huge) < over then mine = false; break end
                            end
                        end
                        fair[i] = mine
                        if opt.say then opt.say(string.format("%.2f z%d starts a bite at %.2f, lands %.2f fair=%s", t, i, comes, bite[i], tostring(fair[i]))) end
                    end
                end
            elseif p and not dead[i] and zw[i] > 0 then
                zw[i] = max(0, zw[i] - dt)
            elseif not p and zs[i] and not dead[i] then
                local gx = c.zgx[i]
                if gx and zw[i] <= 0 then
                    local ax, ay = gx - zx[i], c.zgy[i] - zy[i]
                    local gap = sqrt(ax * ax + ay * ay)
                    local len = min(zv[i] * dt, gap)
                    if len > 1e-9 then zx[i], zy[i] = zx[i] + ax / gap * len, zy[i] + ay / gap * len end
                end
                -- (While hiding, what it notices is the noticing's above.)
                local dx, dy = x - zx[i], y - zy[i]
                listener.x, listener.y, listener.z, listener.hearing, listener.room = zx[i], zy[i], z.z, z.hearing, z.room
                if dx * dx + dy * dy <= lungeRange * lungeRange or Rules.hears(heard, x, y, floor, c.room, listener) then zs[i] = false end
            end
            if track then
                if track.target or (track.x and track.playerGoal) then track.lostAt = nil
                elseif track.original and not track.lostAt then track.lostAt = t1 end
            end
        end
        if soundAt and t1 >= soundAt then
            local sound = act.sound
            wake(sound.radius, sound.x or x, sound.y or y, soundAt, sound.z, sound.room)
            soundAt = nil
        end
        t = t1
        if p and not doom and p.memory < huge and not inRoom and not fight and not act
            and (not path or pt >= pathEnd) and not out.pathGap then
            local gap = p.view
            for i, tr in ipairs(tracks) do
                if not dead[i] and tr.original and tr.z == floor and (tr.target or tr.playerGoal and tr.x) then
                    gap = min(gap, dist(x, y, zx[i], zy[i]))
                end
            end
            out.pathGap = gap
        end
        if alternateBite <= t then out.bites, out.at = 1, min(alternateBite, out.at or huge) end
        if out.bites > 0 then break end
        if p and fight and out.kills > 0 then
            out.cleared = not pursuing and (out.cleared or t) or nil
        end
        if p and not activity and not blowAt and not blast and not act and (not path or pt >= pathEnd) then
            if fight then out.cleared = out.cleared or t end
            break
        end
    end

    -- Where the play leaves it: how soon anything could touch the survivor if it stayed.
    -- And, going on as it went, when the first that is faster would have caught it up (`caught`, from the play's start):
    -- a way that only puts off being caught is no way out. A sprint lasts while there is endurance for it.
    local slack, left, caught = min(endSlack, max(0, alternateBite - t)), skipped, huge
    local pace = (not fight and not opt.settle and path) and (opt.speed or 0) or 0
    local moved = sqrt((x - c.x) ^ 2 + (y - c.y) ^ 2)
    local heading = moved >= 0.5 and pace > 0
    -- (A way that took it nowhere, one it has arrived at already, has no way it went to go on along: it stands. Played
    -- going on at its pace, an arrived goal among sprinters looked safe for minutes and the survivor stood in their ring.)
    if not heading then pace = 0 end
    local sprintEnds = (gaitCost > 0 and opt.gait == "sprint") and t + max(0, e - (opt.sprintLeast or 0)) / gaitCost or huge
    for i = 1, n do
        if pause and i % Rollout.SCREEN == 0 then pause() end
        if not dead[i] then
            left = left + 1
            local tr = tracks and tracks[i]
            if tr and tr.detourAt then slack = min(slack, max(0, tr.detourAt - t)) end
            if tr and tr.stairsAt then slack = min(slack, max(0, tr.stairsAt - t)) end
            if not zs[i] and (not tr or tr.z == floor) then
                local d = sqrt((zx[i] - x) ^ 2 + (zy[i] - y) ^ 2)
                local out_ = zw[i] + max(0, held[i] - t)
                -- (A fence still between it and the survivor is climbed first, over at the soonest at the worst.)
                local f = zcr[i]
                if f and (zx[i] - f.x) * f.nx + (zy[i] - f.y) * f.ny > 0 and (x - f.x) * f.nx + (y - f.y) * f.ny < 0 then
                    out_ = out_ + climbOf({ kind = f.kind }, 0, R).over
                end
                local s = out_ + max(0, d - Model.REACH) / zv[i]
                if s < slack then slack = s end
                if pace > 0 then
                    local at
                    if zv[i] > pace then
                        at = t + out_ + max(0, d - Model.REACH) / (zv[i] - pace)
                    elseif sprintEnds < huge and zv[i] > (opt.then_ or 0) then
                        -- (Its sprint over, it goes on at the pace it has left, the gap what the sprint made it.)
                        local gap = d + (pace - zv[i]) * max(0, sprintEnds - t - out_)
                        at = sprintEnds + max(0, gap - Model.REACH) / (zv[i] - (opt.then_ or 0))
                    end
                    if at and at < caught then caught = at end

                end
            end
        end
    end
    out.time, out.endurance, out.left, out.x, out.y, out.caught, out.close, out.lost = t, e, left, x, y, caught, close, 0
    if tracks then
        for i, track in ipairs(tracks) do
            if not dead[i] then
                if track.target then out.targets = out.targets + 1 end
                if track.target or (track.x and track.playerGoal) then
                    out.hunting = out.hunting + 1
                elseif track.original then
                    out.lost = out.lost + 1
                    out.lostAt = max(out.lostAt or 0, track.lostAt or 0)
                end
            end
        end
    end
    if act and out.bites == 0 then
        -- Out of every zombie's reach for as long as what it is behind holds (`holds`: a door's, from now), for the
        -- whole play when that is beyond its horizon.
        local holds = act.holds or huge
        out.away = (act.away and holds - t >= H0) or false
        if act.away then slack = max(0, holds - t) end
        if act.landing then slack = act.landing - t end
    end
    if opt.seat then
        out.away = opt.seat >= H0
        slack = max(slack, opt.seat - t)
    end
    out.slack = slack
    return out
end

return Rollout
