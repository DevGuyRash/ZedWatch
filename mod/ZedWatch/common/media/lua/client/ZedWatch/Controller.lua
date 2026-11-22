-- ZedWatch controller: one per local player. Two layers run from OnPlayerUpdate:
--   every frame  - explicit-reclaim detection, gait assertion, path stepping, doors behind us
--   every 0.2 s  - sense, assess, decide whether to take over, choose a tactic, plan a route
-- Once engaged, ZedWatch keeps control until the player takes it back on purpose.

local Model = require "ZedWatch/Model"
local Threat = require "ZedWatch/Threat"
local Gait = require "ZedWatch/Gait"
local Planner = require "ZedWatch/Planner"
local Trigger = require "ZedWatch/Trigger"
local Sense = require "ZedWatch/Sense"
local Motor = require "ZedWatch/Motor"
local Options = require "ZedWatch/Options"
local Tactics = require "ZedWatch/Tactics"

local Controller = {}

Controller.THINK_INTERVAL = 0.2
Controller.AIM_RELEASE = 0.6

function Controller.new(player)
    local t = Sense.now()
    return {
        mode = "armed", tactic = "standby", gait = "walk", reason = "watching",
        model = Model.new(), memory = Threat.newMemory(), gaitState = Gait.newState(),
        motor = Motor.new(), opts = Options.values(),
        lastThinkT = 0, lastPlanT = -1e9, entriesT = -1e9, entries = {},
        lastInputT = t, lastAttackT = -1e9, moveSince = nil, aimSince = nil,
        moving = false, assist = false, advice = nil, closed = {},
    }
end

local function log(ctl, ...)
    local parts = {}
    for i = 1, select("#", ...) do parts[#parts + 1] = tostring(select(i, ...)) end
    print("[ZedWatch] " .. table.concat(parts, " "))
end
Controller.log = log

function Controller.engage(ctl, player, reason)
    if ctl.mode == "engaged" then return end
    ctl.mode, ctl.engageReason = "engaged", reason
    ctl.tactic, ctl.goal, ctl.lastPlanT = "evade", nil, -1e9
    ctl.gaitState = Gait.newState()
    Motor.clearActions(player)
    Motor.wake(player)
    if player:isSitOnGround() then player:setSitOnGround(false) end
    log(ctl, "engaged:", reason)
end

function Controller.release(ctl, player, reason)
    if ctl.mode ~= "engaged" then return end
    Motor.stop(ctl.motor, player)
    Motor.cancelAction(ctl.motor, player)
    Motor.releaseGait(player)
    ctl.mode, ctl.moving, ctl.goal = "armed", false, nil
    ctl.reclaimT = Sense.now()
    ctl.reason = reason
    log(ctl, "released:", reason)
end

function Controller.toggle(ctl, player)
    if ctl.mode == "engaged" then
        Controller.release(ctl, player, "key pressed")
    else
        Controller.engage(ctl, player, "key pressed")
    end
end

-- Movement or aiming held long enough is an explicit request for control.
local function checkReclaim(ctl, player, t)
    if player:pressedMovement(false) then
        ctl.moveSince = ctl.moveSince or t
    else
        ctl.moveSince = nil
    end
    if player:isAiming() then ctl.aimSince = ctl.aimSince or t else ctl.aimSince = nil end
    if ctl.mode ~= "engaged" then return end
    local hold = ctl.opts.holdRelease
    if hold and hold > 0 and ctl.moveSince and t - ctl.moveSince >= hold then
        Controller.release(ctl, player, "movement held")
    elseif ctl.opts.aimRelease and ctl.aimSince and t - ctl.aimSince >= Controller.AIM_RELEASE then
        Controller.release(ctl, player, "aiming")
    end
end

-- Close a door we just passed when a pursuer is behind it but not in the doorway.
local function doorsBehind(ctl, player, t)
    local sq = player:getCurrentSquare()
    local prev = ctl.prevSq
    ctl.prevSq = sq
    if not (ctl.opts.closeDoors and prev and sq and prev ~= sq and ctl.summary) then return end
    if #ctl.summary.engaged == 0 then return end
    local door = Sense.doorBetween(prev, sq)
    if not door or not door:isOpen() then return end
    local dx, dy = door:getX() + 0.5, door:getY() + 0.5
    for _, z in ipairs(ctl.summary.engaged) do
        if Planner.dist(z.x, z.y, dx, dy) < 1.7 then return end
    end
    if Motor.closeDoor(player, door) then
        ctl.closed[#ctl.closed + 1] = { door = door, t = t }
        log(ctl, "closed door behind us")
    end
end

local function calibrate(ctl, snap, t)
    local last = ctl.lastSample
    ctl.lastSample = { x = snap.me.x, y = snap.me.y, t = t, gait = ctl.gait, moving = ctl.moving and ctl.motor.status == "working" }
    if not (last and last.moving and ctl.lastSample.moving and last.gait == ctl.gait) then return end
    if t - (ctl.motor.requestT or t) < 1.5 then return end
    local dt = t - last.t
    if dt <= 0.05 then return end
    ctl.model:observePlayer(ctl.gait, Planner.dist(snap.me.x, snap.me.y, last.x, last.y) / dt)
end

local function think(ctl, player, t)
    ctl.opts = Options.values()
    local snap = Sense.snapshot(player, ctl)
    local s = Threat.assess(snap, ctl.model, ctl.memory)
    ctl.snap, ctl.summary = snap, s
    calibrate(ctl, snap, t)
    ctl.activity = Sense.activity(player, ctl, t)
    if ctl.mode == "armed" then
        local d = Trigger.evaluate({
            level = s.level, minTtc = s.minTtc, engaged = #s.engaged, coverage = s.coverage,
            enclosure = s.enclosure,
            endurance = snap.me.endurance, activity = ctl.activity,
            sinceReclaim = ctl.reclaimT and (t - ctl.reclaimT) or nil,
        }, ctl.opts)
        ctl.assist, ctl.reason = d.assist, d.reason
        if d.engage then Controller.engage(ctl, player, d.reason) end
        if ctl.assist and ctl.opts.hud and t - (ctl.adviceT or -1e9) > 1.0 then
            ctl.advice = Tactics.plan(ctl, player, snap, s, t, false)
            ctl.adviceT = t
        end
    end
    if ctl.mode == "engaged" then Tactics.decide(ctl, player, snap, s, t) end
    if ctl.opts.debug then
        local line = string.format("%s/%s/%s level=%s pursuers=%d nearest=%.1f ttc=%.1f %s", ctl.mode,
            tostring(ctl.tactic), ctl.moving and ctl.gait or "stop", Threat.LEVEL_NAME[s.level], #s.engaged,
            math.min(s.nearestEngaged, 999), math.min(s.minTtc, 999), tostring(ctl.gaitReason or ""))
        if line ~= ctl.lastDebug then
            ctl.lastDebug = line
            log(ctl, "debug", line, ctl.planWhy or "")
        end
    end
end

function Controller.update(ctl, player)
    local t = Sense.now()
    checkReclaim(ctl, player, t)
    if t - ctl.lastThinkT >= Controller.THINK_INTERVAL then
        ctl.lastThinkT = t
        local ok, err = pcall(think, ctl, player, t)
        if not ok then
            -- Report, never die silently: a broken think step must be visible in console.txt.
            ctl.errors = (ctl.errors or 0) + 1
            if t - (ctl.lastErrorT or -1e9) > 5 then
                ctl.lastErrorT = t
                log(ctl, "error in think step (" .. ctl.errors .. " so far):", tostring(err))
            end
        end
    end
    if ctl.mode == "engaged" then
        Motor.applyGait(player, ctl.moving and ctl.gait or ctl.holdGait or "walk")
        if ctl.moving then
            local status = Motor.update(ctl.motor, player)
            if status ~= "working" then ctl.moving = false end
        end
        doorsBehind(ctl, player, t)
    end
end

return Controller
