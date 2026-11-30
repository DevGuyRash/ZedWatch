local T = require "helper"
local Gait = require "ZedWatch/Gait"
local Rules = require "ZedWatch/Rules"

-- What the engine does to a survivor at a gait. (Which gait a way is taken at is the planner's: test_planner.)

T.case("nobody sprints with a zombie on its feet at hand", function()
    local near = Rules.engine.bumpReach + 0.4
    T.eq(Gait.clear("sprint", { { dist = near } }), "run", "one on its feet at hand")
    T.eq(Gait.clear("sprint", { { dist = near, down = true } }), "sprint", "one on the floor")
    T.eq(Gait.clear("sprint", { { dist = near, crawling = true } }), "sprint", "a crawler")
    T.eq(Gait.clear("sprint", { { dist = near + 0.2 } }), "sprint", "one out of the way")
    T.eq(Gait.clear("run", { { dist = 0.5 } }), "run", "a jog is a jog")
end)

T.case("a vault trips more often tired, loaded and at a sprint", function()
    -- Build 42: 10 for a sprint, 10 per endurance moodle level, 13 per heavy-load level; walking never trips.
    T.eq(Gait.vaultRisk({ endurance = 0, heavyLoad = 4 }, "sprint"), 100, "102 on a roll out of 100 is certain")
    T.eq(Gait.vaultRisk({ endurance = 1 }, "walk"), 0, "walking")
    T.eq(Gait.vaultRisk({ endurance = 1 }, "run"), 0, "fresh, at a jog")
    T.eq(Gait.vaultRisk({ endurance = 1 }, "sprint"), 10, "fresh, at a sprint")
    T.eq(Gait.vaultRisk({ endurance = 0.4, heavyLoad = 1 }, "run"), 33, "two moodle levels and a heavy load")
end)
