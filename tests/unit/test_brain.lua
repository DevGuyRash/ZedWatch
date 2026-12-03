local T = require "helper"
local Rules = require "ZedWatch/Rules"
local Model = require "ZedWatch/Model"
local Brain = require "ZedWatch/Brain"
local Sim = require "ZedWatch/Sim"

-- Brain decides with the doom profile (Rules.lua): every uncertain quantity at its worst for
-- the survivor. Expected values worked out by hand from Rules.lua.

local D, N = Rules.doom, Rules.normal
local axe = { range = 1.2, minRange = 0.61, swing = 0.95, damage = 0.35, hits = 2, angle = 0.72, endurance = 0.01 }

local function state(zeds, me, prof)
    local m = { x = 0, y = 0, fx = 1, fy = 0, busy = 0, guard = 0, moving = false, walk = 1.9, run = 3.7, sprint = 4.6 }
    for k, v in pairs(me or {}) do m[k] = v end
    return { me = m, zeds = zeds, prof = prof or axe }
end

-- (A zombie lunges at its own pace, its animation's; these at 2.7 tiles/s, and upright: a blow's
-- distance to one is to its own place, but in the cases about leaning.)
local function zed(x, y, extra)
    local z = { x = x, y = y, speed = 0.6, seen = 1, health = 1, lunge = 2.7, lean = 0, leanMost = 0 }
    for k, v in pairs(extra or {}) do z[k] = v end
    return z
end

-- The character -----------------------------------------------------------------------

T.case("combat speed and strike timing follow the engine's formula and the weapon's animations", function()
    -- An axe (BaseSpeed 1.0) with the Axeman trait (chop speed 1.0), skill 0, Fitness 5:
    -- 0.8 + 0.02 x 5 = 0.9, doom roll 1.1 -> 0.99.
    T.near(Rules.combatSpeed({ baseSpeed = 1, axe = true, chopSpeed = 1, fitness = 5 }, D), 0.99, 1e-9, "Axeman")
    -- Without Axeman an axe swings at the chop speed 0.8: (0.64 + 0.1) x 1.15 (normal roll) =
    -- 0.851, so its 1.0 s clip (two-handed attack) runs 1.1751 s. The blow is checked 25 % in,
    -- landing 0.025 s later: 0.3188 s (measured 313-319 ms); the survivor is free again after
    -- 0.82 of the clip, 0.9636 s (measured 0.98 s).
    local axe = { baseSpeed = 1, axe = true, chopSpeed = 0.8, fitness = 5, weaponType = "2handed", twoHanded = true }
    local tn = Rules.timing(axe, N)
    T.near(tn.hitAt, 0.25 / 0.851 + 0.025, 1e-9, "axe blow")
    T.near(tn.swing, 0.82 / 0.851, 1e-9, "axe swing")
    -- Its soonest blow: the fastest roll, 1.2 (0.888), a critical swing (1.1 times as fast) and the
    -- shortest delay, 0.015.
    T.near(tn.hitEarly, 0.25 / 0.888 / 1.1 + 0.015, 1e-9, "soonest blow")
    -- In game the engine's own answer at its fastest roll (1.2) stands for all but the roll: 0.96 there is
    -- 0.88 at the slowest (1.1), whatever the rest says; within the engine's limits, a heavy two-hander's times 1.2.
    T.near(Rules.combatSpeed({ baseSpeed = 3, fitness = 10, engineSpeed = 0.96 }, D), 0.88, 1e-9, "the engine's own")
    T.near(Rules.combatSpeed({ engineSpeed = 0.82 }, D), 0.8, 1e-9, "the engine's own, at its floor")
    T.near(Rules.combatSpeed({ engineSpeed = 1.02, weaponType = "heavy", twoHanded = true }, D), 0.96, 1e-9, "heavy, at its floor")
    -- Exhausted (endurance moodle 2), loaded (1), unfit (Fitness 1): 0.8 - 0.14 - 0.07 +
    -- 0.02 = 0.61, x 1.1 = 0.671, held at the engine's floor of 0.8: the clip runs 1.25 s and
    -- commits the survivor 0.85 x 1.25 = 1.0625 s under doom.
    local worn = { baseSpeed = 1, fitness = 1, endurance = 2, heavy = 1 }
    T.near(Rules.swingSeconds(worn, D), 1.0625, 1e-9, "worn out")
    -- A light weapon (BaseSpeed 1.2), skill 10, Fitness 10: 0.96 + 0.3 + 0.2 = 1.46, x 1.1 =
    -- 1.606, held at the ceiling of 1.6.
    T.near(Rules.combatSpeed({ baseSpeed = 1.2, weaponLevel = 10, fitness = 10 }, D), 1.6, 1e-9, "master")
    -- A sledgehammer (heavy two-hander, BaseSpeed 0.9), Fitness 5: (0.72 + 0.1) x 1.1 = 0.902,
    -- then x 1.2 for a heavy two-hander = 1.0824; its 2.5 s clip runs 2.3097 s and the survivor is
    -- free at 0.85 x 2.3097 = 1.9632 s. The engine may play the overhead attack instead, whose
    -- blow lands later, 32 % into its 2.2 s clip: 0.32 x 2.2 / 1.0824 + 0.04 = 0.6904 s.
    local sledge = Rules.timing({ baseSpeed = 0.9, fitness = 5, weaponType = "heavy", twoHanded = true }, D)
    T.near(sledge.hitAt, 0.32 * 2.2 / 1.0824 + 0.04, 1e-9, "sledgehammer blow")
    -- A two-hander's floor blow is checked 35 % into its clip (a knife's and a spear's 40 %), and a
    -- knife's critical stab, 35 % into 1.6 s, lands latest and runs longest of a knife's.
    T.near(Rules.timing(axe, N).floorHitAt, 0.35 / 0.851 + 0.025, 1e-9, "axe floor blow")
    local knife = { baseSpeed = 1, fitness = 5, weaponType = "knife" }
    T.near(Rules.timing(knife, D).hitAt, 0.35 * 1.6 / 0.99 + 0.04, 1e-9, "knife, its latest")
    T.near(Rules.timing(knife, D).swing, 0.85 * 1.6 / 0.99, 1e-9, "knife, its longest")
    T.near(Rules.timing(knife, N).hitAt, 0.25 / 1.035 + 0.025, 1e-9, "knife, as most land")
    T.near(sledge.swing, 0.85 * 2.5 / 1.0824, 1e-9, "sledgehammer swing")
    -- A bag in the off hand: x 0.95 before the roll (0.9 x 0.95 x 1.1 = 0.9405).
    T.near(Rules.combatSpeed({ baseSpeed = 1, fitness = 5, bagInHand = true }, D), 0.9405, 1e-9, "bag in hand")
    -- A shove plays Bob_Shove (3200 ticks at 4800 a second: 0.6667 s, as the generated facts
    -- round it) at the fixed speed 0.8, 0.8333 s, whatever the character: checked 15 % in
    -- (0.125 s) and landing 0.04 s later; free after 0.85 of it.
    local shove = Rules.timing({ unarmed = true }, D)
    T.near(shove.shoveHitAt, 0.15 * 0.6667 / 0.8 + 0.04, 1e-9, "shove blow")
    T.near(shove.shove, 0.85 * 0.6667 / 0.8, 1e-9, "shove")
    -- A blow's damage on a zombie, the first in its hit list at reach factor 1: the mean damage
    -- roll x (0.3 + 0.1 x skill level), split for the first target (/ 0.5), x 1.5 (what a
    -- zombie takes) x 0.15 (the melee reduction): an axe (0.8-2.0) at level 0 does 1.4 x 0.3 x
    -- 0.45 = 0.189, at level 6 1.4 x 0.9 x 0.45 = 0.567. Landing at the axe's full 1.2 tiles
    -- (reach factor 2 x 1.2 / 1.2) it does twice that, at 0.1 tiles (2 x 0.1 / 1.2 under 0.3:
    -- counted as 1) as much.
    T.near(Rules.damage(0.8, 2.0, 0), 0.189, 1e-9, "level 0")
    T.near(Rules.damage(0.8, 2.0, 6), 0.567, 1e-9, "level 6")
    T.near(Rules.rangeDel(1.2, 1.2), 2, 1e-9, "at full reach")
    T.near(Rules.rangeDel(0.6, 1.2), 1, 1e-9, "at half reach")
    T.near(Rules.rangeDel(0.1, 1.2), 1, 1e-9, "close in")
end)

T.case("what lessens a blow follows the engine's own formula", function()
    -- Read off the engine's code (CombatManager.getDamage, getHitDamage,
    -- applyOneHandedDamagePenalty): an axe's blow (0.8-2.0, mean 1.4) split for the first
    -- target (/ 0.5) is 2.8, what a level-0 survivor does of it 0.3 x 1.5 x 0.15 = 0.0675 (the
    -- level's, the zombie's, the melee reduction's): 0.189 in all. Panic and stress, over
    -- their first level, take 0.1 a level off the split blow, never leaving under 0.1; being
    -- tired leaves 0.5, 0.2, 0.1 or 0.05 of it; a two-hander in one hand rolls MinDamage less
    -- and lands half; the arms' pain over ten divides it by a tenth of it, at most 30; and the
    -- roll and the traits multiply it.
    local function axe(mods) return Rules.damage(0.8, 2.0, 0, nil, mods) end
    local k = 0.3 * 1.5 * 0.15
    T.near(axe({}), 2.8 * k, 1e-9, "nothing")
    T.near(axe({ panic = 1, stress = 1 }), 2.8 * k, 1e-9, "a first level takes nothing")
    T.near(axe({ panic = 2 }), 2.6 * k, 1e-9, "panic")
    T.near(axe({ stress = 3 }), 2.5 * k, 1e-9, "stress")
    T.near(axe({ panic = 2, stress = 3 }), 2.3 * k, 1e-9, "both")
    T.near(Rules.damage(0.1, 0.1, 0, nil, { panic = 4 }), 0.1 * k, 1e-9, "no less than a tenth")
    T.near(axe({ tired = 1 }), 2.8 * k * 0.5, 1e-9, "tired")
    T.near(axe({ tired = 4 }), 2.8 * k * 0.05, 1e-9, "exhausted")
    T.near(axe({ oneHanded = true }), (1.4 - 0.8) / 0.5 * k * 0.5, 1e-9, "a two-hander in one hand")
    T.near(axe({ roll = 1.5 }), 1.5 * 2.8 * k, 1e-9, "the roll's multiplier")
    T.near(axe({ trait = 0.8 }), 0.8 * 2.8 * k, 1e-9, "the traits")
    T.near(Rules.painDivide(10), 1, 1e-9, "pain of ten divides by nothing")
    T.near(Rules.painDivide(25), 2.5, 1e-9, "pain of 25 by 2.5")
    T.near(Rules.painDivide(400), 30, 1e-9, "pain divides by 30 at most")
    T.near(axe({ pain = Rules.painDivide(25) }), 2.8 * k / 2.5, 1e-9, "arms in pain")
end)

T.case("what a blow costs in endurance follows the engine's formulas", function()
    -- An axe (3 kg, endurance modifier 1): every swing 3 x 0.18 x 0.3 x 0.04 = 0.00648, and a blow that
    -- hits for the weapon's most 3 x 0.28 x 0.3 x 0.04 = 0.01008 more. A 6 kg hammer of modifier 3
    -- costs six times as much. A two-hander in one hand adds 3 / 1.5 / 10 x 0.04 = 0.008 to each.
    T.near(Rules.swingEndurance({ weight = 3, mod = 1 }), 0.00648 + 0.01008, 1e-9, "axe")
    T.near(Rules.swingEndurance({ weight = 6, mod = 3 }), 6 * (0.00648 + 0.01008), 1e-9, "a heavy hammer")
    T.near(Rules.swingEndurance({ weight = 3, mod = 1, wrongHands = true }), 0.00648 + 0.01008 + 2 * 0.008, 1e-9, "in one hand")
    T.near(Rules.swingEndurance({ weight = 3, mod = 1, fatigue = 0.8, trait = 1.2 }), 0.00648 * 0.8 * 1.2 + 0.01008 * 0.8, 1e-9, "fit, with a trait")
end)

T.case("shove knock-downs follow the engine's roll", function()
    -- 35 + 2 x Strength, less 5 per endurance and heavy-load level.
    T.near(Rules.shoveKnock({ strength = 5 }), 0.45, 1e-9, "average")
    T.near(Rules.shoveKnock({ strength = 0, endurance = 2, heavy = 2 }), 0.15, 1e-9, "weak and worn")
end)

-- What the survivor sees ---------------------------------------------------------------

T.case("the state reads pursuit, reeling, biting and the floor from the engine's states", function()
    local entries = {
        { x = 2, y = 0, dist = 2, speed = 1.3, lunging = true, targetsMe = true, seen = 3, health = 0.8 },
        { x = -4, y = 0, dist = 4, speed = 0.6, targetsMe = false, approach = 0 },
        { x = 0, y = 1.5, dist = 1.5, speed = 0.6, staggered = true, state = "StaggerBackState", stateFor = 0.3, targetsMe = true, seen = 1 },
        { x = 1, y = 1, dist = math.sqrt(2), speed = 0.6, biting = true, outcome = "start", stateFor = 0.2, targetsMe = true, seen = 2 },
        { x = 3, y = 3, dist = math.sqrt(18), speed = 0.6, down = true, stateFor = 1.0, state = "ZombieOnGroundState" },
    }
    local c = { baseSpeed = 1, axe = true, chopSpeed = 1, weaponLevel = 0, fitness = 5, strength = 5 }
    local st, refs = Brain.state({ x = 0, y = 0, endurance = 1 }, entries, axe, { character = c })
    -- Nearest first: the biter (1.41), the shoved one (1.5), the lunger (2), the idle (4), the downed (4.24).
    T.eq(refs[1], entries[4], "order")
    T.near(st.zeds[1].biteAt, 0.2, 1e-9, "bite under way")
    -- A shove stagger lasts D.shoveStagger in doom (the soonest 5 % measured): 0.3 s in, the
    -- rest is left.
    T.near(st.zeds[2].staggerLeft, D.shoveStagger - 0.3, 1e-9, "shove stagger left")
    T.eq(st.zeds[2].staggerKind, "shove", "kind")
    T.eq(st.zeds[3].noticeIn, 0, "the lunger comes at once")
    T.eq(st.zeds[4].noticeIn, 1.0, "the idle one needs a moment")
    T.eq(st.zeds[4].seen, 0, "and has not seen us")
    -- Knocked down, it lies for D.downLie (measured) and takes D.downGetUp to get up: 1 s in, lying,
    -- the rest of the one and all of the other; getting up, only the rest of that; still falling,
    -- the rest of the fall and both.
    T.near(st.zeds[5].downLeft, math.max(0.1, D.downLie - 1.0 + D.downGetUp), 1e-9, "lying 1 s")
    T.near(Rules.downLeft("ZombieGetUpState", 1.0, D), D.downGetUp - 1.0, 1e-9, "getting up 1 s")
    T.near(Rules.downLeft("StaggerBackState", 0.5, D), D.downFall - 0.5 + D.downLie + D.downGetUp, 1e-9, "falling 0.5 s")
    -- No learned swing yet: the character's timing under doom (combat speed 0.99: the 1.0 s
    -- clip commits 0.85 / 0.99 s, the blow lands 0.25 / 0.99 + 0.04 s in); Strength 5 knocks
    -- down 45 %.
    T.near(st.prof.swing, 0.85 / 0.99, 1e-9, "swing prior")
    T.near(st.prof.hitAt, 0.25 / 0.99 + 0.04, 1e-9, "blow prior")
    T.near(st.shoveKnock, 0.45, 1e-9, "knock")
end)

-- The reflex and the verdict ----------------------------------------------------------

-- A zombie coming for us (lunging, it has seen us for a second), that lunges at 2.7 tiles/s with
-- doom's share of its animation's pace.
local function pursuer(x, y, extra)
    local z = { x = x, y = y, lunging = true, targetsMe = true, seen = 1, lunge = 2.7 / D.lungeShare, lean = 0, leanMost = 0 }
    for k, v in pairs(extra or {}) do z[k] = v end
    return z
end

T.case("the reflex swings at a lone zombie at hand and shoves when another is near", function()
    -- Doom: the reflex reaches 0.85 tiles; a shove connects within 1.05 (bare hands' 1.1 less the margin) when
    -- it lands, and a swing at one inside the axe's 0.61 MinRange would be a shove: within 0.66 (a little
    -- more) it is a shove that is weighed. A strike commits the survivor from the press (the engine answering
    -- after 0.05 + 0.02 s) until free and its melee delay over, and until a guard can be up toward another
    -- zombie (0.07 s more to answer, and the look turned to it: none for one in line with the
    -- target, as here): a 0.95 s swing, after which a shove may follow 2 thirtieths later, for 1.1567 s; a
    -- shove (0.85 of its 0.8333 s clip, 0.7083 s), after which any strike waits 8 thirtieths, for
    -- 1.115 s. A lunging zombie D tiles out (2.7 tiles/s) could bite (Sim.eta) after (D - 0.72) / 2.7 +
    -- 0.5128 s: before a swing is answered within 2.459 tiles, before a shove is within 2.346.
    local me = { x = 0, y = 0 }
    T.eq((Brain.reflex(me, { pursuer(0.8, 0) }, axe)), "swing", "alone")
    T.eq((Brain.reflex(me, { pursuer(0.45, 0) }, axe)), "shove", "alone, inside MinRange")
    -- Another 1.6 tiles out could bite after 0.839 s, before the shove is over and answered: the planner
    -- weighs it.
    T.eq(select(2, Brain.reflex(me, { pursuer(0.45, 0), pursuer(1.6, 0) }, axe)), "plan", "inside MinRange, a shove not clear")
    -- Another 2.8 tiles out bites after 1.283 s at the soonest: the swing is answered first.
    T.eq((Brain.reflex(me, { pursuer(0.7, 0), pursuer(2.8, 0) }, axe)), "swing", "another clear of the swing")
    -- 2 tiles out, after 0.987 s, neither strike is clear; with a weapon that has little MinRange a target
    -- within 0.6 tiles is shoved all the same, which frees us sooner.
    local short = {}
    for k, v in pairs(axe) do short[k] = v end
    short.minRange = 0.2
    T.eq((Brain.reflex(me, { pursuer(0.58, 0), pursuer(2, 0) }, short)), "shove", "another within a swing, target within 0.6")
    -- Beyond 0.6, a shove only if it is clear: 2.4 tiles out bites after 1.135 s.
    T.eq((Brain.reflex(me, { pursuer(0.8, 0), pursuer(2.4, 0) }, axe)), "shove", "beyond 0.6, a clear shove")
    -- 1.6 tiles out bites after 0.839 s: neither strike is clear, the moment is the planner's.
    local kind, why = Brain.reflex(me, { pursuer(0.8, 0), pursuer(1.6, 0) }, axe)
    T.eq(kind, nil, "neither clear: no strike")
    T.eq(why, "plan", "neither clear: the planner's")
    -- One that has not noticed us yet needs a second first (Brain.state): 2 tiles out it bites
    -- after 1.0 + 0.5 (seen long enough) + 0.51 = 2.01 s, clear of the swing.
    T.eq((Brain.reflex(me, { pursuer(0.8, 0), { x = 2, y = 0 } }, axe)), "swing", "another that has not noticed us")
    -- At arm's length with its bite under way: a shove, however near; with another 1.6 tiles out
    -- (0.839 s), committing to it is the planner's call.
    T.eq((Brain.reflex(me, { pursuer(0.3, 0, { biting = true, stateFor = 0.1 }) }, axe)), "shove", "biting at arm's length")
    T.eq(select(2, Brain.reflex(me, { pursuer(0.3, 0, { biting = true, stateFor = 0.1 }), pursuer(1.6, 0) }, axe)), "plan",
        "biting at arm's length, another coming: the planner's")
    T.eq((Brain.reflex(me, { { x = 0.5, y = 0 } }, axe, { onlyShove = true })), "shove", "fighting off: self-defence only")
    T.eq((Brain.reflex(me, { { x = 0.8, y = 0 } }, axe, { onlyShove = true })), "shove", "the shove reaches 1.05 when it lands")
    T.eq((Brain.reflex(me, { { x = 0.5, y = 0, staggered = true } }, axe)), nil, "already reeling")
    T.eq((Brain.reflex(me, { { x = 1.0, y = 0 } }, axe)), nil, "not at hand")
    -- While the last strike's melee delay runs, nothing is pressed; a shove sooner than a swing.
    T.eq((Brain.reflex(me, { pursuer(0.8, 0) }, axe, { strikeIn = 0.3, shoveIn = 0.3 })), nil, "not yet")
    T.eq((Brain.reflex(me, { pursuer(0.8, 0) }, axe, { strikeIn = 0.3, shoveIn = 0 })), "shove", "a shove already")
end)

T.case("a zombie just out of reach that will not come into it is closed in on", function()
    -- Doom: a blow is pressed to land within the axe's 1.2 - 0.05 tiles, 0.05 inside that, so
    -- at 1.1 tiles for a zombie that does not close in: one that has not noticed us closes at
    -- nothing (Brain.closingSpeed), and 1.4 tiles off it will never be in reach unless we close
    -- in. One coming at us from there lunges into reach by itself (pressed at 1.1 + 2.7 x the
    -- blow's soonest landing, about 1.9 tiles): no close-in, as within the old 1.2 + 0.3.
    local function engages(z)
        for _, plan in ipairs(Brain.candidates(state({ z }), { rules = D })) do
            if plan[1].kind == "engage" then return true end
        end
        return false
    end
    T.truthy(engages(zed(1.4, 0, { noticeIn = 1.0 })), "not noticed us: close in")
    T.truthy(not engages(zed(1.4, 0)), "coming: let it come")
end)

T.case("a zombie that may not come is struck where it stands, not waited for", function()
    -- A shambler standing off 1.45 tiles ahead (Combat.standsOff: it has us in sight and has
    -- come no nearer for 5 s, against (1.45 - 1.05) / 0.6 = 0.67 s). It could lunge at once or
    -- stay: waiting for it is worth nothing if it stays, so the plan must be worth something
    -- either way. Played with it staying (Sim's hold), the chosen plan lands a blow (the axe
    -- reaches 1.2 less the margin); holding in ambush for it lands none.
    local e = { id = 1, x = 1.45, y = 0, z = 0, dist = 1.45, speed = 0.6, approach = 0, targetsMe = true, seen = 5,
        stalledFor = 5, lunging = false, staggered = false, biting = false, down = false, crawling = false, climbing = false,
        state = "PathFindState", stateFor = 5, health = 1, engaged = true }
    local st = Brain.state({ x = 0, y = 0, fx = 1, fy = 0, endurance = 1 }, { e }, axe, {})
    T.eq(st.zeds[1].mayStay, true, "may stay")
    local plan = Brain.choose(st, { mode = "fight" })
    local held = Sim.play(st, plan, { control = Brain.control, hold = true })
    T.truthy(held.damage > 0, "the plan lands a blow though it stays")
    local ambush = Sim.play(st, { { kind = "ambush", target = 1, dur = 1.5 } }, { control = Brain.control, hold = true })
    T.eq(ambush.damage, 0, "an ambush lands none")
    -- The same zombie coming on is not one that may stay.
    e.stalledFor, e.approach = 0.3, 0.6
    T.eq(Brain.state({ x = 0, y = 0, fx = 1, fy = 0, endurance = 1 }, { e }, axe, {}).zeds[1].mayStay, nil, "coming")
end)

T.case("the reflex strikes a crawler on the floor that the blow would kill, before its own attack takes hold", function()
    -- Doom. An axe's floor blow reaches 1.2 - 0.05 + 0.1 = 1.25 tiles and lands, the engine
    -- answering 0.05 + 0.02 s late, floorHitAt in (Sim.timed), well inside the 0.833 s the
    -- quickest crawler's attack takes to take hold (D.crawlerReact, measured). It does, at 0.8
    -- tiles, 0.35 (the profile's damage at 1.15, the doom reach's edge) x 0.8 / 1.15 x 5 (the
    -- floor bonus) x 3 (its head, which is toward the survivor) x D.damage (the share a kill
    -- takes) of the health. A crawler of 1.05 times that it would not kill, one of 0.95 it would,
    -- so the reflex strikes it and leaves the other to the planner (which may step away). A shove
    -- alone (combat level never) strikes none. Bare hands, barefoot at Strength 5 and the least
    -- roll, stomp (0.7 + 0.2 x 5) x 0.5 x 0.3 x 1.5 x 0.15 x 2 x 0.5 / 1.1 x 3 (its head) of one 0.5
    -- tiles off.
    local function crawler(d, extra)
        local z = { x = d, y = 0, crawling = true, speed = 0.35, seen = 2, targetsMe = true, health = 1 }
        for k, v in pairs(extra or {}) do z[k] = v end
        return z
    end
    local me = { x = 0, y = 0, fx = 1, fy = 0 }
    local hands = { unarmed = true, range = 1.1, minRange = 0, swing = 0.83, damage = 0, hits = 1, angle = 0.5, endurance = 0.006 }
    local blow = 0.35 * D.damage * (0.8 / 1.15) * 5 * 3
    local stomp = 1.7 * 0.5 * 0.3 * 1.5 * 0.15 * (2 * 0.5 / 1.1) * 3
    T.eq((Brain.reflex(me, { crawler(0.8, { health = blow * 0.95 }) }, axe)), "swing", "a blow that kills")
    local kind, why = Brain.reflex(me, { crawler(0.8, { health = blow * 1.05 }) }, axe)
    T.eq(kind, nil, "one that does not")
    T.eq(why, "plan", "is the planner's")
    T.eq((Brain.reflex(me, { crawler(1.4, { health = 0.1 }) }, axe)), nil, "out of a floor blow's reach")
    T.eq((Brain.reflex(me, { crawler(0.8, { health = 0.1 }) }, axe, { onlyShove = true })), nil, "shoves only")
    T.eq((Brain.reflex(me, { crawler(0.5, { health = stomp * 0.95 }) }, hands)), "stomp", "bare hands stomp")
    T.eq((Brain.reflex(me, { crawler(0.5, { health = stomp * 1.05 }) }, hands)), nil, "a stomp does not kill it")
    T.eq((Brain.reflex(me, { crawler(0.8, { health = 0.1 }) }, hands)), nil, "out of a stomp's reach")
    -- A crawler already attacking: the reaction it causes comes D.crawlerReact after its
    -- attack began. With 0.1 s of it left (under the 0.07 + floorHitAt a blow takes to land)
    -- the blow would be cut short: the moment is the planner's. With 0.1 s into it, there is time.
    local tm = Sim.timed(axe, D)
    T.truthy(0.07 + tm.floorHitAt > 0.1 and 0.07 + tm.floorHitAt < D.crawlerReact - 0.1, "a blow takes less than the attack leaves")
    local _, after = Brain.reflex(me, { crawler(0.8, { health = 0.1, biting = true, stateFor = D.crawlerReact - 0.1, outcome = "start" }) }, axe)
    T.eq(after, "plan", "its reaction would come before the blow lands")
    T.eq((Brain.reflex(me, { crawler(0.8, { health = 0.1, biting = true, stateFor = 0.1, outcome = "start" }) }, axe)), "swing", "time to strike")
end)

T.case("the reflex strikes only a zombie the look can come round to in time", function()
    -- A blow or a shove lands only in its cone around where the survivor looks, which closes
    -- on the facing at 2.19 radians a second during a strike under doom: from straight behind
    -- it comes at most 2.19 x 0.5 = 1.1 radians round in the half second any of them takes to
    -- land, still over 2 radians off, outside the axe's cone (acos 0.72 = 0.77) and a
    -- shove's (acos 0.5 = 1.05). Turning the facing is not enough: the moment is the
    -- planner's (which turns to it first). Looking its way, the reflex swings.
    local tm = Sim.timed(axe, D)
    T.truthy(tm.hitEarly < 0.5 and tm.shoveHitAt < 0.5, "blows and shoves land within half a second")
    local away = { x = 0, y = 0, fx = 1, fy = 0, lx = 1, ly = 0 }
    local kind, why = Brain.reflex(away, { pursuer(-0.8, 0) }, axe)
    T.eq(kind, nil, "behind the look: no strike")
    T.eq(why, "plan", "behind the look: the planner's")
    local toward = { x = 0, y = 0, fx = -1, fy = 0, lx = -1, ly = 0 }
    T.eq((Brain.reflex(toward, { pursuer(-0.8, 0) }, axe)), "swing", "looking its way")
end)

T.case("the reflex answers another zombie later the farther round it is", function()
    -- Doom. Another lunging zombie 2.4 tiles out could bite after 1.68 / 2.7 + 0.5128 = 1.135 s.
    -- In line with the target the guard needs no turn: a swing (1.1567 s) is not clear, a shove
    -- (1.115 s) is. Behind the survivor, the look must come round (pi - acos 0.7) radians at
    -- the doom turnRate first, over 0.02 s for any rate under 117 radians a second: neither
    -- is clear, and the moment is the planner's.
    local me = { x = 0, y = 0 }
    T.eq((Brain.reflex(me, { pursuer(0.8, 0), pursuer(2.4, 0) }, axe)), "shove", "in line: a shove is clear")
    T.truthy(Sim.turnTime(Rules.doom, math.pi) > 0.02, "turning about takes long enough")
    local kind, why = Brain.reflex(me, { pursuer(0.8, 0), pursuer(-2.4, 0) }, axe)
    T.eq(kind, nil, "behind: no strike")
    T.eq(why, "plan", "behind: the planner's")
end)

T.case("a slow weapon's swing is clear less often, and plans look past it", function()
    -- A heavy weapon swinging in 2.0 s commits the survivor for 0.07 + 2.0 + 2 / 30 + 0.07 = 2.2067 s
    -- against a zombie in line with its target. Another lunging zombie 3 tiles out could bite
    -- after 2.28 / 2.7 + 0.5128 = 1.357 s: clear of the axe's 1.1567 s, not of the heavy swing;
    -- clear of a shove (1.115 s), so the heavy weapon shoves.
    local heavy = { range = 1.35, minRange = 0.61, swing = 2.0, damage = 0.64, hits = 3, angle = 0.8, weaponType = "heavy" }
    local me = { x = 0, y = 0 }
    T.eq((Brain.reflex(me, { pursuer(0.8, 0), pursuer(3, 0) }, axe)), "swing", "axe")
    T.eq((Brain.reflex(me, { pursuer(0.8, 0), pursuer(3, 0) }, heavy)), "shove", "heavy")
    -- Plans are played out for at least 2 s, and past a swing and the answer to what follows:
    -- 0.07 + swing + 0.2 (a think step) + 0.07 + 0.165 (a shove landing) + 0.1. The axe's
    -- 0.95 s swing needs 1.555 s, so 2 s; the heavy weapon's 2.605 s.
    T.near(Brain.state(me, {}, axe).horizon, 2.0, 1e-9, "axe horizon")
    T.near(Brain.state(me, {}, heavy).horizon, 0.07 + 2.0 + 0.2 + 0.07 + (0.15 * 0.6667 / 0.8 + 0.04) + 0.1, 1e-9, "heavy horizon")
end)

T.case("a shove is pressed ahead of a zombie so that it lands as it comes into reach", function()
    -- Doom: the shove reaches 1.05 tiles when it lands, 0.05 s (the engine's answer) plus
    -- 0.165 s (15 % into its 0.8333 s, and 0.04) after it is pressed, and should land 0.05
    -- inside reach. An upright lunging zombie (2.7 tiles/s) is met from 1.0 + 2.7 x 0.215 = 1.5805
    -- tiles, one that leans 0.4 from 0.4 farther, a shambler still 5 tiles out (0.6 tiles/s) from 1.0 + 0.6 x
    -- 0.215 = 1.129, one biting or reeling (standing still) from 1.0.
    local lead = 0.05 + 0.15 * 0.6667 / 0.8 + 0.04
    T.near(Brain.shoveRange({ speed = 1.3, lunge = 2.7, dist = 2, lean = 0 }), 1.0 + 2.7 * lead, 1e-9, "lunging")
    T.near(Brain.shoveRange({ speed = 1.3, lunge = 2.7, dist = 2, lean = 0.4 }), 1.4 + 2.7 * lead, 1e-9, "leaning")
    T.near(Brain.shoveRange({ speed = 0.6, dist = 5 }), 1.0 + 0.6 * lead, 1e-9, "walking")
    T.near(Brain.shoveRange({ speed = 1.3, dist = 0.7, biting = true }), 1.0, 1e-9, "biting")
    T.near(Brain.shoveRange({ speed = 1.3, staggerLeft = 0.4 }, nil, 1.0), 1.0, 1e-9, "reeling")
end)

T.case("a strike is timed for what the zombie is doing, not for a lunge it is not making", function()
    -- The ambush is pressed when the zombie is within the blow's reach (1.2 - 0.05 margin -
    -- 0.05 = 1.1, and as far as a lunging one leans: 0.4 here) plus how far it closes before the soonest blow lands. The game shows each
    -- zombie lunging or not and its closing speed is measured: a lunging one comes at the
    -- 1.4 tiles/s measured, or at its own lunge's speed, 2.7, until one is measured; one walking at us at the 0.6 measured; one finding its way round
    -- (PathFindState, not closing) not at all, so nothing is pressed ahead of it.
    local early = Sim.timed(axe, D).hitEarly
    local lunging = { x = 2, y = 0, dist = 2, speed = 0.6, lunging = true, approach = 1.4, lean = 0.4, leanMost = 0.35 }
    local onset = { x = 2, y = 0, dist = 2, speed = 0.6, lunge = 2.7, lunging = true, lean = 0.4 }
    local walking = { x = 2, y = 0, dist = 2, speed = 0.6, lunging = false, approach = 0.6 }
    local pathing = { x = 2, y = 0, dist = 2, speed = 0.6, lunging = false, approach = 0, state = "PathFindState" }
    T.near(Brain.ambushRange(axe, lunging), 1.5 + 1.4 * early, 1e-9, "lunging, measured")
    T.near(Brain.ambushRange(axe, onset), 1.5 + 2.7 * early, 1e-9, "lunging, not yet measured")
    T.near(Brain.ambushRange(axe, walking), 1.1 + 0.6 * early, 1e-9, "walking at us")
    T.near(Brain.ambushRange(axe, pathing), 1.1, 1e-9, "finding its way round")
    -- A sprinter lunging before its speed is measured comes at its own 4.1 tiles/s.
    T.near(Brain.closingSpeed({ dist = 2, speed = 4.1, lunge = 4.1, lunging = true }, D), 4.1, 1e-9, "sprinter")
    -- The planner's own simulated zombies close as the Sim moves them: within lunge range at
    -- the lunge speed once they come, not before they have noticed us.
    T.near(Brain.closingSpeed({ dist = 2, speed = 0.6, lunge = 2.7 }, D), 2.7, 1e-9, "simulated, within lunge range")
    T.near(Brain.closingSpeed({ dist = 2, speed = 0.6, noticeIn = 1 }, D), 0, 1e-9, "simulated, not yet noticed")
    -- Bare hands: the shove is pressed 1.0 (and the lean) + the same closing over 0.05 + 0.165 s.
    T.near(Brain.shoveRange(pathing, D), 1.0, 1e-9, "shove: finding its way round")
    T.near(Brain.shoveRange(onset, D), 1.4 + 2.7 * (0.05 + 0.15 * 0.6667 / 0.8 + 0.04), 1e-9, "shove: lunging")
    -- Struck nearer instead, where the next blow reaches it too wherever the first pushes it: as far as it leans
    -- again as the next one lands, 1.42 s into its reeling (a 0.95 s swing, its 0.4 s delay, answered 0.07 s late; the
    -- clips' least between 1.4 and 1.5 s: 0.1359 of the model's units, 1.5 tiles each), less the most a blow pushes it.
    T.near(Brain.nearRange(axe, lunging), 1.1 + 0.1359 * 1.5 - D.hitPushMost + 1.4 * early, 1e-9, "near, lunging")
    -- A swing at it would be a shove once its nearest part, 0.35 nearer as it lunges, is within the axe's 0.61.
    T.truthy(Brain.inside(axe, lunging, D, 0.95), "its head inside MinRange")
    T.truthy(not Brain.inside(axe, lunging, D, 0.97), "its head outside it")
    -- Biting, its head comes 0.0826 x 1.5 = 0.124 nearer at the most until its outcome, 0.3683 x 1.5 = 0.5525
    -- as it bites; reeling from a blow 0.0661 x 1.5 = 0.0992 at the most between 0.3 and 0.4 s into it, thrown back,
    -- 0.1994 x 1.5 = 0.2991 between 1.1 and 1.2 s.
    T.truthy(Brain.inside(axe, { biting = true, outcome = "start" }, D, 0.73), "starting a bite")
    T.truthy(not Brain.inside(axe, { biting = true, outcome = "start" }, D, 0.74), "starting a bite, farther")
    T.truthy(Brain.inside(axe, { biting = true, outcome = "success" }, D, 1.16), "biting")
    T.truthy(not Brain.inside(axe, { biting = true, outcome = "success" }, D, 1.17), "biting, farther")
    T.truthy(Brain.inside(axe, { staggered = true, stateFor = 1.15 }, D, 0.9), "reeling, leaning in again")
    T.truthy(not Brain.inside(axe, { staggered = true, stateFor = 1.15 }, D, 0.91), "reeling, leaning in again, farther")
    T.truthy(Brain.inside(axe, { staggered = true, stateFor = 0.35 }, D, 0.7), "reeling, thrown back")
    T.truthy(not Brain.inside(axe, { staggered = true, stateFor = 0.35 }, D, 0.72), "reeling, thrown back, farther")
end)

T.case("a turn carried on shows in the look until it closes on the new facing", function()
    -- Doom's turnCarry pinned at 0.4 s. Facing east (1, 0), looking 100 degrees round to the north
    -- side (its body still turning about: over the 45 degrees that goes on from), the facing jumps
    -- to the west-south-west (-0.94, -0.34), across the look: the body carries on first. 0.1 s later
    -- the look is no nearer it: 0.3 s may be left; once it is nearer, none. A facing that stays, or
    -- jumps to the same side of the look, starts no carry.
    local R = Rules.with("doom", { turnCarry = 0.4 })
    local function dir(deg) return math.cos(math.rad(deg)), math.sin(math.rad(deg)) end
    local function at(m, look, face, t)
        local lx, ly = dir(look)
        local fx, fy = dir(face)
        return Brain.carryLeft(m, lx, ly, fx, fy, t, R)
    end
    local m = {}
    T.eq(at(m, 100, 0, 0), 0, "nothing yet")
    T.near(at(m, 98, 200, 0.1), 0.4, 1e-9, "the facing jumped across the look")
    T.near(at(m, 96, 200, 0.2), 0.3, 1e-9, "no nearer it: carrying on")
    T.eq(at(m, 110, 200, 0.3), 0, "closing on it")
    local same = {}
    at(same, 100, 0, 0)
    T.eq(at(same, 98, 60, 0.1), 0, "the same side of the look")
    local near = {}
    at(near, 30, 0, 0)
    T.eq(at(near, 29, 200, 0.1), 0, "not turning about")
end)

-- Choosing under doom -----------------------------------------------------------------

T.case("doom: a shambler walking in is struck as it arrives", function()
    -- Lunging at 2.7 tiles/s from 2.5 tiles; doom: the blow reaches 1.15 tiles and lands at
    -- the latest 0.07 + 0.319 s after the press, at the soonest 0.271 s. The ambush swings at
    -- 0.248 s, the moment the soonest blow would find it 1.1 tiles off: the blow lands at
    -- 0.636 s with the zombie 0.78 tiles away (1.1 at the soonest, 0.519 s), inside 0.5-1.15
    -- both times: 0.35 x 0.85 damage, no bite.
    local _, _, best = Brain.choose(state({ zed(2.5, 0) }), { mode = "fight" })
    T.eq(best.bites, 0, "bites")
    T.truthy(best.damage > 0, "damage")
end)

T.case("in a fight close combat starts at lunge range, while escaping a tile farther out", function()
    local function pursuer(d) return { { dist = d, approach = 0.6, speed = 0.6 } } end
    T.eq(Brain.closeQuarters(pursuer(4.2)), true, "escaping, 4.2 tiles off")
    T.eq(Brain.closeQuarters(pursuer(4.2), true), false, "fighting, 4.2 tiles off")
    T.eq(Brain.closeQuarters(pursuer(3.4), true), true, "fighting, within 3.5")
end)

T.case("the step under way is a move like any other, kept unless another does better", function()
    -- Nothing near decides anything: with no step under way the survivor holds; stepping already, the rest of the step
    -- (0.3 s at 1.9 tiles/s costs 0.57, less than STEP_KEEP) is kept. And a run is on offer, 1.5 s at a jog.
    local far = { zed(4, 0, { noticeIn = 10 }) }
    local a = Brain.choose(state(far), { mode = "fight", allow = function() return false end })[1]
    T.eq(a.kind, "wait", "holding")
    local going = state(far, { moving = true, vx = -1.9, vy = 0 })
    a = Brain.choose(going, { mode = "fight", allow = function() return false end, step = { x = -0.57, y = 0, speed = 1.9, left = 0.3 } })[1]
    T.truthy(a.kind == "move" and a.step, "the rest of the step")
    local runs = 0
    for _, plan in ipairs(Brain.candidates(state(far), {})) do
        if plan[1].kind == "move" and (plan[1].dur or 0) > 1 then runs = runs + 1 end
    end
    T.eq(runs, Brain.RUN_DIRECTIONS, "runs")
end)

T.case("doom: a zombie lunging in through a window is given room", function()
    -- Just come over 1.0 tiles away, its hand is checked 1.8147 s later at the soonest, 1.4389 tiles nearer and
    -- 0.7138 (0.4758 x 1.5) ahead of it, within a tile: a jog away (answered by 0.07 s, turned round and under way
    -- within 0.55 s more, pinned above any measured) is (1.8147 - 0.62) x 3.7 = 4.4 tiles farther by then, out of
    -- reach (1.0 + 4.4 - 1.44 > 1.72).
    T.truthy(D.moveTurn <= 0.55, "under way by then")
    local lunge = Rules.climbing({ kind = "window", outcome = "lunge", started = true }, 0, D)
    local _, _, best = Brain.choose(state({ zed(1.0, 0, { climbs = lunge }) }), { mode = "fight" })
    T.eq(best.lunge, false, "out of reach")
end)

T.case("doom: a climber lying on the floor is struck there", function()
    -- A second after coming over a fence it lies on the floor, for another 1.6 s or more.
    local lies = Rules.climbing({ kind = "fence", outcome = "success", started = true }, 1.0, D)
    local plan, _, best = Brain.choose(state({ zed(0.9, 0, { climbs = lies }) }), { mode = "fight" })
    T.truthy(plan[1].kind == "swing" or plan[1].kind == "engage", "struck, or closed in on for its head: " .. plan[1].kind)
    T.eq(best.kills, 1, "kills")
end)

T.case("what the game shows of a climber on the floor goes before its clips", function()
    -- 0.5 s after coming over a fence it lies there by its clips from 0.404 s on, but doom counts on it only from
    -- the latest the traces have shown: unless it does already. Standing where it should lie, it is not counted on to.
    local function climbs(prone, t)
        return Brain.climbs({ climbing = true, climb = { kind = "fence", outcome = "success", started = true }, prone = prone }, D, t)
    end
    T.truthy(climbs(nil, 0.5).flop > 0, "not yet, at the latest")
    T.truthy(climbs(true, 0.5).flop <= 0, "it does already")
    local late = climbs(false, 1.5)
    T.truthy(late.up <= 0, "it stands")
    T.eq(Brain.climbs({ climbing = false }, D, 1.0), nil, "not climbing")
end)

T.case("doom: a zombie on the floor at our feet is finished with a floor blow", function()
    -- 0.35 x 0.85 x 5 = 1.49 kills a zombie of health 1.0.
    local plan, _, best = Brain.choose(state({ zed(0.9, 0, { downLeft = 3.0 }) }), { mode = "fight" })
    T.eq(plan[1].kind, "swing", "kind")
    T.eq(best.kills, 1, "kills")
end)

T.case("doom: bare hands go on to a downed zombie's head, which takes three times as much", function()
    -- Knocked down by us its feet are toward us: a stomp's line (0.3) meets its spine (0.077 past its
    -- own place, within 0.28) from 0.503, less doom's margin 0.453 tiles, and its head (0.466 past it) from
    -- 0.114, less the margin 0.064; a bat's (0.5 long, and 0.5) its head from 0.764. With three seconds before it
    -- is up, the 0.3 tiles from where a stomp meets the body to where it meets the head are walked for three
    -- times the damage.
    local hands = { unarmed = true, range = 1.1, minRange = 0, swing = 0.83, damage = 0, hits = 1, angle = 0.5, endurance = 0.006 }
    local down = zed(0.4, 0, { downLeft = 3.0 })
    T.near(Sim.floorReachOf(hands, D, down, 1, 0), 0.3 + 0.28 - 0.0516 * 1.5 - 0.05, 1e-6, "the body")
    T.near(Sim.headReachOf(hands, D, down, 1, 0), 0.3 + 0.28 - 0.3107 * 1.5 - 0.05, 1e-6, "the head")
    T.near(Sim.headReachOf({ range = 1.25, length = 0.5 }, D, down, 1, 0), 1.0 + 0.28 - 0.3107 * 1.5 - 0.05, 1e-6, "a bat's")
    -- From the side the head is 0.466 off the line, over its 0.28: not from there.
    T.eq(Sim.headReachOf(hands, D, zed(0, 0.4, { downLeft = 3.0, pose = "back", hx = 1, hy = 0 }), 0, 1), nil, "from the side")
    local a = Brain.choose(state({ down }, nil, hands), { mode = "fight" })[1]
    T.eq(a.kind, "engage", "near: go on")
    T.eq(a.head, true, "... to its head")
    T.eq(Brain.choose(state({ zed(0.55, 0, { downLeft = 3.0 }) }, nil, hands), { mode = "fight" })[1].kind, "engage", "farther")
end)

T.case("doom: two fast zombies from opposite sides, and no bite", function()
    -- One 2 tiles ahead and one 5 behind, both lunging at 2.7 tiles/s once within 3.5: the first is struck as it
    -- comes into reach, or shoved off, before its bite lands (it starts one by 0.5 s at the soonest, landing
    -- at 1.0), and the second, 1.3 tiles/s until then, cannot land one within the two seconds played (1.5 / 1.3 + 2.78 / 2.7 +
    -- 0.51 = 2.7 s).
    local fast = { speed = 1.3 }
    local _, _, best = Brain.choose(state({ zed(2.0, 0, fast), zed(-5.0, 0, fast) }), { mode = "fight" })
    T.eq(best.bites, 0, "bites")
end)

T.case("doom: escaping with nothing close runs the route", function()
    -- A shambler 6 tiles east, where we look, the way out 20 tiles west: running gains 3.7 tiles/s but for the
    -- 0.05 + 0.02 s it may be answered late and what turning round to go takes, in 2.0 s, and nothing
    -- can reach us.
    local plan, _, best = Brain.choose(state({ zed(6, 0) }), { mode = "escape", goal = { x = -20, y = 0, speed = 3.7 } })
    T.truthy(plan[1].route, "route")
    T.near(best.progress, (2.0 - 0.07 - D.moveTurn) * 3.7, 1e-6, "progress")
end)

T.case("a reeling zombie is hit again before it recovers (replayed from the lab)", function()
    -- From run k2 (fight-mixed-types), normal rules: health 0.77, 1.18 tiles ahead, 0.7 s left
    -- of a hit reaction; an axe doing 0.42 a blow with a learned 1.08 s swing. In game it was
    -- shoved again and again. Swinging now lands at 0.40 s (0.04 s latency, then a quarter of
    -- the clip its 1.08 s swing implies), inside reach: 0.42 damage, and it reels again (normal: the median measured reaction).
    -- Reeling, it closes at nothing, so 1.19 tiles off it is just beyond where a blow is
    -- pressed (1.2 - 0.05): stepping the 0.04 tiles in first (done by about 0.15 s) lands the
    -- blow by about 0.55 s, still inside the 0.7 s it has left. Either strike will do; a shove
    -- will not.
    local axe2 = { range = 1.2, minRange = 0.61, swing = 1.08, damage = 0.42, hits = 2, angle = 0.72, endurance = 0.01 }
    local st = state({ zed(1.18, -0.17, { speed = 0.62, seen = 2.5, staggerLeft = 0.7, health = 0.77 }) },
        { fx = 0.99, fy = -0.13 }, axe2)
    local plan, _, best = Brain.choose(st, { mode = "fight", rules = N })
    T.truthy(plan[1].kind == "swing" or plan[1].kind == "engage", "a strike (" .. plan[1].kind .. ")")
    T.truthy(best.damage >= 0.42 - 1e-9, "the blow lands")
    T.eq(best.bites, 0, "bites")
    -- Under doom the reach is 1.15: the same zombie is out of reach; whatever is chosen, no bite.
    local _, _, doom = Brain.choose(st, { mode = "fight" })
    T.eq(doom.bites, 0, "doom: no bite")
end)

T.case("a bumped zombie is out for as long as its clip says", function()
    -- 0.5 s into the engine's BumpedState, of the 2.0 s at the least (pinned) it lasts.
    local R = Rules.with("doom", { bumpStagger = 2.0 })
    local st = Brain.state({ x = 0, y = 0, fx = 1, fy = 0 }, { { x = 1, y = 0, dist = 1, speed = 0.6, staggered = true, state = "BumpedState",
        stateFor = 0.5, targetsMe = true, seen = 2, health = 1 } }, axe, { rules = R })
    T.eq(st.zeds[1].staggerKind, "bump", "bumped")
    T.near(st.zeds[1].staggerLeft, 1.5, 1e-9, "the rest of it")
end)

T.case("a zombie near may be run into, by a survivor that may run", function()
    local function charges(me, z)
        local n, at = 0, nil
        for _, plan in ipairs(Brain.candidates(state({ z }, me), { rules = D })) do
            if plan[1].charge then n, at = n + 1, plan[1] end
        end
        return n, at
    end
    -- One 1.5 tiles off: through it, to a tile past it, at a run.
    local n, at = charges(nil, zed(1.5, 0))
    T.eq(n, 1, "near")
    T.near(at.x, 2.5, 1e-9, "past it")
    T.eq(at.speed, 3.7, "at a run")
    T.eq(charges(nil, zed(2.5, 0)), 0, "too far off")
    T.eq(charges(nil, zed(1.5, 0, { staggerLeft = 1 })), 0, "reeling already")
    T.eq(charges({ run = 1.9, sprint = 1.9 }, zed(1.5, 0)), 0, "not allowed to run")
end)

T.case("a fall costs a plan, a bump does not", function()
    local W = Brain.WEIGHTS.fight
    local function out(falls, bumps)
        return { bites = 0, falls = falls, bumps = bumps, crowd = 0, killValue = 0, value = 0, stun = 0, knock = 0, danger = 0, progress = 0, effort = 0, moved = 0 }
    end
    T.eq(Brain.score(out(0, 2), W), 0, "bumps")
    T.eq(Brain.score(out(1, 1), W), -W.fall, "a fall")
end)

local function routePlan(st, goal, rules)
    for _, plan in ipairs(Brain.candidates(st, {goal=goal, rules=rules})) do
        if plan[1].route then return plan end
    end
end

T.case("a short escape stops at Motor's arrival radius", function()
    local goal = { x = 1, y = 0, speed = 3.7 }
    local st = state({})
    local route = routePlan(st, goal, D)
    T.truthy(route, "plays the supplied route")
    local out = Sim.play(st, route, {rules=D, horizon=2, goal=goal})
    -- From x = 0 towards x = 1, Motor stops within 0.7 tiles of the goal.
    T.near(route[1].x, .3, 1e-9, "last destination in the forecast")
    T.near(out.progress, .3, 1e-9, "there is no progress beyond the actual stop")
end)

T.case("a pursuer can bite after the short escape stops", function()
    local rules = Rules.with("doom", {latency=0, jitter=0, moveStart=.2})
    local st = state({zed(-1.1, 0, {speed=1.3, lunge=1.3})}, nil, {unarmed=true})
    local goal = {x=1, y=0, speed=3.7}
    local route = routePlan(st, goal, rules)
    T.truthy(route, "the proposed route is played")
    local result = Sim.play(st, route, {rules=rules, horizon=2, stopOnBite=true})
    -- The route stops at x=.3. The pursuer is at most 1.4 tiles away
    -- at 1.3 tiles/s, with a bite reach of 0.72 tiles and a subsecond bite.
    T.eq(result.bites, 1, "the zombie reaches and bites the stationary survivor")
end)

T.case("a known intermediate waypoint is played up to its turn", function()
    local waypoint = { x = 3, y = 0, speed = 4.6, continues = true }
    local route = routePlan(state({zed(-5, 0)}), waypoint, D)
    T.truthy(route, "the planned straight part is available")
    T.near(route[1].x, 3, 1e-9, "a waypoint is neither a terminal stop nor a licence to run straight on")
end)

T.case("close combat reports the outcome of the escape route it keeps", function()
    local rules = Rules.with("doom", { latency = 0, jitter = 0, moveStart = 0.2 })
    local v = { me = { x = 0, y = 0, fx = 0, fy = 1, endurance = 1 }, summary = { all = {} }, prof = axe,
        rules = rules, walk = 1.9, run = 3.7, sprint = 4.6 }
    local act, _, _, out = Brain.close(v, "survive", { x = 0, y = 20, speed = 1.9 })
    -- An unobstructed walk north starts 0.2 s into the two-second forecast.
    T.truthy(act.route, "route kept")
    T.near(out.progress, (2 - 0.2) * 1.9, 1e-6, "forecast northward progress")
    T.eq(out.bites, 0, "bites")
end)

T.case("the route preference cannot pick a predicted bite over a safe move", function()
    local st = state({ { x = 1, y = 0.1, speed = 0.6, lunge = 2.7, health = 1 },
        { x = -3, y = 0, speed = 0.6, lunge = 2.7, health = 1 } })
    local goal = { x = 20, y = 0, speed = 4.6 }
    -- Sprinting east into the first zombie causes a fall. The one behind can bite before the survivor gets up.
    local route = Sim.play(st, { { kind = "move", x = goal.x, y = goal.y, speed = goal.speed, route = true } },
        { rules = D, horizon = 2, goal = goal, control = Brain.control, stopOnBite = true })
    T.eq(route.falls, 1, "sprint collision")
    T.eq(route.bites, 1, "bitten during the fall")
    -- Give the bite a small score cost to exercise the safety check within the route preference margin.
    local weights = { bite = 1, lunge = 0, drag = 0, kill = 0, damage = 0, stun = 0, danger = 0, progress = 0, effort = 0 }
    local plan, score, out, routeScore = Brain.choose(st,
        { mode = "escape", rules = D, goal = goal, weights = weights, horizon = 2, preferRoute = true })
    T.truthy(routeScore >= score - Brain.ROUTE_SLACK, "within the route preference margin")
    T.truthy(not plan[1].route, "takes the safe move")
    T.eq(out.bites, 0, "safe move leaves the survivor unbitten")
end)

T.case("a run past a reeling sprinter still bumps it in the combat forecast", function()
    -- IsoZombie.isSolidForSeparate keeps speedType 1 solid during ZombieHitReactionState.
    -- At 3.7 tiles/s the survivor is 0.26 tiles from the zombie after 0.2 s, inside their combined 0.54 tiles.
    local rules = Rules.with("normal", { latency = 0, jitter = 0 })
    local me = { x = 0, y = 0, fx = 1, fy = 0, endurance = 1 }
    local function bumps(class)
        local z = T.zed(1, 1, 0, class, { staggered = true, state = "ZombieHitReactionState" })
        local st = Brain.state(me, { z }, axe, { rules = rules, moving = true, vx = 3.7, vy = 0, run = 3.7 })
        return Sim.play(st, { { kind = "move", x = 6, y = 0, speed = 3.7 } }, { rules = rules, horizon = 0.3 }).bumps
    end
    T.eq(bumps(Model.SPRINTER), 1, "reeling sprinter")
    T.eq(bumps(Model.FAST), 0, "reeling fast shambler")
end)

T.case("an issued Motor command supplies its arrival radius and wall stop to Brain", function()
    local Fight = require "ZedWatch/Fight"
    local timestamp = getTimestampMs
    getTimestampMs = function() return 1000 end
    local destination = {x=1, y=0, z=0}
    -- (As Tactics builds them: the plan's route in routeGoal, and go()'s own fresh copy of it as the goal Motor was given.)
    local ctl = {model=Model.new(), goal={x=1, y=0, z=0}, routeGoal=destination, routeGoalT=1, routeGait="run",
        snap={me={x=0, y=0}}, motor={goal={x=1, y=0}, arrive=.5, mode="steer", status="working"}}
    local precise = Fight.routeGoal(ctl)

    -- Motor's actual command stops on the near side of the wall. The route continues
    -- across it, where this movement command cannot take the survivor.
    destination.x = 4
    destination.way = {n=3, x={1, 2, 4}, y={0, 0, 0}, at={1, 3, 5}, wall={k=2, x=1, y=0}}
    ctl.goal = {x=4, y=0, z=0, way=destination.way}
    ctl.motor.mode, ctl.motor.arrive = "path", .35
    ctl.snap.me.x = .5
    local atWall = Fight.routeGoal(ctl)
    getTimestampMs = timestamp

    T.near(routePlan(state({}), precise, D)[1].x, .5, 1e-9, "a 0.5-tile arrival radius leaves 0.5 tiles to travel")
    T.eq(atWall.x, 1, "the command ends at the foot of the wall")
    T.near(routePlan(state({}, {x=.5}), atWall, D)[1].x, .65, 1e-9, "a half-tile approach stops 0.35 tiles short")
end)
