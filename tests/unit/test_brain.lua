local T = require "helper"
local Rules = require "ZedWatch/Rules"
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

local function zed(x, y, extra)
    local z = { x = x, y = y, speed = 0.6, seen = 1, health = 1 }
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
    -- Its soonest blow: the fastest roll, 1.2 (0.888), and the shortest delay, 0.015.
    T.near(tn.hitEarly, 0.25 / 0.888 + 0.015, 1e-9, "soonest blow")
    -- Exhausted (endurance moodle 2), loaded (1), unfit (Fitness 1): 0.8 - 0.14 - 0.07 +
    -- 0.02 = 0.61, x 1.1 = 0.671, held at the engine's floor of 0.8: the clip runs 1.25 s and
    -- commits the survivor 0.85 x 1.25 = 1.0625 s under doom.
    local worn = { baseSpeed = 1, fitness = 1, endurance = 2, heavy = 1 }
    T.near(Rules.swingSeconds(worn, D), 1.0625, 1e-9, "worn out")
    -- A light weapon (BaseSpeed 1.2), skill 10, Fitness 10: 0.96 + 0.3 + 0.2 = 1.46, x 1.1 =
    -- 1.606, held at the ceiling of 1.6.
    T.near(Rules.combatSpeed({ baseSpeed = 1.2, weaponLevel = 10, fitness = 10 }, D), 1.6, 1e-9, "master")
    -- A sledgehammer (heavy two-hander, BaseSpeed 0.9), Fitness 5: (0.72 + 0.1) x 1.1 = 0.902,
    -- then x 1.2 for a heavy two-hander = 1.0824; its 2.5 s clip runs 2.3097 s: the blow lands
    -- at 0.25 x 2.3097 + 0.04 = 0.6174 s, the survivor is free at 0.85 x 2.3097 = 1.9632 s.
    local sledge = Rules.timing({ baseSpeed = 0.9, fitness = 5, weaponType = "heavy", twoHanded = true }, D)
    T.near(sledge.hitAt, 0.25 * 2.5 / 1.0824 + 0.04, 1e-9, "sledgehammer blow")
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
    -- A shove stagger lasts D.shoveStagger in doom (the soonest 5 % measured): 0.3 s in, the
    -- rest is left.
    T.near(st.zeds[2].staggerLeft, D.shoveStagger - 0.3, 1e-9, "shove stagger left")
    T.eq(st.zeds[2].staggerKind, "shove", "kind")
    T.eq(st.zeds[3].noticeIn, 0, "the lunger comes at once")
    T.eq(st.zeds[4].noticeIn, 1.0, "the idle one needs a moment")
    T.eq(st.zeds[4].seen, 0, "and has not seen us")
    T.near(st.zeds[5].downLeft, 5, 1e-9, "down 6 s, 1 s gone")
    -- No learned swing yet: the character's timing under doom (combat speed 0.99: the 1.0 s
    -- clip commits 0.85 / 0.99 s, the blow lands 0.25 / 0.99 + 0.04 s in); Strength 5 knocks
    -- down 45 %.
    T.near(st.prof.swing, 0.85 / 0.99, 1e-9, "swing prior")
    T.near(st.prof.hitAt, 0.25 / 0.99 + 0.04, 1e-9, "blow prior")
    T.near(st.shoveKnock, 0.45, 1e-9, "knock")
end)

-- The reflex and the verdict ----------------------------------------------------------

-- A zombie coming for us (lunging, it has seen us for a second).
local function pursuer(x, y, extra)
    local z = { x = x, y = y, lunging = true, targetsMe = true, seen = 1 }
    for k, v in pairs(extra or {}) do z[k] = v end
    return z
end

T.case("the reflex swings at a lone zombie at hand and shoves when another is near", function()
    -- Doom: the reflex reaches 0.85 tiles; a shove connects within 0.35-0.85 tiles when it
    -- lands, and a blow only lands beyond 0.5. A strike commits the survivor from the press
    -- (the engine answering after 0.05 + 0.02 s) until free, and until a guard can be up
    -- toward another zombie (0.07 s more to answer, and the look turned to it: none for one in
    -- line with the target, as here): a 0.95 s swing for 1.09 s, a shove (0.85 of its 0.8333 s
    -- clip, 0.7083 s) for 0.8483 s. A lunging zombie D tiles out (2.7 tiles/s) could bite
    -- (Sim.eta) after (D - 0.72) / 2.7 + 0.5128 s: before a swing is answered within 2.278
    -- tiles, before a shove is within 1.626.
    local me = { x = 0, y = 0 }
    T.eq((Brain.reflex(me, { pursuer(0.8, 0) }, axe)), "swing", "alone")
    -- Inside 0.55 tiles (a blow's least reach, 0.5, and a little) a blow cannot land: shove,
    -- if that is clear. Another 1.6 tiles out could bite after 0.839 s, before the shove is
    -- over and answered (0.8483 s): the planner weighs it (a swing that only guards, guards
    -- longer).
    T.eq((Brain.reflex(me, { pursuer(0.45, 0) }, axe)), "shove", "alone, too close for a blow")
    T.eq(select(2, Brain.reflex(me, { pursuer(0.45, 0), pursuer(1.6, 0) }, axe)), "plan", "too close for a blow, a shove not clear")
    -- Another 2.8 tiles out bites after 1.280 s at the soonest: the swing is answered first.
    T.eq((Brain.reflex(me, { pursuer(0.58, 0), pursuer(2.8, 0) }, axe)), "swing", "another clear of the swing")
    -- 2 tiles out, after 0.984 s: within 0.6 tiles, the shove frees us sooner.
    T.eq((Brain.reflex(me, { pursuer(0.58, 0), pursuer(2, 0) }, axe)), "shove", "another within a swing, target within 0.6")
    -- Beyond 0.6, a shove only if it is clear: 2.2 tiles out bites after 1.058 s.
    T.eq((Brain.reflex(me, { pursuer(0.8, 0), pursuer(2.2, 0) }, axe)), "shove", "beyond 0.6, a clear shove")
    -- 1.6 tiles out bites after 0.839 s: neither strike is clear, the moment is the planner's.
    local kind, why = Brain.reflex(me, { pursuer(0.8, 0), pursuer(1.6, 0) }, axe)
    T.eq(kind, nil, "neither clear: no strike")
    T.eq(why, "plan", "neither clear: the planner's")
    -- One that has not noticed us yet needs a second first (Brain.state): 2 tiles out it bites
    -- after 1.0 + 0.5 (seen long enough) + 0.51 = 2.01 s, clear of the swing.
    T.eq((Brain.reflex(me, { pursuer(0.8, 0), { x = 2, y = 0 } }, axe)), "swing", "another that has not noticed us")
    -- Too close for a shove, with its bite under way: alone, the swing's guard answers it;
    -- with another 1.6 tiles out (0.836 s), committing to a swing is the planner's call.
    T.eq((Brain.reflex(me, { pursuer(0.3, 0, { biting = true, stateFor = 0.1 }) }, axe)), "swing",
        "too close for a shove, biting: swing to guard")
    T.eq(select(2, Brain.reflex(me, { pursuer(0.3, 0, { biting = true, stateFor = 0.1 }), pursuer(1.6, 0) }, axe)), "plan",
        "too close for a shove, biting, another coming: the planner's")
    T.eq((Brain.reflex(me, { { x = 0.5, y = 0 } }, axe, { onlyShove = true })), "shove", "fighting off: self-defence only")
    T.eq((Brain.reflex(me, { { x = 0.8, y = 0 } }, axe, { onlyShove = true })), "shove", "the shove reaches 0.85 when it lands")
    T.eq((Brain.reflex(me, { { x = 0.3, y = 0 } }, axe, { onlyShove = true })), nil, "a shove would miss")
    T.eq((Brain.reflex(me, { { x = 0.5, y = 0, staggered = true } }, axe)), nil, "already reeling")
    T.eq((Brain.reflex(me, { { x = 1.0, y = 0 } }, axe)), nil, "not at hand")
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

T.case("the reflex strikes a crawler on the floor that the blow would kill, before its own attack takes hold", function()
    -- Doom. An axe's floor blow reaches 1.2 - 0.05 + 0.1 = 1.25 tiles and lands, the engine
    -- answering 0.05 + 0.02 s late, floorHitAt in (Sim.timed), well inside the 0.833 s the
    -- quickest crawler's attack takes to take hold (D.crawlerReact, measured). It does, at 0.8
    -- tiles, 0.35 (the profile's damage at 1.15, the doom reach's edge) x 0.8 / 1.15 x 5 (the
    -- floor bonus) of the health, and no share of it for the standing kills' (D.damage): a
    -- crawler's head is toward the survivor. A crawler of 1.05 times that it would not kill, one
    -- of 0.95 it would, so the reflex strikes it and leaves the other to the planner (which may
    -- step away). A shove alone (combat level never) strikes none. Bare hands stomp 0.25 of one within
    -- 0.6 tiles.
    local function crawler(d, extra)
        local z = { x = d, y = 0, crawling = true, speed = 0.35, seen = 2, targetsMe = true, health = 1 }
        for k, v in pairs(extra or {}) do z[k] = v end
        return z
    end
    local me = { x = 0, y = 0, fx = 1, fy = 0 }
    local hands = { unarmed = true, range = 1.1, minRange = 0, swing = 0.83, damage = 0, hits = 1, angle = 0.5, endurance = 0.006 }
    local blow = 0.35 * (0.8 / 1.15) * 5
    T.eq((Brain.reflex(me, { crawler(0.8, { health = blow * 0.95 }) }, axe)), "swing", "a blow that kills")
    local kind, why = Brain.reflex(me, { crawler(0.8, { health = blow * 1.05 }) }, axe)
    T.eq(kind, nil, "one that does not")
    T.eq(why, "plan", "is the planner's")
    T.eq((Brain.reflex(me, { crawler(1.4, { health = 0.1 }) }, axe)), nil, "out of a floor blow's reach")
    T.eq((Brain.reflex(me, { crawler(0.8, { health = 0.1 }) }, axe, { onlyShove = true })), nil, "shoves only")
    T.eq((Brain.reflex(me, { crawler(0.5, { health = 0.2 }) }, hands)), "stomp", "bare hands stomp")
    T.eq((Brain.reflex(me, { crawler(0.5, { health = 0.3 }) }, hands)), nil, "a stomp does not kill it")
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
    -- Doom. Another lunging zombie 2 tiles out could bite after 1.28 / 2.7 + 0.5128 = 0.987 s.
    -- In line with the target the guard needs no turn: a swing (1.09 s) is not clear, a shove
    -- (0.8483 s) is. Behind the survivor, the look must come round (pi - acos 0.7) radians at
    -- the doom turnRate first, over 0.139 s for any rate under 16.9 radians a second: neither
    -- is clear, and the moment is the planner's.
    local me = { x = 0, y = 0 }
    T.eq((Brain.reflex(me, { pursuer(0.8, 0), pursuer(2, 0) }, axe)), "shove", "in line: a shove is clear")
    T.truthy(Sim.turnTime(Rules.doom, math.pi) > 0.139, "turning about takes long enough")
    local kind, why = Brain.reflex(me, { pursuer(0.8, 0), pursuer(-2, 0) }, axe)
    T.eq(kind, nil, "behind: no strike")
    T.eq(why, "plan", "behind: the planner's")
end)

T.case("a slow weapon's swing is clear less often, and plans look past it", function()
    -- A heavy weapon swinging in 2.0 s commits the survivor for 0.07 + 2.0 + 0.07 = 2.14 s
    -- against a zombie in line with its target. Another lunging zombie 3 tiles out could bite
    -- after 2.28 / 2.7 + 0.5128 = 1.357 s: clear of the axe's 1.09 s, not of the heavy swing;
    -- clear of a shove (0.8483 s), so the heavy weapon shoves.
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
    -- Doom: the shove reaches 0.85 tiles when it lands, 0.05 s (the engine's answer) plus
    -- 0.165 s (15 % into its 0.8333 s, and 0.04) after it is pressed, and should land 0.05
    -- inside reach. A lunging zombie (2.7 tiles/s) is met from 0.8 + 2.7 x 0.215 = 1.3805
    -- tiles, a shambler still 5 tiles out (0.6 tiles/s) from 0.8 + 0.6 x 0.215 = 0.929, one
    -- biting or reeling (standing still) from 0.8.
    T.near(Brain.shoveRange({ speed = 1.3, dist = 2 }), 0.8 + 2.7 * (0.05 + 0.15 * 0.6667 / 0.8 + 0.04), 1e-9, "lunging")
    T.near(Brain.shoveRange({ speed = 0.6, dist = 5 }), 0.8 + 0.6 * (0.05 + 0.15 * 0.6667 / 0.8 + 0.04), 1e-9, "walking")
    T.near(Brain.shoveRange({ speed = 1.3, dist = 0.7, biting = true }), 0.8, 1e-9, "biting")
    T.near(Brain.shoveRange({ speed = 1.3, staggerLeft = 0.4 }, nil, 1.0), 0.8, 1e-9, "reeling")
end)

T.case("a strike is timed for what the zombie is doing, not for a lunge it is not making", function()
    -- The ambush is pressed when the zombie is within the blow's reach (1.2 - 0.05 margin -
    -- 0.05 = 1.1) plus how far it closes before the soonest blow lands. The game shows each
    -- zombie lunging or not and its closing speed is measured: a lunging one comes at the
    -- 1.4 tiles/s measured (a slow lunge, as in run m9), or at the doom lunge speed, 2.7, until
    -- one is measured; one walking at us at the 0.6 measured; one finding its way round
    -- (PathFindState, not closing) not at all, so nothing is pressed ahead of it.
    local early = Sim.timed(axe, D).hitEarly
    local lunging = { x = 2, y = 0, dist = 2, speed = 0.6, lunging = true, approach = 1.4 }
    local onset = { x = 2, y = 0, dist = 2, speed = 0.6, lunging = true }
    local walking = { x = 2, y = 0, dist = 2, speed = 0.6, lunging = false, approach = 0.6 }
    local pathing = { x = 2, y = 0, dist = 2, speed = 0.6, lunging = false, approach = 0, state = "PathFindState" }
    T.near(Brain.ambushRange(axe, lunging), 1.1 + 1.4 * early, 1e-9, "lunging, measured")
    T.near(Brain.ambushRange(axe, onset), 1.1 + 2.7 * early, 1e-9, "lunging, not yet measured")
    T.near(Brain.ambushRange(axe, walking), 1.1 + 0.6 * early, 1e-9, "walking at us")
    T.near(Brain.ambushRange(axe, pathing), 1.1, 1e-9, "finding its way round")
    -- A sprinter lunging before its speed is measured comes at its own 4.1 tiles/s.
    T.near(Brain.closingSpeed({ dist = 2, speed = 4.1, lunging = true }, D), 4.1, 1e-9, "sprinter")
    -- The planner's own simulated zombies close as the Sim moves them: within lunge range at
    -- the lunge speed once they come, not before they have noticed us.
    T.near(Brain.closingSpeed({ dist = 2, speed = 0.6 }, D), 2.7, 1e-9, "simulated, within lunge range")
    T.near(Brain.closingSpeed({ dist = 2, speed = 0.6, noticeIn = 1 }, D), 0, 1e-9, "simulated, not yet noticed")
    -- Bare hands: the shove is pressed 0.8 + the same closing over 0.05 + 0.165 s.
    T.near(Brain.shoveRange(pathing, D), 0.8, 1e-9, "shove: finding its way round")
    T.near(Brain.shoveRange(onset, D), 0.8 + 2.7 * (0.05 + 0.15 * 0.6667 / 0.8 + 0.04), 1e-9, "shove: lunging")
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
    -- Lunging at 2.7 tiles/s from 2.5 tiles; doom: the blow reaches 1.15 tiles and lands at
    -- the latest 0.07 + 0.319 s after the press, at the soonest 0.271 s. The ambush swings at
    -- 0.248 s, the moment the soonest blow would find it 1.1 tiles off: the blow lands at
    -- 0.636 s with the zombie 0.78 tiles away (1.1 at the soonest, 0.519 s), inside 0.5-1.15
    -- both times: 0.35 x 0.85 damage, no bite.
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
    -- A shambler 6 tiles east, the way out 20 tiles west: running gains (2.0 - 0.07 - 0.2) x
    -- 3.7 = 6.401 tiles (doom: answered as late as 0.05 + 0.02 s, 0.2 s to get going) and
    -- nothing can reach us.
    local plan, _, best = Brain.choose(state({ zed(6, 0) }), { mode = "escape", goal = { x = -20, y = 0, speed = 3.7 } })
    T.truthy(plan[1].route, "route")
    T.near(best.progress, (2.0 - 0.07 - 0.2) * 3.7, 1e-6, "progress")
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
