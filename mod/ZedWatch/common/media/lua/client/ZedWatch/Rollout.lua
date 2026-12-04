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
--   Without `fight` the survivor goes along the path and the play ends where the path does (after `act`, something done
--   standing there: a climb, a window); a bar is a fence, a wall or a door put between it and what follows: once it is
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
local Route = require "ZedWatch/Route"

local Rollout = {}

Rollout.DT = 0.25        -- s a step of the coarse world while anything is near ...
Rollout.FAR_DT = 0.5     -- ... and while nothing is
Rollout.HORIZON = 30     -- s an option is played at most
Rollout.ZEDS = 24        -- the zombies played: those that could be at the survivor soonest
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
function Rollout.cast(v, R, watchers, pause, holdUntil)
    local me, prof = v.me, v.prof
    local tm = Rules.timed(prof, v.character, R)
    local doom = R.name == "doom"
    local clear = (v.level or Combat.WINNABLE) >= Combat.CLEAR
    local angle = prof.unarmed and R.shoveCone or prof.angle or R.shoveCone
    local c = {
        R = R, x = me.x, y = me.y, fx = me.lx or me.fx or 1, fy = me.ly or me.fy or 0,
        endurance = me.endurance or 1, busy = v.busy or 0,
        exertion = Rules.exertion(me, v.character and v.character.fitness),
        jog = me.canRun == false and "walk" or "run",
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
        zd = {}, zg = {},
        -- A climber over a fence or through a window: on the floor from zfa until zfb (s; where that can be counted on),
        -- out of reach of any blow until zno (still on its way over), and, for one that still has its fence ahead of it
        -- (Sense.fence), that fence: zcr.
        zfa = {}, zfb = {}, zno = {}, zcr = {}, zgx = {}, zgy = {}, zn = {}, zdw = {},
        -- How far a pursuer finds the survivor again (Rules.visionRadius), and how long it remembers it beyond that
        -- (Rules.forget): Sense's, for the light, the weather and the sandbox, or at the worst the farthest any zombie sees
        -- and the longest any remembers.
        seeR = me.seeRadius and (doom and me.seeRadius.doom or me.seeRadius.normal) or Rules.visionRadius(1, 0, 0, doom and 1 or 2),
        forget = me.forget or Rules.forget({ memory = doom and 1 or 2 }),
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
    local function outside(z)
        return z.shutOut or (v.refuge and not v.refuge.inside(z.x,z.y))
    end
    if shut then
        local k = 0
        for _, z in ipairs(population) do
            if outside(z) and not z.dead and not z.down and (not watchers or not z.z or z.z == me.z) then k = k + 1 end
        end
        opens, gate = Rules.shutHolds(shut, v.outsideCount or k, R)
        c.inside, c.gate = shut.inside, gate
    end
    local list, key = {}, {}
    local sort = gate or not v.armProof and (not watchers or #population > Rollout.ZEDS)
    for _, z in ipairs(population) do
        if v.armProof and pause then pause() end
        if (watchers or not z.otherFloor) and not z.dead and (watchers or not z.shutOut or gate) then
            -- For a hold, even a pursuer that lunges the entire way cannot
            -- intercept beyond its travel plus bite reach. A fence, door
            -- or bite in progress still needs the stepper.
            local reached = true
            if holdUntil and not (gate or z.biting or z.climbing or z.fence) then
                local speed = max(z.speed or 0.6, R.lungeSpeed, (z.lunge or 0) * R.lungeShare)
                local reach = max(R.biteReach, R.crawlerReach, Model.REACH) + R.rangeMargin
                local dx, dy = z.x - me.x, z.y - me.y
                reached = dx * dx + dy * dy <= (speed * holdUntil + reach)^2
            end
            if reached and (not v.armVisible or z.hunting or z.engaged or z.climbing or z.fence
                or v.armVisible(me.x, me.y, z.x, z.y)) then
                list[#list + 1] = z
                if sort then key[z] = (v.armProof and Threat.reachTime(me, z) or Combat.reachTime(me, z)) + (z.shutOut and opens or 0) end
            end
        end
    end
    if sort then Order.sort(list, function(a, b) return key[a] < key[b] end, v.armProof and pause or nil) end
    local n = v.armProof and #list or min(#list, Rollout.ZEDS)
    if not watchers and #list > n then
        -- The first arrivals can all come from the same street. Keep the first arrival
        -- from each remaining bearing as well, so leaving down it plays that zombie, and
        -- each bearing's fastest where it outpaces all kept from it: a sprinter behind
        -- two dozen nearer shamblers catches a survivor they never would.
        local covered, fastest, quickest, soonest = {}, {}, {}, {}
        local total = #list
        for i = 1, total do
            local z = list[i]
            local k = Threat.sector(z.x - me.x, z.y - me.y)
            local v = z.speed or 0
            if i <= Rollout.ZEDS then
                covered[k], fastest[k] = true, max(fastest[k] or 0, v)
            elseif not covered[k] then
                n = n + 1
                list[n], covered[k], fastest[k] = z, true, v
            elseif v > (fastest[k] or 0) then
                -- (The soonest of those that outpace all kept from its bearing, and the fastest of them.)
                soonest[k] = soonest[k] or z
                if not quickest[k] or v > (quickest[k].speed or 0) then quickest[k] = z end
            end
        end
        for k = 1, Threat.SECTORS do
            if soonest[k] then n = n + 1; list[n] = soonest[k] end
            if quickest[k] and quickest[k] ~= soonest[k] then n = n + 1; list[n] = quickest[k] end
        end
    end
    local queued = -huge   -- (when the last one came in through the gate)
    local queuedDoor = -huge  -- (... were its noticing cut short: Rollout.play's wake)
    for i = 1, n do
        if pause then pause() end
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
        local after = z.engaged or z.hunting or (watchers and z.targetsMe)
        if not after then
            if doom then
                -- A wander can close the distance and acquire on the way, even out of sight now.
                -- Give it the entire approach in the adverse play; ordinary acquisition ranks cover.
                if not watchers then wait, c.zn[i] = wait + Threat.NOTICE, Threat.NOTICE end
            else
                stays = true
            end
        elseif not watchers and not doom and not z.down and not z.staggered and Combat.staying(z) then
            stays = true
        end
        c.zx[i], c.zy[i], c.zv[i] = z.x, z.y, max(z.speed or 0.6, 0.05)
        if outside(z) and (not watchers or not z.z or z.z == me.z) then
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
        -- (One that has not noticed the survivor but is on its way to a sound elsewhere goes on there meanwhile.)
        if stays and z.soundElsewhere and z.goalX then c.zgx[i], c.zgy[i], c.walkers = z.goalX, z.goalY, true end
        -- One that stays is walked up to (an option's `meet`) when it stands off, when it is as good as on the survivor
        -- already, or when the player wants the area cleared.
        -- Never one behind a wall, a fence or a window (it comes over by itself, and walking up to it is walking out of
        -- shelter or into its hands), nor one the path finder found no way to.
        local apart = z.inside == false or (me.indoors or false) ~= (z.indoors or false) or z.fence ~= nil or z.across or z.unreachable or z.shutOut
        c.zm[i] = not apart and (not stays or after or clear or dist(me.x, me.y, z.x, z.y) <= R.lungeRange + 1) or false
        c.zh[i] = z.health or Rules.zombieHealth(R, v.toughness)
        c.zk[i], c.zt[i], c.zc[i] = z.hits or 0, z.takes or 1, z.crawling and true or false
        -- (A bite under way lands when what is left of its time is over.)
        if z.biting then c.zb[i] = math.max(0, (z.crawling and R.crawlerReact or R.biteLand) - held) end
        c.ref[i] = z
    end
    c.n, c.complete = n, v.armProof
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

local function moveDelay(R, dot)
    return dot < 0.7 and R.moveTurn or R.moveStart
end

-- An unnoticed walker may head for any point on the route. On open ground its
-- reachable distance grows at walking pace until it can first enter lunge range.
-- From then on allow lunge pace in any direction, even if sight breaks. A contact
-- may land its bite. The normal play tests acquisition and the actual landing.
local function hideDoom(c, opt, H)
    local path, R = opt.path, c.R
    if not path then return nil end
    local first, complete = huge, true
    for i = 1, c.n do
        if opt.pause then opt.pause() end
        local z = c.ref[i]
        if opt.observe and (z.engaged or z.hunting or z.targetsMe) then
            complete = false
        elseif c.zd[i] or c.zw[i] > 0 or c.zb[i] or c.zcr[i] or c.zfa[i] then
            complete = false
        elseif not c.ref[i].z or c.ref[i].z == opt.floor then
            local t, walked, speed = 0, 0, c.zv[i]
            local reach = c.zc[i] and R.crawlerReach or R.biteReach
            local lead = R.biteNear + (c.zc[i] and R.crawlerReact or R.biteLand)
            local x, y = c.x, c.y
            local function leg(nx, ny, seconds)
                local dt = min(seconds, H - t, first - t)
                if dt <= 0 then return end
                local vx, vy = (nx-x)/seconds, (ny-y)/seconds
                local dx, dy = x-c.zx[i], y-c.zy[i]
                if c.zl[i] > speed then
                    local lunge = intercept(dx, dy, vx, vy, walked + R.lungeRange, speed)
                    if lunge <= dt then
                        walked, speed = walked + speed*lunge, c.zl[i]
                        dx, dy, t, dt = dx + vx*lunge, dy + vy*lunge, t+lunge, dt-lunge
                    end
                end
                local touch = intercept(dx, dy, vx, vy, walked+reach, speed)
                if touch <= dt then first = min(first, t + touch + lead) end
                walked, t, x, y = walked + speed*dt, t+dt, nx, ny
            end
            local dx, dy = path.x[1]-x, path.y[1]-y
            local len = sqrt(dx*dx+dy*dy)
            local turn = len > 0 and moveDelay(R, (c.fx*dx + c.fy*dy)/len) or R.moveStart
            leg(x,y,c.busy + turn)
            -- Once across an impassable wall, a watcher still on the near side
            -- cannot intercept any later leg. A failed climb never reaches that leg.
            local cut
            for _, bar in ipairs(path.bars or {}) do
                local wall = bar.wall
                if wall and bar.leg <= path.n and bar.holds == huge and
                    (c.zx[i] - wall.x)*wall.dx + (c.zy[i] - wall.y)*wall.dy < 0.5 then
                    cut = bar.leg
                    break
                end
            end
            local last = 0
            for k = 1, cut or path.n do
                if t >= min(H, first) then break end
                leg(path.x[k],path.y[k],path.t[k]-last)
                last = path.t[k]
            end
            if not cut and t < min(H, first) then leg(x,y,H-t) end
        end
    end
    return {at=first <= H and first or nil, bites=first <= H and 1 or 0, noticed=0, exposure=0}, complete
end

-- (One zombie's ear at a time, for a step it may hear: Rules.hears.)
local ear = {}
local function updatePursuit(track, opt, R, z, ox, oy, sx, sy, x, y, t, t1, dt, stepRadius, outside, out, room)
    local moving = x ~= sx or y ~= sy
    local recent = t < track.bonus
    local rate = opt.observe(z, ox, oy, x, y, moving, recent, false, track.lx, track.ly, track.target)
    if moving and R == Rules.doom then
        rate = max(rate, opt.observe(z, ox, oy, sx, sy, moving, recent, false, track.lx, track.ly, track.target))
    end
    track.ordinary = track.ordinary + rate * dt
    local ordinary = (R == Rules.doom and rate > 0) or track.ordinary >= math.log(2)
    local forced = false
    if recent and not ordinary then
        rate = opt.observe(z, ox, oy, x, y, moving, true, true, track.lx, track.ly, track.target)
        track.forced = track.forced + rate * min(dt, track.bonus-t)
        forced = (R == Rules.doom and rate > 0) or track.forced >= math.log(2)
    end
    local d = dist(ox,oy,x,y)
    if ordinary or forced or (z.z == opt.floor and d <= R.biteReach and not outside) then
        if not track.target then out.noticed = out.noticed + 1 end
        -- (Only an ordinary sighting, or a touch, restarts how long it has gone without seeing the survivor
        -- (spottedNew resets timeSinceSeenFlesh on it alone; updateInternal forgets past the memory span): a forced one
        -- keeps its target and where it is, no longer.)
        if not track.target or not forced then track.forget = t1 + opt.memory end
        track.target = true
        if ordinary then track.ordinary, track.bonus = 0, t1 + opt.bonus end
        track.forced, track.x, track.y, track.sound = 0, x, y, false
    else
        if moving then
            local dx, dy = x - sx, y - sy
            local along = max(0, min(1, ((ox-sx)*dx + (oy-sy)*dy) / (dx*dx + dy*dy)))
            ear.x, ear.y, ear.z, ear.hearing, ear.room = ox, oy, z.z, z.hearing, z.room
            if Rules.hears(stepRadius, sx + along*dx, sy + along*dy, opt.floor, room, ear) then
                track.x, track.y, track.sound = x, y, true
            end
        end
    end
    -- (Past its memory it drops the survivor, forced sightings or not: updateInternal checks after spotting.)
    if t1 > track.forget then track.target = false end
    -- The zombie can still be travelling to the last-known place when the memory clock runs out.
    track.searching = track.target or track.sound or (track.x ~= nil and not outside and z.z == opt.floor)
    if track.searching then out.huntTime = out.huntTime + dt end
end

local function openArrival(d, reach, walk, lunge, lungeRange)
    return max(0, d - max(lungeRange, reach)) / walk
        + max(0, min(d, lungeRange) - reach) / max(walk, lunge)
end

-- On open ground the stationary tail reaches the same contact bound without
-- ticking through the whole wait. Crossings and bites in flight still use play.
function Rollout.hold(c, horizon, pause)
    local R, first = c.R, huge
    for i = 1, c.n do
        if pause then pause() end
        if c.walkers or c.zd[i] or c.zcr[i] or c.zfa[i] or c.zb[i] or c.zno[i] or c.zs[i] then
            return Rollout.play(c, { delay = horizon, horizon = horizon, pause = pause })
        end
        local d = dist(c.x, c.y, c.zx[i], c.zy[i])
        local reach = c.zc[i] and R.crawlerReach or R.biteReach
        local lead = R.biteNear + (c.zc[i] and R.crawlerReact or R.biteLand)
        first = min(first, c.zw[i] + openArrival(d, reach, c.zv[i], c.zl[i], R.lungeRange) + lead)
    end
    if first <= horizon then return { bites = 1, at = first } end
    return { bites = 0 }
end

function Rollout.play(c, opt)
    local R = c.R
    local H = opt.horizon or Rollout.HORIZON
    local open
    if opt.notice and R == Rules.doom then
        local complete
        open, complete = hideDoom(c, opt, H)
        if complete and not opt.observe then return open end
        if open and open.at then H = open.at end
    end
    local H0 = H
    local n = c.n
    local zx, zy, zw, zh, zk, zs, zf = {}, {}, {}, {}, {}, {}, {}
    local held, bite, dead, drop, lands, fair, door = {}, {}, {}, {}, {}, {}, {}
    -- (How many blows have landed, for how far they are heard, and one zombie's ear at a time: Rules.hears.)
    local blows, listener, heardNow = 0, {}, {}
    -- Every one that has not noticed the survivor and hears a sound of `radius` made where it stands comes (Rules.hears:
    -- from where each stands now, its hearing, floor and room).
    -- (At the worst one that has not noticed comes anyway, once noticing takes (`zn`): hearing it, it comes now.)
    local function wake(radius, sx, sy, now)
        for j = 1, n do
            local unspent = c.zn[j] and not heardNow[j] and not dead[j] and c.zn[j] - min(c.zn[j], now) or 0
            if (zs[j] or unspent > 0) and not dead[j] then
                local z = c.ref[j]
                -- (One still outside the door it waits at hears from where it stands, not from the door.)
                local ex, ey = zx[j], zy[j]
                if door[j] then ex, ey = z.x, z.y end
                listener.x, listener.y, listener.z, listener.hearing, listener.room = ex, ey, z.z, z.hearing, z.room
                if Rules.hears(radius, sx, sy, c.floor0, c.room, listener) then
                    zs[j] = false
                    -- (One held behind a door or a window still waits for it to give.)
                    if unspent > 0 then zw[j], heardNow[j] = max(0, zw[j] - unspent, (c.zdw[j] or 0) - now), true end
                end
            end
        end
    end
    local zfa, zfb, zno, zcr = {}, {}, {}, {}
    for i = 1, n do
        if c.complete and opt.pause then opt.pause() end
        zx[i], zy[i], zw[i], zh[i], zk[i], zs[i], zf[i] = c.zx[i], c.zy[i], c.zw[i], c.zh[i], c.zk[i], c.zs[i], c.zf[i]
        held[i], drop[i] = 0, 0
        bite[i] = c.zb[i]
        door[i] = c.zd[i]
        zfa[i], zfb[i], zno[i], zcr[i] = c.zfa[i], c.zfb[i], c.zno[i], c.zcr[i]
    end
    -- (Shut in a room: still in it, the survivor has those outside it behind the door.)
    local inRoom = c.inside ~= nil
    local zv, zl, zt, zc, zm = c.zv, c.zl, c.zt, c.zc, c.zm
    local x, y, fx, fy, e = c.x, c.y, c.fx, c.fy, c.endurance
    local t, free, strikeFrom = 0, max(c.busy, opt.hold or 0), max(c.busy, opt.hold or 0)
    local guardFrom, guardTill, gx, gy = 0, -1, 1, 0
    local blowAt, blowOn, blowKind
    local path = opt.path
    local pt, pk, pathEnd = 0, 1, path and path.t[path.n] or 0
    local arrived = path and not opt.fight and not opt.act and not opt.notice and
        -- (Arrived as Motor judges it: its goal within reach in a straight line, however the path winds; a climb on
        -- the way sends Motor to the climb's foot first, so that is not arrived.)
        (pathEnd == 0 or (not (path.bars and path.bars[1])
            and dist(c.x, c.y, path.x[path.n], path.y[path.n]) < Route.THERE))
    if arrived then path, pathEnd = nil, 0 end
    local bars, bar = path and path.bars, 1
    local stop = opt.drawStop
    local going, goFrom, gvx, gvy = stop ~= nil, 0, 0, 0
    local act, actTill, soundAt = opt.act, nil, nil
    -- (What it is committed to keeps it where it is until it is free.)
    local fight, kite, meet, delay = opt.fight, opt.kite, opt.meet, max(opt.delay or 0, c.busy)
    local lungeRange, bodyGap = R.lungeRange, R.bodyGap
    local late = (R.latency or 0) + (R.jitter or 0)
    -- A bite lands this long after its zombie is within reach (a crawler's attack takes hold), and what stops it must
    -- land R.timing sooner; after a strike the soonest answer to another is a shove.
    local biteLead, crawlLead = R.biteNear + R.biteLand, R.biteNear + R.crawlerReact
    local shoveIn = R.shoveAfter / R.delayRate + c.shoveHitAt + R.timing
    local profile, gait = c.exertion, opt.gait or "walk"
    local sprintLimit = Rules.sprintLimit(opt.sprintLeast)
    local fallback = opt.then_ or c[c.jog]
    local function sprintLeft()
        if gait ~= "sprint" then return huge end
        if e <= sprintLimit then return 0 end
        return profile.sprint > 0 and (e - sprintLimit) / profile.sprint or huge
    end
    local hazard = opt.notice and {}
    local out = { noticed = 0, exposure = 0, bites = 0, kills = 0, spent = 0, swings = 0, dealt = 0, blastKills = 0 }
    -- A forced sighting refreshes the destination and memory, but only ordinary sight buys
    -- another bonus window. Sound supplies a destination without buying either sight clock.
    local tracks
    if opt.observe then
        tracks = {}
        out.hunting, out.huntTime = 0, 0
        for i = 1,n do
            local z, w = c.ref[i], opt.watchers[c.ref[i]]
            local after = z.hunting or z.targetsMe or z.engaged
            local known = after and (w.known ~= false or (R == Rules.doom and z.remote))
            tracks[i] = { original = after, sound = z.hears and not z.targetsMe, target = after and not (z.hears and not z.targetsMe),
                bonus = known and opt.bonus or 0, forget = after and opt.memory or 0, ordinary = 0, forced = 0,
                x = after and (known and x or w.goalX or x), y = after and (known and y or w.goalY or y) }
        end
    end
    local close = huge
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
        if opt.pause then opt.pause() end
        if stop and t >= stop.after - 1e-9 then
            out.drawPosition = { x = x, y = y }
            delay, going, stop = t + stop.seconds, false, nil
        end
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
        -- Hide plays always step at DT and have no combat target to select.
        for i = 1, opt.notice and 0 or n do
            if c.complete and opt.pause then opt.pause() end
            if not dead[i] then
                local dx, dy = zx[i] - x, zy[i] - y
                local d = sqrt(dx * dx + dy * dy)
                if zs[i] then
                    lands[i] = huge
                    if zm[i] and (not stayerD or d < stayerD) then stayer, stayerD = i, d end
                else
                    coming = coming + 1
                    if d < nearest then nearest = d end
                    local reach = (zc[i] or zf[i]) and c.floorReach or c.range
                    local away = zw[i] > 0 and zw[i] or (held[i] > t and held[i] - t or 0)
                    if away <= 0 then
                        if d < close then close = d end
                        if bite[i] and (not urgentAt or bite[i] < urgentAt) then urgent, urgentAt = i, bite[i] end
                        if d <= reach and (not nearD or d < nearD) then near, nearD = i, d end
                    elseif d <= reach and not door[i] and (not lyingD or d < lyingD) and (c.canStomp or not zf[i])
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
        if fight and coming == 0 and not (meet and stayer) then out.cleared = t; break end
        -- A fight's horizon runs from its first blow: with what comes still far off, a horizon counted from now ends
        -- before the fight does, the fight seems to remove nothing, and the survivor walks away from one it would win
        -- (in the game a lone shambler eleven tiles off was walked away from for a whole round: run p7).
        if fight and out.swings == 0 and H < t + H0 then H = math.min(t + H0, H0 + Rollout.APPROACH) end

        local dt = (nearest < lungeRange + 2 or blowAt or urgent) and Rollout.DT or Rollout.FAR_DT
        if arrived then dt = min(dt, H - t) end
        if opt.notice then
            dt = min(dt, Rollout.DT, H - t)
            -- After arrival the segment, light and footsteps are constant. On open ground a
            -- pursuer walks to lunge range, lunges to bite reach and lands its bite. Solve this
            -- tail once. Leave a fence crossing and a bite already in flight to the stepper.
            -- (Not while one walks on to a sound elsewhere: then nothing is still.)
            if not opt.observe and not c.walkers and (pt >= pathEnd or delay >= H) then
                local simple = true
                for i = 1, n do
                    if not dead[i] and (zcr[i] or bite[i] or zfa[i] or door[i]) then simple = false; break end
                end
                if simple then
                    for i = 1, n do
                        if not dead[i] then
                            local d = dist(x, y, zx[i], zy[i])
                            local reach = zc[i] and R.crawlerReach or R.biteReach
                            local start = 0
                            if c.zs[i] and (zs[i] or (R == Rules.normal and not opt.biteOnly)) then
                                local rate = opt.notice(c.ref[i], x, y, false, R)
                                local accumulated = hazard[i] or 0
                                if zs[i] then
                                    local touches = c.ref[i].z == opt.floor and d <= R.biteReach
                                    if not touches then
                                        start = rate == 0 and huge or R == Rules.doom and 0 or max(0, (math.log(2) - accumulated) / rate)
                                    end
                                    if start < H - t then
                                        zs[i] = false
                                        out.noticed = out.noticed + 1
                                    end
                                end
                                hazard[i] = accumulated + rate * (H - t)
                            end
                            local arrival = openArrival(d, reach, zv[i], zl[i], lungeRange)
                            local at = t + max(start, zw[i], 0) + arrival + (zc[i] and crawlLead or biteLead)
                            if (not c.ref[i].z or c.ref[i].z == opt.floor) and at <= H and (not out.at or at < out.at) then out.at, out.bites = at, 1 end
                        end
                    end
                    t = out.at or H
                    break
                end
            end
        end
        if path and not fight and pt < pathEnd and pathEnd - pt < dt then dt = max(0.05, pathEnd - pt) end
        -- (The survivor acts the moment it is free, not a step later.)
        if fight and free > t + 0.05 and free < t + dt then dt = free - t end
        -- (... and strikes what comes into reach as it does.)
        if fight and firstIn > 0.05 and firstIn < dt then dt = firstIn end
        -- (A step ends as a sound the survivor makes is heard, so what hears it starts then.)
        if soundAt and soundAt > t + 1e-9 and soundAt < t + dt then dt = soundAt - t end
        if stop and stop.after < t + dt then dt = stop.after - t end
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
                    if kind ~= "floor" then guardFrom, guardTill, gx, gy = press, free, ux, uy end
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
        elseif not arrived and not opt.notice and (not act or t >= actTill - 1e-9) then
            break
        end

        -- The survivor goes (from sx, sy: where a bite that lands within the step finds it, below).
        local sx, sy = x, y
        if move == "path" then
            local previous = pt
            local nx, ny = along(path, pt + dt, pk)
            local ux, uy = nx - x, ny - y
            local len = sqrt(ux * ux + uy * uy)
            if len > 1e-6 then
                if fight or not going then
                    setOff(ux / len, uy / len, t)
                    if opt.notice and goFrom > t and goFrom < t1 then t1, dt = goFrom, goFrom - t end
                    if t1 > goFrom then pt = pt + (t1 - max(t, goFrom)) end
                else
                    gvx, gvy = ux / len, uy / len
                    if opt.notice and t < goFrom then
                        t1 = min(t1, goFrom)
                        dt = t1 - t
                    else
                        pt = pt + dt
                    end
                end
                local moving = min(pt, pathEnd) - previous
                local before = e
                if gait == "sprint" then
                    local left = sprintLeft()
                    local sprinting = min(moving, left)
                    e = left > 0 and sprinting == left and sprintLimit or Rules.travel(profile, gait, e, sprinting)
                    local share = fallback / (opt.speed or c.sprint)
                    local slower = min(pt - previous - sprinting, (pathEnd - previous - sprinting) / share)
                    if slower > 0 then
                        pt = previous + sprinting + slower * share
                        e = Rules.travel(profile, c.jog, e, slower)
                    end
                else
                    e = Rules.travel(profile, gait, e, moving)
                end
                out.spent = out.spent + max(0, before - e)
                x, y, pk = along(path, pt, pk)
                fx, fy = gvx, gvy
            else
                pt = pt + dt
            end
            while bars and bars[bar] and bars[bar].t <= pt do
                local holds, round, fence = bars[bar].holds, bars[bar].round, bars[bar].fence
                local wall = opt.notice and bars[bar].wall
                for i = 1, n do
                    if not dead[i] and (not wall or (zx[i]-wall.x)*wall.dx + (zy[i]-wall.y)*wall.dy < 0.5) then
                        -- (One a tall fence cuts off is out of the play, as a dead one is, but no kill; one that goes
                        -- round it, `round` tiles more, is that much later at its own pace. A low fence, each on the side
                        -- the survivor came from climbs as it comes up to it.)
                        if fence then
                            if not zcr[i] and (zx[i] - fence.x) * fence.nx + (zy[i] - fence.y) * fence.ny > 0 then zcr[i] = fence end
                        elseif round then zw[i] = zw[i] + round / max(zv[i], 0.05)
                        elseif holds == huge then dead[i] = true else zw[i] = zw[i] + holds end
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
                    and not (blast.clear and blast.clear[i] == false) then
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
        local stepRadius = opt.noise and (x ~= sx or y ~= sy) and max(opt.noise(sx, sy), opt.noise(x, y)) or heard
        local running = move == "path" and going and t1 > goFrom and (opt.gait == "run" or opt.gait == "sprint")
        for i = 1, n do
            local track = tracks and tracks[i]
            if track and not dead[i] then
                local z = c.ref[i]
                local ox, oy = zx[i], zy[i]
                -- Until the entry gives, observe from the zombie's side of the barrier.
                if door[i] and zw[i] > 0 then
                    ox, oy = z.x, z.y
                    if c.gate then
                        local dx,dy = c.gate.outX-ox, c.gate.outY-oy
                        local share = min(1, zv[i]*t/max(1e-6,sqrt(dx*dx+dy*dy)))
                        ox,oy = ox+dx*share, oy+dy*share
                    end
                end
                updatePursuit(track, opt, R, z, ox, oy, sx, sy, x, y, t, t1, dt, stepRadius, door[i] and zw[i] > 0, out, c.room)
                -- Unnoticed wanderers can approach in the adverse play.
                zs[i] = not track.x and (track.original or R ~= Rules.doom)
            elseif opt.notice and c.zs[i] and not dead[i] and (zs[i] or (R == Rules.normal and not opt.biteOnly and hazard[i] ~= huge)) then
                local moving = sx ~= x or sy ~= y
                local rate = opt.notice(c.ref[i], sx, sy, moving, c.R)
                if moving then rate = max(rate, opt.notice(c.ref[i], x, y, true, c.R)) end
                local ax, ay = sx - zx[i], sy - zy[i]
                local vx, vy = x - sx, y - sy
                local f = moving and max(0, min(1, -(ax * vx + ay * vy) / (vx * vx + vy * vy))) or 0
                local d2 = (ax + f * vx)^2 + (ay + f * vy)^2
                -- (A step is heard as any sound is, from the nearest point of the step: its radius times the zombie's
                -- hearing, floors and walls between: Rules.hears.)
                local hears = false
                if moving then
                    local z = c.ref[i]
                    listener.x, listener.y, listener.z, listener.hearing, listener.room = zx[i], zy[i], z.z, z.hearing, z.room
                    hears = Rules.hears(stepRadius, sx + f * vx, sy + f * vy, opt.floor or c.floor0, c.room, listener)
                end
                hazard[i] = hears and huge or (hazard[i] or 0) + rate * dt
                if hazard[i] > 0 and 1 - math.exp(-hazard[i]) == 1 then hazard[i] = huge end
                if zs[i] and (hears or (c.ref[i].z == opt.floor and d2 <= R.biteReach^2) or (R == Rules.doom and rate > 0) or hazard[i] >= math.log(2)) then
                    zs[i] = false
                    out.noticed = out.noticed + 1
                end
            end
            if not dead[i] and not zs[i] and (not opt.notice or not c.ref[i].z or c.ref[i].z == opt.floor) then
                local dx, dy = x - zx[i], y - zy[i]
                local d = sqrt(dx * dx + dy * dy)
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
                        local guarded = guardFrom <= at and guardTill >= at + R.biteLate and (-dx * gx - dy * gy) / max(d, 1e-6) >= R.guardDot
                        if fair[i] and blowAt and blowOn == i then
                            -- (Its answer is on its way: the blow that lands settles it.)
                        elseif d > (zc[i] and R.crawlerLandReach or R.landReach) or guarded then
                            bite[i], fair[i] = nil, nil
                            held[i] = at + (zc[i] and R.crawlerAgain - R.crawlerReact or R.biteFailDone - R.biteLand)
                        elseif held[i] > at then
                            -- (A blow landed on it first, too late to stop the bite by the engine's rule, but one on one.)
                            bite[i] = nil
                            if not fair[i] then out.bites, out.at = 1, at end
                            fair[i] = nil
                        else
                            bite[i] = nil
                            out.bites, out.at = 1, opt.notice and min(at, out.at or huge) or at
                            if opt.say then opt.say(string.format("%.2f BITE by z%d d=%.2f free %.2f guard %.2f..%.2f fair=%s blowOn=%s", at, i, d, free, guardFrom, guardTill, tostring(fair[i]), tostring(blowAt and blowOn))) end
                        end
                    end
                elseif held[i] > t then
                    -- it reels
                else
                    local reach = zc[i] and R.crawlerReach or R.biteReach
                    local v = zv[i]
                    local gx, gy = track and track.x or x, track and track.y or y
                    local ax, ay = gx - zx[i], gy - zy[i]
                    local gap = (gx == x and gy == y) and d or sqrt(ax*ax + ay*ay)
                    if d <= lungeRange and zl[i] > v and (not track or track.target) then v = zl[i] end
                    local len = min(v * dt, gap - ((gx == x and gy == y) and bodyGap or 0))
                    if len > 0 then
                        zx[i], zy[i] = zx[i] + ax/gap*len, zy[i] + ay/gap*len
                        if track then track.lx, track.ly = ax/gap, ay/gap end
                    end
                    if track and not track.target and gap <= max(0,len) + bodyGap then track.x, track.y, track.sound = nil, nil, false end
                    local remaining = (gx == x and gy == y) and d - max(len, 0) or dist(x, y, zx[i], zy[i])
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
                    if not climbed and running and not zc[i] and remaining <= R.bumpReach and R.bumpFall > 0 then
                        out.bites, out.at, out.bumped = 1, t1, true
                    end
                    if not climbed and remaining <= reach then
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
                                if j ~= i and not dead[j] and not zs[j] and lands[j] < over then mine = false; break end
                            end
                        end
                        fair[i] = mine
                        if opt.say then opt.say(string.format("%.2f z%d starts a bite at %.2f, lands %.2f fair=%s", t, i, comes, bite[i], tostring(fair[i]))) end
                    end
                end
            elseif opt.notice and zs[i] and zw[i] > 0 then
                zw[i] = max(0, zw[i] - dt)
            elseif zs[i] and not dead[i] then
                local gx = c.zgx[i]
                if gx and zw[i] <= 0 then
                    local ax, ay = gx - zx[i], c.zgy[i] - zy[i]
                    local gap = sqrt(ax * ax + ay * ay)
                    local len = min(zv[i] * dt, gap)
                    if len > 1e-9 then zx[i], zy[i] = zx[i] + ax / gap * len, zy[i] + ay / gap * len end
                end
                -- (While hiding, what it notices is the noticing's above.)
                local dx, dy = x - zx[i], y - zy[i]
                if not opt.notice and (dx * dx + dy * dy <= lungeRange * lungeRange or dx * dx + dy * dy <= heard * heard) then zs[i] = false end
            end
        end
        if soundAt and t1 >= soundAt then wake(act.sound.radius, x, y, soundAt); soundAt = nil end
        t = t1
        if out.bites > 0 then break end
    end

    if open and open.at and (not out.at or open.at < out.at) then out.at, out.bites = open.at, 1 end
    if hazard then
        for i = 1, n do
            if hazard[i] then out.exposure = out.exposure + (1 - math.exp(-hazard[i])) end
        end
    end

    -- Where the play leaves it: how soon anything could touch the survivor if it stayed.
    -- And, going on as it went, when the first that is faster would have caught it up (`caught`, from the play's start):
    -- a way that only puts off being caught is no way out. A sprint lasts while there is endurance for it.
    -- And, going on as it went, how many pursuers it leaves behind for good (`lost`): kept beyond where one finds it
    -- again for as long as it remembers it, though it comes on meanwhile (for a while after it last spotted the survivor
    -- a zombie walks to where it truly is: IsoZombie.isTargetLocationKnown), at the pace left once a sprint is spent.
    local slack, left, caught, lost = huge, 0, huge, 0
    local pace = (not fight and path) and (opt.speed or 0) or 0
    local moved = sqrt((x - c.x) ^ 2 + (y - c.y) ^ 2)
    local heading = moved >= 0.5 and pace > 0
    local hx, hy = heading and (x - c.x) / moved or 0, heading and (y - c.y) / moved or 0
    local sprintEnds = t + sprintLeft()
    if pace > 0 and sprintEnds <= t then pace = fallback end
    for i = 1, n do
        if c.complete and opt.pause then opt.pause() end
        if not dead[i] then
            left = left + 1
            if not zs[i] then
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
                    -- (Going on the way it went, the gap to one opens at its pace along the line away from it less the
                    -- zombie's own, which comes straight at it: one the gap opens to is lost in time wherever it is now; one
                    -- it closes to only from beyond where it finds the survivor, and only if closing that takes longer than
                    -- it remembers. A way that leaves the survivor where it was loses none.)
                    if heading then
                        local keeps = sprintEnds < huge and (opt.then_ or 0) or pace
                        local opens = keeps * ((x - zx[i]) * hx + (y - zy[i]) * hy) / max(d, 1e-6) - zv[i]
                        if opens > 0 or (d > c.seeR and (opens >= 0 or (d - c.seeR) / -opens > c.forget)) then lost = lost + 1 end
                    end
                end
            end
        end
    end
    out.time, out.endurance, out.left, out.x, out.y, out.caught, out.close, out.lost = t, e, left, x, y, caught, close, lost
    if tracks then
        out.lost = 0
        for i, track in ipairs(tracks) do
            if track.searching then out.hunting = out.hunting + 1
            elseif track.original then out.lost = out.lost + 1 end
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
    out.slack = slack
    return out
end

return Rollout
