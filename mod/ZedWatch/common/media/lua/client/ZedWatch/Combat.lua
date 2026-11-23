-- ZedWatch combat decisions. Pure Lua over plain tables: no game API.
--
-- Fighting in Project Zomboid is safe exactly when no second zombie can reach the survivor
-- while an attack is committed. Every decision here follows from that one rule:
--   * swing    a zombie in weapon range, when nobody else can arrive before the swing has
--              landed and recovered; on a downed zombie the blow does at least 5x damage
--   * shove    a zombie already inside grab reach, or any zombie with bare hands: quick,
--              cancels a frontal bite while it plays, knocks zombies over now and then
--   * stomp    bare hands on a downed zombie or crawler at our feet
--   * retreat  anything else that would let a zombie touch us: step back to re-open the gap
--   * wait     a single zombie walks into range: hold position, facing it
--   * advance  a lone zombie is far off: walk out to meet it, when nobody else could reach
--              the meeting point before the kill is done (shortens fights against waves)
--   * approach step up to a downed zombie to finish it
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
-- Short enough to read in the closed combo box (about 150 px); explained in a description.
Combat.LEVELS = { "Never", "Only when cornered", "Winnable fights", "Clear the area" }

-- Seconds of each committed move (priors, refined online from observed animation times).
-- Measured in the lab (Build 42.22, skill 0): a shove takes about 0.65 s and knocks a
-- zombie over about a third of the time (the game's shove roll is 35 + 2 x Strength); a
-- stomp about 0.8 s, four of them kill; a downed zombie stays down for several seconds.
Combat.SHOVE_SECONDS = 0.7
Combat.STOMP_SECONDS = 0.9
Combat.MARGIN = 0.35            -- seconds of slack kept on every commitment
-- A zombie this close is about to bite (the game starts a bite within 0.72 tiles and lands
-- it within 1.0). Running does not shake it off; a shove does: while the shove plays a
-- frontal bite is cancelled, and with a weapon in hand one shove pushes up to three.
Combat.GRAB = 0.95
Combat.LUNGE_SPEED = 2.5        -- tiles/s of a lunging zombie (bursts well above its walk)
Combat.WINDOW_LUNGE = 1.7       -- keep this far from a zombie climbing in (its lunge knocks down)
Combat.LUNGE_RANGE = 3.0        -- pursuers closer than this are expected to lunge
Combat.ZOMBIE_HEALTH = 1.0      -- measured: a fresh default-toughness zombie
Combat.STAGGER_SECONDS = 0.8    -- a reeling zombie cannot attack for about this long
Combat.STOMPS_TO_KILL = 4       -- prior for an unarmed stomp on a downed zombie
Combat.SHOVES_TO_DROP = 3       -- expected shoves before one knocks the zombie over
Combat.FEET = 0.55              -- the game stomps only within 0.6 tiles
Combat.FLOOR_BONUS = 5          -- weapon blows on a downed zombie deal at least 5x damage
Combat.REST_ENDURANCE = 0.75    -- below this the game halves melee damage: rest when safe
Combat.MIN_FIGHT_ENDURANCE = 0.3
Combat.QUEUE_RADIUS = 25        -- pursuers this close count in the "can we win" queue test
Combat.JOIN_RADIUS = 8          -- idle zombies this close join a fight in moments
Combat.MAX_FIGHT, Combat.MAX_FIGHT_CLEAR = 5, 7   -- most zombies a winnable fight takes on
Combat.KITE_SPEED = 1.2         -- zombies slower than this (tiles/s) can be spaced out by kiting

-- Melee damage multiplier from the endurance moodle (levels at 0.75, 0.5, 0.25, 0.1).
function Combat.damageFactor(endurance)
    endurance = endurance or 1
    if endurance > 0.75 then return 1 end
    if endurance > 0.5 then return 0.5 end
    if endurance > 0.25 then return 0.2 end
    if endurance > 0.1 then return 0.1 end
    return 0.05
end

local function dist(ax, ay, bx, by)
    local dx, dy = ax - bx, ay - by
    return math.sqrt(dx * dx + dy * dy)
end
Combat.dist = dist

-- Time until zombie z could touch us. Zombies that have not noticed us need a moment first;
-- downed ones need to stand up (about two seconds) unless they crawl.
-- How far away a swing should start. A swing at the very edge of a weapon's reach
-- misses whatever moves, and a miss leaves the survivor recovering while the zombie closes
-- in; so strike from a little inside it, earlier for a zombie closing in (it walks into the
-- blow during the windup, about 0.35 s; a lunging one closes fastest).
Combat.SWEET_SPOT = 0.1
Combat.WINDUP = 0.35

function Combat.strikeRange(prof, z)
    if prof.unarmed then return prof.range end
    local closing = math.max(0, (z and z.approach) or 0)
    if z and z.lunging then closing = math.max(closing, Combat.LUNGE_SPEED) end
    return prof.range - Combat.SWEET_SPOT + math.min(0.35, closing * Combat.WINDUP)
end

function Combat.reachTime(me, z)
    local d = math.max(0, dist(me.x, me.y, z.x, z.y) - Model.REACH)
    local delay = 0
    if not z.engaged then delay = delay + 1.2 end
    if z.down then delay = delay + 2.0 end
    if z.climbing then delay = delay + 1.5 end
    if z.staggered then delay = delay + Combat.STAGGER_SECONDS end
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

-- Expected shoves before one knocks a zombie over. The game's roll is
-- 35 + 2 x Strength percent, minus 5 per endurance and heavy-load moodle level.
function Combat.shovesToDrop(me)
    if not me or not me.strength then return Combat.SHOVES_TO_DROP end
    local e = me.endurance or 1
    local level = (e > 0.75 and 0) or (e > 0.5 and 1) or (e > 0.25 and 2) or (e > 0.1 and 3) or 4
    local chance = (35 + 2 * me.strength - 5 * level - 5 * (me.heavyLoad or 0)) / 100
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
    -- (the same meeting point and margin Combat.choose advances to).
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

-- One combat decision. Returns a table:
--   { kind = "swing"|"shove"|"stomp"|"retreat"|"break"|"wait"|"advance"|"approach"|"none", target = z, why }
--   break = get away now at speed (several at arm's length, or a shove that did not work)
-- opts.shovedRecently(z) = true when z was shoved within the last second.
-- opts.kill = seconds one kill takes (enables advancing); opts.walk = walking speed.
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

    -- 0. A zombie climbing in through a window can lunge through it and knock the survivor
    -- over: keep out of its reach until it is inside.
    for _, z in ipairs(standing) do
        if z.climbing and z.d < Combat.WINDOW_LUNGE then
            return { kind = "retreat", target = z, why = "out of reach of a window lunge" }
        end
    end

    -- 1. A standing zombie at grab range must be dealt with now. One zombie: shove it off.
    -- Two or more at arm's length, or a shove that just failed to move it: standing still to
    -- shove lets the others bite from the sides (and three around drag the survivor down),
    -- so break away instead.
    if first and first.d <= Combat.GRAB then
        local close = 0
        for _, z in ipairs(standing) do
            if z.d <= Model.REACH + 0.45 then close = close + 1 end
        end
        if close >= 2 then return { kind = "break", target = first, why = "several at arm's length" } end
        if opts.shovedRecently and opts.shovedRecently(first) then
            return { kind = "break", target = first, why = "the shove did not push it off" }
        end
        return { kind = "shove", target = first, why = "about to bite" }
    end
    if first and first.d <= Model.REACH + 0.25 then
        local others = Combat.othersTime(me, zeds, first)
        local tired = me.canStomp ~= false and Combat.damageFactor(me.endurance) < 1
        if not prof.unarmed and not tired and first.d >= (prof.minRange or 0) and first.d <= Combat.strikeRange(prof, first)
            and others > swing + margin then
            return { kind = "swing", target = first, why = "zombie at arm's length" }
        end
        if others > Combat.SHOVE_SECONDS + margin * 0.5 then
            return { kind = "shove", target = first, why = "zombie at arm's length" }
        end
        return { kind = "retreat", target = first, why = "too close and not alone" }
    end

    -- 2. Finish a downed zombie while nobody else is near: a weapon blow on the floor (at
    -- least five times the damage), or a stomp at our feet with bare hands.
    local floor = me.canStomp ~= false
    local finish
    if floor then
        for _, z in ipairs(downed) do
            local others = Combat.othersTime(me, zeds, z)
            if not prof.unarmed and z.d <= prof.range then
                if others > swing + margin then
                    return { kind = "swing", target = z, why = z.crawling and "crawler on the floor" or "zombie on the floor" }
                end
            elseif prof.unarmed and z.d <= Combat.FEET then
                if others > Combat.STOMP_SECONDS + margin then
                    return { kind = "stomp", target = z, why = z.crawling and "crawler underfoot" or "zombie on the floor" }
                end
            end
            -- Worth walking over to: nobody else arrives before the finishing blows are done.
            local need = (prof.unarmed and Combat.STOMPS_TO_KILL * Combat.STOMP_SECONDS or swing) + z.d / 1.5
            if not finish and z.d < 4 and others > need + margin then finish = z end
        end
    end

    if not first or (finish and first.rt > Combat.reachTime(me, finish) + 2) then
        if finish then
            local reach = prof.unarmed and Combat.FEET * 0.7 or math.max(0.5, prof.range - 0.3)
            return { kind = "approach", target = finish, reach = reach, why = "finish the downed zombie" }
        end
        if not first then return { kind = "none", why = "nothing standing" } end
    end

    -- 3. Strike the most imminent zombie when it is in weapon range and the swing is safe.
    local range = prof.range
    local others = Combat.othersTime(me, zeds, first)
    -- A zombie reeling from a shove or hit just out of reach: step in and hit it before it
    -- recovers (the shove-then-swing combination).
    if first.staggered and not prof.unarmed and first.d > range and first.d <= range + 0.9
        and others > swing + margin + 0.5 then
        local f = (first.d - (range - 0.25)) / first.d
        return { kind = "advance", target = first, to = { x = me.x + (first.x - me.x) * f, y = me.y + (first.y - me.y) * f },
            why = "follow up while it reels" }
    end
    if first.d <= Combat.strikeRange(prof, first) then
        if others > swing + margin then
            -- Tired blows do half damage or less, but a blow on a downed zombie still kills:
            -- shoving it over (cheap) and finishing it on the floor costs less endurance.
            if not prof.unarmed and me.canStomp ~= false and Combat.damageFactor(me.endurance) < 1
                and first.d <= Model.REACH + 0.3 then
                return { kind = "shove", target = first, why = "tired: shove it down, finish it on the floor" }
            end
            return { kind = prof.unarmed and "shove" or "swing", target = first, why = "in range and alone" }
        end
        return { kind = "retreat", target = first, why = "another would arrive mid-swing" }
    end

    -- 4. It is coming: wait for it to walk into range if waiting is safe, otherwise back off.
    if first.rt < swing + margin and others < swing + margin then
        return { kind = "retreat", target = first, why = "two arriving together" }
    end
    -- Meeting it halfway is safe when, counted from the meeting point, nobody else could
    -- arrive before the kill is done. It also splits a pair that would arrive together.
    local kill = opts.kill
    if kill and first.health and not prof.unarmed and (prof.damage or 0) > 0 then
        -- This zombie's own remaining health, when the game reports it.
        kill = math.max(1, math.ceil(first.health / (prof.damage * Combat.damageFactor(me.endurance)))) * swing
    end
    local p, meet = Combat.meetPoint(me, first, range, opts.walk)
    if kill and p then
        if Combat.othersTime(p, zeds, first) > meet + kill + margin then
            return { kind = "advance", target = first, to = p, why = "meet it while it is alone" }
        end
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
