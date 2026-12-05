local T = require "helper"
local Rules = require "ZedWatch/Rules"
local Rollout = require "ZedWatch/Rollout"

-- What zombies hear of the survivor. Expected values are the engine's, read from its bytecode and worked by hand:
-- CombatManager.attackCollisionCheck makes every blow that lands a sound of 8 tiles, one time in 3 (a stomp always)
-- with one of 10, else one time in 7 with one of 16; WorldSoundManager.getBiggestSoundZomb has a zombie hear one within
-- its radius times its hearing, a floor counting 3 tiles, farther by 1.2 between rooms and 1.4 more between in and out;
-- IsoWindow.WeaponHit makes a broken window a sound of 20.

T.case("the engine's sounds: a blow's 8, 10 and 16, a broken window's 20", function()
    local S = Rules.blowSounds
    T.eq(S.always, 8); T.eq(S.often, 10); T.eq(S.oftenIn, 3); T.eq(S.loud, 16); T.eq(S.loudIn, 7); T.eq(S.knife, 4)
    T.eq(Rules.windowSound, 20)
end)

T.case("how far a fight's blows are heard: the loudest at the worst, the likelier as usual, the certain at the best", function()
    -- Per blow P(16) = 2/3 x 1/7 = 2/21 and P(10 or more) = 1/3 + 2/21 = 3/7. After k blows the chance one was that
    -- loud is 1 - (1 - p)^k: 10 or more passes even at the 2nd blow (1 - (4/7)^2 = 0.67), 16 at the 7th
    -- (1 - (19/21)^7 = 0.504; at the 6th 0.451).
    T.eq(Rules.blowHeard(1, false, Rules.doom), 16, "at the worst the first may be the loud one")
    T.eq(Rules.blowHeard(1, false, Rules.normal), 8, "as usual the first is only the 8")
    T.eq(Rules.blowHeard(2, false, Rules.normal), 10, "by the second a 10 is likelier than not")
    T.eq(Rules.blowHeard(6, false, Rules.normal), 10)
    T.eq(Rules.blowHeard(7, false, Rules.normal), 16, "by the seventh a 16 is likelier than not")
    T.eq(Rules.blowHeard(50, false, Rules.happy), 8, "at the best only the certain 8")
    T.eq(Rules.blowHeard(1, true, Rules.normal), 10, "a stomp always makes its 10")
    T.eq(Rules.blowHeard(9, true, Rules.doom), 10, "and never the 16")
end)

T.case("who hears a sound: its radius times the hearing, floors three tiles, walls a share farther", function()
    local function ear(x, y, z, room, hearing) return { x = x, y = y, z = z, room = room, hearing = hearing } end
    T.truthy(Rules.hears(8, 0, 0, 0, nil, ear(7.9, 0, 0)), "within 8")
    T.truthy(not Rules.hears(8, 0, 0, 0, nil, ear(8.1, 0, 0)), "beyond 8")
    T.truthy(not Rules.hears(8, 0, 0, 0, nil, ear(7.9, 0, 0, nil, 0.5)), "poor hearing halves it")
    T.truthy(Rules.hears(8, 0, 0, 0, nil, ear(0, 0, 1)), "a floor up, right above")
    -- 7.5^2 + 3^2 = 65.25 > 64
    T.truthy(not Rules.hears(8, 0, 0, 0, nil, ear(7.5, 0, 1)), "a floor up counts three tiles")
    -- Between two rooms: 49/64 x 1.2 = 0.92 heard; 56.25/64 x 1.2 = 1.05 not.
    T.truthy(Rules.hears(8, 0, 0, 0, "a", ear(7, 0, 0, "b")))
    T.truthy(not Rules.hears(8, 0, 0, 0, "a", ear(7.5, 0, 0, "b")))
    -- In and out: x 1.2 x 1.4 = 1.68; 36/64 x 1.68 = 0.945 heard, 39.69/64 x 1.68 = 1.04 not.
    T.truthy(Rules.hears(8, 0, 0, 0, "a", ear(6, 0, 0, false)))
    T.truthy(not Rules.hears(8, 0, 0, 0, "a", ear(6.3, 0, 0, false)))
    T.truthy(Rules.hears(8, 0, 0, 0, false, ear(7.9, 0, 0, false)), "both outdoors: no wall between")
end)

local axe = { range = 1.2, minRange = 0.61, swing = 0.95, damage = 0.35, hits = 2, angle = 0.72, endurance = 0.01, weaponType = "2handed" }

local function zed(id, x, y, speed, extra)
    local z = { id = id, x = x, y = y, z = 0, dist = math.sqrt(x * x + y * y), speed = speed, lunge = math.max(speed, 2),
        engaged = true, targetsMe = true, seen = 1, approach = speed, health = 1 }
    for k, v in pairs(extra or {}) do z[k] = v end
    return z
end

T.case("a fight is heard: one that had not noticed the survivor, within a blow's 8 tiles, comes to it", function()
    -- One shambler on the survivor and one 7.5 tiles behind it that has not noticed it: as usual it stays where it is
    -- (nothing it sees or hears of the survivor otherwise: footsteps carry 7 at a walk), but the first blow's 8 tiles
    -- reach it, and it comes and is fought too. Deaf, it stays.
    local function play(hearing)
        local zs = { zed(1, 1.5, 0, 0.6), zed(2, -7.5, 0, 0.6, { engaged = false, targetsMe = false, seen = 0, approach = 0, hearing = hearing }) }
        local me = { x = 0, y = 0, z = 0, fx = 1, fy = 0, endurance = 1 }
        return Rollout.play(Rollout.cast({ me = me, summary = { all = zs }, prof = axe, walk = 1.9, run = 3.7, sprint = 4.6 }, Rules.normal), { fight = true })
    end
    local heard, deaf = play(1), play(0)
    T.eq(deaf.kills, 1, "deaf, the one behind stays where it is")
    T.eq(heard.kills, 2, "hearing the fight, it comes and is killed too")
end)

T.case("a window broken calls in what hears its 20 tiles as the survivor gets there", function()
    -- At the window the survivor takes 2 s; the pane breaks 1 s in. One that has not noticed it, 15 tiles off, hears it
    -- and comes: before the survivor is through, so it is there when it lands.
    local z = zed(1, 15, 0, 1.5, { engaged = false, targetsMe = false, seen = 0, approach = 0 })
    local me = { x = 0, y = 0, z = 0, fx = 1, fy = 0, endurance = 1 }
    local c = Rollout.cast({ me = me, summary = { all = { z } }, prof = axe, walk = 1.9, run = 3.7, sprint = 4.6 }, Rules.normal)
    local quiet = Rollout.play(c, { act = { seconds = 2 }, horizon = 30 })
    local loud = Rollout.play(c, { act = { seconds = 2, sound = { radius = 20, at = 1 } }, horizon = 30 })
    T.eq(quiet.slack, math.huge, "unheard, it stays where it is")
    T.truthy(loud.slack < math.huge, "heard, it comes: " .. tostring(loud.slack))
end)

T.case("at the worst too, a broken window starts what hears it at once, not once noticing would take", function()
    -- Under doom one that has not noticed the survivor comes anyway, once noticing takes (Threat.NOTICE). A pane broken
    -- 0.2 s into the act within its 20 tiles has it come from then: its slack is shorter by the notice less that 0.2 s.
    local Threat = require "ZedWatch/Threat"
    local z = zed(1, 15, 0, 1.5, { engaged = false, targetsMe = false, seen = 0, approach = 0 })
    local me = { x = 0, y = 0, z = 0, fx = 1, fy = 0, endurance = 1 }
    local c = Rollout.cast({ me = me, summary = { all = { z } }, prof = axe, walk = 1.9, run = 3.7, sprint = 4.6 }, Rules.doom)
    local quiet = Rollout.play(c, { act = { seconds = 2 }, horizon = 30 })
    local loud = Rollout.play(c, { act = { seconds = 2, sound = { radius = 20, at = 0.2 } }, horizon = 30 })
    T.near(quiet.slack - loud.slack, Threat.NOTICE - 0.2, 0.3, "sooner by the notice less the moment before the pane broke")
    local again = Rollout.play(c, { act = { seconds = 2 }, horizon = 30 })
    T.eq(again.slack, quiet.slack, "the cast is left as it was for the next play")
end)

T.case("a sprinter behind two dozen nearer shamblers on the same bearing is still played", function()
    -- 24 shamblers within 6 tiles east reach the survivor within some 12 s at 0.5 tiles/s; a sprinter 60 tiles east at
    -- 4 tiles/s takes 15 s, so it is not among the 24 soonest. As its bearing's fastest it is kept.
    local zs = {}
    for k = 1, 24 do zs[k] = zed(k, 1 + k * 0.2, 0, 0.5) end
    zs[25] = zed(25, 60, 0, 4)
    local me = { x = 0, y = 0, z = 0, fx = 1, fy = 0, endurance = 1 }
    local c = Rollout.cast({ me = me, summary = { all = zs }, prof = axe, walk = 1.9, run = 3.7, sprint = 4.6 }, Rules.doom)
    local kept = false
    for i = 1, c.n do kept = kept or c.ref[i] == zs[25] end
    T.truthy(kept, "the sprinter is in the play")
end)

T.case("of two sprinters behind the shamblers, the nearer is played as well as the faster", function()
    -- Two dozen shamblers within 2 tiles (all at it within some 3 s), a sprinter 40 tiles east at 4 tiles/s (10 s) and
    -- one 80 tiles east at 4.2 (19 s): neither is among the 24 soonest; the nearer comes first, so keeping only the
    -- fastest would miss what catches the survivor soonest.
    local zs = {}
    for k = 1, 24 do zs[k] = zed(k, 1 + k * 0.04, 0, 0.5) end
    zs[25], zs[26] = zed(25, 40, 0, 4), zed(26, 80, 0, 4.2)
    local me = { x = 0, y = 0, z = 0, fx = 1, fy = 0, endurance = 1 }
    local c = Rollout.cast({ me = me, summary = { all = zs }, prof = axe, walk = 1.9, run = 3.7, sprint = 4.6 }, Rules.doom)
    local near, far = false, false
    for i = 1, c.n do near, far = near or c.ref[i] == zs[25], far or c.ref[i] == zs[26] end
    T.truthy(near, "the nearer sprinter is in the play")
    T.truthy(far, "and the faster")
end)

T.case("pursuit and sound clocks both follow the sampled game rate", function()
    -- At 60 updates per second, getMultiplier() == 1.6 advances the sight
    -- clock 96 units/s. getThirtyFPSMultiplier() divides that by 1.6.
    local bonus, memory, listen, cooldown = Rules.pursuitTimes({frameSeconds=1/60,multiplier=1.6},800/48)
    T.near(bonus,720/96)
    T.near(memory,800/96)
    T.near(listen,240/96)
    T.near(cooldown,5/60)
end)
