local T = require "helper"
local Model = require "ZedWatch/Model"
local Threat = require "ZedWatch/Threat"

local function assess(zeds, memory, t)
    return Threat.assess({ t = t or 0, me = { x = 0, y = 0, z = 0 }, zeds = zeds }, Model.new(), memory or Threat.newMemory())
end

T.case("targeting zombie is engaged and timed", function()
    -- fast shambler 5.05 tiles away: (5.05 - 1.05) / 1.3 = 3.077 s -> danger (< 4.5 s)
    local s = assess({ T.zed(1, 5.05, 0, Model.FAST, { targetsMe = true }) })
    T.eq(#s.engaged, 1, "engaged")
    T.near(s.minTtc, 4 / 1.3, 1e-3, "ttc")
    T.eq(s.level, Threat.DANGER, "level")
end)

T.case("approaching remote zombie counts as a pursuer", function()
    local s = assess({ T.zed(1, 10, 0, Model.SHAMBLER, { approach = 0.5, remote = true }) })
    T.eq(#s.engaged, 1, "engaged")
    T.eq(s.level, Threat.THREAT, "level")
end)

T.case("a locally simulated zombie wandering closer is not a pursuer", function()
    local s = assess({ T.zed(1, 10, 0, Model.SHAMBLER, { approach = 0.5 }) })
    T.eq(#s.engaged, 0, "engaged")
    T.eq(s.level, Threat.AWARE, "level")
end)

T.case("idle nearby zombie makes the area aware only", function()
    local s = assess({ T.zed(1, 10, 0, Model.FAST, { approach = 0 }) })
    T.eq(#s.engaged, 0, "engaged")
    T.eq(s.level, Threat.AWARE, "level")
end)

T.case("adjacent zombie is critical", function()
    local s = assess({ T.zed(1, 1.2, 0, Model.SHAMBLER, {}) })
    T.eq(s.level, Threat.CRITICAL, "level")
end)

T.case("knocked down zombie is not a pursuer", function()
    local s = assess({ T.zed(1, 3, 0, Model.FAST, { targetsMe = true, down = true }) })
    T.eq(#s.engaged, 0, "engaged")
end)

T.case("pursuit is remembered after losing sight", function()
    local memory = Threat.newMemory()
    assess({ T.zed("a", 12, 0, Model.FAST, { targetsMe = true, sees = true }) }, memory, 0)
    local later = assess({ T.zed("a", 10, 0, Model.FAST, {}) }, memory, Threat.ENGAGE_MEMORY - 1)
    T.eq(#later.engaged, 1, "still engaged before memory expires")
    T.truthy(later.lastSeen ~= nil, "last seen position kept")
    local expired = assess({ T.zed("a", 10, 0, Model.FAST, {}) }, memory, Threat.ENGAGE_MEMORY + 1)
    T.eq(#expired.engaged, 0, "forgotten after memory expires")
end)

T.case("four sides blocked covers most of the circle", function()
    -- Each zombie blocks +-35 degrees: 4 * 70 = 280 of 360 degrees -> 0.778
    local zeds = { T.zed(1, 3, 0, 2, {}), T.zed(2, -3, 0, 2, {}), T.zed(3, 0, 3, 2, {}), T.zed(4, 0, -3, 2, {}) }
    T.near(Threat.coverage({ x = 0, y = 0 }, zeds, 6), 280 / 360, 0.01, "coverage")
end)

T.case("far sprinter sets the pace over a near shambler", function()
    -- shambler ttc (4-1.05)/0.6 = 4.9 s; sprinter ttc (30-1.05)/4.1 = 7.1 s < 20 s, so relevant
    local s = assess({ T.zed(1, 4, 0, Model.SHAMBLER, { targetsMe = true }), T.zed(2, 30, 0, Model.SPRINTER, { targetsMe = true }) })
    T.eq(s.fastestClass, Model.SPRINTER, "fastest class")
    T.near(s.pursuitSpeed, 4.1, 1e-6, "pursuit speed")
end)

T.case("planning considers only the nearest zombies of a huge horde", function()
    local zeds = {}
    for i = 1, 150 do zeds[#zeds + 1] = T.zed(i, 5 + i * 0.2, 0, Model.SHAMBLER, {}) end
    local s = assess(zeds)
    T.eq(#s.all, Threat.MAX_CONSIDERED, "considered")
    T.truthy(s.all[#s.all].dist <= 5 + Threat.MAX_CONSIDERED * 0.2 + 1e-6, "kept the nearest")
end)

T.case("a pursuer one floor away counts with a stairs detour", function()
    -- 4 tiles away upstairs: effective distance 4 + 6 = 10; shambler ttc (10-1.05)/0.6 = 14.9 s
    local s = assess({ T.zed(1, 4, 0, Model.SHAMBLER, { targetsMe = true, z = 1 }) })
    T.eq(#s.engaged, 1, "engaged")
    T.near(s.nearestEngaged, 10, 1e-6, "nearest")
    T.near(s.minTtc, 8.95 / 0.6, 1e-3, "ttc")
    T.eq(#s.all, 0, "not part of same-floor route planning")
end)

T.case("expired pursuit memory is pruned", function()
    local memory = Threat.newMemory()
    assess({ T.zed("a", 12, 0, Model.FAST, { targetsMe = true }) }, memory, 0)
    assess({}, memory, Threat.ENGAGE_MEMORY + 1)
    T.eq(memory.engagedUntil["a"], nil, "forgotten")
end)

T.case("bearings fall into sixteen sectors centred on east, north, west and south", function()
    -- Sector k is centred on (k - 1) * 22.5 degrees and spans +-11.25 degrees.
    T.eq(Threat.sector(1, 0), 1, "east")
    T.eq(Threat.sector(0, 1), 5, "90 degrees")
    T.eq(Threat.sector(-1, 0), 9, "180 degrees")
    T.eq(Threat.sector(0, -1), 13, "270 degrees")
    T.eq(Threat.sector(math.cos(math.rad(11)), math.sin(math.rad(11))), 1, "11 degrees")
    T.eq(Threat.sector(math.cos(math.rad(11.5)), math.sin(math.rad(11.5))), 2, "11.5 degrees")
    T.eq(Threat.sector(math.cos(math.rad(-5)), math.sin(math.rad(-5))), 1, "-5 degrees wraps to east")
end)

T.case("the horde count keeps every zombie the planning list leaves out", function()
    -- 80 standing zombies 20-30 tiles east and 2 knocked down: planning keeps the nearest 60,
    -- the horde count all 80 standing ones, all in the east sector.
    local zeds = {}
    for i = 1, 80 do zeds[i] = T.zed(i, 20 + i / 8, 0, Model.SHAMBLER, { targetsMe = true }) end
    zeds[81] = T.zed(81, 5, 0, Model.SHAMBLER, { down = true })
    zeds[82] = T.zed(82, 0, 6, Model.SHAMBLER, { down = true })
    local s = assess(zeds)
    T.eq(#s.all, Threat.MAX_CONSIDERED, "planning list")
    T.eq(s.horde, 80, "horde")
    T.eq(s.sectors[1], 80, "east")
    T.eq(s.sectors[5], 0, "north")
end)
