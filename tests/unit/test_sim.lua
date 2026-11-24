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

-- The normal profile with the look's paces pinned near the measured medians (Measured.turn
-- and turnIdle, which recalibration moves): 3.4 radians a second during a strike, 4.7
-- standing idle, no wait to turn.
local L = Rules.with("normal", { turnRate = 3.4, turnIdleRate = 4.7, idleWait = 0, idleWaitAbout = 0 })

-- The axe (Base.Axe script: MaxRange 1.2, MinRange 0.61, MinAngle 0.72, MaxHitcount 2;
-- a swing measured at 0.95 s; about 0.35 damage a hit against health 1.0, landing at the
-- profile's reach: MaxRange less the rules' margin, none under normal). A blow does in
-- proportion to how far off it lands (CombatManager.getRangeDel: 2 x distance / MaxRange),
-- so one landing d tiles off does 0.35 x d / 1.2 under normal, times the profile's own share
-- of that a zombie takes (N.damage, measured: Measured.lua).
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

T.case("a strike turned on a biter behind lands nothing: its cone is around the look", function()
    -- The engine measures a blow's cone from where the survivor looks (getDotWithForwardDirection
    -- takes getLookVector: the body and twist, not the facing). A zombie 0.7 tiles behind
    -- starts a bite at once (landing at 0.5128 s). Turned to it, the look would close on it at
    -- 3.4 radians a second, coming 3.4 x 0.294 = 1.0 of pi radians round by the soonest the
    -- axe's blow lands: still 2.14 radians off, far outside its cone (acos 0.72 = 0.77); a
    -- shove's (acos 0.5 = 1.05), sooner, is no nearer. So the reflex strikes at nothing, and
    -- both bites land (at 0.5128 s, and from 1.3 s at 1.8128 s).
    local out = play(state({ zed(-0.7, 0) }), { { kind = "wait", dur = 2.0 } }, L)
    T.eq(out.bites, 2, "bites")
    T.eq(out.damage, 0, "no blow landed")
end)

T.case("a strike lands in its cone if the look comes round in time, a floor blow only if it is there", function()
    -- With the look closing at 2.0 radians a second and a blow landing 0.3 s after the press
    -- at the soonest (a shove 0.2 s), the look comes 0.6 (0.4) radians nearer by then. A
    -- swing's cone is acos 0.72 = 0.7670 radians, a shove's acos 0.5 = 1.0472; on the floor
    -- (MinAngle divided by 1.5, and the body not turning) acos 0.48 = 1.0701 and acos 0.3333
    -- = 1.2310.
    local R = {}
    for k, v in pairs(N) do R[k] = v end
    R.turnRate = 2.0
    local prof = { range = 1.2, angle = 0.72, swing = 0.95, hitAt = 0.4, hitEarly = 0.3, floorSwing = 1.0, floorHitAt = 0.5,
        shove = 0.5, shoveHitAt = 0.2 }
    T.truthy(Sim.inCone(R, prof, "swing", false, 1.36), "a swing 1.36 radians off")
    T.truthy(not Sim.inCone(R, prof, "swing", false, 1.38), "a swing 1.38 radians off")
    T.truthy(Sim.inCone(R, prof, "shove", false, 1.44), "a shove 1.44 radians off")
    T.truthy(not Sim.inCone(R, prof, "shove", false, 1.46), "a shove 1.46 radians off")
    T.truthy(Sim.inCone(R, prof, "swing", true, 1.06), "a floor blow 1.06 radians off")
    T.truthy(not Sim.inCone(R, prof, "swing", true, 1.08), "a floor blow 1.08 radians off")
    T.truthy(Sim.inCone(R, prof, "stomp", true, 1.22), "a stomp 1.22 radians off")
    T.truthy(not Sim.inCone(R, prof, "stomp", true, 1.24), "a stomp 1.24 radians off")
end)

T.case("a blow lands only in its cone around where the survivor looks", function()
    -- An idle zombie 1.0 tiles off (out of a bite's 0.72). Swung at, the survivor turns to it
    -- as the strike is pressed, and planning closes the look on it from then at a strike's 3.4
    -- radians a second; the blow lands at 0.356 s (answered at the latest), or at the soonest
    -- 0.294 s (planning counts both). From 30 degrees off the look has come round by then;
    -- from 120 (2.094 radians) it is still 2.094 - 3.4 x 0.294 = 1.094 radians off at the
    -- soonest (and 0.884 at 0.356 s), outside the axe's cone (acos 0.72 = 0.767): no hit. (No
    -- reflex.)
    local function at(deg)
        local a = math.rad(deg)
        return Sim.play(state({ zed(math.cos(a), math.sin(a), { noticeIn = 10 }) }), { { kind = "swing", target = 1 } }, { rules = L })
    end
    T.near(at(30).damage, 0.35 * N.damage * 1.0 / 1.2, 1e-6, "30 degrees off: landing 1.0 tiles off")
    T.eq(at(120).damage, 0, "120 degrees off")
end)

T.case("a blow at a crawler aims at the floor only if the press finds it in reach", function()
    -- The press looks for a target as the swing starts (calculateAttackVars): a crawler within
    -- the floor blow's 1.2 + 0.1 tiles and in the look's cone makes it a floor blow. One 1.25
    -- tiles off is 1.236 off at the press (0.04 s, crawling at 0.35 tiles/s): the floor blow
    -- lands at 0.356 s and kills it (0.35 x 5) before its bite, started at once, lands at
    -- 0.5128 s. One 1.4 tiles off is 1.386 off at the press, out of reach: the blow is a
    -- standing one, which no zombie on the floor takes, though by the time it lands the
    -- crawler (stopped to bite at 1.3 tiles) is in reach. (No reflex.)
    local crawler = { crawling = true, speed = 0.35 }
    local near = Sim.play(state({ zed(1.25, 0, crawler) }), { { kind = "swing", target = 1 } }, { rules = N })
    T.eq(near.kills, 1, "in reach at the press")
    T.eq(near.bites, 0, "in reach at the press: no bite")
    local far = Sim.play(state({ zed(1.4, 0, crawler) }), { { kind = "swing", target = 1 } }, { rules = N })
    T.eq(far.damage, 0, "out of reach at the press")
end)

T.case("a blow at a zombie on the floor must find it in the look's cone as it is pressed", function()
    -- A floor blow's cone is the weapon's MinAngle divided by 1.5 (0.72 / 1.5 = 0.48: 61.3
    -- degrees either side of the look), and the press must find the zombie inside it: the body
    -- does not turn during a floor blow. A downed zombie 0.9 tiles off 50 degrees from the look
    -- is killed (0.35 x 5); one 75 degrees off is not, the blow being a standing one.
    local function at(deg)
        local a = math.rad(deg)
        return Sim.play(state({ zed(0.9 * math.cos(a), 0.9 * math.sin(a), { downLeft = 3.0 }) }), { { kind = "swing", target = 1 } }, { rules = N })
    end
    T.eq(at(50).kills, 1, "50 degrees off")
    T.eq(at(75).damage, 0, "75 degrees off")
end)

T.case("bare hands stomp only a zombie on the floor the press finds in reach and in the look's cone", function()
    -- A stomp's cone is bare hands' MinAngle divided by 1.5 (0.5 / 1.5: 70.5 degrees either
    -- side of the look) and its reach 0.6 tiles. A downed zombie 0.5 tiles off 45 degrees from
    -- the look is stomped (0.25 damage); one 80 degrees off is shoved at instead, which no
    -- zombie on the floor takes.
    local hands = { unarmed = true, range = 1.1, minRange = 0, swing = 0.83, damage = 0, hits = 1, angle = 0.5, endurance = 0.006 }
    local function at(deg)
        local a = math.rad(deg)
        return Sim.play(state({ zed(0.5 * math.cos(a), 0.5 * math.sin(a), { downLeft = 3.0 }) }, nil, hands),
            { { kind = "stomp", target = 1 } }, { rules = N })
    end
    T.near(at(45).damage, Rules.engine.stompDamage, 1e-6, "45 degrees off")
    T.eq(at(80).damage, 0, "80 degrees off")
end)

T.case("an ambush swings only once the look will have come round", function()
    -- A shambler 2.5 tiles straight behind lunges in at 2.5 tiles/s. The ambush turns the
    -- survivor to it as it is pressed, and the look follows standing idle at 4.7 radians a
    -- second. A blow pressed as the zombie arrives must land inside the axe's cone, so the
    -- look must be within acos 0.72 + 3.4 x 0.294 = 1.767 radians of it at the press (turning
    -- at a strike's 3.4 until the soonest landing): from pi, not before 1.375 / 4.7 = 0.293 s.
    -- Pressed by the zombie's arrival alone (0.246 s), the look still 1.985 radians off, the
    -- blow would land outside the cone and the bite (started at 0.712 s, 0.72 tiles off)
    -- after the swing's guard. Waiting, the step from 0.3 s presses it (the zombie 1.75 tiles
    -- off), and the blow lands 0.04 + 0.31628 s later (the axe's 0.95 / 0.8913 of normal's
    -- 0.29674 to its blow), on target before the bite, with the zombie 1.75 - 2.5 x 0.35628
    -- = 0.8593 tiles off.
    local out = play(state({ zed(-2.5, 0) }), { { kind = "ambush", target = 1, dur = 1.5 } }, L)
    T.near(out.damage, 0.35 * N.damage * (1.75 - 2.5 * (0.04 + 0.95 / 0.891304347826087 * 0.29673913043478)) / 1.2, 1e-6,
        "the blow landed")
    T.eq(out.bites, 0, "bites")
end)

T.case("a strike stops the survivor and turns it to its zombie as it is pressed", function()
    -- Motor.strike stops the survivor and faces the zombie at the press; the engine starts the
    -- swing 0.04 s later. Planning without dice, the look closes on the zombie at a strike's
    -- pace (3.4 radians a second) from the press, as if the engine had answered at once: one
    -- 90 degrees off is pi/2 - 3.4 x 0.04 = 1.4348 radians off the look as the swing starts.
    local w = Sim.world(state({ zed(0, 1.0, { noticeIn = 10 }) }), L, { latency = 0.04 })
    Sim.act(w, { kind = "swing", target = 1 })
    T.near(w.me.fx, 0, 1e-9, "faced at the press (x)")
    T.near(w.me.fy, 1, 1e-9, "faced at the press (y)")
    T.near(Sim.lookGap(w, w.zs[1], 0.04), math.pi / 2 - 3.4 * 0.04, 1e-6, "the look at a strike's pace from the press")
    -- Walking at 1.9 tiles a second, a strike pressed 0.05 s into a step stops the survivor
    -- where it has got to, 0.095 tiles on, not back where the step started.
    local walking = Sim.world(state({ zed(3, 0, { noticeIn = 10 }) }, { moving = true }), L, { latency = 0 })
    Sim.act(walking, { kind = "move", x = 3, y = 0, speed = 1.9, dur = 0.6 })
    walking.latency = 0.04
    Sim.act(walking, { kind = "swing", target = 1 }, 0.05)
    T.near(walking.me.x, 1.9 * 0.05, 1e-9, "stopped where it had got to")
    T.truthy(not walking.me.moving, "stopped")
    -- Just come to stand (it was walking) with a zombie 150 degrees off, past a turn-about's
    -- 110: under doom (paces pinned at the measured 2.19 radians a second and 0.119 s) the
    -- body waits 0.119 s before it turns about, longer than the engine may take to answer
    -- (0.05 + 0.02 s). Planning holds the look still until the swing starts at 0.07 s, then
    -- turns it at a strike's 2.19 radians a second: 2.618 - 2.19 x 0.03 = 2.5523 radians off
    -- at 0.1 s.
    local doom = Rules.with("doom", { turnRate = 2.19, idleWait = 0.05, idleWaitAbout = 0.119 })
    local a150 = math.rad(150)
    local about = Sim.world(state({ zed(math.cos(a150), math.sin(a150), { noticeIn = 10 }) }, { moving = true }), doom, { latency = 0.07 })
    Sim.act(about, { kind = "swing", target = 1 })
    Sim.step(about)
    T.near(Sim.lookGap(about, about.zs[1], 0.1), a150 - 2.19 * 0.03, 1e-6, "still until the answer, then a strike's pace")
end)

T.case("a body still turning whose facing jumps across its look carries on its turn first", function()
    -- Pinned: a carry-on of 0.4 s, the look up to 40 degrees farther off meanwhile, turning at
    -- 2.0 radians a second. Facing 0 degrees with its look at 90 (still turning to it), the
    -- survivor turns to a zombie at 150 degrees, on the other side of its look: 60 degrees off,
    -- counted 100 off until 0.4 s, then closing at 2.0: 60 degrees less 0.2 radians at 0.5 s.
    -- One at 30 degrees, on the side the body turns to, starts none: 60 degrees less 0.4
    -- radians at 0.2 s. Nor does a body that has stopped turning (its look on its facing).
    local R = Rules.with("doom", { turnRate = 2.0, turnIdleRate = 2.0, idleWait = 0, idleWaitAbout = 0,
        turnCarry = 0.4, turnCarryAngle = math.rad(40) })
    local prof = { range = 1.2, angle = 0.72, swing = 0.95, hitAt = 0.4, hitEarly = 0.3, floorSwing = 1.0, floorHitAt = 0.5,
        shove = 0.5, shoveHitAt = 0.2, damage = 0.35, hits = 1 }
    local function at(deg, look)
        local a = math.rad(deg)
        local me = { lx = math.cos(math.rad(look)), ly = math.sin(math.rad(look)) }
        return Sim.world(state({ zed(math.cos(a), math.sin(a), { noticeIn = 10 }) }, me, prof), R, { latency = 0 })
    end
    local across = at(150, 90)
    T.truthy(not Sim.strikeLands(across, across.zs[1], "swing", false), "a blow pressed across cannot land")
    Sim.act(across, { kind = "swing", target = 1 })
    T.near(Sim.lookGap(across, across.zs[1], 0.2), math.rad(100), 1e-6, "carrying on")
    T.near(Sim.lookGap(across, across.zs[1], 0.5), math.rad(60) - 0.2, 1e-6, "then closing")
    local same = at(30, 90)
    T.truthy(Sim.strikeLands(same, same.zs[1], "swing", false), "a blow pressed the way it turns lands")
    Sim.act(same, { kind = "swing", target = 1 })
    T.near(Sim.lookGap(same, same.zs[1], 0.2), math.rad(60) - 0.4, 1e-6, "no carry-on")
    local settled = at(150, 0)
    Sim.act(settled, { kind = "swing", target = 1 })
    T.near(Sim.lookGap(settled, settled.zs[1], 0.2), math.rad(150) - 0.4, 1e-6, "settled: none")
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
    -- at 0.9 s. One turned on a crawler 60 degrees off (1.0472 radians: inside the floor blow's
    -- cone, acos(0.72 / 1.5) = 1.0701) is aimed at the floor: the body does not turn until it
    -- is over at 1.0 s, so the look is still 1.0472 off at 0.9 s, and then turns at the idle
    -- pace: 1.0472 - 4.7 x 0.2 = 0.1072 radians off at 1.2 s (no wait to come to stand).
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
    local a = math.rad(60)
    local floored = Sim.world(state({ zed(0.5 * math.cos(a), 0.5 * math.sin(a), { crawling = true }) }, nil, prof), R, { latency = 0 })
    Sim.act(floored, { kind = "swing", target = 1 })
    T.near(off(floored, 0.9), a, 1e-6, "frozen in a floor strike")
    T.near(off(floored, 1.2), a - 4.7 * 0.2, 1e-6, "then the idle pace")
    -- A body just come to stand waits before it turns: pinned at 0.1 s, or 0.25 s when it must
    -- turn about (over 110 degrees off). Its facing turned to a zombie behind while a floor
    -- strike is under way until 1.0 s, the look is still pi off at 1.2 s and pi - 4.7 x 0.15 =
    -- 2.4366 radians at 1.4. A floor strike at a crawler 60 degrees off waits 0.1 s: 1.0472 -
    -- 4.7 x 0.1 = 0.5772 radians off at 1.2 s.
    local W = Rules.with("normal", { turnRate = 3.4, turnIdleRate = 4.7, idleWait = 0.1, idleWaitAbout = 0.25 })
    local waiting = Sim.world(state({ zed(-3, 0) }, { busy = 1.0, floorUntil = 1.0 }, prof), W, { latency = 0 })
    Sim.act(waiting, { kind = "ambush", target = 1, dur = 2 })
    T.near(off(waiting, 1.2), math.pi, 1e-6, "waiting to turn about")
    T.near(off(waiting, 1.4), math.pi - 4.7 * 0.15, 1e-6, "then turning at the idle pace")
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
    -- The profile's damage is what a blow does at its reach, 1.2 - 0.05 tiles: at 0.70 it does
    -- 0.70 / 1.15 of it.
    local R = Rules.with("doom", { lungeSpeed = 2.7, swingMinReach = 0.5, rangeMargin = 0.05, timing = 0.1 })
    local prof = { range = 1.2, minRange = 0.61, swing = 0.95, hitAt = 0.19, hitEarly = 0.19, floorSwing = 1.0, floorHitAt = 0.3,
        shove = 0.7, shoveHitAt = 0.15, damage = 0.35, hits = 1, angle = 0.72 }
    local out = Sim.play(state({ zed(0.97, 0, { speed = 1.3 }) }, nil, prof), { { kind = "swing", target = 1 } },
        { rules = R, latency = 0, horizon = 1.0 })
    T.near(out.damage, 0.35 * R.damage * 0.70 / 1.15, 1e-6, "the blow landed")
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
    -- stops the bite, landing 0.5 tiles off.
    local out = play(state({ zed(1.0, 0, { speed = 1.3 }) }), { { kind = "swing", target = 1 } })
    T.near(out.damage, 0.35 * N.damage * 0.5 / 1.2, 1e-6, "hit")
    T.eq(out.bites, 0, "bites")
end)

T.case("a shambler walking in is met by an ambush swing", function()
    -- From 2.5 tiles it lunges at 2.5 tiles/s. The ambush swings the moment the soonest blow
    -- (0.29 s after the press) would find it 1.15 tiles off, the latest (0.36 s) not inside
    -- 0.45: at 0.246 s. The blow lands at 0.603 s with the zombie 0.99 tiles away (1.15 at
    -- the soonest, 0.54 s): inside 0.4-1.2 both times; it then reels (the median measured
    -- reaction). Exactly: pressed when 2.0 - 2.5 x tau less 2.5 x 0.29355 (the soonest blow,
    -- 0.95 / 0.8913 of 0.27542) comes to 1.15, the blow lands 0.04 + 0.31628 s later, with
    -- the zombie 1.15 + 2.5 x (0.29355 - 0.35628) = 0.99318 tiles off.
    local out = play(state({ zed(2.5, 0) }), { { kind = "ambush", target = 1, dur = 1.5 } })
    local k = 0.95 / 0.891304347826087
    T.near(out.damage, 0.35 * N.damage * (1.15 + 2.5 * (k * 0.27541666666667 - 0.04 - k * 0.29673913043478)) / 1.2, 1e-6,
        "damage")
    T.eq(out.bites, 0, "bites")
end)

T.case("two fast zombies, ahead and to a side: a swing leaves the side open, shoves do not", function()
    -- One 0.6 tiles ahead (biting at once), one 2.0 tiles off 75 degrees (1.309 radians) to a
    -- side (stopped 0.72 tiles off to bite at 0.6 s, landing at 1.11 s). Swinging at the first
    -- (from 0.04 s, 0.95 s long) leaves the reflex free only at 1.0 s, too late for any strike
    -- to stop that bite: a strike at it starts at 1.04 s, a blow lands at 1.356 s, and a guard
    -- covers it only once the look has come (1.309 - acos 0.7) / 3.4 = 0.151 s round.
    -- Shoving the first instead frees us at 0.72 s (0.04 latency, 0.82 of the 0.83 s shove);
    -- at the next step, 0.8 s, the reflex strikes the second, which the look can come round
    -- to in time (a shove lands 0.15 s after its press, the look 1.309 - 3.4 x 0.15 = 0.80
    -- radians off it, inside the shove's acos 0.5 = 1.05; a swing's guard is up from the
    -- front by 1.0 s), before its bite. Played for 1.5 s: the first, reeling until about
    -- 0.88 s (the measured median stagger) and pushed a tile back, cannot land its next bite
    -- before about 1.7 s.
    local fast = { speed = 1.3 }
    local a = math.rad(75)
    local function zeds() return { zed(0.6, 0, fast), zed(2.0 * math.cos(a), 2.0 * math.sin(a), fast) } end
    local swung = play(state(zeds()), { { kind = "swing", target = 1 } }, L, { horizon = 1.5 })
    T.truthy(swung.bites >= 1, "swing leaves the side open")
    local shoved = play(state(zeds()), { { kind = "shove", target = 1 } }, L, { horizon = 1.5 })
    T.eq(shoved.bites, 0, "shove then strike")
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

T.case("a crawler's attack puts the survivor into a hit reaction whether or not it wounds, and it comes again", function()
    -- A crawler 0.9 tiles off (in reach, 1.3) attacks at once (its start is at t 0) and puts the
    -- survivor into a hit reaction R.crawlerReact in, for R.crawlerReel, wounding it as that
    -- starts at the share of attacks that wound (here every one); R.crawlerAgain after its start
    -- it attacks again, and reels and wounds the survivor the same. In a 5-second horizon that
    -- is two attacks, both reeling and both wounding (the third attack starts at 2 x R.crawlerAgain,
    -- after 5 s where R.crawlerAgain is over 2.5 and not before 4.4 for the median's 2.2).
    local W = Rules.with("normal", { crawlerWound = 1, crawlerAgain = 2.2, crawlerReact = 0.85, crawlerReel = 1.7 })
    local none = Rules.with("normal", { crawlerWound = 0, crawlerAgain = 2.2, crawlerReact = 0.85, crawlerReel = 1.7 })
    local function play(rules, x)
        return Sim.play(state({ zed(x or 0.9, 0, { crawling = true, speed = 0.35, seen = 2 }) }), { { kind = "wait", dur = 5 } },
            { rules = rules, horizon = 5 })
    end
    local hit = play(W)
    T.eq(hit.reels, 2, "reels")
    T.eq(hit.bites, 2, "wounds")
    T.near(hit.firstBite, 0.85, 1e-6, "the first wound, with the reaction")
    local clean = play(none)
    T.eq(clean.reels, 2, "it reels all the same when none wound")
    T.eq(clean.bites, 0, "no wound")
    -- Under doom every attack that takes hold wounds.
    local doom = Sim.play(state({ zed(0.9, 0, { crawling = true, speed = 0.35, seen = 2 }) }), { { kind = "wait", dur = 5 } },
        { rules = D, horizon = 5 })
    T.eq(doom.bites, doom.reels, "doom: every attack that takes hold wounds")
    T.truthy(doom.reels >= 2, "doom: it attacks again")
    -- One attack in (the second not started): stepping until the reaction, the survivor cannot
    -- act until it is over, R.crawlerReel after R.crawlerReact.
    local w = Sim.world(state({ zed(0.9, 0, { crawling = true, speed = 0.35, seen = 2 }) }), none, { horizon = 5 })
    while w.out.reels == 0 do Sim.step(w) end
    T.near(w.me.free, 0.85 + 1.7, 1e-6, "free after the reaction")
    -- A crawler that cannot reach the survivor (1.5 tiles off, noticing only later) attacks no one.
    local far = Sim.play(state({ zed(1.5, 0, { crawling = true, speed = 0.35, noticeIn = 20 }) }), { { kind = "wait", dur = 3 } },
        { rules = W, horizon = 3 })
    T.eq(far.reels, 0, "no reel out of reach")
    T.eq(far.bites, 0, "no wound out of reach")
end)

T.case("no guard is counted on against a crawler's attack", function()
    -- A crawler 0.9 tiles off, 30 degrees off the facing (dot 0.866, well over the guard's),
    -- attacks at t 0 and takes hold at 0.8 s (pinned). The survivor swings at a standing zombie
    -- 1.1 tiles ahead, which is struck 0.316 s after the engine answers (at 0.04 s) and reels
    -- for over a second: the swing guards the front until 0.95 s, so the guard is up at 0.8 s,
    -- and would void a standing zombie's bite then. The engine's own check for a guarded attack
    -- comes after the reactions traced, so here the crawler's attack takes hold and wounds all
    -- the same. (No reflex: the survivor presses the one swing and waits.)
    local W = Rules.with("normal", { crawlerWound = 1, crawlerAgain = 2.2, crawlerReact = 0.8, crawlerReel = 1.7 })
    local a = math.rad(30)
    local out = Sim.play(state({ zed(1.1, 0, { health = 100, noticeIn = 20 }),
            zed(0.9 * math.cos(a), 0.9 * math.sin(a), { crawling = true, speed = 0.35, seen = 2 }) }),
        { { kind = "swing", target = 1 }, { kind = "wait", dur = 2 } }, { rules = W, horizon = 1.5 })
    T.eq(out.reels, 1, "it takes hold during the swing")
    T.eq(out.bites, 1, "and wounds")
    -- The same scene without the wound: the reaction comes all the same.
    local none = Rules.with("normal", { crawlerWound = 0, crawlerAgain = 2.2, crawlerReact = 0.8, crawlerReel = 1.7 })
    local quiet = Sim.play(state({ zed(1.1, 0, { health = 100, noticeIn = 20 }),
            zed(0.9 * math.cos(a), 0.9 * math.sin(a), { crawling = true, speed = 0.35, seen = 2 }) }),
        { { kind = "swing", target = 1 }, { kind = "wait", dur = 2 } }, { rules = none, horizon = 1.5 })
    T.eq(quiet.reels, 1, "reeling without a wound")
    T.eq(quiet.bites, 0, "no wound")
end)

T.case("a floor blow on a crawler does the formula's own damage, on a zombie lying down the share a kill takes", function()
    -- The axe's blow at 0.8 tiles of its 1.2 reach does 0.35 x 0.8 / 1.2 (Rules.rangeDel over the
    -- profile's own MaxRange), times the floor bonus. A crawler faces the survivor, its head to
    -- the blow, so the share of the formula a kill takes (N.damage, measured on standing zombies)
    -- is not taken off it; a zombie lying on the ground keeps it. Bare hands stomp.
    local w = Sim.world(state({ zed(0.8, 0, { crawling = true }), zed(3, 0, { noticeIn = 20 }) }), N, { horizon = 1 })
    local crawler = w.zs[1]
    T.near(Sim.floorBlow(w, crawler, 0.8), 0.35 * (0.8 / 1.2) * N.floorBonus, 1e-9, "a crawler")
    local lying = { crawling = false, down = 1 }
    T.near(Sim.floorBlow(w, lying, 0.8), 0.35 * N.damage * (0.8 / 1.2) * N.floorBonus, 1e-9, "a zombie lying down")
    local hands = { unarmed = true, range = 1.1, minRange = 0, swing = 0.83, damage = 0, hits = 1, angle = 0.5, endurance = 0.006 }
    local bare = Sim.world(state({ zed(0.8, 0, { crawling = true }) }, nil, hands), N, { horizon = 1 })
    T.eq(Sim.floorBlow(bare, bare.zs[1], 0.5), N.stompDamage, "a stomp")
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
    T.near(normal.damage, 0.35 * N.damage * 1.18 / 1.2, 1e-6, "normal: hit")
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
    -- A standing zombie 0.65 tiles away (a bite's 0.72), almost dead (health 0.1), and the axe:
    -- answered at 0.04 s, its blow lands 0.316 s later, at 0.356 s, and kills (0.35 x N.damage x
    -- 0.65 / 1.2, more than its 0.1). No guard here (guardDot 2, which no look reaches). A blow
    -- stops a bite only landing 0.08 s before it: one 0.15 s under way lands at 0.3628 s, so
    -- the bite lands and then the zombie dies; one just starting would land at 0.5128 s, and
    -- the blow stops it.
    local R = Rules.with("normal", { guardDot = 2 })
    local function biting(at)
        return zed(0.65, 0, { health = 0.1, seen = 2, biteAt = at, outcome = "start" })
    end
    local late = Sim.play(state({ biting(0.15) }), { { kind = "swing", target = 1 } }, { rules = R })
    T.eq(late.kills, 1, "killed")
    T.eq(late.bites, 1, "but its bite landed first")
    T.near(late.firstBite, LAND - 0.15, 1e-6, "when")
    local early = Sim.play(state({ biting(0) }), { { kind = "swing", target = 1 } }, { rules = R })
    T.eq(early.kills, 1, "killed in time")
    T.eq(early.bites, 0, "no bite")
    -- A crawler's attack that takes hold before the blow cuts the strike short: it lands nothing.
    local W = Rules.with("normal", { crawlerWound = 0, crawlerAgain = 2.2, crawlerReact = 0.85, crawlerReel = 1.7 })
    local cut = Sim.play(state({ zed(0.9, 0, { crawling = true, speed = 0.35, seen = 2, biteAt = 0.85 - 1 / 12, outcome = "start" }) }),
        { { kind = "swing", target = 1 } }, { rules = W })
    T.eq(cut.reels, 1, "reeling")
    T.eq(cut.damage, 0, "the strike was cut short")
end)
