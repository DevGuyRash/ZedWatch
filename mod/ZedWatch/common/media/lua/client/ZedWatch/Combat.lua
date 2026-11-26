-- ZedWatch combat strategy. Pure Lua over plain tables: no game API.
--
-- Two questions, both before close combat (Brain decides every move once a pursuer is close):
--   Combat.viable    should we fight this crowd at all, or leave? A queue test: zombies arrive
--                    in order of their reach time, and each must arrive after the kills
--                    before it are done.
--   Combat.position  while they are still on their way, where to be: walk out to meet a lone
--                    zombie, walk to a downed one or a crawler to finish it or to one that is
--                    not coming to strike it, wait, or step back to space a pair out.
-- Engine facts come from Rules.lua (the doom profile); the choices made here are ZedWatch's.
--
-- Weapon profiles (`prof`) come from Sense.weaponProfile:
--   { name, range, minRange, swing, damage, hits, knockdown, endurance, condition, unarmed, stomp }
--   swing     seconds from starting an attack until able to act again
--   delay     seconds after that until the next may be pressed (the melee delay)
--   damage    expected damage per hit against a zombie
--   stomp     expected damage of a stomp (bare hands)
--   hits      zombies hit per swing (MaxHitcount)
--   endurance endurance cost per swing (0..1 bar)

local Model = require "ZedWatch/Model"
local Rules = require "ZedWatch/Rules"
local Threat = require "ZedWatch/Threat"

local Combat = {}

Combat.NEVER, Combat.CORNERED, Combat.WINNABLE, Combat.CLEAR = 0, 1, 2, 3
-- Short enough to read in the closed combo box (about 150 px); explained in a description.
Combat.LEVELS = { "Never", "Only when cornered", "Winnable fights", "Clear the area" }

-- Engine facts (Rules.lua, doom profile): move times, reach, lunges, reactions.
local R = Rules.doom
Combat.SHOVE_SECONDS = Rules.timing({ unarmed = true }, R).shove
Combat.STOMP_SECONDS = R.stompTime
Combat.LUNGE_SPEED, Combat.LUNGE_RANGE = R.lungeSpeed, R.lungeRange
Combat.STAGGER_SECONDS, Combat.HIT_REACTION_SECONDS, Combat.BUMP_SECONDS = R.shoveStagger, R.hitReaction, R.bumpStagger
Combat.FEET = R.stompReach - 0.05
Combat.FLOOR_BONUS = R.floorBonus
-- Below the endurance moodle's first level the game cuts melee damage (Rules.enduranceDamage): rest when safe.
Combat.REST_ENDURANCE = Rules.facts.moodles.ENDURANCE[1]
-- ZedWatch's own choices.
Combat.MARGIN = 0.35            -- seconds of slack kept on every commitment
Combat.GRAB = 0.95              -- a zombie this close is about to bite (shove reach, a bite starts at 0.72)
Combat.SHOVES_TO_DROP = 3       -- expected shoves before one knocks the zombie over, without the character
Combat.MIN_FIGHT_ENDURANCE = 0.3
Combat.QUEUE_RADIUS = 25        -- pursuers this close count in the "can we win" queue test
Combat.JOIN_RADIUS = 8          -- idle zombies this close join a fight in moments
Combat.DOWNED_NEAR = 4          -- a knocked-down zombie this close is finished before it is up again
Combat.MAX_FIGHT, Combat.MAX_FIGHT_CLEAR = 5, 7   -- most zombies a winnable fight takes on
Combat.KITE_SPEED = 1.2         -- zombies slower than this (tiles/s) can be spaced out by kiting ...
Combat.KITE_SHARE = 0.5         -- ... so they need only arrive this share of the kills before them apart,
Combat.CHASE_SHARE = 0.85       -- ... and faster ones this much of them

-- The MinRange a swing with this weapon has while `chasing` zombies are after the survivor: nearer than it a
-- swing is a shove, but a knife's, while no more than one is (the engine's closeKill: calculateAttackVars).
function Combat.minRange(prof, chasing)
    return (prof.weaponType == "knife" and chasing <= 1) and 0 or prof.minRange
end

-- Melee damage multiplier from the endurance moodle (Rules.enduranceDamage).
Combat.damageFactor = Rules.enduranceDamage

local function dist(ax, ay, bx, by)
    local dx, dy = ax - bx, ay - by
    return math.sqrt(dx * dx + dy * dy)
end
Combat.dist = dist

-- Is zombie z coming for us right now? The engine's own evidence: lunging or biting,
-- closing in, or targeting us with us in sight. A zombie that merely knows of us but stands
-- idle needs a moment to notice before it moves, and one that has not noticed us may never.
function Combat.coming(z)
    return z.lunging or z.biting or (z.approach or 0) > 0.25 or (z.targetsMe and (z.seen or 0) > 0) or false
end

-- Is zombie z standing off: one that could come for us at once (Combat.coming), but that has
-- come no nearer (`stalledFor`: Sense, Sim.observe) for longer than it needed to reach us at its
-- own pace? Some zombies see the survivor and never come, however long it waits (runs
-- m18-m21), so waiting for one is waiting for nothing; but it still could come at any moment.
function Combat.standsOff(z)
    if z.lunging or z.biting or z.climbing or z.staggered or z.down then return false end
    local stalled = z.stalledFor or 0
    return stalled > 0 and Combat.coming(z) and stalled > math.max(0, (z.dist or z.d) - Model.REACH) / math.max(z.speed or 0.5, 0.05)
end

-- Will zombie z not walk into range by itself, however long we wait? (It has not noticed us, or
-- stands off. One climbing in through a window is coming.)
function Combat.staying(z)
    return not z.climbing and (not Combat.coming(z) or Combat.standsOff(z))
end

-- Is zombie z on the other side of a wall: in a building and the survivor outside, or the
-- reverse? Nothing is walked up to there (the survivor would leave its shelter, or walk into
-- someone else's), nor what is behind a fence or a window (it comes over, and down on the floor, by
-- itself). `indoors` is Sense's (nothing is indoors in the arena).
local function apart(me, z)
    return (me.indoors or false) ~= (z.indoors or false) or z.fence ~= nil
end

-- Time until zombie z could touch us. Zombies that have not noticed us need a moment first;
-- downed ones need to stand up and climbing ones to be done with it.
function Combat.reachTime(me, z)
    local d = math.max(0, dist(me.x, me.y, z.x, z.y) - Model.REACH)
    local delay = 0
    if not z.engaged then delay = delay + Threat.NOTICE end
    if z.climbing then delay = delay + math.max(0, Rules.climbing(z.climb or { kind = "window" }, z.stateFor or 0, R).over)
    elseif z.down or (z.state or ""):find("GetUp", 1, true) then delay = delay + Rules.downLeft(z.state, z.stateFor, R) end
    if z.staggered then
        local hit = z.state and z.state:find("HitReaction", 1, true)
        local bumped = z.state and z.state:find("Bumped", 1, true)
        delay = delay + (hit and Combat.HIT_REACTION_SECONDS or bumped and Combat.BUMP_SECONDS or Combat.STAGGER_SECONDS) - math.min(z.stateFor or 0, 0.5)
    end
    local speed = z.speed or 0.5
    -- A pursuer this close lunges for its last tiles: expect it at lunge speed.
    local raw = dist(me.x, me.y, z.x, z.y)
    if z.lunging or (z.engaged and not z.down and not z.crawling and raw < Combat.LUNGE_RANGE) then
        speed = math.max(speed, z.lunge or Combat.LUNGE_SPEED)
    end
    return delay + d / math.max(speed, 0.05)
end

-- When zombie z can first be struck with a weapon that reaches `range`: as it comes, or, reeling or on the floor
-- (it comes no nearer meanwhile), as soon as we have walked up to it (at `walk`, default Model's).
function Combat.strikeTime(me, z, range, walk)
    local comes = Combat.reachTime(me, z)
    if not z.staggered and not (z.down and me.canStomp ~= false) then return comes end
    return math.min(comes, math.max(0, dist(me.x, me.y, z.x, z.y) - range) / (walk or Model.playerPrior.walk))
end

-- Where and when we meet zombie z by walking straight at it, stopping at weapon range:
-- returns the meeting point and the seconds until it is there, or nil when it is already
-- too close to be worth walking out to.
function Combat.meetPoint(me, z, range, walk)
    local d = dist(me.x, me.y, z.x, z.y)
    if d <= range + 1.5 then return nil end
    local speed = z.speed or 0.6
    local meet = (d - range) / ((walk or Model.playerPrior.walk) + speed)
    local f = 1 - (range + speed * meet) / d
    return { x = me.x + (z.x - me.x) * f, y = me.y + (z.y - me.y) * f }, meet
end

-- Time until any zombie except `skip` could touch us.
function Combat.othersTime(me, zeds, skip)
    local best = 1e9
    for _, z in ipairs(zeds) do
        if z ~= skip then
            local t = Combat.reachTime(me, z)
            if t < best then best = t end
        end
    end
    return best
end

-- Where a step back (STEP_BACK tiles at a walk, of sixteen ways) spaces those coming out the most: the first two to
-- arrive there farthest apart. Zombies of one pace from one side keep their distances however far one backs off;
-- a step helps when the first is the faster, or the others come from elsewhere and have the farther to go for
-- it. Returns the point and how far apart (s) they then arrive, and how far apart they do here.
Combat.STEP_BACK = 3
Combat.SPACED_BY = 0.5
function Combat.spaced(me, zeds, walk)
    walk = walk or Model.playerPrior.walk
    -- (A zombie coming from farther off walks up to lunge range and lunges from there.)
    local function arrives(p, z)
        local d = dist(p.x, p.y, z.x, z.y)
        local lunges = z.engaged and not z.down and not z.crawling
        if not lunges or d <= Combat.LUNGE_RANGE then return Combat.reachTime(p, z) end
        local f = (Combat.LUNGE_RANGE - 1e-6) / d
        local from = { x = p.x + (z.x - p.x) * f, y = p.y + (z.y - p.y) * f }
        return (d - Combat.LUNGE_RANGE) / math.max(z.speed or 0.5, 0.05) + Combat.reachTime(p, setmetatable(from, { __index = z }))
    end
    local function apartAt(p, list)
        local first, second = 1e9, 1e9
        for _, z in ipairs(list) do
            local t = arrives(p, z)
            if t < first then first, second = t, first elseif t < second then second = t end
        end
        return second - first
    end
    -- Where zombie z gets to in t seconds, coming after us to p.
    local function after(z, p, t)
        local out = {}
        for k, v in pairs(z) do out[k] = v end
        local zx, zy = p.x - z.x, p.y - z.y
        local d = math.sqrt(zx * zx + zy * zy)
        local go = math.min(d, (z.down and 0 or z.speed or 0.5) * t)
        if d > 1e-6 then out.x, out.y = z.x + zx / d * go, z.y + zy / d * go end
        return out
    end
    local t = Combat.STEP_BACK / walk
    local best, bestGap
    for k = 0, 15 do
        local a = k * math.pi / 8
        local p = { x = me.x + math.cos(a) * Combat.STEP_BACK, y = me.y + math.sin(a) * Combat.STEP_BACK }
        local moved, clear = {}, true
        for i, z in ipairs(zeds) do
            moved[i] = after(z, p, t)
            -- (Not into one: it comes no tile nearer than it is.)
            if not z.down and dist(p.x, p.y, moved[i].x, moved[i].y) < math.min(dist(me.x, me.y, z.x, z.y), Combat.LUNGE_RANGE) - 1 then clear = false end
        end
        local gap = clear and apartAt(p, moved)
        if gap and (not bestGap or gap > bestGap + 1e-6) then best, bestGap = p, gap end
    end
    return best, bestGap, apartAt(me, zeds)
end

-- Blows to kill zombie z with this weapon (its health, the blows it has taken and what its clothes
-- let through, as the game reports them; without z, or of unknown health, a zombie of the middle
-- of the sandbox's toughness): the engine's own count of repeated blows (Rules.blowsToKill). `learned`:
-- what this session's blows have done of what was expected of them (Combat.learned); `times`: how much more
-- each does (one on the floor, FLOOR_BONUS).
function Combat.blowsToKill(prof, learned, endurance, z, times)
    if prof.unarmed or (prof.damage or 0) <= 0 then return 1e9 end
    local perBlow = prof.damage * (learned or 1) * Combat.damageFactor(endurance) * (z and z.takes or 1) * (times or 1)
    return Rules.blowsToKill(Combat.health(z), perBlow, z and z.hits)
end

-- The health of zombie z, or of one nobody knows (`Combat.toughness`: the sandbox's, set by Fight).
Combat.toughness = nil
function Combat.health(z)
    return z and z.health or Rules.zombieHealth(Rules.normal, Combat.toughness)
end

-- Stomps to kill zombie z on the floor with bare hands.
function Combat.stompsToKill(prof, endurance, z)
    local stomp = (prof.stomp or Rules.stomp(nil, Rules.normal)) * Combat.damageFactor(endurance) * (z and z.takes or 1)
    return Rules.blowsToKill(Combat.health(z), stomp, z and z.hits)
end

-- Expected shoves before one knocks a zombie over (the game's roll, Rules.shoveKnock).
function Combat.shovesToDrop(me)
    if not me or not me.strength then return Combat.SHOVES_TO_DROP end
    local chance = Rules.shoveKnock({ strength = me.strength, endurance = Rules.enduranceLevel(me.endurance), heavy = me.heavyLoad, panic = me.panic })
    return 1 / math.max(chance, 0.05)
end

-- Seconds of work to put zombie z (default: any) down for good with this profile. A zombie
-- knocked down gets up again: what bare hands cannot finish before that takes more shoves.
function Combat.killSeconds(prof, learned, endurance, me, z)
    if prof.unarmed then
        local stomps = Combat.stompsToKill(prof, endurance, z) * Combat.STOMP_SECONDS
        local downs = math.max(1, math.ceil(stomps / math.max(Rules.normal.down - Rules.normal.downFall, Combat.STOMP_SECONDS)))
        return downs * (Combat.shovesToDrop(me) * Combat.SHOVE_SECONDS + 1) + stomps
    end
    local floor = z and (not me or me.canStomp ~= false) and (z.down or Combat.liesFor(z))
    local blows = Combat.blowsToKill(prof, learned, endurance, z, floor and Combat.FLOOR_BONUS or 1)
    local seconds = blows * prof.swing + math.max(0, blows - 1) * (prof.delay or 0)
    -- (A climber is struck on the floor for only as long as it lies there.)
    if floor and not z.down and seconds > Combat.liesFor(z) then
        blows = Combat.blowsToKill(prof, learned, endurance, z)
        seconds = blows * prof.swing + math.max(0, blows - 1) * (prof.delay or 0)
    end
    return seconds
end

-- How long zombie z, coming over a fence or in through a window, will lie on the floor on this side by its clips (s),
-- where it is struck as one that is down; nil for any other.
function Combat.liesFor(z)
    if not (z.climbing and z.climb) then return nil end
    local c = Rules.climbing(z.climb, z.stateFor or 0, R)
    if c.up > c.flop then return c.up - math.max(0, c.flop) end
    return nil
end

-- Endurance spent to kill zombie z (default: any).
function Combat.killEndurance(prof, learned, endurance, me, z)
    if prof.unarmed then
        return (prof.endurance or 0.01) * (Combat.shovesToDrop(me) + Combat.stompsToKill(prof, endurance, z))
    end
    return Combat.blowsToKill(prof, learned, endurance, z) * (prof.endurance or 0.01)
end

-- Should we fight this crowd at all? Returns ok, reason.
--   level     Combat.NEVER .. Combat.CLEAR from the options
--   cornered  no escape route the planner trusts
-- The test is a queue: zombies arrive in order of their reach time; with kiting we can
-- serve them one at a time only if each arrives after the previous ones are dealt with, each kill
-- taking what that zombie's health and clothes make it. `learned`, `walk`: what this session has shown of
-- our blows (Combat.learned) and how fast we walk (default Model's).
function Combat.viable(s, me, prof, level, cornered, learned, walk)
    local ok, why = Combat.winnable(s, me, prof, level, learned, walk)
    if ok or level == Combat.NEVER then return ok, why end
    -- No winnable fight but no way out either: fight back only at arm's length.
    if cornered and level >= Combat.CORNERED and #(s.engaged or {}) > 0 then return true, "cornered" end
    return ok, why
end

-- Can this crowd be beaten? Returns ok, reason.
function Combat.winnable(s, me, prof, level, learned, walk)
    if level == Combat.NEVER then return false, "fighting is off" end
    local threats = {}
    for _, z in ipairs(s.engaged) do
        if not z.otherFloor then threats[#threats + 1] = z end
    end
    -- Zombies close by that have not noticed us yet will in a moment: they join the fight.
    if #threats > 0 then
        for _, z in ipairs(s.idle or {}) do
            if not z.down and z.dist < Combat.JOIN_RADIUS then threats[#threats + 1] = z end
        end
    end
    if #threats == 0 then
        -- Knocked-down zombies close by get up again in seconds: finish them while it is safe.
        if level >= Combat.WINNABLE and me.canStomp ~= false then
            for _, z in ipairs(s.all or {}) do
                if z.down and z.dist < Combat.DOWNED_NEAR then return true, "finish the downed" end
            end
        end
        return false, "nothing to fight"
    end
    if level < Combat.WINNABLE then return false, "only fights when cornered" end
    if (me.endurance or 1) < Combat.MIN_FIGHT_ENDURANCE then return false, "too tired to fight" end
    -- Those on the floor close by are up again in seconds: they come too, unless finished first.
    for _, z in ipairs(s.all or {}) do
        if z.down and not z.crawling and z.dist < Combat.DOWNED_NEAR then threats[#threats + 1] = z end
    end
    local sprinters, near = 0, {}
    for _, z in ipairs(threats) do
        if z.class == Model.SPRINTER then sprinters = sprinters + 1 end
        if z.dist < Combat.QUEUE_RADIUS then near[#near + 1] = z end
    end
    -- More than one sprinter at once overwhelms any melee weapon.
    if sprinters > 1 then return false, "several sprinters" end
    if sprinters == 1 and prof.unarmed then return false, "sprinter and no weapon" end
    if prof.unarmed and me.canStomp == false then return false, "no stomping (auto prone attack is off)" end
    -- Bare hands take seconds per kill (shoves until one knocks it over, then stomps):
    -- only ever one zombie at a time.
    if prof.unarmed and #near > 1 then return false, "bare hands: one zombie at a time" end
    local spend = 0
    for _, z in ipairs(near) do spend = spend + Combat.killEndurance(prof, learned, me.endurance, me, z) end
    if (me.endurance or 1) - spend < Combat.MIN_FIGHT_ENDURANCE * 0.5 then
        return false, "not enough endurance for " .. #near
    end
    local range = prof.unarmed and 0 or prof.range
    local strikeIn = {}
    for _, z in ipairs(near) do strikeIn[z] = Combat.strikeTime(me, z, range, walk) end
    table.sort(near, function(a, b) return strikeIn[a] < strikeIn[b] end)
    -- The k-th arrival must not come before the kills of those before it are done. Kiting spaces
    -- slow zombies out (we walk faster than they do), so against them half the time is enough.
    -- Fast ones keep pace with a step back: the first kill starts only when the first one can be
    -- struck, and the gaps behind it are what they are.
    -- Fast zombies coming from different sides can still be split: walking out to meet the
    -- first, away from the others, starts its kill sooner and leaves them further to go
    -- (the same meeting point and margin Combat.position advances to).
    local first = near[1] and strikeIn[near[1]] or 0
    local meetAt, meet
    if near[1] and not prof.unarmed then
        meetAt, meet = Combat.meetPoint(me, near[1], prof.range, walk)
    end
    local before = 0
    for k, z in ipairs(near) do
        if k > 1 then
            local fine
            if (z.speed or 1) < Combat.KITE_SPEED then
                fine = Combat.reachTime(me, z) >= before * Combat.KITE_SHARE
            else
                fine = Combat.reachTime(me, z) >= first + before * Combat.CHASE_SHARE
                    or (meetAt and Combat.reachTime(meetAt, z) > meet + before + Combat.MARGIN)
            end
            if not fine then
                return false, string.format("%d arrive faster than %.1fs per kill", #near, before / (k - 1))
            end
        end
        before = before + Combat.killSeconds(prof, learned, me.endurance, me, z)
    end
    if (s.enclosure or 0) > 0.6 and #near > 2 then return false, "surrounded" end
    -- Even strung out, a long fight leaves no time to rest while more keep coming.
    local most = level >= Combat.CLEAR and Combat.MAX_FIGHT_CLEAR or Combat.MAX_FIGHT
    if #near > most then return false, string.format("too many to fight (%d)", #near) end
    return true, string.format("%d manageable", #near)
end

-- Positioning before close combat (Brain decides every move once a pursuer is within
-- Brain.CLOSE): where to be while zombies are still on their way. Returns
--   { kind = "approach"|"advance"|"wait"|"retreat"|"none", target = z, to, reach, why }
--   approach  walk to a downed zombie or a crawler to finish it, or close in on one that will not
--             walk into range by itself (Combat.staying) to strike it, when nobody else arrives
--             first
--   advance   walk out to meet a lone zombie, when nobody else could reach the meeting point
--             before the kill is done (it splits a pair and shortens fights against waves)
--   wait      let it come, facing it
--   retreat   two would arrive together: step back (to `to`) where that spaces them out
-- `zeds` are the non-dead zombies near us; opts: { fight (kills are wanted: closing in and
-- advancing), kill = seconds one kill takes (default: Combat.killSeconds of each zombie), learned,
-- walk = walking speed, last = the last decision, while positioning }. A decision is kept on looser terms (EASE)
-- than another is taken up, so that one near a threshold does not flip from one think step to the next.
Combat.EASE = 0.6
function Combat.position(me, zeds, prof, opts)
    opts = opts or {}
    local margin = Combat.MARGIN
    local walk = opts.walk or Model.playerPrior.walk
    local swing = prof.unarmed and Combat.SHOVE_SECONDS or prof.swing
    local standing, floored = {}, {}
    for _, z in ipairs(zeds) do
        z.d = dist(me.x, me.y, z.x, z.y)
        z.rt = Combat.reachTime(me, z)
        if z.down or z.crawling then floored[#floored + 1] = z else standing[#standing + 1] = z end
    end
    table.sort(standing, function(a, b) return a.rt < b.rt end)
    table.sort(floored, function(a, b) return a.d < b.d end)
    local first = standing[1]
    local last = opts.last
    local function ease(kind, z)
        return last and last.kind == kind and (not z or last.target and last.target.id == z.id) and Combat.EASE or 1
    end
    -- Finish a zombie on the floor while nobody else could arrive before the finishing blows
    -- are done (a weapon blow on the floor, or stomps bare-handed): one knocked down close by,
    -- before it is up again, or a crawler, which does not get up (met rather than waited for).
    if me.canStomp ~= false then
        for _, z in ipairs(floored) do
            local others = Combat.othersTime(me, zeds, z)
            local blows = prof.unarmed and Combat.stompsToKill(prof, me.endurance, z) * Combat.STOMP_SECONDS
                or swing * math.min(3, Rules.blowsToKill(Combat.health(z), (prof.damage or 0) * Combat.damageFactor(me.endurance) * Combat.FLOOR_BONUS
                    * (z.takes or 1), z.hits))
            local need = blows + z.d / walk
            if (z.crawling or z.d < Combat.DOWNED_NEAR) and not (z.d > Combat.DOWNED_NEAR and (apart(me, z) or z.unreachable))
                and others > (need + margin) * ease("approach", z)
                and (not first or first.rt > Combat.reachTime(me, z) + 2 * ease("approach", z)) then
                local reach = prof.unarmed and Combat.FEET * 0.7 or math.max(0.5, prof.range - 0.3)
                return { kind = "approach", target = z, reach = reach, why = z.crawling and "meet the crawler" or "finish the downed zombie" }
            end
        end
    end
    -- Seconds the kill of z takes.
    local fight = opts.fight or opts.kill ~= nil
    local function killTime(z)
        if not fight then return nil end
        if z.health or not opts.kill then return Combat.killSeconds(prof, opts.learned, me.endurance, me, z) end
        return opts.kill
    end
    -- One that will not come by itself (Combat.staying) is closed in on and struck, the nearest
    -- first, when nobody else could arrive before its kill is done, here or where it stands (walking up to one
    -- among others brings them on, and then the fight is not one to be in). It stands off no longer for
    -- that: it could still come at any moment, so those left count as arriving as ever.
    if fight then
        for _, z in ipairs(standing) do
            if Combat.staying(z) and not apart(me, z) and not z.unreachable then
                local need = math.max(0, z.d - prof.range) / walk + killTime(z)
                if math.min(Combat.othersTime(me, zeds, z), Combat.othersTime(z, zeds, z)) > (need + margin) * ease("approach", z) then
                    return { kind = "approach", target = z, why = Combat.coming(z) and "close in: it stands off" or "close in: it is not coming" }
                end
            end
        end
        -- Those left alone are no use waiting for while others come.
        local coming = {}
        for _, z in ipairs(standing) do if not Combat.standsOff(z) then coming[#coming + 1] = z end end
        if #coming > 0 then standing, first = coming, coming[1] end
    end
    if not first then
        -- Only zombies on the floor are left, and others would arrive mid-blow: let a crawler
        -- that is coming come.
        for _, z in ipairs(floored) do
            if z.crawling and me.canStomp ~= false then return { kind = "wait", target = z, why = "let the crawler come" } end
        end
        return { kind = "none", why = "nothing standing" }
    end
    local others = Combat.othersTime(me, zeds, first)
    local to, gap, gapNow = Combat.spaced(me, zeds, walk)
    local spaces = to ~= nil and gap > gapNow + Combat.SPACED_BY * ease("retreat") / ease("wait")
    if first.rt < swing + margin and others < swing + margin and spaces then
        return { kind = "retreat", target = first, to = to, why = "two arriving together" }
    end
    -- Meeting it halfway is safe when, counted from the meeting point, nobody else could
    -- arrive before the kill is done.
    local kill = killTime(first)
    local p, meet = Combat.meetPoint(me, first, prof.range, walk)
    if kill and p and not Combat.staying(first) and not apart(me, first) and Combat.othersTime(p, zeds, first) > meet + (kill + margin) * ease("advance", first) then
        return { kind = "advance", target = first, to = p, why = "meet it while it is alone" }
    end
    if others > first.rt + (swing + margin) * ease("wait") / ease("retreat") or not spaces then
        return { kind = "wait", target = first, why = "let it walk into range" }
    end
    return { kind = "retreat", target = first, to = to, why = "space them out" }
end

-- How good a weapon is for getting out alive: kills per second, with reach (striking
-- before a zombie can grab), multi-hit and endurance economy, discounted when it is about
-- to break. Bare hands score 0: any real weapon beats them.
function Combat.score(prof)
    if prof.unarmed or (prof.damage or 0) <= 0 or (prof.swing or 0) <= 0 then return 0 end
    local perSecond = 1 / Combat.killSeconds(prof)
    local reach = 1 + math.max(0, (prof.range or 1) - Model.REACH) * 0.8
    local crowd = 1 + math.max(0, math.min(prof.hits or 1, 3) - 1) * 0.25
    local stamina = 1 / (1 + (prof.endurance or 0.01) * 30)
    local wear = 1
    if prof.condition and prof.condition <= 1 then wear = 0.35 elseif prof.condition and prof.condition <= 3 then wear = 0.8 end
    return perSecond * reach * crowd * stamina * wear
end

-- Pick the best profile from a list; returns it and its score.
function Combat.best(profiles)
    local best, bestScore = nil, 0
    for _, p in ipairs(profiles) do
        local sc = Combat.score(p)
        if sc > bestScore then best, bestScore = p, sc end
    end
    return best, bestScore
end

-- What this session's blows do: a running average of the damage each has done a zombie that
-- lived, over what was expected of it. One blow rolls widely, so it counts only once several have
-- been seen; a blow that kills shows only that it did enough, and is left out.
Combat.LEARN_AFTER = 4
function Combat.newStats()
    return { blows = 0, ratio = nil }
end

function Combat.observeBlow(stats, did, expected)
    if (expected or 0) <= 0 then return end
    local ratio = math.max(0.1, math.min(4, did / expected))
    stats.blows = stats.blows + 1
    stats.ratio = stats.ratio and (stats.ratio * 0.85 + ratio * 0.15) or ratio
end

-- What to expect of a blow, over the formula's: nil until LEARN_AFTER blows have been seen.
function Combat.learned(stats)
    return stats and stats.blows >= Combat.LEARN_AFTER and stats.ratio or nil
end

return Combat
