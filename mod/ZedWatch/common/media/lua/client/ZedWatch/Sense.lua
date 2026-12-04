-- ZedWatch perception: the only module that reads the game world. It turns live objects into
-- the plain tables the pure modules (Threat, Gait, Planner, Trigger) consume, and implements
-- the Planner's `world` interface over the client's loaded cell.

local Model = require "ZedWatch/Model"
local Threat = require "ZedWatch/Threat"
local Rules = require "ZedWatch/Rules"

local Order = require "ZedWatch/Order"
local Sense = {}

local function now() return getTimestampMs() / 1000 end
Sense.now = now

local function squareAt(x, y, z)
    return getCell():getGridSquare(math.floor(x), math.floor(y), z)
end
Sense.squareAt = squareAt

local function isWater(sq)
    local props = sq:getProperties()
    return props ~= nil and props:has(IsoFlagType.water)
end

-- LosUtil.TestResults is an inner enum Lua cannot index, so results are compared by name.
-- Sight passes through open doors and windows (zombies see through glass) but not walls or
-- closed doors.
-- The same, in the current cell.
function Sense.lineClear(x0, y0, x1, y1, z, z1) return Sense.sightClear(getCell(), x0, y0, x1, y1, z, z1) end

function Sense.sightClear(cell, x0, y0, x1, y1, z, z1, melee)
    local r = tostring(LosUtil.lineClear(cell, math.floor(x0), math.floor(y0), z, math.floor(x1), math.floor(y1), z1 or z, false))
    return r ~= "Blocked" and r ~= "ClearThroughClosedDoor" and (not melee or r ~= "ClearThroughWindow")
end

-- The engine emits container changes for door and window toggles as well.
-- A stop certificate cannot carry sight or inventory assumptions across them.
local armRevision = 0
function Sense.armRevision() return armRevision end
if Events then
    local function changed() armRevision = armRevision + 1 end
    if Events.OnContainerUpdate then Events.OnContainerUpdate.Add(changed) end
    if Events.OnObjectAdded then Events.OnObjectAdded.Add(changed) end
    if Events.OnObjectAboutToBeRemoved then Events.OnObjectAboutToBeRemoved.Add(changed) end
end

-- What zombie `zed` at (zx, zy) has to climb to come straight at (px, py): the first low fence, or open or broken
-- window, across its way: { kind, x, y (a point where its climb starts: half a tile before the edge, as traced),
-- nx, ny (a unit vector across it, toward the zombie) }, or nil when there is none, or its way is shut (a wall, a
-- door, a window it would have to break). (Whether it comes that way is the engine's to say.)
Sense.FENCE_NEAR = 6    -- looked for of zombies this near
function Sense.fence(cell, zed, zx, zy, px, py, pz)
    local steps = math.max(1, math.ceil(math.max(math.abs(px - zx), math.abs(py - zy)) * 2))
    local cx, cy = math.floor(zx), math.floor(zy)
    local sq = cell:getGridSquare(cx, cy, pz)
    for k = 1, steps do
        local nx, ny = math.floor(zx + (px - zx) * k / steps), math.floor(zy + (py - zy) * k / steps)
        -- (Across a corner: over the one edge, then the other.)
        for turn = 1, 2 do
            local tx, ty = nx, turn == 1 and cy or ny
            if tx ~= cx or ty ~= cy then
                local to = cell:getGridSquare(tx, ty, pz)
                if not sq or not to then return nil end
                local hop = sq:getHoppableTo(to)
                if hop then
                    local window = instanceof(hop, "IsoWindow")
                    if window and not hop:canClimbThrough(zed) then return nil end
                    local ex, ey = tx - cx, ty - cy
                    return { kind = (window or sq:isWindowTo(to)) and "window" or "fence", nx = -ex, ny = -ey,
                        x = math.max(cx, tx) - 0.5 * ex, y = math.max(cy, ty) - 0.5 * ey }
                end
                -- (A wall or a shut door: it goes some other way.)
                if sq:isBlockedTo(to) then return nil end
                cx, cy, sq = tx, ty, to
            end
        end
    end
    return nil
end

-- Can a blow pass from (x0, y0) to a zombie at (x1, y1) on floor z: the same test the engine makes of it
-- (CombatManager.calcValidTarget, calculateHitListWeapon, calcHitListShove), by the squares each stands
-- in: a wall blocks it, and so does a tree whose square blocks sight, on a diagonal past it. Returns that
-- as a function which keeps each answer, for the plans of one moment.
function Sense.sight(z, melee)
    local cell, known = getCell(), {}
    return function(x0, y0, x1, y1)
        local ax, ay, bx, by = math.floor(x0), math.floor(y0), math.floor(x1), math.floor(y1)
        if ax == bx and ay == by then return true end
        local key = ax .. "," .. ay .. ":" .. bx .. "," .. by
        local v = known[key]
        if v == nil then
            v = Sense.sightClear(cell, ax, ay, bx, by, z, nil, melee)
            known[key] = v
        end
        return v
    end
end

-- Is there a floor at (x, y, z), as the engine has it (IsoGridSquare.TreatAsSolidFloor: where there is none, one falls)?
function Sense.floor(x, y, z)
    local sq = squareAt(x, y, z)
    return sq ~= nil and sq:TreatAsSolidFloor()
end

-- A square nothing stands in the way on: open ground, and no car on it (a car's squares count as free). Furniture under a
-- window or by a low fence is stood on, as the engine has it (IsoGridSquare.canStand: one climbs out over the bed under a
-- window), though it stands in the way anywhere else.
function Sense.open(sq)
    if sq:isFree(false) then return not sq:isVehicleIntersecting() end
    return sq:getProperties():has(IsoFlagType.solidtrans) and sq:canStand() and not sq:isVehicleIntersecting()
end

-- Is there a tall fence between two squares beside one another that can be climbed from `a` (IsoPlayer.canClimbOverWall,
-- which answers only for the square the survivor is on)?
function Sense.tallFence(a, b)
    if a:getBuilding() or b:getBuilding() or a:haveRoofFull() or b:haveRoofFull() or b:isSolid() or b:isSolidTrans() then return false end
    local north = a:getX() == b:getX()
    local on = (a:getX() + a:getY() > b:getX() + b:getY()) and a or b
    local collide, hop = north and IsoFlagType.collideN or IsoFlagType.collideW, north and IsoFlagType.HoppableN or IsoFlagType.HoppableW
    if on:has(IsoFlagType.CantClimb) or not on:has(IsoObjectType.wall) or not on:has(collide) or on:has(hop) then return false end
    local above = squareAt(on:getX(), on:getY(), on:getZ() + 1)
    return not (above and above:has(collide))
end

-- How long climbing over one takes the survivor (s), failed tries with it, by the engine's odds (ClimbOverWallState.
-- setParams: it fails one time in getClimbingFailChanceInt, and struggles one in half of that), or nil when it would not.
function Sense.wallSeconds(player)
    local V = Rules.facts.vaults
    local easy = getSandboxOptions():getOptionByName("EasyClimbing")
    if easy and easy:getValue() then return V.wall end
    local n = player:getClimbingFailChanceInt()
    if n < 2 then return nil end
    return V.struggle / (1 - 1 / n)
end

-- What getting across the edge between two squares beside one another takes the survivor on top of its walk (s; nil: no
-- way; "wall": a tall fence; "hop": a low one, its vault): a fence's vault, an open or broken window's climb, a shut door's
-- opening (the path finder sees to all three; not a door that is locked or barred, unless it is locked from within).
Sense.DOOR = 0.05    -- it is opened as it is walked into: next to nothing, but no corner is cut through one
local function edge(player, a, b)
    local hop = a:getHoppableTo(b)
    if hop then
        if not instanceof(hop, "IsoWindow") then return "hop" end
        return hop:canClimbThrough(player) and Rules.facts.windows.climb or nil
    end
    if a:isBlockedTo(b) then
        local door = a:getDoorTo(b)
        if not door then return Sense.tallFence(a, b) and "wall" or nil end
        if door:isBarricaded() or door:isLockedByKey() then return nil end
        if door:isLocked() and not player:getCurrentSquare():getBuilding() then return nil end
        return Sense.DOOR
    end
    local window = a:getWindowTo(b)
    if window then return window:canClimbThrough(player) and Rules.facts.windows.climb or nil end
    return 0
end

-- The edges last looked at, kept for EDGES_KEPT to twice as long: the ground changes little, and a plan asks for the
-- same thousand edges as the one before.
Sense.EDGES_KEPT = 3
local edges = { new = {}, old = {}, t = 0 }
local function edgeAt(player, x0, y0, x1, y1, z)
    local t = now()
    if t - edges.t > Sense.EDGES_KEPT then edges.old, edges.new, edges.t = edges.new, {}, t end
    local key = ((math.min(x0, x1) * 40000 + math.min(y0, y1)) * 8 + z) * 2 + (x0 == x1 and 1 or 0)
    local v = edges.new[key]
    if v == nil then
        v = edges.old[key]
        if v == nil then
            local a, b = squareAt(x0, y0, z), squareAt(x1, y1, z)
            v = a and b and edge(player, a, b) or false
        end
        edges.new[key] = v
    end
    return v or nil
end

-- World view with a short-lived cache: the planner asks about the same squares many times
-- per plan, and each answer costs a Java call.
function Sense.world(player, climbs)
    -- (`fenceLunge`: whether a climber near the survivor may lunge as it comes over: Sense.lore.)
    local w = { walk = {}, cov = {}, ind = {}, fenceLunge = Sense.lore().fenceLunge }
    local cell = getCell()

    local function key(x, y, z) return math.floor(x) .. "," .. math.floor(y) .. "," .. z end

    function w:walkable(x, y, z)
        local k = key(x, y, z)
        local v = self.walk[k]
        if v == nil then
            local sq = squareAt(x, y, z)
            v = sq ~= nil and Sense.open(sq) and not isWater(sq)
            self.walk[k] = v
        end
        return v
    end

    function w:cover(x, y, z)
        local k = key(x, y, z)
        local v = self.cov[k]
        if v == nil then
            local sq = squareAt(x, y, z)
            v = 0
            if sq then
                if sq:HasTree() then v = 1 elseif sq:hasBush() then v = 0.45 end
            end
            self.cov[k] = v
        end
        return v
    end

    -- Cache RGB and the first matching cover sprite for each face in object-list order for this plan.
    local tiles = {}
    function w:spotTile(x, y, z)
        local k = key(x, y, z)
        if tiles[k] then return tiles[k] end
        local tile = { light = 1 }
        tiles[k] = tile
        local sq = squareAt(x, y, z)
        if not sq then return tile end
        tile.indoors = sq:getRoom() ~= nil
        sq:cacheLightInfo()
        local rgb = sq:getLightInfo(player:getPlayerNum())
        if rgb then
            local r, g, b = rgb:getR(), rgb:getG(), rgb:getB()
            tile.light = (r + g + b) / Rules.facts.formulas["IsoZombie.spottedNew"][3]
            tile.targetLight = math.max(r, g, b)
        end
        local objects = sq:getObjects()
        for i = 0, objects:size() - 1 do
            local sprite = objects:get(i):getSprite()
            local cover = sprite and Rules.facts.cover[sprite:getName()]
            if cover then
                for _, dir in ipairs({ "N", "S", "W", "E" }) do
                    if not tile[dir] and (cover[2] == "all" or cover[2]:find(dir, 1, true)) then tile[dir] = cover[1] end
                end
            end
        end
        return tile
    end

    function w:indoors(x, y, z)
        local k = key(x, y, z)
        local v = self.ind[k]
        if v == nil then
            local sq = squareAt(x, y, z)
            v = sq ~= nil and sq:getBuilding() ~= nil
            self.ind[k] = v
        end
        return v
    end

    local vehicles, start, finish, hit
    function w:vehicleBetween(watcher, x, y, z, pause)
        if not vehicles then
            vehicles = ArrayList.new()
            vehicles:addAll(cell:getVehicles())
            start, finish, hit = Vector3f.new(), Vector3f.new(), Vector3f.new()
        end
        if vehicles:isEmpty() then return false end
        local lift = Rules.facts.formulas["IsoZombie.isVehicleBetween"][1]
        start:set(x, y, z + lift)
        finish:set(watcher.x, watcher.y, watcher.z + lift)
        for i = 0, vehicles:size() - 1 do
            if pause then pause() end
            if vehicles:get(i):getIntersectPoint(start, finish, hit) then return true end
        end
        return false
    end

    function w:losClear(x0, y0, x1, y1, z, z1)
        return Sense.sightClear(cell, x0, y0, x1, y1, z, z1)
    end

    -- (`climbs`: over tall fences too.)
    if player then
        local wall = climbs and Sense.wallSeconds(player) or nil
        function w:step(x0, y0, x1, y1, z)
            local v = edgeAt(player, x0, y0, x1, y1, z)
            if v == "wall" then return wall, "wall" end
            if v == "hop" then return Rules.facts.vaults.walk, "hop" end
            return v
        end
    end

    return w
end

-- Ordinary sight opportunities for one hide plan. A remote zombie can still acquire the survivor on its owner.
local acquisitionStates = { [""] = true }
for _, state in ipairs(Rules.facts.fields["NetworkZombieManager.canSpotted"]) do acquisitionStates[state] = true end
function Sense.hideSight(player, entries, reach, pause, model, hearing, horizon, pursuitMemory)
    local lore = SandboxVars and SandboxVars.ZombieLore or {}
    local climate, time = getClimateManager(), getGameTime()
    local p = { view = time:getViewDist(), viewMax = time:getViewDistMax(), legacy = lore.SpottedLogic == false,
        multiplier = time:getMultiplier(), frameSeconds = time:getRealworldSecondsSinceLastUpdate(),
        inactive = time:isZombieInactivityPhase(),
        aiming = player:isAiming(), sneakMod = player:getSneakSpotMod(),
        conspicuous = player:hasTrait(CharacterTrait.CONSPICUOUS), inconspicuous = player:hasTrait(CharacterTrait.INCONSPICUOUS) }
    local doomSight, sight = Rules.sightClasses(tonumber(lore.Sight))
    local daylight = math.min(climate:getDayLightStrength(), climate:getAmbient())
    local rain, fog = climate:getRainIntensity(), climate:getFogIntensity()
    p.rain, p.fog = rain, fog
    local watchers, index = {}, player:getPlayerNum()
    if player:isGhostMode() then return p, watchers end
    if pursuitMemory then
        local bonus, memory = Rules.pursuitTimes(p, pursuitMemory)
        horizon = horizon + bonus + memory
    end
    local range = reach + math.max(p.view, hearing or 0)
    for _, entry in ipairs(entries) do
        if pause then pause() end
        local speed = entry.speed or model:zombieSpeed(entry.class, entry.walk)
        if entry.engaged or entry.hunting or entry.targetsMe or entry.dist <= range + speed * (horizon or 0) + Rules.engine.lungeRange then
            local z = entry.id
            local sq = z:getCurrentSquare()
            if sq then
                entry.speed = speed
                entry.lunge = entry.lunge or model:lungeSpeed(entry.class, entry.walk)
                local worn, eating = z:getWornItemsVisionModifier(), z:getEatBodyTarget() ~= nil
                local target = z:getTarget()
                local targetSquare = target and target:getCurrentSquare()
                local light = targetSquare and instanceof(target, "IsoPlayer") and targetSquare:getLightLevel(target:getPlayerNum()) or daylight
                local w = { entry = entry, x = entry.x, y = entry.y, z = entry.z, worn = worn, eating = eating, sight = sight,
                    doomSight = doomSight, doomRadius = Rules.visionRadius(light, rain, fog, doomSight, worn, false),
                    here = sq:isCouldSee(index) or z:couldSeeHeadSquare(player) or (not player:isAsleep() and
                        (sq:isCanSee(index) or z:canSeeHeadSquare(player))),
                    radius = Rules.visionRadius(light, rain, fog, sight, worn, eating) }
                if entry.look then w.lx, w.ly = math.cos(entry.look), math.sin(entry.look)
                else w.lx, w.ly = Sense.look(z) end
                if target and target ~= player then w.targetDistance = math.abs(target:getX() - w.x) + math.abs(target:getY() - w.y) end
                local eligible = not z:isUseless() and not z:isReanimatedForGrappleOnly() and not sq:has(IsoFlagType.smoke)
                if isClient() and not entry.remote and target ~= player then
                    eligible = eligible and acquisitionStates[entry.state] and (not target or
                        (target:getX()-w.x)^2 + (target:getY()-w.y)^2 >= Rules.facts.formulas["NetworkZombieManager.canSpotted"][1])
                end
                w.eligible = eligible == true
                w.recent = target and z:isTargetLocationKnown()
                if entry.hunting or entry.targetsMe or entry.engaged then
                    w.goalX, w.goalY = entry.lastKnownX, entry.lastKnownY
                    local path = z:getPathFindBehavior2()
                    if path and (path:isGoalCharacter() or path:isGoalLocation() or path:isGoalSound()) then
                        w.goalX, w.goalY = path:getTargetX(), path:getTargetY()
                    end
                    w.known = target == player and w.recent or false
                end
                watchers[#watchers + 1] = w
            end
        end
    end
    return p, watchers
end

-- Zombie speed class from the replicated walk type, using the game's own classifier.
function Sense.zombieClass(z)
    if z:isCrawling() or z:isFakeDead() then return Model.CRAWLER end
    local walk = z:getWalkType()
    if walk then return IsoZombie.getSpeedTypeFromWalkType(walk) end
    local st = z:getSpeedType()
    if st >= 1 and st <= 3 then return st end
    return Model.FAST
end

-- A zombie's climb over a fence or in through a window, as the engine plays it (ClimbOverFenceState,
-- ClimbThroughWindowState): what it has become of it, set as it starts, and whether it has come over the top. nil
-- when `state`, the engine state it is in, is neither.
function Sense.climb(z, state)
    local what = state:find("ClimbOverFence", 1, true) and "Fence" or (state:find("ClimbThroughWindow", 1, true) and "Window") or nil
    if not what then return nil end
    return { kind = what:lower(), outcome = z:getVariableString("Climb" .. what .. "Outcome"),
        started = z:getVariableBoolean("Climb" .. what .. "Started") }
end

-- Down means temporarily harmless: knocked over or dead. Crawlers and fake-dead zombies are
-- on the floor too, but they bite whoever comes close, so they are never "down".
local function isDown(z)
    if z:isDead() or z:isKnockedDown() then return true end
    return z:isOnFloor() and not z:isCrawling() and not z:isFakeDead()
end

Sense.isDown = isDown

local function stateName(obj)
    local st = obj:getCurrentState()
    return st and tostring(st) or ""
end
Sense.stateName = stateName

-- Busy with a melee move (swing, shove or stomp): the next one cannot start yet.
function Sense.attacking(player)
    return player:isPerformingHostileAnimation() or player:getCurrentStateName() == "SwipeStatePlayer"
end

-- Free to act: not mid-move nor reeling. (A strike may still have to wait: Sense.strikeIn.)
function Sense.canAct(player)
    return not Sense.attacking(player) and not player:isAttackStarted() and not player:isSitOnGround()
        and Sense.recoilLeft(player) == nil
end

-- Ready for the next melee move: free, and past the last one's melee delay. The attack button handler
-- does not check these itself (vanilla input code does).
function Sense.canStrike(player)
    return Sense.canAct(player) and player:getMeleeDelay() <= 0
end

-- Seconds until the last strike's melee delay has run down, and until a shove may be pressed: after a
-- weapon's (handLast: not a shove's or a stomp's) the shove key cuts what is left (Motor.readyShove).
function Sense.strikeIn(player, handLast)
    local R = Rules.engine
    local left = math.max(0, player:getMeleeDelay()) / R.delayRate
    return left, handLast and left or math.min(left, R.shoveAfter / R.delayRate)
end

-- Is a guard up (the engine's tests as a bite lands, AttackState): a strike not aimed at the
-- floor under way, a weapon's by its attack type (set at the press, cleared as its swing
-- state ends), a shove's by the shove flag (bare hands' attack type is none). Returns up,
-- whether it is a shove's, and whether a strike aimed at the floor is under way instead (the
-- body does not turn during one: IsoGameCharacter.shouldBeTurning).
function Sense.guarding(player)
    local shoving = player:isDoShove()
    local attack = player:getVariableString("AttackType")
    local striking = shoving or (attack ~= nil and attack ~= "")
    if player:isAimAtFloor() then return false, false, striking end
    return striking, shoving, false
end

-- Seconds a recoil still keeps the survivor from acting, or nil when there is none. The
-- engine ignores attacks during them: a bite's hit reaction and a bump (Sim's bump: it goes on, but can do
-- nothing) last their measured medians (Measured, through Rules' normal profile); getting up after a fall takes about
-- 1.1 s (seen in the lab, not measured apart from the fall: Measured.fall times both).
Sense.RECOIL = { PlayerHitReactionState = Rules.normal.recoil, BumpedState = Rules.normal.bumpTime,
    PlayerGetUpState = 1.1, PlayerFallDownState = 1.6, PlayerKnockedDown = 2.5 }
function Sense.recoilLeft(player)
    local name = stateName(player)
    local base = Sense.RECOIL[name]
    if not base then return nil end
    local t = now()
    if Sense.recoilName ~= name or Sense.recoilPlayer ~= player then
        Sense.recoilName, Sense.recoilPlayer, Sense.recoilT = name, player, t
    end
    return math.max(0.1, base - (t - Sense.recoilT))
end

-- Is the survivor bumping a zombie it has run into (or falling over it)?
function Sense.bumping(player)
    return stateName(player) == "BumpedState"
end

-- Does engine state `state` of a zombie mean that it reels, from a blow, a shove or a bump?
function Sense.reeling(state)
    return state:find("Stagger", 1, true) ~= nil or state:find("HitReaction", 1, true) ~= nil or state:find("Bumped", 1, true) ~= nil
end

-- When the survivor came to stand idle, kept up every frame (Fight.frame): the engine's body
-- waits a moment after that before it turns (Measured.idleWait). Seconds it has stood idle,
-- or nil when it is not.
function Sense.idleFor(player, t)
    if stateName(player) ~= "IdleState" then
        Sense.idlePlayer, Sense.idleT = nil, nil
        return nil
    end
    if Sense.idlePlayer ~= player or not Sense.idleT then Sense.idlePlayer, Sense.idleT = player, t end
    return t - Sense.idleT
end

-- On the floor after a fall, a failed vault or a knock-down: nothing can be done until the
-- survivor is up again.
function Sense.playerDown(player)
    if player:isKnockedDown() then return true end
    local name = stateName(player)
    return name:find("FallDown", 1, true) ~= nil or name:find("GetUp", 1, true) ~= nil
        or name:find("KnockedDown", 1, true) ~= nil
end

-- Fighting profile of a held item (see Combat). Anything that is not a melee weapon in
-- working order counts as bare hands: the survivor shoves and stomps.
-- The game's BareHands weapon: MaxRange 1.1, a 0.5-dot (60 degree) cone; its shove pushes
-- the nearest zombie in reach.
-- The engine's weapon type for a melee weapon ("2handed", "1handed", "heavy", "knife",
-- "spear", "chainsaw"), which its animations (GameFacts) are keyed by: the engine's own
-- WeaponType.getWeaponType, or the same rules over the item's script values.
function Sense.weaponType(item)
    local ok, ty = pcall(function() return WeaponType.getWeaponType(item):getType() end)
    if ok and type(ty) == "string" and ty ~= "" then return ty end
    local anim = string.lower(item:getSwingAnim() or "")
    local two = item:isTwoHandWeapon()
    if anim == "stab" then return "knife" end
    if anim == "heavy" then return "heavy" end
    if two and anim == "spear" then return "spear" end
    if item:getType() == "Chainsaw" then return "chainsaw" end
    return two and "2handed" or "1handed"
end

-- A melee weapon's values as the engine uses them, read from the item itself, so any weapon
-- the game or a mod adds is described the same way: reach (MaxRange times the skill range
-- modifier), least reach, cone, hit count, speed, two-handedness, type, the character's skill
-- level for it and the damage a blow does at that level.
-- The engine's own combat speed for a swing now (IsoGameCharacter.calculateCombatSpeed, which
-- rolls the per-swing roll and so advances the game's dice: call it sparingly) and the range
-- Rules' formula gives for character `c` at the slowest and the fastest roll. Returns live,
-- least, most, or nil when the engine does not answer.
function Sense.combatSpeedCheck(player, c)
    local ok, live = pcall(function() return player:calculateCombatSpeed() end)
    if not ok or type(live) ~= "number" then return nil end
    return live, Rules.combatSpeed(c, Rules.doom, Rules.speed.rollLow), Rules.combatSpeed(c, Rules.doom, Rules.speed.rollHigh)
end

-- What the engine's own combat speed with the weapon held makes of what Rules' formula leaves out (the survivor's
-- clothing and arm injuries, kept private: neither hangs on the weapon), as a share of the formula's: its fastest roll
-- over the formula's at the same roll. Nil with no weapon held, or until the engine has been asked enough.
function Sense.privateShare(player)
    local held = player:getPrimaryHandItem()
    if not held or not instanceof(held, "HandWeapon") or held:isRanged() then return nil end
    local c = Sense.character(player, held)
    local live = c.engineSpeed
    if not live then return nil end
    c.engineSpeed = nil
    local formula = Rules.combatSpeed(c, Rules.doom, Rules.speed.rollHigh)
    if not formula or formula <= 0 then return nil end
    return live / formula
end

-- The engine's own combat speed with the weapon held, at its fastest roll (calculateCombatSpeed: the
-- survivor's clothing and arm injuries, which the engine keeps private, count in it). Every answer is rolled
-- anew: the greatest of the last few, asked at most this often, which the fastest can only be over. nil
-- until it has been asked a few times with this weapon.
Sense.SPEED_EVERY, Sense.SPEED_LAST, Sense.SPEED_LEAST = 0.15, 10, 5
function Sense.engineSpeed(player, item)
    local s, name, t = Sense.speeds, item:getFullType(), now()
    if not s or s.name ~= name then
        s = { name = name, t = -1e9, k = 0, values = {} }
        Sense.speeds = s
    end
    if t - s.t >= Sense.SPEED_EVERY then
        local ok, v = pcall(function() return player:calculateCombatSpeed() end)
        Sense.unread.combatSpeed = (not ok) or nil
        if ok and type(v) == "number" and v > 0 then
            s.k = s.k % Sense.SPEED_LAST + 1
            s.values[s.k] = v
        end
        s.t = t
    end
    if #s.values < Sense.SPEED_LEAST then return nil end
    local most = 0
    for _, v in ipairs(s.values) do if v > most then most = v end end
    return most
end

-- The doom rules with the damage factors of the combat configuration the running game has
-- (getCombatConfig: a server or mod may change it), or the shipped defaults (GameFacts.combat,
-- already in Rules) when the game does not answer.
function Sense.damageRules()
    local ok, base, increment, received, reduction, oneHanded = pcall(function()
        local cfg = getCombatConfig()
        return cfg:get(CombatConfigKey.BASE_WEAPON_DAMAGE_MULTIPLIER), cfg:get(CombatConfigKey.WEAPON_LEVEL_DAMAGE_MULTIPLIER_INCREMENT),
            cfg:get(CombatConfigKey.NON_PLAYER_RECEIVED_DAMAGE_MULTIPLIER), cfg:get(CombatConfigKey.GLOBAL_MELEE_DAMAGE_REDUCTION_MULTIPLIER),
            cfg:get(CombatConfigKey.DAMAGE_PENALTY_ONE_HANDED_TWO_HANDED_WEAPON_MULTIPLIER)
    end)
    if not ok or type(base) ~= "number" or type(increment) ~= "number" or type(received) ~= "number" or type(reduction) ~= "number"
        or type(oneHanded) ~= "number" then
        Sense.unread.combatConfig = true
        return Rules.doom
    end
    Sense.unread.combatConfig = nil
    return setmetatable({ damageBase = base, damageLevel = increment, zombiesReceive = received, meleeReduction = reduction,
        oneHanded = oneHanded }, { __index = Rules.doom })
end

-- Live reads the engine did not answer, by name: what they would change then counts for nothing,
-- and the lab's status line names them.
Sense.unread = {}

-- What the engine answers to `read`, or `default` if it does not answer with a number.
local function answer(name, default, read)
    local ok, value = pcall(read)
    if ok and type(value) == "number" then
        Sense.unread[name] = nil
        return value
    end
    Sense.unread[name] = true
    return default
end

-- When the survivor last bumped a zombie, by the engine's own clock (s; the game's alone has no state for the first
-- bump, as a client has), or nil when it does not say.
function Sense.lastBump(player)
    local at = answer("lastBump", 0, function() return player:getLastBump() end)
    return at > 0 and at / 1000 or nil
end

-- The engine's damage multipliers for this survivor and weapon (CombatManager.getDamage
-- multiplies the roll by both), 1 when the engine does not answer.
function Sense.damageMods(player, item)
    return answer("damageMod", 1, function() return item:getDamageMod(player) end)
        * answer("hittingMod", 1, function() return player:getHittingMod() end)
end

-- The body parts getDamage sums the pain of, as it counts them: from the first it names to the
-- second, in the engine's order (GameFacts.fields).
local PAINED = Rules.facts.fields["CombatManager.getDamage"]

-- The pain in the survivor's arms and hands (getDamage divides a blow by it: Rules.painDivide),
-- 0 where the game does not tell.
function Sense.armPain(player)
    return answer("armPain", 0, function()
        local parts, total = player:getBodyDamage():getBodyParts(), 0
        for i = BodyPartType.ToIndex(BodyPartType[PAINED[1]]), BodyPartType.ToIndex(BodyPartType[PAINED[2]]) do
            total = total + parts:get(i):getPain()
        end
        return total
    end)
end

-- What changes a blow for this survivor besides its weapon's and strength's multipliers and
-- its endurance (Rules.damage's `mods`): `c` is Sense.character's table for the same weapon.
function Sense.blowMods(player, item, c)
    return {
        roll = Sense.damageMods(player, item), pain = Rules.painDivide(Sense.armPain(player)),
        trait = answer("trait", 1, function() return player:getCharacterTraits():getTraitDamageDealtReductionModifier() end),
        oneHanded = c.oneHandedTwoHander or nil,
        panic = c.panic, stress = c.stress, tired = c.tired,
    }
end

-- A weapon's length (its script's WeaponLength, which no getter gives but its script's text does), which
-- decides where its floor blow lands; nil when the game does not say (Sim.LENGTH then).
local lengths = {}
function Sense.weaponLength(item)
    local kind = item:getFullType()
    if lengths[kind] == nil then
        lengths[kind] = false
        pcall(function()
            local lines = item:getScriptItem():getScriptLines()
            for i = 0, lines:size() - 1 do
                local v = tostring(lines:get(i)):match("WeaponLength%s*=%s*([%d%.]+)")
                if v then lengths[kind] = tonumber(v) or false end
            end
        end)
        Sense.unread.weaponLength = lengths[kind] == false or nil
    end
    return lengths[kind] or nil
end

-- The endurance a blow with `item` costs this survivor (Rules.swingEndurance), read live.
function Sense.swingEndurance(player, item, wrongHands)
    if not item:isUseEndurance() then return 0, 0 end
    return Rules.swingEndurance({
        weight = answer("weight", 1, function() return item:getWeight() end),
        fatigue = answer("fatigueMod", 1, function() return item:getFatigueMod(player) * player:getFatigueMod() end),
        mod = answer("enduranceMod", 1, function() return item:getEnduranceMod() end),
        trait = answer("enduranceTrait", 1, function() return player:getCharacterTraits():getTraitEnduranceLossModifier() end),
        wrongHands = wrongHands,
    })
end

-- The stomp power of the survivor's shoes, nil barefoot or where the game does not say.
function Sense.stompPower(player)
    local ok, power = pcall(function()
        local shoes = player:getWornItem(ItemBodyLocation.SHOES)
        return shoes and shoes:getStompPower()
    end)
    Sense.unread.stompPower = (not ok) or nil
    return ok and type(power) == "number" and power or nil
end

local function profileOf(player, item, name, unarmed, both, armShare)
    local speed = item:getBaseSpeed()
    if not speed or speed <= 0 then speed = 1 end
    local level = player:getWeaponLevel(item) or 0
    local minDamage, maxDamage = not unarmed and item:getMinDamage(), not unarmed and item:getMaxDamage()
    -- Its strikes timed for this survivor under doom (Rules.timing): its type's animations at
    -- the survivor's combat speed with it, in the hands it is (or would be: `both`) held in.
    local c = Sense.character(player, (not unarmed) and item or nil, both, armShare)
    c.unarmed = unarmed
    local damageRules = Sense.damageRules()
    local mods = not unarmed and Sense.blowMods(player, item, c)
    local tm = Rules.timing(c, Rules.doom)
    local endurance, hitEndurance = Sense.swingEndurance(player, item, c.oneHandedTwoHander)
    local prof = {
        -- (The survivor with this weapon, its strikes timed by: a weapon not in the hands is played with its own.)
        character = c,
        swing = tm.swing, hitAt = tm.hitAt, hitEarly = tm.hitEarly, floorSwing = tm.floorSwing,
        floorHitAt = tm.floorHitAt, floorHitEarly = tm.floorHitEarly, shove = tm.shove, shoveHitAt = tm.shoveHitAt,
        delay = tm.delay, floorDelay = tm.floorDelay, shoveDelay = tm.shoveDelay,
        name = name or item:getType(), item = item, unarmed = unarmed or nil,
        weaponType = (not unarmed) and Sense.weaponType(item) or nil,
        range = item:getMaxRange(player) * (item:getRangeMod(player) or 1), minRange = unarmed and 0 or item:getMinRange(),
        baseSpeed = speed, twoHanded = item:isTwoHandWeapon(), axe = item:isOfWeaponCategory(WeaponCategory.AXE),
        -- Its blow's damage: what the engine's formula does on average (Rules.damage, with the
        -- running game's combat configuration) at the doom reach's edge (damageAt), where a
        -- planned blow lands, with what the survivor brings to it read live (Sense.blowMods: the
        -- weapon's and Strength's multipliers, the pain in its arms, its traits, its moodles, a
        -- two-hander in one hand). A blow landing nearer does less (Rules.rangeDel over its
        -- MaxRange, maxRange); one on a zombie on the floor the more of floorBonus and its own
        -- critical multiplier times.
        level = level, maxRange = item:getMaxRange(player), critMultiplier = item:getCriticalDamageMultiplier(),
        length = (not unarmed) and Sense.weaponLength(item) or nil,
        stomp = unarmed and Rules.stomp({ strength = c.strength, stompPower = Sense.stompPower(player), tired = c.tired },
            damageRules) or nil,
        damageAt = item:getMaxRange(player) * (item:getRangeMod(player) or 1) - Rules.doom.rangeMargin,
        damage = unarmed and 0 or Rules.damage(minDamage, maxDamage, level, damageRules, mods)
            * Rules.rangeDel(item:getMaxRange(player) * (item:getRangeMod(player) or 1) - Rules.doom.rangeMargin, item:getMaxRange(player)),
        -- How many zombies a swing and a shove hit: several only where the sandbox lets blows do that.
        hits = Sense.lore().multiHit and item:getMaxHitCount() or 1,
        shoveHits = Sense.lore().multiHit and (unarmed and Rules.unarmedShoveHits or Rules.shoveHits) or 1,
        endurance = endurance, hitEndurance = hitEndurance,
        -- A blow hits zombies within this dot of where the survivor looks (MinAngle: 0.72 is
        -- about 44 degrees; a zombie on the floor within 0.72 / 1.5, Rules.engine.proneCone).
        angle = item:getMinAngle(), maxAngle = item:getMaxAngle(), knockdown = item:getKnockdownMod(), pushBack = item:getPushBackMod(),
        condition = item:getCondition(), conditionMax = item:getConditionMax(),
    }
    if armShare and not unarmed then
        prof.wear = Sense.weaponWear(player, item)
        prof.armMaxDamage = maxDamage
        prof.critical = not item:hasTag(ItemTag.NO_CRITICALS) and item:getCriticalChance() or nil
        prof.alwaysKnockdown = item:isAlwaysKnockdown()
        prof.exhausted = item:isCantAttackWithLowestEndurance()
        if item:hasSharpness() then
            prof.edge = { sharpness = item:getSharpness(), step = item:getSharpnessIncrement(),
                minimum = minDamage, maximum = maxDamage, mods = mods, rules = damageRules }
        end
        prof.rearKill = prof.weaponType == "knife" and not item:hasTag(ItemTag.NO_CRITICALS) and not item:hasTag(ItemTag.FAKE_SPEAR)
    end
    return prof
end

-- Bare hands, from the game's own BareHands weapon.
function Sense.unarmed(player)
    if not Sense.bareHands then Sense.bareHands = instanceItem("Base.BareHands") end
    if Sense.bareHands then return profileOf(player, Sense.bareHands, "hands", true) end
    local hands = Rules.facts.bareHands
    return { name = "hands", unarmed = true, range = hands.range, minRange = 0, damage = 0, hits = 1, endurance = 0.006, angle = hands.angle }
end

-- Whether `item` is a melee weapon that can strike (not ranged, broken or harmless).
function Sense.usable(item)
    return item ~= nil and instanceof(item, "HandWeapon") and not item:isRanged() and not item:isBroken()
        and item:getCondition() > 0 and item:getMaxDamage() > 0
end

-- `both` as Sense.character's, for a weapon not yet in the hands.
function Sense.weaponProfile(player, item, both, armShare)
    if not Sense.usable(item) then return Sense.unarmed(player) end
    return profileOf(player, item, nil, nil, both, armShare)
end

-- Every usable melee weapon the survivor carries (hands, main inventory, worn bags).
-- Where the survivor's melee weapons are, by how near to hand: in its hands, attached (the hotbar's, its belt's and
-- back's), loose in its main inventory, in a bag it wears or holds, in a bag within one (at any depth), and within reach
-- about it (what the game's own loot window shows: the floor and the containers by it, and the bags in those). Each
-- { item, source (a rank: Sense.SOURCES) }; only usable ones (Sense.usable).
Sense.SOURCES = { hands = 1, attached = 2, inventory = 3, worn = 4, nested = 5, nearby = 6 }
-- Which weapons the survivor has and where (Sense.weaponSources: each one's item and how near to hand), not how worn nor
-- what lies about on the ground: a weapon search holds while this holds. (Sense.armRevision counts every container and
-- object change in the world, a zombie's death among them, which dropped every search under way in a fight; the ground's
-- weapons come and go from reach as the survivor walks past bodies and containers, which dropped every search in the calm
-- between fights. One chosen from the ground that is gone by then fails the draw's own check: Fight.arm.)
function Sense.weaponSet(player)
    local keys = {}
    for _, w in ipairs(Sense.weaponSources(player)) do
        if w.source ~= Sense.SOURCES.nearby then keys[#keys + 1] = tostring(w.item:getID()) .. "@" .. tostring(w.source) end
    end
    Order.sort(keys, function(a, b) return a < b end)
    return table.concat(keys, ",")
end

function Sense.weaponSources(player, pause)
    local out, seen = {}, {}
    local R = Sense.SOURCES
    local hotbar = getPlayerHotbar and getPlayerHotbar(player:getPlayerNum()) or nil
    local function add(item, source)
        if pause then pause() end
        if item and not seen[item] and Sense.usable(item) then
            seen[item] = true
            out[#out + 1] = { item = item, source = source }
        end
    end
    -- A container's items, and those of the bags in it, deeper ones as nested.
    local function within(container, source, depth)
        local items = container:getItems()
        for i = 0, items:size() - 1 do
            if i >= items:size() then break end
            local item = items:get(i)
            add(item, source)
            if instanceof(item, "InventoryContainer") and depth < 8 then within(item:getInventory(), math.max(source, R.nested), depth + 1) end
        end
    end
    add(player:getPrimaryHandItem(), R.hands)
    add(player:getSecondaryHandItem(), R.hands)
    local items = player:getInventory():getItems()
    for i = 0, items:size() - 1 do
        if pause then pause() end
        if i >= items:size() then break end
        local item = items:get(i)
        if player:isAttachedItem(item) or (hotbar and hotbar:isInHotbar(item)) then add(item, R.attached) end
    end
    for i = 0, items:size() - 1 do
        if i >= items:size() then break end
        local item = items:get(i)
        add(item, R.inventory)
        if instanceof(item, "InventoryContainer") then
            local worn = player:isEquippedClothing(item) or player:isEquipped(item)
            within(item:getInventory(), worn and R.worn or R.nested, 1)
        end
    end
    local loot = getPlayerLoot and getPlayerLoot(player:getPlayerNum()) or nil
    for _, button in ipairs(loot and loot.backpacks or {}) do
        if pause then pause() end
        if button.inventory and button.inventory ~= player:getInventory() then within(button.inventory, R.nearby, 1) end
    end
    return out
end

-- How the survivor's legs are, as the game drives its movement with it: WalkInjury (getFootInjurySpeedModifier over
-- the groin and legs: scratches, cuts, burns, deep wounds, glass, fractures, splints, bandages; negative for the left
-- leg) and WalkSpeed (what calculateWalkSpeed leaves of the gait), the animation variables its walk, jog and sprint
-- blend by (Model.limpShare). In multiplayer the client has them from the server.
function Sense.walkInjury(player)
    local ok, injury = pcall(function() return player:getVariableFloat("WalkInjury", 0) end)
    local okS, speed = pcall(function() return player:getVariableFloat("WalkSpeed", 1) end)
    return ok and injury or 0, okS and speed or nil
end

-- InventoryItem.damageCheck rolls once per ordinary weapon contact. Handle and head
-- roll separately. Dulling rolls use half the inputs and double the denominator.
function Sense.weaponWear(player, item)
    local maintenance = item:getMaintenanceMod(false, player)
    local base = item:getConditionLowerChance()
    local wear = { { points = item:getCondition(), chance = 1 / math.max(1, base + maintenance) } }
    local edgePart = wear[1]
    if item:hasHeadCondition() then
        edgePart = { points = item:getHeadCondition(), chance = 1 / math.max(1, item:getHeadConditionLowerChance() + maintenance) }
        wear[2] = edgePart
    end
    if item:hasSharpness() then
        local step = item:getSharpnessIncrement()
        edgePart.edge = step > 0 and math.ceil(item:getSharpness() / step) or math.huge
        edgePart.edgeChance = 1 / math.max(1, 2 * math.floor(base / 2 + math.floor(maintenance / 2)))
    end
    return wear
end

-- The search yields between candidates. A blow or a repair while it was running
-- can change the value of a weapon even when the item and its container are the same.
function Sense.armWeaponCurrent(player, prof)
    local item = prof.item
    if not prof.wear or not Sense.usable(item) or item:getMaxDamage() ~= prof.armMaxDamage then return false end
    local live = Sense.weaponWear(player, item)
    if #live ~= #prof.wear then return false end
    for i, part in ipairs(live) do
        local was = prof.wear[i]
        if part.points ~= was.points or part.chance ~= was.chance or part.edge ~= was.edge
            or part.edgeChance ~= was.edgeChance then return false end
    end
    return true
end

-- The local connection's round trip, as displayed by the multiplayer HUD.
function Sense.armPing()
    if not isClient() then return nil end
    local ok, status = pcall(getMPStatus)
    local ping = ok and status and tonumber(status.lastPing)
    return ping and ping >= 0 and ping / 1000 or nil
end

function Sense.armChasing(player, fallback)
    local ok, count = pcall(function() return player:getStats():getNumChasingZombies() end)
    return ok and type(count) == "number" and count or fallback
end

function Sense.armRear(player, z, reach, sightKnown)
    if not z or z.fence or not z.id:isStanding() or z.id:getTarget() ~= nil or not player:isBehind(z.id) then return false end
    if not reach then return true end
    local x, y, floor = player:getX(), player:getY(), math.floor(player:getZ())
    local zx, zy = z.id:getX(), z.id:getY()
    if math.floor(z.id:getZ()) ~= floor or (x - zx)^2 + (y - zy)^2 >= reach^2 then return false end
    if sightKnown then return true end
    local sight = Sense.sight(floor, true)
    return not sight or sight(x, y, zx, zy)
end

-- In a car (nil outside one): its seat, whether the survivor drives it and it is moving or its engine running, and what
-- holds between the seat and what is outside, as the engine has it (AttackVehicleState.isPassengerExposed): a zombie can
-- get at the survivor only standing in its seat's area, through its seat's door when that is open or gone, or through
-- the door's window when that is open, broken or gone (`exposed`); a shut window there is thumped until its health
-- (`health`) is gone; a seat with no door, or a door with no window, holds for good. Where getting out leaves it: a
-- seat's outside place (as ISVehicleMenu finds it), for its own seat and the free ones it could change to (`exits`).
function Sense.vehicle(player)
    local car = player:getVehicle()
    if not car then return nil end
    local seat = car:getSeat(player)
    local out = { obj = car, seat = seat, driver = car:isDriver(player), stopped = car:isStopped(),
        engine = car:isEngineRunning(), area = car:getPassengerArea(seat), blocked = car:isExitBlocked(player, seat),
        lore = Sense.lore() }
    local door = car:getPassengerDoor(seat)
    if door and door:getDoor() then
        if not door:getInventoryItem() or door:getDoor():isOpen() then
            out.exposed = true
        else
            out.locked = door:getDoor():isLocked()
            local window = door:findWindow()
            if window then
                if window:isHittable() then out.health = window:getHealth() else out.exposed = true end
            end
        end
    end
    out.door = door
    -- Each way out (`exits`): its own seat's, and any free seat's it can change to first (ISSwitchVehicleSeat), where
    -- that seat's way out is not blocked; each from where the game puts one that gets out there.
    out.exits = {}
    for to = 0, car:getMaxPassengers() - 1 do
        local free = to == seat or (car:canSwitchSeat(seat, to) and not car:isSeatOccupied(to))
        local outside = free and not car:isExitBlocked(player, to) and car:getPassengerPosition(to, "outside")
        if outside then
            -- (Where the engine puts one that gets out there, BaseVehicle.setCharacterPosition: its area's place to stand
            -- where the position names an area, else the position itself.)
            local areaId = outside:getArea()
            local area = areaId and car:getScript():getAreaById(areaId)
            local x, y
            if area then
                local at = car:areaPositionWorld4PlayerInteract(area)
                x, y = at:getX(), at:getY()
            else
                local at = car:getWorldPos(outside:getOffset(), Vector3f.new())
                x, y = at:x(), at:y()
            end
            out.exits[#out.exits + 1] = { seat = to, x = x, y = y, switch = to ~= seat }
        end
    end
    if out.exits[1] then out.exitX, out.exitY = out.exits[1].x, out.exits[1].y end
    return out
end

function Sense.resting(player)
    return player:isSitting() or player:isResting()
end

-- What the player is doing, detected generically: any timed action that is not movement is
-- "busy", any seat is "sitting"; no mod or action names are involved.
function Sense.activity(player, ctl, t)
    -- In a car: driving it while it moves, and at its controls with the engine running (about to drive off, which beats
    -- anything ZedWatch could do from the seat); else seated in it, as on a chair.
    local car = player:getVehicle()
    if car and not car:isStopped() then return "driving" end
    if player:isAsleep() then return "asleep" end
    if car then
        if (t - (ctl.lastInputT or t)) >= (ctl.opts.afkSeconds or 60) then return "afk" end
        if car:isDriver(player) and car:isEngineRunning() then return "driving" end
        return "seated"
    end
    if player:isAiming() or (t - (ctl.lastAttackT or -1e9)) < 3 then return "fighting" end
    if player:pressedMovement(false) then return "moving" end
    if (t - (ctl.lastInputT or t)) >= (ctl.opts.afkSeconds or 60) then return "afk" end
    if Sense.resting(player) then return "sitting" end
    local queue = ISTimedActionQueue.getTimedActionQueue(player)
    local current = queue and queue.queue and queue.queue[1]
    if current and not current.zedwatch and current.Type ~= "ISWalkToTimedAction"
        and current.Type ~= "ISPathFindAction" then
        return "busy"
    end
    if player:isPlayerMoving() then return "moving" end
    return "idle"
end

-- Engine states in which a zombie is free to come for the survivor: idle, turning, walking or
-- finding its way. In any other (reeling, on the floor, getting up, lunging, biting, climbing,
-- thumping its way through something, eating) it is kept from it, or coming.
local FREE_TO_COME = { "Idle", "Turn", "Walk", "PathFind" }
local function freeToCome(state)
    for _, part in ipairs(FREE_TO_COME) do
        if state:find(part, 1, true) then return true end
    end
    return false
end

-- Where the survivor looks this frame, a unit vector: its animated body and twist
-- (getLookAngleRadians), which turn after the facing. A bite from the front of it does
-- nothing while we swing or shove (Rules.engine.guardDot), and a blow lands only in its cone
-- around it (Rules.engine.proneCone).
function Sense.look(player)
    local look = player:getLookAngleRadians()
    return math.cos(look), math.sin(look)
end

-- How a zombie on the floor lies: its pose (GameFacts.poses) and where its head is toward. On its
-- back its head is behind its facing; on its front, or crawling, ahead of it.
function Sense.lying(z, crawling)
    local fx, fy = z:getForwardDirectionX(), z:getForwardDirectionY()
    local l = math.sqrt(fx * fx + fy * fy)
    if l < 1e-6 then return nil end
    if crawling then return "crawl", fx / l, fy / l end
    if z:isFallOnFront() then return "front", fx / l, fy / l end
    return "back", -fx / l, -fy / l
end

-- The sandbox's rules for zombies' health and armour and for blows that hit several (SandboxVars, which
-- the game keeps in step with the server's), or the game's defaults where it does not say.
function Sense.lore()
    local lore = SandboxVars and SandboxVars.ZombieLore or {}
    return { toughness = tonumber(lore.Toughness) or Rules.TOUGHNESS_NORMAL, armour = tonumber(lore.ZombiesArmorFactor) or 1,
        armourMost = tonumber(lore.ZombiesMaxDefense) or 100, multiHit = SandboxVars ~= nil and SandboxVars.MultiHitZombies == true,
        -- (With it, no climb over a tall fence fails or is a struggle: Climb.wall.)
        easyClimbing = SandboxVars ~= nil and SandboxVars.EasyClimbing == true,
        -- (A zombie's strength and its cognition, by the sandbox's numbers: Rules.doorHolds.)
        strength = tonumber(lore.Strength), cognition = tonumber(lore.Cognition),
        -- (Zombies' speed by the sandbox: 1 sprinters, 2 fast shamblers, 3 shamblers, the engine's speed types as Model's
        -- classes are, 4 random.)
        speed = tonumber(lore.Speed),
        -- (How long they remember the survivor out of sight: Rules.forget.)
        memory = tonumber(lore.Memory),
        -- (Whether a climber near the survivor may lunge as it comes over a fence or through a window: the engine's
        -- IsoZombie.shouldDoFenceLunge asks it first. On in every preset.)
        fenceLunge = lore.ZombiesFenceLunge ~= false,
        -- (How keenly they see: 1 eagle eyes, 2 normal, 3 poor, 4 any of those at random, 5 normal or poor: Rules.visionRadius.)
        sight = tonumber(lore.Sight) }
end

-- What a shut door or window has left to take before it gives: its own health and, ahead of it, its barricades' on
-- either side (the thumps go to a barricade first: getThumpableFor).
function Sense.entryHealth(door)
    local health = math.max(0, door:getHealth())
    for _, b in ipairs({ door:getBarricadeOnSameSquare(), door:getBarricadeOnOppositeSquare() }) do
        if b then health = health + math.max(0, b:getHealth()) end
    end
    return health
end

-- The room the survivor is shut in, if it is: the squares of its floor a zombie could walk to it from without breaking
-- anything (no wall, shut door or shut window between; an open door or window, a broken pane or a low fence is no bar
-- to one), `inside(x, y)` saying whether a point is in it, with the shut doors and windows round it that a zombie can
-- stand at the far side of (`entries`: { kind, obj, x, y (the square inside), outX, outY, health (Sense.entryHealth),
-- locked }) and the sandbox's lore. Not shut in (nil) outside a building, or where those squares take in a stair (a way
-- to another floor) or lie over one, or one is outside the building or Sense.SHUT_REACH
-- tiles off. Looked at again each Sense.SHUT_EVERY s, or once the survivor is on another square.
Sense.SHUT_REACH = 12   -- tiles to each side (as far as the survivor's ways are flooded: Route.RADIUS)
Sense.SHUT_EVERY = 0.5
local sides4
function Sense.shutIn(ctl, player, t)
    local start = player:getCurrentSquare()
    if not start or not start:getBuilding() then return nil end
    local memo = ctl.shutMemo
    if memo and memo.sq == start and t - memo.t < Sense.SHUT_EVERY then return memo.shut end
    sides4 = sides4 or { IsoDirections.N, IsoDirections.S, IsoDirections.E, IsoDirections.W }
    local x0, y0 = start:getX(), start:getY()
    local squares, queue, head, entries, met = { [x0 .. "," .. y0] = true }, { start }, 1, {}, {}
    local shut = { squares = squares, entries = entries, lore = Sense.lore() }
    while shut and queue[head] do
        local sq = queue[head]
        head = head + 1
        local x, y = sq:getX(), sq:getY()
        if sq:HasStairs() or not sq:getBuilding() or math.abs(x - x0) >= Sense.SHUT_REACH or math.abs(y - y0) >= Sense.SHUT_REACH then
            shut = nil
            break
        end
        for _, side in ipairs(sides4) do
            local o = sq:getAdjacentSquare(side)
            local key = o and (o:getX() .. "," .. o:getY())
            -- (A stair up to this floor comes up through the squares above it: runs p38 and p39, a room upstairs taken
            -- for shut in with its stair in it.)
            local under = o and not squares[key] and getCell():getGridSquare(o:getX(), o:getY(), o:getZ() - 1)
            if under and under:HasStairs() then
                shut = nil
                break
            end
            if o and not squares[key] then
                local door = sq:getDoorTo(o)
                local window = not door and sq:getWindowTo(o) or nil
                local bar = door or window
                local barred = window and window:isBarricaded()
                local open = (door and door:IsOpen()) or (window and not barred and (window:IsOpen() or window:isSmashed()))
                if bar and not open then
                    if not met[bar] and Sense.open(o) then
                        met[bar] = true
                        entries[#entries + 1] = { kind = door and "door" or "window", obj = bar, x = x + 0.5, y = y + 0.5,
                            outX = o:getX() + 0.5, outY = o:getY() + 0.5, health = Sense.entryHealth(bar),
                            locked = (door and (door:isLocked() or door:isLockedByKey())) or (window and window:isLocked()) or false }
                    end
                elseif (bar or not sq:isBlockedTo(o) or sq:getHoppableTo(o)) and Sense.open(o) then
                    squares[key] = true
                    queue[#queue + 1] = o
                end
            end
        end
    end
    if shut then
        function shut.inside(x, y) return squares[math.floor(x) .. "," .. math.floor(y)] == true end
    end
    ctl.shutMemo = { sq = start, t = t, shut = shut }
    return shut
end

-- The building's boundary at this floor, including the open doors that still need securing.
-- (`missing`: squares this client has not loaded; `openings`: ways in with nothing to shut. Either leaves it open.)
function Sense.buildingShelter(me, entries, missing, openings)
    local leaky = (missing or 0) > 0 or (openings or 0) > 0
    local refuge = {entries = {}, lore = Sense.lore(), open = leaky, leaky = leaky}
    local squares = {}
    function refuge.inside(x, y)
        local key = math.floor(x) .. "," .. math.floor(y)
        if squares[key] == nil then
            local sq = squareAt(x, y, me.z)
            squares[key] = sq ~= nil and sq:getBuilding() == me.building
        end
        return squares[key]
    end
    for _, e in ipairs(entries) do
        if e.building == me.building and (e.kind == "window" or e.kind == "door") then
            local o, open = e.obj, false
            if e.kind == "window" then
                open = not (o:getBarricadeOnSameSquare() or o:getBarricadeOnOppositeSquare()) and
                    (o:IsOpen() or o:isSmashed() or o:isGlassRemoved())
            elseif o:isOpen() then
                refuge.open = true
            end
            refuge.entries[#refuge.entries + 1] = {kind = e.kind, x = e.x, y = e.y, outX = e.outX, outY = e.outY,
                health = Sense.entryHealth(o), locked = o:isLocked() or (e.kind == "door" and o:isLockedByKey()), open = open}
        end
    end
    return refuge
end

-- The share of a blow that zombie z's clothes let through to its body (the parts a standing blow
-- picks from, and a floor blow on the body: hands to neck), its head (head and neck) and its legs
-- (groin to feet), on average over the parts (IsoGameCharacter.getBodyPartClothingDefense, as the
-- engine adds it up: Rules.letsThrough). Clothes hardly change, so it is read once in a while.
Sense.NEAR_ARMOUR, Sense.ARMOUR_EVERY = 8, 6
local PARTS = { body = { 0, 9 }, head = { 8, 9 }, legs = { 10, 16 } }
function Sense.armour(ctl, z, t)
    -- Zombies come and go: what was read of them is let go now and then.
    if not ctl.armour or t - ctl.armourT > 60 then ctl.armour, ctl.armourT = {}, t end
    local a = ctl.armour[z]
    if a and t - a.t < Sense.ARMOUR_EVERY then return a end
    a = { t = t }
    local lore = Sense.lore()
    for name, range in pairs(PARTS) do
        local sum, n = 0, 0
        for i = range[1], range[2] do
            local scratch = answer("armour", 0, function() return z:getBodyPartClothingDefense(i, false, false) end)
            local bite = answer("armour", 0, function() return z:getBodyPartClothingDefense(i, true, false) end)
            sum, n = sum + Rules.letsThrough(scratch, bite, lore.armour, lore.armourMost), n + 1
        end
        a[name] = sum / n
    end
    ctl.armour[z] = a
    return a
end

-- What zombie z is doing and since when (Threat.watched), as seen at time t: reels, bites, falls and
-- getting up run on the engine's clocks from when they start.
local function watched(ctl, z, t)
    local state = z:getCurrentStateName() or ""
    local down = isDown(z)
    local reeling = Sense.reeling(state)
    -- (One getting up is one thing it does, though it counts as down only for the first of it. One climbing
    -- comes up to the top first, then goes by its clips from coming over it on: Rules.climbing.)
    local climb = Sense.climb(z, state)
    local key = state
    if climb then key = climb.started and state .. "|over" or state
    elseif down and not state:find("GetUp", 1, true) then key = state .. "|down" end
    local w = Threat.watched(ctl.watched[z], key, reeling, z:getHitTime(), t)
    ctl.watched[z] = w
    return w, state, down, reeling
end

-- Every frame, the zombies near: what each is doing is then timed to the frame, not to the snapshot.
Sense.WATCH_NEAR = 8
function Sense.watch(ctl, t)
    if not ctl.snap then return end
    ctl.watched = ctl.watched or {}
    for _, e in ipairs(ctl.snap.nearby) do
        if not e.id:isDead() then watched(ctl, e.id, t) end
    end
end

-- The survivor's own velocity (tiles/s), over the last tenth of a second of frames: nil until there is one.
Sense.MOTION_OVER = 0.1
function Sense.motion(ctl, player, t)
    local m = ctl.motion
    local x, y = player:getX(), player:getY()
    if not m or t - m.t > 1 then m = { x = x, y = y, t = t }; ctl.motion = m
    elseif t - m.t >= Sense.MOTION_OVER then
        m.vx, m.vy = (x - m.x) / (t - m.t), (y - m.y) / (t - m.t)
        m.x, m.y, m.t = x, y, t
    end
    return m.vx, m.vy
end

-- A blow or a shove of ours landed on zombie z at time t (Threat.watched).
function Sense.struck(ctl, z, t)
    local w = ctl.watched and ctl.watched[z]
    if w then w.struck = t end
end

-- Snapshot: player state plus every relevant zombie with velocity from the previous sample.
-- The survivor's health and how many wounds it has (scratched, bitten and bleeding parts): what a hit shows in, in
-- multiplayer too, where the damage events are not raised on the client.
function Sense.body(player)
    local body = player:getBodyDamage()
    return body:getOverallBodyHealth(), body:getNumPartsScratched() + body:getNumPartsBitten() + body:getNumPartsBleeding()
end

-- What a zombie's target is, in words for the decision log: a player by name, another zombie, an animal, or something.
function Sense.who(target)
    -- (An animal first: the game's animals are players to instanceof.)
    if instanceof(target, "IsoAnimal") then return "an animal" end
    if instanceof(target, "IsoZombie") then return "a zombie" end
    if instanceof(target, "IsoPlayer") then
        local ok, name = pcall(function() return target:getUsername() end)
        return "player " .. tostring(ok and name or "?")
    end
    return "something else"
end

-- Path goals can survive cancellation and the end of a walk. Only read them while the
-- zombie is following the path. A remote walk may supply a location without a character.
function Sense.pursuit(z, player, me, entry)
    local target = z:getTarget()
    entry.targetsMe = target == player
    entry.sees = entry.targetsMe and z:isTargetVisible()
    entry.remote = z:isRemoteZombie()
    entry.otherTarget = target ~= nil and target ~= player
    if entry.otherTarget then entry.biting, entry.outcome = false, nil end
    -- (Whose target it has, for the decision log: another player by name, or what else it is after.)
    if entry.otherTarget then entry.targetWho = Sense.who(target) end
    local state = entry.state
    if not (state:find("WalkToward", 1, true) or state:find("PathFind", 1, true)) then return end
    local path = z:getPathFindBehavior2()
    if not path:isMovingUsingPathFind() then return end
    local who = path:getTargetChar()
    entry.pathToMe = who == player
    if not target and who and who ~= player then entry.otherTarget, entry.targetWho = true, Sense.who(who) end
    local here = math.floor(path:getTargetZ()) == me.z and math.floor(path:getTargetX()) == math.floor(me.x)
        and math.floor(path:getTargetY()) == math.floor(me.y)
    local sound = path:isGoalSound()
    -- On its way to a noise a player made (IsoZombie.isMovingToPlayerSound: the sound's source was a player). Its goal is
    -- the sound's square scattered by up to a 2.5th of how far off it heard it (RespondToSound), so where it walks is no
    -- test of whose sound it was. Where this client runs it, the engine says; a remote one's states are the network's,
    -- and one going to the survivor's own square is going to it.
    local fromPlayer = z:isMovingToPlayerSound()
    entry.hears = sound and (fromPlayer or here)
    -- (For the decision log: whether the engine says a player made it, or only that it leads to the survivor's square.)
    entry.noiseFromPlayer = sound and fromPlayer or false
    -- (A sound no player made, where this client knows: an alarm, a car. Where it runs elsewhere, whose it was is unknown.)
    entry.soundElsewhere = sound and not entry.hears and not entry.remote
    -- (Where it is going: a sound elsewhere draws it along a way the survivor's may cross.)
    if entry.soundElsewhere then entry.goalX, entry.goalY = path:getTargetX(), path:getTargetY() end
    entry.pathToMe = entry.pathToMe or (here and not who and path:isGoalLocation())
    if here and entry.z ~= me.z and (entry.pathToMe or entry.hears) and z:hasPath() then
        entry.pathLength = path:getPathLength()
    end
end

function Sense.sprintStatus(player, stats)
    return (stats or player:getStats()):get(CharacterStat.ENDURANCE), player:canSprint() and player:isAllowSprint()
end

function Sense.snapshot(player, ctl)
    local t = now()
    local stats = player:getStats()
    local endurance, canSprint = Sense.sprintStatus(player, stats)
    local lx, ly = Sense.look(player)
    local me = {
        x = player:getX(), y = player:getY(), z = math.floor(player:getZ()),
        endurance = endurance,
        weight = player:getInventoryWeight(), maxWeight = player:getMaxWeight(),
        canSprint = canSprint,
        canRun = player:isAllowRun(),
        sneaking = player:isSneaking(),
        down = Sense.playerDown(player),
        climbing = player:isClimbing(),
        -- Floor attacks (stomps, weapon blows on a downed zombie) only happen with the
        -- player's "auto prone attack" option; a client mod cannot press the manual key.
        canStomp = getCore():isOptionAutoProneAtk(),
        -- How near a standing zombie keeps a press from being aimed at the floor (the player's option).
        proneIgnore = getCore():getIgnoreProneZombieRange(),
        heavyLoad = player:getMoodles():getMoodleLevel(MoodleType.HEAVY_LOAD),
        panic = player:getMoodles():getMoodleLevel(MoodleType.PANIC),
        strength = player:getPerkLevel(Perks.Strength),
        sitting = player:isSitting(),
        resting = player:isResting(),
        indoors = player:getCurrentBuilding() ~= nil,
        -- Facing, and where the survivor looks (Sense.look).
        fx = player:getForwardDirectionX(), fy = player:getForwardDirectionY(),
        lx = lx, ly = ly,
        building = player:getCurrentBuilding(),
    }
    local time = getGameTime()
    local elapsed = time:getRealworldSecondsSinceLastUpdate()
    local multiplayer = isClient()
    local updates = multiplayer and getServerFPS() or getAverageFPS()
    me.exertion = {
        pacing = player:getPacingMod(), recovery = player:getRecoveryMod(), heat = player:getHyperthermiaMod(),
        fatigue = stats:get(CharacterStat.FATIGUE), regen = getSandboxOptions():getEnduranceRegenMultiplier(),
        overweight = player:hasTrait(CharacterTrait.OVERWEIGHT), athletic = player:hasTrait(CharacterTrait.ATHLETIC),
        asthmatic = player:hasTrait(CharacterTrait.ASTHMATIC), dragging = player:isDraggingCorpse(),
        unlimited = player:isUnlimitedEndurance(),
        ticks = not multiplayer and elapsed > 0 and time:getMultiplier() / elapsed or nil,
        updates = updates and updates > 0 and updates or nil,
        runBase = ZomboidGlobals.RunningEnduranceReduce, sprintBase = ZomboidGlobals.SprintingEnduranceReduce,
        recoverBase = ZomboidGlobals.ImobileEnduranceIncrease,
    }
    -- How far the zombies find the survivor again once they have spotted it (Rules.visionRadius): by the light on its
    -- square for this player and the weather, at the keenest sight the sandbox lets one have and at the usual; and how
    -- long they remember it out of that (Rules.forget). Beyond the one for the whole of the other, they have lost it.
    do
        local sq = player:getCurrentSquare()
        local light = sq and sq:getLightLevel(player:getPlayerNum()) or 1
        local climate = getClimateManager()
        local rain, fog = climate and climate:getRainIntensity() or 0, climate and climate:getFogIntensity() or 0
        local lore = Sense.lore()
        local keenest, sight = Rules.sightClasses(lore.sight)
        me.seeRadius = { doom = Rules.visionRadius(light, rain, fog, keenest),
            normal = Rules.visionRadius(light, rain, fog, sight) }
        me.forget = Rules.forget(lore)
        -- (The room it is in, for how its sounds carry: Rules.hears; false outdoors.)
        me.room = sq ~= nil and sq:getRoom() or false
        -- How loud its steps are (Rules.footstepRadius): the engine's own Lightfoot, Nimble and sneak shares, its traits, its
        -- shoes, and whether it is in a room.
        me.steps = { lightfoot = player:getLightfootMod(), nimble = player:getNimbleMod(), sneakMod = player:getSneakSpotMod(),
            graceful = player:hasTrait(CharacterTrait.GRACEFUL), clumsy = player:hasTrait(CharacterTrait.CLUMSY),
            barefoot = player:getWornItem(ItemBodyLocation.SHOES) == nil, indoors = sq ~= nil and sq:getRoom() ~= nil }
    end
    -- In a car the seat is what holds (Sense.vehicle), not a room.
    me.vehicle = Sense.vehicle(player)
    if not me.vehicle then me.shut = Sense.shutIn(ctl, player, t) end
    local prev = ctl.prevZeds or {}
    local nextPrev = {}
    ctl.watched = ctl.watched or {}
    local seen = {}
    local zeds, nearby = {}, {}
    local sounds = getWorldSoundManager()
    local list = getCell():getZombieList()
    local cell = getCell()
    local viewer = player:getPlayerNum()
    -- (How fast a zombie burns, read live from one: Rules.burnSeconds.)
    local burn
    for i = 0, list:size() - 1 do
        local z = list:get(i)
        if not burn then burn = z:getFireKillRate() end
        local zx, zy = z:getX(), z:getY()
        local dx, dy = zx - me.x, zy - me.y
        local d = math.sqrt(dx * dx + dy * dy)
        -- Every zombie this client knows of, whether or not the survivor could see it or has ever seen it: on every
        -- floor and however far (Threat decides which matter).
        local online = multiplayer and z:getOnlineID()
        local track = online and online >= 0 and online or z
        if z:isDead() then
            ctl.memory.engagedUntil[track] = nil
        else
            local p = prev[z]
            if not p or p.track ~= track then
                ctl.watched[z] = nil
                if ctl.armour then ctl.armour[z] = nil end
                p = nil
            end
            local zz = math.floor(z:getZ())
            local w, state, down, reeling = watched(ctl, z, t)
            seen[z] = w
            local entry = { id = z, track = track, x = zx, y = zy, z = zz, dist = d, class = Sense.zombieClass(z), down = down,
                crawling = z:isCrawling(), prone = z:isProne() }
            -- On a multiplayer client the lunge state is "LungeNetworkState".
            entry.state = state
            entry.climbing = state:find("Climb", 1, true) ~= nil
            entry.climb = entry.climbing and Sense.climb(z, state) or nil
            if d <= Sense.FENCE_NEAR and zz == me.z and not entry.climbing and not entry.crawling and not down then
                entry.fence = Sense.fence(cell, z, zx, zy, me.x, me.y, zz)
                if entry.fence then entry.fence.lunges = Sense.lore().fenceLunge end
            end
            entry.lunging = state:find("Lunge", 1, true) ~= nil
            -- Reeling from a blow, a shove or a bump: it cannot attack for a moment.
            entry.staggered = reeling
            -- Biting: the engine's attack state (bite start, then success or fail).
            entry.biting = state:find("Attack", 1, true) ~= nil and state:find("Vehicle", 1, true) == nil
            entry.outcome = entry.biting and z:getAttackOutcome() or nil
            entry.health = z:getHealth()
            entry.walk = z:getWalkType()
            -- How well it hears (the sandbox's hearing, as the engine has it for this one) and the room it is in: what
            -- the survivor's blows call in (Rules.hears).
            entry.hearing = sounds:getHearingMultiplier(z)
            local zsqRoom = z:getCurrentSquare()
            entry.room = zsqRoom ~= nil and zsqRoom:getRoom() or false
            -- Whether the survivor can see it: its square is one the game draws for this player (light, walls, trees
            -- and the view cone, as the game judges them).
            entry.visible = zsqRoom ~= nil and zsqRoom:isCanSee(viewer) or false
            -- Whether the survivor itself has struck or shoved it (Fight's own count: the engine's counts every blow,
            -- whoever landed it).
            entry.struckByMe = ctl.fight ~= nil and ctl.fight.struck ~= nil and (ctl.fight.struck[z] or 0) > 0
            entry.look = z:getLookAngleRadians()
            -- The blows it has taken (the engine counts them: Rules.hitWeight), how it lies, if it is on
            -- the floor, and what its clothes let through.
            entry.hits = z:getHitTime()
            if entry.down or entry.crawling then
                entry.pose, entry.hx, entry.hy = Sense.lying(z, entry.crawling)
            end
            if d <= Sense.NEAR_ARMOUR then
                local a = Sense.armour(ctl, z, t)
                entry.takes, entry.takesHead, entry.takesLegs = a.body, a.head, a.legs
            end
            -- How long it has watched its target: a bite needs half a second of it.
            entry.seen = z:getTargetSeenTime()
            do
                local zsq = z:getCurrentSquare()
                local building = zsq and zsq:getBuilding()
                entry.indoors = building ~= nil
                if me.building then entry.inside = building == me.building end
            end
            -- Outside the room the survivor is shut in: on another floor, or on its own beyond the room's doors.
            if me.shut then entry.shutOut = zz ~= me.z or not me.shut.inside(zx, zy) end
            local window = p and p.window or { x = zx, y = zy, t = t }
            -- How far it has come nearer by its own moving since gainT, when it last came a
            -- body's width (so jitter in where it is reported does not count as coming).
            local gain, gainT = 0, t
            if p and t > p.t then
                local dt = t - p.t
                entry.vx, entry.vy = (zx - p.x) / dt, (zy - p.y) / dt
                if d > 0.01 then entry.approach = -(entry.vx * dx + entry.vy * dy) / d end
                gain, gainT = math.max(0, p.gain + (entry.approach or 0) * dt), p.gainT
                if gain > Rules.engine.bodyGap or entry.down or not freeToCome(state) then gain, gainT = 0, t end
            end
            local trackNow = { track = track, x = zx, y = zy, t = t, window = window, gain = gain, gainT = gainT }
            nextPrev[z] = trackNow
            -- How long it has been free to come and come no nearer (Combat.standsOff).
            entry.stalledFor = t - gainT
            -- Seconds in the current engine state (a bite lands 0.51 s after it starts; a
            -- stagger or hit reaction lasts a known time, from the last blow).
            entry.stateFor = t - w.since
            Sense.pursuit(z, player, me, entry)
            entry.moving = z:isMoving()
            if entry.remote and not entry.down and (entry.moving or entry.lunging) then
                Threat.remoteMotion(entry, me, p, trackNow)
            end
            -- Whether it knows where the survivor is (IsoZombie.isTargetLocationKnown: it saw it within its bonus, or
            -- since its last update), and so what it is doing about the survivor (Threat.activity).
            entry.knows = entry.targetsMe and z:isTargetLocationKnown()
            entry.sameFloor = zz == me.z
            entry.activity = Threat.activity(entry)
            -- Where it last knew the survivor to be (IsoZombie.isTargetLocationKnown), kept while it goes there.
            if entry.knows then
                entry.lastKnownX, entry.lastKnownY = me.x, me.y
            elseif p then
                entry.lastKnownX, entry.lastKnownY = p.lastKnownX, p.lastKnownY
            end
            trackNow.lastKnownX, trackNow.lastKnownY = entry.lastKnownX, entry.lastKnownY
            -- One on the floor: whether anyone stands on it, and, where this client runs it, what its reanimate timer
            -- has left (it gets up when that is out, unless it is stood on then: Rules.pinReach). In the lab's game the
            -- client ran every zombie near it.
            if entry.down and state == "ZombieOnGroundState" then
                entry.pinned = z:isBeingSteppedOn()
                if z:isLocal() then entry.lieLeft = math.max(0, z:getReanimateTimer()) / Rules.engine.thirty end
            end
            -- Learn the real pursuit speed of each class from zombies actively closing in,
            -- measured over at least a second so lunges and position jitter average out.
            local win = nextPrev[z].window
            if t - win.t >= 1.0 then
                if entry.targetsMe and entry.approach and entry.approach > 0.2 and not entry.down then
                    local wx, wy = zx - win.x, zy - win.y
                    ctl.model:observeZombie(entry.class, math.sqrt(wx * wx + wy * wy) / (t - win.t), entry.walk)
                end
                nextPrev[z].window = { x = zx, y = zy, t = t }
            end
            if d <= Sense.WATCH_NEAR and zz == me.z then nearby[#nearby + 1] = entry end
            zeds[#zeds + 1] = entry
        end
    end
    ctl.prevZeds, ctl.watched = nextPrev, seen
    -- (How long a zombie goes on after the survivor out of sight, by the sandbox's lore: Rules.forget.)
    return { t = t, me = me, zeds = zeds, nearby = nearby, forget = me.forget, fireKillRate = burn }
end

-- Building entries near the player: doors and windows between an outside square and a
-- building square. Used as planner points of interest and as targets for securing.
-- The doors and windows between a building's square and an outside one, over the squares x0..x1, y0..y1 of floor pz
-- (only `building`'s, when it is given). `missing` counts the squares this client does not have.
local function entriesIn(player, x0, y0, x1, y1, pz, pause, building, out)
    local seen, missing, openings = {}, 0, 0
    for y = y0, y1 do
        for x = x0, x1 do
            if pause then pause() end
            local sq = getCell():getGridSquare(x, y, pz)
            -- (Above the ground a square may simply be air; one the ground floor lacks is one this client has not loaded.)
            if not sq and (pz == 0 or not getCell():getGridSquare(x, y, 0)) then missing = missing + 1 end
            if sq and sq:getBuilding() and (not building or sq:getBuilding() == building) then
                for _, dir in ipairs({ IsoDirections.N, IsoDirections.S, IsoDirections.E, IsoDirections.W }) do
                    local other = sq:getAdjacentSquare(dir)
                    if other and not other:getBuilding() then
                        local door = sq:getDoorTo(other)
                        local window = not door and sq:getWindowTo(other) or nil
                        local obj = door or window
                        if obj and not seen[obj] then
                            seen[obj] = true
                            local house = SafeHouse.getSafeHouse(sq)
                            out[#out + 1] = {
                                kind = door and "door" or "window", obj = obj,
                                x = sq:getX() + 0.5, y = sq:getY() + 0.5, z = pz,
                                outX = other:getX() + 0.5, outY = other:getY() + 0.5,
                                building = sq:getBuilding(), entry = true,
                                safehouse = house ~= nil and house:playerAllowed(player),
                            }
                        elseif not obj and other:TreatAsSolidFloor() and (not sq:isBlockedTo(other) or sq:getHoppableTo(other)) then
                            -- (A way in with nothing in it to shut: an archway, a gap, a low fence.)
                            openings = openings + 1
                        end
                    end
                end
            end
        end
    end
    return out, missing, openings
end

function Sense.entries(player, radius, pause)
    local px, py, pz = math.floor(player:getX()), math.floor(player:getY()), math.floor(player:getZ())
    local out = entriesIn(player, px - radius, py - radius, px + radius, py + radius, pz, pause, nil, {})
    -- The player's own multiplayer safehouse, when it is within reach, is a destination too.
    local own = SafeHouse.hasSafehouse(player)
    if own then
        local hx, hy = own:getX() + own:getW() / 2, own:getY() + own:getH() / 2
        local dx, dy = hx - player:getX(), hy - player:getY()
        if dx * dx + dy * dy < 60 * 60 and dx * dx + dy * dy > radius * radius then
            out[#out + 1] = { kind = "safehouse", x = math.floor(hx) + 0.5, y = math.floor(hy) + 0.5, z = pz,
                entry = true, safehouse = true }
        end
    end
    return out
end

-- Every entry of `building` on floor z, over the whole of its footprint (IsoBuilding.getDef): a refuge holds as its
-- weakest entry does, wherever in the building that is. Squares this client does not have leave it unknown (`missing`).
function Sense.buildingEntries(player, building, z, pause)
    local def = building:getDef()
    return entriesIn(player, def:getX(), def:getY(), def:getX2() - 1, def:getY2() - 1, z, pause, building, {})
end

-- The survivor's climbing stats for Climb (perks, moodles, traits).
-- The survivor as the engine's formulas see it (Rules.lua): perk levels, moodle levels,
-- traits, and the held weapon's speed facts. Climb, Rules and Brain all read this one table.
-- `both` is for a weapon not in the hands: whether it would be held in both once equipped
-- (Motor.fetchSeconds, the game's own equip action), as its swings are then timed; nil as now.
function Sense.character(player, item, both, armShare)
    local moodles = player:getMoodles()
    local function trait(t) return t ~= nil and player:hasTrait(t) end
    local c = {
        strength = player:getPerkLevel(Perks.Strength), fitness = player:getPerkLevel(Perks.Fitness),
        nimble = player:getPerkLevel(Perks.Nimble), sprinting = player:getPerkLevel(Perks.Sprinting),
        lightfooted = player:getPerkLevel(Perks.Lightfoot), sneak = player:getPerkLevel(Perks.Sneak),
        weaponLevel = player:getWeaponLevel(),
        endurance = moodles:getMoodleLevel(MoodleType.ENDURANCE), drunk = moodles:getMoodleLevel(MoodleType.DRUNK),
        heavy = moodles:getMoodleLevel(MoodleType.HEAVY_LOAD), pain = moodles:getMoodleLevel(MoodleType.PAIN),
        panic = moodles:getMoodleLevel(MoodleType.PANIC), stress = moodles:getMoodleLevel(MoodleType.STRESS),
        tired = moodles:getMoodleLevel(MoodleType.TIRED),
        obese = trait(CharacterTrait.OBESE), overweight = trait(CharacterTrait.OVERWEIGHT),
        underweight = trait(CharacterTrait.UNDERWEIGHT), veryUnderweight = trait(CharacterTrait.VERY_UNDERWEIGHT),
        clumsy = trait(CharacterTrait.CLUMSY), graceful = trait(CharacterTrait.GRACEFUL),
        allThumbs = trait(CharacterTrait.ALL_THUMBS), dextrous = trait(CharacterTrait.DEXTROUS),
        burglar = trait(CharacterTrait.BURGLAR), gymnast = trait(CharacterTrait.GYMNAST),
        thickSkinned = trait(CharacterTrait.THICK_SKINNED), thinSkinned = trait(CharacterTrait.THIN_SKINNED),
        axeman = trait(CharacterTrait.AXEMAN), chopSpeed = player:getChopTreeSpeed(),
        bellyPain = answer("bellyPain", 0, function() return player:getBodyDamage():getBodyPart(BodyPartType.Torso_Lower):getAdditionalPain(true) end),
    }
    if item and instanceof(item, "HandWeapon") then
        c.baseSpeed = item:getBaseSpeed()
        -- The engine's own test (calculateCombatSpeed): an axe swings at the chop speed.
        c.axe = item:isOfWeaponCategory(WeaponCategory.AXE)
        c.twoHanded = item:isTwoHandWeapon()
        local held = item == player:getPrimaryHandItem()
        if both == nil or (held and not armShare) then
            c.oneHandedTwoHander = c.twoHanded and player:getSecondaryHandItem() ~= item
        else c.oneHandedTwoHander = c.twoHanded and not both end
        c.weaponType = Sense.weaponType(item)
        c.weaponLevel = player:getWeaponLevel(item)
        if armShare then c.privateShare = armShare
        elseif held then c.engineSpeed = Sense.engineSpeed(player, item)
        else c.privateShare = Sense.privateShare(player) end
        -- Held in both, it takes the bag's hand.
        if both and (not held or armShare) then c.bagInHand = false end
    end
    if c.bagInHand == nil then c.bagInHand = instanceof(player:getSecondaryHandItem(), "InventoryContainer") end
    -- Body temperature slows or speeds every swing (calculateCombatSpeed multiplies by the
    -- thermoregulator's combat modifier), read live.
    local okT, thermo = pcall(function() return player:getBodyDamage():getThermoregulator():getCombatModifier() end)
    if okT and type(thermo) == "number" and thermo > 0 then c.thermo = thermo end
    return c
end

-- What a landing on `square` does to the survivor depends on (Rules.fall): how loaded it is (what it carries over what it
-- can, as handleLandingImpact has it), the ground (earth and grass: the floor's sprite is one of the natural blends), its
-- body (obese or emaciated, overweight or very underweight) and its Fitness and Nimble.
function Sense.faller(player, square)
    local inv = player:getInventory()
    local ok, load = pcall(function() return inv:getCapacityWeight() / math.max(1e-6, inv:getMaxWeight()) end)
    if not ok then load = player:getInventoryWeight() / math.max(1e-6, player:getMaxWeight()) end
    local function trait(t) return t ~= nil and player:hasTrait(t) end
    local floor = square and square:getFloor()
    local name = floor and floor:getSprite() and floor:getSprite():getName()
    return { load = load, natural = name ~= nil and name:sub(1, 14) == "blends_natural",
        obese = trait(CharacterTrait.OBESE) or trait(CharacterTrait.EMACIATED),
        overweight = trait(CharacterTrait.OVERWEIGHT) or trait(CharacterTrait.VERY_UNDERWEIGHT),
        fitness = player:getPerkLevel(Perks.Fitness), nimble = player:getPerkLevel(Perks.Nimble) }
end

-- Something to throw, described by its item, never by its name (so a mod's works): a weapon thrown as it is swung (it
-- has a physics object) that goes off on its own (isInstantExplosion: no sensor, no remote, no placed timer), as it lands
-- or at its own trigger timer (ticks of the thirty-FPS clock from the throw), with a blast (its explosion power, the
-- item's extra damage and explosion range: Rules.blast) or a fire (its range and the chance a square catches); how far it
-- can be aimed (MaxRange, along either axis). Nil for anything else (smoke and noise make no zombie after the survivor
-- give up: one that sees it pays a noise no heed, and one in smoke is after it again once out of it).
function Sense.throwable(item)
    if not item or not instanceof(item, "HandWeapon") or item:getPhysicsObject() == nil or not item:isInstantExplosion() then return nil end
    local power, range, fire = item:getExplosionPower() or 0, item:getExplosionRange() or 0, item:getFireRange() or 0
    if (power <= 0 or range <= 0) and fire <= 0 then return nil end
    return { item = item, name = item:getDisplayName(), power = power, extra = item:getExtraDamage() or 0,
        range = power > 0 and range or 0, fire = fire, chance = item:getFireStartingChance() or 0,
        reach = item:getMaxRange() or 0, timer = item:getTriggerExplosionTimer() or 0 }
end

-- The throwables the survivor carries (hands, main inventory, the bags it wears or holds, at any depth), one of each
-- kind (what it does: Sense.throwable), the nearest to hand.
function Sense.throwables(player)
    local out, kinds = {}, {}
    local function add(item)
        local tw = Sense.throwable(item)
        if not tw then return end
        local key = string.format("%d/%d/%d/%d/%g/%d", tw.power, tw.range, tw.fire, tw.timer, tw.reach, tw.chance)
        if kinds[key] then return end
        kinds[key] = true
        out[#out + 1] = tw
    end
    local function within(container, depth)
        local items = container:getItems()
        for i = 0, items:size() - 1 do
            local item = items:get(i)
            add(item)
            if instanceof(item, "InventoryContainer") and depth < 8 then within(item:getInventory(), depth + 1) end
        end
    end
    add(player:getPrimaryHandItem())
    within(player:getInventory(), 0)
    return out
end

-- Climb reads the same character table.
function Sense.climber(player)
    return Sense.character(player, player:getPrimaryHandItem())
end

-- Sheet ropes and ladders within `radius` on the survivor's floor that the survivor can use:
--   { kind = "rope"|"ladder", down, x, y, z (where to stand), toZ, floors, ladder }
-- Going up a rope ends at its top; going down ends on the floor below.
function Sense.climbs(player, radius)
    local out = {}
    local cell = getCell()
    local px, py, pz = math.floor(player:getX()), math.floor(player:getY()), math.floor(player:getZ())
    for dy = -radius, radius do
        for dx = -radius, radius do
            local sq = cell:getGridSquare(px + dx, py + dy, pz)
            if sq then
                local cx, cy = sq:getX() + 0.5, sq:getY() + 0.5
                if IsoWindow.isSheetRopeHere(sq) then
                    if player:canClimbSheetRope(sq) and not IsoWindow.isTopOfSheetRopeHere(sq) then
                        local top = pz
                        local above = sq
                        while above and not IsoWindow.isTopOfSheetRopeHere(above) and top < pz + 4 do
                            top = top + 1
                            above = cell:getGridSquare(sq:getX(), sq:getY(), top)
                        end
                        -- The top of the rope is tied on the floor the climb ends on.
                        out[#out + 1] = { kind = "rope", down = false, x = cx, y = cy, z = pz, toZ = top, floors = math.max(1, top - pz) }
                    end
                    -- The top of a rope hangs outside a window: climbing out through that
                    -- window puts the survivor on the rope, going down (measured).
                    if player:canClimbDownSheetRope(sq) then
                        local bottom = pz - 1
                        while bottom > 0 do
                            local below = cell:getGridSquare(sq:getX(), sq:getY(), bottom)
                            if not below or below:TreatAsSolidFloor() then break end
                            bottom = bottom - 1
                        end
                        for _, dir in ipairs({ IsoDirections.N, IsoDirections.S, IsoDirections.E, IsoDirections.W }) do
                            local inside = sq:getAdjacentSquare(dir)
                            local window = inside and inside:getWindowTo(sq)
                            -- (Where the game would stand the survivor to use the window: furniture under it is stood on.)
                            if window and AdjacentFreeTileFinder.FindWindowOrDoor(window:getSquare(), window, player) == inside then
                                out[#out + 1] = { kind = "rope", down = true, x = inside:getX() + 0.5, y = inside:getY() + 0.5,
                                    z = pz, toZ = bottom, floors = math.max(1, pz - bottom), window = window,
                                    bottomX = cx, bottomY = cy }
                            end
                        end
                    end
                end
                local ladder = player:getClimbLadder(sq)
                if ladder then
                    out[#out + 1] = { kind = "ladder", down = false, x = cx, y = cy, z = pz, toZ = pz + 1, floors = 1, ladder = ladder }
                end
                local under = player:getClimbLadderDown(sq)
                if under then
                    out[#out + 1] = { kind = "ladder", down = true, x = cx, y = cy, z = pz, toZ = pz - 1, floors = 1, ladder = under }
                end
            end
        end
    end
    return out
end

-- The open door (if any) on the edge we just crossed between two squares.
function Sense.doorBetween(a, b)
    if not a or not b or a == b then return nil end
    local door = a:getDoorTo(b)
    if door and (instanceof(door, "IsoDoor") or (instanceof(door, "IsoThumpable") and door:isDoor())) then
        return door
    end
    return nil
end

return Sense
