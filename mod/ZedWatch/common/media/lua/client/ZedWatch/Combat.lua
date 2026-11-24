-- ZedWatch combat strategy. Pure Lua over plain tables: no game API.
--
-- Two questions, both before close combat (Brain decides every move once a pursuer is close):
--   Combat.viable    should we fight this crowd at all, or leave? A queue test: zombies arrive
--                    in order of their reach time, and each must arrive after the kills
--                    before it are done.
--   Combat.position  while they are still on their way, where to be: walk out to meet a lone
--                    zombie, walk to a downed one to finish it or to one that is not coming
--                    to strike it, wait, or step back to space a pair out.
-- Engine facts come from Rules.lua (the doom profile); the choices made here are ZedWatch's.
--
-- Weapon profiles (`prof`) come from Sense.weaponProfile:
--   { name, range, minRange, swing, damage, hits, knockdown, endurance, condition, unarmed }
--   swing     seconds from starting an attack until able to act again
--   damage    expected damage per hit against a zombie
--   hits      zombies hit per swing (MaxHitcount)
--   endurance endurance cost per swing (0..1 bar)

local Model = require "ZedWatch/Model"
local Rules = require "ZedWatch/Rules"

local Combat = {}

Combat.NEVER, Combat.CORNERED, Combat.WINNABLE, Combat.CLEAR = 0, 1, 2, 3
-- Short enough to read in the closed combo box (about 150 px); explained in a description.
Combat.LEVELS = { "Never", "Only when cornered", "Winnable fights", "Clear the area" }

-- Engine facts (Rules.lua, doom profile): move times, reach, lunges, reactions.
local R = Rules.doom
Combat.SHOVE_SECONDS = Rules.timing({ unarmed = true }, R).shove
Combat.STOMP_SECONDS = R.stompTime
Combat.LUNGE_SPEED, Combat.LUNGE_RANGE = R.lungeSpeed, R.lungeRange
Combat.ZOMBIE_HEALTH = R.zombieHealth
Combat.STAGGER_SECONDS, Combat.HIT_REACTION_SECONDS = R.shoveStagger, R.hitReaction
Combat.FEET = R.stompReach - 0.05
Combat.FLOOR_BONUS = R.floorBonus
Combat.STOMPS_TO_KILL = math.ceil(R.zombieHealth / R.stompDamage)
-- ZedWatch's own choices.
Combat.MARGIN = 0.35            -- seconds of slack kept on every commitment
Combat.GRAB = 0.95              -- a zombie this close is about to bite (shove reach, a bite starts at 0.72)
Combat.SHOVES_TO_DROP = 3       -- expected shoves before one knocks the zombie over, without the character
Combat.REST_ENDURANCE = 0.75    -- below this the game halves melee damage: rest when safe
Combat.MIN_FIGHT_ENDURANCE = 0.3
Combat.QUEUE_RADIUS = 25        -- pursuers this close count in the "can we win" queue test
Combat.JOIN_RADIUS = 8          -- idle zombies this close join a fight in moments
Combat.MAX_FIGHT, Combat.MAX_FIGHT_CLEAR = 5, 7   -- most zombies a winnable fight takes on
Combat.KITE_SPEED = 1.2         -- zombies slower than this (tiles/s) can be spaced out by kiting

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

-- Time until zombie z could touch us. Zombies that have not noticed us need a moment first;
-- downed ones need to stand up (about two seconds) unless they crawl.
function Combat.reachTime(me, z)
    local d = math.max(0, dist(me.x, me.y, z.x, z.y) - Model.REACH)
    local delay = 0
    if not z.engaged then delay = delay + 1.2 end
    if z.down then delay = delay + 2.0 end
    if z.climbing then delay = delay + 1.5 end
    if z.staggered then
        local hit = z.state and z.state:find("HitReaction", 1, true)
        delay = delay + (hit and Combat.HIT_REACTION_SECONDS or Combat.STAGGER_SECONDS) - math.min(z.stateFor or 0, 0.5)
    end
    local speed = z.speed or 0.5
    -- A pursuer this close lunges for its last tiles: expect it at lunge speed.
    local raw = dist(me.x, me.y, z.x, z.y)
    if z.lunging or (z.engaged and not z.down and not z.crawling and raw < Combat.LUNGE_RANGE) then
        speed = math.max(speed, Combat.LUNGE_SPEED)
    end
    return delay + d / math.max(speed, 0.05)
end

-- Where and when we meet zombie z by walking straight at it, stopping at weapon range:
-- returns the meeting point and the seconds until it is there, or nil when it is already
-- too close to be worth walking out to.
function Combat.meetPoint(me, z, range, walk)
    local d = dist(me.x, me.y, z.x, z.y)
    if d <= range + 1.5 then return nil end
    local speed = z.speed or 0.6
    local meet = (d - range) / ((walk or 1.9) + speed)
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

-- Expected swings to kill one zombie with this weapon at full endurance, learned online
-- when possible (learned values are normalised to full endurance by Combat.observeKill).
function Combat.swingsToKill(prof, learned, endurance)
    local factor = Combat.damageFactor(endurance)
    if learned and learned > 0 then return learned / factor end
    if prof.unarmed or (prof.damage or 0) <= 0 then return 1e9 end
    return math.max(1, math.ceil(Combat.ZOMBIE_HEALTH / (prof.damage * factor)))
end

-- Expected shoves before one knocks a zombie over (the game's roll, Rules.shoveKnock).
function Combat.shovesToDrop(me)
    if not me or not me.strength then return Combat.SHOVES_TO_DROP end
    local chance = Rules.shoveKnock({ strength = me.strength, endurance = Rules.enduranceLevel(me.endurance), heavy = me.heavyLoad, panic = me.panic })
    return 1 / math.max(chance, 0.05)
end

-- Seconds of work to put one zombie down for good with this profile.
function Combat.killSeconds(prof, learned, endurance, me)
    if prof.unarmed then
        return Combat.shovesToDrop(me) * Combat.SHOVE_SECONDS + 1
            + Combat.STOMPS_TO_KILL / Combat.damageFactor(endurance) * Combat.STOMP_SECONDS
    end
    return Combat.swingsToKill(prof, learned, endurance) * prof.swing
end

-- Endurance spent to kill one zombie.
function Combat.killEndurance(prof, learned, endurance, me)
    if prof.unarmed then
        return (prof.endurance or 0.01) * (Combat.shovesToDrop(me) + Combat.STOMPS_TO_KILL)
    end
    return Combat.swingsToKill(prof, learned, endurance) * (prof.endurance or 0.01)
end

-- Should we fight this crowd at all? Returns ok, reason.
--   level     Combat.NEVER .. Combat.CLEAR from the options
--   cornered  no escape route the planner trusts
-- The test is a queue: zombies arrive in order of their reach time; with kiting we can
-- serve them one at a time only if each arrives after the previous ones are dealt with.
function Combat.viable(s, me, prof, level, cornered, learned)
    local ok, why = Combat.winnable(s, me, prof, level, learned)
    if ok or level == Combat.NEVER then return ok, why end
    -- No winnable fight but no way out either: fight back only at arm's length.
    if cornered and level >= Combat.CORNERED and #(s.engaged or {}) > 0 then return true, "cornered" end
    return ok, why
end

-- Can this crowd be beaten? Returns ok, reason.
function Combat.winnable(s, me, prof, level, learned)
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
                if z.down and z.dist < 4 then return true, "finish the downed" end
            end
        end
        return false, "nothing to fight"
    end
    if level < Combat.WINNABLE then return false, "only fights when cornered" end
    if (me.endurance or 1) < Combat.MIN_FIGHT_ENDURANCE then return false, "too tired to fight" end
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
    local kill = Combat.killSeconds(prof, learned, me.endurance, me)
    local spend = Combat.killEndurance(prof, learned, me.endurance, me)
    if (me.endurance or 1) - spend * #near < Combat.MIN_FIGHT_ENDURANCE * 0.5 then
        return false, "not enough endurance for " .. #near
    end
    table.sort(near, function(a, b) return Combat.reachTime(me, a) < Combat.reachTime(me, b) end)
    -- The k-th arrival must not come before k-1 kills are done. Kiting spaces slow zombies
    -- out (we walk faster than they do), so against them half the time is enough. Fast ones
    -- keep pace with a step back: the first kill starts only when the first one arrives,
    -- and the gaps behind it are what they are.
    -- Fast zombies coming from different sides can still be split: walking out to meet the
    -- first, away from the others, starts its kill sooner and leaves them further to go
    -- (the same meeting point and margin Combat.position advances to).
    local first = near[1] and Combat.reachTime(me, near[1]) or 0
    local meetAt, meet
    if near[1] and not prof.unarmed then
        meetAt, meet = Combat.meetPoint(me, near[1], prof.range, me.walk)
    end
    for k, z in ipairs(near) do
        if k > 1 then
            local fine
            if (z.speed or 1) < Combat.KITE_SPEED then
                fine = Combat.reachTime(me, z) >= (k - 1) * kill * 0.5
            else
                fine = Combat.reachTime(me, z) >= first + (k - 1) * kill * 0.85
                    or (meetAt and Combat.reachTime(meetAt, z) > meet + (k - 1) * kill + Combat.MARGIN)
            end
            if not fine then
                return false, string.format("%d arrive faster than %.1fs per kill", #near, kill)
            end
        end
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
--   approach  walk to a downed zombie to finish it, or close in on one that is not coming
--             (Combat.coming) to strike it, when nobody else arrives first
--   advance   walk out to meet a lone zombie, when nobody else could reach the meeting point
--             before the kill is done (it splits a pair and shortens fights against waves)
--   wait      let it come, facing it
--   retreat   two would arrive together: step back to space them out
-- `zeds` are the non-dead zombies near us; opts: { kill = seconds one kill takes (enables
-- advancing), walk = walking speed }.
function Combat.position(me, zeds, prof, opts)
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
    -- Finish a downed zombie while nobody else could arrive before the finishing blows are
    -- done (a weapon blow on the floor, or stomps bare-handed).
    if me.canStomp ~= false then
        for _, z in ipairs(downed) do
            local others = Combat.othersTime(me, zeds, z)
            local need = (prof.unarmed and Combat.STOMPS_TO_KILL * Combat.STOMP_SECONDS or swing) + z.d / 1.5
            if z.d < 4 and others > need + margin and (not first or first.rt > Combat.reachTime(me, z) + 2) then
                local reach = prof.unarmed and Combat.FEET * 0.7 or math.max(0.5, prof.range - 0.3)
                return { kind = "approach", target = z, reach = reach, why = "finish the downed zombie" }
            end
        end
    end
    if not first then return { kind = "none", why = "nothing standing" } end
    local others = Combat.othersTime(me, zeds, first)
    if first.rt < swing + margin and others < swing + margin then
        return { kind = "retreat", target = first, why = "two arriving together" }
    end
    -- Meeting it halfway is safe when, counted from the meeting point, nobody else could
    -- arrive before the kill is done.
    local kill = opts.kill
    if kill and first.health and not prof.unarmed and (prof.damage or 0) > 0 then
        -- This zombie's own remaining health, when the game reports it.
        kill = math.max(1, math.ceil(first.health / (prof.damage * Combat.damageFactor(me.endurance)))) * swing
    end
    -- One that is not coming for us (Combat.coming) will not walk into range, however long we
    -- wait: close in on it and strike it, when nobody else could arrive before the kill is
    -- done. (One climbing in through a window is coming.)
    if kill and not first.climbing and not Combat.coming(first) then
        local walk = math.max(0, first.d - prof.range) / (opts.walk or 1.9)
        if others > walk + kill + margin then
            return { kind = "approach", target = first, why = "close in: it is not coming" }
        end
    end
    local p, meet = Combat.meetPoint(me, first, prof.range, opts.walk)
    if kill and p and Combat.othersTime(p, zeds, first) > meet + kill + margin then
        return { kind = "advance", target = first, to = p, why = "meet it while it is alone" }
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

-- `endurance` is the survivor's endurance during the kill: tired blows are weaker, so the
-- count is normalised to full endurance.
function Combat.observeKill(stats, swings, endurance)
    if not swings or swings < 1 then return end
    swings = swings * Combat.damageFactor(endurance)
    stats.kills = stats.kills + 1
    stats.perKill = stats.perKill and (stats.perKill * 0.7 + swings * 0.3) or swings
end

return Combat
