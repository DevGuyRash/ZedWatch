local T = require "helper"
local Climb = require "ZedWatch/Climb"

-- Expected values worked out by hand from Build 42.22's IsoGameCharacter.getClimbRopeSpeed,
-- getClimbingFailChanceFloat and ClimbState (see Climb.lua).
local fit = { strength = 5, fitness = 5, nimble = 0, endurance = 0, drunk = 0, heavy = 0, pain = 0 }
local weak = { strength = 0, fitness = 0, nimble = 0, endurance = 2, drunk = 0, heavy = 2, pain = 0 }

T.case("an average survivor climbs one floor in about four seconds", function()
    -- Level max(5, 5) = 5 -> 0.16 * 0.5 = 0.08; 0.008 floors per unit; 125 units = 4.17 s.
    T.near(Climb.speed(fit, true), 0.08, 1e-9, "speed")
    T.near(Climb.seconds(fit, 1, true), 125 / 30, 1e-6, "seconds")
    -- Measured in the lab with Strength 5 and Fitness 5: about 2.5 to 4 s, so this errs slow.
end)

T.case("one-floor rope climbs cannot fail", function()
    -- Skill floor(sqrt(2*5 + 2*5)) = 4; rolls start after (4 + 1) * 100 * 10 = 5000 units.
    T.eq(Climb.skill(fit), 4, "skill")
    T.eq(Climb.fallRisk(fit, 1, true), 0, "fit, one floor")
    -- Weakest climber: speed 0.02 -> 500 units a floor; rolls start after 100 * 10 = 1000.
    T.eq(Climb.fallRisk(weak, 1, true), 0, "weak, one floor")
end)

T.case("long slow climbs do risk a fall", function()
    -- Weak, three floors: 1500 units, 500 of them rolled at 1 in 100 -> 1 - 0.99^500.
    T.near(Climb.fallRisk(weak, 3, true), 1 - 0.99 ^ 500, 1e-9, "risk")
    -- Climbing down rolls three times less often and starts three times later: 3000 units.
    T.eq(Climb.fallRisk(weak, 3, false), 0, "down")
end)

T.case("load and weight slow a climb up but not down", function()
    local heavy = { strength = 5, fitness = 5, heavy = 2, obese = true }
    -- Up: 5 - 2 (load) - 2 (obese) = 1 -> 0.05 * 0.5; down ignores both: level 5.
    T.near(Climb.speed(heavy, true), 0.025, 1e-9, "up")
    T.near(Climb.speed(heavy, false), 0.08, 1e-9, "down")
end)
