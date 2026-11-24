-- ZedWatch perception: the only module that reads the game world. It turns live objects into
-- the plain tables the pure modules (Threat, Gait, Planner, Trigger) consume, and implements
-- the Planner's `world` interface over the client's loaded cell.

local Model = require "ZedWatch/Model"
local Threat = require "ZedWatch/Threat"
local Rules = require "ZedWatch/Rules"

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
function Sense.sightClear(cell, x0, y0, x1, y1, z)
    local r = tostring(LosUtil.lineClear(cell, math.floor(x0), math.floor(y0), z, math.floor(x1), math.floor(y1), z, false))
    return r ~= "Blocked" and r ~= "ClearThroughClosedDoor"
end

-- World view with a short-lived cache: the planner asks about the same squares many times
-- per plan, and each answer costs a Java call.
function Sense.world()
    local w = { walk = {}, cov = {}, ind = {} }
    local cell = getCell()

    local function key(x, y, z) return math.floor(x) .. "," .. math.floor(y) .. "," .. z end

    function w:walkable(x, y, z)
        local k = key(x, y, z)
        local v = self.walk[k]
        if v == nil then
            local sq = squareAt(x, y, z)
            v = sq ~= nil and sq:isFree(false) and not isWater(sq)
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

    function w:losClear(x0, y0, x1, y1, z)
        return Sense.sightClear(cell, x0, y0, x1, y1, z)
    end

    return w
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

-- Down means temporarily harmless: knocked over or dead. Crawlers and fake-dead zombies are
-- on the floor too, but they bite whoever comes close, so they are never "down".
local function isDown(z)
    if z:isDead() or z:isKnockedDown() then return true end
    return z:isOnFloor() and not z:isCrawling() and not z:isFakeDead()
end

local function stateName(obj)
    local st = obj:getCurrentState()
    return st and tostring(st) or ""
end
Sense.stateName = stateName

-- Busy with a melee move (swing, shove or stomp): the next one cannot start yet.
function Sense.attacking(player)
    return player:isPerformingHostileAnimation() or player:getCurrentStateName() == "SwipeStatePlayer"
end

-- Ready for the next melee move: not mid-move and past the animation's melee delay. The
-- attack button handler does not check these itself (vanilla input code does).
function Sense.canStrike(player)
    return not Sense.attacking(player) and not player:isAttackStarted() and player:getMeleeDelay() <= 0
        and not player:isSitOnGround() and Sense.recoilLeft(player) == nil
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
-- engine ignores attacks during them: a bite's hit reaction and a bump last their measured
-- medians (Measured, through Rules' normal profile); getting up after a fall takes about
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

local function profileOf(player, item, name, unarmed)
    local speed = item:getBaseSpeed()
    if not speed or speed <= 0 then speed = 1 end
    local level = player:getWeaponLevel(item) or 0
    -- Its strikes timed for this survivor under doom (Rules.timing): its type's animations at
    -- the survivor's combat speed with it.
    local c = Sense.character(player, (not unarmed) and item or nil)
    c.unarmed = unarmed
    local tm = Rules.timing(c, Rules.doom)
    return {
        swing = tm.swing, hitAt = tm.hitAt, hitEarly = tm.hitEarly, floorSwing = tm.floorSwing,
        floorHitAt = tm.floorHitAt, shove = tm.shove, shoveHitAt = tm.shoveHitAt,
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
        damageAt = item:getMaxRange(player) * (item:getRangeMod(player) or 1) - Rules.doom.rangeMargin,
        damage = unarmed and 0 or Rules.damage(item:getMinDamage(), item:getMaxDamage(), level, Sense.damageRules(), Sense.blowMods(player, item, c))
            * Rules.rangeDel(item:getMaxRange(player) * (item:getRangeMod(player) or 1) - Rules.doom.rangeMargin, item:getMaxRange(player)),
        hits = item:getMaxHitCount(), endurance = 0.01 * math.max(0.2, item:getEnduranceMod()),
        -- A blow hits zombies within this dot of where the survivor looks (MinAngle: 0.72 is
        -- about 44 degrees; a zombie on the floor within 0.72 / 1.5, Rules.engine.proneCone).
        angle = item:getMinAngle(), knockdown = item:getKnockdownMod(), pushBack = item:getPushBackMod(),
        condition = item:getCondition(), conditionMax = item:getConditionMax(),
    }
end

-- Bare hands, from the game's own BareHands weapon.
function Sense.unarmed(player)
    if not Sense.bareHands then Sense.bareHands = instanceItem("Base.BareHands") end
    if Sense.bareHands then return profileOf(player, Sense.bareHands, "hands", true) end
    local hands = Rules.facts.bareHands
    return { name = "hands", unarmed = true, range = hands.range, minRange = 0, damage = 0, hits = 1, endurance = 0.006, angle = hands.angle }
end

function Sense.weaponProfile(player, item)
    if not item or not instanceof(item, "HandWeapon") or item:isRanged() or item:isBroken()
        or item:getCondition() <= 0 or item:getMaxDamage() <= 0 then
        return Sense.unarmed(player)
    end
    return profileOf(player, item)
end

-- Every usable melee weapon the survivor carries (hands, main inventory, worn bags).
function Sense.weapons(player)
    local out, seen = {}, {}
    local function add(item)
        if item and not seen[item] and instanceof(item, "HandWeapon") then
            seen[item] = true
            local prof = Sense.weaponProfile(player, item)
            if not prof.unarmed then out[#out + 1] = prof end
        end
    end
    add(player:getPrimaryHandItem())
    local items = player:getInventory():getItems()
    for i = 0, items:size() - 1 do
        local item = items:get(i)
        add(item)
        if instanceof(item, "InventoryContainer") and player:isEquippedClothing(item) then
            local inner = item:getInventory():getItems()
            for j = 0, inner:size() - 1 do add(inner:get(j)) end
        end
    end
    return out
end

-- What the player is doing, detected generically: any timed action that is not movement is
-- "busy", any seat is "sitting"; no mod or action names are involved.
function Sense.activity(player, ctl, t)
    if player:getVehicle() then return "vehicle" end
    if player:isAsleep() then return "asleep" end
    if player:isAiming() or (t - (ctl.lastAttackT or -1e9)) < 3 then return "fighting" end
    if player:pressedMovement(false) then return "moving" end
    if (t - (ctl.lastInputT or t)) >= (ctl.opts.afkSeconds or 60) then return "afk" end
    if player:isSitOnGround() or player:isSittingOnFurniture() then return "sitting" end
    local queue = ISTimedActionQueue.getTimedActionQueue(player)
    local current = queue and queue.queue and queue.queue[1]
    if current and not current.zedwatch and current.Type ~= "ISWalkToTimedAction"
        and current.Type ~= "ISPathFindAction" then
        return "busy"
    end
    if player:isPlayerMoving() then return "moving" end
    return "idle"
end

-- Where the survivor looks this frame, a unit vector: its animated body and twist
-- (getLookAngleRadians), which turn after the facing. A bite from the front of it does
-- nothing while we swing or shove (Rules.engine.guardDot), and a blow lands only in its cone
-- around it (Rules.engine.proneCone).
function Sense.look(player)
    local look = player:getLookAngleRadians()
    return math.cos(look), math.sin(look)
end

-- Snapshot: player state plus every relevant zombie with velocity from the previous sample.
function Sense.snapshot(player, ctl)
    local t = now()
    local stats = player:getStats()
    local lx, ly = Sense.look(player)
    local me = {
        x = player:getX(), y = player:getY(), z = math.floor(player:getZ()),
        endurance = stats:get(CharacterStat.ENDURANCE),
        weight = player:getInventoryWeight(), maxWeight = player:getMaxWeight(),
        canSprint = player:canSprint() and player:isAllowSprint(),
        canRun = player:isAllowRun(),
        sneaking = player:isSneaking(),
        down = Sense.playerDown(player),
        climbing = player:isClimbing(),
        -- Floor attacks (stomps, weapon blows on a downed zombie) only happen with the
        -- player's "auto prone attack" option; a client mod cannot press the manual key.
        canStomp = getCore():isOptionAutoProneAtk(),
        heavyLoad = player:getMoodles():getMoodleLevel(MoodleType.HEAVY_LOAD),
        panic = player:getMoodles():getMoodleLevel(MoodleType.PANIC),
        strength = player:getPerkLevel(Perks.Strength),
        sitting = player:isSitOnGround() or player:isSittingOnFurniture(),
        indoors = player:getCurrentBuilding() ~= nil,
        -- Facing, and where the survivor looks (Sense.look).
        fx = player:getForwardDirectionX(), fy = player:getForwardDirectionY(),
        lx = lx, ly = ly,
        building = player:getCurrentBuilding(),
    }
    local prev = ctl.prevZeds or {}
    local nextPrev = {}
    local zeds = {}
    local list = getCell():getZombieList()
    local cell = getCell()
    for i = 0, list:size() - 1 do
        local z = list:get(i)
        local zx, zy = z:getX(), z:getY()
        local dx, dy = zx - me.x, zy - me.y
        local d = math.sqrt(dx * dx + dy * dy)
        if d <= Threat.RELEVANT_RADIUS and not z:isDead() then
            local zz = math.floor(z:getZ())
            local entry = { id = z, x = zx, y = zy, z = zz, dist = d, class = Sense.zombieClass(z), down = isDown(z),
                crawling = z:isCrawling() }
            -- On a multiplayer client the lunge state is "LungeNetworkState".
            local state = z:getCurrentStateName() or ""
            entry.state = state
            entry.climbing = state:find("Climb", 1, true) ~= nil
            entry.lunging = state:find("Lunge", 1, true) ~= nil
            -- Reeling from a hit or shove: it cannot attack for a moment.
            entry.staggered = state:find("Stagger", 1, true) ~= nil or state:find("HitReaction", 1, true) ~= nil
            -- Biting: the engine's attack state (bite start, then success or fail).
            entry.biting = state:find("Attack", 1, true) ~= nil and state:find("Vehicle", 1, true) == nil
            entry.outcome = entry.biting and z:getAttackOutcome() or nil
            entry.health = z:getHealth()
            -- How long it has watched its target: a bite needs half a second of it.
            entry.seen = z:getTargetSeenTime()
            if me.building then
                local zsq = z:getCurrentSquare()
                entry.inside = zsq ~= nil and zsq:getBuilding() == me.building
            end
            local p = prev[z]
            local window = { x = zx, y = zy, t = t }
            if p and t > p.t then
                local dt = t - p.t
                entry.vx, entry.vy = (zx - p.x) / dt, (zy - p.y) / dt
                if d > 0.01 then entry.approach = -(entry.vx * dx + entry.vy * dy) / d end
                window = p.window
            end
            nextPrev[z] = { x = zx, y = zy, t = t, window = window }
            -- Seconds in the current engine state (a bite lands 0.51 s after it starts; a
            -- stagger or hit reaction lasts a known time).
            local key = state .. (entry.down and "|down" or "")
            if p and p.state == key then nextPrev[z].stateT = p.stateT else nextPrev[z].stateT = t end
            nextPrev[z].state = key
            entry.stateFor = t - nextPrev[z].stateT
            entry.targetsMe = z:getTarget() == player
            entry.remote = z:isRemoteZombie()
            if entry.targetsMe and zz == me.z and d < 30 then
                entry.sees = Sense.sightClear(cell, zx, zy, me.x, me.y, me.z)
            end
            -- Learn the real pursuit speed of each class from zombies actively closing in,
            -- measured over at least a second so lunges and position jitter average out.
            local win = nextPrev[z].window
            if t - win.t >= 1.0 then
                if entry.targetsMe and entry.approach and entry.approach > 0.2 and not entry.down then
                    local wx, wy = zx - win.x, zy - win.y
                    ctl.model:observeZombie(entry.class, math.sqrt(wx * wx + wy * wy) / (t - win.t))
                end
                nextPrev[z].window = { x = zx, y = zy, t = t }
            end
            zeds[#zeds + 1] = entry
        end
    end
    ctl.prevZeds = nextPrev
    return { t = t, me = me, zeds = zeds }
end

-- Building entries near the player: doors and windows between an outside square and a
-- building square. Used as planner points of interest and as targets for securing.
function Sense.entries(player, radius)
    local out = {}
    local px, py, pz = math.floor(player:getX()), math.floor(player:getY()), math.floor(player:getZ())
    local seen = {}
    for dy = -radius, radius do
        for dx = -radius, radius do
            local sq = getCell():getGridSquare(px + dx, py + dy, pz)
            if sq and sq:getBuilding() then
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
                        end
                    end
                end
            end
        end
    end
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

-- The survivor's climbing stats for Climb (perks, moodles, traits).
-- The survivor as the engine's formulas see it (Rules.lua): perk levels, moodle levels,
-- traits, and the held weapon's speed facts. Climb, Rules and Brain all read this one table.
function Sense.character(player, item)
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
    }
    if item and instanceof(item, "HandWeapon") then
        c.baseSpeed = item:getBaseSpeed()
        -- The engine's own test (calculateCombatSpeed): an axe swings at the chop speed.
        c.axe = item:isOfWeaponCategory(WeaponCategory.AXE)
        c.twoHanded = item:isTwoHandWeapon()
        c.oneHandedTwoHander = c.twoHanded and player:getSecondaryHandItem() ~= item
        c.weaponType = Sense.weaponType(item)
        c.weaponLevel = player:getWeaponLevel(item)
    end
    c.bagInHand = instanceof(player:getSecondaryHandItem(), "InventoryContainer")
    -- Body temperature slows or speeds every swing (calculateCombatSpeed multiplies by the
    -- thermoregulator's combat modifier), read live.
    local okT, thermo = pcall(function() return player:getBodyDamage():getThermoregulator():getCombatModifier() end)
    if okT and type(thermo) == "number" and thermo > 0 then c.thermo = thermo end
    return c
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
                            if window and inside:isFree(false) then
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
