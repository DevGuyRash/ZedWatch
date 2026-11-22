-- ZedWatch gait selection: use only as much speed as the pursuers require.
-- Pure Lua. For each gait, estimate how long until the most dangerous engaged zombie closes
-- the gap if we flee at that gait; choose the slowest gait whose time exceeds its horizon.
-- Faster gaits need less look-ahead because they are the fallback, not the default.

local Model = require "ZedWatch/Model"
local Planner = require "ZedWatch/Planner"

local Gait = {}

-- Seconds of guaranteed separation a gait must provide before it is acceptable.
Gait.HORIZON = { sneak = 40, walk = 14, run = 5, sprint = 0 }
Gait.BUFFER = 1.2            -- tiles kept free beyond reach
Gait.DOWNGRADE_HOLD = 1.5    -- seconds a slower gait must stay sufficient before switching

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

function Gait.margin(summary, speed)
    local worst = 1e9
    for _, z in ipairs(summary.engaged) do
        local t = Gait.timeToClose(z, speed)
        if t < worst then worst = t end
    end
    return worst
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
            margins[g] = Gait.margin(summary, model:playerSpeed(g))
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

-- Gait.choose assumes pursuers chase from behind. A zombie ahead of or beside the chosen
-- route closes much faster, so the route itself also sets a minimum: the slowest permitted
-- gait at which no zombie can cut the route off (interception risk at or below ROUTE_RISK).
Gait.ROUTE_RISK = 0.05

function Gait.forRoute(summary, me, goal, model, opts, canSprint, canRun)
    local tired = me.endurance ~= nil and me.endurance < (opts.minSprintEndurance or 0.25)
    local best, bestRisk
    for _, g in ipairs({ "walk", "run", "sprint" }) do
        local ok = (g == "walk") or (g == "run" and canRun) or (g == "sprint" and canSprint and opts.allowSprint ~= false)
        if ok then
            local risk = Planner.interception(me, goal, summary.all, model:playerSpeed(g))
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
