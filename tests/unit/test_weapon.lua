local T = require "helper"
local Fight = require "ZedWatch/Fight"
local Model = require "ZedWatch/Model"
local Motor = require "ZedWatch/Motor"
local Planner = require "ZedWatch/Planner"
local Rules = require "ZedWatch/Rules"
local Sense = require "ZedWatch/Sense"
local Threat = require "ZedWatch/Threat"

-- Build 42's melee item scripts, as listed in the generated arena weapon catalog.
local axe = { "Axe", "2handed", 1.2, 0.72, 2, 0.8, 2, 3, 1, 35 }
local woodAxe = { "WoodAxe", "heavy", 1.35, 0.8, 3, 1.3, 3, 3, 3, 40 }
local screwdriver = { "Screwdriver", "knife", 0.85, 0.65, 1, 0.3, 0.7, 0.5, 1, 6 }

local function weapon(script, condition, multiHit, endurance)
    local name, kind, range, angle, hits, lo, hi, weight, mod, perWear = unpack(script)
    local heavy = kind ~= "knife"
    local at = range - Rules.doom.rangeMargin
    return { name = name, range = range, maxRange = range, minRange = 0.61, angle = angle, damageAt = at,
        damage = Rules.damage(lo, hi, 0) * Rules.rangeDel(at, range), hits = multiHit and hits or 1,
        weaponType = kind, baseSpeed = 1, axe = heavy, twoHanded = heavy,
        endurance = Rules.swingEndurance({ weight = weight, mod = mod }),
        wear = { { points = condition, chance = 1 / perWear } },
        character = { fitness = 5, endurance = Rules.enduranceLevel(endurance), weaponLevel = 0, chopSpeed = 0.8 } }
end

local function view(zeds, endurance)
    local me = { x = 0.5, y = 0.5, z = 0, fx = 1, fy = 0, endurance = endurance or 1 }
    for _, z in ipairs(zeds) do z.dist = Planner.dist(me.x, me.y, z.x, z.y) end
    local s = Threat.assess({ t = 0, me = me, zeds = zeds }, Model.new(), Threat.newMemory())
    return { me = me, summary = s }
end

local function candidate(v, prof, hits, seconds, source)
    return { play = Planner.weaponPlay(v, prof, hits, seconds), seconds = seconds or 0, source = source or 3 }
end

T.case("an axe clears two wounded shamblers in its cone while a screwdriver has only one hit per swing", function()
    -- Both approach about 10 degrees from east, within the axe's 44-degree cone. Even at
    -- the 0.3-tile body gap its second hit under doom deals 1.4 / 0.5 * 0.3 * 1.5 * 0.15 * 0.602 * (2 * 0.3 / 1.2) / 2 = 0.0284.
    -- With 0.025 health each, the axe can kill both with one blow. A screwdriver can only hit one.
    local v = view({ T.zed(1, 3.3, 1, Model.SHAMBLER, { targetsMe = true, seen = 1, health = 0.025 }),
        T.zed(2, 3.3, 0, Model.SHAMBLER, { targetsMe = true, seen = 1, health = 0.025 }) })
    local a = candidate(v, weapon(axe, 7, true), 245)
    local s = candidate(v, weapon(screwdriver, 10, true), 60)
    T.truthy(a.play.safe)
    T.eq(a.play.doomKills, 2)
    T.eq(a.play.contacts, 2)
    T.truthy(a.play.cleared < s.play.cleared)
    T.truthy(Planner.betterWeapon(a, s))
    local single = candidate(v, weapon(axe, 7, false), 245)
    T.truthy(single.play.cleared > a.play.cleared, "single-hit sandbox cannot clear the pair with the same swing")
end)

T.case("a knife can win an exhausted, point-blank opening even when the heavy axe is held", function()
    -- A lone unnoticed zombie is half a tile away.
    -- At this distance the heavy axe is inside its 0.61 minimum, so the first attack shoves.
    -- The engine's lone-knife exception lets the screwdriver attack. At endurance level 4,
    -- its first hit does 0.5 / 0.5 * 0.3 * 1.5 * 0.15 * 0.05 * (2 * 0.5 / 0.85) * 0.602 = 0.00239.
    local v = Fight.reference(view({ T.zed(1, 1, 0.5, Model.SHAMBLER, { health = 0.002 }) }, 0))
    v.canMove = function() return false end -- room to swing, no room to step toward it
    local h = candidate(v, weapon(woodAxe, 8, true, 0), 320, 0, 1)
    local s = candidate(v, weapon(screwdriver, 10, true, 0), 60)
    T.truthy(s.play.safe)
    T.eq(s.play.doomKills, 1)
    T.truthy(Planner.betterWeapon(s, h))
end)

T.case("the arming forecast cannot kill a crawler with automatic floor attacks disabled", function()
    -- A healthy survivor faces a crawler within axe reach. Its remaining health is below
    -- even a blow to a leg. The game's auto-prone option is what makes that blow available.
    local v = view({ T.zed(1, 0.9, 0.5, Model.SHAMBLER,
        { crawling = true, prone = true, targetsMe = true, seen = 1, health = 0.001 }) })
    local a = weapon(axe, 7, false)
    v.me.canStomp = true
    T.eq(candidate(v, a, 245).play.doomKills, 1, "the axe can finish it with a floor blow")
    v.me.canStomp = false
    local blocked = candidate(v, a, 245)
    T.eq(blocked.play.doomKills, 0)
    T.eq(blocked.play.kills, 0)
    T.eq(blocked.play.contacts, 0)
end)

T.case("one surviving point of a screwdriver has a 25-in-36 chance of lasting through two one-hit fights", function()
    -- Two independent one-in-six condition rolls. A one-point screwdriver stays usable iff
    -- neither roll loses condition: (5/6)^2. A four-point one stays usable even if both do.
    local v = view({ T.zed(1, 1.2, 0.5, Model.SHAMBLER, { targetsMe = true, seen = 1, health = 0.03 }) })
    local worn = candidate(v, weapon(screwdriver, 1, false), 6, 0, 1)
    local spare = candidate(v, weapon(screwdriver, 4, false), 24, 0, 3)
    T.eq(worn.play.kills, 1)
    T.near(worn.play.reserve, 25 / 36)
    T.eq(spare.play.reserve, 1)
    T.truthy(Planner.betterWeapon(spare, worn))
    local same = candidate(v, weapon(screwdriver, 4, false), 24, 0, 3)
    T.truthy(not Planner.betterWeapon(same, spare), "equal forecasts keep the incumbent")
end)

T.case("wear reads the future wielder and a damaged weapon head can be the first part to break", function()
    local player = {}
    local item = {
        getMaintenanceMod = function(_, equipped, who)
            T.eq(equipped, false)
            T.eq(who, player)
            return 3 -- two Maintenance levels plus half of Axe level two
        end,
        getCondition = function() return 5 end,
        getConditionLowerChance = function() return 35 end,
        hasHeadCondition = function() return true end,
        getHeadCondition = function() return 1 end,
        getHeadConditionLowerChance = function() return 52 end, -- floor(35 * 1.5), the Axe's script
    }
    local hits, wear = Sense.hitsLeft(player, item)
    T.eq(hits, 55, "one head point at one in 55 is the limiting budget")
    T.eq(wear[1].points, 5)
    T.near(wear[1].chance, 1 / 38, 1e-9)
    T.eq(wear[2].points, 1)
    T.near(wear[2].chance, 1 / 55, 1e-9)
end)

T.case("arming plays known idle zombies and keeps the selected axe on another check", function()
    local v = view({ T.zed(1, 3.3, 1, Model.SHAMBLER, { health = 0.075 }),
        T.zed(2, 3.3, 0, Model.SHAMBLER, { health = 0.075 }) })
    local s, snap = v.summary, { me = v.me }
    T.eq(#s.engaged, 0)
    local held, carried = screwdriver, { axe, screwdriver }
    local ctl = { fight = Fight.newState(), opts = { swapWeapons = true, debug = true }, motor = {} }
    local player = { getPrimaryHandItem = function() return held end }
    screwdriver.getDisplayName = function() return "Screwdriver" end
    Fight.view = function() return v end
    Sense.weaponSources = function()
        return { { item = carried[1], source = carried[1] == held and 1 or 3 }, { item = carried[2], source = carried[2] == held and 1 or 3 } }
    end
    Sense.weaponProfile = function(_, item) return weapon(item, 7, true) end
    Sense.hitsLeft = function(_, item) return 7 * item[10], { { points = 7, chance = 1 / item[10] } } end
    Motor.fetchSeconds = function() return 0.1 end
    Motor.stop = function() end
    local swaps = 0
    Motor.equip = function(_, _, item) held, swaps = item, swaps + 1; return true end
    local originalPrint, lines = print, {}
    print = function(line) lines[#lines + 1] = line end
    local ok, first, second = pcall(function()
        return Fight.arm(ctl, player, snap, s, 0), Fight.arm(ctl, player, snap, s, Fight.ARM_INTERVAL)
    end)
    print = originalPrint
    T.truthy(ok, tostring(first))
    T.truthy(first)
    T.eq(second, false)
    T.eq(held, axe)
    T.eq(swaps, 1)
    T.truthy(string.find(lines[1], "2 known on this floor, 2 played", 1, true))
    T.truthy(string.find(lines[1], "Axe@", 1, true) and string.find(lines[1], "Screwdriver@", 1, true))
    T.truthy(string.find(lines[1], " over Screwdriver", 1, true))
end)
