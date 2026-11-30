local T = require "helper"
local Threat = require "ZedWatch/Threat"
local Trigger = require "ZedWatch/Trigger"

local function input(activity, extra)
    local i = { level = Threat.THREAT, minTtc = 9, engaged = 1, coverage = 0, endurance = 1, activity = activity }
    for k, v in pairs(extra or {}) do i[k] = v end
    return i
end
local function opts(level, extra)
    local o = { autoLevel = level, assist = true, fightTakeover = false, reclaimCooldown = 20 }
    for k, v in pairs(extra or {}) do o[k] = v end
    return o
end

T.case("asleep survivor is protected at the lowest level", function()
    T.eq(Trigger.evaluate(input("asleep", { minTtc = 60 }), opts(1)).engage, true, "engage")
end)

T.case("busy survivor needs level 2", function()
    T.eq(Trigger.evaluate(input("busy"), opts(1)).engage, false, "level 1")
    T.eq(Trigger.evaluate(input("busy"), opts(2)).engage, true, "level 2, 9 s <= 11 s lead")
    T.eq(Trigger.evaluate(input("busy", { minTtc = 20 }), opts(2)).engage, false, "20 s away: keep watching")
end)

T.case("sitting gets more lead time than busy", function()
    T.eq(Trigger.evaluate(input("sitting", { minTtc = 13 }), opts(2)).engage, true, "13 s <= 14 s")
    T.eq(Trigger.evaluate(input("busy", { minTtc = 13 }), opts(2)).engage, false, "13 s > 11 s")
end)

T.case("a moving player is only taken over at level 3 and in danger", function()
    T.eq(Trigger.evaluate(input("moving", { level = Threat.DANGER, minTtc = 4 }), opts(2)).engage, false, "level 2")
    T.eq(Trigger.evaluate(input("moving", { level = Threat.DANGER, minTtc = 4 }), opts(3)).engage, true, "level 3")
end)

T.case("fighting keeps control and gets warnings", function()
    local d = Trigger.evaluate(input("fighting", { level = Threat.CRITICAL, minTtc = 0.5 }), opts(3))
    T.eq(d.engage, false, "engage")
    T.eq(d.assist, true, "assist")
end)

T.case("overwhelmed fighter is pulled out when allowed", function()
    local i = input("fighting", { level = Threat.CRITICAL, minTtc = 0.3, coverage = 0.7, endurance = 0.1, engaged = 3 })
    T.eq(Trigger.evaluate(i, opts(2, { fightTakeover = true })).engage, true, "engage")
    T.eq(Trigger.evaluate(i, opts(2)).engage, false, "option off")
end)

T.case("never while driving", function()
    T.eq(Trigger.evaluate(input("driving", { level = Threat.CRITICAL, minTtc = 0 }), opts(3)).engage, false, "engage")
end)

T.case("seated in a car at rest it takes over as on a chair, by what the seat holds", function()
    -- Fourteen seconds of lead, as sitting has: a pursuer 10 s off takes it over, one 20 s off does not.
    T.eq(Trigger.evaluate(input("seated", { level = Threat.THREAT, minTtc = 10 }), opts(2)).engage, true, "near")
    T.eq(Trigger.evaluate(input("seated", { level = Threat.THREAT, minTtc = 20 }), opts(2)).engage, false, "far")
    T.eq(Trigger.evaluate(input("seated", { level = Threat.THREAT, minTtc = 10 }), opts(1)).engage, false, "level 1: only asleep or away")
end)

T.case("recent reclaim is respected unless away", function()
    T.eq(Trigger.evaluate(input("busy", { sinceReclaim = 5 }), opts(2)).engage, false, "busy")
    T.eq(Trigger.evaluate(input("afk", { sinceReclaim = 5 }), opts(2)).engage, true, "away")
end)

T.case("calm never engages", function()
    T.eq(Trigger.evaluate(input("asleep", { level = Threat.AWARE }), opts(3)).engage, false, "engage")
end)

T.case("encirclement stretches the lead time", function()
    -- idle lead 7 s; at enclosure 0.5 it becomes 7 * (1 + 2 * 0.5) = 14 s >= 12 s.
    T.eq(Trigger.evaluate(input("idle", { minTtc = 12 }), opts(2)).engage, false, "open ground")
    T.eq(Trigger.evaluate(input("idle", { minTtc = 12, enclosure = 0.5 }), opts(2)).engage, true, "encircled")
end)
