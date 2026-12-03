local T = require "helper"
local Model = require "ZedWatch/Model"
local Threat = require "ZedWatch/Threat"

local function assess(zeds, memory, t)
    return Threat.assess({ t = t or 0, me = { x = 0, y = 0, z = 0 }, zeds = zeds }, Model.new(), memory or Threat.newMemory())
end

T.case("what a zombie is doing is timed from when it changed, and a reel from the last blow", function()
    -- Seen lunging at 10.0; at 10.1 it bites: the bite may have begun right after 10.0, so at 10.1 it has gone
    -- on for 0.1 s, and at 10.4, still biting, for 0.4.
    local w = Threat.watched(nil, "Lunge", false, 0, 10.0)
    T.near(10.0 - w.since, 0, 1e-9, "first seen: nothing known of when")
    w = Threat.watched(w, "Attack", false, 0, 10.1)
    T.near(10.1 - w.since, 0.1, 1e-9, "since it was last seen doing something else")
    w = Threat.watched(w, "Attack", false, 0, 10.4)
    T.near(10.4 - w.since, 0.4, 1e-9, "the same bite")
    -- Our blow lands at 10.45 and its reaction shows at 10.5: 0.05 s of it so far.
    w.struck = 10.45
    w = Threat.watched(w, "HitReaction", true, 1, 10.5)
    T.near(w.since, 10.45, 1e-9, "from the blow")
    -- Struck again at 11.6, its state the same: the reaction starts over (run m24: zombies came on 1.78-1.95 s
    -- after the last of two blows).
    w = Threat.watched(w, "HitReaction", true, 1, 11.5)
    w.struck = 11.6
    w = Threat.watched(w, "HitReaction", true, 2, 11.65)
    T.near(w.since, 11.6, 1e-9, "from the last blow")
    -- A blow of someone else's shows only in its count: it may have landed right after it was last seen.
    w = Threat.watched(w, "HitReaction", true, 3, 11.9)
    T.near(w.since, 11.65, 1e-9, "another's blow")
    -- Coming on again, the blows are behind it; and one not watched for a while is timed from now.
    w = Threat.watched(w, "Lunge", false, 3, 13.0)
    T.near(w.since, 13.0, 1e-9, "not watched for over a second: nothing known of when")
end)

T.case("targeting zombie is engaged and timed", function()
    -- fast shambler 5.05 tiles away: (5.05 - 1.05) / 1.4593 (the fastest of its class's walks) =
    -- 2.741 s -> danger (< 4.5 s)
    local s = assess({ T.zed(1, 5.05, 0, Model.FAST, { targetsMe = true }) })
    T.eq(#s.engaged, 1, "engaged")
    T.near(s.minTtc, 4 / 1.4593, 1e-3, "ttc")
    T.eq(s.level, Threat.DANGER, "level")
end)

T.case("approaching remote zombie counts as a pursuer", function()
    -- (Its target may not be replicated: closing in from near enough, or on a course through the survivor's reach, it is
    -- taken to be after it until a lab with two clients shows what the server replicates.)
    local s = assess({ T.zed(1, 10, 0, Model.SHAMBLER, { approach = 0.5, remote = true }) })
    T.eq(#s.engaged, 1, "engaged")
    T.eq(s.level, Threat.THREAT, "level")
    s = assess({ T.zed(1, 40, 0, Model.SHAMBLER, { approach = 0.5, remote = true, onCourse = true }) })
    T.eq(#s.engaged, 1, "far, but on course")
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

T.case("pursuit is remembered after losing sight, as long as the game's zombies remember", function()
    -- The sandbox's Memory at its default (normal): 800 ticks of the engine's clock, 48 a second (DoZombieStats,
    -- GameTime): 16.7 s.
    local memory = Threat.newMemory()
    assess({ T.zed("a", 12, 0, Model.FAST, { targetsMe = true, sees = true }) }, memory, 0)
    local later = assess({ T.zed("a", 10, 0, Model.FAST, {}) }, memory, 16.5)
    T.eq(#later.engaged, 1, "still engaged before memory expires")
    T.truthy(later.lastSeen ~= nil, "last seen position kept")
    local expired = assess({ T.zed("a", 10, 0, Model.FAST, {}) }, memory, 16.9)
    T.eq(#expired.engaged, 0, "forgotten after memory expires")
    -- Long memory (1250 ticks: 26.0 s), as the snapshot gives it from the sandbox.
    local long = Threat.newMemory()
    Threat.assess({ t = 0, me = { x = 0, y = 0, z = 0 }, zeds = { T.zed("b", 12, 0, Model.FAST, { targetsMe = true }) }, forget = 1250 / 48 }, Model.new(), long)
    local still = Threat.assess({ t = 25.5, me = { x = 0, y = 0, z = 0 }, zeds = { T.zed("b", 10, 0, Model.FAST, {}) }, forget = 1250 / 48 }, Model.new(), long)
    T.eq(#still.engaged, 1, "a long memory keeps it after 25.5 s")
end)

T.case("four sides blocked covers most of the circle", function()
    -- Each zombie blocks +-35 degrees: 4 * 70 = 280 of 360 degrees -> 0.778
    local zeds = { T.zed(1, 3, 0, 2, {}), T.zed(2, -3, 0, 2, {}), T.zed(3, 0, 3, 2, {}), T.zed(4, 0, -3, 2, {}) }
    T.near(Threat.coverage({ x = 0, y = 0 }, zeds, 6), 280 / 360, 0.01, "coverage")
end)

T.case("far sprinter sets the pace over a near shambler", function()
    -- shambler ttc (4-1.05)/0.64 = 4.6 s; sprinter ttc (30-1.05)/4.08 = 7.1 s < 20 s, so relevant
    local s = assess({ T.zed(1, 4, 0, Model.SHAMBLER, { targetsMe = true }), T.zed(2, 30, 0, Model.SPRINTER, { targetsMe = true }) })
    T.eq(s.fastestClass, Model.SPRINTER, "fastest class")
    T.near(s.pursuitSpeed, 4.0819, 1e-6, "pursuit speed")
end)

T.case("planning considers only the nearest zombies of a huge horde", function()
    local zeds = {}
    for i = 1, 150 do zeds[#zeds + 1] = T.zed(i, 5 + i * 0.2, 0, Model.SHAMBLER, {}) end
    local s = assess(zeds)
    T.eq(#s.all, Threat.MAX_CONSIDERED, "considered")
    T.truthy(s.all[#s.all].dist <= 5 + Threat.MAX_CONSIDERED * 0.2 + 1e-6, "kept the nearest")
end)

T.case("a pursuer one floor away counts with a stairs detour", function()
    -- 4 tiles away upstairs: effective distance 4 + 6 = 10; shambler ttc (10-1.05)/0.6446 = 13.9 s
    local s = assess({ T.zed(1, 4, 0, Model.SHAMBLER, { targetsMe = true, z = 1 }) })
    T.eq(#s.engaged, 1, "engaged")
    T.near(s.nearestEngaged, 10, 1e-6, "nearest")
    T.near(s.minTtc, 8.95 / 0.6446, 1e-3, "ttc")
    T.eq(#s.all, 0, "not part of same-floor route planning")
end)

T.case("expired pursuit memory is pruned", function()
    local memory = Threat.newMemory()
    assess({ T.zed("a", 12, 0, Model.FAST, { targetsMe = true }) }, memory, 0)
    assess({}, memory, 800 / 48 + 1)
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

T.case("a pursuer knocked down is no pursuer while it lies, but is still hunting", function()
    local Model = require "ZedWatch/Model"
    local memory = Threat.newMemory()
    local me = { x = 0, y = 0, z = 0 }
    local z = { id = 1, x = 3, y = 0, z = 0, dist = 3, class = Model.SHAMBLER, targetsMe = true, seen = 1, approach = 0.6 }
    Threat.assess({ t = 0, me = me, zeds = { z } }, Model.new(), memory)
    local down = { id = 1, x = 3, y = 0, z = 0, dist = 3, class = Model.SHAMBLER, down = true }
    local s = Threat.assess({ t = 1, me = me, zeds = { down } }, Model.new(), memory)
    T.eq(#s.engaged, 0, "not engaged while down")
    T.truthy(down.hunting, "still hunting")
end)

T.case("shut in a room, one beyond its door is no nearer than the door's hold, and never at hand", function()
    -- Two fast shamblers two tiles off, through a door that holds three of their blows a second for ten seconds: the
    -- door's health over their blows (Rules.doorHolds), two of them at it.
    local Rules = require "ZedWatch/Rules"
    local health = 10 * 2 * Rules.doom.thumpRate * Rules.engine.zombieStrength[2]
    local shut = { inside = function(x) return x < 1 end, lore = {},
        entries = { { kind = "door", x = 0.5, y = 0.5, outX = 1.5, outY = 0.5, health = health, locked = true } } }
    local zeds = { T.zed(1, 2, 0, Model.FAST, { targetsMe = true, shutOut = true }), T.zed(2, 2, 0.5, Model.FAST, { targetsMe = true, shutOut = true }) }
    local s = Threat.assess({ t = 0, me = { x = 0, y = 0, z = 0, shut = shut }, zeds = zeds }, Model.new(), Threat.newMemory())
    T.eq(s.adjacent, 0, "none at hand through the door")
    T.truthy(s.minTtc >= 10 - 1e-9, "none sooner than the door gives: " .. s.minTtc)
    T.truthy(s.level ~= Threat.CRITICAL and s.level ~= Threat.DANGER, "no danger yet: " .. tostring(s.level))
end)

T.case("a sprinter after the survivor sixty tiles off is a pursuer, timed by its pace", function()
    -- Beyond any fixed radius, but at a sprinter's walk (3.6 tiles/s at the least, its animation's own) it is at hand
    -- within (60 - 1.05) / 3.6 = 16.4 s, inside the planner's horizon.
    local s = assess({ T.zed(1, 60, 0, Model.SPRINTER, { targetsMe = true }) })
    T.eq(#s.engaged, 1, "engaged")
    T.truthy(s.minTtc <= (60 - 1.05) / 3.6 + 1e-9, "at hand within 16.4 s: " .. s.minTtc)
    T.eq(#s.all, 1, "planned")
end)

T.case("one on its way to a noise the survivor made is coming, though it has no target", function()
    local s = assess({ T.zed(1, 10, 0, Model.SHAMBLER, { hears = true }) })
    T.eq(#s.engaged, 1, "engaged")
    T.eq(s.level, Threat.THREAT, "level")
end)

T.case("in a car none is at hand before its seat gives, and at once when it is open", function()
    -- A fast shambler at the door, two tiles off; the seat's window has 100 health.
    local Rules = require "ZedWatch/Rules"
    local car = { health = 100, lore = { strength = 2 } }
    local s = Threat.assess({ t = 0, me = { x = 0, y = 0, z = 0, vehicle = car }, zeds = { T.zed(1, 2, 0, Model.FAST, { targetsMe = true }) } },
        Model.new(), Threat.newMemory())
    T.eq(s.adjacent, 0, "none at hand through the window")
    T.truthy(s.minTtc >= Rules.carHolds(car, 1, car.lore, Rules.doom) - 1e-9, "none sooner than the seat gives: " .. s.minTtc)
    local open = { exposed = true, lore = {} }
    local s2 = Threat.assess({ t = 0, me = { x = 0, y = 0, z = 0, vehicle = open }, zeds = { T.zed(1, 1.2, 0, Model.FAST, { targetsMe = true }) } },
        Model.new(), Threat.newMemory())
    T.eq(s2.adjacent, 1, "through an open door it is at hand")
end)

T.case("what a zombie is doing about the survivor, as the engine has it", function()
    -- IsoZombie: a target it sees or whose place it knows (isTargetLocationKnown) it walks at; a target it has lost it
    -- goes to where it last was; a path to the survivor, or to a noise the survivor made, is coming; another target, or a
    -- sound nobody made, is elsewhere; nothing of these, it has not noticed the survivor.
    T.eq(Threat.activity({ down = true, targetsMe = true }), "down")
    T.eq(Threat.activity({ lunging = true }), "attack")
    T.eq(Threat.activity({ targetsMe = true, knows = true }), "chase")
    T.eq(Threat.activity({ targetsMe = true, sees = true }), "chase")
    T.eq(Threat.activity({ targetsMe = true }), "search")
    T.eq(Threat.activity({ pathToMe = true }), "chase")
    T.eq(Threat.activity({ hears = true }), "noise")
    T.eq(Threat.activity({ otherTarget = true }), "elsewhere")
    T.eq(Threat.activity({ soundElsewhere = true }), "elsewhere")
    T.eq(Threat.activity({ remote = true, onCourse = true }), "closing")
    T.eq(Threat.activity({ remote = true, approach = 1.0, dist = 10 }), "closing", "a remote one closing in from near enough")
    T.eq(Threat.activity({ remote = true, approach = 1.0, dist = 40 }), "idle", "a remote one walking this way from afar")
    T.eq(Threat.activity({ otherTarget = true, lunging = true }), "elsewhere", "lunging at someone else")
    T.eq(Threat.activity({}), "idle")
end)

T.case("one that has lost the survivor and stands is no pursuer; one that wanders this way is none either", function()
    local function engaged(z)
        z.id, z.x, z.y, z.z, z.dist, z.class = z.id or 1, 8, 0, 0, 8, Model.SHAMBLER
        local s = assess({ z })
        return #s.engaged
    end
    T.eq(engaged({ targetsMe = true, knows = true, moving = true }), 1, "chasing")
    T.eq(engaged({ targetsMe = true, moving = true }), 1, "going to where it lost it")
    T.eq(engaged({ targetsMe = true, moving = false }), 0, "standing where it lost it")
    T.eq(engaged({ targetsMe = false, moving = true }), 0, "one that wanders this way, no target")
end)

T.case("a pursuer that has paused with its path to the survivor still live is still after it", function()
    -- (isMoving and isTargetLocationKnown both false while its path to the survivor stands: it is still coming.)
    T.eq(Threat.activity({ targetsMe = true, pathToMe = true, moving = false }), "chase")
    local s = assess({ T.zed(1, 8, 0, Model.SHAMBLER, { targetsMe = true, pathToMe = true, moving = false }) })
    T.eq(#s.engaged, 1, "engaged")
end)

T.case("one this client runs that no longer has the survivor for its target is forgotten at once", function()
    local memory = Threat.newMemory()
    local s = assess({ T.zed(1, 8, 0, Model.SHAMBLER, { targetsMe = true, knows = true, activity = "chase" }) }, memory, 0)
    T.eq(#s.engaged, 1, "chasing")
    s = assess({ T.zed(1, 8, 0, Model.SHAMBLER, { activity = "idle" }) }, memory, 1)
    T.eq(#s.engaged, 0, "forgotten the moment the engine has")
    -- (A remote one's target may not be replicated: it is remembered as before.)
    memory = Threat.newMemory()
    assess({ T.zed(2, 8, 0, Model.SHAMBLER, { remote = true, onCourse = true, activity = "closing" }) }, memory, 0)
    s = assess({ T.zed(2, 8, 0, Model.SHAMBLER, { remote = true, activity = "idle" }) }, memory, 1)
    T.eq(#s.engaged, 1, "a remote one is remembered")
end)

T.case("a remote zombie walking this way on another floor is not closing in", function()
    T.eq(Threat.activity({ remote = true, approach = 1.0, dist = 3, sameFloor = false }), "idle")
end)
