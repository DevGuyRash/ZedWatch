-- ZedWatch movement model: the single source of truth for speeds, reach and gait ordering.
-- Values are starting priors in tiles per second. ZedWatch recalibrates them online from
-- observed motion (see Model.observe), so traits, injuries, encumbrance and sandbox speed
-- settings are reflected without per-case tuning. Pure Lua: no game API.

local Facts = require "ZedWatch/GameFacts"

local Model = {}

Model.GAITS = { "sneak", "walk", "run", "sprint" }
Model.GAIT_RANK = { stop = 0, sneak = 1, walk = 2, run = 3, sprint = 4 }

-- Zombie speed classes follow IsoZombie: 1 sprinter, 2 fast shambler, 3 shambler; 4 = crawler.
Model.SPRINTER, Model.FAST, Model.SHAMBLER, Model.CRAWLER = 1, 2, 3, 4
Model.CLASS_NAME = { "sprinter", "fast", "shambler", "crawler" }

-- The player's priors were measured in the lab on Build 42.22 (default sandbox): walk 1.92,
-- jog 3.70, sprint >= 4.4 tiles/s; sneak leans low, underestimating being the dangerous error.
-- A zombie's paces follow from the game's own movement animations by its walk type (GameFacts
-- .speeds: a zombie moves by its clip's root motion), which Lua reads from it; a class whose
-- walk type is not known goes by its fastest. All are refined online per session.
Model.playerPrior = { sneak = 1.0, walk = 1.9, run = 3.7, sprint = 4.6 }

-- The class of a walk type, as the engine's getSpeedTypeFromWalkType has it.
function Model.classOf(walkType)
    if walkType:find("^sprint") then return Model.SPRINTER end
    if walkType:find("^slow") then return Model.SHAMBLER end
    return Model.FAST
end

-- A walk type for a zombie whose own is not known, where its class tells (sprinters have their own lunge).
function Model.walkOf(class)
    return class == Model.SPRINTER and "sprint1" or nil
end

-- Class fallbacks are properties of the animation set; only the scale is learned per session.
local function fastestByClass(paces)
    local best = {}
    for ty, v in pairs(paces) do
        if ty ~= "default" then
            local class = Model.classOf(ty)
            if not best[class] or v > best[class] then best[class] = v end
        end
    end
    return best
end

local speeds = Facts.speeds
local fastestLunge = fastestByClass(speeds.lunge)
Model.zombiePrior = fastestByClass(speeds.walk)
-- A chasing sprinter was seen at about 4.0 tiles/s, its lunge's pace rather than its walk's (3.6).
Model.zombiePrior[Model.SPRINTER] = math.max(Model.zombiePrior[Model.SPRINTER], fastestLunge[Model.SPRINTER])
Model.zombiePrior[Model.CRAWLER] = speeds.crawl

-- A zombie this close (tiles, centre to centre) can grab or bite.
Model.REACH = 1.05
-- Endurance cost per second of each gait as a fraction of the 0..1 endurance bar (prior).
Model.enduranceCost = { stop = -0.001, sneak = -0.0005, walk = -0.0005, run = 0.0016, sprint = 0.011 }

function Model.new()
    local m = { player = {}, zombie = {}, samples = { player = {}, zombie = {} } }
    for k, v in pairs(Model.playerPrior) do m.player[k] = v end
    for i, v in ipairs(Model.zombiePrior) do m.zombie[i] = v end
    return setmetatable(m, { __index = Model })
end

local function clamp(v, lo, hi)
    if v < lo then return lo end
    if v > hi then return hi end
    return v
end
Model.clamp = clamp

-- How the survivor's pace at a gait goes as its legs are hurt (GameFacts.limps: the gait's movement node blends its
-- clips over WalkInjury, x, how the legs are hurt, and WalkSpeed, y, as Anim2DBlendPicker does): the blended pace at
-- (x, y) over the healthy one at (0, y). Within one of the node's triangles the blend is by the point's barycentric
-- weights; outside them, at the nearest point of their edges.
local function blend(grid, x, y)
    local P = grid.points
    local best, bestD
    for _, t in ipairs(grid.tris) do
        local a, b, c = P[t[1]], P[t[2]], P[t[3]]
        local det = (b[2] - c[2]) * (a[1] - c[1]) + (c[1] - b[1]) * (a[2] - c[2])
        if math.abs(det) > 1e-12 then
            local wa = ((b[2] - c[2]) * (x - c[1]) + (c[1] - b[1]) * (y - c[2])) / det
            local wb = ((c[2] - a[2]) * (x - c[1]) + (a[1] - c[1]) * (y - c[2])) / det
            local wc = 1 - wa - wb
            if wa >= -1e-9 and wb >= -1e-9 and wc >= -1e-9 then return wa * a[3] + wb * b[3] + wc * c[3] end
            -- (Outside it: the nearest point of its edges, for the clamp below.)
            for _, e in ipairs({ { a, b }, { b, c }, { c, a } }) do
                local p, q = e[1], e[2]
                local dx, dy = q[1] - p[1], q[2] - p[2]
                local l2 = dx * dx + dy * dy
                local u = l2 > 0 and clamp(((x - p[1]) * dx + (y - p[2]) * dy) / l2, 0, 1) or 0
                local px, py = p[1] + u * dx, p[2] + u * dy
                local d = (x - px) ^ 2 + (y - py) ^ 2
                if not bestD or d < bestD then bestD, best = d, p[3] + u * (q[3] - p[3]) end
            end
        end
    end
    return best
end
function Model.limpShare(gait, injury, speed)
    local grid = Facts.limps and Facts.limps[gait == "sneak" and "walk" or gait]
    if not grid or not injury or math.abs(injury) < 1e-6 then return 1 end
    local y = speed or 1
    local hurt, whole = blend(grid, injury, y), blend(grid, 0, y)
    if not hurt or not whole or whole <= 0 then return 1 end
    return clamp(hurt / whole, 0, 1)
end

-- A measured healthy pace scaled by the clip blend at the simulated WalkInjury and WalkSpeed.
function Model.locomotionPace(gait, injury, speed, healthy)
    local grid = Facts.limps[gait]
    return Model.playerPrior[gait] * blend(grid, injury or 0, speed) / blend(grid, 0, healthy)
end

-- How the survivor's legs are now, as the game has them (Sense.walkInjury: WalkInjury and WalkSpeed, for `gait`).
function Model:setLimp(injury, speed, gait)
    if not injury or injury == 0 then self.limp = nil; return end
    local l = self.limp
    if l and l.injury == injury and l.speed == speed and l.gait == gait then return end
    self.limp = { injury = injury, speed = speed, gait = gait, shares = {} }
end

-- What the limp leaves of a gait's pace: at the gait it goes at now by the game's WalkSpeed, at another at its fullest.
function Model:limpOf(gait)
    local l = self.limp
    if not l or not gait then return 1 end
    local share = l.shares[gait]
    if not share then
        share = Model.limpShare(gait, l.injury, gait == l.gait and l.speed or 1)
        l.shares[gait] = share
    end
    return share
end

-- Fold an observed speed into the running estimate, of the survivor unhurt (what the limp leaves of it divided out).
-- Observations are bounded to a plausible band around the prior so a teleport, a vault or a stalled frame cannot poison
-- the model.
function Model:observePlayer(gait, speed)
    local prior = Model.playerPrior[gait]
    if not prior or speed <= 0.05 then return end
    local bounded = clamp(speed / math.max(self:limpOf(gait), 0.05), prior * 0.4, prior * 1.6)
    self.player[gait] = self.player[gait] * 0.9 + bounded * 0.1
end

-- Zombies are observed while they close on the player; the estimate tracks the upper part
-- of the observed distribution (fast to rise, slow to fall) because underestimating a
-- pursuer is the dangerous error. One of a known walk type is judged against that type's pace,
-- and moves its class's estimate in proportion.
function Model:observeZombie(class, speed, walkType)
    local prior = Model.zombiePrior[class]
    if not prior or speed <= 0.1 then return end
    speed = speed * prior / Model.prior(class, walkType)
    local bounded = clamp(speed, prior * 0.5, prior * 1.8)
    local current = self.zombie[class]
    local rate = bounded > current and 0.2 or 0.03
    self.zombie[class] = current + (bounded - current) * rate
end

-- A zombie's pace by the game's animations: its walk type's, or its class's fastest.
function Model.prior(class, walkType)
    if class ~= Model.CRAWLER and class ~= Model.SPRINTER and walkType and speeds.walk[walkType] then return speeds.walk[walkType] end
    return Model.zombiePrior[class] or Model.zombiePrior[Model.FAST]
end

function Model:playerSpeed(gait)
    if gait == "stop" then return 0 end
    return (self.player[gait] or Model.playerPrior.walk) * self:limpOf(gait)
end

-- A zombie's pace (tiles/s): its walk type's, scaled by what this session has seen of its class.
function Model:zombieSpeed(class, walkType)
    local learned, prior = self.zombie[class], Model.zombiePrior[class]
    if not learned or not prior then return Model.zombiePrior[Model.FAST] end
    return learned * Model.prior(class, walkType) / prior
end

-- How fast a zombie lunges (its last tiles at the survivor): its walk type's lunge, or the one
-- most zombies have, scaled the same way, and never under its walk. A crawler does not lunge.
function Model:lungeSpeed(class, walkType)
    local pace = self:zombieSpeed(class, walkType)
    if class == Model.CRAWLER then return pace end
    local lunge = speeds.lunge[walkType] or fastestLunge[class]
    if not lunge or lunge < speeds.lunge.default and class ~= Model.SPRINTER then lunge = speeds.lunge.default end
    return math.max(pace, lunge * (self.zombie[class] or 1) / (Model.zombiePrior[class] or 1))
end

return Model
