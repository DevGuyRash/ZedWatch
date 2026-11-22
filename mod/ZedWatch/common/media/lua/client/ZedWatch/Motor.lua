-- ZedWatch motor control: the only module that moves the survivor or acts on the world.
--
-- Movement uses the game's own path finder (PathFindBehavior2), driven every player update,
-- so doors open, fences are vaulted and open windows are climbed natively. Gait is asserted
-- every frame from OnPlayerUpdate, which the engine runs before it reads input: the engine
-- clears forced run/sprint whenever there is no movement input, so a one-off call would not
-- stick. Every timed action ZedWatch queues is a vanilla action tagged `zedwatch = true`.

local Motor = {}

-- Force flags live on the character input component; resolve the callable form once.
local function inputTarget(player)
    if Motor.useComponent == nil then
        Motor.useComponent = not pcall(function() player:isForceRun() end)
    end
    if Motor.useComponent then return player:getCharacterInputComponent() end
    return player
end

function Motor.new()
    return { goal = nil, requested = nil, status = "idle", requestT = 0, gait = "walk" }
end

-- Called every OnPlayerUpdate while ZedWatch is in control.
function Motor.applyGait(player, gait)
    local input = inputTarget(player)
    local sneak = gait == "sneak"
    if player:isSneaking() ~= sneak then player:setSneaking(sneak) end
    input:setForceRun(gait == "run")
    input:setForceSprint(gait == "sprint")
end

function Motor.releaseGait(player)
    local input = inputTarget(player)
    input:setForceRun(false)
    input:setForceSprint(false)
    if player:isSneaking() then player:setSneaking(false) end
end

local function pathDistance(a, x, y)
    local dx, dy = a.x - x, a.y - y
    return math.sqrt(dx * dx + dy * dy)
end

-- Request travel to (x, y, z). A new path is only computed when the goal moved noticeably,
-- so frequent re-planning toward the same place does not restart the path finder.
function Motor.goTo(m, player, x, y, z, t)
    if m.requested and m.status == "working" and pathDistance(m.requested, x, y) < 1.2 then
        return
    end
    m.requested = { x = x, y = y, z = z }
    m.requestT = t
    m.status = "working"
    m.failures = m.failures or 0
    player:getPathFindBehavior2():pathToLocationF(x, y, z)
end

-- Advance the path every frame. Returns the current status: working, arrived, failed, idle.
function Motor.update(m, player)
    if m.status ~= "working" or m.action then return m.status end
    if player:isSitOnGround() then player:setSitOnGround(false) end
    local result = player:getPathFindBehavior2():update()
    if result == BehaviorResult.Succeeded then
        m.status = "arrived"
        player:getPathFindBehavior2():cancel()
        player:setPath2(nil)
    elseif result == BehaviorResult.Failed then
        m.status = "failed"
        m.failures = (m.failures or 0) + 1
        player:getPathFindBehavior2():cancel()
        player:setPath2(nil)
    end
    return m.status
end

function Motor.stop(m, player)
    if m.status == "working" then
        player:getPathFindBehavior2():cancel()
        player:setPath2(nil)
    end
    m.status, m.requested = "idle", nil
end

-- Remove the player's own queued actions (or another mod's) when taking control.
function Motor.clearActions(player)
    ISTimedActionQueue.clear(player)
end

-- Queue a vanilla timed action as ZedWatch's own. `m.action` blocks path updates until done.
function Motor.queue(m, player, action, label)
    action.zedwatch = true
    m.action = { action = action, label = label }
    ISTimedActionQueue.add(action)
end

-- True while one of our queued actions is still pending or running.
function Motor.actionBusy(m, player)
    if not m.action then return false end
    local queue = ISTimedActionQueue.getTimedActionQueue(player)
    local list = queue and queue.queue or {}
    for _, a in ipairs(list) do
        if a == m.action.action then return true end
    end
    m.action = nil
    return false
end

function Motor.cancelAction(m, player)
    if m.action then
        ISTimedActionQueue.clear(player)
        m.action = nil
    end
end

-- Close an open door we just walked through (the same toggle the path finder uses to open it).
function Motor.closeDoor(player, door)
    if door:isOpen() then
        door:ToggleDoor(player)
        return true
    end
    return false
end

function Motor.wake(player)
    if player:isAsleep() then player:forceAwake() end
end

return Motor
