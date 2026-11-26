-- ZedWatch gait selection: use only as much speed as the pursuers require.
-- Pure Lua. For each gait, estimate how long until the first pursuer closes the gap if we
-- flee at that gait in the best direction; choose the slowest gait whose time exceeds its
-- horizon. Faster gaits need less look-ahead because they are the fallback, not the default.

local Model = require "ZedWatch/Model"
local Planner = require "ZedWatch/Planner"
local Rules = require "ZedWatch/Rules"

local Gait = {}

-- Seconds of guaranteed separation a gait must provide before it is acceptable.
Gait.HORIZON = { sneak = 40, walk = 14, run = 5, sprint = 0 }
Gait.BUFFER = 1.2            -- tiles kept free beyond reach
Gait.DOWNGRADE_HOLD = 1.5    -- seconds a slower gait must stay sufficient before switching
-- Sprinting into a zombie always fells the survivor, jogging only with a chance and not the first time (Sim's bump):
-- with one on its feet this near it jogs.
Gait.SPRINT_CLEAR = Rules.engine.bumpReach + 0.5

function Gait.newState()
    return { gait = "walk", lowerSince = nil }
end

-- Time until the gap to zombie `z` falls to the buffer when fleeing at `speed`.
function Gait.timeToClose(z, speed)
    local gap = z.dist - Model.REACH - Gait.BUFFER
    if gap <= 0 then return 0 end
    local closing = z.speed - speed
    if closing <= 0.02 then return 1e9 end
    return gap / closing
end

-- Flight directions tried (sixteen around).
local UX, UY = {}, {}
for k = 0, 15 do UX[k + 1], UY[k + 1] = math.cos(k * math.pi / 8), math.sin(k * math.pi / 8) end

-- Seconds of separation fleeing at `speed` buys: until the first pursuer closes to the
-- buffer, fleeing in the best of sixteen directions. Each pursuer closes at its own speed
-- less the part of ours carrying us away from it, so pursuers on opposite sides cannot both
-- be fled from at once (two sprinters from both flanks out-close a jog). Without our
-- position (`me`), every pursuer is taken to be fled from directly.
function Gait.margin(summary, speed, me)
    local zs = summary.engaged
    if not me or not me.x then
        local worst = 1e9
        for _, z in ipairs(zs) do
            local t = Gait.timeToClose(z, speed)
            if t < worst then worst = t end
        end
        return worst
    end
    local best = 0
    for k = 1, 16 do
        local ux, uy = UX[k], UY[k]
        local worst = 1e9
        for _, z in ipairs(zs) do
            local gap = z.dist - Model.REACH - Gait.BUFFER
            local t = 0
            if gap > 0 then
                local ax, ay = me.x - z.x, me.y - z.y
                local d = math.sqrt(ax * ax + ay * ay)
                local away = d > 1e-6 and (ux * ax + uy * ay) / d or 1
                local closing = z.speed - speed * away
                t = closing <= 0.02 and 1e9 or gap / closing
            end
            if t < worst then worst = t end
            if worst <= best then break end
        end
        if worst > best then best = worst end
    end
    return best
end

-- opts: { allowSprint, minSprintEndurance, allowSneak }
-- me:   { endurance, canSprint, canRun }
function Gait.choose(state, summary, me, model, opts, now, wantSneak)
    local order = { "walk", "run", "sprint" }
    if wantSneak and opts.allowSneak then table.insert(order, 1, "sneak") end
    local canSprint = me.canSprint ~= false and opts.allowSprint ~= false
    local canRun = me.canRun ~= false
    local chosen, reason
    if #summary.engaged == 0 then
        chosen, reason = order[1], "no pursuers"
    else
        local margins = {}
        for _, g in ipairs(order) do
            margins[g] = Gait.margin(summary, model:playerSpeed(g), me)
        end
        local tired = me.endurance ~= nil and me.endurance < (opts.minSprintEndurance or 0.25)
        local allowed = {}
        for _, g in ipairs(order) do
            local ok = true
            if g == "run" and not canRun then ok = false end
            if g == "sprint" and not canSprint then ok = false end
            -- Low endurance: sprint only when running cannot buy even two seconds.
            if g == "sprint" and tired and (margins.run or 0) >= 2 then ok = false end
            allowed[g] = ok
        end
        for _, g in ipairs(order) do
            if allowed[g] and margins[g] >= Gait.HORIZON[g] then
                chosen, reason = g, string.format("margin %.1fs", math.min(margins[g], 999))
                break
            end
        end
        if not chosen then
            -- Nothing is comfortable: take the fastest permitted gait.
            for i = #order, 1, -1 do
                if allowed[order[i]] then chosen = order[i]; break end
            end
            reason = "fastest permitted"
        end
        if summary.level >= 4 and Model.GAIT_RANK[chosen] < Model.GAIT_RANK.run and canRun then
            chosen, reason = "run", "critical"
        end
        -- A ring is forming: get through the gap before it closes.
        if (summary.enclosure or 0) >= 0.5 and summary.nearestEngaged < 10
            and Model.GAIT_RANK[chosen] < Model.GAIT_RANK.run and canRun then
            chosen, reason = "run", "encircled"
        end
    end
    -- Hysteresis: speed up immediately; step down from a jog or sprint only after the slower
    -- gait has stayed sufficient for a moment.
    local current = state.gait
    if Model.GAIT_RANK[chosen] < Model.GAIT_RANK[current] and Model.GAIT_RANK[current] >= Model.GAIT_RANK.run then
        state.lowerSince = state.lowerSince or now
        if now - state.lowerSince < Gait.DOWNGRADE_HOLD then
            return current, "holding " .. current
        end
    end
    state.lowerSince = nil
    state.gait = chosen
    return chosen, reason
end

-- The gait with zombies `zeds` about: no sprint with one on its feet at hand (SPRINT_CLEAR).
function Gait.clear(gait, zeds)
    if gait ~= "sprint" then return gait end
    for _, z in ipairs(zeds) do
        if z.dist <= Gait.SPRINT_CLEAR and not z.down and not z.crawling and not z.climbing then return "run" end
    end
    return gait
end

-- Gait.choose judges flight in the best direction. The chosen route may not run that way,
-- and a zombie ahead of or beside it closes much faster, so the route itself also sets a
-- minimum: the slowest permitted
-- gait at which no zombie can cut the route off (interception risk at or below ROUTE_RISK).
Gait.ROUTE_RISK = 0.05

function Gait.forRoute(summary, me, goal, model, opts, canSprint, canRun)
    local tired = me.endurance ~= nil and me.endurance < (opts.minSprintEndurance or 0.25)
    local best, bestRisk
    for _, g in ipairs({ "walk", "run", "sprint" }) do
        local ok = (g == "walk") or (g == "run" and canRun) or (g == "sprint" and canSprint and opts.allowSprint ~= false)
        if ok then
            local speed = model:playerSpeed(g)
            local risk = Planner.interception(me, goal, summary.all, speed, goal.way and Planner.along(goal.way, me, speed))
            -- The endurance reserve holds unless jogging leaves the route badly contested.
            if g == "sprint" and tired and bestRisk and bestRisk < 1.0 then break end
            if risk <= Gait.ROUTE_RISK then return g, "route clear at " .. g end
            -- Escalate only when the faster gait really lowers the risk.
            if not bestRisk or risk < bestRisk - 0.1 then best, bestRisk = g, risk end
        end
    end
    return best or "walk", "route contested"
end

-- Chance (percent, before traits and fitness) that vaulting a fence at this gait trips the
-- survivor (Build 42 rolls it only for running or sprinting vaults): 10 for a sprint, 10 per
-- endurance moodle level, 13 per heavy-load level.
function Gait.vaultRisk(me, gait)
    if gait ~= "run" and gait ~= "sprint" then return 0 end
    local e = me.endurance or 1
    local level = (e > 0.75 and 0) or (e > 0.5 and 1) or (e > 0.25 and 2) or (e > 0.1 and 3) or 4
    return (gait == "sprint" and 10 or 0) + 10 * level + 13 * (me.heavyLoad or 0)
end

return Gait
