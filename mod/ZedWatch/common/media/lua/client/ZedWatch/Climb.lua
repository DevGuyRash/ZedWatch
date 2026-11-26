-- ZedWatch climbing: sheet ropes and ladders as escapes. Pure Lua: no game API.
--
-- Zombies never climb ropes or ladders, so going up one leaves every pursuer behind that
-- cannot reach that floor by stairs. The costs are time (a slow climber spends seconds
-- within reach of the bottom) and, on ropes only, a fall. Both follow Build 42.22's own
-- formulas (IsoGameCharacter.getClimbRopeSpeed / getClimbingFailChanceFloat, ClimbState,
-- ClimbDownState), reproduced here from a plain "climber" table built by Sense:
--   { strength, fitness, nimble, endurance, drunk, heavy, pain,   -- perk and moodle levels
--     obese, overweight, clumsy, allThumbs, dextrous, burglar, gymnast }   -- traits
--
-- Time units: the engine advances climbs by GameTime's multiplier, about 30 units a second.

local Climb = {}

Climb.UNITS_PER_SECOND = 30
Climb.BITE_HEIGHT = 0.25        -- floors above the ground beyond a zombie's reach (it bites within 0.2)
Climb.FALL_SCALE_UP, Climb.FALL_SCALE_DOWN = 100, 300
Climb.SLACK = 0.8               -- seconds kept between the survivor being out of reach and the first zombie arriving

local SPEED_TABLE = { [0] = 0.04, 0.05, 0.06, 0.07, 0.16, 0.16, 0.18, 0.21, 0.23, 0.25, 0.28 }

-- Rope and ladder speed: the climber moves speed / 10 floors per engine unit. `up`
-- includes the load and weight penalties the engine applies when climbing up.
function Climb.speed(c, up)
    local level = math.max(c.strength or 0, c.fitness or 0) - ((c.drunk or 0) + (c.endurance or 0) + (c.pain or 0))
    if up then
        level = level - (c.heavy or 0)
        if c.obese then level = level - 2 elseif c.overweight then level = level - 1 end
    end
    if c.allThumbs then level = level - 1 elseif c.dextrous then level = level + 1 end
    if c.burglar then level = level + 1 end
    if c.gymnast then level = level + 1 end
    level = math.min(10, math.max(0, level))
    return SPEED_TABLE[level] * 0.5
end

-- The engine's climbing skill score: square root of a sum of perks, moodles and traits.
function Climb.skill(c)
    local v = 2 * (c.fitness or 0) + 2 * (c.strength or 0) + 2 * (c.nimble or 0)
        - 5 * (c.endurance or 0) - 8 * (c.drunk or 0) - 8 * (c.heavy or 0) - 5 * (c.pain or 0)
    if c.obese then v = v - 25 elseif c.overweight then v = v - 15 end
    if c.clumsy then v = v / 2 end
    if c.allThumbs then v = v - 4 elseif c.dextrous then v = v + 4 end
    if c.burglar then v = v + 4 end
    if c.gymnast then v = v + 4 end
    return math.floor(math.sqrt(math.max(0, v)))
end

-- Seconds to climb `floors` floors.
function Climb.seconds(c, floors, up)
    local perUnit = Climb.speed(c, up) / 10
    return floors / perUnit / Climb.UNITS_PER_SECOND
end

-- Chance of falling off a rope over a climb of `floors` floors (ladders never roll it).
-- The engine only starts rolling after the climb has lasted fallChance x 10 units, then
-- rolls 1 in fallChance every unit.
function Climb.fallRisk(c, floors, up)
    local chance = (Climb.skill(c) + 1) * (up and Climb.FALL_SCALE_UP or Climb.FALL_SCALE_DOWN)
    local units = Climb.seconds(c, floors, up) * Climb.UNITS_PER_SECOND
    local exposed = units - chance * 10
    if exposed <= 0 then return 0 end
    return 1 - (1 - 1 / chance) ^ exposed
end

-- Seconds a climber going up stays within a zombie's reach of the bottom.
function Climb.exposedSeconds(c)
    return Climb.seconds(c, Climb.BITE_HEIGHT, true)
end

-- Is this climb a safe escape? `walk` = seconds to the foot of the climb, `arrive` = when
-- the first zombie reaches it, `landing` = when the first zombie reaches the far end
-- (1e9 when none can). Returns ok, margin, why.
function Climb.judge(c, opt, walk, arrive, landing, emergency)
    local up = not opt.down
    local risk = opt.kind == "ladder" and 0 or Climb.fallRisk(c, opt.floors or 1, up)
    if risk > (emergency and 0.35 or 0.1) then return false, 0, string.format("%.0f%% chance to fall", risk * 100) end
    local climb = Climb.seconds(c, opt.floors or 1, up)
    -- Going up, only the first moments are exposed; going down, the whole climb ends where
    -- zombies on the ground may be waiting.
    -- Climbing out of a window onto a rope keeps us at the sill for `opt.exposed` seconds.
    local exposed = up and Climb.exposedSeconds(c) or (opt.exposed or 0)
    -- Trapped (no way out the planner trusts), the slack kept on top goes: a climb that only just makes it beats being
    -- pinned where the survivor is.
    local margin = arrive - (walk + exposed) - (emergency and 0 or Climb.SLACK)
    -- The far end must be clear when we get there, whichever way we climb.
    margin = math.min(margin, landing - (walk + climb) - 1.0)
    if margin < 0 then return false, margin, "they would reach us first" end
    return true, margin - risk * 10, up and "climb out of reach" or "climb down and away"
end

return Climb
