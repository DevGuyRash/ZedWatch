local T = require "helper"
local Model = require "ZedWatch/Model"
local Combat = require "ZedWatch/Combat"

-- Measured in the lab (Build 42.22, skill 0): an axe swing takes about 0.95 s and takes
-- 0.3-0.4 off a zombie; a shove takes about 0.65 s; a stomp about 0.8 s.
local axe = { name = "Axe", range = 1.2, minRange = 0.61, swing = 0.95, damage = 0.42, hits = 2, endurance = 0.01 }
local hands = { name = "hands", unarmed = true, range = 1.3, minRange = 0, swing = 0.65, damage = 0, hits = 1, endurance = 0.005 }
local me = { x = 0, y = 0, z = 0, endurance = 1 }

-- An engaged zombie walks in at its own speed (approach = closing speed toward us).
local function zed(x, y, extra)
    local z = { x = x, y = y, speed = 0.6, approach = 0.6, engaged = true, down = false, class = Model.SHAMBLER }
    for k, v in pairs(extra or {}) do z[k] = v end
    return z
end

T.case("lone zombie at arm's length gets the axe", function()
    -- 1.1 <= reach 1.05 + 0.25 and >= min range 0.61; nobody else can arrive.
    T.eq(Combat.choose(me, { zed(1.1, 0) }, axe).kind, "swing", "kind")
end)

T.case("second zombie far enough: still swing", function()
    -- Beyond 3 tiles it walks: (3.5 - 1.05) / 0.6 = 4.1 s > swing 0.95 + margin 0.35 = 1.30 s.
    T.eq(Combat.choose(me, { zed(1.15, 0), zed(-3.5, 0) }, axe).kind, "swing", "kind")
end)

T.case("a second zombie two tiles off will lunge: no swing", function()
    -- Within 3 tiles it lunges at 2.5 tiles/s: (2.0 - 1.05) / 2.5 = 0.38 s, too soon even
    -- for a shove (0.875 s), so step back.
    T.eq(Combat.choose(me, { zed(1.15, 0), zed(-2.0, 0) }, axe).kind, "retreat", "kind")
end)

T.case("second zombie closer: shove instead of swing", function()
    -- A sprinter 5 tiles off arrives in (5 - 1.05) / 4.1 = 0.96 s: too soon for a swing
    -- (1.30 s), enough for a shove (0.7 + 0.175 = 0.875 s).
    local sprinter = zed(-5.0, 0, { class = Model.SPRINTER, speed = 4.1 })
    T.eq(Combat.choose(me, { zed(1.15, 0), sprinter }, axe).kind, "shove", "kind")
end)

T.case("two at arm's length: step back", function()
    -- Other arrives in (1.4 - 1.05) / 0.6 = 0.58 s, less than a shove needs.
    T.eq(Combat.choose(me, { zed(1.15, 0), zed(-1.4, 0) }, axe).kind, "retreat", "kind")
end)

T.case("downed zombie at our feet gets stomped", function()
    -- The game stomps only within 0.6 tiles.
    T.eq(Combat.choose(me, { zed(0.5, 0, { down = true }) }, hands).kind, "stomp", "kind")
end)

T.case("downed zombie a step away: step in to stomp", function()
    local d = Combat.choose(me, { zed(0.8, 0, { down = true }) }, hands)
    T.eq(d.kind, "approach", "kind")
    T.truthy(d.reach <= 0.6, "close enough to stomp")
end)

T.case("a weapon finishes a downed zombie from its full range", function()
    -- Floor blows deal at least 5x damage; 1.1 <= axe range 1.2.
    T.eq(Combat.choose(me, { zed(1.1, 0, { down = true }) }, axe).kind, "swing", "kind")
end)

T.case("without auto prone attack the downed are left alone", function()
    local noFloor = { x = 0, y = 0, endurance = 1, canStomp = false }
    T.eq(Combat.choose(noFloor, { zed(0.5, 0, { down = true }) }, hands).kind, "none", "kind")
    T.eq((Combat.viable({ engaged = { zed(6, 0, { dist = 6 }) } }, noFloor, hands, Combat.WINNABLE, false)), false, "unarmed viable")
end)

T.case("knocked-down zombies nearby keep the fight going", function()
    local s = { engaged = {}, all = { zed(2, 0, { down = true, dist = 2 }) } }
    T.truthy((Combat.viable(s, me, axe, Combat.WINNABLE, false)), "viable")
end)

T.case("no stomp while another is about to arrive", function()
    -- The standing zombie at 1.6 lunges in within (1.6 - 1.05) / 2.5 = 0.22 s, so there is
    -- no time for a floor blow on the downed one. Waiting for it and striking as it comes
    -- in is done by 0.22 + 0.95 + 0.35 = 1.52 s, before the downed one is up (2 s).
    local d = Combat.choose(me, { zed(0.8, 0, { down = true }), zed(-1.6, 0) }, axe)
    T.eq(d.kind, "wait", "kind")
    T.eq(d.target.x, -1.6, "the standing one")
end)

T.case("single approaching zombie: let it walk into range", function()
    T.eq(Combat.choose(me, { zed(4, 0) }, axe).kind, "wait", "kind")
end)

T.case("two arriving from both sides at once: step back to split them", function()
    T.eq(Combat.choose(me, { zed(3, 0), zed(-3, 0) }, axe).kind, "retreat", "kind")
end)

T.case("a crawler in reach takes a floor blow", function()
    T.eq(Combat.choose(me, { zed(0.7, 0.3, { crawling = true, class = Model.CRAWLER, speed = 0.35 }) }, axe).kind, "swing", "kind")
end)

T.case("tired blows are weaker: kills take longer", function()
    -- Zombie health 1.0 (measured). Endurance 0.6 is moodle level 1: the game halves melee
    -- damage, so ceil(1.0 / 0.21) = 5 swings instead of ceil(1.0 / 0.42) = 3.
    T.eq(Combat.swingsToKill(axe, nil, 0.6), 5, "swings")
    T.eq(Combat.swingsToKill(axe, nil, 1), 3, "fresh swings")
end)

local function summary(zeds, enclosure)
    for _, z in ipairs(zeds) do z.dist = math.sqrt(z.x * z.x + z.y * z.y) end
    return { engaged = zeds, enclosure = enclosure or 0 }
end

T.case("one shambler with an axe is a winnable fight", function()
    T.truthy((Combat.viable(summary({ zed(6, 0) }), me, axe, Combat.WINNABLE, false)), "viable")
end)

T.case("fighting off means never", function()
    T.eq((Combat.viable(summary({ zed(6, 0) }), me, axe, Combat.NEVER, true)), false, "viable")
end)

T.case("cornered survivors fight at the cornered level", function()
    T.truthy((Combat.viable(summary({ zed(6, 0), zed(-6, 0), zed(0, 6) }), me, axe, Combat.CORNERED, true)), "viable")
end)

T.case("two sprinters are never a fight", function()
    local s = summary({ zed(8, 0, { class = Model.SPRINTER, speed = 4.1 }), zed(-9, 0, { class = Model.SPRINTER, speed = 4.1 }) })
    T.eq((Combat.viable(s, me, axe, Combat.WINNABLE, false)), false, "viable")
end)

T.case("a sprinter with bare hands is not a fight", function()
    local s = summary({ zed(8, 0, { class = Model.SPRINTER, speed = 4.1 }) })
    T.eq((Combat.viable(s, me, hands, Combat.WINNABLE, false)), false, "viable")
end)

T.case("five fast shamblers arriving together are too many", function()
    -- Kill = ceil(1.0 / 0.42) = 3 swings * 0.95 = 2.85 s. All arrive in (6 - 1.05) / 1.3
    -- = 3.8 s; the third must not come before 2 * 2.85 * 0.85 = 4.85 s.
    local zeds = {}
    for i = 1, 5 do
        local a = i * 2 * math.pi / 5
        zeds[i] = zed(6 * math.cos(a), 6 * math.sin(a), { class = Model.FAST, speed = 1.3 })
    end
    T.eq((Combat.viable(summary(zeds), me, axe, Combat.WINNABLE, false)), false, "viable")
end)

T.case("a strung-out pair of shamblers is winnable", function()
    -- Second arrives in (12 - 1.05) / 0.6 = 18.3 s >= 2.85 * 0.5.
    T.truthy((Combat.viable(summary({ zed(5, 0), zed(12, 0) }), me, axe, Combat.WINNABLE, false)), "viable")
end)

T.case("an exhausted survivor does not start a fight", function()
    T.eq((Combat.viable(summary({ zed(6, 0) }), { x = 0, y = 0, endurance = 0.1 }, axe, Combat.WINNABLE, false)), false, "viable")
end)

T.case("any weapon beats bare hands; a nearly broken one counts less", function()
    T.eq(Combat.score(hands), 0, "hands")
    local worn = {}
    for k, v in pairs(axe) do worn[k] = v end
    worn.condition = 1
    T.truthy(Combat.score(axe) > Combat.score(worn) and Combat.score(worn) > 0, "worn axe")
    T.eq((Combat.best({ worn, axe })), axe, "best")
end)

T.case("learned blows per kill replace the prior", function()
    local st = Combat.newStats()
    Combat.observeKill(st, 4)
    T.eq(st.perKill, 4, "first kill")
    Combat.observeKill(st, 4, 0.6)   -- 4 tired blows = 2 fresh ones
    T.near(st.perKill, 3.4, 1e-6, "smoothed")
    T.near(Combat.killSeconds(axe, st.perKill), 3.4 * 0.95, 1e-6, "kill seconds")
end)

T.case("shoves needed follow the game's knock-down roll", function()
    -- Strength 5, fresh: 35 + 10 = 45 % -> 1 / 0.45 = 2.22 shoves.
    T.near(Combat.shovesToDrop({ strength = 5, endurance = 1, heavyLoad = 0 }), 1 / 0.45, 1e-6, "average")
    -- Strength 2, endurance 0.4 (level 2), heavy load 1: 35 + 4 - 10 - 5 = 24 %.
    T.near(Combat.shovesToDrop({ strength = 2, endurance = 0.4, heavyLoad = 1 }), 1 / 0.24, 1e-6, "weak and tired")
end)

T.case("a lone far zombie is met halfway", function()
    -- Meet in (8 - 1.2) / (1.9 + 0.6) = 2.72 s; nobody else around.
    local d = Combat.choose(me, { zed(8, 0) }, axe, { kill = 4.75, walk = 1.9 })
    T.eq(d.kind, "advance", "kind")
    -- Meeting point: 1 - (1.2 + 0.6 * 2.72) / 8 = 0.646 of the way, about x = 5.17.
    T.near(d.to.x, 5.168, 0.01, "meeting point")
end)

T.case("no advance when another zombie would reach the meeting point mid-kill", function()
    -- Second zombie at (9, 3) is 4.87 from the meeting point: (4.87 - 1.05) / 0.6 = 6.4 s
    -- < 2.72 + 4.75 + 0.35 = 7.8 s. From where we stand it needs 14.1 s, so waiting is fine.
    T.eq(Combat.choose(me, { zed(8, 0), zed(9, 3) }, axe, { kill = 4.75, walk = 1.9 }).kind, "wait", "kind")
end)

T.case("advance ignores zombies far behind", function()
    -- (-6, 0) is 11.2 from the meeting point: 16.9 s > 7.8 s.
    T.eq(Combat.choose(me, { zed(8, 0), zed(-6, 0) }, axe, { kill = 4.75, walk = 1.9 }).kind, "advance", "kind")
end)

T.case("a zombie inside bite range is shoved even with another on its way", function()
    -- Stepping back does not shake a zombie at 0.6 tiles; a shove cancels the frontal bite.
    T.eq(Combat.choose(me, { zed(0.6, 0), zed(-2.0, 0) }, axe).kind, "shove", "kind")
end)

T.case("two at arm's length: break away rather than stand and shove", function()
    -- Second at 1.2 <= reach 1.05 + 0.45: while shoving one, the other bites from the side.
    T.eq(Combat.choose(me, { zed(0.6, 0), zed(-1.2, 0) }, axe).kind, "break", "kind")
end)

T.case("a shove that did not push it off is not repeated", function()
    local z = zed(0.5, 0)
    local d = Combat.choose(me, { z }, axe, { shovedRecently = function(x) return x == z end })
    T.eq(d.kind, "break", "kind")
end)

local Motor = require "ZedWatch/Motor"

T.case("steering bends around a zombie ahead and ignores one behind", function()
    -- Heading +x with a zombie 1.0 ahead, slightly to the left (+y): weight
    -- ((2.2 - 1.02) / 2.2)^2 * 2.5 = 0.72 pushes the direction to -y and slows +x.
    local m = { obstacles = { { x = 1.0, y = 0.2 } } }
    local dx, dy = Motor.avoid(m, 0, 0, 1, 0)
    T.truthy(dy < -0.1, "pushed away to -y")
    T.truthy(dx < 1, "slowed toward it")
    local bx, by = Motor.avoid({ obstacles = { { x = -1.0, y = 0 } } }, 0, 0, 1, 0)
    T.near(bx, 1, 1e-9, "behind: unchanged x")
    T.near(by, 0, 1e-9, "behind: unchanged y")
end)

T.case("a reeling zombie just out of reach is followed up", function()
    -- Axe range 1.2; staggered at 1.8 <= 1.2 + 0.9 and nobody else near: step in to 0.95.
    local d = Combat.choose(me, { zed(1.8, 0, { staggered = true }) }, axe)
    T.eq(d.kind, "advance", "kind")
    T.near(d.to.x, 0.85, 1e-6, "step in to range - 0.25 from it")
end)

T.case("the target's own health sets the kill time when advancing", function()
    -- Meeting point (5.17, 0). A second zombie at (8, 2.8) is 3.98 from it: arrives in
    -- (3.98 - 1.05) / 0.6 = 4.9 s. Health 0.4 needs ceil(0.4 / 0.42) = 1 swing: 2.72 + 0.95
    -- + 0.35 = 4.0 s fits. Health 1.0 needs 3 swings: 2.72 + 2.85 + 0.35 = 5.9 s does not.
    local zeds = { zed(8, 0, { health = 0.4 }), zed(8, 2.8) }
    T.eq(Combat.choose(me, zeds, axe, { kill = 4.75, walk = 1.9 }).kind, "advance", "wounded target")
    zeds = { zed(8, 0, { health = 1.0 }), zed(8, 2.8) }
    T.truthy(Combat.choose(me, zeds, axe, { kill = 4.75, walk = 1.9 }).kind ~= "advance", "fresh target")
end)

T.case("keep out of reach of a zombie climbing in through a window", function()
    T.eq(Combat.choose(me, { zed(1.3, 0, { climbing = true }) }, axe).kind, "retreat", "too close to the window")
    T.truthy(Combat.choose(me, { zed(2.2, 0, { climbing = true }) }, axe).kind ~= "retreat", "far enough")
end)

T.case("a tired survivor shoves first and finishes on the floor", function()
    -- Endurance 0.6 halves damage; a floor blow does at least 5x, so shove-then-finish wins.
    local tired = { x = 0, y = 0, endurance = 0.6 }
    T.eq(Combat.choose(tired, { zed(1.2, 0) }, axe).kind, "shove", "tired")
    T.eq(Combat.choose(me, { zed(1.2, 0) }, axe).kind, "swing", "fresh")
end)

T.case("idle zombies close by count as joining the fight", function()
    -- Bare hands, Strength 5: kill = (1 / 0.45) * 0.7 + 1 + 4 * 0.9 = 6.16 s. An idle fast
    -- shambler 3.2 tiles away arrives in 1.2 + (3.2 - 1.05) / 1.3 = 2.85 s < 6.16 * 0.85.
    local fast = function(x, y, engaged) return zed(x, y, { class = Model.FAST, speed = 1.3, engaged = engaged, dist = math.sqrt(x * x + y * y) }) end
    local s = { engaged = { fast(3, 0, true) }, idle = { fast(-2, 2.5, false), fast(0, -3, false) }, enclosure = 0 }
    T.eq((Combat.viable(s, { x = 0, y = 0, endurance = 1, strength = 5 }, hands, Combat.WINNABLE, false)), false, "viable")
    s.idle = {}
    T.truthy((Combat.viable(s, { x = 0, y = 0, endurance = 1, strength = 5 }, hands, Combat.WINNABLE, false)), "alone it is winnable")
end)

T.case("a swing starts from inside the weapon's reach, earlier for a zombie closing in", function()
    -- Axe range 1.2, sweet spot 0.1: a standing zombie is struck from 1.1; one closing at
    -- 0.6 tiles/s walks 0.21 tiles into the 0.35 s windup, so from 1.31; a lunge at most +0.35.
    T.near(Combat.strikeRange(axe, { approach = 0 }), 1.1, 1e-9, "standing")
    T.near(Combat.strikeRange(axe, { approach = 0.6 }), 1.31, 1e-9, "closing")
    T.near(Combat.strikeRange(axe, { approach = 0, lunging = true }), 1.45, 1e-9, "lunging")
    -- A zombie standing at 1.18, just inside reach, is shoved rather than swung at.
    T.eq(Combat.choose(me, { zed(1.18, 0, { approach = 0 }) }, axe).kind, "shove", "edge of reach")
end)

T.case("a winnable fight takes on at most five", function()
    -- Six shamblers strung out from 5 to 20 tiles (all inside the 25-tile queue radius)
    -- pass the queue test but not the cap.
    local zeds = {}
    for i = 1, 6 do zeds[i] = zed(2 + 3 * i, 0) end
    local ok, why = Combat.viable(summary(zeds), me, axe, Combat.WINNABLE, false)
    T.eq(ok, false, "viable")
    T.truthy(why:find("too many"), why)
end)

T.case("a fast zombie on the heels of the first arrives mid-kill: no fight", function()
    -- Kill = 3 swings * 0.95 = 2.85 s. The first, at 2.7 tiles, lunges: (2.7 - 1.05) / 2.5
    -- = 0.66 s. The second walks at 1.3: (4.5 - 1.05) / 1.3 = 2.65 s, before the first kill
    -- is done at 0.66 + 2.85 * 0.85 = 3.08 s (fast zombies keep pace with a step back).
    -- The third, (9 - 1.05) / 1.3 = 6.1 s, would be in time.
    local fast = { class = Model.FAST, speed = 1.3, approach = 1.3 }
    local s = summary({ zed(2.7, 0, fast), zed(4.5, 0, fast), zed(9, 0, fast) })
    T.eq((Combat.viable(s, me, axe, Combat.WINNABLE, false)), false, "viable")
end)

T.case("a fast pair far enough apart is still a fight", function()
    -- First 0.66 s as above; second (6 - 1.05) / 1.3 = 3.81 s >= 3.08 s.
    local fast = { class = Model.FAST, speed = 1.3, approach = 1.3 }
    T.truthy((Combat.viable(summary({ zed(2.7, 0, fast), zed(6, 0, fast) }), me, axe, Combat.WINNABLE, false)), "viable")
end)

T.case("pursuers all beyond the queue radius do not break the fight test", function()
    -- 30 tiles > the 25-tile queue radius: nothing to queue, and no error.
    local s = summary({ zed(30, 0, { class = Model.FAST, speed = 1.3 }) })
    local ok = pcall(Combat.viable, s, me, axe, Combat.WINNABLE, false)
    T.truthy(ok, "no error")
end)

T.case("a fast pair from opposite sides is split by meeting the first", function()
    -- Kill 2.85 s. Standing: first (4 - 1.05) / 1.3 = 2.27 s, second (7 - 1.05) / 1.3 = 4.58 s
    -- < 2.27 + 2.85 * 0.85 = 4.69 s. Walking out: meet in (4 - 1.2) / (1.9 + 1.3) = 0.875 s at
    -- x = 4 * (1 - (1.2 + 1.3 * 0.875) / 4) = 1.6625; the second then needs
    -- (8.6625 - 1.05) / 1.3 = 5.86 s > 0.875 + 2.85 + 0.35 = 4.075 s.
    local fast = { class = Model.FAST, speed = 1.3, approach = 1.3 }
    local s = summary({ zed(4, 0, fast), zed(-7, 0, fast) })
    T.truthy((Combat.viable(s, me, axe, Combat.WINNABLE, false)), "viable")
    -- And the move is the same walk out.
    local d = Combat.choose(me, { zed(4, 0, fast), zed(-7, 0, fast) }, axe, { kill = 2.85, walk = 1.9 })
    T.eq(d.kind, "advance", "kind")
    T.near(d.to.x, 1.6625, 1e-6, "meeting point")
end)

T.case("a fast pair in a line cannot be split by walking at them", function()
    -- Same pair, the second behind the first at x = 7: standing 4.58 s < 4.69 s; from the
    -- meeting point it needs (7 - 1.6625 - 1.05) / 1.3 = 3.30 s < 4.075 s.
    local fast = { class = Model.FAST, speed = 1.3, approach = 1.3 }
    T.eq((Combat.viable(summary({ zed(4, 0, fast), zed(7, 0, fast) }), me, axe, Combat.WINNABLE, false)), false, "viable")
end)
