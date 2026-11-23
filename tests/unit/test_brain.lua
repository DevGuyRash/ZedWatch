local T = require "helper"
local Rules = require "ZedWatch/Rules"
local Brain = require "ZedWatch/Brain"

-- Brain decides with the doom profile (Rules.lua): every uncertain quantity at its worst for
-- the survivor. Expected values worked out by hand from Rules.lua.

local D, N = Rules.doom, Rules.normal
local axe = { range = 1.2, minRange = 0.61, swing = 0.95, damage = 0.35, hits = 2, angle = 0.72, endurance = 0.01 }

local function state(zeds, me, prof)
    local m = { x = 0, y = 0, fx = 1, fy = 0, busy = 0, guard = 0, moving = false, walk = 1.9, run = 3.7, sprint = 4.6 }
    for k, v in pairs(me or {}) do m[k] = v end
    return { me = m, zeds = zeds, prof = prof or axe }
end

local function zed(x, y, extra)
    local z = { x = x, y = y, speed = 0.6, seen = 1, health = 1 }
    for k, v in pairs(extra or {}) do z[k] = v end
    return z
end

-- The character -----------------------------------------------------------------------

T.case("combat speed follows the engine's formula", function()
    -- An axe (BaseSpeed 1.0), skill 0, Fitness 5: 0.8 + 0.02 x 5 = 0.9; doom roll 1.1 ->
    -- 0.99 (a swing of 1.01 s), normal 1.15 -> 1.035 (0.97 s; measured 0.95-0.97 s).
    local c = { baseSpeed = 1, axe = true, chopSpeed = 1, weaponLevel = 0, fitness = 5 }
    T.near(Rules.combatSpeed(c, D), 0.99, 1e-9, "doom")
    T.near(Rules.swingSeconds(c, N), 1 / 1.035, 1e-9, "normal swing")
    -- Exhausted (endurance moodle 2), loaded (1), unfit (Fitness 1): 0.8 - 0.14 - 0.07 +
    -- 0.02 = 0.61, x 1.1 = 0.67, held at the engine's floor of 0.8: a 1.25 s swing.
    local worn = { baseSpeed = 1, weaponLevel = 0, fitness = 1, endurance = 2, heavy = 1 }
    T.near(Rules.swingSeconds(worn, D), 1.25, 1e-9, "worn out")
    -- A master (skill 10, Fitness 10) with an Axeman's 1.25 chop speed: 0.8 x 1.25 + 0.3 +
    -- 0.2 = 1.5, x 1.1 = 1.65, held at the ceiling of 1.6.
    local master = { baseSpeed = 1, axe = true, chopSpeed = 1.25, weaponLevel = 10, fitness = 10 }
    T.near(Rules.combatSpeed(master, D), 1.6, 1e-9, "master")
end)

T.case("shove knock-downs and crawler trips follow the engine's rolls", function()
    -- Shove: 35 + 2 x Strength, less 5 per endurance and heavy-load level.
    T.near(Rules.shoveKnock({ strength = 5 }), 0.45, 1e-9, "average")
    T.near(Rules.shoveKnock({ strength = 0, endurance = 2, heavy = 2 }), 0.15, 1e-9, "weak and worn")
    -- Crawler lunge: 30 - 2 x Fitness 5 = 20 %.
    T.near(Rules.crawlerTrip({ fitness = 5 }), 0.20, 1e-9, "average")
    -- Clumsy, very underweight (+30), endurance 2 (+6), heavy load 1 (+5), Fitness 0: 81 %.
    T.near(Rules.crawlerTrip({ fitness = 0, clumsy = true, veryUnderweight = true, endurance = 2, heavy = 1 }), 0.81, 1e-9, "doomed")
    -- Graceful, obese, Fitness 10, Nimble 10: 30 - 20 - 10 - 10 - 10 < 5, held at 5 %.
    T.near(Rules.crawlerTrip({ fitness = 10, nimble = 10, graceful = true, obese = true }), 0.05, 1e-9, "nimble")
end)

-- What the survivor sees ---------------------------------------------------------------

T.case("the state reads pursuit, reeling, biting and the floor from the engine's states", function()
    local entries = {
        { x = 2, y = 0, dist = 2, speed = 1.3, lunging = true, targetsMe = true, seen = 3, health = 0.8 },
        { x = -4, y = 0, dist = 4, speed = 0.6, targetsMe = false, approach = 0 },
        { x = 0, y = 1.5, dist = 1.5, speed = 0.6, staggered = true, state = "StaggerBackState", stateFor = 0.3, targetsMe = true, seen = 1 },
        { x = 1, y = 1, dist = math.sqrt(2), speed = 0.6, biting = true, outcome = "start", stateFor = 0.2, targetsMe = true, seen = 2 },
        { x = 3, y = 3, dist = math.sqrt(18), speed = 0.6, down = true, stateFor = 1.0 },
    }
    local c = { baseSpeed = 1, axe = true, chopSpeed = 1, weaponLevel = 0, fitness = 5, strength = 5 }
    local st, refs = Brain.state({ x = 0, y = 0, endurance = 1 }, entries, axe, { character = c })
    -- Nearest first: the biter (1.41), the shoved one (1.5), the lunger (2), the idle (4), the downed (4.24).
    T.eq(refs[1], entries[4], "order")
    T.near(st.zeds[1].biteAt, 0.2, 1e-9, "bite under way")
    -- A shove stagger lasts 0.62 s in doom: 0.32 s left.
    T.near(st.zeds[2].staggerLeft, 0.32, 1e-9, "shove stagger left")
    T.eq(st.zeds[2].staggerKind, "shove", "kind")
    T.eq(st.zeds[3].noticeIn, 0, "the lunger comes at once")
    T.eq(st.zeds[4].noticeIn, 1.0, "the idle one needs a moment")
    T.eq(st.zeds[4].seen, 0, "and has not seen us")
    T.near(st.zeds[5].downLeft, 5, 1e-9, "down 6 s, 1 s gone")
    -- No learned swing yet: the character's swing time (1.01 s); Strength 5 knocks down 45 %.
    T.near(st.prof.swing, 1 / 0.99, 1e-9, "swing prior")
    T.near(st.shoveKnock, 0.45, 1e-9, "knock")
end)

-- The reflex and the verdict ----------------------------------------------------------

T.case("the reflex swings at a lone zombie at hand and shoves when another is near", function()
    -- Doom: the reflex reaches 0.85 tiles; a shove connects within 0.35-0.85 tiles when it
    -- lands, and a blow only lands beyond 0.5.
    local me = { x = 0, y = 0 }
    T.eq((Brain.reflex(me, { { x = 0.8, y = 0 } }, axe)), "swing", "alone")
    -- Inside 0.55 tiles (a blow's least reach, 0.5, and a little) a blow cannot land: shove.
    T.eq((Brain.reflex(me, { { x = 0.45, y = 0 } }, axe)), "shove", "alone, too close for a blow")
    T.eq((Brain.reflex(me, { { x = 0.5, y = 0 }, { x = 2, y = 0 } }, axe)), "shove", "another within 3 tiles")
    -- Armed, it prefers the shove only within 0.6 tiles; beyond, the blow lands and reels it longer.
    T.eq((Brain.reflex(me, { { x = 0.8, y = 0 }, { x = 2, y = 0 } }, axe)), "swing", "another near, beyond 0.6: swing")
    T.eq((Brain.reflex(me, { { x = 0.3, y = 0 }, { x = 2, y = 0 } }, axe)), "swing", "too close for a shove: swing to guard")
    T.eq((Brain.reflex(me, { { x = 0.5, y = 0 } }, axe, { onlyShove = true })), "shove", "fighting off: self-defence only")
    T.eq((Brain.reflex(me, { { x = 0.8, y = 0 } }, axe, { onlyShove = true })), "shove", "the shove reaches 0.85 when it lands")
    T.eq((Brain.reflex(me, { { x = 0.3, y = 0 } }, axe, { onlyShove = true })), nil, "a shove would miss")
    T.eq((Brain.reflex(me, { { x = 0.5, y = 0, staggered = true } }, axe)), nil, "already reeling")
    T.eq((Brain.reflex(me, { { x = 1.0, y = 0 } }, axe)), nil, "not at hand")
end)

T.case("a shove is pressed ahead of a zombie so that it lands as it comes into reach", function()
    -- Doom: the shove reaches 0.85 tiles when it lands, 0.05 s (the engine's answer) plus 0.17 s
    -- after it is pressed, and should land 0.05 inside reach. A lunging zombie (2.7 tiles/s)
    -- is met from 0.8 + 2.7 x 0.22 = 1.394 tiles, a shambler still 5 tiles out (0.6 tiles/s)
    -- from 0.8 + 0.6 x 0.22 = 0.932, one biting or reeling (standing still) from 0.8.
    T.near(Brain.shoveRange({ speed = 1.3, dist = 2 }), 0.8 + 2.7 * 0.22, 1e-9, "lunging")
    T.near(Brain.shoveRange({ speed = 0.6, dist = 5 }), 0.8 + 0.6 * 0.22, 1e-9, "walking")
    T.near(Brain.shoveRange({ speed = 1.3, dist = 0.7, biting = true }), 0.8, 1e-9, "biting")
    T.near(Brain.shoveRange({ speed = 1.3, staggerLeft = 0.4 }, nil, 1.0), 0.8, 1e-9, "reeling")
end)

T.case("leaving a fight takes three verdicts and starting one two", function()
    local m = {}
    T.eq((Brain.verdict(m, true, "3 manageable", false)), false, "first winnable verdict: settling")
    T.eq((Brain.verdict(m, true, "3 manageable", false)), true, "second: fight")
    local f = {}
    T.eq((Brain.verdict(f, false, "too many", true)), true, "first lost verdict: keep fighting")
    T.eq((Brain.verdict(f, false, "too many", true)), true, "second: still")
    T.eq((Brain.verdict(f, false, "too many", true)), false, "third: leave")
    T.eq((Brain.verdict({}, false, "several sprinters", true)), false, "several sprinters: leave now")
    T.eq((Brain.verdict({}, true, "cornered", false)), true, "cornered strikes at once")
end)

-- Choosing under doom -----------------------------------------------------------------

T.case("doom: a shambler walking in is struck as it arrives", function()
    -- Lunging at 2.7 tiles/s from 2.5 tiles; a doom blow lands 0.38 s into the swing and
    -- reaches 1.15 tiles. The ambush swings at 0.2 s (1.96 tiles off) and the blow lands with
    -- the zombie 1.15 tiles away: 0.35 x 0.85 damage, no bite.
    local _, _, best = Brain.choose(state({ zed(2.5, 0) }), { mode = "fight" })
    T.eq(best.bites, 0, "bites")
    T.truthy(best.damage > 0, "damage")
end)

T.case("doom: a zombie climbing in through a window is given room", function()
    -- Climbing in 1.0 tiles away with a second left: a jog away (moving after 0.2 s) is 1.74
    -- tiles off when its last 0.6 s begins, out of its 1.7-tile lunge.
    local _, _, best = Brain.choose(state({ zed(1.0, 0, { climbLeft = 1.0 }) }), { mode = "fight" })
    T.eq(best.lunge, false, "out of reach")
end)

T.case("doom: a zombie on the floor at our feet is finished with a floor blow", function()
    -- 0.35 x 0.85 x 5 = 1.49 kills a zombie of health 1.0.
    local plan, _, best = Brain.choose(state({ zed(0.9, 0, { downLeft = 3.0 }) }), { mode = "fight" })
    T.eq(plan[1].kind, "swing", "kind")
    T.eq(best.kills, 1, "kills")
end)

T.case("doom: bare hands stomp a zombie on the floor", function()
    local hands = { unarmed = true, range = 1.1, minRange = 0, swing = 0.83, damage = 0, hits = 1, angle = 0.5, endurance = 0.006 }
    local plan = Brain.choose(state({ zed(0.5, 0, { downLeft = 3.0 }) }, nil, hands), { mode = "fight" })
    T.eq(plan[1].kind, "stomp", "kind")
end)

T.case("doom: two fast zombies from opposite sides, and no bite", function()
    local fast = { speed = 1.3 }
    local _, _, best = Brain.choose(state({ zed(1.0, 0, fast), zed(-2.0, 0, fast) }), { mode = "fight" })
    T.eq(best.bites, 0, "bites")
end)

T.case("doom: escaping with nothing close runs the route", function()
    -- A shambler 6 tiles east, the way out 20 tiles west: running gains (2.0 - 0.05 - 0.2) x
    -- 3.7 = 6.475 tiles (doom: answered 0.05 s late, 0.2 s to get going) and nothing can
    -- reach us.
    local plan, _, best = Brain.choose(state({ zed(6, 0) }), { mode = "escape", goal = { x = -20, y = 0, speed = 3.7 } })
    T.truthy(plan[1].route, "route")
    T.near(best.progress, (2.0 - 0.05 - 0.2) * 3.7, 1e-6, "progress")
end)

T.case("a reeling zombie is hit again before it recovers (replayed from the lab)", function()
    -- From run k2 (fight-mixed-types), normal rules: health 0.77, 1.18 tiles ahead, 0.7 s left
    -- of a hit reaction; an axe doing 0.42 a blow with a learned 1.08 s swing. In game it was
    -- shoved again and again. Swinging now lands at 0.40 s (0.02 s latency), inside reach:
    -- 0.42 damage, and it reels another 2.5 s.
    local axe2 = { range = 1.2, minRange = 0.61, swing = 1.08, damage = 0.42, hits = 2, angle = 0.72, endurance = 0.01 }
    local st = state({ zed(1.18, -0.17, { speed = 0.62, seen = 2.5, staggerLeft = 0.7, health = 0.77 }) },
        { fx = 0.99, fy = -0.13 }, axe2)
    local plan, _, best = Brain.choose(st, { mode = "fight", rules = N })
    T.eq(plan[1].kind, "swing", "kind")
    T.truthy(best.damage >= 0.42 - 1e-9, "the blow lands")
    T.eq(best.bites, 0, "bites")
    -- Under doom the reach is 1.15: the same zombie is out of reach; whatever is chosen, no bite.
    local _, _, doom = Brain.choose(st, { mode = "fight" })
    T.eq(doom.bites, 0, "doom: no bite")
end)
