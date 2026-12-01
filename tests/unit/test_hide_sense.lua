local T = require "helper"
local Sense = require "ZedWatch/Sense"

T.case("hide sight reads both random-sight bounds, the target identity and the caller's head-square gate", function()
    local function zero() return 0 end
    local function one() return 1 end
    local function no() return false end
    local function yes() return true end
    SandboxVars = { ZombieLore = { Sight = 4 } }
    CharacterTrait = { CONSPICUOUS = "con", INCONSPICUOUS = "inc" }
    IsoFlagType = { smoke = "smoke" }
    getClimateManager = function()
        return { getDayLightStrength = zero, getAmbient = zero, getRainIntensity = zero, getFogIntensity = zero }
    end
    getGameTime = function()
        return { getViewDist = function() return 40 end, getViewDistMax = function() return 40 end,
            getMultiplier = one, getRealworldSecondsSinceLastUpdate = function() return 1/60 end, isZombieInactivityPhase = no }
    end
    isClient = yes
    local square = { isCouldSee = no, has = no, getLightLevel = zero }
    local player = { isAiming = no, isGhostMode = no, getSneakSpotMod = one, hasTrait = no,
        getPlayerNum = zero, getCurrentSquare = function() return square end }
    instanceof = function(obj, kind) return obj == player and kind == "IsoPlayer" end
    local z = { getCurrentSquare = player.getCurrentSquare, couldSeeHeadSquare = yes, isTargetLocationKnown = yes,
        getLookAngleRadians = zero, isUseless = no, isReanimatedForGrappleOnly = no,
        getWornItemsVisionModifier = one, getEatBodyTarget = function() return nil end,
        getTarget = function() return player end }
    local entry = { id = z, x = 0, y = 0, z = 0, dist = 18, speed = 1, lunge = 1, state = "ZombieIdleState" }
    local _, watchers = Sense.hideSight(player, {entry}, 0)
    local w = watchers[1]
    T.eq(w.doomRadius, 20, "eagle eyes clamp to 20 in darkness")
    T.eq(w.radius, 15, "normal sight loses five tiles")
    T.eq(w.targetDistance, nil, "the survivor is its target")
    T.truthy(w.here and w.eligible and w.recent)
    SandboxVars.ZombieLore.Sight = 5
    z.getTarget = function()
        return { getCurrentSquare = player.getCurrentSquare, getX = one, getY = one }
    end
    _, watchers = Sense.hideSight(player, {entry}, 0)
    T.eq(watchers[1].doomRadius, 15, "normal is the keenest of normal and poor")
    T.eq(watchers[1].targetDistance, 2)
    T.eq(watchers[1].eligible, false, "another target is two squared tiles away")
end)

T.case("a square uses mean RGB and the first matching sprite for each face", function()
    local objects = {}
    for _, name in ipairs({"fencing_01_4", "f_bushes_1_96"}) do
        local sprite = { getName = function() return name end }
        objects[#objects + 1] = { getSprite = function() return sprite end }
    end
    local square = { cacheLightInfo = function() end, getRoom = function() return nil end,
        getLightInfo = function()
            return { getR = function() return .75 end, getG = function() return 0 end, getB = function() return 0 end }
        end,
        getObjects = function() return { size = function() return 2 end, get = function(_, i) return objects[i+1] end } end }
    getCell = function() return { getGridSquare = function() return square end } end
    local world = Sense.world({ getPlayerNum = function() return 0 end })
    local tile = world:spotTile(0, 0, 0)
    T.eq(tile.light, .25)
    T.eq(tile.W, 60, "west fence first")
    T.eq(tile.E, 100, "the bush is the first east match")
end)
