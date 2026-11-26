local T = require "helper"
local Model = require "ZedWatch/Model"
local Combat = require "ZedWatch/Combat"

-- Measured in the lab (Build 42.22, skill 0): an axe swing takes about 0.95 s and takes
-- 0.3-0.4 off a zombie; a shove takes about 0.65 s; a stomp about 0.8 s.
local axe = { name = "Axe", range = 1.2, minRange = 0.61, swing = 0.95, damage = 0.42, hits = 2, endurance = 0.01 }
local hands = { name = "hands", unarmed = true, range = 1.3, minRange = 0, swing = 0.65, damage = 0, hits = 1, endurance = 0.005 }
local me = { x = 0, y = 0, z = 0, endurance = 1 }

-- An engaged zombie walks in at its own speed (approach = closing speed toward us), and lunges
-- at 2.7 tiles/s.
local function zed(x, y, extra)
    local z = { x = x, y = y, speed = 0.6, lunge = 2.7, approach = 0.6, engaged = true, down = false, class = Model.SHAMBLER }
    for k, v in pairs(extra or {}) do z[k] = v end
    return z
end

T.case("a knife stabs inside its MinRange while no more than one zombie is after the survivor", function()
    -- calculateAttackVars: a press that finds a standing zombie inside MinRange is a shove, but a knife's while
    -- numChasingZombies is at most one.
    T.eq(Combat.minRange({ weaponType = "knife", minRange = 0.61 }, 1), 0, "one after us")
    T.eq(Combat.minRange({ weaponType = "knife", minRange = 0.61 }, 2), 0.61, "two")
    T.eq(Combat.minRange({ weaponType = "2handed", minRange = 0.61 }, 1), 0.61, "any other weapon")
end)

T.case("tired blows are weaker: kills take longer", function()
    -- A zombie of health 1.0. Endurance 0.6 is moodle level 1: the game halves melee damage, so
    -- three blows do 0.63 and the fourth, three times a first blow's, 0.63 more: 4, instead of
    -- ceil(1.0 / 0.42) = 3.
    T.eq(Combat.blowsToKill(axe, nil, 0.6, { health = 1 }), 4, "swings")
    T.eq(Combat.blowsToKill(axe, nil, 1, { health = 1 }), 3, "fresh swings")
end)

T.case("a kill takes what the zombie's health, clothes and earlier blows make it", function()
    -- At 0.42 a blow: health 2.1 takes 3 x 0.42 = 1.26, the fourth 1.26 more: 4. Its clothes letting
    -- half through, 0.21: 0.63, 1.26 at the fourth, the fifth 0.945: 2.205 >= 2.1: 5. Struck three
    -- times already, the next is its fourth: 1.26, then the fifth 1.89: 2. A zombie nobody knows is
    -- of the middle of the normal toughness, 1.95: 4. Its swings take 0.95 s each.
    T.eq(Combat.blowsToKill(axe, nil, 1, { health = 2.1 }), 4, "health 2.1")
    T.eq(Combat.blowsToKill(axe, nil, 1, { health = 2.1, takes = 0.5 }), 5, "dressed")
    T.eq(Combat.blowsToKill(axe, nil, 1, { health = 2.1, hits = 3 }), 2, "struck three times")
    T.eq(Combat.blowsToKill(axe, nil, 1), 4, "nobody knows")
    T.near(Combat.killSeconds(axe, nil, 1, nil, { health = 2.1 }), 4 * 0.95, 1e-9, "seconds")
end)

-- The zombies of the fights judged below have a health of 1.0: three of the axe's swings.
local function summary(zeds, enclosure)
    for _, z in ipairs(zeds) do
        z.dist = math.sqrt(z.x * z.x + z.y * z.y)
        z.health = z.health or 1
    end
    return { engaged = zeds, enclosure = enclosure or 0 }
end

T.case("any weapon beats bare hands; a nearly broken one counts less", function()
    T.eq(Combat.score(hands), 0, "hands")
    local worn = {}
    for k, v in pairs(axe) do worn[k] = v end
    worn.condition = 1
    T.truthy(Combat.score(axe) > Combat.score(worn) and Combat.score(worn) > 0, "worn axe")
    T.eq((Combat.best({ worn, axe })), axe, "best")
end)

T.case("what blows do is learned from the zombies they leave alive", function()
    -- Four blows that did half of what was expected of them: from then on a blow counts half. A
    -- fifth that did all of it moves that to 0.5 x 0.85 + 0.15 = 0.575; at 0.42 x 0.575 = 0.2415 a blow
    -- a zombie of 1.0 takes 0.7245 in three and 0.7245 more in the fourth: 4 x 0.95 s.
    local st = Combat.newStats()
    for _ = 1, 3 do Combat.observeBlow(st, 0.21, 0.42) end
    T.eq(Combat.learned(st), nil, "too few to tell")
    Combat.observeBlow(st, 0.21, 0.42)
    T.near(Combat.learned(st), 0.5, 1e-9, "half")
    Combat.observeBlow(st, 0.42, 0.42)
    T.near(Combat.learned(st), 0.575, 1e-9, "smoothed")
    T.near(Combat.killSeconds(axe, Combat.learned(st), 1, nil, { health = 1 }), 4 * 0.95, 1e-6, "kill seconds")
end)

T.case("shoves needed follow the game's knock-down roll", function()
    -- Strength 5, fresh: 35 + 10 = 45 % -> 1 / 0.45 = 2.22 shoves.
    T.near(Combat.shovesToDrop({ strength = 5, endurance = 1, heavyLoad = 0 }), 1 / 0.45, 1e-6, "average")
    -- Strength 2, endurance 0.4 (level 2), heavy load 1: 35 + 4 - 10 - 5 = 24 %.
    T.near(Combat.shovesToDrop({ strength = 2, endurance = 0.4, heavyLoad = 1 }), 1 / 0.24, 1e-6, "weak and tired")
end)

local Motor = require "ZedWatch/Motor"

T.case("steering bends around a zombie ahead and ignores one behind", function()
    -- Heading +x with a zombie 1.0 ahead, slightly to the left (+y): weight
    -- ((2.2 - 1.02) / 2.2)^2 * 2.5 = 0.72 pushes the direction to -y and slows +x.
    local m = { obstacles = { { x = 1.0, y = 0.2 } } }
    local dx, dy = Motor.avoid(m, 0, 0, 1, 0)
    T.truthy(dy < -0.1, "pushed away to -y")
    T.truthy(dx < 1, "slowed toward it")
    local bx, by = Motor.avoid({ obstacles = { { x = -1.0, y = 0 } } }, 0, 0, 1, 0)
    T.near(bx, 1, 1e-9, "behind: unchanged x")
    T.near(by, 0, 1e-9, "behind: unchanged y")
end)
