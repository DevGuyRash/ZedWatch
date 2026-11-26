-- ZedWatch gait rules: what the engine does to a survivor at a gait. Pure Lua: no game API.
-- Which gait a way is taken at is the planner's (Planner.decide: the slowest at which the worst leaves the way safe).

local Rules = require "ZedWatch/Rules"

local Gait = {}

-- Sprinting into a zombie on its feet ends in a fall (Rules.bumpFall): no sprint with one this near.
Gait.SPRINT_CLEAR = Rules.engine.bumpReach + 0.5

-- The gait with zombies `zeds` about: no sprint with one on its feet at hand (SPRINT_CLEAR).
function Gait.clear(gait, zeds)
    if gait ~= "sprint" then return gait end
    for _, z in ipairs(zeds) do
        if z.dist <= Gait.SPRINT_CLEAR and not z.down and not z.crawling and not z.climbing then return "run" end
    end
    return gait
end

-- Chance (percent, before traits and fitness) that vaulting a fence at this gait trips the
-- survivor (Build 42 rolls it only for running or sprinting vaults): 10 for a sprint, 10 per
-- endurance moodle level, 13 per heavy-load level.
function Gait.vaultRisk(me, gait)
    if gait ~= "run" and gait ~= "sprint" then return 0 end
    local e = me.endurance or 1
    local level = (e > 0.75 and 0) or (e > 0.5 and 1) or (e > 0.25 and 2) or (e > 0.1 and 3) or 4
    return (gait == "sprint" and 10 or 0) + 10 * level + 13 * (me.heavyLoad or 0)
end

return Gait
