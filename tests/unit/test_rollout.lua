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

T.case("going on at a walk, what falls behind it or is left beyond where zombies find the survivor is lost, a sprinter never", function()
    -- At the worst a zombie finds the survivor again within 20 tiles (Rules.visionRadius: 20, eagle eyes 1.75 times, never
    -- over 20) and remembers it 1250 / 48 = 26.0 s (Rules.forget: the longest memory). Walking away to x = -3 at 1.9
    -- tiles/s, a shambler from x = 21 at 0.6 is past 20 tiles when the way ends and falls behind: lost. A sprinter from
    -- x = 25 at 4.6 closes the 5 tiles over 20 at 4.6 - 1.9 = 2.7 tiles/s in under 2 s, well within its memory: not lost.
    local way = { n = 1, x = { -3 }, y = { 0 }, t = { 3 / 1.9 } }
    local shambler = Rollout.play(cast({ zed(1, 21, 0, 0.6) }), { path = way, gait = "walk", speed = 1.9 })
    T.eq(shambler.lost, 1, "the shambler")
    local sprinter = Rollout.play(cast({ zed(1, 25, 0, 4.6) }), { path = way, gait = "walk", speed = 1.9 })
    T.eq(sprinter.lost, 0, "the sprinter")
    -- A shambler still within 20 tiles falls ever farther behind a walk, and is lost in time too; one faster than the
    -- walk (2.5 tiles/s) and within 20 tiles never is.
    local near = Rollout.play(cast({ zed(1, 12, 0, 0.6) }), { path = way, gait = "walk", speed = 1.9 })
    T.eq(near.lost, 1, "a shambler still within 20 tiles")
    local fast = Rollout.play(cast({ zed(1, 12, 0, 2.5) }), { path = way, gait = "walk", speed = 1.9 })
    T.eq(fast.lost, 0, "one faster than the walk, within 20 tiles")
    -- The gap opens at the pace along the line away from it: walking off sideways to (0, 3) from a shambler 12 tiles
    -- behind, that is 1.9 x 3 / 12.4 = 0.46 a second, under its 0.6: it is not shaken off. A way that leaves the
    -- survivor where it was (0.2 tiles) loses none.
    local aside = Rollout.play(cast({ zed(1, 12, 0, 0.6) }), { path = { n = 1, x = { 0 }, y = { 3 }, t = { 3 / 1.9 } },
        gait = "walk", speed = 1.9 })
    T.eq(aside.lost, 0, "walking off sideways")
    local stays = Rollout.play(cast({ zed(1, 21, 0, 0.6) }), { path = { n = 1, x = { -0.2 }, y = { 0 }, t = { 0.2 / 1.9 } },
        gait = "walk", speed = 1.9 })
    T.eq(stays.lost, 0, "a way that goes nowhere")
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

T.case("a pursuer without another sighting investigates its old destination and a heard step redirects it", function()
    local me = {x=.5,y=.5,z=0}
    local z = {x=-3.5,y=.5,z=0,speed=1,lunge=0,hunting=true}
    local w = {known=false,goalX=-3.5,goalY=4.5}
    local c = Rollout.cast({me=me,prof={unarmed=true},summary={all={z}}},Rules.normal,true)
    local function blind() return 0 end
    local opt = {floor=0, horizon=30, notice=blind, observe=blind, watchers={[z]=w}, bonus=720/48, memory=800/48}
    local still = Rollout.play(c,opt)
    T.eq(still.bites,0,"the old destination is four tiles north, away from the survivor")
    T.eq(still.hunting,0,"the path and the memory have both ended")
    w.goalX,w.goalY = me.x,me.y
    T.eq(Rollout.play(c,opt).bites,1,"losing sight on the final hiding square draws the pursuer there")
    w.goalX,w.goalY = -3.5,4.5
    opt.path = {n=1,x={1.5},y={.5},t={1}}
    opt.noise = function() return 7 end
    T.eq(Rollout.play(c,opt).bites,1,"the audible walk leads it to the survivor")
end)

T.case("an arrived route keeps forecasting the stationary survivor", function()
    local out = Rollout.play(cast({ zed(1, 6, 0, 4.08) }), { path = path(0, 0, 1.9, 1), gait = "walk", speed = 1.9 })
    T.eq(out.x, 0, "stands on the arrived tile")
    T.eq(out.lost, 0, "loses nobody")
    T.eq(out.bites, 1, "within six tiles the sprinter closes and bites")
    T.truthy(out.time > 1 and out.time < 3, "the sprinter closes in about 1.5 seconds before the bite")
    local quiet = Rollout.play(cast({}), { path = path(.2, 0, 1.9, 1), gait = "walk", speed = 1.9, horizon = 1.05 })
    T.eq(quiet.x, 0, "within Motor's arrival radius the survivor stands")
    T.near(quiet.time, 1.05, 1e-9, "an unbitten stand is played through the requested horizon")
end)

T.case("a goal within Motor's arrival radius is arrived however far the path winds to it", function()
    -- 0.6 tiles away in a straight line (Motor arrives within 0.7), 2.6 tiles round by the path: Motor stops at once.
    local detour = { n = 3, x = { 0, .6, .6 }, y = { 1, 1, 0 }, t = { 1 / 1.9, 1.6 / 1.9, 2.6 / 1.9 }, length = 2.6 }
    local out = Rollout.play(cast({}), { path = detour, gait = "walk", speed = 1.9, horizon = 1.05 })
    T.eq(out.x, 0, "stands where it is")
    T.eq(out.y, 0, "and does not walk the detour")
end)
