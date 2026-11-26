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

T.case("a climb is safe only when we are off the ground before they arrive", function()
    local rope = { kind = "rope", down = false, floors = 1 }
    -- Off the ground after 0.25 / 0.008 / 30 = 1.04 s. Walk 2 s, zombie in 5 s:
    -- margin 5 - 3.04 - 0.8 = 1.16 s.
    local ok, margin = Climb.judge(fit, rope, 2, 5, 1e9)
    T.truthy(ok, "safe")
    T.near(margin, 5 - (2 + 0.25 / 0.008 / 30) - 0.8, 1e-6, "margin")
    T.eq((Climb.judge(fit, rope, 2, 3.5, 1e9)), false, "too close")
end)

T.case("climbing down needs the ground below clear for the whole climb", function()
    local down = { kind = "rope", down = true, floors = 1 }
    -- Down at 0.08: 4.17 s. Zombie on our floor in 10 s; one below reaches the bottom in 5 s:
    -- 5 - (1 + 4.17) - 1 < 0.
    T.eq((Climb.judge(fit, down, 1, 10, 5)), false, "met at the bottom")
    T.truthy((Climb.judge(fit, down, 1, 10, 12)), "clear below")
end)

T.case("never climb up into zombies waiting at the top", function()
    local rope = { kind = "rope", down = false, floors = 1 }
    -- Up at 0.08: 4.17 s. A zombie at the top reaches the landing in 3 s: 3 - (1 + 4.17) - 1 < 0.
    T.eq((Climb.judge(fit, rope, 1, 10, 3)), false, "zombie upstairs")
    T.truthy((Climb.judge(fit, rope, 1, 10, 1e9)), "nobody upstairs")
end)

T.case("climbing out of a window onto a rope counts the time at the sill", function()
    -- Walk 1 s, zombie at the window in 4.5 s: without the sill 4.5 - 1 - 0.8 = 2.7 s;
    -- with 2.2 s at the sill 0.5 s, still positive; at 3.5 s it is not.
    local viaWindow = { kind = "rope", down = true, floors = 1, exposed = 2.2 }
    T.truthy((Climb.judge(fit, viaWindow, 1, 4.5, 1e9)), "just in time")
    T.eq((Climb.judge(fit, viaWindow, 1, 3.5, 1e9)), false, "too late")
end)

T.case("trapped, a climb that only just makes it is taken", function()
    -- A ladder up (no fall), the foot 1 s off, the first zombie there in 1.5 s: up out of reach after its exposed
    -- seconds. With 0.8 s of slack that is too close; trapped, it is taken if the survivor is out of reach first.
    local c = { strength = 5, fitness = 5 }
    local exposed = Climb.exposedSeconds(c)
    local opt = { kind = "ladder", floors = 1 }
    local arrive = 1 + exposed + 0.5
    T.eq((Climb.judge(c, opt, 1, arrive, 1e9, false)), false, "with slack")
    T.eq((Climb.judge(c, opt, 1, arrive, 1e9, true)), true, "trapped")
    T.eq((Climb.judge(c, opt, 1, 1 + exposed - 0.1, 1e9, true)), false, "caught on it")
end)
