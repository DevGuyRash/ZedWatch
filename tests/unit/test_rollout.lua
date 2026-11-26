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
