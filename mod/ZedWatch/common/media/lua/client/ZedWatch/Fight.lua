-- ZedWatch fighting: carries out Combat's decisions in the world.
--   fight    the crowd is beatable (or there is no way out): swing, shove and stomp one
--            zombie at a time, stepping back to keep them from arriving together (kiting)
--   rest     nothing close and endurance low: sit on the ground to recover faster
--   arm      safe moment: equip the best melee weapon carried, replace a broken one
-- Combat (pure) decides; Fight reads the controller's snapshot and acts through Motor.

local Model = require "ZedWatch/Model"
local Combat = require "ZedWatch/Combat"
local Sim = require "ZedWatch/Sim"
local Brain = require "ZedWatch/Brain"
local Rules = require "ZedWatch/Rules"
local Planner = require "ZedWatch/Planner"
local Sense = require "ZedWatch/Sense"
local Motor = require "ZedWatch/Motor"

local Fight = {}

Fight.NEAR = 20              -- zombies within this radius take part in fight decisions
Fight.ARM_INTERVAL = 8
Fight.REST_FULL = 0.95
-- The engine's own combat speed is checked against Rules' formula at most this often (and
-- when the weapon changes): each check rolls the game's dice. Outside the formula's range by
-- more than SPEED_TOLERANCE, the drift is logged and reported in ZedWatch.status.
Fight.SPEED_CHECK_EVERY, Fight.SPEED_TOLERANCE = 10, 0.05

local function log(...)
    local parts = {}
    for i = 1, select("#", ...) do parts[#parts + 1] = tostring(select(i, ...)) end
    print("[ZedWatch] " .. table.concat(parts, " "))
end

function Fight.newState()
    return { stats = {}, struck = {}, struckT = {}, swing = {}, notViable = 0 }
end

local function statsFor(f, name)
    local st = f.stats[name]
    if not st then st = Combat.newStats(); f.stats[name] = st end
    return st
end

-- The held weapon's profile with what this session has learned about it: how long a swing
-- really takes and how many hits a kill really needs.
-- The distance at which a strike timed for zombie entry `e` is pressed (Brain.ambushRange, or
-- for bare hands Brain.shoveRange), from what the game shows it doing this frame: lunging,
-- coming on at the pace Sense measured, or not coming at all (finding its way round, idling,
-- turning), when nothing is pressed ahead of it.
local function liveRange(e, zombie, d, prof)
    local st = zombie:getCurrentStateName() or ""
    local live = {
        speed = e.speed, approach = e.approach, dist = d, crawling = zombie:isCrawling(), down = e.down,
        lunging = st:find("Lunge", 1, true) ~= nil,
        staggered = st:find("Stagger", 1, true) ~= nil or st:find("HitReaction", 1, true) ~= nil,
        biting = st:find("Attack", 1, true) ~= nil and st:find("Vehicle", 1, true) == nil,
    }
    if prof.unarmed then return Brain.shoveRange(live, Rules.doom, d, prof) end
    return Brain.ambushRange(prof, live)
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
    local live, least, most = Sense.combatSpeedCheck(player, Sense.character(player, item))
    local check = { name = prof.name, t = t, live = live, least = least, most = most }
    if live and (live < least * (1 - Fight.SPEED_TOLERANCE) or live > most * (1 + Fight.SPEED_TOLERANCE)) then
        check.drift = live / (live < least and least or most)
        log(string.format("combat speed drift: the engine's %.3f is outside the formula's %.3f-%.3f for %s (x%.3f)",
            live, least, most, tostring(prof.name), check.drift))
    end
    f.speedCheck = check
end

function Fight.profile(ctl, player)
    local item = player:getPrimaryHandItem()
    local prof = Sense.weaponProfile(player, item)
    local f = ctl.fight
    checkSpeed(f, player, item, prof)
    -- Sense timed its strikes from the weapon type's animations; once its own blows have been
    -- timed, the swing is scaled to what they took.
    local learned = f.swing[prof.name]
    if learned and not prof.unarmed then
        local k = learned / prof.swing
        for _, key in ipairs({ "swing", "hitAt", "hitEarly", "floorSwing", "floorHitAt" }) do prof[key] = prof[key] * k end
        prof.learned = true
    end
    return prof, statsFor(f, prof.name).perKill
end

-- Per frame: learn swing duration from our own attacks, and fire a pending "wait for it"
-- strike the moment the zombie walks into range (a 0.2 s think step is too coarse).
function Fight.frame(ctl, player, t)
    local f = ctl.fight
    local m = ctl.motor
    Sense.idleFor(player, t)
    -- Which way the look turned since the last frame (the cross of then and now), for the
    -- reflex and the trigger (turningAway).
    local lx, ly = Sense.look(player)
    local prev = f.lookPrev
    f.lookTurn = (prev and t - prev.t <= Rules.engine.think) and (prev.x * ly - prev.y * lx) or 0
    f.lookPrev = { x = lx, y = ly, t = t }
    -- Any attack cancels the action queue; never strike during a climb, tie or window escape.
    if ctl.climb or ctl.tie or ctl.window then f.waitFor = nil end
    if f.swingStart then
        if not Sense.attacking(player) and t - f.swingStart > 0.15 then
            local d = t - f.swingStart
            if d > 0.3 and d < 3 then
                local prev = f.swing[f.swingName]
                f.swing[f.swingName] = prev and (prev * 0.7 + d * 0.3) or d
            end
            f.swingStart = nil
        end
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
    local range = w.range
    if w.entry and w.prof then
        local latest = w.entry
        for _, e in ipairs(ctl.snap and ctl.snap.zeds or {}) do
            if e.id == z then latest = e; break end
        end
        range = liveRange(latest, z, d, w.prof)
    end
    -- Inside the weapon's minimum range a swing misses: shove it off instead. Until the look
    -- has come round far enough for the strike to land in its cone, keep facing it.
    local inside = w.minRange and d < w.minRange
    if d <= range and Sense.canStrike(player) and lookAllows(f, player, z, d, w.prof, inside and "shove" or w.kind) then
        f.waitFor = nil
        if w.kind then f.last = { kind = w.kind, why = "in reach" } end
        if inside then f.last = { kind = "shove", why = "inside minimum range" } end
        Fight.strike(ctl, player, z, w.name, t)
    else
        Motor.face(player, z)
    end
end

-- The frame-rate reflex Brain counts on (Brain.REFLEX_REACH): standing and free, a zombie at
-- hand that is upright and not reeling is struck at once, without waiting for the next think
-- step. Only a shove when fighting is switched off (self-defence).
function Fight.reflex(ctl, player, t)
    local snap = ctl.snap
    if not snap or ctl.moving or ctl.climb or ctl.tie or ctl.window then return false end
    if t - (ctl.fight.reflexT or -1e9) < 0.3 or not Sense.canStrike(player) then return false end
    -- The snapshot's entries (speed, pursuit, how long each has seen us) with this frame's
    -- positions and states: the reflex weighs every zombie that could bite before a strike
    -- is over, so it reads them as far out as the planner does.
    local live, atHand = {}, false
    local px, py = player:getX(), player:getY()
    for _, e in ipairs(snap.zeds) do
        if e.dist <= 8 then
            local z = e.id
            local st = z:getCurrentStateName() or ""
            local zx, zy = z:getX(), z:getY()
            -- A crawler is at hand from as far as its attack reaches (Brain.floorAction weighs it).
            local hand = z:isCrawling() and math.max(Brain.REFLEX_REACH, Rules.engine.crawlerReach) or Brain.REFLEX_REACH
            if (zx - px) * (zx - px) + (zy - py) * (zy - py) <= hand * hand then atHand = true end
            local l = {}
            for k, v in pairs(e) do l[k] = v end
            l.x, l.y, l.dead, l.crawling = zx, zy, z:isDead(), z:isCrawling()
            l.staggered = st:find("Stagger", 1, true) ~= nil or st:find("HitReaction", 1, true) ~= nil
            l.climbing = st:find("Climb", 1, true) ~= nil
            -- A bite under way, timed to this frame: a state entered since the snapshot is
            -- taken to have begun right after it (under doom, as early as it could have).
            l.biting = st:find("Attack", 1, true) ~= nil and st:find("Vehicle", 1, true) == nil
            l.outcome = z:getAttackOutcome()
            l.state = st
            l.stateFor = (e.state == st) and ((e.stateFor or 0) + (t - snap.t)) or (t - snap.t)
            live[#live + 1] = l
        end
    end
    -- Nothing at hand: no strike to weigh (and no world to build this frame).
    if not atHand then return false end
    local prof = Fight.profile(ctl, player)
    local level = ctl.opts.combatLevel or Combat.WINNABLE
    -- Facing and look this frame: a strike lands only in its cone around where we look.
    local lx, ly = Sense.look(player)
    local me = { x = px, y = py, fx = player:getForwardDirectionX(), fy = player:getForwardDirectionY(), lx = lx, ly = ly }
    local kind, target, d = Brain.reflex(me, live, prof, { onlyShove = level == Combat.NEVER })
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
    Fight.strike(ctl, player, target.id, prof.name, t)
    ctl.planWhy = string.format("reflex %s d=%.2f", kind, d)
    return true
end

function Fight.strike(ctl, player, z, name, t)
    local f = ctl.fight
    local fx0, fy0 = player:getForwardDirectionX(), player:getForwardDirectionY()
    local started = Motor.strike(ctl.motor, player, z, f.last ~= nil and f.last.kind == "shove")
    ctl.moving = false
    f.swingStart, f.swingName = t, name
    f.struck[z] = (f.struck[z] or 0) + 1
    f.lastStrikeT = t
    f.strikeEndurance = ctl.snap and ctl.snap.me.endurance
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

-- A zombie died: if we had been hitting it lately, count the kill and learn how many blows
-- a kill takes. Zombies hit long ago (the game reuses zombie objects) do not count.
Fight.CREDIT_SECONDS = 10

-- The game reports a blow that landed (OnHitZombie): only zombies actually hit count.
function Fight.onZombieHit(ctl, zombie)
    if ctl.fight.struck[zombie] then ctl.fight.struckT[zombie] = Sense.now() end
end

function Fight.onZombieDead(ctl, zombie)
    local f = ctl.fight
    local n = f.struck[zombie]
    if not n then return end
    local recent = (f.struckT[zombie] or -1e9) > Sense.now() - Fight.CREDIT_SECONDS
    f.struck[zombie], f.struckT[zombie] = nil, nil
    if not recent then return end
    f.kills = (f.kills or 0) + 1
    Combat.observeKill(statsFor(f, f.swingName or "hands"), n, f.strikeEndurance)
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
            z.x - me.x, z.y - me.y, z.speed, z.noticeIn, z.seen, z.staggerLeft, z.staggerKind == "shove" and "s" or "h",
            z.downLeft, z.climbLeft, z.biteAt and string.format("%.2f", z.biteAt) or "-", tostring(z.outcome), z.health,
            z.crawling and "/crawl" or "")
    end
    return table.concat(parts, " ")
end

-- Steps the simulator may take: open ground, a clear line, no trees at a jog or faster.
local function canMove(z)
    local world = Sense.world()
    return function(x0, y0, x1, y1, speed)
        if not world:walkable(x1, y1, z) or not Motor.lineClear(x0, y0, x1, y1, z) then return false end
        if speed > 2.5 and world:cover(x1, y1, z) >= 1 then return false end
        return true
    end
end

-- The escape planner's current way out, for close combat while escaping: its next point
-- and the speed of the gait it runs at.
function Fight.routeGoal(ctl)
    local g = ctl.routeGoal
    if not g or (ctl.routeGoalT or -1e9) < Sense.now() - 2 then return nil end
    return { x = g.x, y = g.y, speed = ctl.model:playerSpeed(ctl.routeGait or "run") }
end

-- Brain's view of the moment (see Brain.lua): the snapshot, the survivor's state, the
-- weapon as this session knows it, the character, the fighting level, the escape route.
function Fight.view(ctl, player, snap, s, t, cornered)
    local f = ctl.fight
    local prof, learned = Fight.profile(ctl, player)
    local busy = 0
    local recoil = Sense.recoilLeft(player)
    if recoil then
        busy = recoil
    elseif not Sense.canStrike(player) then
        busy = 0.3
        if f.swingStart then busy = math.max(0.05, (prof.swing or 0.95) - (t - f.swingStart)) end
    end
    -- A strike under way guards for as long as it keeps us busy (a recoil does not); one aimed
    -- at the floor keeps the body from turning instead.
    local up, shoving, floor = Sense.guarding(player)
    return {
        me = snap.me, summary = s, prof = prof, perKill = learned, character = Sense.character(player, prof.item),
        level = ctl.opts.combatLevel or Combat.WINNABLE, cornered = cornered, fighting = ctl.tactic == "fight",
        free = Sense.canStrike(player), busy = busy, guard = (up and not recoil) and busy or 0, shoving = shoving,
        floor = (floor and not recoil) and busy or 0, idleFor = Sense.idleFor(player, t),
        moving = ctl.moving and player:isPlayerMoving(),
        walk = ctl.model:playerSpeed("walk"), run = ctl.model:playerSpeed("run"), sprint = ctl.model:playerSpeed("sprint"),
        routeGoal = Fight.routeGoal(ctl), canMove = canMove(snap.me.z), near = Fight.NEAR,
    }
end

-- Carry out one of Brain's actions in the game.
function Fight.execute(ctl, player, snap, a, t, prof, why)
    local f = ctl.fight
    local me = snap.me
    local e = a.entry
    -- A pending ambush trigger belongs to an earlier decision.
    if a.kind ~= "ambush" and not a.trigger then f.waitFor = nil end
    if (a.kind == "swing" or a.kind == "shove" or a.kind == "stomp") and e then
        f.last = { kind = a.kind, target = e, why = why }
        Fight.strike(ctl, player, e.id, prof.name, t)
    elseif a.kind == "ambush" and e then
        f.last = { kind = "wait", target = e, why = why }
        if ctl.moving then Motor.stop(ctl.motor, player); ctl.moving = false end
        ctl.goal = nil
        -- Bare hands meet it with a shove timed to land as it comes into reach; a zombie on the
        -- floor is struck once it is in reach (and the look on it: see the trigger).
        local floor = e.down or e.crawling
        local R = Rules.doom
        f.waitFor = { target = e.id, name = prof.name, untilT = t + 0.6, entry = (not floor) and e or nil, prof = prof,
            range = floor and (prof.unarmed and R.stompReach or Sim.floorReach(prof, R))
                or (prof.unarmed and Brain.shoveRange(e, R, nil, prof) or Brain.ambushRange(prof, e)),
            kind = (prof.unarmed and not floor) and "shove" or nil,
            minRange = (not prof.unarmed and not floor) and R.swingMinReach or nil }
        Motor.face(player, e.id)
    elseif a.kind == "engage" and e then
        -- Walk at it and let the per-frame trigger strike the moment it is in reach.
        local floor = e.down or e.crawling
        local R = Rules.doom
        local reach = floor and (prof.unarmed and R.stompReach or Sim.floorReach(prof, R))
            or (prof.unarmed and Brain.shoveRange(e, R, nil, prof) or Brain.ambushRange(prof, e))
        f.last = { kind = "wait", target = e, why = why }
        ctl.gait = "walk"
        ctl.goal = { x = e.x, y = e.y, z = me.z, why = "close combat: " .. why }
        Motor.goTo(ctl.motor, player, e.x, e.y, me.z, t, math.max(0.3, reach - 0.15))
        ctl.moving = true
        f.waitFor = { target = e.id, range = reach, name = prof.name, untilT = t + 0.6,
            entry = (not floor) and e or nil, prof = prof,
            kind = (prof.unarmed and not floor) and "shove" or nil, minRange = (not floor) and R.swingMinReach or nil }
    elseif a.kind == "move" and f.stepUntil and t < f.stepUntil and ctl.moving and not a.trigger then
        -- A step under way is finished rather than replaced by another every think step.
        f.last = { kind = "step", why = why .. " (continuing)" }
    elseif a.kind == "move" then
        local x, y = a.x, a.y
        -- A step back goes where the world allows (walls, corners, trees, zombies to brush past).
        if a.retreat then
            local p = Fight.retreatPoint(me, Fight.nearby(ctl.summary), Sense.world())
            if p then x, y = p.x, p.y end
        end
        f.last = { kind = "step", why = why }
        f.stepUntil = t + (a.dur or 0.6)
        ctl.gait = a.speed > ((ctl.model:playerSpeed("walk") + ctl.model:playerSpeed("run")) / 2) and "run" or "walk"
        ctl.goal = { x = x, y = y, z = me.z, why = "close combat: " .. why }
        Motor.goTo(ctl.motor, player, x, y, me.z, t)
        ctl.moving = true
        if a.trigger and e then
            -- Walking out to meet it: strike the moment it is in reach.
            f.waitFor = { target = e.id, range = Brain.ambushRange(prof, e), minRange = Rules.doom.swingMinReach,
                name = prof.name, untilT = t + 0.6, entry = e, prof = prof }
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

-- Fight when Combat says it can be won (or there is no way out). Returns true while the
-- fight owns the turn.
function Fight.step(ctl, player, snap, s, t, cornered)
    local f = ctl.fight
    local me = snap.me
    local v = Fight.view(ctl, player, snap, s, t, cornered)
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
    local v = Fight.view(ctl, player, snap, s, t, false)
    local t0 = getTimestampMs()
    local a, why, st = Brain.escapeStep(v)
    if ctl.opts.debug and st then log("sim state", Fight.describeSim(st, "escape")) end
    if not a then return false end
    why = string.format("while escaping: %s, %d ms", why, getTimestampMs() - t0)
    Fight.execute(ctl, player, snap, a, t, v.prof, why)
    ctl.planWhy = why
    return true
end

-- With nothing chasing and endurance to spare, walk up to a lone idle zombie (no other
-- within 8 tiles of it) so it is dealt with on our terms, before it notices us; a blow on
-- an unaware zombie from behind is far more likely to be critical. "Clear the area" hunts
-- within 15 tiles; "winnable" only deals with one already within 4. Returns true while
-- hunting.
Fight.HUNT_RADIUS = 15
Fight.CLOSE_RADIUS = 4

function Fight.hunt(ctl, player, snap, s, t)
    local level = ctl.opts.combatLevel or 0
    if level < Combat.WINNABLE or #s.engaged > 0 then return false end
    local radius = level >= Combat.CLEAR and Fight.HUNT_RADIUS or Fight.CLOSE_RADIUS
    local me = snap.me
    if (me.endurance or 1) < Combat.REST_ENDURANCE or me.down then return false end
    if Sense.weaponProfile(player, player:getPrimaryHandItem()).unarmed and me.canStomp == false then return false end
    local target
    for _, z in ipairs(s.idle) do
        if not z.down and z.dist < radius and (not target or z.dist < target.dist) then
            local alone = true
            for _, o in ipairs(s.all) do
                if o ~= z and not o.down and Planner.dist(o.x, o.y, z.x, z.y) < 8 then alone = false; break end
            end
            if alone then target = z end
        end
    end
    if not target then return false end
    ctl.tactic = "fight"
    Motor.standUp(player)
    local prof = Fight.profile(ctl, player)
    -- The first blow must land: strike well inside weapon range, not at its edge.
    local reach = math.max(0.6, prof.range - 0.3)
    if target.dist <= reach then
        if Sense.canStrike(player) then
            ctl.fight.last = { kind = "hunt" }
            Fight.strike(ctl, player, target.id, prof.name, t)
            ctl.planWhy = "striking an unaware zombie"
        end
        return true
    end
    -- Sneak up when allowed: quieter, and it stays unaware longer.
    ctl.gait = ctl.opts.allowSneak and "sneak" or "walk"
    if not ctl.goal or Planner.dist(ctl.goal.x, ctl.goal.y, target.x, target.y) > 1.0 or ctl.motor.status ~= "working" then
        ctl.goal = { x = target.x, y = target.y, z = me.z, why = "clearing a lone zombie" }
        Motor.goTo(ctl.motor, player, target.x, target.y, me.z, t, math.max(0.5, reach - 0.1))
        ctl.moving = true
    end
    ctl.fight.waitFor = { target = target.id, range = reach, name = prof.name, untilT = t + 0.6, prof = prof }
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
    if #s.engaged > 0 or s.nearest < 15 then
        if sitting then Motor.standUp(player) end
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
Fight.TREAT_SECONDS = 6      -- one bandage, with margin (vanilla: 120 ticks minus Doctor skill)

function Fight.treat(ctl, player, s, t)
    if t < (ctl.fight.treatRetryT or 0) then return false end
    if #s.engaged > 0 and s.minTtc < Fight.TREAT_SECONDS + 6 then return false end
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
    Motor.stop(ctl.motor, player)
    ctl.moving = false
    if bandage:getContainer() ~= inv then
        local move = ISInventoryTransferAction:new(player, bandage, bandage:getContainer(), inv)
        move.zedwatch = true
        ISTimedActionQueue.add(move)
    end
    Motor.queue(ctl.motor, player, ISApplyBandage:new(player, player, bandage, part, true), "treat")
    ctl.tactic = "treat"
    log("bandaging", tostring(part:getType()), bleeding and "(bleeding)" or "")
    return true
end

-- Equip the best weapon carried when there is time. Returns true when an equip was queued.
function Fight.arm(ctl, player, s, t)
    if not ctl.opts.swapWeapons or t < (ctl.fight.armRetryT or 0) then return false end
    if #s.engaged > 0 and s.minTtc < 8 then return false end
    ctl.fight.armRetryT = t + Fight.ARM_INTERVAL
    local current = Sense.weaponProfile(player, player:getPrimaryHandItem())
    local best, bestScore = Combat.best(Sense.weapons(player))
    if not best or best.item == current.item then return false end
    if not current.unarmed and bestScore < Combat.score(current) * 1.3 then return false end
    -- A two-handed weapon would drop what is in the other hand; only for weapons.
    Motor.stop(ctl.motor, player)
    ctl.moving = false
    Motor.equip(ctl.motor, player, best.item)
    ctl.tactic = "arm"
    log("equipping", best.name, current.unarmed and "(empty-handed)" or ("over " .. current.name))
    return true
end

return Fight
