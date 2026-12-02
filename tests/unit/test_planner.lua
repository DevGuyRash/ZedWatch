local T = require "helper"
local Model = require "ZedWatch/Model"
local Threat = require "ZedWatch/Threat"
local Combat = require "ZedWatch/Combat"
local Planner = require "ZedWatch/Planner"

-- The one decision (Planner.decide). Expected choices follow from the objective (docs/direction.md): never bitten, and
-- within that what threatens removed soonest at the least cost; and from the paces: a walk 1.9, a jog 3.7, a sprint
-- 4.6 tiles/s; a shambler about 0.6, a fast one 1.3, a sprinter 4.1.

local me = { x = 0.5, y = 0.5, z = 0, fx = 1, fy = 0, endurance = 1 }
local axe = { range = 1.2, minRange = 0.61, swing = 0.95, damage = 0.35, hits = 2, angle = 0.72, endurance = 0.01, weaponType = "2handed" }

local function summaryFor(zeds)
    for _, z in ipairs(zeds) do
        local dx, dy = z.x - me.x, z.y - me.y
        z.dist = math.sqrt(dx * dx + dy * dy)
    end
    return Threat.assess({ t = 0, me = me, zeds = zeds }, Model.new(), Threat.newMemory())
end

local function decide(world, zeds, extra, view)
    local v = { me = me, summary = summaryFor(zeds), prof = axe, level = Combat.WINNABLE, walk = 1.9, run = 3.7, sprint = 4.6 }
    for k, val in pairs(view or {}) do v[k] = val end
    local ctx = { view = v, world = world, interval = 0.8, sprint = true }
    for k, val in pairs(extra or {}) do ctx[k] = val end
    return Planner.decide(ctx)
end

local function pursuer(id, x, y, class) return T.zed(id, x, y, class, { targetsMe = true, seen = 1 }) end
local leaving = { level = Combat.NEVER }

T.case("a lone shambler is fought: safe at the worst, and it removes it", function()
    local c = decide(T.world(), { pursuer(1, 6.5, 0.5, Model.SHAMBLER) })
    T.eq(c.kind, "fight", "kind")
    T.truthy(c.safe, "safe")
    T.eq(c.normal.kills, 1, "it usually kills it")
end)

T.case("with fighting off it leaves instead: away, and at no more than a walk", function()
    local c = decide(T.world(), { pursuer(1, 6.5, 0.5, Model.SHAMBLER) }, nil, leaving)
    T.eq(c.kind, "go", "kind")
    T.truthy(c.safe, "safe")
    T.eq(c.gait, "walk", "a shambler is outwalked")
    T.truthy(c.x < me.x, "away from it, to=(" .. c.x .. "," .. c.y .. ")")
end)

T.case("a way that loses a pursuer beats one that only keeps ahead of it", function()
    -- Walking at 1.25 tiles/s (a load), a fast shambler at 1.3 closes at 0.05 a second: 170 s to come the 8.5 tiles, safe
    -- within the planner's 30 s horizon at the worst, but it is never shaken off. At a jog (3.7) it falls ever farther
    -- behind and is lost (Rollout's `lost`): the jog is taken, though a walk costs less.
    local c = decide(T.world(), { pursuer(1, 9.5, 0.5, Model.FAST) }, nil, { level = Combat.NEVER, walk = 1.25 })
    T.eq(c.gait, "run", "gait (" .. tostring(c.why) .. ")")
    T.truthy(c.safe, "safe")
end)

T.case("a fast shambler is outwalked too, a sprinter behind takes a sprint", function()
    -- (A walk at 1.9 leaves a fast one at 1.3 behind; nothing short of a sprint leaves a sprinter at 4.1.)
    local c = decide(T.world(), { pursuer(1, 9.5, 0.5, Model.FAST) }, nil, leaving)
    T.eq(c.gait, "walk", "from a fast shambler")
    c = decide(T.world(), { pursuer(1, 14.5, 0.5, Model.SPRINTER) }, nil, leaving)
    T.eq(c.gait, "sprint", "from a sprinter")
    T.truthy(c.safe, "the sprint is safe")
end)

T.case("with sprinting not allowed nothing leaves a sprinter behind: no way is safe", function()
    local c = decide(T.world(), { pursuer(1, 14.5, 0.5, Model.SPRINTER) }, { sprint = false }, leaving)
    T.truthy(not c.safe, "not safe")
    T.truthy(c.trapped, "no way out")
end)

T.case("between two sprinters it leaves sideways, not toward either", function()
    local c = decide(T.world(), { pursuer(1, 12.5, 1.5, Model.SPRINTER), pursuer(2, -10.5, -1.5, Model.SPRINTER) }, nil, leaving)
    T.eq(c.kind, "go", "kind")
    T.truthy(math.abs(c.y - me.y) > math.abs(c.x - me.x), "sideways, to=(" .. c.x .. "," .. c.y .. ")")
end)

T.case("never targets blocked squares", function()
    local world = T.world({ blocked = function(x) return x < -2 end })
    local c = decide(world, { pursuer(1, 6.5, 0.5, Model.FAST) }, nil, leaving)
    T.truthy(c.x >= -2, "to=(" .. c.x .. "," .. c.y .. ")")
end)

T.case("recently failed goals are avoided", function()
    local zeds = function() return { pursuer(1, 6.5, 0.5, Model.FAST) } end
    local first = decide(T.world(), zeds(), nil, leaving)
    local second = decide(T.world(), zeds(), { avoid = { { x = first.x, y = first.y } } }, leaving)
    T.truthy(Planner.dist(first.x, first.y, second.x, second.y) >= Planner.NEAR_BAD, "another goal, to=(" .. second.x .. "," .. second.y .. ")")
end)

T.case("a way under way is kept while it is safe", function()
    local zeds = function() return { pursuer(1, 6.5, 0.5, Model.FAST) } end
    -- A goal that is safe but not what a fresh plan would take: north-west, where the best is west.
    local kept = decide(T.world(), zeds(), { current = { kind = "go", x = -8.5, y = -8.5 } }, leaving)
    T.near(kept.x, -8.5, 0.01, "x")
    T.near(kept.y, -8.5, 0.01, "y")
end)

T.case("bare-handed with sprinters coming it leaves, and never stands to wait for them", function()
    -- Three sprinters ten tiles off and more, and bare hands: no fight removes anything. A jog (3.7 against their 4.1)
    -- is caught up in 9 tiles / 0.4 = 22 s, inside the half minute a way must hold for: only a sprint leaves them.
    local hands = { unarmed = true, range = 1.1, minRange = 0, angle = 0.5, hits = 1, damage = 0, endurance = 0.006 }
    local c = decide(T.world(), { pursuer(1, 10.5, 0.5, Model.SPRINTER), pursuer(2, 12.5, 2.5, Model.SPRINTER), pursuer(3, 14.5, -1.5, Model.SPRINTER) },
        nil, { prof = hands })
    T.eq(c.kind, "go", "kind")
    T.eq(c.gait, "sprint", "gait")
end)

T.case("with a pursuer coming and no way out it fights, however little a fight is foretold to kill", function()
    -- Bare hands, a sprinter eight tiles off, sprinting not allowed: no way leaves it behind, and standing still is no plan.
    local hands = { unarmed = true, range = 1.1, minRange = 0, angle = 0.5, hits = 1, damage = 0, endurance = 0.006 }
    local c = decide(T.world(), { pursuer(1, 8.5, 0.5, Model.SPRINTER) }, { sprint = false }, { prof = hands })
    T.truthy(c.kind ~= "hold", "not holding still: " .. c.kind)
end)

T.case("only when cornered: it leaves a fight it could win while a way is safe", function()
    local c = decide(T.world(), { pursuer(1, 6.5, 0.5, Model.SHAMBLER) }, nil, { level = Combat.CORNERED })
    T.eq(c.kind, "go", "kind")
end)

T.case("what ends out of reach beats a way that only keeps ahead", function()
    -- A ladder two tiles off, three fast shamblers ten tiles away: up it long before they are there.
    local zeds = { pursuer(1, 10.5, 0.5, Model.FAST), pursuer(2, 10.5, 2.5, Model.FAST), pursuer(3, 10.5, -1.5, Model.FAST) }
    local ladder = { name = "ladder up", kind = "climb", x = -1.5, y = 0.5, z = 0, fall = 0, act = { seconds = 1, away = true } }
    local c = decide(T.world(), zeds, { extras = { ladder } }, leaving)
    T.eq(c.kind, "extra", "kind")
    T.eq(c.extra, ladder, "the ladder")
    -- A rope that may drop it loses to a way that cannot: it walks away instead. With no way out (sprinters, and no
    -- sprinting) the rope is taken: a fall is no bite.
    local rope = { name = "rope up", kind = "climb", x = -1.5, y = 0.5, z = 0, fall = 0.3, act = { seconds = 1, away = true } }
    zeds = { pursuer(1, 10.5, 0.5, Model.FAST), pursuer(2, 10.5, 2.5, Model.FAST), pursuer(3, 10.5, -1.5, Model.FAST) }
    c = decide(T.world(), zeds, { extras = { rope } }, leaving)
    T.eq(c.kind, "go", "kind")
    zeds = { pursuer(1, 12.5, 0.5, Model.SPRINTER), pursuer(2, 12.5, 2.5, Model.SPRINTER) }
    c = decide(T.world(), zeds, { extras = { rope }, sprint = false }, leaving)
    T.eq(c.kind, "extra", "the rope, with no way out")
    T.truthy(c.safe, "safe: unbitten")
end)

-- A walled yard nine squares by nine (`world:step`, Route) with a gate one square wide in the middle of its south side;
-- or a fenced one, whose fence takes `climb` s to get over.
local function yard(climb)
    local w = T.world()
    local function inside(x, y) return math.abs(x) <= 4 and y >= -4 and y <= 4 end
    function w:step(x0, y0, x1, y1)
        if inside(x0, y0) ~= inside(x1, y1) and not (x0 == 0 and x1 == 0 and math.max(y0, y1) == 5) then
            if climb then return climb, "wall" end
            return nil
        end
        return 0
    end
    return w
end

T.case("with nobody in its way it leaves the yard by its gate", function()
    -- One sprinter 9 tiles off in the north-east, beyond the wall: out by the south and away, or nothing.
    local c = decide(yard(), { pursuer(1, 5.5, -7.5, Model.FAST) }, nil, leaving)
    T.eq(c.kind, "go", "kind")
    T.truthy(c.y > 0 or (math.abs(c.x) <= 4 and c.y >= -4), "south or in the yard, to=(" .. c.x .. "," .. c.y .. ")")
end)

T.case("cornered in a yard with a fence it can climb, it goes over it; with a wall it cannot, nothing is safe", function()
    -- Two fast shamblers in the gate, the only way out on foot. A fence of 3 s is climbed before they are across the
    -- yard (5 tiles at 1.3 tiles/s) and leaves them behind for good.
    local function pursuers() return { pursuer(1, 0.5, 5.5, Model.FAST), pursuer(2, 1.5, 6.5, Model.FAST) } end
    local c = decide(yard(3), pursuers(), nil, leaving)
    T.eq(c.kind, "go", "kind")
    T.truthy(c.way and c.way.wall, "over the fence, to=(" .. c.x .. "," .. c.y .. ")")
    T.truthy(c.safe, "safe")
end)

T.case("a path's times are its length at the pace, slower among trees, and waits where a step costs", function()
    local open = Planner.path(me, { x = 6.5, y = 0.5 }, nil, 2, "walk", T.world())
    T.eq(open.n, 4, "a point every tile and a half")
    T.near(open.t[4], 3, 1e-6, "six tiles at two a second")
    local Rules = require "ZedWatch/Rules"
    local trees = Planner.path(me, { x = 6.5, y = 0.5 }, nil, 2, "walk", T.world({ cover = function() return 1 end }))
    T.near(trees.t[4], 3 / Rules.facts.trees.walk, 1e-6, "among trees")
end)

T.case("a tall fence that may fail costs a struggle more at the worst, a vault that may trip a fall", function()
    local Rules = require "ZedWatch/Rules"
    local V = Rules.facts.vaults
    -- One square north over a tall fence (the way: Route's, the climb counted at the flood's pace of 2 tiles/s).
    local way = { n = 1, x = { 0.5 }, y = { -0.5 }, at = { 1 + V.wall * 2 }, length = 1 + V.wall * 2, wall = { k = 1 } }
    local plain = Planner.path(me, { x = 0.5, y = -0.5 }, way, 2, "run", T.world(), 2)
    T.near(plain.t[plain.n], V.wall + 0.5, 1e-6, "the climb and the step")
    T.eq(plain.risk, 0, "no risk told")
    local risky = Planner.path(me, { x = 0.5, y = -0.5 }, way, 2, "run", T.world(), 2, { wallFail = 0.2, wallStruggle = 0.5 })
    T.near(risky.t[risky.n], 2 * V.struggle + 0.5, 1e-6, "a failed try, then a struggled climb, and the step")
    T.near(risky.risk, 0.2, 1e-9, "the chance to fail")
    -- A low fence vaulted at a jog in 0.4 s, which trips one time in ten: it lies for a fall's time on the far side.
    local low = { n = 1, x = { 0.5 }, y = { -0.5 }, at = { 1 + 0.4 * 2 }, length = 1.8 }
    local trips = Planner.path(me, { x = 0.5, y = -0.5 }, low, 2, "run", T.world(), 2, { vault = { walk = 0, run = 0.1 } })
    T.near(trips.t[trips.n], 0.4 + 0.5 + Rules.doom.fallTime, 1e-6, "vault, step and fall")
    T.near(trips.risk, 0.1, 1e-9, "the chance to trip")
    local walked = Planner.path(me, { x = 0.5, y = -0.5 }, low, 2, "walk", T.world(), 2, { vault = { walk = 0, run = 0.1 } })
    T.near(walked.risk, 0, 1e-9, "walking over trips nobody")
end)

T.case("safe beats unsafe, then what removes more, then what is done sooner", function()
    local function o(t) local out = { safe = true, kills = 0, cleared = math.huge, spent = 0, away = false, rank = 2, close = 5, slack = 10, harm = 0, at = math.huge, order = 1 }
        for k, v in pairs(t) do out[k] = v end
        return out end
    T.truthy(Planner.better(o({}), o({ safe = false, kills = 3 })), "safe first")
    T.truthy(Planner.better(o({ kills = 2, cleared = 20 }), o({ kills = 1, cleared = 5 })), "more removed")
    T.truthy(Planner.better(o({ kills = 2, cleared = 10 }), o({ kills = 2, cleared = 20 })), "sooner")
    T.truthy(Planner.better(o({ away = true, rank = 3 }), o({ rank = 2 })), "out of reach")
    T.truthy(Planner.better(o({ kind = "go", rank = 3 }), o({ kind = "fight", rank = 2 })), "leaving, over a fight that removes nothing")
    T.truthy(Planner.better(o({ kind = "fight", kills = 1, cleared = 9, rank = 2 }), o({ kind = "go", rank = 2 })), "a fight that removes one, over leaving")
    T.truthy(Planner.better(o({ rank = 2 }), o({ rank = 3, slack = 30 })), "the slower gait")
    T.truthy(Planner.better(o({ safe = false, at = 9 }), o({ safe = false, at = 3 })), "bitten later")
    T.truthy(Planner.better(o({ safe = false, harm = 0, at = 3 }), o({ safe = false, harm = 1, at = 9 })), "usually unbitten")
end)

T.case("a plan made in slices is the plan made at once", function()
    -- In the game a plan is spread over frames: the planner pauses between its stages (a coroutine's yield).
    local function zeds() return { pursuer(1, 6.5, 0.5, Model.FAST), pursuer(2, -7.5, 2.5, Model.SHAMBLER), pursuer(3, 1.5, 9.5, Model.SHAMBLER) } end
    local whole = decide(T.world(), zeds())
    local co = coroutine.create(function() return decide(T.world(), zeds(), { pause = coroutine.yield }) end)
    local slices, ok, sliced = 0, nil, nil
    repeat
        ok, sliced = coroutine.resume(co)
        T.truthy(ok, "no error: " .. tostring(sliced))
        slices = slices + 1
    until coroutine.status(co) == "dead"
    T.truthy(slices >= 3, "in several slices: " .. slices)
    T.eq(sliced.kind, whole.kind, "kind")
    T.eq(sliced.why, whole.why, "why")
end)

T.case("a way out that close combat cannot set off along unbitten is no way out", function()
    -- With fighting off, a shambler six tiles off is walked away from, safe at the worst. Where close combat, asked of
    -- each leading way (`leaves`), finds every move it has bitten, no way is safe; where it can go, the plan is as before.
    local z = { pursuer(1, 6.5, 0.5, Model.SHAMBLER) }
    local asked = 0
    local c = decide(T.world(), z, { leaves = function() asked = asked + 1; return false, 0.4 end }, leaving)
    T.truthy(asked > 0, "close combat was asked")
    T.truthy(not (c.kind == "go" and c.safe), "no way out is safe")
    c = decide(T.world(), z, { leaves = function() return true end }, leaving)
    T.eq(c.kind, "go", "kind")
    T.truthy(c.safe, "safe as before")
end)

T.case("a weapon is judged by the fight played out with it, its wear and how soon it is in the hands", function()
    -- A lone shambler at the edge of close combat, after the survivor. An axe kills it unbitten (one on one the blow
    -- lands first: test_rollout); the same axe with no hits left in it breaks in the fight and removes nothing.
    local v = { me = me, summary = summaryFor({ pursuer(1, 5.5, 0.5, Model.SHAMBLER) }), prof = axe, level = Combat.WINNABLE,
        walk = 1.9, run = 3.7, sprint = 4.6 }
    local whole = Planner.weaponPlay(v, axe, 100)
    T.truthy(whole.safe, "safe at the worst")
    T.eq(whole.kills, 1, "it kills it")
    local spent = Planner.weaponPlay(v, axe, 0)
    T.truthy(spent.breaks and spent.kills == 0, "a weapon with no hits left breaks in the fight")
    local a, b = { play = whole, seconds = 1, source = 3 }, { play = spent, seconds = 0, source = 1 }
    T.truthy(Planner.betterWeapon(a, b), "a whole one in the bag beats a spent one in the hands")
    -- The same weapon in two places: the quicker to get into the hands, then the nearer to hand.
    T.truthy(Planner.betterWeapon({ play = whole, seconds = 1, source = 4 }, { play = whole, seconds = 2, source = 3 }), "quicker")
    T.truthy(Planner.betterWeapon({ play = whole, seconds = 1, source = 2 }, { play = whole, seconds = 1, source = 3 }), "nearer")
end)

T.case("against several an axe beats bare hands, and a fetch with one at hand is no fetch", function()
    -- Three shamblers from one side: bare hands survive a crowd by leaving it (the arena's unarmed crowds kill none),
    -- while an axe fights three (the arena's trio is won with a bat).
    local three = summaryFor({ pursuer(1, 5.5, 0.5, Model.SHAMBLER), pursuer(2, 6.5, 1.5, Model.SHAMBLER), pursuer(3, 7.5, -0.5, Model.SHAMBLER) })
    local v = { me = me, summary = three, prof = axe, level = Combat.WINNABLE, walk = 1.9, run = 3.7, sprint = 4.6 }
    local hands = { unarmed = true, range = 1.1, maxRange = 1.1, minRange = 0, swing = 0.86, damage = 0, hits = 1, angle = 0.5, endurance = 0.006 }
    local withAxe = { play = Planner.weaponPlay(v, axe, 100), seconds = 1, source = 3 }
    local bare = { play = Planner.weaponPlay(v, hands), seconds = 0, source = 0 }
    T.truthy(Planner.betterWeapon(withAxe, bare), "the axe")
    -- A shambler a tile and a half off: three seconds to get a weapon out leave the survivor bitten as it does.
    local near = { me = me, summary = summaryFor({ pursuer(1, 2.0, 0.5, Model.SHAMBLER) }), prof = axe, level = Combat.WINNABLE,
        walk = 1.9, run = 3.7, sprint = 4.6 }
    T.truthy(not Planner.weaponPlay(near, axe, 100, 3).safe, "busy getting it while it bites")
    T.truthy(Planner.weaponPlay(near, axe, 100, 0).safe, "in the hands already, it is met")
end)

T.case("with nothing after the survivor, a weapon got now beats bare hands against what may come", function()
    -- Fight.arm with nobody pursuing: one fast shambler of the reference kind at the edge of close combat, the weapon in
    -- the hands before it comes (no fetch played). An axe kills it sooner than fists and feet (the game's run p34: 12.2 s
    -- against 13.1 s with a second's fetch counted), however long getting it takes.
    local Brain = require "ZedWatch/Brain"
    local ref = { me = me, summary = summaryFor({ pursuer("reference1", me.x + Brain.CLOSE, me.y, Model.FAST) }), prof = axe,
        level = Combat.WINNABLE, walk = 1.9, run = 3.7, sprint = 4.6 }
    local hands = { unarmed = true, range = 1.1, maxRange = 1.1, minRange = 0, swing = 0.86, damage = 0, hits = 1, angle = 0.5, endurance = 0.006 }
    local bare = { play = Planner.weaponPlay(ref, hands), seconds = 0, source = 0 }
    local slow = { play = Planner.weaponPlay(ref, axe, 100, 0), seconds = 4, source = 5 }
    T.truthy(slow.play.safe and slow.play.kills == 1, "the axe kills it unbitten")
    T.truthy(Planner.betterWeapon(slow, bare), "the axe, four seconds away in a bag in a bag")
end)

T.case("where every fight is hopeless the weapon in the hands is kept: endurance counts only of kills", function()
    -- Two weapons, each bitten at 2 s at the worst and killing nothing: the one found on the floor, 1.5 s away, swings
    -- less in the play for that time and so spends less. That is no reason to take it (run p38: the axe for a pen and
    -- back, every think step).
    local hopeless = function(spent) return { safe = false, breaks = false, kills = 0, dealt = 0, at = 2, cleared = math.huge, spent = spent } end
    local held = { play = hopeless(0.05), seconds = 0, source = 1 }
    local found = { play = hopeless(0.01), seconds = 1.5, source = 6 }
    T.truthy(not Planner.betterWeapon(found, held), "the one found is no better")
    T.truthy(Planner.betterWeapon(held, found), "the one in the hands is")
end)

-- Twelve shamblers in a bunch 11 to 14 tiles off, more than a fight removes before they are on the survivor.
local function bunch()
    local zeds = {}
    for i = 1, 12 do zeds[i] = pursuer(i, 11.5 + (i % 4), 0.5 + (i % 3) - 1, Model.SHAMBLER) end
    return zeds
end
-- A pipe bomb as Sense describes one from its item: power 90, range 7, aimed up to 10 tiles along an axis, going off as it
-- lands; a second to get it into the hands and one to get the axe back.
local bomb = { item = "bomb", name = "Pipe Bomb", power = 90, extra = 0, range = 7, fire = 0, chance = 0, reach = 10, timer = 0, fetch = 1, back = 1 }

T.case("a horde is thrown a pipe bomb at, where it will be as it goes off, never within its reach", function()
    local c = decide(T.world(), bunch(), { throwables = { bomb } })
    T.eq(c.kind, "throw", "kind (" .. tostring(c.why) .. ")")
    T.truthy(c.safe, "safe at the worst")
    -- Its square's middle no nearer the survivor than the blast's 7 tiles, the scatter's 2.7 x 0.2 on each axis and half
    -- a square's diagonal.
    local cx, cy = math.floor(c.throw.land.x) + 0.5, math.floor(c.throw.land.y) + 0.5
    T.truthy(Planner.dist(me.x, me.y, cx, cy) >= 7 + 0.54 * math.sqrt(2) + math.sqrt(0.5) - 0.01, "out of its reach")
    T.truthy(c.normal.kills >= 6, "it takes many of them as a rule: " .. c.normal.kills)
    -- Without it, it does not stand and fight them all.
    local without = decide(T.world(), bunch())
    T.truthy(without.kind ~= "throw", "nothing to throw")
end)

T.case("a molotov is not thrown: its fire kills none before they are on the survivor", function()
    local molotov = { item = "molotov", name = "Molotov", power = 0, extra = 0, range = 0, fire = 4, chance = 30, reach = 8, timer = 0, fetch = 1, back = 1, burn = 0.0038 }
    local c, options = decide(T.world(), bunch(), { throwables = { molotov }, explain = true })
    T.truthy(c.kind ~= "throw", "kind " .. c.kind)
    -- (Not even an option: what it removes itself within the play is nothing, so it would spend it on a stand.)
    for _, o in ipairs(options or {}) do T.truthy(o.kind ~= "throw", "offered: " .. tostring(o.name)) end
end)

T.case("two an axe kills keep the pipe bomb in the bag", function()
    -- (Three were, until the traces of runs p36 to p44 showed bites through a shove's guard hurting far more often: the
    -- coarse world now foretells the fight with three taking a bite, and the survivor leaves them.)
    local two = { pursuer(1, 6.5, 0.5, Model.SHAMBLER), pursuer(2, 7.5, 1.5, Model.SHAMBLER) }
    local c = decide(T.world(), two, { throwables = { bomb } })
    T.eq(c.kind, "fight", "kind (" .. tostring(c.why) .. ")")
end)

T.case("with fighting off nothing is thrown either: a throw is a fight", function()
    local c = decide(T.world(), bunch(), { throwables = { bomb } }, leaving)
    T.truthy(c.kind ~= "throw", "kind " .. c.kind)
end)

-- In a car: staying is what it offers (Tactics.offers), every other option played from its seat's outside place with the
-- survivor busy getting out first (Fight.view: Rules.engine.carExit).
local Rules = require "ZedWatch/Rules"
local function car(holds) return { name = "stay in the car", kind = "shelter", x = me.x, y = me.y, z = 0,
    act = { seconds = 0, away = true, stays = true, holds = holds } } end
local out = { busy = Rules.engine.carExit, strikeIn = Rules.engine.carExit, shoveIn = Rules.engine.carExit }

T.case("in a car, pursuers at its door keep the survivor in while the seat holds: out, it would be bitten", function()
    -- Three fast shamblers at the door, under a tile from where getting out leaves the survivor: on it as it gets out.
    -- (One alone, an axe in the hands, is got out to and killed: the game's exit is 0.6 s.)
    local c = decide(T.world(), { pursuer(1, 1.3, 0.5, Model.FAST), pursuer(2, 0.5, 1.4, Model.FAST), pursuer(3, -0.3, 0.5, Model.FAST) },
        { extras = { car(20) } }, out)
    T.eq(c.kind, "extra", "kind " .. c.kind .. " (" .. tostring(c.why) .. ")")
    T.eq(c.extra.name, "stay in the car", "stays")
end)

T.case("in a car whose door is open, it gets out while getting out is safe", function()
    -- Nothing holds at the seat (its door open); two shamblers twelve tiles off: out, and away from them.
    local c = decide(T.world(), { pursuer(1, 12.5, 0.5, Model.SHAMBLER), pursuer(2, 13.5, 1.5, Model.SHAMBLER) }, { extras = { car(0) } }, out)
    T.truthy(c.safe, "safe at the worst (" .. tostring(c.why) .. ")")
    T.truthy(not (c.kind == "extra" and c.extra.name == "stay in the car"), "gets out: " .. c.kind)
end)

T.case("in a car whose seat holds for good, bare-handed among fast ones it stays; with what kills them it gets out", function()
    -- Four fast shamblers four to six tiles off: bare hands remove none of them, and no way out is safe once they are on
    -- the survivor; the seat holds for good. With an axe that kills two coming at it, getting out and fighting removes
    -- them, which staying never does (the objective: docs/direction.md).
    local hands = { unarmed = true, range = 1.1, minRange = 0, angle = 0.5, hits = 1, damage = 0, endurance = 0.006 }
    local four = { pursuer(1, 4.5, 0.5, Model.FAST), pursuer(2, 5.5, 1.5, Model.FAST), pursuer(3, 5.5, -0.5, Model.FAST),
        pursuer(4, 6.5, 0.5, Model.FAST) }
    local bareOut = { busy = out.busy, strikeIn = out.strikeIn, shoveIn = out.shoveIn, prof = hands }
    local c = decide(T.world(), four, { extras = { car(math.huge) } }, bareOut)
    T.eq(c.kind, "extra", "kind " .. c.kind .. " (" .. tostring(c.why) .. ")")
    T.eq(c.extra.name, "stay in the car", "stays")
    local two = decide(T.world(), { pursuer(1, 6.5, 0.5, Model.FAST), pursuer(2, 7.5, 1.5, Model.FAST) }, { extras = { car(math.huge) } }, out)
    T.eq(two.kind, "fight", "gets out to fight two an axe kills (" .. tostring(two.why) .. ")")
end)

T.case("hiding is getting out of sight soonest, not walking in full view to the nearest hiding place", function()
    -- An idle zombie watching from 10 tiles west. A pocket 4 tiles east (a doorway, a point of interest) is out of its
    -- sight, but the way there is in it all along (some 1.6 s at a walk); north of y = 3 all is out of sight, which the way
    -- north reaches after some 0.8 s. It goes north.
    local watcher = T.zed(1, -9.5, 0.5, Model.SHAMBLER, { seen = 0, lx = 1, ly = 0, radius = 20 })
    local wall = function(_, _, x, y) return y >= 3 or (x >= 4 and math.abs(y - 0.5) < 1.5) end
    local v = { me = me, summary = summaryFor({ watcher }), prof = axe, level = Combat.WINNABLE, walk = 1.9, run = 3.7, sprint = 4.6 }
    local world = T.world({ wall = wall })
    watcher.speed, watcher.lunge = .05, 0
    function world:spotTile() return { light = .0005 } end
    local c = Planner.decide({ view = v, spot = { view = 40, viewMax = 40 }, world = world, pois = { { x = 4.5, y = 0.5, kind = "door" } },
        watchers = { watcher }, gait = "walk" })
    T.truthy(c, "hides")
    T.truthy(c.y >= 3, "north, out of sight soonest: " .. c.x .. "," .. c.y .. " (" .. c.why .. ")")
end)

T.case("ordinary spotting uses facing, Manhattan reach, the floored score and exact movement lengths", function()
    local Rules = require "ZedWatch/Rules"
    local w = { x = 0, y = 0, z = 0, lx = 0, ly = 1, radius = 10 }
    local p = { view = 20, viewMax = 20, sneakMod = 1 }
    -- Dot zero halves the score: 100 * .51 / 2 * .8 = 20.4, floored to 20 of 400.
    T.eq(Rules.spotScore(w, p, 10, 0, 0, .51, 0, false, 0), 20/400)
    T.eq(Rules.spotScore(w, p, 10, 0, 0, .51, 0, false, 1), 38/400)
    T.eq(Rules.spotScore(w, p, 10, 0, 0, .51, 60, true, 0), 8/400)
    T.eq(Rules.spotScore(w, p, 6, 5, 0, 1, 0, false, 0), 0)
    T.eq(Rules.spotScore(w, p, 0, -5, 0, 1, 0, false, 0), 0)
    -- A base of 1/4 over two multiplier units wins k = 0..4374; equality at k=4375 loses.
    T.eq(Rules.spotChance(.25, 2), 4375/10000)
    T.eq(Rules.spotChance(1, 0), 0)
    T.eq(Rules.spotChance(1, 1), 1)
    p.view = 9
    T.eq(Rules.spotScore(w, p, 10, 0, 0, 1, 0, false, 0), 0)
end)

T.case("spotting bands include their engine endpoints and the draw rounds in float", function()
    local rules = require "ZedWatch/Rules"
    local p = { view=40, viewMax=40, sneakMod=1 }
    local w = { x=0, y=0, z=0, radius=20 }
    -- For a target on the positive X axis, dot = lx. Before facing the score is
    -- 100 * .5; after facing multiply by .8 for stillness, then floor.
    for _, band in ipairs({{-.41,0},{-.4,5},{-.2,10},{0,20},{.2,80},{.4,80},{.6,320},{.8,400}}) do
        w.lx, w.ly = band[1], math.sqrt(1 - band[1]^2)
        T.eq(rules.spotScore(w,p,8,0,0,.5,0,false,0), band[2]/400)
    end
    w.lx, w.ly, w.sight = 0, 1, 1
    p.conspicuous, p.inactive = true, true
    -- Standing close: 100 * .5 / 2 * .8 * 3 * 2.5 * .25 * 1.2 = 45.
    T.eq(rules.spotScore(w,p,1,0,0,.5,0,false,0), 45/400)
    -- 1f - (1f - .1f) gives a threshold just above 10f, so k=1000 wins too.
    T.eq(rules.spotChance(.1,1), 1001/10000)
end)

T.case("a visible square with full directional sneak cover is a hiding place", function()
    local w = T.zed(1, -14.5, 0.5, Model.SHAMBLER, { lx = 1, ly = 0, radius = 20 })
    local v = { me = me, summary = summaryFor({ w }), prof = axe, walk = 1.9 }
    local world = T.world({ blocked = function(x, y) return x ~= 1.5 or y ~= 0.5 end })
    function world:spotTile(x)
        return { light = .01, W = math.floor(x) == 1 and 100 or nil }
    end
    -- At half a tile per second it can cover fifteen tiles in thirty seconds.
    w.x, w.speed, w.lunge = -18.5, .5, 0
    local ctx = { view = v, world = world, watchers = { w }, gait = "sneak", spot = { view = 40, viewMax = 40 } }
    local choice = Planner.decide(ctx)
    T.eq(choice.kind, "go", "moves into west-facing cover in clear LOS")
    T.eq(choice.x, 1.5)
    function world:spotTile() return { light = .01, W = 100 } end
    T.eq(Planner.decide(ctx).kind, "hold", "holds existing cover")
end)

T.case("each idle watcher contributes and cover picks the Y face on a diagonal tie", function()
    local world = T.world({ blocked = function(x, y) return x ~= 1.5 or y ~= 0.5 end })
    function world:spotTile(x, y)
        -- At the goal the watcher is 8 squares east and 8 south. The adjacent square's N face covers S.
        return { light = .01, N = math.floor(x) == 1 and math.floor(y) == 1 and 100 or nil }
    end
    local watchers = {}
    for k = 1, 24 do
        watchers[k] = { x = -100, y = 0, z = 0, lx = -1, ly = 0, radius = 20 }
    end
    watchers[25] = { speed = .05, x = 9.5, y = 8.5, z = 0, lx = -1, ly = 0, radius = 20 }
    local v = { me = me, summary = summaryFor({}), prof = axe, walk = 1.9 }
    local ctx = { view = v, world = world, watchers = watchers, gait = "sneak", spot = { view = 40, viewMax = 40 } }
    T.eq(Planner.decide(ctx).kind, "go", "the twenty-fifth watcher sees us here and cover hides us at the goal")
    watchers[25] = nil
    T.eq(Planner.decide(ctx).kind, "hold", "the others are outside sight and earshot")
end)

T.case("hiding checks whether a watcher can reach the survivor after it arrives", function()
    -- At one tile/second this watcher can reach any stationary point within 20 tiles well inside 30s.
    -- The nearby dark square lies toward it. The far square leaves more than 30 tiles for it to cross.
    local w = T.zed(1, 12.5, .5, Model.SHAMBLER, { lx = -1, ly = 0, radius = 20 })
    local v = { me = me, summary = summaryFor({w}), prof = axe, walk = 2 }
    w.speed = 1
    local world = T.world({ blocked = function() return true end })
    function world:spotTile(x) return { light = x == 2.5 and 0 or .01 } end
    local ctx = { view = v, world = world, watchers = {w}, gait = "walk", speed = 2,
        spot = { view = 40, viewMax = 40 }, pois = { { x = 2.5, y = .5 }, { x = -21.5, y = .5 } } }
    local choice = Planner.decide(ctx)
    T.truthy(choice and choice.safe, "can keep clear for the horizon")
    T.eq(choice.x, -21.5, "the dark square is unsafe after arrival")
end)

T.case("a move still waiting to start earns no time in the destination's shade", function()
    local v = { me = me, summary = summaryFor({}), prof = axe, walk = 2, busy = 30 }
    local w = { x = 10.5, y = .5, z = 0, lx = -1, ly = 0, radius = 20 }
    local world = T.world()
    function world:spotTile(x) return { light = x == me.x and .01 or 0 } end
    T.eq(Planner.decide({ view = v, world = world, watchers = {w}, gait = "walk",
        spot = { view = 40, viewMax = 40 } }).kind, "hold", "holds when all options spend the horizon here")
end)

T.case("walking longer in the same exposure gives no reason to move", function()
    local v = { me = me, summary = summaryFor({}), prof = axe, walk = 1.9 }
    local w = { x = -9.5, y = .5, z = 0, lx = 1, ly = 0, radius = 20 }
    local world = T.world({ blocked = function() return true end })
    function world:spotTile() return { light = .01 } end
    -- This whole axial walk is face on, inside both radii and outside the close-range bonus.
    local ctx = { view = v, world = world, watchers = {w}, gait = "walk", spot = { view = 40, viewMax = 40 },
        pois = { { x = 7.5, y = .5 } } }
    w.speed, w.lunge = .05, 0
    T.eq(Planner.decide(ctx).kind, "hold", "there is no exposure saving")
end)

T.case("a turning eagle-eyed watcher makes a stationary exposed hold unsafe", function()
    local w = T.zed(1, 18.5, .5, Model.FAST, { lx = 1, ly = 0, radius = 15, doomRadius = 20, sight = 2, doomSight = 1 })
    local v = { me = me, summary = summaryFor({w}), prof = axe }
    w.speed = 1
    local world = T.world({ blocked = function() return true end })
    function world:spotTile() return { light = 1 } end
    local ctx = { view = v, world = world, gait = "sneak", watchers = {w}, spot = { view = 40, viewMax = 40 } }
    T.eq(Planner.decide(ctx).safe, false, "eighteen tiles at one per second leaves time to bite")
    function world:vehicleBetween() return true end
    T.eq(Planner.decide(ctx).safe, false, "a car blocks the sight roll but a wandering watcher can close eighteen tiles")
    w.hunting = true
    T.eq(Planner.decide(ctx).safe, false, "cover does not remove an existing pursuer")
end)

T.case("a silent near alcove beats an equally dark route past an idle listener", function()
    local eye = T.zed(1, -15.5, .5, Model.SHAMBLER, { lx=1, ly=0, radius=20 })
    local ear = T.zed(2, 8.5, 2.5, Model.FAST, { lx=1, ly=0, radius=20 })
    local v = { me=me, summary=summaryFor({eye,ear}), prof=axe }
    eye.speed, eye.lunge, ear.speed = .05, 0, 2
    local world = T.world({ blocked=function() return true end })
    function world:losClear(x0) return x0 ~= ear.x end
    function world:spotTile(x) return { light = x == me.x and .001 or 0 } end
    local ctx = { view=v, world=world, speed=2, gait="walk", watchers={eye,ear},
        spot={view=40,viewMax=40}, pois={{x=6.5,y=.5},{x=-1.5,y=.5}} }
    local plan = Planner.decide(ctx)
    T.eq(plan.kind, "go")
    T.eq(plan.x, -1.5, "walking east brings the eight-tile listener within footstep reach")
    T.eq(plan.safe, false, "the listener can walk ten tiles in thirty seconds even if it never hears us")
    ctx.pois = {{x=6.5,y=.5}}
    T.eq(Planner.decide(ctx).kind, "hold", "hearing makes the only route lead to a bite")
    ctx.watchers = {eye}
    T.eq(Planner.decide(ctx).kind, "go", "the same dark route is safe without the listener")
end)

T.case("ordinary spotting multiplies the recent bonus before flooring and applies vehicle cover at 1.5", function()
    local rules = require "ZedWatch/Rules"
    local w = {x=0,y=0,z=0,lx=0,ly=1,radius=20,recent=true}
    local p = {view=40,viewMax=40}
    -- Perpendicular, one floor higher: 100 * .12 / 6 / 2 * .8 * 5 = 4.
    T.eq(rules.spotScore(w,p,8,0,1,.12,0,false,0), 4/400)
    -- Crouched and perpendicular, close range: 100 * .5 / 2 * .8 * 5 * .5 = 50.
    p.sneakMod = 1
    T.eq(rules.spotScore(w,p,1.49,0,0,.5,0,true,0,false,true), 50/400)
    T.eq(rules.spotScore(w,p,1.5,0,0,.5,0,true,0,false,true), 0)
end)

T.case("one beyond a low fence is never walked up to over it: on this side it comes over to the survivor", function()
    -- A low fence (a hop of 1.48 s: the game's walk vault) along x = 3, the survivor west of it; a shambler east of it, 8
    -- tiles off, past the few tiles Sense looks for fences in (so no `fence` of its own). Meeting it would mean hopping
    -- the fence into its hands; whatever the plan, it does not take the survivor over the fence.
    local Rules = require "ZedWatch/Rules"
    local w = T.world()
    function w:step(x0, y0, x1, y1)
        if (x0 < 3) ~= (x1 < 3) then return Rules.facts.vaults.walk, "hop" end
        return 0
    end
    local z = pursuer(1, 8.5, 0.5, Model.SHAMBLER)
    local c = decide(w, { z })
    T.truthy(z.across, "the way to it goes over the fence")
    if c.kind == "fight" then
        T.truthy(not c.meet, "not walked up to: " .. tostring(c.why))
    elseif c.kind == "go" then
        T.truthy(c.x < 3, "not over the fence to it: to=(" .. c.x .. "," .. c.y .. ")")
    end
end)

T.case("a blind corner within walking distance cannot protect a stationary survivor under doom", function()
    local w = {x=4.5, y=.5, z=0, radius=20, speed=1, lx=1, ly=0}
    local world = T.world({blocked=function() return true end, wall=function() return true end})
    function world:spotTile() return {light=1} end
    local ctx = {view={me=me, summary=summaryFor({}), prof=axe}, world=world, gait="walk",
        spot={view=40,viewMax=40}, watchers={w}}
    local choice = Planner.decide(ctx)
    T.eq(choice.kind, "hold")
    T.eq(choice.safe, false, "four tiles can be walked in four seconds, inside thirty")
    w.z = 1
    T.eq(Planner.decide(ctx).safe, true, "no route to this floor")
end)

T.case("an open-ground hold and the stepped approach both land the walking bite on time", function()
    local Rollout = require "ZedWatch/Rollout"
    local R = require("ZedWatch/Rules").doom
    local w = {x=10.5, y=.5, z=0, hunting=true, speed=1, lunge=0}
    local cast = Rollout.cast({me=me, summary={all={w}}, prof=axe}, R, true)
    local expected = 10 - R.biteReach + R.biteNear + R.biteLand
    local opt = {floor=0, notice=function() return 0 end}
    T.near(Rollout.play(cast,opt).at, expected, .001)
    -- A zero-length walk spread over the horizon keeps the stepper on the same square.
    cast.zcr[1] = {kind="fence", x=-5, y=.5, nx=1, ny=0}
    opt.path = {n=1,x={me.x},y={me.y},t={30}}
    T.near(Rollout.play(cast,opt).at, expected, Rollout.DT)
    w.z = 1
    T.eq(Rollout.play(cast,opt).at,nil,"no stepped bite from upstairs")
end)

T.case("a hide route over a tall fence is safe only if a failed climb also survives", function()
    local rules = require "ZedWatch/Rules"
    local world = T.world({blocked=function(x,y)
        return math.floor(y) ~= 0 or math.floor(x) < -10 or math.floor(x) > 1
    end})
    function world:step(x0, _, x1)
        if (x0 < 1) ~= (x1 < 1) then return rules.facts.vaults.wall, "wall" end
        return 0
    end
    function world:spotTile() return {light=1} end
    local watcher = {x=-9.5,y=.5,z=0,speed=.5,lunge=0,lx=1,ly=0,radius=20,hunting=true}
    local ctx = {world=world,view={me=me,summary=summaryFor({}),prof=axe}, gait="walk",speed=2,
        spot={view=40,viewMax=40}, watchers={watcher},pois={{x=1.5,y=.5}}}
    T.eq(Planner.decide(ctx).safe,true,"a clean climb gets over before the twenty-second approach")
    ctx.risks = {wallFail=.2,wallStruggle=.5}
    T.eq(Planner.decide(ctx).safe,false,"the watcher can reach every square on the near side within thirty seconds")
end)

T.case("when every option can be bitten the ordinarily unseen hold beats a later bite", function()
    local w = {x=-4.5,y=.5,z=0,lx=-1,ly=0,radius=20,speed=1,lunge=0}
    local world = T.world({blocked=function() return true end, wall=function() return true end})
    function world:spotTile() return {light=0} end
    local ctx = {view={me=me,summary=summaryFor({}),prof=axe},world=world,spot={view=40,viewMax=40},
        watchers={w},gait="walk",speed=2,pois={{x=10.5,y=.5}}}
    -- Five tiles to the hold, fifteen to the goal. The first step can be heard at five tiles.
    local choice = Planner.decide(ctx)
    T.eq(choice.safe,false)
    T.eq(choice.kind,"hold")
    T.eq(choice.normal.at,math.huge)
end)

T.case("a watcher outside the endpoint shortlist can intercept a moving survivor", function()
    local Rollout = require "ZedWatch/Rollout"
    local rules = require "ZedWatch/Rules"
    local watchers = {}
    for i = 1, 24 do watchers[i] = {x=.5,y=1.5,z=1,radius=20,speed=1,lx=0,ly=1} end
    local walker = {x=8.5,y=4.5,z=0,radius=20,speed=1,lunge=0,lx=0,ly=1}
    watchers[25] = walker
    local view = {me=me,summary={all={walker},engaged={}},prof=axe}
    local world = T.world({blocked=function() return true end,wall=function() return true end})
    function world:spotTile() return {light=0} end
    T.eq(Planner.decide({world=world,view=view,gait="walk",spot={view=40,viewMax=40},watchers=watchers}).safe,false)
    -- At 2 tiles/s the survivor passes (8.5,.5) after four seconds of walking.
    -- The watcher can walk four tiles south to that point before the survivor passes.
    local path = {n=1,x={40.5},y={.5},t={20}}
    local out = Rollout.play(Rollout.cast(view,rules.doom,true),{floor=0,path=path,notice=function() return 0 end})
    T.truthy(out.at and out.at <= rules.doom.moveStart + 4 + rules.doom.biteNear + rules.doom.biteLand)
end)

T.case("a sealed shelter protects both squares but only the blind alcove loses the pursuer", function()
    -- A single zombie cannot break this locked door. On the exposed tile it gets a fresh
    -- ordinary sighting every update. Behind the corner it gets only the remaining forced
    -- sightings, and forgets 800 ticks after its last ordinary one.
    local function inside(x,y) return x >= 0 and x < 2 and math.floor(y) == 0 end
    local refuge = {inside = inside, entries = {{kind="door", locked=true, health=100, x=.5,y=.5,outX=-.5,outY=.5}}}
    local world = T.world({blocked=function(x,y) return not inside(x,y) end, wall=function(_,_,x) return x >= 1 end})
    function world:step() return 0 end
    function world:spotTile() return {light=1, indoors=true} end
    local z = {x=-10,y=.5,z=0,lx=1,ly=0,hunting=true,radius=20,speed=1,known=true,dist=10.5,shutOut=true}
    local v = {me={x=.5,y=.5,z=0,indoors=true,shut=refuge}, prof=axe, level=Combat.NEVER, summary={all={z},engaged={z}}}
    local offer = {kind="shelter", name="hide inside", refuge=refuge}
    local ctx = {world=world,view=v,extras={offer},shelter={world=world,view=v,refuge=refuge,
        watchers={z},spot={view=40,viewMax=40},gait="sneak",speed=1}}
    local c = Planner.decide(ctx)
    T.eq(c.extra, offer)
    T.truthy(c.safe)
    T.eq(offer.goal.x, 1.5)
    T.eq(offer.goal.way.x[1], 1.5)
    T.eq(c.normal.hunting, 0)
    -- (Forced sightings keep its target through the bonus, but only an ordinary one restarts its memory: it hunts for
    -- the 800 ticks after the last ordinary sighting, not the bonus and the memory end to end.)
    T.truthy(c.normal.huntTime >= 800/48 - .25, "it remembers the survivor for its memory span: " .. c.normal.huntTime)
    T.truthy(c.normal.huntTime < (720 + 800)/48 - 1, "forced sightings do not lengthen it: " .. c.normal.huntTime)
    function world:losClear() return true end
    c = Planner.decide(ctx)
    T.eq(offer.goal.kind, "hold", "moving gains nothing while both tiles remain visible")
    T.eq(offer.goal.normal.hunting, 1, "a standing door does not clear a known target")
end)

T.case("forced spotting bypasses facing and Manhattan radius but cover and climate view still apply", function()
    local rules = require "ZedWatch/Rules"
    local z = {x=0,y=0,z=0,lx=-1,ly=0,radius=10,recent=true}
    local p = {view=20,viewMax=20,sneakMod=1}
    local function forced(x,cover,vehicle)
        return rules.spotScore(z,p,x,0,0,0,cover,true,0,false,vehicle,true)
    end
    T.eq(rules.spotBonusTicks, 720, "spottedNew assigns 720 only on ordinary success")
    T.eq(forced(11,0), 1, "the forced million-point score saturates the 400-point roll")
    T.eq(forced(21,0), 0, "hard view-distance return")
    T.eq(forced(11,100), 0, "complete directional cover is applied after the forced override")
    T.eq(forced(11,0,true), 0, "a vehicle beyond the close range blocks even the forced roll")
end)
