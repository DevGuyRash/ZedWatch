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

T.case("a tall fence's climb fails and struggles by the engine's rolls", function()
    -- The engine's score: 2 x Fitness + 2 x Strength + 2 x Nimble, less 5 a level of the endurance moodle and 8 of a heavy
    -- load; its root's whole part and one is the fail chance n: it fails one time in n and struggles one in half of n.
    -- Strength and Fitness 5: root of 20 is 4, n = 5. Both 8 and Nimble 4: root of 40 is 6, n = 7.
    local fail, struggle = Climb.wall({ strength = 5, fitness = 5, nimble = 0 })
    T.near(fail, 1 / 5, 1e-9, "average: fails")
    T.near(struggle, 1 / 2, 1e-9, "average: struggles")
    fail, struggle = Climb.wall({ strength = 8, fitness = 8, nimble = 4 })
    T.near(fail, 1 / 7, 1e-9, "veteran: fails")
    T.near(struggle, 1 / 3, 1e-9, "veteran: struggles")
    -- Weak, tired and loaded (2 x 2 + 2 x 2 - 5 - 8 is under nothing): n = 1, and it fails every time.
    fail = Climb.wall({ strength = 2, fitness = 2, nimble = 0, endurance = 1, heavy = 1 })
    T.near(fail, 1, 1e-9, "doomed: fails")
end)

T.case("under the sandbox's easy climbing no climb over a tall fence fails or is a struggle", function()
    -- ClimbOverWallState.setParams: with SandboxOptions.easyClimbing the climb is set to succeed and not to struggle,
    -- before the fail chance is looked at, whoever climbs.
    local fail, struggle = Climb.wall({ strength = 2, fitness = 2, nimble = 0, endurance = 1, heavy = 1 }, true)
    T.eq(fail, 0, "no fail")
    T.eq(struggle, 0, "no struggle")
end)

