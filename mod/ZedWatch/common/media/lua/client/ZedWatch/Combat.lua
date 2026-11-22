-- ZedWatch combat decisions. Pure Lua over plain tables: no game API.
--
-- Fighting in Project Zomboid is safe exactly when no second zombie can reach the survivor
-- while an attack is committed. Every decision here follows from that one rule:
--   * strike   a standing zombie in weapon range, when nobody else can arrive before the
--              swing has landed and recovered
--   * shove    a standing zombie that is already inside grab reach, or when there is no
--              weapon: shoving is quick and knocks zombies over
--   * stomp    a zombie on the floor at our feet (knocked over, climbing in through a
--              window, a crawler), when nobody else can arrive during the stomp
--   * retreat  anything else that would let a zombie touch us: step back to re-open the gap
--   * wait     a single zombie walks into range: hold position, facing it
-- Whether to fight at all (rather than leave) is `Combat.viable`.
--
-- Weapon profiles (`prof`) come from Sense.weaponProfile:
--   { name, range, minRange, swing, damage, hits, knockdown, endurance, condition, unarmed }
--   swing     seconds from starting an attack until able to act again
--   damage    expected damage per hit against a zombie
--   hits      zombies hit per swing (MaxHitcount)
--   endurance endurance cost per swing (0..1 bar)

local Model = require "ZedWatch/Model"

local Combat = {}

Combat.NEVER, Combat.CORNERED, Combat.WINNABLE, Combat.CLEAR = 0, 1, 2, 3
Combat.LEVELS = {
    "Never: always run",
    "Only when cornered",
    "When the fight is winnable",
    "Clear the area when it can",
}

-- Seconds of each committed move (priors, refined online from observed animation times).
Combat.SHOVE_SECONDS = 0.7
Combat.STOMP_SECONDS = 0.9
Combat.MARGIN = 0.35            -- seconds of slack kept on every commitment
Combat.ZOMBIE_HEALTH = 1.8      -- prior for a default-toughness zombie
Combat.STOMPS_TO_KILL = 4       -- prior for an unarmed stomp on a downed zombie
Combat.FEET = 1.0               -- a downed zombie this close can be stomped
Combat.REST_ENDURANCE = 0.6     -- rest (sit) below this when it is safe
Combat.MIN_FIGHT_ENDURANCE = 0.2

local function dist(ax, ay, bx, by)
    local dx, dy = ax - bx, ay - by
    return math.sqrt(dx * dx + dy * dy)
end
Combat.dist = dist

-- Time until zombie z could touch us. Zombies that have not noticed us need a moment first;
-- downed ones need to stand up (about two seconds) unless they crawl.
function Combat.reachTime(me, z)
    local d = math.max(0, dist(me.x, me.y, z.x, z.y) - Model.REACH)
    local delay = 0
    if not z.engaged then delay = delay + 1.2 end
    if z.down then delay = delay + 2.0 end
    if z.climbing then delay = delay + 1.5 end
    return delay + d / math.max(z.speed or 0.5, 0.05)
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

-- Expected swings to kill one zombie with this weapon, learned online when possible.
function Combat.swingsToKill(prof, learned)
    if learned and learned > 0 then return learned end
    if prof.unarmed or (prof.damage or 0) <= 0 then return 1e9 end
    return math.max(1, math.ceil(Combat.ZOMBIE_HEALTH / prof.damage))
end

-- Seconds of work to put one zombie down for good with this profile.
function Combat.killSeconds(prof, learned)
    if prof.unarmed then
        return Combat.SHOVE_SECONDS + Combat.STOMPS_TO_KILL * Combat.STOMP_SECONDS
    end
    return Combat.swingsToKill(prof, learned) * prof.swing
end

-- Endurance spent to kill one zombie.
function Combat.killEndurance(prof, learned)
    if prof.unarmed then
        return (prof.endurance or 0.01) * (1 + Combat.STOMPS_TO_KILL * 0.5)
    end
    return Combat.swingsToKill(prof, learned) * (prof.endurance or 0.01)
end

-- Should we fight this crowd at all? Returns ok, reason.
--   level     Combat.NEVER .. Combat.CLEAR from the options
--   cornered  no escape route the planner trusts
-- The test is a queue: zombies arrive in order of their reach time; with kiting we can
-- serve them one at a time only if each arrives after the previous ones are dealt with.
function Combat.viable(s, me, prof, level, cornered, learned)
    if level == Combat.NEVER then return false, "fighting is off" end
    local threats = {}
    for _, z in ipairs(s.engaged) do
        if not z.otherFloor then threats[#threats + 1] = z end
    end
    if #threats == 0 then return false, "nothing to fight" end
    if cornered and level >= Combat.CORNERED then return true, "cornered" end
    if level < Combat.WINNABLE then return false, "only fights when cornered" end
    if (me.endurance or 1) < Combat.MIN_FIGHT_ENDURANCE then return false, "too tired to fight" end
    local sprinters, near = 0, {}
    for _, z in ipairs(threats) do
        if z.class == Model.SPRINTER then sprinters = sprinters + 1 end
        if z.dist < 15 then near[#near + 1] = z end
    end
    -- More than one sprinter at once overwhelms any melee weapon.
    if sprinters > 1 then return false, "several sprinters" end
    if sprinters == 1 and prof.unarmed then return false, "sprinter and no weapon" end
    local kill = Combat.killSeconds(prof, learned)
    local spend = Combat.killEndurance(prof, learned)
    if (me.endurance or 1) - spend * #near < Combat.MIN_FIGHT_ENDURANCE * 0.5 then
        return false, "not enough endurance for " .. #near
    end
    table.sort(near, function(a, b) return Combat.reachTime(me, a) < Combat.reachTime(me, b) end)
    -- The k-th arrival must not come before k-1 kills are done (a little slack for kiting,
    -- which spaces a crowd out; more when the crowd is slow).
    for k, z in ipairs(near) do
        local slack = (z.speed or 1) < 1.2 and 0.5 or 0.85
        if k > 1 and Combat.reachTime(me, z) < (k - 1) * kill * slack then
            return false, string.format("%d arrive faster than %.1fs per kill", #near, kill)
        end
    end
    if (s.enclosure or 0) > 0.6 and #near > 2 then return false, "surrounded" end
    return true, string.format("%d manageable", #near)
end

-- One combat decision. Returns a table:
--   { kind = "swing"|"shove"|"stomp"|"retreat"|"wait"|"approach"|"none", target = z, why }
-- `zeds` are the non-dead zombies near us (engaged and idle), each with x, y, speed, down,
-- engaged, crawling and climbing flags. Facing is the motor's job.
function Combat.choose(me, zeds, prof, opts)
    opts = opts or {}
    local margin = Combat.MARGIN
    local swing = prof.unarmed and Combat.SHOVE_SECONDS or prof.swing
    local standing, downed = {}, {}
    for _, z in ipairs(zeds) do
        z.d = dist(me.x, me.y, z.x, z.y)
        z.rt = Combat.reachTime(me, z)
        if z.down or z.crawling then downed[#downed + 1] = z else standing[#standing + 1] = z end
    end
    table.sort(standing, function(a, b) return a.rt < b.rt end)
    table.sort(downed, function(a, b) return a.d < b.d end)
    local first = standing[1]

    -- 1. A standing zombie at grab range must be dealt with now.
    if first and first.d <= Model.REACH + 0.25 then
        local others = Combat.othersTime(me, zeds, first)
        if not prof.unarmed and first.d >= (prof.minRange or 0) and others > swing + margin then
            return { kind = "swing", target = first, why = "zombie at arm's length" }
        end
        if others > Combat.SHOVE_SECONDS + margin * 0.5 then
            return { kind = "shove", target = first, why = "zombie at arm's length" }
        end
        return { kind = "retreat", target = first, why = "too close and not alone" }
    end

    -- 2. Finish a downed zombie at our feet while nobody else is near.
    for _, z in ipairs(downed) do
        if z.d > Combat.FEET + 0.4 then break end
        local others = Combat.othersTime(me, zeds, z)
        if prof.unarmed or z.d <= Combat.FEET then
            if others > Combat.STOMP_SECONDS + margin then
                return { kind = "stomp", target = z, why = z.crawling and "crawler underfoot" or "zombie on the floor" }
            end
        elseif others > swing + margin then
            -- A weapon reaches a downed zombie a step away (ground attack).
            return { kind = "swing", target = z, why = "zombie on the floor" }
        end
    end

    if not first then
        local z = downed[1]
        if z then return { kind = "approach", target = z, why = "finish the downed zombie" } end
        return { kind = "none", why = "nothing standing" }
    end

    -- 3. Strike the most imminent zombie when it is in weapon range and the swing is safe.
    local range = prof.unarmed and (Model.REACH + 0.3) or prof.range
    local others = Combat.othersTime(me, zeds, first)
    if first.d <= range + 0.1 then
        if others > swing + margin then
            return { kind = prof.unarmed and "shove" or "swing", target = first, why = "in range and alone" }
        end
        return { kind = "retreat", target = first, why = "another would arrive mid-swing" }
    end

    -- 4. It is coming: wait for it to walk into range if waiting is safe, otherwise back off.
    if first.rt < swing + margin and others < swing + margin then
        return { kind = "retreat", target = first, why = "two arriving together" }
    end
    if others > first.rt + swing + margin then
        return { kind = "wait", target = first, why = "let it walk into range" }
    end
    return { kind = "retreat", target = first, why = "space them out" }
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

-- Learned swings-to-kill: running average over observed kills.
function Combat.newStats()
    return { kills = 0, swings = 0, perKill = nil }
end

function Combat.observeKill(stats, swings)
    if not swings or swings < 1 then return end
    stats.kills = stats.kills + 1
    stats.perKill = stats.perKill and (stats.perKill * 0.7 + swings * 0.3) or swings
end

return Combat
