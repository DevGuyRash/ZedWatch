-- ZedWatch combat arithmetic. Pure Lua over plain tables: no game API.
--
-- What a fight is made of, for whoever plays one out (the planner's Rollout, close combat's Brain, Fight): which
-- zombies come and how soon, how many blows one takes and what they cost, which weapon is the better. Whether to fight
-- and where to be is the planner's (Planner.decide), played out, not judged here.
-- Engine facts come from Rules.lua (the doom profile).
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
Combat.GRAB = 0.95              -- a zombie this close is about to bite (shove reach, a bite starts at 0.72)
Combat.SHOVES_TO_DROP = 3       -- expected shoves before one knocks the zombie over, without the character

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
    elseif z.down or (z.state or ""):find("GetUp", 1, true) then delay = delay + Rules.downLeft(z.state, z.stateFor, R, z.lieLeft) end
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
    local blows = Combat.blowsToKill(prof, learned, endurance, z, z and z.down and (not me or me.canStomp ~= false) and Combat.FLOOR_BONUS or 1)
    return blows * prof.swing + math.max(0, blows - 1) * (prof.delay or 0)
end

-- Endurance spent to kill zombie z (default: any).
function Combat.killEndurance(prof, learned, endurance, me, z)
    if prof.unarmed then
        return (prof.endurance or 0.01) * (Combat.shovesToDrop(me) + Combat.stompsToKill(prof, endurance, z))
    end
    return Combat.blowsToKill(prof, learned, endurance, z) * (prof.endurance or 0.01)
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
