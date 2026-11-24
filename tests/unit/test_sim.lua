local T = require "helper"
local Rules = require "ZedWatch/Rules"
local Sim = require "ZedWatch/Sim"
local Brain = require "ZedWatch/Brain"

-- The world's mechanics, each worked out by hand from the rules in Rules.lua. Most cases use
-- the normal profile (the measured medians): a bite starts within 0.72 tiles once the zombie
-- has watched its target 0.5 s, is decided at the end of its 0.3333 s start clip played at
-- 1.04 (0.3205 s) and lands a fifth into the 1.0 s success clip at 1.04, 0.5128 s after its
-- start (GameFacts.bites, from the game's zombie attack animations), and misses a survivor
-- more than 1.0 tiles off by then; a bite from the front of where we look does nothing during
-- our swing or shove (the look turns after the facing); pursuers within 3.5
-- tiles lunge at 2.5 tiles/s; a swing's blow is checked a quarter of the way into its
-- animation clip (GameFacts) and lands 0.025 s later: for the axe below, whose 0.95 s swing
-- is 0.82 of its clip, 0.316 s after the engine starts it, and at the soonest (the engine's
-- fastest roll) 0.294 s.

local N, D = Rules.normal, Rules.doom

-- The axe (Base.Axe script: MaxRange 1.2, MinRange 0.61, MinAngle 0.72, MaxHitcount 2;
-- a swing measured at 0.95 s; about 0.35 damage a hit against health 1.0).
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

-- Played with Brain's reflex and think steps (as the controller acts), under `rules`.
local function play(st, plan, rules, extra)
    local opts = { rules = rules or N, control = Brain.control }
    for k, v in pairs(extra or {}) do opts[k] = v end
    return Sim.play(st, plan, opts)
end

-- A bite lands (0.3333 + 0.2 x 1.0) / 1.04 s after it starts, and is over after
-- (0.3333 + 1.0) / 1.04 = 1.2820 s.
local LAND = (0.3333 + 0.2 * 1.0) / 1.04

T.case("a zombie in reach bites 0.51 s after it starts, and again after it recovers", function()
    -- At 0.7 tiles the bite starts at once and lands at 0.5128 s; the zombie is busy until
    -- 1.282 s, starts again by 1.3 s and lands by 1.8128 s, inside two seconds. (No reflex.)
    local out = Sim.play(state({ zed(0.7, 0) }), { { kind = "wait", dur = 2.0 } }, { rules = N })
    T.near(out.firstBite, LAND, 1e-6, "first bite")
    T.eq(out.bites, 2, "bites")
end)

T.case("a bite from the front does nothing while we swing", function()
    -- At 0.35 tiles the zombie is inside a swing's 0.4-tile minimum reach (normal): the blow
    -- misses, but the swing guards the front until 0.95 s, so the bite landing at 0.5128 s
    -- does nothing. The reflex swings again at 1.0 s and guards the next bite (started at
    -- 1.3 s, landing at 1.8128 s) the same way.
    local out = play(state({ zed(0.35, 0) }), { { kind = "swing", target = 1 } })
    T.eq(out.bites, 0, "bites")
    T.eq(out.damage, 0, "the blows missed")
end)

T.case("the guard covers only the front", function()
    -- Swinging at a zombie ahead: one 0.9 tiles behind lunges to 0.65 tiles in 0.1 s, starts
    -- a bite then and lands it at 0.6128 s, behind our back.
    local out = play(state({ zed(1.0, 0), zed(-0.9, 0) }), { { kind = "swing", target = 1 } })
    T.truthy(out.bites >= 1, "bitten from behind")
    T.near(out.firstBite, 0.1 + LAND, 1e-6, "when")
end)

T.case("a swing turned on a biter behind stops it with its blow", function()
    -- A zombie 0.7 tiles behind starts a bite at once (landing at 0.5128 s). The reflex turns
    -- and swings at it: the blow follows the facing at once and lands at 0.04 + 0.316 s, over
    -- 0.08 s before the bite, and stops it; the look would cover it only after turning
    -- (pi - acos 0.7) / turnRate, about 0.7 s, too late to guard.
    local out = play(state({ zed(-0.7, 0) }), { { kind = "wait", dur = 2.0 } })
    T.eq(out.bites, 0, "bites")
    T.truthy(out.damage > 0, "the blow landed")
end)

T.case("a turned strike guards a bite only once the look has come round", function()
    -- The look closes on a new facing at 3.4 radians a second (pinned here), and the guard
    -- covers a zombie once it is within acos(0.7) = 0.7954 radians of it. A swing at a zombie
    -- 0.38 tiles behind (inside the blow's 0.4-tile least reach: it misses) starts at 0.04 s
    -- (answered at the latest) and covers it only from 0.04 + (pi - 0.7954) / 3.4 = 0.730 s,
    -- after the bite lands at 0.5128 s: bitten. One 60 degrees off is covered from 0.04 +
    -- (1.0472 - 0.7954) / 3.4 = 0.114 s and until the swing ends at 0.99 s, past the bite
    -- landing and its 0.08 s of lateness: guarded. (No reflex.)
    local R = Rules.with("normal", { turnRate = 3.4, biteLate = 0.08 })
    local behind = Sim.play(state({ zed(-0.38, 0) }), { { kind = "swing", target = 1 } }, { rules = R, horizon = 0.9 })
    T.eq(behind.bites, 1, "bitten from behind while the look turns")
    T.near(behind.firstBite, LAND, 1e-6, "when")
    local a = math.rad(60)
    local aside = Sim.play(state({ zed(0.38 * math.cos(a), 0.38 * math.sin(a)) }), { { kind = "swing", target = 1 } },
        { rules = R, horizon = 0.9 })
    T.eq(aside.bites, 0, "guarded 60 degrees off")
    -- The same 60 degrees off with a shove: it guards as a swing does.
    local shoved = Sim.play(state({ zed(0.3 * math.cos(a), 0.3 * math.sin(a)) }), { { kind = "shove", target = 1 } },
        { rules = R, horizon = 0.9 })
    T.eq(shoved.bites, 0, "a shove guards too")
end)

T.case("a survivor already running outruns a zombie at its heels", function()
    -- Running at 3.7 tiles/s from a shambler 0.7 tiles behind: after the first 0.1 s we are
    -- 1.07 tiles off before it can start a bite, and its 2.5 tiles/s lunge never closes in.
    local out = play(state({ zed(-0.7, 0) }, { moving = true }), { { kind = "move", x = 20, y = 0, speed = 3.7 } })
    T.eq(out.bites, 0, "bites")
end)

T.case("the look turns at the pace of what the survivor does, and not at all in a floor strike", function()
    -- Paces pinned: 3.4 radians a second during a strike, 4.7 standing idle. Facing about to a
    -- zombie behind (pi radians round) and holding, idle, the look is 1.0266 radians off the
    -- facing at 0.45 s (pi - 4.7 x 0.45), outside the guard's 0.7954, and 0.5566 at 0.55 s,
    -- inside. A swing turned on a zombie behind, standing, turns it at 3.4: 0.0816 radians off
    -- at 0.9 s. One turned on a crawler behind is aimed at the floor: the body does not turn
    -- until it is over at 1.0 s, so the look is still pi off at 0.9 s, and then turns at the
    -- idle pace: pi - 4.7 x 0.2 = 2.2016 radians off at 1.2 s (no wait to come to stand).
    local R = Rules.with("normal", { turnRate = 3.4, turnIdleRate = 4.7, idleWait = 0, idleWaitAbout = 0 })
    local prof = { range = 1.2, minRange = 0.61, swing = 0.95, hitAt = 0.3, hitEarly = 0.29, floorSwing = 1.0, floorHitAt = 0.3,
        shove = 0.7, shoveHitAt = 0.15, damage = 0.35, hits = 1, angle = 0.72 }
    local function off(w, t)
        local lx, ly = Sim.lookAt(w, t)
        local c = lx * w.me.fx + ly * w.me.fy
        return math.acos(math.max(-1, math.min(1, c)))
    end
    local held = Sim.world(state({ zed(-5, 0) }, nil, prof), R, { latency = 0 })
    Sim.act(held, { kind = "wait", dur = 2 })
    T.near(off(held, 0.45), math.pi - 4.7 * 0.45, 1e-6, "idle, outside the cone")
    T.near(off(held, 0.55), math.pi - 4.7 * 0.55, 1e-6, "idle, inside it")
    T.truthy(off(held, 0.45) > math.acos(0.7) and off(held, 0.55) < math.acos(0.7), "the cone comes round in between")
    local swung = Sim.world(state({ zed(-0.5, 0) }, nil, prof), R, { latency = 0 })
    Sim.act(swung, { kind = "swing", target = 1 })
    T.near(off(swung, 0.9), math.pi - 3.4 * 0.9, 1e-6, "a standing strike's pace")
    local floored = Sim.world(state({ zed(-0.5, 0, { crawling = true }) }, nil, prof), R, { latency = 0 })
    Sim.act(floored, { kind = "swing", target = 1 })
    T.near(off(floored, 0.9), math.pi, 1e-6, "frozen in a floor strike")
    T.near(off(floored, 1.2), math.pi - 4.7 * 0.2, 1e-6, "then the idle pace")
    -- A body just come to stand waits before it turns: pinned at 0.1 s, or 0.25 s when it must
    -- turn about (over 110 degrees off). The floor strike behind over at 1.0 s, the look is still
    -- pi off at 1.2 s and pi - 4.7 x 0.15 = 2.4366 radians at 1.4. One on a crawler 60 degrees
    -- off (1.0472 radians) waits 0.1 s: 1.0472 - 4.7 x 0.1 = 0.5772 radians off at 1.2 s.
    local W = Rules.with("normal", { turnRate = 3.4, turnIdleRate = 4.7, idleWait = 0.1, idleWaitAbout = 0.25 })
    local waiting = Sim.world(state({ zed(-0.5, 0, { crawling = true }) }, nil, prof), W, { latency = 0 })
    Sim.act(waiting, { kind = "swing", target = 1 })
    T.near(off(waiting, 1.2), math.pi, 1e-6, "waiting to turn about")
    T.near(off(waiting, 1.4), math.pi - 4.7 * 0.15, 1e-6, "then turning at the idle pace")
    local a = math.rad(60)
    local aside = Sim.world(state({ zed(0.5 * math.cos(a), 0.5 * math.sin(a), { crawling = true }) }, nil, prof), W, { latency = 0 })
    Sim.act(aside, { kind = "swing", target = 1 })
    T.near(off(aside, 1.05), a, 1e-6, "waiting a shorter while")
    T.near(off(aside, 1.2), a - 4.7 * 0.1, 1e-6, "then turning")
end)

T.case("a blow finds a zombie where it stops to bite, not where it would have come on to", function()
    -- Doom paces pinned: a lunge at 2.7 tiles/s, a blow's least reach 0.5. A zombie 0.97 tiles
    -- off comes 0.27 in the first step, to 0.70 at 0.1 s: in reach of a bite (0.72), it starts
    -- one at the next step's start and comes no nearer. A swing pressed at once (no latency)
    -- lands at 0.19 s, resolved as that step starts, before the zombie starts its bite: it is
    -- at 0.70, inside the blow's reach (not at 0.70 - 2.7 x 0.09 = 0.457, inside the least
    -- reach), so the blow lands, and 0.42 s before the bite would (0.1 + 0.5128 s), stops it.
    local R = Rules.with("doom", { lungeSpeed = 2.7, swingMinReach = 0.5, rangeMargin = 0.05, timing = 0.1 })
    local prof = { range = 1.2, minRange = 0.61, swing = 0.95, hitAt = 0.19, hitEarly = 0.19, floorSwing = 1.0, floorHitAt = 0.3,
        shove = 0.7, shoveHitAt = 0.15, damage = 0.35, hits = 1, angle = 0.72 }
    local out = Sim.play(state({ zed(0.97, 0, { speed = 1.3 }) }, nil, prof), { { kind = "swing", target = 1 } },
        { rules = R, latency = 0, horizon = 1.0 })
    T.near(out.damage, 0.35 * R.damage, 1e-6, "the blow landed")
    T.eq(out.bites, 0, "and stopped the bite")
end)

T.case("a zombie reels from the blow's moment, not from the step it falls in", function()
    -- Reeling pinned at 1.0 s. A blow landing 0.09 s into the step from 0.1 s leaves the zombie
    -- reeling until 1.19 s: after eleven steps (at 1.1 s) it still has 0.09 s to go.
    local R = Rules.with("normal", { hitReaction = 1.0 })
    local prof = { range = 1.2, minRange = 0.61, swing = 0.95, hitAt = 0.19, hitEarly = 0.19, floorSwing = 1.0, floorHitAt = 0.3,
        shove = 0.7, shoveHitAt = 0.15, damage = 0.1, hits = 1, angle = 0.72 }
    local w = Sim.world(state({ zed(0.8, 0, { health = 5 }) }, nil, prof), R, { latency = 0 })
    Sim.act(w, { kind = "swing", target = 1 })
    for _ = 1, 11 do Sim.step(w) end
    T.near(w.t, 1.1, 1e-9, "at 1.1 s")
    T.near(w.zs[1].stagger, 0.09, 1e-6, "still reeling")
end)

T.case("planning counts a blow timed for an arrival only if it lands at the slow end too", function()
    -- Normal: a zombie 1.5 tiles off coming on at the lunge's 2.5 tiles/s is in the axe's
    -- reach (1.2) when the blow lands (0.04 + 0.316 s: 1.5 - 2.5 x 0.356 = 0.61) and when it
    -- lands soonest (0.294 s: 0.765). Measured coming on at 1.0 tiles/s at the slow end, it
    -- would be 1.5 - 1.0 x 0.356 = 1.144 off: still in reach, counted. At 0.8: 1.2152, out of
    -- reach: not counted. At none (reeling, idling, finding its way round): not counted. An
    -- ambush strikes only once it comes into reach, and counts.
    local function blow(slowPace, plan)
        return Sim.play(state({ zed(1.5, 0, { speed = 1.3, slowPace = slowPace }) }), plan or { { kind = "swing", target = 1 } },
            { rules = N, horizon = 1.0 }).damage
    end
    T.truthy(blow(nil) > 0, "coming on as the Sim moves it: counted")
    T.truthy(blow(1.0) > 0, "in reach at the slow end too: counted")
    T.eq(blow(0.8), 0, "out of reach at the slow end: not counted")
    T.eq(blow(0), 0, "it may stay where it is: not counted")
    T.truthy(blow(0, { { kind = "ambush", target = 1, dur = 1.0 } }) > 0, "an ambush strikes as it comes, and counts")
end)

T.case("a shove voids a bite from a side only when the engine's roll does", function()
    -- Shoving a zombie 0.6 tiles ahead (from 0.04 s) while another, 0.5 tiles off square to
    -- the side (a dot of 0: neither in front, over 0.7, nor behind, under -0.5), bites at once:
    -- its bite lands at 0.5128 s inside the shove, which voids it on 24 rolls in 100 (normal:
    -- the whole chance; doom: none of it). The one ahead is shoved at 0.19 s, before its own
    -- bite.
    local function aside(R, roll)
        local w = Sim.world(state({ zed(0.6, 0), zed(0, 0.5) }), R, { rng = function() return roll end, latency = 0.04 })
        Sim.act(w, { kind = "shove", target = 1 })
        while w.t < 0.7 do Sim.step(w) end
        return w.out.bites
    end
    T.eq(aside(N, 0.1), 0, "the roll comes out")
    T.eq(aside(N, 0.5), 1, "the roll does not")
    T.eq(aside(D, 0.1), 1, "doom counts on no roll")
end)

T.case("a bite under way is outrun only out of its reach as it lands", function()
    -- Running from 0.7 tiles at 3.7 tiles/s, moving 0.15 s after starting. A bite started
    -- 0.3 s ago is decided 0.0205 s from now (still in reach: it succeeds) and lands at
    -- 0.2128 s, when we are 0.7 + 3.7 x 0.0628 = 0.932 tiles off, within 1.0: bitten. One
    -- started 0.2 s ago is decided at 0.1205 s, before we move, but lands at 0.3128 s, when
    -- we are 0.7 + 3.7 x 0.1628 = 1.302 tiles off: it misses.
    local caught = Sim.play(state({ zed(-0.7, 0, { biteAt = 0.3, outcome = "start" }) }),
        { { kind = "move", x = 20, y = 0, speed = 3.7 } }, { rules = N, stopOnBite = true })
    T.eq(caught.bites, 1, "bitten within reach")
    T.near(caught.firstBite, LAND - 0.3, 1e-6, "when")
    local away = Sim.play(state({ zed(-0.7, 0, { biteAt = 0.2, outcome = "start" }) }),
        { { kind = "move", x = 20, y = 0, speed = 3.7 } }, { rules = N, stopOnBite = true, horizon = 1.0 })
    T.eq(away.bites, 0, "outrun")
end)

T.case("a shove too late to stop a bite from the front still guards it", function()
    -- The bite started 0.3 s ago, 0.5 tiles ahead: it is decided at 0.0205 s (in reach) and
    -- lands at 0.2128 s. The shove, answered at 0.04 s (the latest), lands at 0.19 s: under
    -- 0.08 s before the bite, too late to stop it, but under way from 0.04 s with the zombie in
    -- front, it voids the bite. Its clip over at 0.982 s, the zombie (pushed to 1.5 tiles, its stagger
    -- over) lunges back at 2.5 tiles/s, is in reach by the step ending at 1.3 s, and lands its
    -- next bite at 1.3 + 0.5128 s.
    local out = Sim.play(state({ zed(0.5, 0, { biteAt = 0.3, outcome = "start" }) }),
        { { kind = "shove", target = 1 } }, { rules = N, stopOnBite = true })
    T.eq(out.stun, 1, "shoved")
    T.near(out.firstBite, 1.3 + LAND, 1e-6, "only the next bite lands")
end)

T.case("a shove buys the time a bite needs, and hits what is in reach when it lands", function()
    -- A fast zombie 0.6 tiles ahead starts a bite at once; the shove, answered at 0.04 s, lands
    -- at 0.19 s with it still there, stops the bite, pushes it to 1.6 tiles and takes it out
    -- until about 0.9 s. Lunging back, it is within the reflex's 0.85 tiles by 1.2 s; the
    -- reflex swing lands before its next bite would.
    local fast = { speed = 1.3 }
    local shoved = play(state({ zed(0.6, 0, fast) }), { { kind = "shove", target = 1 } })
    T.eq(shoved.bites, 0, "shoved")
    T.eq(shoved.stun, 2, "staggered by the shove and the swing")
    -- The engine picks the shove's target when it lands. Lunging in at 2.5 tiles/s from 1.4
    -- tiles, it is at 1.15 after the first 0.1 s step and 0.925 when the shove lands at 0.19 s:
    -- inside the 1.0-tile reach. From 1.6 tiles it is at 1.125: out of reach, missed.
    local led = Sim.play(state({ zed(1.4, 0, fast) }), { { kind = "shove", target = 1 } }, { rules = N })
    T.eq(led.stun, 1, "pressed ahead of it")
    local early = Sim.play(state({ zed(1.6, 0, fast) }), { { kind = "shove", target = 1 } }, { rules = N })
    T.eq(early.stun, 0, "pressed too early")
end)

T.case("a lunging zombie walks into the blow", function()
    -- Swinging at a fast zombie 1.0 tiles off: it lunges 0.25 tiles per 0.1 s and starts a
    -- bite 0.5 tiles away at 0.2 s, standing there; the blow lands at 0.36 s (0.04 latency
    -- and 0.316), and could have at 0.29 s, both times beyond the 0.4-tile least reach, and
    -- stops the bite.
    local out = play(state({ zed(1.0, 0, { speed = 1.3 }) }), { { kind = "swing", target = 1 } })
    T.near(out.damage, 0.35, 1e-6, "hit")
    T.eq(out.bites, 0, "bites")
end)

T.case("a shambler walking in is met by an ambush swing", function()
    -- From 2.5 tiles it lunges at 2.5 tiles/s. The ambush swings the moment the soonest blow
    -- (0.29 s after the press) would find it 1.15 tiles off, the latest (0.36 s) not inside
    -- 0.45: at 0.246 s. The blow lands at 0.603 s with the zombie 0.99 tiles away (1.15 at
    -- the soonest, 0.54 s): inside 0.4-1.2 both times, 0.35 damage; it then reels (the median measured reaction).
    local out = play(state({ zed(2.5, 0) }), { { kind = "ambush", target = 1, dur = 1.5 } })
    T.near(out.damage, 0.35, 1e-6, "damage")
    T.eq(out.bites, 0, "bites")
end)

T.case("two fast zombies from opposite sides: a swing leaves the back open, shoves do not", function()
    -- One 0.6 tiles ahead (biting at once), one 2.0 tiles behind (0.5 tiles off by 0.6 s, its
    -- bite landing at 1.11 s). Swinging at the first (from 0.04 s, 0.95 s long) leaves the
    -- reflex free only at 1.0 s, too late for any strike to stop that bite: its swing at it
    -- starts at 1.04 s and lands at 1.356 s, and its guard covers it only once the look has
    -- turned about, (pi - acos 0.7) / turnRate later.
    -- Shoving the first instead frees us at 0.72 s (0.04 latency, 0.82 of the 0.83 s shove);
    -- at the next step, 0.8 s, the reflex shoves the second, landing at 0.99 s, before its
    -- bite. Played for 1.5 s: the first, reeling until about 0.88 s (the measured median
    -- stagger) and pushed a tile back, cannot land its next bite before about 1.7 s.
    local fast = { speed = 1.3 }
    local swung = play(state({ zed(0.6, 0, fast), zed(-2.0, 0, fast) }), { { kind = "swing", target = 1 } }, N, { horizon = 1.5 })
    T.truthy(swung.bites >= 1, "swing leaves the back open")
    local shoved = play(state({ zed(0.6, 0, fast), zed(-2.0, 0, fast) }), { { kind = "shove", target = 1 } }, N, { horizon = 1.5 })
    T.eq(shoved.bites, 0, "shove then shove")
end)

T.case("a zombie climbing in through a window can lunge at anyone near", function()
    -- Climbing in 1.0 tiles away with a second left: in its last 0.6 s (from 0.4 s) anyone
    -- within 1.7 tiles can be knocked over.
    local out = Sim.play(state({ zed(1.0, 0, { climbLeft = 1.0 }) }), { { kind = "wait", dur = 2.0 } }, { rules = N })
    T.truthy(out.lunge, "in lunge reach")
end)

T.case("a floor blow does five times the damage", function()
    -- 0.35 x 5 = 1.75 kills a zombie of health 1.0 on the floor 0.9 tiles away.
    local out = play(state({ zed(0.9, 0, { downLeft = 3.0 }) }), { { kind = "swing", target = 1 } })
    T.eq(out.kills, 1, "kills")
end)

T.case("three zombies at arm's length are a drag-down risk", function()
    -- Three standing within 0.9 tiles at once: the engine drags a survivor down.
    local out = Sim.play(state({ zed(0.8, 0), zed(-0.8, 0), zed(0, 0.8) }), { { kind = "wait", dur = 2.0 } }, { rules = N })
    T.truthy(out.crowd >= 3, "crowd")
end)

T.case("running into a standing zombie bumps the survivor", function()
    -- Running at 3.7 tiles/s at an idle zombie 1.0 tiles ahead: after 0.2 s we are 0.26 tiles
    -- from it, inside the 0.6-tile bump reach, moving toward it: bumped. Running away from
    -- one at our side is not a bump.
    local into = play(state({ zed(1.0, 0, { noticeIn = 10 }) }, { moving = true }),
        { { kind = "move", x = 3, y = 0, speed = 3.7, dur = 0.6 } })
    T.eq(into.bumps, 1, "into")
    local away = play(state({ zed(-0.5, 0, { noticeIn = 10 }) }, { moving = true }),
        { { kind = "move", x = 3, y = 0, speed = 3.7, dur = 0.6 } })
    T.eq(away.bumps, 0, "away")
end)

T.case("a crawler closed in on is killed on the floor before its bite lands", function()
    -- A crawler 3 tiles off crawls at 0.35 tiles/s and bites from 1.3 tiles. Closing in at a
    -- walk (from 0.19 s: answered at 0.04, 0.15 to get going), together we close 2.25 tiles/s:
    -- it is 1.3 tiles off at 0.916 s, and starts a bite (counted from 0.9 s, the step it falls
    -- in). The floor blow is pressed that moment, answered at 0.956 s, and kills it (0.35 x 5)
    -- at 1.272 s, in time to stop a bite landing at 1.41 s (before 1.41 - 0.08).
    local out = play(state({ zed(3, 0, { crawling = true, speed = 0.35 }) }), { { kind = "engage", target = 1, speed = 1.9 } })
    T.eq(out.kills, 1, "kills")
    T.eq(out.bites, 0, "bites")
end)

T.case("with a random source the dice are rolled; without one they go against us", function()
    -- Normal rules: a bump becomes a fall 35 % of the time. Planning (no random source)
    -- counts every chance against us as certain; a world with rng() = 0.5 rolls it, and
    -- 0.5 >= 0.35 is no fall.
    local plan = { { kind = "move", x = 3, y = 0, speed = 3.7, dur = 0.6 } }
    local planned = Sim.play(state({ zed(1.0, 0, { noticeIn = 10 }) }, { moving = true }), plan, { rules = N })
    T.eq(planned.falls, 1, "planned")
    local w = Sim.world(state({ zed(1.0, 0, { noticeIn = 10 }) }, { moving = true }), N, { rng = function() return 0.5 end })
    Sim.act(w, plan[1])
    for _ = 1, 5 do Sim.step(w) end
    T.eq(w.out.bumps, 1, "bumped")
    T.eq(w.out.falls, 0, "rolled: no fall")
end)

T.case("doom: blows reach less far", function()
    -- Doom: the effective reach is 1.15 tiles (normal: 1.2). A zombie standing 1.18 tiles
    -- away is out of reach.
    local still = { noticeIn = 10 }
    local normal = play(state({ zed(1.18, 0, still) }), { { kind = "swing", target = 1 } }, N)
    local doom = play(state({ zed(1.18, 0, still) }), { { kind = "swing", target = 1 } }, D)
    T.near(normal.damage, 0.35, 1e-6, "normal: hit")
    T.eq(doom.damage, 0, "doom: out of reach")
end)

T.case("doom: a bite leaves the survivor recoiling longest", function()
    -- After a bite the survivor cannot act for the recoil measured in game (Measured.lua):
    -- doom the longest 5 %, normal the median. A bite at 0.5128 s keeps a doom survivor busy
    -- until 0.5128 s plus that.
    T.truthy(D.recoil > N.recoil, "doom recoils longer")
    local w = Sim.world(state({ zed(0.7, 0) }), D)
    while w.t < 0.6 do Sim.step(w) end
    T.eq(w.out.bites, 1, "bitten")
    T.near(w.me.free, LAND + D.recoil, 1e-6, "busy until")
end)

T.case("the world is reproducible: the same seed gives the same fight", function()
    -- Two worlds with the same random source sequence end identically.
    local function lcg(seed)
        return function() seed = (seed * 1103515245 + 12345) % 2147483648; return seed / 2147483648 end
    end
    local function run()
        local w = Sim.world(state({ zed(2, 0, { speed = 1.3 }), zed(-3, 1) }), D, { rng = lcg(42), jitter = 0.1 })
        Sim.act(w, { kind = "shove", target = 1 })
        for _ = 1, 30 do Sim.step(w) end
        return w
    end
    local a, b = run(), run()
    T.eq(a.out.bites, b.out.bites, "bites")
    T.near(a.zs[1].x, b.zs[1].x, 1e-12, "zombie 1")
    T.near(a.me.x, b.me.x, 1e-12, "survivor")
end)

T.case("two zombies in reach at once overload a survivor who can answer one at a time", function()
    -- Both are in reach and have watched us: each bite would land 0.5128 s from now. Our first
    -- shove lands at 0.17 s (0.02 latency + 0.15), in time (before 0.5128 - 0.08); the second
    -- could only land 0.68 s later (0.82 of the 0.83 s shove), at 0.85 s: that zombie counts,
    -- by how soon it comes.
    local w = Sim.world(state({ zed(0.6, 0), zed(-0.6, 0) }), N)
    T.near(Sim.result(w).overload, math.exp(-LAND), 1e-9, "one too many")
    local lone = Sim.world(state({ zed(0.6, 0) }), N)
    T.near(Sim.result(lone).overload, 0, 1e-12, "one can be answered")
    -- A survivor still running at the end does not stand and wait for them.
    local run = Sim.world(state({ zed(0.6, 0), zed(-0.6, 0) }, { moving = true }), N)
    T.near(Sim.result(run).overload, 0, 1e-12, "on the move")
end)

T.case("a zombie that stops to find its way round is not swung at until it comes on", function()
    -- Doom. A shambler 3 tiles off lunges at 2.7 tiles/s: 2.73, 2.46 at the ends of the first
    -- two steps. Within 2.5 tiles it stops for 1.0 s, from the third step (0.2-0.3 s) to 1.3 s.
    -- An ambush with the axe starts the blow when the zombie would be inside 1.1 tiles at the
    -- soonest landing, 0.27 s later: 1.1 + 2.7 x 0.27 = 1.83 tiles while it lunges, never while
    -- it stands. So nothing is pressed while it stands, it reads as finding its way round, and
    -- once it comes on again the blow lands inside reach.
    local w = Sim.world(state({ zed(3.0, 0, { pauseAt = 2.5, pauseFor = 1.0 }) }), D)
    Sim.act(w, { kind = "ambush", target = 1, dur = 3.0 })
    while w.t < 1.0 do Sim.step(w) end
    local seen = Sim.observe(w)[1]
    T.eq(seen.state, "PathFindState", "it reads as finding its way round")
    T.eq(seen.lunging, false, "not lunging")
    T.near(w.me.free, 0, 1e-9, "no blow pressed while it stands")
    while w.t < 2.5 do Sim.step(w) end
    T.truthy(w.out.damage > 0, "the blow lands once it comes on")
    T.eq(w.out.bites, 0, "no bite")
end)

T.case("a blow too late to stop a bite does not stop it, even one that kills", function()
    -- A crawler 0.9 tiles away (its bite reaches 1.3), and a floor blow from the axe: answered at
    -- 0.04 s, it lands 0.316 s later, at 0.356 s, and kills (0.35 x 5). A blow stops a bite
    -- only landing 0.08 s before it. Its bite 0.15 s under way lands at 0.3628 s: the blow comes
    -- too late, so the bite lands and then the crawler dies. A bite just starting would land
    -- at 0.5128 s: the blow stops it.
    local crawl = { crawling = true, speed = 0.35, seen = 2 }
    local late = Sim.play(state({ zed(0.9, 0, { crawling = true, speed = 0.35, seen = 2, biteAt = 0.15, outcome = "start" }) }),
        { { kind = "swing", target = 1 } }, { rules = N })
    T.eq(late.kills, 1, "killed")
    T.eq(late.bites, 1, "but its bite landed first")
    T.near(late.firstBite, LAND - 0.15, 1e-6, "when")
    local early = Sim.play(state({ zed(0.9, 0, { crawling = true, speed = 0.35, seen = 2, biteAt = 0, outcome = "start" }) }),
        { { kind = "swing", target = 1 } }, { rules = N })
    T.eq(early.kills, 1, "killed in time")
    T.eq(early.bites, 0, "no bite")
    T.truthy(crawl, "")
end)
