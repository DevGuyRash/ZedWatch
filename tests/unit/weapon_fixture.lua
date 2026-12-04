local Fight = require "ZedWatch/Fight"
local Log = require "ZedWatch/Log"
local Model = require "ZedWatch/Model"
local Motor = require "ZedWatch/Motor"
local Sense = require "ZedWatch/Sense"
local Threat = require "ZedWatch/Threat"

local F = {}

-- Build 42 media/scripts/.../weapon.txt and item defaults. For sharp weapons these
-- are script damage limits. The getter below applies the engine's (sharpness+1)/2.
local critical = { Axe = 20, WoodAxe = 50, HandAxe = 15, MasonsChisel = 30, Screwdriver = 10 }
local length = { Axe = .38, WoodAxe = .50, HandAxe = .35, MasonsChisel = .25, Screwdriver = .19 }

local items = {
    BareHands = { .2, .4, 1.1, 0, .5, 3, 1, 1, 1.7, 1, 10, "Bat", false, false, 2 },
    Axe = { .8, 2, 1.2, .61, .72, 2, 1, 3, 1, 35, 13, "Bat", true, true, 5 },
    WoodAxe = { 1.3, 3, 1.35, .61, .8, 3, 1, 3, 3, 40, 15, "Heavy", true, true, 12 },
    HandAxe = { .7, 1.5, 1.1, .61, .67, 2, 1, 1.5, 1, 15, 10, "Bat", false, true, 5 },
    MasonsChisel = { .4, .8, 1.2, .61, .72, 2, .95, 1, 1, 15, 8, "Bat", false, false, 2 },
    Screwdriver = { .3, .7, .85, .61, .65, 1, 1, .5, 1, 6, 10, "Stab", false, false, 10 },
    Sledgehammer = { 2, 3, 1.35, .7, .8, 3, .9, 6, 4, 40, 10, "Heavy", true, false, 2 },
}

local function list(a)
    return { size = function() return #a end, get = function(_, i) return a[i + 1] end }
end

-- (Each item its own id, as InventoryItem.getID gives one.)
local nextId = 0
function F.item(name, container, points, head, edge)
    nextId = nextId + 1
    local id = nextId
    local lo, hi, range, minRange, angle, hits, speed, weight, endurance, chance, max, anim, two, axe, crit = unpack(items[name])
    local item = { name = name, points = points or (axe and 3 or max), head = head or (axe and 3 or nil),
        edge = edge or (axe and 0 or nil), container = container }
    function item:getType() return name end
    function item:getID() return id end
    function item:getFullType() return "Base." .. name end
    function item:getDisplayName() return name end
    function item:getOutermostContainer() return self.container end
    function item:isRanged() return false end
    function item:isBroken() return self.points <= 0 end
    function item:getMinDamage() return lo end
    function item:getMaxDamage() return self.edge and lo + (hi - lo) * ((self.edge + 1) / 2) or hi end
    function item:getMaxRange() return range end
    function item:getRangeMod() return 1 end
    function item:getMinRange() return minRange end
    function item:getMinAngle() return angle end
    function item:getMaxAngle() return 1 end
    function item:getMaxHitCount() return hits end
    function item:getBaseSpeed() return speed end
    function item:getSwingAnim() return anim end
    function item:isTwoHandWeapon() return two end
    function item:isOfWeaponCategory(cat) return axe and cat == WeaponCategory.AXE end
    function item:getCriticalDamageMultiplier() return crit end
    function item:getCriticalChance() return critical[name] or 0 end
    function item:isAlwaysKnockdown() return false end
    function item:getKnockdownMod() return 1 end
    function item:getPushBackMod() return 0 end
    function item:getCondition() return self.points end
    function item:getConditionMax() return max end
    function item:getConditionLowerChance() return chance end
    function item:getMaintenanceMod(_, who) return who.maintenance end
    function item:hasHeadCondition() return self.head ~= nil end
    function item:getHeadCondition() return self.head end
    function item:getHeadConditionLowerChance() return math.floor(chance * (axe and 1.5 or 1)) end
    function item:hasSharpness() return self.edge ~= nil end
    function item:getSharpness() return self.edge end
    function item:getSharpnessIncrement() return 1 / max end
    function item:isUseEndurance() return true end
    function item:getWeight() return weight end
    function item:getName() return name end
    function item:getContainer() return self.container end
    function item:getActualWeight() return weight end
    function item:getWorldItem() return self.worldItem end
    function item:isFavorite() return false end
    function item:isRequiresEquippedBothHands() return false end
    function item:IsWeapon() return true end
    function item:getEnduranceMod() return endurance end
    function item:getFatigueMod() return 1 end
    function item:getDamageMod() return 1 end
    function item:hasTag(tag) return self.noCriticals and tag == ItemTag.NO_CRITICALS or false end
    function item:isCantAttackWithLowestEndurance() return name == "Sledgehammer" end
    return item
end

function F.zed(x, y, hunting, rear, class)
    local id = { x = x, y = y }
    function id:isStanding() return true end
    function id:getTarget() return hunting and self or nil end
    function id:getX() return self.x end
    function id:getY() return self.y end
    function id:getZ() return 0 end
    return { id = id, x = x, y = y, z = 0, dist = math.sqrt((x - .5)^2 + (y - .5)^2),
        class = class or Model.SHAMBLER, health = 1.95, targetsMe = hunting, seen = hunting and 1 or nil, rear = rear }
end

function F.scene(zeds, endurance, proof, time)
    local me = { x = .5, y = .5, z = 0, fx = 1, fy = 0, endurance = endurance or 1 }
    local summary = Threat.assess({ me = me, t = time or 0, zeds = zeds }, Model.new(), Threat.newMemory(), proof, true)
    return { me = me }, summary
end

-- Load the installed definitions themselves, with only the engine objects
-- and irrelevant UI refresh supplied by the fixture.
local function definition(path, signature)
    local source = gameLua(path):gsub("\r", "")
    local start = assert(source:find(signature, 1, true), signature)
    local finish = assert(source:find("\nend", start, true), signature)
    return assert(loadstring(source:sub(start, finish + 3), path))
end

function F.with(opts, run)
    local undo = {}
    local function patch(t, key, value)
        local old = t[key]
        undo[#undo + 1] = function() t[key] = old end
        t[key] = value
    end
    local inv, held, off, equipped = {}, nil, nil, {}
    local player = { maintenance = opts.maintenance or 0 }
    local c = { player = player, inv = inv, equipped = equipped, log = {}, prices = 0, cleared = 0 }
    local array = {}
    function inv:getItems() return list(array) end
    function inv:getType() return "inventory" end
    function inv:isInCharacterInventory() return true end
    function inv:isVehicleSeat() return false end
    function inv:setDrawDirty() end
    local bag, bagItems = { name = "worn bag" }, {}
    local bagInventory = { getItems = function() return list(bagItems) end }
    function bag:getInventory() return bagInventory end
    function bagInventory:getType() return "backpack" end
    function bagInventory:isInCharacterInventory() return true end
    function bagInventory:isVehicleSeat() return false end
    function bagInventory:getCapacityWeight() return 8 end
    function bagInventory:getMaxWeight() return 16 end
    function c.add(name, ...)
        local item = F.item(name, inv, ...)
        item.noCriticals = opts.noCriticals
        array[#array + 1] = item
        return item
    end
    function c.worn(name, ...)
        if #bagItems == 0 then array[#array + 1] = bag end
        local item = F.item(name, bagInventory, ...)
        item.noCriticals = opts.noCriticals
        bagItems[#bagItems + 1] = item
        return item
    end
    function c.hold(item, oneHanded)
        held, off = item, not oneHanded and item and item:isTwoHandWeapon() and item or nil
    end
    local function noop() end
    function player:getPrimaryHandItem() return held end
    function player:getSecondaryHandItem() return off end
    function player:isPlayerMoving() return player.moving == true end
    function player:getInventory() return inv end
    function player:isAttachedItem(item) return item.attached == true end
    function player:isTimedActionInstant() return false end
    function player:isWearingAwkwardGloves() return false end
    function player:isEquippedClothing(item) return item == bag end
    function player:isEquipped(item) return item == bag end
    function player:getCurrentStateName() return "" end
    function player:getCurrentState() return nil end
    function player:isInTrees() return false end
    function player:isPerformingHostileAnimation() return false end
    function player:isAttackStarted() return false end
    function player:isSitOnGround() return false end
    function player:getMeleeDelay() return 0 end
    function player:isDoShove() return false end
    function player:getVariableString() return "" end
    function player:isAimAtFloor() return false end
    function player:getPlayerNum() return 0 end
    function player:getX() return .5 end
    function player:getY() return .5 end
    function player:getZ() return 0 end
    function player:isBehind() return opts.rear or false end
    function player:getPerkLevel(perk) return (perk == "strength" or perk == "fitness") and 5 or 0 end
    function player:getMoodles() return { getMoodleLevel = function(_, moodle) return moodle == "endurance" and (opts.endurance or 0) or 0 end } end
    function player:hasTrait(trait) return trait ~= nil and trait == opts.trait end
    function player:getWeaponLevel() return 0 end
    function player:getFatigueMod() return 1 end
    function player:getHittingMod() return 1 end
    function player:getChopTreeSpeed() return .8 end
    local stamp = 0
    patch(_G, "getTimestampMs", opts.now or function() stamp = stamp + Fight.ARM_SLICE_MS / 8; return stamp end)
    patch(_G, "instanceof", function(obj, kind)
        if obj == bag then return kind == "InventoryContainer" end
        return obj ~= nil and obj.name ~= nil and (kind == "HandWeapon" or kind == "InventoryItem")
    end)
    patch(_G, "SandboxVars", { MultiHitZombies = opts.multi or false })
    patch(_G, "WeaponCategory", { AXE = "axe" })
    patch(_G, "ItemTag", { NO_CRITICALS = "no_crits", FAKE_SPEAR = "fake_spear" })
    patch(_G, "Perks", { Strength = "strength", Fitness = "fitness" })
    patch(_G, "MoodleType", { ENDURANCE = "endurance" })
    patch(_G, "CharacterTrait", { DEXTROUS = "dextrous", ALL_THUMBS = "allthumbs" })
    patch(_G, "getPlayerHotbar", nil)
    patch(_G, "getPlayerLoot", nil)
    patch(_G, "instanceItem", function(kind)
        assert(kind == "Base.BareHands")
        return F.item("BareHands", inv)
    end)
    patch(Sense, "bareHands", nil)
    patch(Sense, "unread", {})
    patch(Sense, "speeds", {})
    patch(Sense, "weaponLength", function(item) return length[item.name] end)
    patch(Sense, "sight", function() return opts.sight end)
    patch(Sense, "world", function() return { walkable = function() return not opts.cramped end } end)
    patch(Motor, "lineClear", function() return not opts.cramped end)
    patch(_G, "isClient", function() return opts.mp or false end)
    patch(_G, "getMPStatus", function() return { lastPing = opts.ping and tostring(opts.ping) } end)
    if opts.vanilla then
        local function define(path, signature)
            local fn = definition(path, signature)
            setfenv(fn, _G)
            fn()
        end
        local queue = { queue = {} }
        patch(_G, "ISTimedActionQueue", {
            add = function(action)
                queue.queue[#queue.queue + 1] = action
                return queue
            end,
            getTimedActionQueue = function() return queue end,
            clear = function() queue.queue = {} end,
        })
        function c.resetQueue() queue.queue = {} end
        patch(_G, "ISInventoryTransferAction", {})
        patch(_G, "ISEquipWeaponAction", {})
        patch(_G, "ISInventoryPaneContextMenu", {})
        patch(_G, "ISHotbar", { chr = player, isItemAttached = function(_, item) return item.attached end })
        patch(_G, "getPlayerHotbar", function() return ISHotbar end)
        c.refreshes = 0
        patch(_G, "getPlayerData", function()
            return { playerInventory = { refreshBackpacks = function() c.refreshes = c.refreshes + 1 end } }
        end)
        patch(_G, "isServer", function() return false end)
        patch(_G, "getSpecificPlayer", function() return player end)
        patch(_G, "getText", function(id) return id end)
        patch(_G, "ISBaseTimedAction", { new = function(_, character)
            return { character = character, adjustMaxTime = function(_, ticks) return ticks end }
        end })
        patch(_G, "isForceDropHeavyItem", function() return false end)
        patch(_G, "ISInventoryTransferUtil", { newInventoryTransferAction = function(...)
            return ISInventoryTransferAction:new(...)
        end })
        patch(_G, "luautils", { haveToBeTransfered = function(_, item) return item:getContainer() ~= inv end })
        local inventory = "client/ISUI/ISInventoryPaneContextMenu.lua"
        define("client/TimedActions/ISInventoryTransferAction.lua", "function ISInventoryTransferAction:new")
        define("shared/TimedActions/ISEquipWeaponAction.lua", "function ISEquipWeaponAction:new")
        define(inventory, "function ISInventoryPaneContextMenu.transferIfNeeded")
        define(inventory, "ISInventoryPaneContextMenu.equipWeapon = function")
        define("client/Hotbar/ISHotbar.lua", "function ISHotbar:equipItem")
        ISHotbar.isInHotbar = ISHotbar.isItemAttached
        local enginePrice = Motor.armPrice
        patch(Motor, "armPrice", function(...)
            c.prices = c.prices + 1
            return enginePrice(...)
        end)
    else
        patch(Motor, "armPrice", function(_, item)
            c.prices = c.prices + 1
            local draw = type(opts.draw) == "function" and opts.draw(item) or opts.draw
            return draw or 50 / Motor.TICKS, item:isTwoHandWeapon()
        end)
    end
    patch(Motor, "armEquip", function(_, _, item)
        if opts.noEquip then return false end
        c.hold(item)
        equipped[#equipped + 1] = item
        c.active = true
        return true
    end)
    patch(Motor, "stop", noop)
    patch(Motor, "actionBusy", function() return c.active end)
    patch(Motor, "clearActions", function() c.cleared = c.cleared + 1 end)
    patch(Log, "line", function(line) c.log[#c.log + 1] = line end)
    if not opts.liveView then
        patch(Fight, "view", function(_, _, snap, s)
            return { me = snap.me, summary = s, prof = Sense.weaponProfile(player, held),
                walk = Model.playerPrior.walk, canMove = function() return not opts.cramped end }
        end)
    end
    function c.controller(debug)
        return { model = Model.new(), fight = Fight.newState(), motor = {}, opts = { swapWeapons = true, debug = debug } }
    end
    function c.profile(item)
        return Sense.weaponProfile(player, item, item:isTwoHandWeapon(), 1)
    end
    function c.start(ctl, snap, summary, time)
        Fight.arm(ctl, player, snap, summary, time)
    end
    function c.finish(ctl)
        local slices = 0
        while ctl.fight.arming and not ctl.fight.arming.choice do
            Fight.armStep(ctl)
            slices = slices + 1
            assert(slices < 100000, "the arming search did not finish")
        end
        assert(ctl.fight.arming, c.log[#c.log] or "the arming search was never started")
        return ctl.fight.arming.choice, slices
    end
    function c.prove(ctl, snap, s, time)
        local queued = Fight.arm(ctl, player, snap, s, time)
        local job = ctl.fight.arming
        local proof = job and job.proof
        while proof and not proof.done and ctl.fight.arming do Fight.armStep(ctl) end
        return queued, proof
    end
    function c.commit(ctl, snap, s, time)
        local queued, proof = c.prove(ctl, snap, s, time)
        if queued then return true end
        if proof and proof.done then return Fight.arm(ctl, player, snap, s, time) end
        return false
    end
    local ok, err = pcall(run, c)
    for i = #undo, 1, -1 do undo[i]() end
    if not ok then error(err, 0) end
end

return F
