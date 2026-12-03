-- ZedWatch motor control: the only module that moves the survivor or acts on the world.
--
-- Two ways to move:
--   steer  the straight line to the goal is clear: drive the survivor directly through the
--          engine's auto-walk input, which responds the same frame
--   path   anything in the way: the game's own path finder (PathFindBehavior2), driven every
--          player update, so doors open, fences are vaulted and open windows are climbed
-- The path finder is asynchronous and shared with every zombie, so in a crowd a request can
-- take a while; a pending request is never restarted for a nearby goal, and the survivor keeps
-- steering toward the goal while it waits whenever the first stretch is clear.
--
-- Gait is asserted every frame from OnPlayerUpdate, which the engine runs before reading
-- input: forced run/sprint is cleared whenever there is no movement, so one call would not
-- stick. Every timed action ZedWatch queues is a vanilla action tagged `zedwatch = true`.

local Rules = require "ZedWatch/Rules"
local Route = require "ZedWatch/Route"

local Motor = {}

Motor.ARRIVE = Route.THERE
Motor.SAME_GOAL = 0.5       -- tiles: a goal this near the one under way is the same command, not a new one
Motor.REPATH_NEAR = 4.0     -- a pending path is kept when the new goal is this close to it
Motor.PATH_PATIENCE = 2.5   -- seconds before a pending path request may be replaced anyway
Motor.STEER_LOOKAHEAD = 2.5 -- tiles that must be clear to steer while a path is pending
Motor.VIA, Motor.VIA_EVERY = 8, 0.15  -- points of the way looked at for how far straight on it goes, and how often (s)

local function dist(ax, ay, bx, by)
    local dx, dy = ax - bx, ay - by
    return math.sqrt(dx * dx + dy * dy)
end

function Motor.new()
    return { goal = nil, status = "idle", mode = nil, requestT = 0, requested = nil }
end

-- Squares along the segment are walkable, with no car on them, and no wall, closed door, window or
-- fence edge lies between consecutive squares.
function Motor.lineClear(x0, y0, x1, y1, z, limit)
    local cell = getCell()
    local length = dist(x0, y0, x1, y1)
    if limit and length > limit then
        x1, y1 = x0 + (x1 - x0) * limit / length, y0 + (y1 - y0) * limit / length
        length = limit
    end
    local steps = math.max(1, math.ceil(length / 0.4))
    local prev = cell:getGridSquare(math.floor(x0), math.floor(y0), z)
    if not prev then return false end
    for k = 1, steps do
        local f = k / steps
        local sq = cell:getGridSquare(math.floor(x0 + (x1 - x0) * f), math.floor(y0 + (y1 - y0) * f), z)
        -- (A car's squares count as free.)
        if not sq or not sq:isFree(false) or sq:isVehicleIntersecting() then return false end
        if sq ~= prev then
            if prev:isBlockedTo(sq) or prev:getHoppableTo(sq) or prev:isWindowTo(sq) then return false end
            prev = sq
        end
    end
    return true
end

-- Convert a world direction into the engine's screen-relative input vector, which the
-- engine maps back with world.x = in.y + in.x and world.y = in.y - in.x.
local function steerInput(wx, wy)
    local ix, iy = (wx - wy) / 2, (wx + wy) / 2
    local len = math.sqrt(ix * ix + iy * iy)
    if len < 1e-6 then return 0, 0 end
    return ix / len, iy / len
end

-- Bend a world direction away from zombies close to the survivor's path, where they would bite it, and
-- where, sprinting into one, it would fall (Sim's bump); not on its way through one (`m.through`). `m.obstacles` is
-- refreshed by the controller every think step.
Motor.AVOID_RADIUS = 2.2

local function avoid(m, px, py, dx, dy)
    local obs = m.obstacles
    local len = math.sqrt(dx * dx + dy * dy)
    if not obs or m.through or len < 1e-6 then return dx, dy end
    dx, dy = dx / len, dy / len
    local ax, ay = 0, 0
    for _, o in ipairs(obs) do
        local rx, ry = px - o.x, py - o.y
        local d = math.sqrt(rx * rx + ry * ry)
        if d > 0.01 and d < Motor.AVOID_RADIUS then
            -- Only zombies ahead of or beside the direction of travel matter.
            local ahead = -(rx * dx + ry * dy) / d
            if ahead > -0.3 then
                local w = ((Motor.AVOID_RADIUS - d) / Motor.AVOID_RADIUS) ^ 2 * 2.5
                ax, ay = ax + rx / d * w, ay + ry / d * w
            end
        end
    end
    return dx + ax, dy + ay
end
Motor.avoid = avoid

local function steerToward(m, player, x, y)
    local wx, wy = avoid(m, player:getX(), player:getY(), x - player:getX(), y - player:getY())
    local ix, iy = steerInput(wx, wy)
    m.autoVec = m.autoVec or Vector2.new(0, 0)
    m.autoVec:set(ix, iy)
    player:setAutoWalkDirection(m.autoVec)
    if not player:isAutoWalk() then player:setAutoWalk(true) end
    m.steering = true
end

local function stopSteering(m, player)
    if m.steering then
        player:setAutoWalk(false)
        m.steering = false
    end
end

local function cancelPath(m, player)
    if m.pathing then
        player:getPathFindBehavior2():cancel()
        player:setPath2(nil)
        m.pathing = false
    end
end

-- A fence edge right ahead of the survivor (the path finder vaults it at the current gait).
function Motor.fenceAhead(player)
    local sq = player:getCurrentSquare()
    if not sq then return false end
    local x = player:getX() + player:getForwardDirectionX() * 0.9
    local y = player:getY() + player:getForwardDirectionY() * 0.9
    local ahead = getCell():getGridSquare(math.floor(x), math.floor(y), sq:getZ())
    return ahead ~= nil and ahead ~= sq and sq:getHoppableTo(ahead) ~= nil
end

-- Squares the engine counts as "in trees" for a sprinting survivor (IsoGameCharacter
-- isInTreesNoBush): a tree, or a low or high hedge. Sprinting into one knocks the survivor
-- over ("BumpFall", obstacle "tree").
local function sprintTrips(sq)
    if sq:HasTree() then return true end
    local props = sq:getProperties()
    local movement = props and props:get("Movement")
    return movement == "HedgeLow" or movement == "HedgeHigh"
end

-- A tree or hedge on the survivor's square or just ahead.
function Motor.treeAhead(player)
    local sq = player:getCurrentSquare()
    if not sq then return false end
    if sprintTrips(sq) then return true end
    local fx, fy = player:getForwardDirectionX(), player:getForwardDirectionY()
    for _, d in ipairs({ 0.7, 1.4 }) do
        local ahead = getCell():getGridSquare(math.floor(player:getX() + fx * d), math.floor(player:getY() + fy * d), sq:getZ())
        if ahead and ahead ~= sq and sprintTrips(ahead) then return true end
    end
    return false
end

-- Called every OnPlayerUpdate while ZedWatch is in control.
function Motor.applyGait(player, gait)
    local sneak = gait == "sneak"
    if player:isSneaking() ~= sneak then player:setSneaking(sneak) end
    player:setForceRun(gait == "run")
    player:setForceSprint(gait == "sprint")
end

function Motor.releaseGait(player)
    player:setForceRun(false)
    player:setForceSprint(false)
    if player:isSneaking() then player:setSneaking(false) end
end

-- How far along the way the planner found (m.way) the straight line to it is clear.
local function via(m, px, py, z)
    local w = m.way
    if not w then return nil end
    local t = getTimestampMs() / 1000
    if m.viaT and t - m.viaT < Motor.VIA_EVERY then return m.viaX, m.viaY end
    m.viaT, m.viaX, m.viaY = t, nil, nil
    local first = Route.near(w, px, py)
    for k = math.min(w.n, first + Motor.VIA), first, -1 do
        if dist(px, py, w.x[k], w.y[k]) > 0.5 and Motor.lineClear(px, py, w.x[k], w.y[k], z) then
            m.viaX, m.viaY = w.x[k], w.y[k]
            break
        end
    end
    return m.viaX, m.viaY
end

-- Request travel to (x, y, z). `arrive` overrides how close counts as there; `way` is the way there the planner found
-- where the straight line is none (Route.to).
function Motor.goTo(m, player, x, y, z, t, arrive, way)
    local px, py = player:getX(), player:getY()
    m.goal = { x = x, y = y, z = z }
    m.arrive = arrive
    m.way, m.viaT = way, nil
    m.status = "working"
    m.through = nil
    -- (Not where a straight line has just been stopped by something: the controller's watchBlocked.)
    if t >= (m.noSteerUntil or -1) and Motor.lineClear(px, py, x, y, z) then
        cancelPath(m, player)
        m.mode = "steer"
        return
    end
    m.mode = "path"
    local pending = m.pathing and player:getPath2() == nil
    if m.pathing and m.requested and dist(m.requested.x, m.requested.y, x, y) < (pending and Motor.REPATH_NEAR or 1.2)
        and t - m.requestT < Motor.PATH_PATIENCE * (pending and 1 or 4) then
        return
    end
    m.requested = { x = x, y = y, z = z }
    m.requestT = t
    m.pathing = true
    player:getPathFindBehavior2():pathToLocationF(x, y, z)
end

-- Advance movement every frame. Returns the current status: working, arrived, failed, idle.
function Motor.update(m, player)
    if m.status ~= "working" or m.action then return m.status end
    Motor.standUp(player)
    local g = m.goal
    local px, py = player:getX(), player:getY()
    if dist(px, py, g.x, g.y) < (m.arrive or Motor.ARRIVE) then
        Motor.stop(m, player)
        m.status = "arrived"
        return m.status
    end
    if m.mode == "steer" then
        steerToward(m, player, g.x, g.y)
        return m.status
    end
    -- Path mode. While the request is still pending, steer along the way the planner found, or, where it found none,
    -- if the first stretch is clear.
    local pending = player:getPath2() == nil
    local vx, vy
    if pending then
        if m.way then vx, vy = via(m, px, py, g.z)
        elseif Motor.lineClear(px, py, g.x, g.y, g.z, Motor.STEER_LOOKAHEAD) then vx, vy = g.x, g.y end
    end
    if vx then
        steerToward(m, player, vx, vy)
    else
        stopSteering(m, player)
    end
    local result = player:getPathFindBehavior2():update()
    if result == BehaviorResult.Succeeded then
        Motor.stop(m, player)
        m.status = "arrived"
    elseif result == BehaviorResult.Failed then
        Motor.stop(m, player)
        m.status = "failed"
    end
    return m.status
end

function Motor.stop(m, player)
    stopSteering(m, player)
    cancelPath(m, player)
    m.status, m.requested, m.mode = "idle", nil, nil
end

-- Remove the player's own queued actions (or another mod's) when taking control.
function Motor.clearActions(player)
    ISTimedActionQueue.clear(player)
end

-- How long (s) one of the game's own timed actions takes this survivor as it is now: the ticks the action itself
-- names, with what moods, pain and temperature add to them (ISBaseTimedAction.adjustMaxTime, as the game does when it
-- starts one), at the engine's clock (its multiplier, 1.6 a thirtieth of a second).
Motor.TICKS = Rules.facts.formulas["GameTime.getThirtyFPSMultiplier"][1] * 30
function Motor.seconds(action)
    local ticks = action.maxTime or 0
    if ticks > 1 and action.adjustMaxTime then
        local ok, adjusted = pcall(action.adjustMaxTime, action, ticks)
        if ok and type(adjusted) == "number" then ticks = adjusted end
    end
    return math.max(0, ticks) / Motor.TICKS
end

-- Queue a vanilla timed action as ZedWatch's own. `m.action` pauses movement until done.
function Motor.queue(m, player, action, label)
    action.zedwatch = true
    m.action = { action = action, label = label }
    ISTimedActionQueue.add(action)
end

-- True while any action ZedWatch queued is still pending or running. Vanilla merges
-- consecutive transfers into the first one, so a single tracked action is not enough.
function Motor.actionBusy(m, player)
    if not m.action then return false end
    local queue = ISTimedActionQueue.getTimedActionQueue(player)
    local list = queue and queue.queue or {}
    for _, a in ipairs(list) do
        if a == m.action.action or a.zedwatch then return true end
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

-- Close an open door (the same toggle the path finder uses to open one). Returns true only
-- if the door is actually closed afterwards; an obstructed door stays open.
function Motor.closeDoor(player, door)
    if not door:isOpen() then return true end
    if door:isObstructed() then return false end
    door:ToggleDoor(player)
    return not door:isOpen()
end

-- Melee: face the zombie and attack the way the attack button does (vanilla calls
-- DoAttack from its attack handler). The engine picks the move itself: a swing with a
-- weapon, a shove with bare hands or at point-blank range, a stomp on a zombie on the floor.
-- `shove` asks for a shove even with a weapon in hand, the way vanilla's own shove input
-- does (IsoPlayer.setDoShove before the attack); otherwise the engine swings the weapon,
-- whatever the distance (a zombie inside the weapon's minimum range gets a missed swing).
function Motor.strike(m, player, zombie, shove)
    Motor.stop(m, player)
    Motor.standUp(player)
    player:faceThisObject(zombie)
    m.ownSwingT = getTimestampMs() / 1000
    player:setDoShove(shove == true)
    return player:DoAttack(0)
end

-- Ready a shove after a weapon's blow: what is left of its melee delay is cut as the game's own shove key
-- cuts it (IsoPlayer's controls: to shoveAfter, unless the last attack was a shove or a stomp).
function Motor.readyShove(player, handLast)
    if handLast or player:getMeleeDelay() <= Rules.engine.shoveAfter then return end
    player:setMeleeDelay(Rules.engine.shoveAfter)
end

-- Turn to watch a zombie without moving.
function Motor.face(player, zombie)
    player:faceThisObject(zombie)
end

-- The timed actions one of the game's own routines queues (`fn`), taken instead of queued: what the game would do, as
-- the game does it, to be timed (Motor.seconds) or queued as ZedWatch's own. Nil where the routine failed.
function Motor.captured(fn)
    local add, actions = ISTimedActionQueue.add, {}
    ISTimedActionQueue.add = function(action) actions[#actions + 1] = action; return action end
    local ok = pcall(fn)
    ISTimedActionQueue.add = add
    return ok and actions or nil
end

-- What getting a melee weapon into the hands takes, the game's own way: from the hotbar where it is attached
-- (ISHotbar.equipItem), otherwise as the inventory's menu does it, out of a bag, a bag in a bag, the floor or a
-- container about first (ISInventoryPaneContextMenu.equipWeapon, both hands for a two-handed weapon).
local function equipping(player, item, attached)
    return function()
        if attached then getPlayerHotbar(player:getPlayerNum()):equipItem(item)
        else ISInventoryPaneContextMenu.equipWeapon(item, true, item:isTwoHandWeapon(), player:getPlayerNum()) end
    end
end

-- How long (s) getting it into the hands takes this survivor now, as the inventory's menu would (the hotbar's own
-- equip is quicker, but is not played out to time it: it can drop what is in the hands as it is called), and whether
-- it is then held in both hands: as the game's own equip action (ISEquipWeaponAction) settles it for the item, which
-- is the weapon its fight is played with.
function Motor.fetchSeconds(player, item)
    local actions = Motor.captured(equipping(player, item, false))
    if not actions then return math.huge, nil end
    local total, both = 0, nil
    for _, action in ipairs(actions) do
        total = total + Motor.seconds(action)
        if action.item == item and action.twoHands ~= nil then both = action.twoHands and true or false end
    end
    return total, both
end

-- Equip a melee weapon the game's own way (above), every action ZedWatch's.
function Motor.equip(m, player, item, attached)
    local actions = Motor.captured(equipping(player, item, attached and getPlayerHotbar and getPlayerHotbar(player:getPlayerNum()) ~= nil))
    if not actions or #actions == 0 then return false end
    for k = 1, #actions - 1 do
        actions[k].zedwatch = true
        ISTimedActionQueue.add(actions[k])
    end
    Motor.queue(m, player, actions[#actions], "equip")
    return true
end

-- Preview only the hotbar path that queues actions without dropping an item.
-- The inventory menu remains the path for a regrip, bag in hand or remote loot.
local function armHotbar(player, item, attached)
    if not attached or not getPlayerHotbar or item:getContainer() ~= player:getInventory() then return false end
    local primary, secondary = player:getPrimaryHandItem(), player:getSecondaryHandItem()
    if primary == item or secondary == item or (primary and isForceDropHeavyItem(primary))
        or instanceof(primary, "InventoryContainer") or instanceof(secondary, "InventoryContainer") then return false end
    local bar = getPlayerHotbar(player:getPlayerNum())
    return bar and bar:isItemAttached(item) and bar
end

-- Vanilla previews run synchronously. Restore the routine's environment
-- before any subsequent action or UI event can use it.
local function previewWith(fn, globals, ...)
    local environment = getfenv(fn)
    setfenv(fn, setmetatable(globals, { __index = environment }))
    local ok, result = pcall(fn, ...)
    setfenv(fn, environment)
    return ok, result
end

-- For a single transfer from a worn bag to the main inventory the server's
-- Transaction.getDuration uses the same weight/trait formula as the vanilla
-- constructor's local mode. The constructor sets -1 in client mode. Ask it
-- for the nominal local duration in a temporary environment, without sending
-- a transaction. World-item transfers take a different server path.
local function armTransferSeconds(action, ping)
    local player, source = action.character, action.srcContainer
    if not source or action.destContainer ~= player:getInventory() or not source:isInCharacterInventory(player)
        or action.item:getWorldItem() then return math.huge end
    if ping == nil then return math.huge end
    local ok, localAction = previewWith(ISInventoryTransferAction.new, { isClient = function() return false end },
        ISInventoryTransferAction, player, action.item, source, action.destContainer)
    if not ok or not localAction or localAction.maxTime < 0 then return math.huge end
    -- A game tick at the planner's clock is slightly longer than the
    -- transaction server's 20 ms tick. Include the observed round trip.
    return localAction.maxTime / Motor.TICKS + ping
end

function Motor.armPrice(player, item, attached, ping)
    local actions
    local bar = armHotbar(player, item, attached)
    if bar then
        actions = Motor.captured(function()
            -- equipItem refreshes the inventory UI after adding the actions.
            -- The real equip action updates the inventory when it performs.
            local previewData = { playerInventory = { refreshBackpacks = function() end } }
            local ok, err = previewWith(bar.equipItem, { getPlayerData = function() return previewData end }, bar, item)
            if not ok then error(err, 0) end
        end)
    else
        actions = Motor.captured(equipping(player, item, false))
    end
    if not actions or #actions == 0 then return math.huge end
    local seconds, both = Motor.armDuration(actions, item, ping)
    return seconds, both, actions
end

-- Recheck the actual actions we will queue. Moodles, temperature and
-- transaction estimates can change after the stop was played.
function Motor.armDuration(actions, item, ping)
    if not actions then return math.huge end
    local seconds, both = 0, nil
    for _, action in ipairs(actions) do
        local duration
        if isClient() and action.srcContainer and action.destContainer then
            duration = armTransferSeconds(action, ping)
            action.zwTransferSeconds = duration
        elseif (action.maxTime or 0) < 0 then
            duration = math.huge
        else
            duration = Motor.seconds(action)
        end
        seconds = seconds + duration
        if action.item == item and action.twoHands ~= nil then both = action.twoHands and true or false end
    end
    return seconds, both
end

function Motor.armEquip(m, player, item, actions)
    local queue = ISTimedActionQueue.getTimedActionQueue(player)
    if not actions or #actions == 0 or #queue.queue > 0 then return false end
    for i, action in ipairs(actions) do
        action.zedwatch = true
        if not ISTimedActionQueue.add(action) or queue.queue[#queue.queue] ~= action then
            if i > 1 then ISTimedActionQueue.clear(player) end
            return false
        end
    end
    m.action = { action = actions[#actions], label = "equip" }
    return true
end

-- A queued action still needs the preview adjustment. A running action's
-- maxTime was adjusted by the engine already.
function Motor.equipRemaining(m, player)
    if not m.action or m.action.label ~= "equip" then return nil end
    local queue = ISTimedActionQueue.getTimedActionQueue(player)
    local remaining = 0
    for i, action in ipairs(queue.queue) do
        if not action.zedwatch then return math.huge end
        local running = i == 1 and action.action and action.getJobDelta
        local ticks = action.maxTime or 0
        local seconds
        if action.zwTransferSeconds then
            local granted = running and action.transactionId and action.transactionId ~= 0
                and getItemTransactionDuration(action.transactionId)
            if granted and granted > 0 then seconds = granted / Motor.TICKS
            else
                seconds = action.zwTransferSeconds
                if running then
                    local now = getTimestampMs()
                    action.zwWaitingAt = action.zwWaitingAt or now
                    local elapsed = (now - action.zwWaitingAt) / 1000
                    if elapsed > seconds then return math.huge end
                end
                running = false
            end
        elseif ticks < 0 then
            return math.huge
        else
            seconds = running and ticks / Motor.TICKS or Motor.seconds(action)
        end
        if running then seconds = seconds * (1 - math.max(0, math.min(1, action:getJobDelta()))) end
        remaining = remaining + seconds
        if action == m.action.action then return remaining end
    end
    return math.huge
end

-- Sit on the ground to recover endurance faster (vanilla action).
function Motor.sit(m, player)
    Motor.stop(m, player)
    if player:isSitOnGround() then return end
    Motor.queue(m, player, ISSitOnGround:new(player), "sit")
end

-- Stand up from the ground or furniture the way vanilla does.
function Motor.standUp(player)
    if player:isSitOnGround() or player:isSittingOnFurniture() then
        player:setVariable("forceGetUp", true)
    end
end

function Motor.wake(player)
    if player:isAsleep() then player:forceAwake() end
end

return Motor
