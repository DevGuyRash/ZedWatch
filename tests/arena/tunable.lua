-- ZedWatch's own decision constants that `zw-lab tune` may search over, never the game's
-- facts: nothing from Rules (the engine and its measured profiles), GameFacts, Measured, the
-- arena's weapons or Model's measured priors is listed, and nothing else can be set. Each has
-- the range it may take and how a search step moves it: `scale` multiplies it (weights),
-- otherwise `step` is added. Candidate values reach the arena as "path=value;..." (run.lua's
-- ARGS[7]) and are set before the first fight, so the hermeticity guard holds them fixed.

local T = {}

T.LIST = {
    -- What the planner's scores weigh against a landed bite (Brain.WEIGHTS.*.bite = 1000).
    { path = "Brain.WEIGHTS.fight.lunge", min = 100, max = 2000, scale = true },
    { path = "Brain.WEIGHTS.fight.drag", min = 50, max = 2000, scale = true },
    { path = "Brain.WEIGHTS.fight.fall", min = 20, max = 1000, scale = true },
    { path = "Brain.WEIGHTS.fight.kill", min = 1, max = 200, scale = true },
    { path = "Brain.WEIGHTS.fight.damage", min = 1, max = 300, scale = true },
    { path = "Brain.WEIGHTS.fight.stun", min = 0.2, max = 50, scale = true },
    { path = "Brain.WEIGHTS.fight.danger", min = 2, max = 400, scale = true },
    { path = "Brain.WEIGHTS.fight.effort", min = 0.02, max = 10, scale = true },
    { path = "Brain.WEIGHTS.fight.move", min = 0.05, max = 20, scale = true },
    { path = "Brain.WEIGHTS.fight.opening", min = 1, max = 200, scale = true },
    { path = "Brain.WEIGHTS.fight.overload", min = 5, max = 400, scale = true },
    { path = "Brain.WEIGHTS.escape.kill", min = 0.2, max = 100, scale = true },
    { path = "Brain.WEIGHTS.escape.damage", min = 0.5, max = 100, scale = true },
    { path = "Brain.WEIGHTS.escape.danger", min = 5, max = 400, scale = true },
    { path = "Brain.WEIGHTS.escape.progress", min = 1, max = 100, scale = true },
    { path = "Brain.WEIGHTS.survive.kill", min = 0.5, max = 100, scale = true },
    { path = "Brain.WEIGHTS.survive.damage", min = 1, max = 100, scale = true },
    { path = "Brain.WEIGHTS.survive.danger", min = 5, max = 400, scale = true },
    -- When close combat starts, how the escape route is kept, how the reflex chooses.
    { path = "Brain.CLOSE", min = 3, max = 7, step = 0.5 },
    { path = "Brain.CLOSE_FIGHT", min = 2.5, max = 7, step = 0.5 },
    { path = "Brain.STEP_KEEP", min = 0, max = 20, step = 2 },
    { path = "Brain.ROUTE_SLACK", min = 0, max = 60, step = 4 },
    { path = "Brain.REFLEX_SHOVE", min = 0.5, max = 0.85, step = 0.05 },
    { path = "Brain.REFLEX_INSIDE", min = 0, max = 0.2, step = 0.025 },
    { path = "Brain.REFLEX_REACH", min = 0.6, max = 1.3, step = 0.05 },
    { path = "Brain.SWING_AHEAD", min = 0, max = 1.5, step = 0.1 },
    { path = "Brain.CHARGE", min = 0, max = 4, step = 0.5 },
    { path = "Brain.CHARGE_PAST", min = 0.5, max = 2, step = 0.25 },
    -- The fight verdict and positioning (Combat).
    { path = "Combat.MARGIN", min = 0, max = 1.2, step = 0.1 },
    { path = "Combat.KITE_SPEED", min = 0.6, max = 2.5, step = 0.2 },
    { path = "Combat.KITE_SHARE", min = 0.1, max = 1.5, step = 0.1 },
    { path = "Combat.CHASE_SHARE", min = 0.1, max = 1.5, step = 0.1 },
    { path = "Combat.EASE", min = 0.2, max = 1, step = 0.1 },
    { path = "Combat.SPACED_BY", min = 0, max = 1, step = 0.1 },
    { path = "Combat.MAX_FIGHT", min = 2, max = 9, step = 1 },
}

local MODULES = { Brain = "ZedWatch/Brain", Combat = "ZedWatch/Combat" }

local byPath = {}
for _, t in ipairs(T.LIST) do byPath[t.path] = t end

-- The table holding a path's last key, and that key.
local function slot(path)
    local parts = {}
    for p in path:gmatch("[^%.]+") do parts[#parts + 1] = p end
    local mod = MODULES[parts[1] or ""]
    if not mod or #parts < 2 then error("not a tunable module: " .. path) end
    local tbl = require(mod)
    for i = 2, #parts - 1 do
        tbl = tbl[parts[i]]
        if type(tbl) ~= "table" then error("not a tunable path: " .. path) end
    end
    return tbl, parts[#parts]
end

function T.get(path)
    local tbl, key = slot(path)
    return tbl[key]
end

-- Set a listed constant within its range; anything else is refused.
function T.set(path, value)
    local t = byPath[path]
    if not t then error("not tunable (only ZedWatch's own listed constants are): " .. path) end
    if type(value) ~= "number" or value < t.min - 1e-9 or value > t.max + 1e-9 then
        error(string.format("%s = %s is outside %s-%s", path, tostring(value), t.min, t.max))
    end
    local tbl, key = slot(path)
    if type(tbl[key]) ~= "number" then error("not a number: " .. path) end
    tbl[key] = value
end

-- Apply "path=value;path=value"; returns how many were set.
function T.apply(spec)
    local n = 0
    for path, value in (spec or ""):gmatch("([%w%._]+)=([%-%d%.eE]+)") do
        T.set(path, tonumber(value))
        n = n + 1
    end
    return n
end

return T
