-- ZedWatch movement model: the single source of truth for speeds, reach and gait ordering.
-- Values are starting priors in tiles per second. ZedWatch recalibrates them online from
-- observed motion (see Model.observe), so traits, injuries, encumbrance and sandbox speed
-- settings are reflected without per-case tuning. Pure Lua: no game API.

local Model = {}

Model.GAITS = { "sneak", "walk", "run", "sprint" }
Model.GAIT_RANK = { stop = 0, sneak = 1, walk = 2, run = 3, sprint = 4 }

-- Zombie speed classes follow IsoZombie: 1 sprinter, 2 fast shambler, 3 shambler; 4 = crawler.
Model.SPRINTER, Model.FAST, Model.SHAMBLER, Model.CRAWLER = 1, 2, 3, 4
Model.CLASS_NAME = { "sprinter", "fast", "shambler", "crawler" }

-- Priors measured in the lab on Build 42.22 (default sandbox), then refined online per
-- session: player walk 1.92, jog 3.70, sprint >= 4.4 tiles/s; chasing sprinter ~4.0, fast
-- shambler ~1.0, shambler ~0.5. Zombie priors lean high because underestimating is the
-- dangerous error; sneak leans low for the same reason.
Model.playerPrior = { sneak = 1.0, walk = 1.9, run = 3.7, sprint = 4.6 }
Model.zombiePrior = { 4.1, 1.3, 0.6, 0.35 }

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

-- Fold an observed speed into the running estimate. Observations are bounded to a plausible
-- band around the prior so a teleport, a vault or a stalled frame cannot poison the model.
function Model:observePlayer(gait, speed)
    local prior = Model.playerPrior[gait]
    if not prior or speed <= 0.05 then return end
    local bounded = clamp(speed, prior * 0.4, prior * 1.6)
    self.player[gait] = self.player[gait] * 0.9 + bounded * 0.1
end

-- Zombies are observed while they close on the player; the estimate tracks the upper part
-- of the observed distribution (fast to rise, slow to fall) because underestimating a
-- pursuer is the dangerous error.
function Model:observeZombie(class, speed)
    local prior = Model.zombiePrior[class]
    if not prior or speed <= 0.1 then return end
    local bounded = clamp(speed, prior * 0.5, prior * 1.8)
    local current = self.zombie[class]
    local rate = bounded > current and 0.2 or 0.03
    self.zombie[class] = current + (bounded - current) * rate
end

function Model:playerSpeed(gait)
    if gait == "stop" then return 0 end
    return self.player[gait] or Model.playerPrior.walk
end

function Model:zombieSpeed(class)
    return self.zombie[class] or Model.zombiePrior[Model.FAST]
end

return Model
