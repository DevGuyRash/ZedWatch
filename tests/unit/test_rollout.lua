local T = require "helper"
local Rules = require "ZedWatch/Rules"
local Model = require "ZedWatch/Model"
local Rollout = require "ZedWatch/Rollout"

-- The coarse world options are played in. Expected results are worked out by hand from the paces (walk 1.9, run 3.7
-- tiles/s; a zombie's own) and from what the rules say: a faster pursuer closes at the difference of the paces; a
-- runner bumps what it runs into; nothing gets over a tall fence; one on one the survivor's blow lands first.

local D = Rules.doom
local axe = { range = 1.2, minRange = 0.61, swing = 0.95, damage = 0.35, hits = 2, angle = 0.72, endurance = 0.01, weaponType = "2handed" }

-- A zombie entry as Threat.assess leaves it: coming for the survivor at `speed`.
local function zed(id, x, y, speed, extra)
    local z = { id = id, x = x, y = y, dist = math.sqrt(x * x + y * y), speed = speed, lunge = math.max(speed, 2), engaged = true,
        targetsMe = true, seen = 1, approach = speed, health = 1 }
    for k, v in pairs(extra or {}) do z[k] = v end
    return z
end

local function cast(zeds, R, me)
    local m = { x = 0, y = 0, fx = 1, fy = 0, endurance = 1 }
    for k, v in pairs(me or {}) do m[k] = v end
    return Rollout.cast({ me = m, summary = { all = zeds }, prof = axe, walk = 1.9, run = 3.7, sprint = 4.6 }, R or D)
end

T.case("an unknown lunge uses the default animation pace scaled once", function()
    local z = zed(1, 5, 0, 0.6)
    z.lunge = nil
    for _, profile in ipairs({ Rules.doom, Rules.normal, Rules.happy }) do
        local expected = Rules.facts.speeds.lunge.default * profile.lungeShare
        T.near(cast({ z }, profile).zl[1], expected, 1e-9, profile.name)
    end
end)

-- A straight path from the origin to (x, y) at `speed`, in `n` legs.
local function path(x, y, speed, n)
    local p = { n = n, x = {}, y = {}, t = {} }
    local len = math.sqrt(x * x + y * y)
    for k = 1, n do p.x[k], p.y[k], p.t[k] = x * k / n, y * k / n, len * k / n / speed end
    return p
end

T.case("one on one the blow lands first: a lone shambler is killed, at the worst too", function()
    local out = Rollout.play(cast({ zed(1, 5, 0, 0.7) }), { fight = true })
    T.eq(out.bites, 0, "bites")
    T.eq(out.kills, 1, "kills")
    T.truthy(out.cleared and out.cleared > (5 - 1.2) / 0.7, "not before it has come: " .. tostring(out.cleared))
end)

-- A low fence across x = 1.5 between the survivor (at the origin, axe in hand) and a shambler at x = 4 coming at 0.6
-- tiles/s, lunging no faster: it is at the fence after 2.5 / 0.6 = 4.17 s, out of a blow's reach until then (1.15 tiles,
-- 1.35 lunging). Its climb, begun there, is the engine's (GameFacts.climbs: 0.3208 s coming up to the top), at the worst
-- lying down as much as 0.5 s late and done 0.124 s early (Measured.climbLate): on the floor from 0.4042 + 0.5 + 0.3208
-- = 1.23 s until 2.6675 - 0.124 + 0.3208 = 2.86 s, over after 4.0417 - 0.124 + 0.3208 = 4.24 s; landing 0.80 tiles past
-- the fence, 0.70 from the survivor. Not knowing how it ends, it is over at the soonest any ending is: 3.8542 - 0.124 +
-- 0.3208 = 4.05 s (one that meets an obstacle as it lands).
local function overFence(lunges, x, speed)
    return zed(1, x or 4, 0, speed or 0.6, { lunge = speed or 0.6, health = 0.3,
        fence = { kind = "fence", x = 1.5, y = 0, nx = 1, ny = 0, lunges = lunges } })
end
local atFence = 2.5 / 0.6

T.case("one that comes over a low fence is struck where it lies, never on its way over, and bites nobody", function()
    -- The sandbox lets no climber lunge (ZombiesFenceLunge off), so how its climb ends is known at the worst too.
    local out = Rollout.play(cast({ overFence(false) }), { fight = true })
    T.eq(out.bites, 0, "bites")
    T.eq(out.kills, 1, "kills")
    T.truthy(out.cleared and out.cleared > atFence + 1.23 and out.cleared < atFence + 2.86, "killed as it lies: " .. tostring(out.cleared))
end)

T.case("one already starting its climb lies on the floor as its climb has it, and no blow reaches it before", function()
    -- Just begun (0 s into coming up to the top): as for one that comes up to its fence, on the floor from 1.23 s until
    -- 2.86 s and over after 4.24 s when it is known to end well; not known, over at the soonest, 4.05 s, none on the floor.
    local known = cast({ zed(1, 1, 0, 0.6, { climbing = true, stateFor = 0, climb = { kind = "fence", outcome = "success" } }) })
    T.near(known.zfa[1], 1.23, 0.01, "lies down")
    T.near(known.zfb[1], 2.86, 0.01, "up")
    T.near(known.zno[1], 1.23, 0.01, "out of reach until it lies there")
    T.near(known.zw[1], 4.24, 0.01, "over")
    local unknown = cast({ zed(1, 1, 0, 0.6, { climbing = true, stateFor = 0, climb = { kind = "fence" } }) })
    T.eq(unknown.zfa[1], nil, "no time on the floor counted on")
    T.near(unknown.zw[1], 4.05, 0.01, "over at the soonest")
    T.near(unknown.zno[1], 4.05, 0.01, "out of reach until then")
end)

T.case("one that may lunge as it climbs is not counted on to lie there at the worst", function()
    -- Within 3.9 tiles of the survivor as it comes over, with lunges on, its climb may end in one: at the worst no time
    -- on the floor is counted on, and no blow reaches it until its climb is over, after 4.05 s at the soonest.
    local out = Rollout.play(cast({ overFence(nil) }), { fight = true })
    T.eq(out.bites, 0, "bites")
    T.eq(out.kills, 1, "kills")
    T.truthy(out.cleared and out.cleared > atFence + 4.05, "killed once its climb is over: " .. tostring(out.cleared))
end)

T.case("a way across a low fence leaves those behind it its climb to get over first", function()
    -- The survivor walks to x = -2.4 across a low fence at x = -0.8 (Planner.path's bar, the side it came from along +x),
    -- a fast shambler at 1.5 tiles/s from x = 3 behind it, short of the fence when the way ends. It is where it would be
    -- with no fence there, and at the survivor later by its climb at the soonest: 4.05 s.
    local function way(bars)
        return { n = 2, x = { -0.8, -2.4 }, y = { 0, 0 }, t = { 0.8 / 1.9, 2.4 / 1.9 }, bars = bars }
    end
    local open = Rollout.play(cast({ zed(1, 3, 0, 1.5) }), { path = way(nil), gait = "walk", speed = 1.9 })
    local fenced = Rollout.play(cast({ zed(1, 3, 0, 1.5) }), { path = way({ { t = 0.8 / 1.9, holds = 1.48,
        fence = { kind = "fence", x = -0.8, y = 0, nx = 1, ny = 0 } } }), gait = "walk", speed = 1.9 })
    T.eq(fenced.bites, 0, "bites")
    T.near(fenced.slack - open.slack, 4.05, 0.01, "its climb")
end)

T.case("one that has not noticed the survivor hears a run from farther than a walk", function()
    -- The player's footsteps carry ceil(0.5 x 1.4 x 10) = 7 tiles walking and ceil(0.75 x 1.4 x 10) = 11 running, for a
    -- survivor of no traits in shoes outdoors (Rules.footstepRadius; the wiki's noise table: walking 7). A shambler 9
    -- tiles off that has not noticed it stays where it is as a rule; walking off, the survivor is never heard, running
    -- off it is, and the shambler comes.
    T.eq(Rules.footstepRadius("walk"), 7, "a walk carries")
    T.eq(Rules.footstepRadius("run"), 11, "a run carries")
    T.eq(Rules.footstepRadius("sprint"), 14, "a sprint carries")
    local function unnoticed() return zed(1, 9, 0, 0.6, { engaged = false, targetsMe = false, seen = 0 }) end
    local away = { n = 1, x = { -3 }, y = { 0 }, t = { 3 / 1.9 } }
    local walked = Rollout.play(cast({ unnoticed() }, Rules.normal), { path = away, gait = "walk", speed = 1.9 })
    T.eq(walked.slack, math.huge, "walking off, it stays where it is")
    local ran = Rollout.play(cast({ unnoticed() }, Rules.normal), { path = away, gait = "run", speed = 3.7 })
    T.truthy(ran.slack < math.huge, "running off, it comes: " .. tostring(ran.slack))
end)

T.case("a crawler is struck on the floor and gets no bite in", function()
    local out = Rollout.play(cast({ zed(1, 3, 0, 0.5, { crawling = true, lunge = 0.5 }) }), { fight = true })
    T.eq(out.bites, 0, "bites")
    T.eq(out.kills, 1, "kills")
end)

T.case("two on it at once from two sides bite a survivor that stands", function()
    -- Both two tiles off and at 1.3 tiles/s: the second's bite lands while the first's blow is still being swung, from behind.
    local out = Rollout.play(cast({ zed(1, 2, 0, 1.3), zed(2, -2, 0, 1.3) }), { fight = true })
    T.eq(out.bites, 1, "bites")
end)

T.case("walking away from a slower zombie is never caught", function()
    -- Five tiles behind at 0.7 tiles/s, ten tiles walked at 1.9: it is farther behind at the end than at the start.
    local out = Rollout.play(cast({ zed(1, -5, 0, 0.7) }), { path = path(10, 0, 1.9, 5), gait = "walk", speed = 1.9 })
    T.eq(out.bites, 0, "bites")
    T.eq(out.caught, math.huge, "caught")
    T.truthy(out.slack > (5 - Model.REACH) / 0.7, "slack " .. out.slack)
end)

T.case("a bite that lands as the survivor sets off finds it where it is then", function()
    -- 0.7 tiles behind and 0.2 s into its bite, which lands 0.51 s after it starts: at 0.31 s. The survivor gets under way
    -- at 0.21 s and walks 1.9 tiles/s, so it is 0.7 + 0.1 * 1.9 = 0.9 tiles off as the bite lands (within the 1 tile a
    -- landing bite reaches), and 1.25 off only by the end of the quarter second the bite lands in.
    local out = Rollout.play(cast({ zed(1, -0.7, 0, 0.7, { biting = true, stateFor = 0.2 }) }), { path = path(10, 0, 1.9, 5), gait = "walk", speed = 1.9 })
    T.eq(out.bites, 1, "bites")
    T.truthy(math.abs(out.at - (D.biteLand - 0.2)) < 1e-6, "as it lands: " .. tostring(out.at))
end)

T.case("running from a faster one only puts being caught off", function()
    -- Eight tiles behind at 4.1 tiles/s against a jog of 3.7: it closes 0.4 tiles a second, and has the 6.95 tiles to
    -- arm's length in 17.4 s; setting off takes the survivor up to 0.42 s, which gives it 1.7 tiles of that.
    local out = Rollout.play(cast({ zed(1, -8, 0, 4.1, { lunge = 4.1 }) }), { path = path(12, 0, 3.7, 6), gait = "run", speed = 3.7 })
    T.eq(out.bites, 0, "not on the way")
    T.truthy(out.caught > 12.5 and out.caught < 17.5, "caught at " .. out.caught)
end)

T.case("a run that leads into a zombie is no way", function()
    -- One four tiles ahead, coming: the runner is in it within the second.
    local out = Rollout.play(cast({ zed(1, 4, 0, 0.7) }), { path = path(10, 0, 3.7, 5), gait = "run", speed = 3.7 })
    T.eq(out.bites, 1, "bites")
    T.truthy(out.bumped, "it ran into it")
    T.truthy(out.at < 1.5, "within the second or so: " .. out.at)
end)

T.case("at a walk it bumps nobody, but what it walks into bites", function()
    local out = Rollout.play(cast({ zed(1, 4, 0, 0.7) }), { path = path(10, 0, 1.9, 5), gait = "walk", speed = 1.9 })
    T.eq(out.bites, 1, "bites")
    T.truthy(not out.bumped, "no bump at a walk")
end)

T.case("a tall fence cuts off what follows, a low one only holds it up", function()
    -- A fast zombie three tiles behind; the fence is crossed two tiles on (after 2 / 3.7 s).
    local tall = path(10, 0, 3.7, 5)
    tall.bars = { { t = tall.t[1], holds = math.huge } }
    local out = Rollout.play(cast({ zed(1, -3, 0, 1.3) }), { path = tall, gait = "run", speed = 3.7 })
    T.eq(out.left, 0, "nobody follows")
    T.eq(out.slack, math.huge, "slack")
    local low = path(10, 0, 3.7, 5)
    low.bars = { { t = low.t[1], holds = 2 } }
    out = Rollout.play(cast({ zed(1, -3, 0, 1.3) }), { path = low, gait = "run", speed = 3.7 })
    T.eq(out.left, 1, "it follows")
    -- At the end it is the three tiles, what the survivor gained over 10 / 3.7 s (2.4 tiles/s), and two seconds behind.
    T.truthy(out.slack > (3 + 2.4 * 2.7 - 1.3 * 0.5 - Model.REACH) / 1.3, "slack " .. out.slack)
end)

T.case("one that has not noticed stays where it is as a rule, and comes at the worst", function()
    local idle = { zed(1, 6, 0, 0.7, { engaged = false, targetsMe = false, approach = 0 }) }
    local usual = Rollout.play(cast(idle, Rules.normal), { fight = true })
    T.eq(usual.kills, 0, "left alone")
    T.eq(usual.cleared, 0, "nothing comes")
    local worst = Rollout.play(cast(idle, D), { fight = true })
    T.eq(worst.kills, 1, "it came")
end)

T.case("what the survivor is committed to keeps it from leaving", function()
    -- A second into a strike that lasts one more: a zombie two tiles off at 1.3 tiles/s is on it before it can go.
    local c = Rollout.cast({ me = { x = 0, y = 0, fx = 1, fy = 0 }, summary = { all = { zed(1, 2, 0, 1.3) } }, prof = axe, busy = 1.5 }, D)
    local out = Rollout.play(c, { path = path(-10, 0, 3.7, 5), gait = "run", speed = 3.7 })
    T.eq(out.bites, 1, "bites")
end)

T.case("a fight broken off is left along the path, once free of the strike under way", function()
    -- A shambler five tiles off: left after a second (it is still three and a half tiles away), ten tiles are run in 2.7 s
    -- and it is never met. Left only after it has come (seven seconds: it is in reach after 5.4), a blow has landed first.
    local early = Rollout.play(cast({ zed(1, 5, 0, 0.7) }), { fight = true, leave = 1, path = path(-10, 0, 3.7, 5), gait = "run", speed = 3.7 })
    T.eq(early.bites, 0, "bites")
    T.eq(early.swings, 0, "no blow")
    T.near(early.x, -10, 0.01, "at the path's end")
    local late = Rollout.play(cast({ zed(1, 5, 0, 0.7) }), { fight = true, leave = 7, path = path(-10, 0, 3.7, 5), gait = "run", speed = 3.7 })
    T.eq(late.bites, 0, "bites")
    T.truthy(late.swings >= 1, "a blow first: " .. late.swings)
    T.near(late.x, -10, 0.01, "then away")
end)

T.case("two sprinters a moment apart cannot be struck and then left: the second bites in the swing", function()
    -- Both ten tiles off at 4.1 tiles/s from two sides, the second a tile behind: they are on the survivor after 2.2 s
    -- and 2.4 s, the swing at the first lasts about a second, and the way out is taken only at three.
    local zeds = { zed(1, 10, 0, 4.1, { lunge = 4.1 }), zed(2, -11, 0, 4.1, { lunge = 4.1 }) }
    local out = Rollout.play(cast(zeds), { fight = true, leave = 3, path = path(0, -20, 4.6, 5), gait = "sprint", speed = 4.6 })
    T.eq(out.bites, 1, "bites")
end)

T.case("a fight's horizon runs from its first blow, not from now", function()
    -- A shambler 28 tiles off at 0.7 tiles/s is in reach after 38 s: past the half minute a play runs, but the fight is
    -- played all the same, and it is killed.
    local out = Rollout.play(cast({ zed(1, 28, 0, 0.7) }), { fight = true })
    T.eq(out.kills, 1, "kills")
    T.truthy(out.cleared > 38, "after it has come: " .. tostring(out.cleared))
    -- One that never comes within that wait is not waited for beyond it: 80 tiles off, 113 s away.
    out = Rollout.play(cast({ zed(1, 80, 0, 0.7) }), { fight = true })
    T.eq(out.kills, 0, "kills")
    T.truthy(out.time <= Rollout.HORIZON + Rollout.APPROACH + 1, "ends: " .. out.time)
end)


T.case("bare hands: shoves put a lone shambler down and stomps at its head finish it, in the usual case", function()
    -- Usual luck: a shove knocks it over 0.45 of the time, so the third does (the coarse world counts the chances up);
    -- it lies for its fall, its lying and its getting up (some 6 s), and a stomp at the head does three times a body's.
    -- Repeated blows count more from the fourth on. It dies, and the survivor stops stamping in time for it rising.
    local N = Rules.normal
    local hands = { unarmed = true, range = 1.1, minRange = 0, angle = 0.5, hits = 1, damage = 0, endurance = 0.006, stomp = Rules.stomp({ strength = 5 }, N) }
    local c = Rollout.cast({ me = { x = 0, y = 0, fx = 1, fy = 0, endurance = 1, strength = 5 }, summary = { all = { zed(1, 4, 0, 0.62, { health = 1.95 }) } },
        prof = hands, character = { strength = 5, fitness = 5 } }, N)
    T.near(c.floorBlow, Rules.stomp({ strength = 5 }, N) * N.partDamage.head, 1e-9, "a stomp at the head")
    local out = Rollout.play(c, { fight = true, meet = true })
    T.eq(out.bites, 0, "bites")
    T.eq(out.kills, 1, "kills")
end)

T.case("a shut door holds by the zombies' blows on it, the engine's rule", function()
    -- GameFacts.thumps: the quickest thump lands 1 blow in its 1.25 s clip, 0.8 a second; a blow takes the zombie's
    -- strength (normal lore: 3) off the door's health with two or more at it. 1000 health against three: 1000 / (3 x 0.8
    -- x 3) = 138.9 s at the worst. Superhuman (5, and twice their number more a blow): 1000 / (3 x 0.8 x 11) = 37.9 s.
    T.near(Rules.doorHolds(1000, 3, { strength = 2 }, D), 1000 / 7.2, 1e-6, "three normal zombies")
    T.near(Rules.doorHolds(1000, 3, { strength = 1 }, D), 1000 / 26.4, 1e-6, "three superhuman ones")
    T.eq(Rules.doorHolds(1000, 1, { strength = 2 }, D), math.huge, "one alone does it no harm")
    T.eq(Rules.doorHolds(1000, 3, { strength = 2, cognition = 1 }, D), 0, "smart zombies open it")
    T.near(Rules.doorHolds(1000, 3, { strength = 2, cognition = 1 }, D, true), 1000 / 7.2, 1e-6, "unless it is locked")
end)

T.case("behind shut doors the survivor is out of reach for as long as they hold", function()
    -- Nothing near (ten tiles off): staying, the play ends at once; the doors' time is its slack, and only when it is
    -- beyond the play's horizon (30 s) is it out of every zombie's reach for the play.
    local short = Rollout.play(cast({ zed(1, 10, 0, 0.7) }), { act = { seconds = 0, away = true, holds = 10 } })
    T.truthy(not short.away, "ten seconds: not out of reach")
    T.near(short.slack, 10 - short.time, 1e-6, "its slack what is left of the doors' ten seconds as the play ends")
    local long = Rollout.play(cast({ zed(1, 10, 0, 0.7) }), { act = { seconds = 0, away = true, holds = 100 } })
    T.truthy(long.away, "a hundred: out of reach")
    local always = Rollout.play(cast({ zed(1, 10, 0, 0.7) }), { act = { seconds = 0, away = true } })
    T.truthy(always.away and always.slack == math.huge, "with nothing said of the doors, as before")
end)

T.case("a tall fence holds back those behind it for as long as their way round it takes", function()
    -- The survivor walks ten tiles east at 1.9, a bar at 1 s; a zombie three tiles behind at 1 tile/s. Cut off for good
    -- (no way round), it is out of the play; with a way round six tiles longer than straight across, it is six seconds
    -- later, and follows.
    local function walk(bar)
        local p = path(10, 0, 1.9, 5)
        p.bars = { bar }
        return Rollout.play(cast({ zed(1, -3, 0, 1.0) }), { path = p, gait = "walk", speed = 1.9 })
    end
    local cut = walk({ t = 1, holds = math.huge })
    T.eq(cut.left, 0, "cut off: nobody follows")
    local round = walk({ t = 1, holds = 3, round = 6 })
    T.eq(round.left, 1, "round it: it follows")
    T.truthy(round.slack < math.huge, "and comes on: slack " .. tostring(round.slack))
end)

T.case("a window holds until it is broken and the first zombie has climbed through", function()
    -- IsoWindow.Thump: each blow takes the zombie's strength off its health, a lone zombie's too. 200 health against
    -- one normal zombie (3) with the quickest thump (0.8 a second): 200 / 2.4 = 83.3 s, then the climb through, at
    -- the worst its soonest (Rules.climbing). An open or broken one is climbed through at once; smart zombies open one
    -- that is not locked; with nobody after the survivor it holds for good.
    local climb = Rules.climbing({ kind = "window" }, 0, D).over
    T.near(Rules.windowHolds(200, 1, { strength = 2 }, D), 200 / 2.4 + climb, 1e-6, "shut")
    T.near(Rules.windowHolds(200, 1, { strength = 2 }, D, false, true), climb, 1e-6, "open")
    T.near(Rules.windowHolds(200, 1, { strength = 2, cognition = 1 }, D), climb, 1e-6, "smart zombies open it")
    T.near(Rules.windowHolds(200, 1, { strength = 2, cognition = 1 }, D, true), 200 / 2.4 + climb, 1e-6, "unless it is locked")
    T.eq(Rules.windowHolds(200, 0, { strength = 2 }, D), math.huge, "nobody after the survivor")
end)

-- Shut in a room (Sense.shutIn): the room is x from -3 to 1 and y from -2 to 2, its one door on the edge at x = 1
-- (inside 0.5, outside 1.5). Three fast shamblers wait outside it. The door's health is set so that three of them take
-- twelve seconds to break it at the worst (Rules.doorHolds: health over their blows a second, the engine's formula).
local room = { inside = function(x, y) return x >= -3 and x < 1 and y >= -2 and y < 2 end, lore = {},
    entries = { { kind = "door", x = 0.5, y = 0.5, outX = 1.5, outY = 0.5, locked = true,
        health = 12 * 3 * D.thumpRate * Rules.engine.zombieStrength[2] } } }
local outside = function() return { zed(1, 3, 0, 1.9, { shutOut = true }), zed(2, 3, 1, 1.9, { shutOut = true }),
    zed(3, 4, 0, 1.9, { shutOut = true }) } end

T.case("the weakest of a room's doors and windows is the gate, and holds as that one does", function()
    local weak = { kind = "door", health = 50, locked = true }
    local held, gate = Rules.shutHolds({ lore = {}, entries = { { kind = "door", health = 100, locked = true }, weak } }, 3, D)
    T.truthy(gate == weak, "the gate is the weaker door")
    T.near(held, Rules.doorHolds(50, 3, {}, D, true), 1e-9, "it holds as that door does")
    T.eq(Rules.shutHolds({ lore = {}, entries = { weak } }, 1, D), math.huge, "one zombie alone never breaks a door")
end)

T.case("shut in a room, those outside it come at the survivor no sooner than its door gives", function()
    local c = cast(outside(), D, { shut = room })
    for i = 1, c.n do T.truthy(c.zw[i] >= 12 - 1e-9, "none is in before the door gives: " .. c.zw[i]) end
    T.truthy(c.zw[2] > c.zw[1] and c.zw[3] > c.zw[2], "they come in one after another")
    local shut = Rollout.play(c, { fight = true, horizon = 11 })
    T.truthy(shut.bites == 0 or shut.at >= 12, "no bite before the door gives: " .. tostring(shut.at))
    -- The same three without the door: within a second and a half they are at the survivor.
    local open = Rollout.play(cast({ zed(1, 3, 0, 1.9), zed(2, 3, 1, 1.9), zed(3, 4, 0, 1.9) }, D), { fight = true, horizon = 11 })
    T.truthy(open.close < 1.5, "without the door they come on: " .. open.close)
end)

T.case("going out of the room opens its door to those behind it", function()
    -- Out through the door and five tiles on, at a run: past the three that were waiting at it.
    local out = Rollout.play(cast(outside(), D, { shut = room }), { path = path(5, 0, 3.7, 5), gait = "run", speed = 3.7, horizon = 11 })
    T.truthy(out.bites >= 1 and out.at < 12, "they bite it as it goes out, long before the door would have given: " .. tostring(out.at))
end)

T.case("a throw comes down 1.08 times as far as it was aimed, 77 thirtieths of a second after it leaves the hand", function()
    -- By hand from the engine's flight (IsoGameCharacter.Throw, IsoMolotovCocktail, IsoPhysicsObject.update): it starts at
    -- 0.4 of the aim a tick, loses a tenth of its speed a tick and goes 3 times 0.9 of what it lost, so 2.7 x 0.4 = 1.08
    -- of the aim in all; from 0.6 up it falls 0.005 a tick more to 0.02, at 0.4 of that (0.002, 0.004, 0.006, then
    -- 0.008 a tick), and is under the floor in the 77th tick.
    local dx, dy, ticks, scatter = Rules.flight(8, 0, 10)
    T.near(dx, 8.64, 0.01, "how far")
    T.eq(dy, 0, "straight on")
    T.eq(ticks, 77, "ticks in the air")
    T.near(scatter, 0.54, 0.01, "its scatter, 2.7 x 0.2 either way")
    local fx, fy = Rules.flight(14, 3, 10)
    T.near(fx, 10.8, 0.01, "no farther than its reach along an axis")
    T.near(fy, 3.24, 0.01, "the other axis as aimed")
end)

T.case("a pipe bomb's blast does its power over 20 to twice that: 4.5 at the worst, 6.75 as a rule", function()
    T.near(Rules.blastDamage(90, 0, D), 4.5, 1e-9, "at the worst")
    T.near(Rules.blastDamage(90, 0, Rules.normal), 6.75, 1e-9, "as a rule")
    T.near(Rules.blastDamage(150, 0, D), 5, 1e-9, "power counts up to 100")
    T.eq(Rules.blastReach(20), 15, "a blast reaches 15 tiles at most")
end)

T.case("a landing from one floor with a third of a load costs 28 health as a rule, 38 at the worst", function()
    -- By hand (handleLandingImpact): its speed, sqrt(2 x 5.0010414 x 1), over a hard fall's, sqrt(2 x 5.0010414 x 1.5), is
    -- 0.8165; eased, 1 - 0.1835^2 = 0.9663; times 115, 111.1; times the load 0.34, 37.8 at the worst roll (1); at the usual
    -- roll (0.75), and spared one time in 80, 27.98 (run p36's drop cost 28).
    local f = { load = 0.34 }
    T.near((Rules.fall(1, f, D)), 37.78, 0.01, "at the worst")
    T.near((Rules.fall(1, f, Rules.normal)), 27.98, 0.01, "as a rule")
    local _, kills, knees = Rules.fall(1, f, D)
    T.truthy(not kills and not knees, "a light landing: on its feet")
    local _, _, hard = Rules.fall(2, f, D)
    T.truthy(hard, "two floors land it on its knees")
    local _, dies = Rules.fall(4, f, D)
    T.truthy(dies, "four floors kill it at the worst")
    T.eq((Rules.fall(0.4, f, D)), 0, "under half a floor does nothing")
end)

T.case("a blast kills what is within its reach as it goes off, and hurts a survivor within it", function()
    -- Three shamblers (0.6 tiles/s) 10 to 11 tiles off, a blast at 9.5 tiles at 3 s: by then they have come 1.8 tiles, all
    -- within 5.5 of it, and the survivor is 9.5 off it, outside the 8.3 that would hurt it.
    local out = Rollout.play(cast({ zed(1, 10, 0, 0.6), zed(2, 10.5, 0.5, 0.6), zed(3, 11, -0.5, 0.6) }, D),
        { fight = true, hold = 2, blast = { at = 3, x = 9.5, y = 0, kill = 5.5, reach = 8.3, damage = 4.5 } })
    T.eq(out.kills, 3, "all three")
    T.eq(out.blastKills, 3, "all by the blast")
    T.eq(out.bites, 0, "the survivor outside its reach")
    T.truthy(out.cleared and out.cleared <= 3.5 + 1e-9, "nothing left to fight once it has gone off: " .. tostring(out.cleared))
    local near = Rollout.play(cast({ zed(1, 10, 0, 0.6) }, D), { fight = true, blast = { at = 3, x = 5, y = 0, kill = 5.5, reach = 8.3, damage = 4.5 } })
    T.truthy(near.blasted and near.bites == 1, "within its reach the survivor is hurt, as bad as a bite")
    -- (The survivor only standing four seconds, so that what the blast leaves is not fought.)
    -- A wall between it and the second (its line from the blast not clear): that one lives.
    local walled = Rollout.play(cast({ zed(1, 10, 0, 0.6), zed(2, 10.5, 0.5, 0.6) }, D), { act = { seconds = 4 },
        blast = { at = 3, x = 9.5, y = 0, kill = 5.5, reach = 8.3, damage = 4.5, clear = { true, false } } })
    T.eq(walled.kills, 1, "the one behind the wall lives")
    -- Less damage than its health (5): hurt by 4.5 of it, not killed.
    local tough = Rollout.play(cast({ zed(1, 10, 0, 0.6, { health = 5 }) }, D), { act = { seconds = 4 },
        blast = { at = 3, x = 9.5, y = 0, kill = 5.5, reach = 8.3, damage = 4.5 } })
    T.eq(tough.kills, 0, "a zombie with more health than the blast does lives")
    T.near(tough.dealt, 0.9, 1e-9, "what the blast did of a kill")
end)

T.case("fire kills a zombie only in the minutes the engine's burn rate gives it", function()
    -- 0.0038 over 20 a tick, 48 ticks a second: 1.95 health in 213.8 s.
    T.near(Rules.burnSeconds(1.95, 0.0038), 213.8, 0.1, "burn time")
    local out = Rollout.play(cast({ zed(1, 10, 0, 0.6) }, D), { act = { seconds = 10 },
        blast = { at = 3, x = 9.5, y = 0, kill = 4, reach = 5, burn = 0.0038 } })
    T.eq(out.kills, 0, "none burns to death within the play")
    T.eq(out.blastKills, 0, "the fire it set made no kill of it")
end)

T.case("through a door that gives they come one body's width apart, at their pace", function()
    -- The engine keeps two zombies 0.6 tiles apart (two widths of 0.3: IsoMovingObject.separate); at 1.9 tiles/s one
    -- comes through 0.6 / 1.9 = 0.316 s after the one before.
    local c = cast(outside(), D, { shut = room })
    T.near(c.zw[2] - c.zw[1], 0.6 / 1.9, 1e-6, "the second after the first")
    T.near(c.zw[3] - c.zw[2], 0.6 / 1.9, 1e-6, "the third after the second")
end)

T.case("a car's seat holds by its window, a blow of each zombie's strength at the car thumps' pace", function()
    -- AttackVehicleState: open or broken, nothing holds; no window in a shut door, it holds for good; else the window's
    -- health over the blows of all at the seat (the worst: the quickest thump, GameFacts.carThumps, and the lore's
    -- strongest, 3 for normal strength).
    T.eq(Rules.carHolds({ exposed = true }, 2, {}, D), 0, "an open door or a broken window holds nothing")
    T.eq(Rules.carHolds({}, 2, {}, D), math.huge, "a door with no window holds for good")
    local most = 0
    for _, k in pairs(require("ZedWatch/GameFacts").carThumps) do most = math.max(most, k.hits / k.seconds) end
    T.near(Rules.carHolds({ health = 100 }, 2, { strength = 2 }, D), 100 / (2 * most * 3), 1e-9, "health over their blows")
end)

T.case("getting up takes the game's own get-up, slowest at the worst, quick only when it panics", function()
    local g = require("ZedWatch/GameFacts").getUp
    T.near(Rules.getUpTime(false, false, D), g.ground[2], 1e-9, "from the ground, at its pace")
    T.near(Rules.getUpTime(true, true, D), g.furnitureQuick[2], 1e-9, "from furniture, quick")
    T.truthy(g.groundQuick[2] < g.ground[2], "quick is quicker")
end)

T.case("a bite that lands before a blast in the same step stands: the blast does not undo it", function()
    -- A zombie at hand, its bite under way and landing 0.05 s from now (the engine's bite lands biteLand after it
    -- starts); a blast that would kill it goes off at 0.1 s, away from the survivor. The bite comes first.
    local z = zed(1, 0.6, 0, 0.6, { biting = true, stateFor = D.biteLand - 0.05 })
    local out = Rollout.play(cast({ z }, D), { act = { seconds = 1 },
        blast = { at = 0.1, x = 0.6, y = 0, kill = 5, reach = 0.1, damage = 100 } })
    T.eq(out.bites, 1, "bitten before the blast")
end)

local function blindPursuit(watchers)
    local bonus, memory, listen, soundInterval = Rules.pursuitTimes({}, 800/48)
    return { watchers = watchers, view = 20, bonus = bonus, memory = memory, listen = listen, soundInterval = soundInterval,
        observe = function() return 0 end,
        clear = function() return true end,
        tile = function() return { room = false } end }
end

T.case("doom tests a legal idle wander to a point ahead on the survivor's route", function()
    local me = {x=.5,y=.5,z=0,fx=1,fy=0}
    local z = {x=8.5,y=4.5,z=0,speed=1,lunge=1,hearing=0}
    local p = blindPursuit({})
    local c = Rollout.cast({me=me,prof={unarmed=true},summary={all={z}}},D,p)
    local path = {n=1,x={40.5},y={.5},t={20}}
    local out = Rollout.play(c,{path=path,gait="walk",speed=2})
    -- ZombieIdleState can choose (0,-4) when its timer expires. That puts
    -- the walker at x=8.5 in four seconds as the survivor crosses y=.5.
    T.eq(out.bites,1)
    T.truthy(out.at and out.at < 5)
end)

T.case("separation is measured when the survivor reaches the commanded waypoint", function()
    local me = {x=.5,y=.5,z=0,fx=1,fy=0}
    local z = {x=-9.5,y=.5,z=0,speed=1,lunge=0,targetsMe=true,hunting=true}
    local p = blindPursuit({[z]={known=true}})
    local c = Rollout.cast({me=me,prof={unarmed=true},summary={all={z}}},Rules.normal,p)
    local function travel(seconds)
        local path = {n=1,x={12.5},y={.5},t={seconds}}
        return Rollout.play(c,{path=path,gait="walk"})
    end
    local slow, fast = travel(6), travel(3)
    -- The same walker's advance is three tiles shorter at the earlier arrival.
    T.near(fast.pathGap - slow.pathGap,3,.05)
    T.eq(fast.lost,0)
    T.eq(slow.lost,0)
end)

T.case("an observed stair path can bring a pursuer onto the survivor's floor", function()
    local me = {x=.5,y=.5,z=0,fx=1,fy=0}
    local z = {x=2.5,y=.5,z=1,speed=1,lunge=1,targetsMe=true,pathX=.5,pathY=.5,pathZ=0}
    local p = blindPursuit({[z]={known=true}})
    local function hold()
        return Rollout.play(Rollout.cast({me=me,prof={unarmed=true},summary={all={z}}},D,p),{settle=true})
    end
    T.eq(hold().bites,0,"no observed connection between floors")
    z.pathLength = 6
    local out = hold()
    -- Six tiles at a tile per second brings the zombie onto the hold square.
    T.eq(out.bites,1)
    T.truthy(out.at and out.at >= 5.5 and out.at < 7)
end)

T.case("opening a gap to a pursuer with sight does not clear its target", function()
    local me = {x=.5,y=.5,z=0}
    local z = {x=12.5,y=.5,z=0,speed=.6,lunge=0,targetsMe=true,hunting=true}
    local p = blindPursuit({[z]={known=true}})
    p.observe = function() return math.huge end
    local path = {n=1,x={-2.5},y={.5},t={3/1.9}}
    local c = Rollout.cast({me=me,prof={unarmed=true},summary={all={z}}},D,p)
    local out = Rollout.play(c,{path=path,gait="walk",speed=1.9})
    -- Three tiles of walking gains over two tiles on a 0.6 tiles/s zombie.
    -- Every sighting renews pursuit through that short route.
    T.eq(out.targets,1)
    T.eq(out.lost,0)
end)

T.case("the listener can walk ten tiles in thirty seconds even if it never hears us", function()
    local me = {x=.5,y=.5,z=0}
    local z = {x=10.5,y=.5,z=0,speed=.5,lunge=0,hearing=0}
    local p = blindPursuit({})
    p.clear = function() return false end
    local view = {me=me,prof={unarmed=true},summary={all={z}}}
    T.eq(Rollout.play(Rollout.cast(view,Rules.normal,p),{settle=true}).bites,0)
    local doom = Rollout.play(Rollout.cast(view,D,p),{settle=true})
    T.eq(doom.bites,1)
    -- At half a tile per second, the watcher reaches bite range within twenty seconds.
    T.truthy(doom.at < 21)
end)

T.case("lost sight sends a pursuer to its last seen square until memory expires", function()
    local me = {x=.5,y=.5,z=0}
    local z = {x=-3.5,y=.5,z=0,speed=1,lunge=0,targetsMe=true,hunting=true}
    local w = {known=false,unseen=15,goalX=-3.5,goalY=4.5}
    local p = blindPursuit({[z]=w})
    local function hold(seconds)
        return Rollout.play(Rollout.cast({me=me,prof={unarmed=true},summary={all={z}}},Rules.normal,p),
            {settle=true,horizon=seconds})
    end
    -- With 15 s unseen, the engine's 800/48 s memory has 1 2/3 s left. At
    -- two seconds the target is gone but the four-tile path has not finished.
    local searching = hold(2)
    T.eq(searching.hunting,1,"finishes walking to the last-known square")
    T.eq(searching.lost,0)
    local still = hold(5)
    T.eq(still.bites,0,"the old destination is four tiles north")
    T.eq(still.hunting,0)
    T.eq(still.lost,1)
    w.goalX,w.goalY = me.x,me.y
    T.eq(hold(8).bites,1,"the last seen square is where the survivor is standing")
end)

T.case("an unconfirmed step redirects the path only after the engine permits sound response", function()
    local me = {x=.5,y=.5,z=0}
    local z = {x=-4.5,y=.5,z=0,speed=1,lunge=0,targetsMe=true,hunting=true}
    local w = {known=false,unseen=0,goalX=-4.5,goalY=4.5}
    local p = blindPursuit({[z]=w})
    local function walk(gait)
        local path = {n=1,x={1.5},y={.5},t={1}}
        return Rollout.play(Rollout.cast({me=me,prof={unarmed=true},summary={all={z}}},Rules.normal,p),
            {path=path, gait=gait, settle=true, horizon=12})
    end
    T.eq(walk("walk").bites,0,"the walk ends well before 240/48 seconds without a sighting")
    w.unseen = 15
    T.eq(walk("walk").bites,1,"a walk from five to six tiles away is within seven tiles")
    T.eq(walk("sneak").bites,0,"sneaking is audible within fewer than five tiles")
end)

T.case("forced sightings update the last square without renewing memory", function()
    local me = {x=.5,y=.5,z=0}
    local z = {x=-10.5,y=.5,z=0,speed=1,lunge=0,targetsMe=true,hunting=true}
    local p = blindPursuit({[z]={known=true,unseen=14,goalX=-10.5,goalY=4.5}})
    p.observe = function(_, _, _, _, _, _, _, _, _, forced) return forced and math.huge or 0 end
    p.clear = function() return false end
    p.attackClear = p.clear
    local out = Rollout.play(Rollout.cast({me=me,prof={unarmed=true},summary={all={z}}},Rules.normal,p),
        {settle=true,horizon=12})
    T.eq(out.bites,0)
    T.eq(out.hunting,0,"the remaining bonus is one second and the last-known path is eleven tiles")
    T.eq(out.lost,1)
end)

T.case("a two-leg route can return while a pursuer finishes investigating its old square", function()
    local me = {x=.5,y=.5,z=0}
    local z = {x=-2.5,y=.5,z=0,speed=1.2,lunge=0,hearing=0,targetsMe=true,hunting=true}
    local w = {known=false,unseen=15,goalX=-2.5,goalY=6.5}
    local p = blindPursuit({[z]=w})
    local path = {n=2,x={.5,.5},y={-4.5,.5},t={2.5,5}}
    local function play()
        local c = Rollout.cast({me=me,prof={unarmed=true},summary={all={z}}},Rules.normal,p)
        return Rollout.play(c,{path=path,gait="sneak",settle=true,horizon=12})
    end
    -- It investigates six tiles north at 1.2 tiles/s, staying at least three tiles
    -- west of both legs. The memory and the five-second walk are both over by arrival.
    local out = play()
    T.eq(out.bites,0)
    T.eq(out.lost,1)
    T.eq(out.x,me.x)
    T.eq(out.y,me.y)
    w.known, w.unseen = true, 0
    T.eq(play().bites,1,"the same return is unsafe while its bonus gives it the actual target")
end)

T.case("a tall barrier can block a pursuer that still knows the survivor's position", function()
    local me = {x=.5,y=.5,z=0}
    local z = {x=6.5,y=.5,z=0,speed=1,lunge=0,targetsMe=true}
    local p = blindPursuit({[z]={known=true}})
    p.observe = function() return math.huge end
    local c = Rollout.cast({me=me,prof={unarmed=true},summary={all={z}}},D,p)
    local path = {n=2,x={-.5,-2.5},y={.5,.5},t={1,3}, bars={
        {t=1,holds=math.huge,wall={x=.5,y=.5,dx=-1,dy=0}}
    }}
    local out = Rollout.play(c,{path=path,gait="walk",settle=true})
    T.eq(out.bites,0,"the zombie cannot cross the tall fence")
    T.eq(out.hunting,1,"the zombie can still see through the fence")
    T.eq(out.lost,0)
end)

T.case("the shared pursuit forecast hears the window at the pane's square", function()
    local me = {x=.5,y=.5,z=0}
    local z = {x=22.5,y=.5,z=0,speed=1,lunge=0,room=false}
    local cast = Rollout.cast({me=me,prof={unarmed=true},summary={all={z}}},D,blindPursuit({}))
    local function breakWindow(x)
        return Rollout.play(cast,{act={seconds=2,sound={radius=20, at=1, x=x, y=.5, z=0, room=false}}})
    end
    -- The engine floors the sound source square. The pane at x=10 is 12.5
    -- tiles away, and the survivor's square at x=0 is 22.5 tiles away.
    T.eq(breakWindow(10.5).hunting,1,"the listener investigates the pane")
    T.eq(breakWindow(me.x).hunting,0,"the same sound is outside hearing from the survivor's square")
end)

T.case("a bite already in progress can land while a sound has a goal on another floor", function()
    local me = {x=.5,y=.5,z=0}
    local z = {x=1.38,y=.5,z=0,speed=1,lunge=0,biting=true,hears=true}
    local p = blindPursuit({[z]={known=false,goalX=1.5,goalY=.5,goalZ=1}})
    local c = Rollout.cast({me=me,prof={unarmed=true},summary={all={z}}},D,p)
    local out = Rollout.play(c,{settle=true})
    -- At 0.88 tiles the survivor is beyond the reach to start a new bite
    -- but within the one-tile reaction reach of the bite already in flight.
    T.eq(out.bites,1)
end)

T.case("doom assumes a remote pursuer can still know the survivor's location", function()
    local me = {x=.5,y=.5,z=0}
    local z = {x=5.5,y=.5,z=0,speed=1,lunge=0,targetsMe=true}
    local p = blindPursuit({[z]={known=false,unseen=20,goalX=5.5,goalY=60.5}})
    local view = {me=me,prof={unarmed=true},summary={all={z}}}
    -- A local zombie following the old location paths away for longer than
    -- the forecast. A stale remote flag cannot support that conclusion.
    T.eq(Rollout.play(Rollout.cast(view,D,p),{settle=true}).bites,0)
    z.remote = true
    local remote = Rollout.play(Rollout.cast(view,D,p),{settle=true})
    T.eq(remote.bites,1)
    T.truthy(remote.at < 6)
end)

T.case("losing sight alone cannot cancel a bite already in progress", function()
    local me = {x=.5,y=.5,z=0}
    local z = {x=1.38,y=.5,z=0,speed=1,lunge=0,biting=true,targetsMe=true}
    local p = blindPursuit({[z]={known=true}})
    p.clear = function() return false end
    local c = Rollout.cast({me=me,prof={unarmed=true},summary={all={z}}},D,p)
    -- The bite is within reaction reach. AttackCollisionCheck does not test line of sight.
    T.eq(Rollout.play(c,{settle=true}).bites,1)
    -- The attack still needs an unobstructed edge at the damage event.
    p.biteClear = function(ax, _, bx) return math.floor(ax) == math.floor(bx) end
    T.eq(Rollout.play(c,{settle=true,horizon=1}).bites,0)
end)

T.case("a distant watcher that never acquires the survivor does not delay clearing a fight", function()
    local me = {x=.5,y=.5,z=0}
    local coming = {x=2.5,y=.5,z=0,speed=1,lunge=0,health=.1,targetsMe=true}
    local idle = {x=19.5,y=.5,z=0,speed=.6,lunge=0}
    local p = blindPursuit({[coming]={known=true}})
    p.observe = function(z) return z == coming and math.huge or .0001 end
    local c = Rollout.cast({me=me,prof=axe,summary={all={coming,idle}}},Rules.normal,p)
    local result = Rollout.play(c,{fight=true})
    -- The first blow can kill the 0.1-health pursuer. At this rate the other
    -- zombie would need more than 6,000 seconds to reach median acquisition.
    T.eq(result.kills,1)
    T.truthy(result.cleared and result.cleared < 5)
end)

T.case("walking up to an idle zombie can land a blow before it acquires the survivor", function()
    local me = {x=.5,y=.5,z=0,fx=1,fy=0}
    local z = {x=2.5,y=.5,z=0,speed=1,lunge=0,health=.1,hearing=0}
    local c = Rollout.cast({me=me,prof=axe,summary={all={z}}},Rules.normal,blindPursuit({}))
    T.eq(Rollout.play(c,{fight=true}).kills,0)
    local meet = Rollout.play(c,{fight=true,meet=true})
    -- The axe can reach this zombie before its bite radius and kill it in one blow.
    T.eq(meet.first.kind,"meet")
    T.eq(meet.kills,1)
    T.eq(meet.bites,0)
end)

T.case("doom keeps the approach possible after the last-known square is reached", function()
    local me = {x=.5,y=.5,z=0}
    local z = {x=.5,y=4.5,z=0,speed=1,lunge=0,targetsMe=true}
    local p = blindPursuit({[z]={known=false,unseen=16,goalX=.5,goalY=6.5}})
    p.clear = function() return false end
    local view = {me=me,prof={unarmed=true},summary={all={z}}}
    local normal = Rollout.play(Rollout.cast(view,Rules.normal,p),{settle=true,horizon=12})
    T.eq(normal.bites,0)
    T.eq(normal.lost,1)
    local doom = Rollout.play(Rollout.cast(view,D,p),{settle=true,horizon=12})
    -- Two tiles to the old square, then six back to the survivor. At one
    -- tile/s, that still fits within twelve seconds including the bite.
    T.eq(doom.bites,1)
    T.truthy(doom.at > 6 and doom.at < 10)
end)

T.case("doom catches a running collision between coarse samples", function()
    local me = {x=.5,y=.5,z=0,lx=1,ly=0}
    local speed = Model.playerPrior.sprint
    local distance = speed * Rollout.FAR_DT
    local z = {x=me.x+distance/2,y=.5,z=0,speed=.05,lunge=0}
    local p = blindPursuit({})
    local rule = Rules.with("doom",{moveStart=0,moveTurn=0,moveBack=0,latency=0,jitter=0})
    local cast = Rollout.cast({me=me,prof={unarmed=true},summary={all={z}}},rule,p)
    local path = {n=1,x={me.x+distance},y={.5},t={Rollout.FAR_DT}}
    -- Both endpoints are outside bump reach. The survivor crosses the
    -- zombie's square before the next sample.
    T.truthy(distance/2 > rule.bumpReach)
    T.truthy(Rollout.play(cast,{path=path,gait="sprint",speed=speed}).bumped)
end)
