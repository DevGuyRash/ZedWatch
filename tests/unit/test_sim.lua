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
-- fastest roll, a critical swing) 0.268 s.

local N, D = Rules.normal, Rules.doom

-- The normal profile with the look's paces pinned near the measured medians (Measured.turn
-- and turnIdle, which recalibration moves): 3.4 radians a second during a strike, 4.7
-- standing idle, no wait to turn; and zombies starting a bite 0.04 s of their pace within its reach (Measured.biteNear):
-- one lunging at 2.5 tiles/s 0.62 tiles off.
local L = Rules.with("normal", { turnRate = 3.4, turnIdleRate = 4.7, idleWait = 0, idleWaitAbout = 0, biteNear = 0.04 })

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

-- (A zombie lunges at its own pace, its animation's; these at 2.5 tiles/s, and upright: a blow's
-- distance to one is to its own place, but in the case about leaning.)
local function zed(x, y, extra)
    local z = { x = x, y = y, speed = 0.6, seen = 1, health = 1, lunge = 2.5, lean = 0, leanMost = 0 }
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
    -- Its bite, 0.25 s under way at 0.7 tiles, is decided 0.0705 s from now and lands at 0.2628 s, before the
    -- swing's blow (from 0.04 s, landing at 0.356 s) could stop it: the swing, under way from 0.04 s with the
    -- zombie in front, voids it. Standing there instead, it lands.
    local function biting() return { zed(0.7, 0, { biteAt = 0.25, outcome = "start" }) } end
    T.eq(play(state(biting()), { { kind = "swing", target = 1 } }, N, { horizon = 0.6 }).bites, 0, "swinging")
    T.eq(Sim.play(state(biting()), { { kind = "wait", dur = 0.6 } }, { rules = N, horizon = 0.6 }).bites, 1, "standing")
end)

-- Where a blow reaches, and what the press makes of it ----------------------------------

T.case("a blow reaches a lunging zombie farther by its lean, not one that reels", function()
    -- A blow's distance is to the zombie's nearest part: one lunging at us leans, here 0.5 tiles with
    -- the engine's bonus. Under normal (no margin) the axe's 1.2 tiles reach one whose place is 1.7
    -- off as the blow lands. Standing still at 1.6 (its lunge no faster than nothing: 0 tiles/s), lunging, it is hit; one
    -- that reels there (a shove's stagger, half a second to go) is not, nor one that has not noticed us.
    local function struck(extra)
        local z = { lean = 0.5, leanMost = 0.5, speed = 0, lunge = 0 }
        for k, v in pairs(extra or {}) do z[k] = v end
        return Sim.play(state({ zed(1.6, 0, z) }), { { kind = "swing", target = 1 } }, { rules = N, horizon = 1 }).damage > 0
    end
    T.truthy(struck(), "lunging")
    T.truthy(not struck({ staggerLeft = 0.5, staggerKind = "shove" }), "reeling")
    T.truthy(not struck({ noticeIn = 5 }), "not noticed us")
    T.truthy(not struck({ lean = 0.35 }), "leaning 0.35: 1.55 at the most")
    -- A shove's 1.1 the same: 1.5 off it connects with one leaning 0.5, not with one upright.
    local function shoved(lean)
        return Sim.play(state({ zed(1.5, 0, { lean = lean, speed = 0, lunge = 0 }) }), { { kind = "shove", target = 1 } }, { rules = N, horizon = 1 }).stun
    end
    T.eq(shoved(0.5), 1, "shoved as it leans in")
    T.eq(shoved(0), 0, "upright: out of reach")
end)

T.case("the lean of a lunging zombie comes from its animation, the worse end under doom", function()
    -- Zombie_Lunge: its head 0.1914 to 0.2345 of the model's units nearer than its place, times the
    -- model's 1.5; the engine reaches 0.2 tiles farther for a lunging zombie. Doom the least lean for a blow's
    -- reach, the most for a weapon's MinRange; normal the middle of both.
    local reach, most = Rules.lean(nil, D)
    T.near(reach, 0.1914 * 1.5 + 0.2, 1e-9, "doom, reach")
    T.near(most, 0.2345 * 1.5, 1e-9, "doom, nearest")
    T.near((Rules.lean(nil, N)), (0.1914 + 0.2345) / 2 * 1.5 + 0.2, 1e-9, "normal, reach")
    T.near((Rules.lean("sprint1", D)), 0.2352 * 1.5 + 0.2, 1e-9, "a sprinter's")
end)

T.case("a swing at a zombie inside the weapon's MinRange is a shove", function()
    -- The axe's MinRange is 0.61: one biting 0.6 tiles off (it does not lean) is shoved, no blow lands; one
    -- 0.65 off is struck. Lunging, its nearest part 0.35 nearer, one 0.9 off is shoved too.
    local function strike(d, extra)
        local z = { speed = 0, lunge = 0 }
        for k, v in pairs(extra or {}) do z[k] = v end
        local out = Sim.play(state({ zed(d, 0, z) }), { { kind = "swing", target = 1 } }, { rules = N, horizon = 0.5 })
        return out.damage > 0, out.stun
    end
    local hit, stun = strike(0.6)
    T.truthy(not hit and stun == 1, "inside: a shove")
    T.truthy(strike(0.65), "outside: a blow")
    hit, stun = strike(0.9, { lean = 0.5, leanMost = 0.35 })
    T.truthy(not hit and stun == 1, "its head inside: a shove")
    -- One behind (outside the look's cone) does not count: the press finds no target there.
    local w = Sim.world(state({ zed(0.9, 0, { speed = 0, lunge = 0 }), zed(-0.4, 0, { speed = 0, lunge = 0 }) }), N, { latency = 0 })
    Sim.act(w, { kind = "swing", target = 1 })
    T.eq(w.pending.kind, "swing", "the one behind is not found")
end)

T.case("one reeling from a blow leans in again at the end of it", function()
    -- Pinned: a reaction of 1.6 s; from 1.2 s into it the zombie leans 0.2 tiles at the least, and from 0.8 s 0.3 at
    -- the most. The axe's blow lands at 0.356 s: one 1.35 tiles off that has 0.6 s left has 0.3 as that step begins,
    -- 1.3 s into it, and is reached (1.2 + 0.2); one with 1.2 s left is not.
    local R = Rules.with("normal", { hitReaction = 1.6, leanShare = 0, leanMostShare = 1 })
    local reel, u = Rules.facts.leans.hit, 1.5 -- (the model's scale)
    local step, least, most = reel.step, reel.least, reel.most
    reel.step, reel.least, reel.most = 0.4, { 0, 0, 0, 0.2 / u, 0.2 / u }, { 0, 0, 0.3 / u, 0.3 / u, 0.3 / u }
    local function out(d, left)
        local z = zed(d, 0, { staggerLeft = left, staggerKind = "hit" })
        return Sim.play(state({ z }), { { kind = "swing", target = 1 } }, { rules = R, horizon = 0.5 })
    end
    T.truthy(out(1.35, 0.6).damage > 0, "at the end of its reeling")
    T.eq(out(1.35, 1.2).damage, 0, "earlier")
    -- 0.9 tiles off 0.9 s into it (0.7 s left) its head is inside the axe's 0.61: the swing is a shove.
    T.eq(out(0.9, 0.7).damage, 0, "its head inside MinRange: a shove")
    T.truthy(out(0.9, 1.5).damage > 0, "thrown back: a blow")
    -- The soonest next blow (a 0.95 s swing, its 0.4 s delay, 0.04 s late) lands 1.39 s into it: 0.2 tiles farther.
    T.near(Sim.nextLean(axe, R), 0.2, 1e-9, "as the next blow lands")
    reel.step, reel.least, reel.most = step, least, most
end)

T.case("a shove takes the place of what a zombie reels from", function()
    -- Pinned: a stagger of 0.7 s. Shoved at 0.19 s with 1.2 s of a blow's reeling to go, it is out until 0.89 s
    -- instead: that buys no time. With 0.3 s to go it does.
    local R = Rules.with("normal", { shoveStagger = 0.7 })
    local function shove(left)
        local w = Sim.world(state({ zed(0.8, 0, { staggerLeft = left, staggerKind = "hit" }) }), R, { latency = 0.04 })
        Sim.act(w, { kind = "shove", target = 1 })
        for _ = 1, 2 do Sim.step(w) end
        return w.out.stun, w.t + w.zs[1].stagger
    end
    local stun, till = shove(1.2)
    T.eq(stun, 0, "it was out longer already")
    T.near(till, 0.04 + Sim.timed(axe, R).shoveHitAt + 0.7, 1e-6, "out until the stagger is over")
    T.eq((shove(0.3)), 1, "it buys time")
end)

T.case("a bite that lands before a blow cuts the strike short, whoever bites", function()
    -- The axe's blow, pressed at once, lands at 0.316 s on the zombie ahead; one behind, 0.22 s into its bite, lands
    -- it at 0.2928 s, where no guard is: the survivor reels, and the blow never lands.
    local w = Sim.world(state({ zed(1.0, 0, { speed = 0, lunge = 0 }), zed(-0.6, 0, { biteAt = 0.22, outcome = "start" }) }), N, { latency = 0 })
    Sim.act(w, { kind = "swing", target = 1 })
    for _ = 1, 5 do Sim.step(w) end
    T.eq(w.out.bites, 1, "bitten")
    T.eq(w.out.damage, 0, "the strike cut short")
end)

T.case("no blow is aimed at the floor while a standing zombie is near in front", function()
    -- A crawler 0.9 tiles ahead; the player's option keeps floor blows off while a standing zombie that has us is
    -- within 1.5 tiles in front (Rules.engine.proneIgnore, the option's default), whether a blow could reach
    -- it or not: one 1.45 off, 60 degrees round (outside the axe's cone), keeps the swing a standing one; one
    -- 1.6 off does not, nor one 1.2 off behind, nor any with the option off. One standing in the axe's
    -- own reach and cone is taken instead of the crawler, option or none.
    local a = math.rad(60)
    local function floors(other, opts)
        local st = state({ zed(0.9, 0, { crawling = true }), other })
        for k, v in pairs(opts or {}) do st[k] = v end
        local w = Sim.world(st, N, { latency = 0 })
        Sim.act(w, { kind = "swing", target = 1 })
        return w.pending.floor == true
    end
    local still = { speed = 0, lunge = 0 }
    T.truthy(not floors(zed(1.45 * math.cos(a), 1.45 * math.sin(a), still)), "one near in front")
    T.truthy(floors(zed(1.6 * math.cos(a), 1.6 * math.sin(a), still)), "one farther off")
    T.truthy(floors(zed(-1.2, 0, still)), "one behind")
    T.truthy(floors(zed(1.45 * math.cos(a), 1.45 * math.sin(a), still), { proneIgnore = -1 }), "the option off")
    T.truthy(not floors(zed(1.1, 0.2, still), { proneIgnore = -1 }), "one standing in reach is taken instead")
end)

-- A knocked-down zombie's times pinned: it falls for 2 s, lies 1 s and takes 2 s getting up; it counts as on
-- the floor from 1 s into its fall until 0.75 s before it is up.
local DOWN = { downFall = 2, downLie = 1, downGetUp = 2, down = 5, fallStands = 1, riseStands = 0.75 }

T.case("a knocked-down zombie counts as on the floor from part way through its fall until it is half up", function()
    local R = Rules.with("normal", DOWN)
    local function prone(left, extra)
        local z = { downLeft = left }
        for k, v in pairs(extra or {}) do z[k] = v end
        local w = Sim.world(state({ zed(0.9, 0, z) }), R, { latency = 0 })
        return Sim.prone(w, w.zs[1])
    end
    T.truthy(not prone(4.5), "half a second into its fall")
    T.truthy(prone(3.9), "1.1 s into it")
    T.truthy(prone(0.8), "getting up")
    T.truthy(not prone(0.7), "half up")
    -- What the game shows now goes before the rules: one that counts already, one that does not any more; one
    -- that eats, kneeling, is on the floor though it is not down.
    T.truthy(prone(4.5, { prone = true }), "on the floor already")
    T.truthy(not prone(1.5, { prone = false }), "up already")
    T.truthy(not prone(3.9, { prone = false }), "not on it yet")
    T.truthy(prone(0, { kneels = true, noticeIn = 1 }), "kneeling")
    -- A floor blow does one lying there five times the damage; one half up is struck as a standing one, up
    -- then, and reels; one just falling takes a standing blow and falls on.
    local function struck(left)
        local w = Sim.world(state({ zed(0.9, 0, { downLeft = left, health = 50 }) }), R, { latency = 0 })
        Sim.act(w, { kind = "swing", target = 1 })
        while w.pending do Sim.step(w) end
        return 50 - w.zs[1].health, w.zs[1]
    end
    local blow = 0.35 * N.damage * 0.9 / 1.2
    T.near((struck(3.0)), blow * 5, 1e-6, "lying")
    local did, z = struck(0.7)
    T.near(did, blow, 1e-6, "half up: a standing blow")
    T.truthy(z.down <= 0 and z.stagger > 1, "up, and reeling")
    did, z = struck(4.9)
    T.near(did, blow, 1e-6, "just falling: a standing blow")
    T.truthy(z.down > 4 and z.stagger <= 0, "falling on")
end)

T.case("a floor blow takes the engine's first: one getting up, then a crawler, then the nearest", function()
    -- MeleeTargetComparator's order, whichever the blow was meant for: in reach and cone are one lying 0.8 off,
    -- a crawler 0.95 off and one getting up 1.1 off.
    local R = Rules.with("normal", DOWN)
    local lying = zed(0.8, 0, { downLeft = 3.0, health = 50 })
    local crawler = zed(0.95, 0.1, { crawling = true, health = 50, speed = 0, noticeIn = 5 })
    local rising = zed(1.1, 0, { downLeft = 1.5, health = 50 })
    local one = {}
    for k, v in pairs(axe) do one[k] = v end
    one.hits = 1
    local function first(...)
        local w = Sim.world(state({ ... }, nil, one), R, { latency = 0 })
        Sim.act(w, { kind = "swing", target = 1 })
        while w.pending do Sim.step(w) end
        local hit
        for i, z in ipairs(w.zs) do if z.health < 50 then hit = (hit or "") .. i end end
        return hit
    end
    T.eq(first(lying, crawler, rising), "3", "getting up first")
    T.eq(first(lying, crawler), "2", "then the crawler")
    T.eq(first(lying, zed(1.0, 0.1, { downLeft = 3.0, health = 50 })), "1", "then the nearest")
end)

T.case("a strike pressed before its standing zombie is in reach goes to one on the floor that is", function()
    -- The press looks for a standing zombie in reach and cone, then for one on the floor (calculateAttackVars):
    -- a swing timed for one still 1.9 tiles off, a crawler 0.9 off in the cone, is aimed at the crawler, and
    -- guards nothing; with the standing one 1.1 off it is not. An ambush waits: pressed, the standing
    -- one must be near enough in front (1.5 tiles: proneIgnore) to keep the press off the floor.
    local function pressed(d, kind)
        local w = Sim.world(state({ zed(d, 0, { speed = 0, lunge = 0 }), zed(0.8, 0.4, { crawling = true, speed = 0, noticeIn = 5 }) }), N, { latency = 0 })
        Sim.act(w, { kind = kind or "swing", target = 1 })
        return w
    end
    local w = pressed(1.9)
    T.truthy(w.pending.floor and w.me.guard == 0, "aimed at the crawler, no guard")
    T.truthy(not pressed(1.1).pending.floor, "a standing one in reach: aimed at it")
    w = Sim.world(state({ zed(2.2, 0), zed(0.8, 0.4, { crawling = true, speed = 0, noticeIn = 5 }) }), N, { latency = 0 })
    Sim.act(w, { kind = "ambush", target = 1, dur = 2 })
    local d
    while not w.pending do d = w.zs[1].d; Sim.step(w) end
    T.truthy(not w.pending.floor and d <= 1.5 + 1e-9, "the ambush waits until it is near in front")
    -- A shove that finds one at the feet and no standing one is a stomp.
    local feet = zed(0.4, 0, { downLeft = 3.0 })
    w = Sim.world(state({ zed(1.9, 0, { speed = 0, lunge = 0 }), feet }), N, { latency = 0 })
    Sim.act(w, { kind = "shove", target = 1 })
    T.eq(w.pending.kind, "stomp", "a shove, nobody standing in reach")
    w = Sim.world(state({ zed(1.0, 0, { speed = 0, lunge = 0 }), feet }), N, { latency = 0 })
    Sim.act(w, { kind = "shove", target = 1 })
    T.eq(w.pending.kind, "shove", "one standing in reach")
end)

T.case("a survivor under way as it starts a strike goes on a little first", function()
    -- Walking at 1.9 tiles/s as planning starts, it comes to a stand 0.14 s on (pinned): 0.266 tiles nearer
    -- the zombie 1.4 off. Sent but not under way for 0.2 s yet, it stands where it is.
    local R = Rules.with("normal", { moveStop = 0.14 })
    local function stands(extra)
        local me = { moving = true, vx = 1.9, vy = 0 }
        for k, v in pairs(extra or {}) do me[k] = v end
        local w = Sim.world(state({ zed(1.4, 0, { noticeIn = 5 }) }, me), R, { latency = 0 })
        Sim.act(w, { kind = "swing", target = 1 })
        return w.me.x
    end
    T.near(stands(), 1.9 * 0.14, 1e-9, "under way")
    T.near(stands({ stopIn = 0.05 }), 1.9 * 0.05, 1e-9, "all but there")
    T.near(stands({ goIn = 0.2 }), 0, 1e-9, "not yet")
    -- Setting off goes on where it had got: sent 0.3 s ago with 0.2 s to go, another way, it is under way in 0.2 s.
    local w = Sim.world(state({}, { moving = true, vx = 1.9, vy = 0, goIn = 0.2 }), R, { latency = 0 })
    Sim.act(w, { kind = "move", x = 0, y = 3, speed = 1.9, dur = 1 })
    T.near(w.me.go, 0.2, 1e-9, "the rest of setting off")
end)

T.case("a swing is open on a zombie until it is inside the weapon's MinRange", function()
    -- Free now, the engine answering within 0.04 s (normal): one 2 tiles off, lunging at 2.5 tiles/s, is inside the
    -- axe's 0.61 in 0.556 s: a swing is open on it, worth what it does at the edge of reach (0.35 of its health 1);
    -- one 0.65 off is inside in 0.016 s: none is, nor for a survivor whose melee delay runs 0.6 s yet.
    local function opening(d, me)
        local w = Sim.world(state({ zed(d, 0) }, me), N, { latency = 0 })
        return Sim.result(w, { opening = true }).opening
    end
    T.near(opening(2), 0.35 * N.damage, 1e-6, "coming")
    T.eq(opening(0.65), 0, "all but inside")
    T.eq(opening(2, { strikeIn = 0.6 }), 0, "not ready in time")
end)

T.case("a blow does not pass where sight is blocked", function()
    -- A tree's square on the diagonal between them: nothing the survivor strikes there is hit.
    local function blow(kind, sight)
        local st = state({ zed(0.8, 0, { speed = 0, lunge = 0 }) })
        st.sight = sight
        local out = Sim.play(st, { { kind = kind, target = 1 } }, { rules = N, horizon = 0.5 })
        return out.stun
    end
    local function blocked() return false end
    T.eq(blow("swing"), 1, "clear: struck")
    T.eq(blow("swing", blocked), 0, "blocked: not struck")
    T.eq(blow("shove", blocked), 0, "nor shoved")
end)

T.case("a zombie struck may be pushed out of the next blow's reach", function()
    -- Plans count on the next blow at a zombie reeling from one only if it lands wherever the first may have pushed it:
    -- at most hitPushMost (pinned at 0.1) farther than it is kept (hitPush pinned at none). Struck
    -- 1.05 tiles off it is at most 1.15 off: in the axe's 1.2 again. Struck 1.15 off, at most 1.25: not.
    -- (It does not lean as it reels here.)
    local R = Rules.with("normal", { hitPush = 0, hitPushMost = 0.1, hitReaction = 3 })
    local reel = Rules.facts.leans.hit
    local least, most = reel.least, reel.most
    reel.least, reel.most = { 0 }, { 0 }
    local function blows(d)
        local st = state({ zed(d, 0, { speed = 0, lunge = 0, health = 50 }) })
        return Sim.play(st, { { kind = "swing", target = 1 }, { kind = "swing", target = 1 } }, { rules = R, horizon = 2.2 }).stun
    end
    T.eq(blows(1.05), 2, "in reach wherever it was pushed")
    T.eq(blows(1.15), 1, "perhaps out of it")
    reel.least, reel.most = least, most
end)

T.case("the melee delay keeps the next strike waiting, a shove least after a swing", function()
    -- The two-handed attack sets a delay of 12, a shove 8, a stomp 5, in thirtieths of a second: a swing may
    -- follow a swing (0.95 s long) 0.4 s after it is over, at 1.35 s; a shove 2 thirtieths after it, at 1.0167 s;
    -- either follows a shove (0.82 of its 0.8333 s) 8 thirtieths after it, at 0.95 s.
    local shoveTime = 0.82 * 0.6667 / 0.8
    local function after(kind)
        local w = Sim.world(state({ zed(0.9, 0, { speed = 0, lunge = 0, health = 50 }) }), N, { latency = 0 })
        Sim.act(w, { kind = kind, target = 1 })
        return w
    end
    local w = after("swing")
    T.near(Sim.readyAt(w, "swing"), 0.95 + 12 / 30, 1e-9, "a swing after a swing")
    T.near(Sim.readyAt(w, "shove"), 0.95 + 2 / 30, 1e-9, "a shove after a swing")
    w = after("shove")
    T.near(Sim.readyAt(w, "swing"), shoveTime + 8 / 30, 1e-9, "a swing after a shove")
    T.near(Sim.readyAt(w, "shove"), shoveTime + 8 / 30, 1e-9, "a shove after a shove")
    -- Pressed meanwhile, it waits, and the survivor may still do something else.
    w = after("swing")
    while w.t < 1.0 - 1e-9 do Sim.step(w) end
    Sim.act(w, { kind = "swing", target = 1 })
    T.eq(w.pending, nil, "not pressed yet")
    T.truthy(Sim.isFree(w), "free meanwhile")
    while w.t < 1.4 - 1e-9 do Sim.step(w) end
    T.near(w.pending and w.pending.t or 0, 1.35 + Sim.timed(axe, N).hitAt, 1e-9, "pressed as it is over")
    T.truthy(not Sim.isFree(w), "committed then")
end)

T.case("a strike is pressed sooner on the way in, as the survivor goes on while it comes to a stand", function()
    -- Walking at 1.9 tiles/s at a zombie that stays 2 tiles off, the survivor goes on 0.14 s (pinned: 0.266 tiles): the
    -- axe's blow, pressed 1.1 + 0.266 tiles off, lands 1.1 off.
    local R = Rules.with("normal", { moveStop = 0.14, moveStart = 0 })
    local w = Sim.world(state({ zed(2, 0, { noticeIn = 10 }) }), R, { latency = 0 })
    Sim.act(w, { kind = "engage", target = 1, speed = 1.9 })
    while not w.pending do Sim.step(w) end
    T.near(2 - w.me.x, 1.2 - 0.05, 1e-6, "where it comes to a stand")
end)

T.case("turning round to go takes longer than going where one looks", function()
    -- Pinned: 0.1 s to get under way, 0.3 s when the way is more than 45 degrees off the look.
    local R = Rules.with("normal", { moveStart = 0.1, moveTurn = 0.3 })
    local function at(x, y)
        local w = Sim.world(state({}), R, { latency = 0 })
        Sim.act(w, { kind = "move", x = x, y = y, speed = 1.9, dur = 1 })
        return w.me.go
    end
    T.near(at(3, 0.5), 0.1, 1e-9, "ahead")
    T.near(at(-3, 0), 0.3, 1e-9, "behind")
end)

T.case("the guard covers only the front", function()
    -- Swinging at a zombie ahead: one 0.9 tiles behind lunges to 0.62 tiles in (0.9 - 0.62) / 2.5 =
    -- 0.112 s, starts a bite then and lands it at 0.6248 s, behind our back.
    local out = play(state({ zed(1.0, 0), zed(-0.9, 0) }), { { kind = "swing", target = 1 } }, L)
    T.truthy(out.bites >= 1, "bitten from behind")
    T.near(out.firstBite, 0.112 + LAND, 1e-6, "when")
end)

T.case("a strike turned on a biter behind lands nothing: its cone is around the look", function()
    -- The engine measures a blow's cone from where the survivor looks (getDotWithForwardDirection
    -- takes getLookVector: the body and twist, not the facing). A zombie 0.7 tiles behind
    -- starts a bite at once (landing at 0.5128 s). Turned to it, the look would close on it at
    -- 3.4 radians a second, coming 3.4 x 0.268 = 0.91 of pi radians round by the soonest the
    -- axe's blow lands: still 2.23 radians off, far outside its cone (acos 0.72 = 0.77); a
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
    -- 0.268 s (planning counts both). From 30 degrees off the look has come round by then;
    -- from 120 (2.094 radians) it is still 2.094 - 3.4 x 0.268 = 1.183 radians off at the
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
    -- the look is stomped, barefoot, by a survivor of Strength 5 with the middle roll: (0.85 + 0.2
    -- x 5) x 0.5 x 0.3 (an unskilled blow's level factor) x 1.5 (what a zombie takes) x 0.15 (the
    -- melee reduction), at 2 x 0.5 / 1.1 of it for how far off it lands; its feet toward us, the
    -- stomp's line (0.3 tiles) meets its spine (0.5 + 0.077 off, within 0.28), so its body. One 80
    -- degrees off is shoved at instead, which no zombie on the floor takes.
    local hands = { unarmed = true, range = 1.1, minRange = 0, swing = 0.83, damage = 0, hits = 1, angle = 0.5, endurance = 0.006 }
    local function at(deg)
        local a = math.rad(deg)
        return Sim.play(state({ zed(0.5 * math.cos(a), 0.5 * math.sin(a), { downLeft = 3.0 }) }, nil, hands),
            { { kind = "stomp", target = 1 } }, { rules = N })
    end
    T.near(at(45).damage, 1.85 * 0.5 * 0.3 * 1.5 * 0.15 * (2 * 0.5 / 1.1), 1e-6, "45 degrees off")
    T.eq(at(80).damage, 0, "80 degrees off")
end)

T.case("an ambush swings only once the look will have come round", function()
    -- A shambler 2.5 tiles straight behind lunges in at 2.5 tiles/s. The ambush turns the
    -- survivor to it as it is pressed, and the look follows standing idle at 4.7 radians a
    -- second. A blow pressed as the zombie arrives must land inside the axe's cone, so the
    -- look must be within acos 0.72 + 3.4 x 0.2683 = 1.679 radians of it at the press (turning
    -- at a strike's 3.4 until the soonest landing): from pi, not before 1.462 / 4.7 = 0.311 s.
    -- Pressed by the zombie's arrival alone (0.272 s), the look still 1.865 radians off, the
    -- blow would land outside the cone and the bite (started at 0.752 s, 0.62 tiles off)
    -- after the swing's guard. Waiting, the step from 0.4 s presses it (the zombie 1.5 tiles
    -- off), and the blow lands 0.04 + 0.31628 s later (the axe's 0.95 / 0.8913 of normal's
    -- 0.29674 to its blow), on target before the bite, the zombie (1.5 - 2.5 x 0.35628 =
    -- 0.609) having stopped to bite 0.62 tiles off.
    local out = play(state({ zed(-2.5, 0) }), { { kind = "ambush", target = 1, dur = 1.5 } }, L)
    T.near(out.damage, 0.35 * N.damage * 0.62 / 1.2, 1e-6, "the blow landed")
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
    -- where it has got to, 0.095 tiles on, not back where the step started, and where it goes on to as it comes
    -- to a stand (pinned: as in 0.14 s more).
    local walking = Sim.world(state({ zed(3, 0, { noticeIn = 10 }) }, { moving = true }), Rules.with("normal", { moveStop = 0.14 }), { latency = 0 })
    Sim.act(walking, { kind = "move", x = 3, y = 0, speed = 1.9, dur = 0.6 })
    walking.latency = 0.04
    Sim.act(walking, { kind = "swing", target = 1 }, 0.05)
    T.near(walking.me.x, 1.9 * (0.05 + 0.14), 1e-9, "stopped where it had got to")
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
    local R = Rules.with("doom", { swingMinReach = 0.5, rangeMargin = 0.05, timing = 0.1 })
    local prof = { range = 1.2, minRange = 0.61, swing = 0.95, hitAt = 0.19, hitEarly = 0.19, floorSwing = 1.0, floorHitAt = 0.3,
        shove = 0.7, shoveHitAt = 0.15, damage = 0.35, hits = 1, angle = 0.72 }
    local out = Sim.play(state({ zed(0.97, 0, { speed = 1.3, lunge = 2.7 }) }, nil, prof), { { kind = "swing", target = 1 } },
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
    -- lands soonest (0.268 s: 0.83). Measured coming on at 1.0 tiles/s at the slow end, it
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

T.case("no strike is timed for the arrival of a zombie that stands still biting", function()
    -- Its bite came off 0.5 s ago and runs on until 1.282 s; it stands 1.24 tiles off meanwhile, out of the press's 1.15
    -- (arena trace: a swing timed for its coming on missed it by a hand, still there). An ambush holds until it is over.
    local w = Sim.world(state({ zed(1.24, 0, { biteAt = 0.5, outcome = "success" }) }), N, { latency = 0 })
    Sim.act(w, { kind = "ambush", target = 1, dur = 2 })
    while not w.pending and w.t < 2 do
        Sim.step(w)
        T.truthy(not w.pending or w.zs[1].biteT0 == nil, "pressed only once its bite is over")
    end
    T.truthy(w.pending ~= nil, "pressed then")
end)

T.case("a blow at a zombie that reels out of reach counts only if it reaches it reeling on", function()
    -- 1.5 tiles off, its reeling over in 0.1 s at the soonest: lunging at 2.5 tiles/s it would be 0.86 off as the axe's
    -- blow lands (0.356 s). It may as well reel on (slowPace none): 1.5 is out of the axe's 1.2, however far it would have
    -- leaned lunging (0.5), so nothing is counted on. Lunging now, coming on at its slow end's 0.2 tiles/s, it is reached
    -- by its lean (1.43 against 1.2 + 0.5).
    local function damage(extra)
        local z = { staggerLeft = 0.1, staggerKind = "hit", lean = 0.5 }
        for k, v in pairs(extra or {}) do z[k] = v end
        return Sim.play(state({ zed(1.5, 0, z) }), { { kind = "swing", target = 1 } }, { rules = N, horizon = 0.5 }).damage
    end
    T.truthy(damage() > 0, "recovered for sure")
    T.eq(damage({ slowPace = 0 }), 0, "perhaps reeling on")
    T.truthy(damage({ staggerLeft = 0, slowPace = 0.2, slowLean = 0.5 }) > 0, "lunging now")
end)

T.case("a strike pressed on the way in counts on going on only once under way", function()
    -- Walking up to one 1.3 tiles off that stays (the axe's press: 1.15; going on 0.14 s at 1.9: 0.266 more): set off
    -- 0.3 s from now (pinned), the blow is pressed only then, not from where it stands.
    local R = Rules.with("normal", { moveStart = 0.3, moveStop = 0.14 })
    local w = Sim.world(state({ zed(1.3, 0, { noticeIn = 10 }) }), R, { latency = 0 })
    Sim.act(w, { kind = "engage", target = 1, speed = 1.9 })
    while not w.pending and w.t < 1 do Sim.step(w) end
    T.truthy(w.pending and w.pending.t - Sim.timed(axe, R).hitAt >= 0.3, "pressed under way")
    T.truthy(w.me.x > 0.2, "it went on as it stopped")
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
    -- front, it voids the bite. Its stagger (0.68 s, pinned) over by 0.9 s, the zombie (pushed to 1.5 tiles) lunges back
    -- at 2.5 tiles/s, starts its next bite 0.62 tiles off (0.04 s within its reach, pinned), 0.352 s later, and lands it
    -- at 1.252 + 0.5128 s.
    -- (The push pinned at 1.0 tile.)
    local out = Sim.play(state({ zed(0.5, 0, { biteAt = 0.3, outcome = "start" }) }),
        { { kind = "shove", target = 1 } }, { rules = Rules.with("normal", { shovePush = 1.0, shoveStagger = 0.68, biteNear = 0.04 }), stopOnBite = true })
    T.eq(out.stun, 1, "shoved")
    T.near(out.firstBite, 1.252 + LAND, 1e-6, "only the next bite lands")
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
    -- tiles, it is 1.025 off when a shove answered at once lands, at 0.15 s, and 0.925 when one
    -- answered at the latest does, at 0.19 s: inside the 1.1-tile reach. From 1.5 tiles it is at
    -- 1.125 and 1.025: in reach only if it is answered late, so not counted on; from 1.6 at 1.225 and 1.125: missed.
    local led = Sim.play(state({ zed(1.4, 0, fast) }), { { kind = "shove", target = 1 } }, { rules = N })
    T.eq(led.stun, 1, "pressed ahead of it")
    local may = Sim.play(state({ zed(1.5, 0, fast) }), { { kind = "shove", target = 1 } }, { rules = N })
    T.eq(may.stun, 0, "in reach only if answered late")
    local early = Sim.play(state({ zed(1.6, 0, fast) }), { { kind = "shove", target = 1 } }, { rules = N })
    T.eq(early.stun, 0, "pressed too early")
end)

T.case("a swing counts only if it reaches however soon it lands, as the zombie is then", function()
    -- A zombie stands 1.3 tiles off in an attack that has landed, over 1.2820 s after it started, and then
    -- lunges in at 2.5 tiles/s. The swing lands at 0.268 s at the soonest, 0.356 s at the latest.
    local function over(at)
        return Sim.play(state({ zed(1.3, 0, { biteAt = (0.3333 + 1.0) / 1.04 - at, outcome = "success" }) }),
            { { kind = "swing", target = 1 } }, { rules = L })
    end
    -- Over at 0.25 s, it is 1.3 - 0.018 x 2.5 = 1.255 off at the soonest, out of the axe's 1.2, though
    -- 1.3 - 0.106 x 2.5 = 1.035 at the latest: not counted on.
    T.eq(over(0.25).damage, 0, "in reach only if it lands late")
    -- Over at 0.05 s, it is 1.3 - 0.218 x 2.5 = 0.755 off at the soonest: hit either way.
    T.truthy(over(0.05).damage > 0, "in reach both times")
end)

T.case("a lunging zombie walks into the blow", function()
    -- Swinging at a fast zombie 1.0 tiles off: it lunges at 2.5 tiles/s and starts a bite 0.62
    -- tiles away (0.04 s within its reach) at 0.152 s, standing there; the blow lands at 0.36 s
    -- (0.04 latency and 0.316), and could have at 0.29 s, and stops the bite.
    local out = play(state({ zed(1.0, 0, { speed = 1.3 }) }), { { kind = "swing", target = 1 } }, L)
    T.near(out.damage, 0.35 * N.damage * 0.62 / 1.2, 1e-6, "hit")
    T.eq(out.bites, 0, "bites")
end)

T.case("a shambler walking in is met by an ambush swing", function()
    -- From 2.5 tiles it lunges at 2.5 tiles/s. The ambush swings the moment the soonest blow
    -- (0.27 s after the press) would find it 1.15 tiles off, the latest (0.36 s) not inside
    -- 0.45: at 0.272 s. The blow lands at 0.628 s with the zombie 0.93 tiles away (1.15 at
    -- the soonest, 0.54 s): inside 0.4-1.2 both times; it then reels (the median measured
    -- reaction). Exactly: pressed when 2.5 - 2.5 x tau less 2.5 x 0.26832 (the soonest blow,
    -- 0.95 / 0.8913 of 0.25 / 0.96 / 1.1 + 0.015 = 0.25174) comes to 1.15, the blow lands 0.04 +
    -- 0.31628 s later, with the zombie 1.15 + 2.5 x (0.26832 - 0.35628) = 0.9301 tiles off.
    local out = play(state({ zed(2.5, 0) }), { { kind = "ambush", target = 1, dur = 1.5 } })
    local k = 0.95 / 0.891304347826087
    T.near(out.damage, 0.35 * N.damage * (1.15 + 2.5 * (k * (0.25 / 0.96 / 1.1 + 0.015) - 0.04 - k * 0.29673913043478)) / 1.2, 1e-6,
        "damage")
    T.eq(out.bites, 0, "bites")
end)

-- The normal profile with a climb's lateness pinned near the measured median (Measured.climbLate).
local C = Rules.with("normal", { climbLate = 0.06, climbSoon = 0.06, handOff = 0.6 })

T.case("a climb goes by its clips from coming over the top", function()
    -- Over a fence: Zombie_ClimbWindowStart, 0.6667 s at 1.28, goes over into the next node as that blends in,
    -- 0.2 s before its end (0.3208 s). Zombie_ClimbWindowEnd, 3.2333 s at 0.8, is done after 4.0417 s, on the
    -- floor from a tenth of it (0.4042) until 0.66 (2.6675); it comes 0.7987 tiles in the first 0.49 of it (1.9804 s).
    -- All 0.06 s late here.
    local up = Rules.climbing({ kind = "fence", outcome = "success", started = false }, 0.1, C)
    T.near(up.over, 0.3208 - 0.1 + 4.0417 + 0.06, 1e-3, "still coming up: done")
    T.near(up.flop, 0.3208 - 0.1 + 0.4042 + 0.06, 1e-3, "... on the floor")
    T.near(up.come, 0.7987, 1e-3, "... all of its way to come")
    T.near(up.from, 0.3208 - 0.1, 1e-3, "... once it is over the top")
    T.near(up.by, 0.3208 - 0.1 + 1.9804, 1e-3, "... until")
    local over = Rules.climbing({ kind = "fence", outcome = "success", started = true }, 1.0, C)
    T.near(over.flop, 0.4042 + 0.06 - 1.0, 1e-3, "on the floor already")
    T.near(over.up, 2.6675 + 0.06 - 1.0, 1e-3, "until")
    T.near(over.come, 0.7987 * (1 - 1.0 / 1.9804), 1e-3, "some of its way to come")
    T.eq(over.check, nil, "its hand does not matter")
    -- Through a window a lunging one (Zombie_ClimbWindowLunge, 4.9667 s at 1.04: 4.7756) has its hand checked at
    -- 0.38 of it (1.8147 s), having come 1.4389 tiles by then.
    local lunge = Rules.climbing({ kind = "window", outcome = "lunge", started = true }, 0.5, C)
    T.near(lunge.check, 1.8147 + 0.06 - 0.5, 1e-3, "checked")
    T.near(lunge.come, 1.4389 * (1 - 0.5 / 1.8147), 1e-3, "the rest of its way by then")
    -- What becomes of one is not known: it may lunge, and is not counted on to lie on the floor.
    local any = Rules.climbing({ kind = "window", started = true }, 0.5, C)
    T.truthy(any.check ~= nil and any.flop == any.up, "it may lunge, and may never lie there")
end)

T.case("a lunging climber's hand reaches whoever is near as it comes down", function()
    -- Just come over a fence 3.0 tiles away, it is 3.0 - 1.4389 = 1.561 off when its hand is checked, 0.6 tiles
    -- ahead of it, at 1.947 s: within a tile of us. From 3.2 tiles it is 1.761 off: not.
    local function from(x)
        return Sim.play(state({ zed(x, 0, { climbs = Rules.climbing({ kind = "fence", outcome = "lunge", started = true }, 0, C) }) }),
            { { kind = "wait", dur = 3.0 } }, { rules = C, horizon = 3.0 })
    end
    T.truthy(from(3.0).lunge, "in reach")
    T.eq(from(3.2).lunge, false, "out of reach")
end)

T.case("a climber comes nearer once it is over the top", function()
    -- 0.12 s into coming up to the top of a fence (0.3208 s) it does not come nearer for 0.2 s; then 0.7987 tiles in
    -- 1.9804 s: 0.121 of them in the next 0.3 s.
    local w = Sim.world(state({ zed(3, 0, { climbs = Rules.climbing({ kind = "fence", outcome = "success", started = false }, 0.1208, C) }) }), C)
    Sim.step(w); Sim.step(w)
    T.near(w.zs[1].d, 3.0, 1e-6, "coming up")
    Sim.step(w); Sim.step(w); Sim.step(w)
    T.near(w.zs[1].d, 3.0 - 0.7987 / 1.9804 * 0.3, 1e-3, "over the top")
end)

T.case("a climber is struck on the floor where it lies, and not on its way over", function()
    local function at(t, started, dur)
        return Sim.play(state({ zed(1.0, 0, { climbs = Rules.climbing({ kind = "fence", outcome = "success", started = started }, t, C) }) }),
            { { kind = "swing", target = 1 } }, { rules = C })
    end
    -- 0.7 s after it came over it lies on the floor (from 0.464 s): the blow, 0.35 x 5 = 1.75 or more, kills it.
    T.eq(at(0.7, true).kills, 1, "lying")
    -- Coming up to the top it is out of any blow's way.
    T.eq(at(0.0, false).damage, 0, "on its way over")
    -- 2.8 s after, it stands up again (from 2.728 s): a standing blow, and it reels.
    local up = at(2.8, true)
    T.eq(up.kills, 0, "standing up: no floor blow")
    T.eq(up.stun, 1, "it reels")
end)

T.case("a climber struck as it lies is knocked down there", function()
    -- One of health 9 is struck 0.7 s after coming over, and lives: after its reaction (Zombie_OnKnees_ToFloorFront,
    -- 0.7667 s; traced, it lay 0.77 s after it began) it lies as one knocked down does, the measured median, and
    -- gets up. It is prone at once.
    local down, prone
    Sim.play(state({ zed(1.0, 0, { health = 9, climbs = Rules.climbing({ kind = "fence", outcome = "success", started = true }, 0.7, C) }) }),
        { { kind = "swing", target = 1 } }, { rules = C, watch = function(w)
            if not down and w.zs[1].down > 0 then down, prone = w.zs[1].down, Sim.prone(w, w.zs[1]) end
        end })
    T.near(down or 0, 0.7667 + N.downLie + N.downGetUp, 0.11, "its time down")
    T.eq(prone, true, "on the floor")
end)

T.case("a press that may or may not find its zombie on the floor is not counted on", function()
    -- A climber lies 1.0 tiles off, the survivor looking 87 degrees (1.518 radians) away: whether the press, within
    -- 0.04 s, aims the blow at the floor depends on how far the look has come round by then (a floor blow's cone is
    -- acos(0.72 / 1.5) = 1.07 radians): not at all, or, quickly, all the way. Aimed there it takes nobody, the
    -- zombie standing up 0.06 s on; so it is not counted on to hit it as it stands.
    local a = math.rad(87)
    local function swing(up)
        local climbs = { over = 0.3, flop = -1, up = up, by = -1, still = -1, come = 0, rest = 0 }
        return Sim.play(state({ zed(1.0, 0, { climbs = climbs }) }, { fx = 1, fy = 0, lx = math.cos(a), ly = math.sin(a) }),
            { { kind = "swing", target = 1 } }, { rules = L })
    end
    T.eq(swing(0.06).stun, 0, "lying at the press")
    -- Standing already, it is struck: the look has come 3.4 x 0.268 = 0.91 radians round by the soonest the blow
    -- lands, inside the axe's cone (1.518 - 0.91 = 0.61 < 0.767).
    T.eq(swing(-0.01).stun, 1, "standing at the press")
end)

T.case("a crawler's attack is decided where the survivor is then, though it changes its mind in that moment", function()
    -- Walking at 1.9 tiles/s toward a crawler 1.40 tiles off whose attack is decided 0.03 s on: it is 1.343 off then,
    -- out of its 1.3 tiles, though a move taken up 0.04 s late finds it 1.324 off.
    local R = Rules.with("normal", { latency = 0.04, jitter = 0 })
    local attack = { crawling = true, speed = 0.3, biteAt = R.crawlerReact - 0.03, outcome = "start" }
    local out = Sim.play(state({ zed(1.40, 0, attack) }, { moving = true, vx = 1.9, vy = 0 }),
        { { kind = "move", x = -5, y = 0, speed = 3.7 } }, { rules = R })
    T.eq(out.reels, 0, "it misses")
    -- 1.35 tiles off it is 1.293 off then: it takes hold.
    local near = Sim.play(state({ zed(1.35, 0, attack) }, { moving = true, vx = 1.9, vy = 0 }),
        { { kind = "move", x = -5, y = 0, speed = 3.7 } }, { rules = R })
    T.eq(near.reels, 1, "it takes hold")
end)

T.case("a survivor does not stride past a zombie at hand ahead of it", function()
    -- Sprinting at 4.6 tiles/s it covers 0.46 tiles in a 0.1 s step: one standing 0.33 tiles ahead, noticing nothing, is
    -- behind it by the step's end, but stops it as it gets under way.
    local out = Sim.play(state({ zed(0.33, 0, { noticeIn = 10 }) }, { moving = true, vx = 4.6, vy = 0 }),
        { { kind = "move", x = 20, y = 0, speed = 4.6 } }, { rules = N, horizon = 0.5 })
    T.eq(out.bumps, 1, "bumped")
end)

T.case("a survivor under way goes on while it changes its mind", function()
    -- Two moves the same way, the second taken up (0.04 s late) with the first still under way: as far as one.
    local function moved(plan)
        return Sim.play(state({ zed(20, 20) }), plan, { rules = N, horizon = 2.0 }).moved
    end
    local one = moved({ { kind = "move", x = 100, y = 0, speed = 3.7, dur = 2.0 } })
    local two = moved({ { kind = "move", x = 100, y = 0, speed = 3.7, dur = 1.0 }, { kind = "move", x = 100, y = 0, speed = 3.7, dur = 1.0 } })
    T.near(two, one, 1e-6, "no less")
end)

T.case("a floor blow counts only on one it takes however soon it lands", function()
    -- The engine takes a crawler before a zombie knocked down (MeleeTargetComparator). The blow lands 0.3 s after the
    -- press at the soonest, 0.54 s at the latest: a crawler 1.7 tiles off, coming at 1 tile/s, is 1.4 off then, out of
    -- the floor blow's 1.3 tiles, or where it stops to attack, 1.3, in it. Which of the two it takes is not known: neither is counted on.
    local prof = { range = 1.2, minRange = 0.61, swing = 0.95, hitAt = 0.4, hitEarly = 0.3, floorSwing = 1.0, floorHitAt = 0.5, floorHitEarly = 0.3,
        shove = 0.5, shoveHitAt = 0.2, damage = 0.35, angle = 0.72, hits = 1, delay = 0.4, floorDelay = 0.4, shoveDelay = 0.3 }
    local function kills(zeds)
        return Sim.play(state(zeds, nil, prof), { { kind = "swing", target = 1 } }, { rules = N, horizon = 0.8 }).kills
    end
    local lying, crawler = zed(0.9, 0, { downLeft = 3.0 }), zed(1.7, 0.1, { crawling = true, speed = 1.0 })
    T.eq(kills({ lying }), 1, "alone")
    T.eq(kills({ lying, crawler }), 0, "either may be taken")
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

-- The normal profile with a bump's readings pinned near the measured medians (Measured.bump, bumpStart, bumpPace, bumpStagger).
local B = Rules.with("normal", { latency = 0, jitter = 0, bumpStart = 0.04, bumpTime = 0.46, bumpPace = 2.9, bumpStagger = 2.1, moveStart = 0.12, moveTurn = 0.25 })
local RUN = { moving = true, vx = 3.7, vy = 0 }

-- A world of these, the survivor going to (x, 0) at `speed`, stepped until t.
local function goes(zeds, x, speed, me, t, opts)
    opts = opts or {}
    local w = Sim.world(state(zeds, me), opts.rules or B, { rng = opts.rng })
    Sim.act(w, { kind = "move", x = x, y = 0, speed = speed })
    while w.t < t - 1e-9 do Sim.step(w) end
    return w
end

T.case("a survivor on the run bumps a zombie it comes within the two bodies' widths of, which reels", function()
    -- The engine's rule (IsoMovingObject.separate): 0.24 and 0.3 tiles wide. Running at 3.7 tiles/s at an idle zombie
    -- 1.0 tiles ahead it is 0.63 off after 0.1 s and 0.26 after 0.2 s: bumped then. The zombie is out for 2.1 s; the
    -- survivor, busy for 0.46 s, goes on at 2.9 tiles/s: 0.74 + 2.9 x 0.46 = 2.074 tiles by 0.66 s, and then on to where
    -- it was going.
    local w = goes({ zed(1.0, 0, { noticeIn = 10 }) }, 6, 3.7, RUN, 0.2)
    T.eq(w.out.bumps, 1, "bumped")
    T.eq(w.out.falls, 0, "it does not fall")
    T.near(w.zs[1].stagger, 2.1, 0.11, "the zombie reels")
    T.near(w.me.free, 0.66, 1e-9, "busy until")
    while w.t < 0.6 - 1e-9 do Sim.step(w) end
    T.near(w.me.x, 0.74 + 2.9 * 0.4, 1e-6, "going on")
    while w.t < 0.9 - 1e-9 do Sim.step(w) end
    T.near(w.me.x, 2.074 + 3.7 * 0.24, 1e-6, "... and on to where it was going")
    T.eq(w.out.bumps, 1, "once")
    -- Whichever way it goes: past one 0.5 tiles behind it, not one 0.6 off.
    T.eq(goes({ zed(-0.5, 0, { noticeIn = 10 }) }, 6, 3.7, RUN, 0.1).out.bumps, 1, "behind it")
    T.eq(goes({ zed(-0.6, 0, { noticeIn = 10 }) }, 6, 3.7, RUN, 0.1).out.bumps, 0, "too far off")
end)

T.case("a walk bumps nobody and comes to a stand at one ahead", function()
    -- Walking at 1.9 tiles/s at one 1.0 ahead: 0.24 off after 0.4 s, within a body's width (0.3).
    local w = goes({ zed(1.0, 0, { noticeIn = 10 }) }, 6, 1.9, { moving = true, vx = 1.9, vy = 0 }, 0.6)
    T.eq(w.out.bumps, 0, "no bump")
    T.eq(w.me.moving, false, "at a stand")
    T.near(w.me.x, 0.76, 1e-6, "there")
end)

T.case("a bump ends the bite of the zombie, however near the survivor still is", function()
    -- A zombie 0.4 tiles behind has been biting for 0.1 s: its bite is decided 0.22 s on, in reach. Setting off at a
    -- run the survivor bumps it 0.04 s on, and it bites nobody; at a walk it is bitten.
    local function leaves(speed)
        return Sim.play(state({ zed(-0.4, 0, { biteAt = 0.1, outcome = "start" }) }), { { kind = "move", x = 1, y = 0, speed = speed } },
            { rules = B, horizon = 0.6 })
    end
    local run = leaves(3.7)
    T.eq(run.bites, 0, "bumped out of it")
    T.eq(run.bumps, 1, "bumped")
    T.eq(leaves(1.9).bites, 1, "at a walk it is bitten")
end)

T.case("a survivor going on from a bump goes as its body faces, and then where it was going", function()
    -- Facing a zombie 0.4 tiles ahead it sets off the other way: its body has hardly turned as it bumps it, 0.04 s on,
    -- so it goes on toward the zombie: 2.9 x 0.46 = 1.33 tiles that way.
    local w = goes({ zed(0.4, 0, { noticeIn = 10 }) }, -4, 3.7, nil, 0.5)
    T.eq(w.out.bumps, 1, "bumped")
    T.truthy(w.me.x > 1.2 and w.me.x < 1.4, "past it")
end)

T.case("sprinting into a zombie fells the survivor", function()
    -- At 4.6 tiles/s, 1.0 tiles off: 0.46 off after 0.12 s.
    local w = goes({ zed(1.0, 0, { noticeIn = 10 }) }, 6, 4.6, { moving = true, vx = 4.6, vy = 0 }, 0.2)
    T.eq(w.out.falls, 1, "it falls")
    T.eq(w.me.moving, false, "there")
    T.truthy(w.me.free > 1.0, "for a while")
end)

T.case("bumping another zombie soon after, the survivor may fall", function()
    -- Two zombies, 1.0 and 2.3 tiles ahead: the first bump, 0.2 s on, is free; going on at 2.9 tiles/s the survivor is
    -- 0.69 tiles off the second after 0.5 s and 0.40 after 0.6 s (then 0.9 off the first): that bump, within 1.5 s of
    -- the first, falls one time in 10 + 5 Fitness + 5 Strength - 3 = 17 (0.0588).
    local function two(rng, rules)
        return goes({ zed(1.0, 0, { noticeIn = 10 }), zed(2.3, 0, { noticeIn = 10 }) }, 6, 3.7, RUN, 0.7, { rng = rng, rules = rules }).out
    end
    local lucky = two(function() return 0.06 end)
    T.eq(lucky.bumps, 2, "both bumped")
    T.eq(lucky.falls, 0, "over the chance")
    T.eq(two(function() return 0.05 end).falls, 1, "under it")
    -- Doom counts on the dice going against the survivor.
    T.eq(two(nil, Rules.with("doom", { latency = 0, jitter = 0, bumpStart = 0, bumpPace = 2.9 })).falls, 1, "doom")
    -- Two within reach at once are bumped in turn, frame after frame, until it falls.
    local both = goes({ zed(1.0, 0.1, { noticeIn = 10 }), zed(1.2, -0.1, { noticeIn = 10 }) }, 6, 3.7, RUN, 0.4, { rng = function() return 0.99 end })
    T.eq(both.out.falls, 1, "between two")
    -- A second one 1.5 s or more after the first is as free as the first.
    local late = goes({ zed(1.0, 0, { noticeIn = 10 }) }, 6, 3.7, { moving = true, vx = 3.7, vy = 0, bumpFor = 1.4, bumps = 0 }, 0.2, { rng = function() return 0 end })
    T.eq(late.out.falls, 0, "1.6 s after the last")
    local soon = goes({ zed(1.0, 0, { noticeIn = 10 }) }, 6, 3.7, { moving = true, vx = 3.7, vy = 0, bumpFor = 1.2, bumps = 0 }, 0.2, { rng = function() return 0 end })
    T.eq(soon.out.falls, 1, "1.4 s after the last")
end)

T.case("a zombie reeling from a blow is not in the way; one staggering from a shove reels anew", function()
    local hit = goes({ zed(1.0, 0, { staggerLeft = 1.5, staggerKind = "hit" }) }, 6, 3.7, RUN, 0.3)
    T.eq(hit.out.bumps, 0, "run through")
    local shoved = goes({ zed(1.0, 0, { staggerLeft = 0.5, staggerKind = "shove" }) }, 6, 3.7, RUN, 0.2)
    T.eq(shoved.out.bumps, 1, "bumped")
    T.near(shoved.zs[1].stagger, 2.1, 0.11, "reeling anew")
end)

T.case("planning counts on a bump only well within its reach, and on a fall already near it", function()
    -- Rules with a 0.05 tile margin: one 0.52 tiles off, inside the 0.54 by less than that, is not counted on to be
    -- bumped; sprinting by it, it fells the survivor.
    local R = Rules.with("normal", { latency = 0, jitter = 0, rangeMargin = 0.05, bumpStart = 0.04 })
    local function by(speed)
        return Sim.play(state({ zed(0, 0.52, { noticeIn = 10 }) }, { moving = true, vx = speed, vy = 0 }), { { kind = "move", x = 6, y = 0, speed = speed } },
            { rules = R, horizon = 0.3 })
    end
    T.eq(by(3.7).bumps, 0, "not counted on")
    T.eq(by(4.6).falls, 1, "but a fall is")
end)

T.case("a survivor on its way goes back only once it has stopped and turned", function()
    -- Running east at 3.7 tiles/s it is sent west at 0.05 s: it goes on for 0.12 s (moveStop, pinned), to 3.7 x 0.17 =
    -- 0.629, and is under way west 0.4 s (moveBack, pinned) after it was sent: at 1.0 s it is at 0.629 - 3.7 x 0.55.
    -- Sent north, it goes there at once.
    local R = Rules.with("normal", { latency = 0.05, jitter = 0, moveStop = 0.12, moveBack = 0.4 })
    local function sent(x, y)
        local w = Sim.world(state({ zed(20, 20) }, RUN), R, { latency = 0.05 })
        Sim.act(w, { kind = "move", x = x, y = y, speed = 3.7 })
        while w.t < 1.0 - 1e-9 do Sim.step(w) end
        return w.me.x, w.me.y
    end
    local x = sent(-9, 0)
    T.near(x, 0.629 - 3.7 * 0.55, 1e-6, "back")
    local _, y = sent(0.185, 9)
    T.near(y, 3.7 * 0.95, 1e-6, "aside")
end)

T.case("a zombie passed between two moments is bumped too", function()
    -- Running past one 0.52 tiles aside, 0.185 ahead: 0.552 off both as the tenth of a second begins and as it ends,
    -- 0.52 in the middle of it.
    local w = goes({ zed(0.185, 0.52, { noticeIn = 10 }) }, 6, 3.7, RUN, 0.1, { rng = function() return 0.5 end })
    T.eq(w.out.bumps, 1, "bumped")
    T.eq(goes({ zed(0.185, 0.56, { noticeIn = 10 }) }, 6, 3.7, RUN, 0.1, { rng = function() return 0.5 end }).out.bumps, 0, "not so near")
end)

T.case("a survivor that may not run bumps nobody", function()
    local w = goes({ zed(1.0, 0, { noticeIn = 10 }) }, 6, 1.9, { moving = true, vx = 1.9, vy = 0, run = 1.9, sprint = 1.9 }, 0.6)
    T.eq(w.out.bumps, 0, "walking")
end)

T.case("a zombie stops to bite a moment after it has the survivor in reach, as near as its pace has brought it", function()
    -- Lunging at 2.5 tiles/s it stops 0.72 - 2.5 x 0.04 = 0.62 tiles off, a sprinter at 4.08 0.557; one that has not yet
    -- seen the survivor for half a second comes on, up to a body's width (0.3).
    local function stops(z)
        local w = Sim.world(state({ zed(1.5, 0, z) }), L)
        while w.t < 0.5 - 1e-9 do Sim.step(w) end
        return w.zs[1]
    end
    T.near(stops({}).d, 0.62, 1e-6, "lunging")
    T.truthy(stops({}).biteT0 ~= nil, "biting")
    T.near(stops({}).biteT0, (1.5 - 0.62) / 2.5, 1e-6, "since")
    T.near(stops({ speed = 4.08, lunge = 4.08 }).d, 0.72 - 4.08 * 0.04, 1e-6, "a sprinter")
    T.near(stops({ seen = -1, speed = 4.08, lunge = 4.08 }).d, 0.3, 1e-6, "not yet seen for long")
end)

T.case("a zombie at a runner's heels bites as it comes within reach of it", function()
    -- 0.7 tiles behind a survivor running at 3.7 tiles/s, a sprinter (4.08) has it within its 0.72 tiles at once: it
    -- stops to bite, and the bite, decided 0.3205 s on, finds it 0.7 + 3.7 x 0.32 = 1.9 tiles off.
    local w = goes({ zed(-0.7, 0, { speed = 4.08, lunge = 4.08 }) }, 20, 3.7, RUN, 0.1)
    T.truthy(w.zs[1].biteT0 ~= nil, "biting")
    while w.t < 0.5 do Sim.step(w) end
    T.eq(w.zs[1].outcome, "fail", "in vain")
end)

T.case("the chance of a fall is the engine's", function()
    -- 10 and the levels of Fitness and Strength, less 2 a level drunk; clumsy 5 less, graceful 5 more, very underweight
    -- and obese 8 less, underweight and overweight 4 less, and a twentieth of the belly's pain over 20; less 3 for every
    -- bump in a row; one in that many, one in one at the most.
    T.eq(Rules.bumpBase({ fitness = 5, strength = 5 }), 20, "average")
    T.eq(Rules.bumpBase({ fitness = 2, strength = 2, clumsy = true, drunk = 1 }), 7, "clumsy and drunk")
    T.eq(Rules.bumpBase({ fitness = 8, strength = 8, graceful = true, overweight = true }), 27, "graceful, overweight")
    T.eq(Rules.bumpBase({ fitness = 5, strength = 5, bellyPain = 70 }), 17, "in pain: 20 - 2.5, whole")
    T.near(Rules.bumpFall(20, 1), 1 / 17, 1e-9, "the second in a row")
    T.near(Rules.bumpFall(20, 2), 1 / 14, 1e-9, "the third")
    T.eq(Rules.bumpFall(3, 1), 1, "at the most")
    T.near(Rules.bumpFall(200, 1), 1 / 80, 1e-9, "at the least")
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

T.case("a crawler's attack may come off until the latest it is decided, as a plan has it", function()
    -- Walking at 1.9 tiles/s toward a crawler 1.40 tiles off whose attack is decided 0.03 s on, or up to 0.07 s later:
    -- it is 1.343 off at first, out of its 1.3 tiles, and 1.21 off at the latest: counted as taking hold. Were it never
    -- later, it would not.
    local function walks(late)
        local R = Rules.with("normal", { latency = 0, jitter = 0, crawlerReact = 0.85, crawlerReactLate = 0.85 + late })
        return Sim.play(state({ zed(1.40, 0, { crawling = true, speed = 0.3, biteAt = 0.82, outcome = "start" }) }, { moving = true, vx = 1.9, vy = 0 }),
            { { kind = "move", x = 1.0, y = 0, speed = 1.9 } }, { rules = R, horizon = 0.3 }).reels
    end
    T.eq(walks(0.07), 1, "in reach at the latest")
    T.eq(walks(0), 0, "out of reach as it is decided")
end)

T.case("a survivor coming to a stand is where it has got to as an attack is decided", function()
    -- Walking at 1.9 tiles/s toward a crawler 1.42 tiles off, it holds, answered 0.04 s on, and comes to a stand 0.12 s
    -- later, 0.304 tiles nearer. An attack decided at 0.054 s finds it 1.42 - 1.9 x 0.054 = 1.317 off, out of its 1.3
    -- tiles; one decided at 0.2 s, 1.116 off.
    local R = Rules.with("normal", { latency = 0.04, jitter = 0, moveStop = 0.12, crawlerReact = 0.85, crawlerReactLate = 0.85 })
    local function holds(decided)
        return Sim.play(state({ zed(1.42, 0, { crawling = true, speed = 0.3, biteAt = 0.85 - decided, outcome = "start" }) }, { moving = true, vx = 1.9, vy = 0 }),
            { { kind = "wait", dur = 0.2 } }, { rules = R, horizon = 0.3 }).reels
    end
    T.eq(holds(0.054), 0, "on its way")
    T.eq(holds(0.2), 1, "come to a stand")
    -- 0.11 s on, in the next moment, it is 1.42 - 1.9 x 0.11 = 1.211 off: in reach; from 1.52, 1.311: not.
    local function from(x)
        return Sim.play(state({ zed(x, 0, { crawling = true, speed = 0.3, biteAt = 0.85 - 0.11, outcome = "start" }) }, { moving = true, vx = 1.9, vy = 0 }),
            { { kind = "wait", dur = 0.2 } }, { rules = R, horizon = 0.3 }).reels
    end
    T.eq(from(1.42), 1, "near enough by then")
    T.eq(from(1.52), 0, "not yet")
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

-- How a zombie on the floor lies (GameFacts.poses, from the game's clips), in tiles (the clip's 1.5
-- times): on its back its head is 0.466 ahead of its own place, its spine 0.077, its calves 0.352
-- behind (0.093 and 0.123 to the sides), its feet 0.657. A floor blow's line reaches the weapon's
-- length and 0.5 more, in tenths; the first bone within 0.28 (head, spine), 0.13 (calves) or 0.23
-- (feet) of one of its points is hit.
T.case("a floor blow lands on the head, the body or the legs as the line meets them", function()
    local function part(d, hx, hy, length) return Rules.floorPart("back", hx, hy, d, 0, 1, 0, length) end
    -- With a 0.4 long weapon (the line 0.9), its feet toward us: at 0.8 the spine is at 0.877, in
    -- reach; at 1.15 at 1.227, 0.327 past the line's end, and the calves at 0.798 are met; at 1.75
    -- the calves are at 1.398 and the feet at 1.093, 0.193 past its end.
    T.eq(part(0.8, 1, 0, 0.4), "body", "feet first, near")
    T.eq(part(1.15, 1, 0, 0.4), "legs", "feet first, farther")
    T.eq(part(1.75, 1, 0, 0.4), "legs", "feet first, the feet")
    T.eq(part(2.0, 1, 0, 0.4), nil, "feet first, out of reach")
    -- Very near, the head comes into reach past the body: at 0.6 it is at 1.066, 0.166 past it.
    T.eq(part(0.6, 1, 0, 0.4), "head", "feet first, close")
    -- Its head toward us, it is met first, from as far as 0.9 + 0.28 + 0.466.
    T.eq(part(1.15, -1, 0, 0.4), "head", "head first")
    T.eq(part(1.6, -1, 0, 0.4), "head", "head first, far")
    -- Lying across our line, the head is 0.466 to the side: the body.
    T.eq(part(1.0, 0, 1, 0.4), "body", "from the side")
    -- A stomp's line is 0.3: its feet toward us, the spine is met at 0.45 (0.527, 0.227 past its
    -- end), not at 0.55; from the head's side the head is.
    T.eq(part(0.45, 1, 0, nil), "body", "a stomp, feet first")
    T.eq(part(0.55, -1, 0, nil), "head", "a stomp, head first")
end)

T.case("a floor blow does what the part it hits takes, its clothes and the blows before it", function()
    -- The axe's blow at 0.8 tiles of its 1.2 reach does 0.35 x 0.8 / 1.2 (Rules.rangeDel over the
    -- profile's own MaxRange) times N.damage (the share a kill takes), times the floor bonus.
    -- A crawler faces the survivor, its head to the blow, which triples it; a zombie knocked down
    -- by us lies with its feet to us: its body at 0.8, its legs (a twentieth) at 1.15.
    local w = Sim.world(state({ zed(0.8, 0, { crawling = true }), zed(3, 0, { noticeIn = 20 }) }), N, { horizon = 1 })
    local blow = 0.35 * N.damage * (0.8 / 1.2) * N.floorBonus
    T.near(Sim.floorBlow(w, w.zs[1], 0.8), blow * 3, 1e-9, "a crawler")
    local function lying(extra)
        local z = zed(0.8, 0, { downLeft = 2 })
        for k, v in pairs(extra or {}) do z[k] = v end
        return Sim.world(state({ z }), N, { horizon = 1 })
    end
    local l = lying()
    T.near(Sim.floorBlow(l, l.zs[1], 0.8), blow, 1e-9, "a zombie lying down")
    T.near(Sim.floorBlow(l, l.zs[1], 1.15), 0.35 * N.damage * (1.15 / 1.2) * N.floorBonus * 0.05, 1e-9, "its legs")
    -- Its clothes let 70 percent of a blow through to its body; three blows before this one, it is
    -- the fourth it takes: (4 - 2) x 1.5 times as much.
    local dressed = lying({ takes = 0.7, hits = 3 })
    T.near(Sim.floorBlow(dressed, dressed.zs[1], 0.8), blow * 0.7 * 3, 1e-9, "dressed, its fourth blow")
    -- Lying head toward us, 1.15 off: the head, and its clothes let 40 percent through there.
    local toward = lying({ pose = "back", hx = -1, hy = 0, takesHead = 0.4 })
    T.near(Sim.floorBlow(toward, toward.zs[1], 1.15), 0.35 * N.damage * (1.15 / 1.2) * N.floorBonus * 3 * 0.4, 1e-9, "its head")
end)

T.case("a floor blow is pressed from where it meets the head or the body", function()
    -- The axe reaches a zombie on the floor from 1.2 less the margin and 0.1 more: 1.3 under normal
    -- (no margin). Feet toward us, its spine is met from 0.9 + 0.28 - 0.077 = 1.103; head toward
    -- us, its head from 0.9 + 0.28 + 0.466, so the axe's reach; across our line, its spine (0.077
    -- to the side) from 0.9 + sqrt(0.28^2 - 0.077^2) = 1.169. A crawler coming at us shows its head.
    local prof = Sim.timed({ range = 1.2, minRange = 0.61, damage = 0.35, angle = 0.72, length = 0.4, weaponType = "2handed" }, N)
    T.near(Sim.floorReachOf(prof, N, { down = 1 }, 1, 0), 1.1026, 1e-3, "knocked down by us")
    T.near(Sim.floorReachOf(prof, N, { down = 1, pose = "back", hx = -1, hy = 0 }, 1, 0), 1.3, 1e-9, "head toward us")
    T.near(Sim.floorReachOf(prof, N, { down = 1, pose = "back", hx = 0, hy = 1 }, 1, 0), 0.9 + math.sqrt(0.28 * 0.28 - 0.0774 * 0.0774), 1e-3, "across")
    T.near(Sim.floorReachOf(prof, N, { crawling = true }, 1, 0), 1.3, 1e-9, "a crawler")
end)

T.case("the engine's count of blows: from the fourth, each does (how many less two) times one and a half", function()
    T.eq(Rules.hitWeight(1), 1, "the first")
    T.eq(Rules.hitWeight(3), 1, "the third")
    T.eq(Rules.hitWeight(4), 3, "the fourth")
    T.eq(Rules.hitWeight(5), 4.5, "the fifth")
    T.eq(Rules.hitWeight(6), 6, "the sixth")
    -- A zombie of health 1.9 at 0.25 a blow: 3 x 0.25 = 0.75, the fourth 0.75 more (1.5), the fifth
    -- 1.125: five blows. Two taken already, this one's the third: 0.25, 0.75 (the fourth), 1.125
    -- (the fifth) = 2.125: three.
    T.eq(Rules.blowsToKill(1.9, 0.25), 5, "fresh")
    T.eq(Rules.blowsToKill(1.9, 0.25, 2), 3, "two taken")
    T.eq(Rules.blowsToKill(1.9, 0), 1e9, "never")
    T.eq(Rules.blowsToKill(0, 0), 0, "already dead")
    -- Three plain hits, then 1.5 times the integers 2 through 999.
    local damage = 1 / 1048576
    local total = (3 + 1.5 * (999 * 1000 / 2 - 1)) * damage
    T.eq(Rules.blowsToKill(total, damage), 1001, "last hit meets health")
    T.eq(Rules.blowsToKill(total + damage, damage), 1002, "one further hit")
end)

T.case("standing blows on one zombie add up as the engine counts them", function()
    -- Swings at 1.0 tiles of the axe's 1.2 reach do 0.35 x 1.0 / 1.2 x N.damage each, the fourth
    -- three times that: a zombie that took three already loses three times a first blow's.
    local function after(hits)
        local st = state({ zed(1.0, 0, { noticeIn = 20, health = 5, hits = hits }) })
        return Sim.play(st, { { kind = "swing", target = 1 } }, { rules = N, horizon = 1 }).damage
    end
    T.near(after(0), 0.35 * N.damage / 1.2, 1e-9, "the first")
    T.near(after(3), 3 * 0.35 * N.damage / 1.2, 1e-9, "the fourth")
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

T.case("a weapon blow's critical chance is the engine's, and one rolled knocks the zombie down", function()
    -- IsoPlayer.calculateCritChance: an axe's 20 percent less a fifth (a press that is not held) is 16; 3 more a level
    -- (5: 31), less 5 a level of the endurance and heavy-load moodles and 1.3 of the panic one (1, 1, 2: 18.4), whole
    -- percents, 10 at the least; a two-hander in one hand first loses a third (13.33 x 0.8 = 10.7); tough zombies
    -- take 6 off, fragile ones add 6.
    T.near(Rules.critChance(20), 0.16, 1e-9, "unskilled")
    T.near(Rules.critChance(20, { weaponLevel = 5 }), 0.31, 1e-9, "level 5")
    T.near(Rules.critChance(20, { weaponLevel = 5, endurance = 1, heavy = 1, panic = 2 }), 0.18, 1e-9, "tired, loaded, panicked")
    T.near(Rules.critChance(40, { oneHandedTwoHander = true }), 0.21, 1e-9, "a bat in one hand: 26.67 x 0.8")
    T.near(Rules.critChance(20, nil, 3), 0.22, 1e-9, "fragile zombies")
    T.near(Rules.critChance(5), 0.1, 1e-9, "at the least")
    -- Rolled (the arena's dice), under normal luck: twice the formula's damage at the least, and it falls.
    local prof = {}
    for k, v in pairs(axe) do prof[k] = v end
    prof.crit = 1
    local w = Sim.world(state({ zed(0.9, 0, { speed = 0, lunge = 0, health = 50 }) }, nil, prof), N, { latency = 0, rng = function() return 0.5 end })
    Sim.act(w, { kind = "swing", target = 1 })
    while w.pending do Sim.step(w) end
    T.near(50 - w.zs[1].health, 2 * 0.35 * 0.9 / 1.2, 1e-6, "twice as much")
    T.truthy(w.zs[1].down > N.downFall, "knocked down")
    -- Planning has no dice: nothing is knocked down, and a blow does the measured share.
    w = Sim.world(state({ zed(0.9, 0, { speed = 0, lunge = 0, health = 50 }) }, nil, prof), N, { latency = 0 })
    Sim.act(w, { kind = "swing", target = 1 })
    while w.pending do Sim.step(w) end
    T.near(50 - w.zs[1].health, 0.35 * N.damage * 0.9 / 1.2, 1e-6, "planned")
    T.truthy(w.zs[1].down <= 0, "planned: still up")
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

T.case("a bite that can no longer be answered as a plan ends is the plan's, though it lands after it", function()
    -- A zombie 0.6 tiles behind starts its bite at once: it is decided 0.3205 s on and lands at 0.5128 s. Looking
    -- ahead, the survivor could guard against it only once it is free, answered (0.04 s) and turned from pi radians
    -- off to acos(0.7) = 0.7954 at 3.4 a second (0.690 s), or be out of its 0.72 tiles once it is free, answered, under
    -- way (0.12 s) and 0.12 tiles off at 3.7 a second (0.032 s), by when the bite is decided (0.192 s before it lands).
    local A = Rules.with("normal", { latency = 0.04, jitter = 0, moveStart = 0.12, turnRate = 3.4, turnIdleRate = 4.7, idleWait = 0,
        idleWaitAbout = 0, biteLate = 0 })
    local function ends(x, me, at, plan, rules)
        return Sim.play(state({ zed(x, 0) }, me), plan or {}, { rules = rules or A, horizon = at })
    end
    -- Free 0.3 s after the plan ends, 0.2128 s before the bite lands: no answer comes in time.
    local late = ends(-0.6, { busy = 0.6 }, 0.3)
    T.eq(late.bites, 1, "too late for anything")
    T.near(late.firstBite, LAND, 1e-6, "when")
    -- Free as the plan ends, 0.4128 s before it: out of its reach in 0.04 + 0.12 + 0.032 + 0.192 = 0.385 s.
    T.eq(ends(-0.6, { busy = 0.1 }, 0.1).bites, 0, "a way out")
    -- In front, a strike of its own guards it; one it has free for in 0.3 s comes too late.
    T.eq(ends(0.6, { busy = 0.6, guard = 0.6 }, 0.3).bites, 0, "guarded")
    T.eq(ends(0.6, { busy = 0.6 }, 0.3).bites, 1, "unguarded")
    -- On the move it goes on: under way 0.16 s on, it is 0.6 + 3.7 x 0.1605 = 1.19 tiles off as the bite is decided; not
    -- until 0.44 s, it is bitten where it stood, though on the move.
    local run = { { kind = "move", x = 20, y = 0, speed = 3.7 } }
    T.eq(ends(-0.6, {}, 0.1, run).bites, 0, "away in time")
    T.eq(ends(-0.6, {}, 0.1, run, Rules.with("normal", { latency = 0.04, jitter = 0, moveStart = 0.4, turnRate = 3.4, biteLate = 0 })).bites, 1,
        "has only set off")
    -- Nothing else of that time counts: the axe's blow lands at 0.356 s, after the plan.
    local blow = Sim.play(state({ zed(1.0, 0, { noticeIn = 9 }), zed(-0.6, 0, { biteAt = 0.1, outcome = "start" }) }), { { kind = "swing", target = 1 } },
        { rules = A, horizon = 0.2 })
    T.eq(blow.bites, 1, "bitten from behind")
    T.eq(blow.damage, 0, "no blow landed in the plan")
end)

T.case("a lunging climber's hand reaches one that has only just set off", function()
    -- 1.8 s after it came over the fence its hand is checked 1.8873 + 0.06 - 1.8 = 0.147 s from now, 0.067 tiles nearer
    -- by then (the rest of its 1.4389): from 1.628 tiles it reaches 1.6 (0.6 and 1.0) of a survivor still there, or not
    -- under way until 0.2 s from now; not of one 3.7 x 0.147 = 0.54 tiles farther away.
    local function reached(me)
        return Sim.result(Sim.world(state({ zed(1.628, 0, { climbs = Rules.climbing({ kind = "fence", outcome = "lunge", started = true }, 1.8, C) }) }, me), C)).lunge
    end
    T.eq(reached({}), true, "standing")
    T.eq(reached({ moving = true, vx = -3.7, vy = 0 }), false, "on its way")
    T.eq(reached({ moving = true, vx = -3.7, vy = 0, goIn = 0.2 }), true, "setting off")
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
    -- (Its head no nearer as it bites: within the axe's MinRange the swing would be a shove.)
    local R = Rules.with("normal", { guardDot = 2, biteLeanMost = { start = 0, success = 0 } })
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
    -- One 0.2 s under way lands at 0.3128 s, before the blow would: the survivor reels, and the blow never lands.
    local cutShort = Sim.play(state({ biting(0.2) }), { { kind = "swing", target = 1 } }, { rules = R, horizon = 1 })
    T.eq(cutShort.bites, 1, "bitten before the blow")
    T.eq(cutShort.kills, 0, "the strike is cut short")
    -- A crawler's attack that takes hold before the blow cuts the strike short: it lands nothing.
    local W = Rules.with("normal", { crawlerWound = 0, crawlerAgain = 2.2, crawlerReact = 0.85, crawlerReel = 1.7 })
    local cut = Sim.play(state({ zed(0.9, 0, { crawling = true, speed = 0.35, seen = 2, biteAt = 0.85 - 1 / 12, outcome = "start" }) }),
        { { kind = "swing", target = 1 } }, { rules = W })
    T.eq(cut.reels, 1, "reeling")
    T.eq(cut.damage, 0, "the strike was cut short")
end)

-- Standing on a zombie on the floor (ZombieOnGroundState: Rules.pinReach). Its bones are GameFacts.poses' times the
-- model's scale, 1.5: on its back with its head along +x, its spine 0.0516 x 1.5 = 0.077 tiles ahead of where it lies,
-- its head 0.466, its calves 0.35 behind and 0.09 to 0.12 to the side. The survivor's step is the line from where it
-- stands to 0.3 tiles ahead along its facing; it stands on a bone it brings within the bone's reach (spine 0.32, calves
-- 0.18, head 0.28).
T.case("the survivor stands on a zombie on the floor where its step meets the spine, a calf or the head", function()
    local me = { x = 0, y = 0, fx = 1, fy = 0 }
    T.truthy(Sim.standsOn(D, me, { x = 0.15, y = 0 }), "on its spine: 0.003 tiles off it")
    T.truthy(not Sim.standsOn(D, me, { x = 1.0, y = 0 }), "a tile short: its calves 0.35 beyond the step")
    T.truthy(not Sim.standsOn(D, { x = 0, y = 0, fx = -1, fy = 0 }, { x = 0.8, y = 0 }), "facing away from it")
end)

T.case("stood on, it lies on; stepped off, it is up as soon as its timer allows", function()
    -- 0.3 s of lying left. Stood on for five seconds, it lies on; one a tile and a half off gets up after its 0.3 s.
    local function world(x, R)
        return Sim.world(state({ zed(x, 0, { downLeft = R.downGetUp + 0.3, health = 50 }) }), R, { latency = 0 })
    end
    local w = world(0.15, D)
    while w.t < 5 do Sim.step(w) end
    T.truthy(w.zs[1].down > D.downGetUp, "still lying after five seconds: " .. w.zs[1].down)
    local free = world(1.5, D)
    while free.t < 0.5 do Sim.step(free) end
    T.truthy(free.zs[1].down < D.downGetUp, "left alone, it gets up")
    -- Stepped off, at the worst it gets up at once (within a step); in the usual case a quarter of the least and most
    -- a timer starts at together, (1.0 + 2.967) / 4 = 0.99 s.
    w.me.x = -2
    local t0 = w.t
    while w.t < t0 + 0.15 do Sim.step(w) end
    T.truthy(w.zs[1].down < D.downGetUp, "at the worst, up at once")
    T.near(N.offRise, (1.0 + 89 / 30) / 4, 1e-6, "the usual wait")
    local n = world(0.15, N)
    while n.t < 5 do Sim.step(n) end
    n.me.x = -2
    t0 = n.t
    while n.t < t0 + 0.85 do Sim.step(n) end
    T.truthy(n.zs[1].down > N.downGetUp, "usually still lying 0.85 s after")
    while n.t < t0 + 1.15 do Sim.step(n) end
    T.truthy(n.zs[1].down < N.downGetUp, "and up by 1.15 s")
end)

T.case("close combat may step onto one knocked down and strike it there", function()
    local st = state({ zed(1.5, 0, { downLeft = D.downGetUp + 2, down = true, state = "ZombieOnGroundState", health = 1 }) }, nil,
        { unarmed = true, range = 0.6, minRange = 0, swing = 0.4, damage = 0.1, hits = 1, angle = 0.72 })
    local found
    for _, plan in ipairs(Brain.candidates(st, { rules = D })) do
        if plan[1].pin == 1 then found = plan end
    end
    T.truthy(found, "a step onto it")
    T.eq(found[2].kind, "stomp", "then a stomp")
    T.near(found[1].x, 1.5 - D.pinAhead / 2, 1e-6, "half a step's reach short of it")
end)

T.case("standing on one on the floor, close combat strikes it rather than waiting on it", function()
    -- Run p19: bare-handed, the survivor on a downed shambler 0.04 tiles behind it, nothing else about. Waiting changes
    -- nothing but its timer, which standing on it keeps from running out; the plan that waits first and strikes after
    -- counts the strike pressed as it waits, which the game never does, so a plan that begins with waiting is never
    -- carried through. Close combat must face it and strike.
    local st = state({ zed(-0.04, 0.02, { downLeft = D.downGetUp + 0.9, down = true, state = "ZombieOnGroundState", health = 1.81, speed = 0.74, seen = 2.5 }) },
        { fx = 0.93, fy = -0.37, lx = 0.93, ly = -0.37 },
        { unarmed = true, range = 1.1, maxRange = 1.1, minRange = 0, swing = 0.86, damage = 0, hits = 1, angle = 0.5 })
    local plan = Brain.choose(st, { rules = D, mode = "fight" })
    T.truthy(plan[1].kind ~= "wait", "it does not wait first: " .. plan[1].kind)
end)
