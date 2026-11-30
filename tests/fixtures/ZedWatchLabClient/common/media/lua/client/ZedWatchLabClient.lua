-- ZedWatch lab client fixture. Development only: never shipped in the ZedWatch package.
-- Joins the lab's loopback server, creates a character, then executes sequence-numbered
-- commands from Lua/zwlab-client-cmd.txt and prints [ZWLAB] lines for the Rust lab.

ZWLab = ZWLab or { lastSeq = 0, telemetry = false, nextTelemetry = 0, hits = 0, events = {} }
local Lab = ZWLab

local function say(...)
    local parts = {}
    for i = 1, select("#", ...) do parts[#parts + 1] = tostring(select(i, ...)) end
    print("[ZWLAB] " .. table.concat(parts, " "))
end
Lab.say = say

local function readLines(name)
    local reader = getFileReader(name, false)
    if not reader then return nil end
    local lines = {}
    while true do
        local line = reader:readLine()
        if not line then break end
        lines[#lines + 1] = line
    end
    reader:close()
    return lines
end

-- Connection and character creation -------------------------------------------------

local connecting = false
Events.OnMainMenuEnter.Add(function()
    if connecting then return end
    local lines = readLines("zwlab-connect.txt")
    if not lines or #lines < 4 then return end
    connecting = true
    say("CONNECTING", lines[1], lines[2])
    ConnectToServer.instance:connect(MainScreen.instance.bottomPanel, "", lines[3], lines[4],
        lines[1], lines[1], lines[2], "", false, true, 1)
end)

local lastScreen
Events.OnFETick.Add(function()
    local main = MainScreen.instance
    if not main then return end
    local screen
    if MapSpawnSelect.instance and MapSpawnSelect.instance:isVisible() then
        screen = "spawn"
        MapSpawnSelect.instance:useDefaultSpawnRegion()
        MapSpawnSelect.instance:onOptionMouseDown({ internal = "NEXT" })
    elseif WorldSelect.instance and WorldSelect.instance:isVisible() then
        screen = "world"
        WorldSelect.instance:onOptionMouseDown({ internal = "NEXT" })
    elseif main.charCreationProfession and main.charCreationProfession:isVisible() then
        screen = "profession"
        main.charCreationProfession:onOptionMouseDown({ internal = "NEXT" })
    elseif main.charCreationMain and main.charCreationMain:isVisible() then
        screen = "character"
        main.charCreationMain:onOptionMouseDown({ internal = "RANDOM" })
        main.charCreationMain:onOptionMouseDown({ internal = "NEXT" })
    end
    if screen and screen ~= lastScreen then say("SCREEN", screen) end
    lastScreen = screen or lastScreen
end)

-- Helpers available to `lua` commands ---------------------------------------------------

function Lab.player() return getSpecificPlayer(0) end

function Lab.zombiesNear(radius)
    local p = Lab.player()
    local list = getCell():getZombieList()
    local out = {}
    for i = 0, list:size() - 1 do
        local z = list:get(i)
        local d = IsoUtils.DistanceTo(z:getX(), z:getY(), p:getX(), p:getY())
        if d <= radius and not z:isDead() then out[#out + 1] = z end
    end
    return out
end

local function healthSummary(p)
    local body = p:getBodyDamage()
    return string.format("hp=%.1f wounds=%d", body:getOverallBodyHealth(), body:getNumPartsScratched()
        + body:getNumPartsBitten() + body:getNumPartsBleeding())
end

-- Could zombie `z` see the survivor: on its floor, within the game's view distance (GameTime.getViewDist: how far a
-- zombie spots anyone at all, IsoZombie.spottedNew), its line to it clear (IsoGameCharacter.CanSee). The worst case of
-- its sight's roll: whether it does, the light and the survivor's stealth decide.
function Lab.couldSee(z, p)
    if math.floor(z:getZ()) ~= math.floor(p:getZ()) then return false end
    if IsoUtils.DistanceTo(z:getX(), z:getY(), p:getX(), p:getY()) > getGameTime():getViewDist() then return false end
    return z:CanSee(p)
end

function Lab.status()
    local p = Lab.player()
    if not p then return "noplayer" end
    local zs = Lab.zombiesNear(60)
    local near, close, aware = 0, 999, 0
    for _, z in ipairs(zs) do
        local d = IsoUtils.DistanceTo(z:getX(), z:getY(), p:getX(), p:getY())
        if d < 10 then near = near + 1 end
        if d < close then close = d end
        -- (After the survivor, or able to see it: an encounter is over only once none is, for as long as they remember.)
        if z:getTarget() == p or Lab.couldSee(z, p) then aware = aware + 1 end
    end
    local okR, Rules = pcall(require, "ZedWatch/Rules")
    local okS, Sense = pcall(require, "ZedWatch/Sense")
    local forget = (okR and okS) and Rules.forget(Sense.lore()) or -1
    local zw = ZedWatch and ZedWatch.status and ZedWatch.status(p) or {}
    local weapon = p:getPrimaryHandItem()
    local used = {}
    for k in pairs(zw.used or {}) do used[#used + 1] = k end
    table.sort(used)
    return string.format("x=%.2f y=%.2f z=%d %s end=%.3f wt=%.1f/%d zeds=%d near10=%d closest=%.1f aware=%d forget=%.1f view=%.1f hits=%d kills=%d dead=%s zw=%s gait=%s tactic=%s weapon=%s used=%s%s",
        p:getX(), p:getY(), p:getZ(), healthSummary(p), p:getStats():get(CharacterStat.ENDURANCE),
        p:getInventoryWeight(), p:getMaxWeight(), #zs, near, close, aware, forget, getGameTime():getViewDist(), Lab.hits, Lab.kills or 0, tostring(p:isDead()),
        tostring(zw.mode), tostring(zw.gait), tostring(zw.tactic), weapon and weapon:getType() or "none", #used > 0 and table.concat(used, ",") or "-",
        Lab.profileSummary(p, weapon) .. Lab.speedCheckSummary(zw.speedCheck) .. Lab.limbSummary(p))
end

-- How the survivor's legs are as the game moves it (to measure a limp's pace against): its WalkInjury and WalkSpeed
-- animation variables, getMoveSpeed (the legs' rule for walking a path) and getPathSpeed (that, by the endurance moodle).
function Lab.limbSummary(p)
    local function read(f) local ok, v = pcall(f); return ok and type(v) == "number" and v or -1 end
    return string.format(" wi=%.3f ws=%.3f ms=%.3f ps=%.3f", read(function() return p:getVariableFloat("WalkInjury", 0) end),
        read(function() return p:getVariableFloat("WalkSpeed", 0) end), read(function() return p:getMoveSpeed() end),
        read(function() return p:getPathSpeed() end))
end

-- ZedWatch's own last check of the engine's combat speed against Rules' formula.
function Lab.speedCheckSummary(check)
    if not check or not check.live then return "" end
    return string.format(" check=%.3f/%.3f-%.3f%s", check.live, check.least, check.most, check.drift and string.format(" drift=%.3f", check.drift) or "")
end

-- What ZedWatch reads live about the survivor and the weapon in hand (Sense): the blow's
-- expected damage with the engine's multipliers, the swing's timing, the combat speed, and
-- the engine's own combat speed for this swing (calculateCombatSpeed, rolled).
function Lab.profileSummary(p, weapon)
    local ok, text = pcall(function()
        local Sense = require "ZedWatch/Sense"
        local Rules = require "ZedWatch/Rules"
        local prof = Sense.weaponProfile(p, weapon)
        local c = Sense.character(p, (not prof.unarmed) and weapon or nil)
        local cfg = Sense.damageRules()
        -- What lessens a blow (Sense.blowMods: the arms' pain divisor, the traits' multiplier, the
        -- panic, stress and tired moodles) and the reads the engine did not answer.
        local blow = (not prof.unarmed) and Sense.blowMods(p, weapon, c) or {}
        local unread = {}
        for name in pairs(Sense.unread) do unread[#unread + 1] = name end
        table.sort(unread)
        return string.format(" dmg=%.3f len=%s stomp=%.3f shoes=%s str=%d mods=%.3f cfg=%.3f/%.3f swing=%.3f speed=%.3f thermo=%.3f engine=%.3f blow=%.2f/%.2f/%d/%d/%d unread=%s", prof.damage or 0,
            tostring(prof.length), prof.stomp or 0, tostring(Sense.stompPower(p)), c.strength or 0,
            (not prof.unarmed) and Sense.damageMods(p, weapon) or 1, cfg.damageBase, cfg.damageLevel, prof.swing or 0,
            Rules.combatSpeed(c, Rules.doom), c.thermo or 1, p:calculateCombatSpeed(),
            blow.pain or 1, blow.trait or 1, blow.panic or 0, blow.stress or 0, blow.tired or 0, #unread > 0 and table.concat(unread, ",") or "-")
    end)
    return ok and text or (" profile=" .. tostring(text))
end

-- Commands ------------------------------------------------------------------------------

local commands = {}

function commands.ping() return "pong" end

function commands.status() return Lab.status() end

function commands.telemetry(args) Lab.telemetry = args[1] ~= "off"; return tostring(Lab.telemetry) end

function commands.tp(args)
    local p = Lab.player()
    local x, y, z = tonumber(args[1]), tonumber(args[2]), tonumber(args[3] or 0)
    p:teleportTo(x, y, z)
    return string.format("%.1f,%.1f,%d", x, y, z)
end

function commands.heal()
    local p = Lab.player()
    p:getBodyDamage():RestoreToFullHealth()
    p:getStats():set(CharacterStat.ENDURANCE, 1.0)
    Lab.hits = 0
    return healthSummary(p)
end

function commands.resetHits()
    Lab.hits, Lab.kills = 0, 0
    -- The sandbox's rules for zombies' health and armour, which the traced blows are judged by.
    local lore = SandboxVars.ZombieLore or {}
    say("LORE", "armour=" .. tostring(lore.ZombiesArmorFactor), "most=" .. tostring(lore.ZombiesMaxDefense), "toughness=" .. tostring(lore.Toughness))
    return "0"
end

-- Kills near the survivor, from the game's own death event.
Events.OnZombieDead.Add(function(zombie)
    local p = Lab.player()
    if p and IsoUtils.DistanceTo(zombie:getX(), zombie:getY(), p:getX(), p:getY()) < 30 then
        Lab.kills = (Lab.kills or 0) + 1
        say("KILL", Lab.kills)
    end
end)

-- equip <fullType>: equip a carried weapon the vanilla way (both hands for two-handers).
-- Lab items are created on the server (`give`), where inventories are authoritative.
function commands.equip(args)
    local p = Lab.player()
    local item = p:getInventory():getFirstTypeRecurse(args[1])
    if not item then return "not carried" end
    ISTimedActionQueue.add(ISEquipWeaponAction:new(p, item, 20, true, item:isTwoHandWeapon()))
    return item:getFullType()
end

-- wear <fullType>: put on a carried bag or garment with the vanilla action.
function commands.wear(args)
    local p = Lab.player()
    local item = p:getInventory():getFirstTypeRecurse(args[1])
    if not item then return "not carried" end
    ISTimedActionQueue.add(ISWearClothing:new(p, item))
    return item:getFullType()
end

-- Drop whatever the lab put in the survivor's hands before the server removes the items.
function commands.unequip()
    local p = Lab.player()
    ISTimedActionQueue.clear(p)
    p:setPrimaryHandItem(nil)
    p:setSecondaryHandItem(nil)
    return "ok"
end

Lab.deaths = Lab.deaths or 0

-- Make zombies within `radius` hunt the player (the worst case: every zombie is already after us):
-- through the engine's own spotting logic, and where that rolls against it, by giving them the
-- player for a target. With `seen`, only those that could see it (Lab.couldSee: the worst case of their sight's roll):
-- one that has lost it is left to the game, which drops it once it has gone unseen for as long as they remember.
function commands.aggro(args)
    local p = Lab.player()
    local n = 0
    local seen = args[2] == "seen"
    -- (Snapshots say so: in a scenario that sets zombies hunting, every one about is hunting, whatever it does now.)
    if not seen then Lab.aggroUntil = getTimestampMs() + 20000 end
    for _, z in ipairs(Lab.zombiesNear(tonumber(args[1] or 40))) do
        if not seen or Lab.couldSee(z, p) then
            z:spotted(p, true)
            if z:getTarget() ~= p then
                z:setTarget(p)
                z:pathToCharacter(p)
            end
            n = n + 1
        end
    end
    return n
end

-- A generic stationary timed action that ZedWatch knows nothing about (stands in for tree
-- chopping, crafting, gardening or a modded activity).
ZWLabBusyAction = ISBaseTimedAction:derive("ZWLabBusyAction")
function ZWLabBusyAction:isValid() return true end
function ZWLabBusyAction:update() self.character:setMetabolicTarget(Metabolics.HeavyWork) end
function ZWLabBusyAction:start() self:setActionAnim("Loot") end
function ZWLabBusyAction:perform() ISBaseTimedAction.perform(self) end
function ZWLabBusyAction:new(character, ticks)
    local o = ISBaseTimedAction.new(self, character)
    o.maxTime = ticks
    o.stopOnWalk = false
    o.stopOnRun = false
    return o
end

function commands.busy(args)
    local p = Lab.player()
    ISTimedActionQueue.clear(p)
    ISTimedActionQueue.add(ZWLabBusyAction:new(p, tonumber(args[1] or 100000)))
    return "busy"
end

function commands.sit()
    local p = Lab.player()
    ISTimedActionQueue.clear(p)
    ISTimedActionQueue.add(ISSitOnGround:new(p))
    return "sitting"
end

-- Standing and idle. A survivor left sitting (ZedWatch rests between fights) stands up the
-- vanilla way; only clearing the flag would leave it in the get-up animation when the next
-- scenario starts.
-- act read|eat: one of the game's own long actions with an item the survivor carries (a book read, a can of food eaten),
-- as a player starts it; ZedWatch must tell it is busy without knowing which.
function commands.act(args)
    local p = Lab.player()
    local inv = p:getInventory()
    ISTimedActionQueue.clear(p)
    if args[1] == "read" then
        local book = inv:getFirstTypeRecurse("Base.Book")
        if not book then return "no book" end
        ISTimedActionQueue.add(ISReadABook:new(p, book))
    elseif args[1] == "eat" then
        local food = inv:getFirstTypeRecurse("Base.TinnedBeans_Open") or inv:getFirstTypeRecurse("Base.Apple")
        if not food then return "no food" end
        ISTimedActionQueue.add(ISEatFoodAction:new(p, food, 1))
    else
        return "unknown act"
    end
    return "acting " .. args[1]
end

-- enter <seat>: into the nearest car within eight tiles, by its seat's door (0 the driver's, 1 the front passenger's), the
-- game's own way (ISEnterVehicle, from that seat's outside place).
function commands.enter(args)
    local p = Lab.player()
    local seat = tonumber(args[1] or 1)
    -- (Found square by square, as the game's own debug menu finds one: IsoGridSquare.getVehicleContainer. The cell's
    -- own list of vehicles is a Java Set, which Lua cannot index.)
    local best, bestD
    local cell = getCell()
    local px, py, pz = math.floor(p:getX()), math.floor(p:getY()), math.floor(p:getZ())
    for dy = -8, 8 do
        for dx = -8, 8 do
            local sq = cell:getGridSquare(px + dx, py + dy, pz)
            local c = sq and sq:getVehicleContainer()
            if c then
                local d = c:DistTo(p)
                if d < 8 and (not bestD or d < bestD) then best, bestD = c, d end
            end
        end
    end
    if not best then return "no car" end
    local outside = best:getPassengerPosition(seat, "outside")
    if not outside then return "no seat " .. seat end
    local at = best:getWorldPos(outside:getOffset(), Vector3f.new())
    p:setX(at:x()); p:setY(at:y()); p:setLastX(at:x()); p:setLastY(at:y())
    ISTimedActionQueue.clear(p)
    ISTimedActionQueue.add(ISEnterVehicle:new(p, best, seat))
    return "entering seat " .. seat
end

function commands.idle()
    local p = Lab.player()
    ISTimedActionQueue.clear(p)
    -- (Out of a car a round left it in, at once.)
    local car = p:getVehicle()
    if car then car:exit(p) end
    if p:isSitOnGround() or p:isSittingOnFurniture() then p:setVariable("forceGetUp", true) end
    return "idle sitting=" .. tostring(p:isSitOnGround())
end

function commands.activity()
    local p = Lab.player()
    local q = ISTimedActionQueue.getTimedActionQueue(p).queue
    return string.format("sit=%s action=%s", tostring(p:isSitOnGround()), tostring(q[1] and q[1].Type))
end

-- Hold aim (as a player readying a weapon does) so ZedWatch sees the survivor fighting.
function commands.aim(args)
    local on = args[1] ~= "off"
    Lab.player():setForceAim(on)
    return tostring(on)
end

-- Swing like a fighter: raise the game's own OnWeaponSwing event every 1.2 s while on.
function commands.fight(args)
    Lab.fighting = args[1] ~= "off"
    return tostring(Lab.fighting)
end

Events.OnTick.Add(function()
    if not Lab.fighting then return end
    local now = getTimestampMs()
    if now < (Lab.nextSwing or 0) then return end
    Lab.nextSwing = now + 1200
    local p = Lab.player()
    if p then triggerEvent("OnWeaponSwing", p, p:getPrimaryHandItem()) end
end)

-- Undo `encumber`: drop the lab's planks and its school bag.
function commands.unencumber()
    local p = Lab.player()
    local inv = p:getInventory()
    local removed = 0
    for _, kind in ipairs({ "Base.Plank" }) do
        local items = inv:getAllTypeRecurse(kind)
        for i = items:size() - 1, 0, -1 do
            local item = items:get(i)
            item:getContainer():Remove(item)
            removed = removed + 1
        end
    end
    local back = p:getClothingItem_Back()
    if back and back:getFullType() == "Base.Bag_Schoolbag" then
        p:removeWornItem(back)
        inv:Remove(back)
    end
    return string.format("removed=%d weight=%.1f", removed, p:getInventoryWeight())
end

function commands.endurance(args)
    Lab.player():getStats():set(CharacterStat.ENDURANCE, tonumber(args[1]))
    return args[1]
end

-- Carry `kg` of loose items plus a worn backpack, to exercise encumbrance handling.
function commands.encumber(args)
    local p = Lab.player()
    local inv = p:getInventory()
    local kg = tonumber(args[1] or 20)
    if not p:getClothingItem_Back() then
        local bag = inv:AddItem("Base.Bag_Schoolbag")
        -- Containers are worn at canBeEquipped() (for example "Back"), as ISWearClothing does.
        if bag then p:setWornItem(bag:canBeEquipped(), bag) end
    end
    local added = 0
    while added < kg do
        local item = inv:AddItem("Base.Plank")
        if not item then break end
        added = added + item:getActualWeight()
    end
    local back = p:getClothingItem_Back()
    return string.format("weight=%.1f/%d back=%s", p:getInventoryWeight(), p:getMaxWeight(), tostring(back and back:getFullType()))
end

-- Remove zombies the client still knows about near the player (server removal can leave
-- stale copies on the owning client).
function commands.cleanup(args)
    local p = Lab.player()
    local n = 0
    for _, z in ipairs(Lab.zombiesNear(tonumber(args[1] or 120))) do
        z:removeFromWorld()
        z:removeFromSquare()
        n = n + 1
    end
    return n
end

-- Terrain within `radius` of the player: share of tree, bush, building and loaded squares.
function commands.terrain(args)
    local p = Lab.player()
    local r = tonumber(args[1] or 10)
    local cx, cy, cz = math.floor(p:getX()), math.floor(p:getY()), math.floor(p:getZ())
    local total, trees, bushes, inside, loaded = 0, 0, 0, 0, 0
    for dy = -r, r do
        for dx = -r, r do
            total = total + 1
            local sq = getCell():getGridSquare(cx + dx, cy + dy, cz)
            if sq then
                loaded = loaded + 1
                if sq:HasTree() then trees = trees + 1 elseif sq:hasBush() then bushes = bushes + 1 end
                if sq:getBuilding() then inside = inside + 1 end
            end
        end
    end
    return string.format("trees=%.0f%% bushes=%.0f%% buildings=%.0f%% loaded=%.0f%% here=%s", 100 * trees / total,
        100 * bushes / total, 100 * inside / total, 100 * loaded / total, p:getCurrentBuilding() and "indoors" or "outdoors")
end

function commands.zw(args)
    if not (ZedWatch and ZedWatch.labCommand) then return "ZedWatch missing" end
    return tostring(ZedWatch.labCommand(Lab.player(), args))
end

function commands.lua(_, rest)
    local chunk, err = loadstring(rest)
    if not chunk then return "compile error: " .. tostring(err) end
    local ok, result = pcall(chunk)
    if not ok then return "error: " .. tostring(result) end
    return tostring(result)
end

-- Run a Lua file from the cache's Lua folder (probes written by the lab).
function Lab.runFile(name)
    local lines = readLines(name)
    if not lines then return "missing " .. name end
    local chunk, err = loadstring(table.concat(lines, "\n"))
    if not chunk then return "compile error: " .. tostring(err) end
    local ok, result = pcall(chunk)
    return tostring(ok) .. " " .. tostring(result)
end

function commands.run(args) return Lab.runFile(args[1]) end

local function execute(line)
    local seq, verb, rest = line:match("^(%d+)%s+(%S+)%s*(.*)$")
    seq = tonumber(seq)
    if not seq or seq <= Lab.lastSeq then return end
    Lab.lastSeq = seq
    local args = {}
    for word in rest:gmatch("%S+") do args[#args + 1] = word end
    local handler = commands[verb]
    local ok, result
    if handler then ok, result = pcall(handler, args, rest) else ok, result = false, "unknown command" end
    say("ACK", seq, ok and "ok" or "fail", verb, tostring(result))
end

local ready = false
Events.OnPlayerUpdate.Add(function(player)
    if player ~= getSpecificPlayer(0) then return end
    if not ready then
        ready = true
        -- The lab's click-to-start press can open the character panel; keep the view clear.
        local info = getPlayerInfoPanel and getPlayerInfoPanel(0)
        if info and info:isVisible() then info:setVisible(false) end
        say("READY", Lab.status())
    end
    Lab.trackHealth(player)
    Lab.traceStates(player)
    local now = getTimestampMs()
    if Lab.telemetry and now >= Lab.nextTelemetry then
        Lab.nextTelemetry = now + 500
        say("T", now, Lab.status())
    end
end)

-- Combat trace: every state change of the survivor and of each zombie within four tiles,
-- stamped with the game clock in milliseconds, plus landed blows and swings, where the
-- survivor and those zombies are every frame they move, and every change in a zombie's
-- health. ZedWatch's close-combat model is calibrated against these (bite start to outcome to
-- damage, hit reactions, shove staggers, lunges, pushes, blow damage). Once a second, every
-- zombie within twelve tiles; once for each, what its clothes keep off each part it can be hit on.
Lab.zstate, Lab.zpos, Lab.zhp, Lab.zarm = {}, {}, {}, {}
Lab.nextNear = 0

-- What zombie z's clothes keep off a melee blow at each body part (percent), as the engine adds
-- it up (CombatManager.calculateTotalDefense, before the sandbox's factor and cap): half its
-- scratch and all its bite defence, parts 0 to 16.
function Lab.armour(z)
    local out, any = {}, false
    for i = 0, 16 do
        local ok, v = pcall(function() return z:getBodyPartClothingDefense(i, false, false) * 0.5 + z:getBodyPartClothingDefense(i, true, false) end)
        if not ok then return "error:" .. tostring(v) end
        out[#out + 1] = string.format("%.0f", v)
        if v > 0 then any = true end
    end
    return any and table.concat(out, ",") or "none"
end

-- Every zombie within twelve tiles that climbs over a fence or through a window: what becomes of it
-- (the engine's outcome), whether it has come over (`started`) and fallen on the floor (`flopped`), whether it
-- lies on it (`prone`) and where it is, at every change, and what it does once it is done (`over`).
Lab.zclimb = {}
function Lab.traceClimbs(p, now)
    local list = getCell():getZombieList()
    for i = 0, list:size() - 1 do
        local z = list:get(i)
        local id = z:getOnlineID()
        local st = z:getCurrentStateName() or ""
        local what = st:find("ClimbOverFence", 1, true) and "Fence" or (st:find("ClimbThroughWindow", 1, true) and "Window" or nil)
        local d = IsoUtils.DistanceTo(z:getX(), z:getY(), p:getX(), p:getY())
        local key
        if what and d <= 12 and not z:isDead() then
            key = table.concat({ what, z:getVariableString("Climb" .. what .. "Outcome") or "-",
                "started=" .. tostring(z:getVariableBoolean("Climb" .. what .. "Started")),
                "flopped=" .. tostring(z:getVariableBoolean("Climb" .. what .. "Flopped")), "prone=" .. tostring(z:isProne()) }, " ")
        elseif Lab.zclimb[id] then
            key = "over " .. st
        end
        if key and Lab.zclimb[id] ~= key then
            say("ZCLIMB", now, id, key, string.format("d=%.2f", d), string.format("at=%.2f,%.2f", z:getX(), z:getY()),
                string.format("zf=%.2f,%.2f", z:getForwardDirectionX(), z:getForwardDirectionY()), "remote=" .. tostring(z:isRemoteZombie()))
        end
        Lab.zclimb[id] = what and key or nil
    end
end

-- Every zombie within twelve tiles, once a second: where it is, what it does, whether it comes.
function Lab.traceNear(p, now)
    if now < Lab.nextNear then return end
    Lab.nextNear = now + 1000
    local list = getCell():getZombieList()
    for i = 0, list:size() - 1 do
        local z = list:get(i)
        local d = IsoUtils.DistanceTo(z:getX(), z:getY(), p:getX(), p:getY())
        if d <= 12 and not z:isDead() then
            local id = z:getOnlineID()
            local sq = z:getCurrentSquare()
            say("ZNEAR", now, id, z:getCurrentStateName() or "", string.format("d=%.2f", d),
                string.format("at=%.2f,%.2f,%d", z:getX(), z:getY(), math.floor(z:getZ())), string.format("hp=%.2f", z:getHealth()),
                string.format("seen=%.1f", z:getTargetSeenTime()), "me=" .. tostring(z:getTarget() == p), "crawl=" .. tostring(z:isCrawling()),
                "floor=" .. tostring(z:isOnFloor()), "fake=" .. tostring(z:isFakeDead()), "remote=" .. tostring(z:isRemoteZombie()),
                "free=" .. tostring(sq ~= nil and sq:isFree(false)), "tree=" .. tostring(sq ~= nil and sq:HasTree()),
                "path=" .. tostring(z:getPath2() ~= nil), "walk=" .. tostring(z:getWalkType()))
            if not Lab.zarm[id] then
                Lab.zarm[id] = true
                say("ZARM", now, id, "outfit=" .. tostring(z:getOutfitName()), "def=" .. Lab.armour(z))
            end
        end
    end
end
function Lab.traceStates(p)
    local now = getTimestampMs()
    local ps = p:getCurrentStateName() or ""
    local atk = p:getVariableString("AttackType") or ""
    local key = ps .. "|" .. atk .. "|" .. tostring(p:isDoShove()) .. "|" .. tostring(p:isAimAtFloor())
    local fx, fy = p:getForwardDirectionX(), p:getForwardDirectionY()
    -- Where the survivor looks: its animated body and twist (getLookAngleRadians), which turn
    -- after the facing at their own pace. The engine's guard and bite sides are taken from
    -- it (IsoGameCharacter.testDotSideEnum), not from the facing.
    local la = p:getLookAngleRadians()
    local lx, ly = math.cos(la), math.sin(la)
    if key ~= Lab.pstate then
        Lab.pstate = key
        say("PSTATE", now, ps, atk ~= "" and atk or "-", string.format("face=%.2f,%.2f", fx, fy),
            string.format("look=%.2f,%.2f", lx, ly), "shove=" .. tostring(p:isDoShove()), "floor=" .. tostring(p:isAimAtFloor()))
    end
    -- The look catching up with a turn: the angle between look and facing (degrees) every
    -- frame it is over 2, and once when it has settled.
    local gap = math.deg(math.acos(math.max(-1, math.min(1, lx * fx + ly * fy))))
    if gap > 2 or Lab.lookGap then
        say("LOOK", now, string.format("%.1f", gap))
        Lab.lookGap = gap > 2 or nil
    end
    local px, py = p:getX(), p:getY()
    if not Lab.ppos or math.abs(px - Lab.ppos[1]) + math.abs(py - Lab.ppos[2]) > 0.01 then
        Lab.ppos = { px, py }
        say("PP", now, string.format("%.3f,%.3f", px, py))
    end
    -- The melee delay running down after a strike.
    local md = p:getMeleeDelay()
    if md > 0 or Lab.mdelay then
        say("MD", now, string.format("%.3f", md))
        Lab.mdelay = md > 0 or nil
    end
    Lab.traceNear(p, now)
    Lab.traceClimbs(p, now)
    local seen = {}
    local list = getCell():getZombieList()
    for i = 0, list:size() - 1 do
        local z = list:get(i)
        local d = IsoUtils.DistanceTo(z:getX(), z:getY(), p:getX(), p:getY())
        if d <= 4 and not z:isDead() then
            local id = z:getOnlineID()
            seen[id] = true
            local zp = Lab.zpos[id]
            if not zp or math.abs(z:getX() - zp[1]) + math.abs(z:getY() - zp[2]) > 0.01 then
                Lab.zpos[id] = { z:getX(), z:getY() }
                say("ZP", now, id, string.format("%.3f,%.3f", z:getX(), z:getY()))
            end
            local hp = z:getHealth()
            if Lab.zhp[id] and math.abs(hp - Lab.zhp[id]) > 1e-4 then
                say("ZHP", now, id, string.format("%.4f", Lab.zhp[id]), string.format("%.4f", hp))
            end
            Lab.zhp[id] = hp
            local st = z:getCurrentStateName() or ""
            local oc = z:getAttackOutcome() or ""
            local k = st .. "|" .. oc
            if Lab.zstate[id] ~= k then
                Lab.zstate[id] = k
                -- dot: where it stands against the survivor's facing (1 dead ahead); a swing only
                -- hits within its weapon's MinAngle, about 0.72-0.75. look: against where the
                -- survivor looks, which decides the guard and the side a bite comes from.
                local dx, dy = z:getX() - p:getX(), z:getY() - p:getY()
                local dot = d > 1e-3 and (dx * fx + dy * fy) / d or 1
                local ldot = d > 1e-3 and (dx * lx + dy * ly) / d or 1
                say("ZSTATE", now, id, st, oc ~= "" and oc or "-", string.format("d=%.2f", d),
                    string.format("hp=%.2f", z:getHealth()), string.format("seen=%.1f", z:getTargetSeenTime()),
                    string.format("dot=%.2f", dot), string.format("look=%.2f", ldot), "crawl=" .. tostring(z:isCrawling()),
                    "front=" .. tostring(z:isFallOnFront()), string.format("zf=%.2f,%.2f", z:getForwardDirectionX(), z:getForwardDirectionY()))
            elseif st == "AttackState" and oc == "success" then
                -- A bite that got through, every frame until its clip ends: where it stands
                -- against the look when it lands (the guard's test) and against the facing,
                -- which no state change shows.
                local dx, dy = z:getX() - p:getX(), z:getY() - p:getY()
                say("ZBITE", now, id, string.format("d=%.2f", d),
                    string.format("look=%.2f", d > 1e-3 and (dx * lx + dy * ly) / d or 1),
                    string.format("dot=%.2f", d > 1e-3 and (dx * fx + dy * fy) / d or 1))
            end
        end
    end
    for id in pairs(Lab.zstate) do
        if not seen[id] then Lab.zstate[id], Lab.zpos[id], Lab.zhp[id] = nil, nil, nil end
    end
end

-- A blow that hit a zombie, as the engine settles it: how far off, its health before it, how many
-- blows it has taken before (`ht`), where the engine says it landed (`head`, `legs`: a floor blow),
-- whether it is critical, aimed at the floor or a shove; how the zombie lies or stands (`front`,
-- its facing `zf`) and where it is against the survivor (`rel`) and the survivor's facing (`pf`),
-- which decide the part a floor blow hits; and whether another machine simulates it.
Events.OnHitZombie.Add(function(zombie, attacker, part, weapon)
    local p = Lab.player()
    if not p or attacker ~= p then return end
    say("ZHIT", getTimestampMs(), zombie:getOnlineID(),
        string.format("d=%.2f", IsoUtils.DistanceTo(zombie:getX(), zombie:getY(), p:getX(), p:getY())),
        string.format("hp=%.4f", zombie:getHealth()), "ht=" .. tostring(zombie:getHitTime()),
        "head=" .. tostring(zombie:getHitHeadWhileOnFloor()), "legs=" .. tostring(zombie:isHitLegsWhileOnFloor()),
        "crit=" .. tostring(p:isCriticalHit()), "floor=" .. tostring(p:isAimAtFloor()), "shove=" .. tostring(p:isDoShove()),
        "front=" .. tostring(zombie:isFallOnFront()), "crawl=" .. tostring(zombie:isCrawling()), "prone=" .. tostring(zombie:isProne()),
        string.format("zf=%.3f,%.3f", zombie:getForwardDirectionX(), zombie:getForwardDirectionY()),
        string.format("rel=%.3f,%.3f", zombie:getX() - p:getX(), zombie:getY() - p:getY()),
        string.format("pf=%.3f,%.3f", p:getForwardDirectionX(), p:getForwardDirectionY()),
        "remote=" .. tostring(zombie:isRemoteZombie()), "w=" .. tostring(weapon and weapon:getType()))
end)

Events.OnWeaponSwing.Add(function(character, weapon)
    if character ~= Lab.player() then return end
    -- What it struck with, whether it is a shove, the combat speed the engine rolled for it, and the
    -- zombies near: how far off, whether the engine sees a clear line to each, and what it does.
    local px, py = character:getX(), character:getY()
    local near = {}
    local list = getCell():getZombieList()
    for i = 0, list:size() - 1 do
        local z = list:get(i)
        local d = IsoUtils.DistanceTo(z:getX(), z:getY(), px, py)
        if d <= 2.5 and not z:isDead() then
            local los = tostring(LosUtil.lineClear(getCell(), math.floor(px), math.floor(py), math.floor(character:getZ()),
                math.floor(z:getX()), math.floor(z:getY()), math.floor(z:getZ()), false))
            near[#near + 1] = string.format("%s:%.2f:%s:%s", tostring(z:getOnlineID()), d, los, z:getCurrentStateName() or "")
        end
    end
    say("SWING", getTimestampMs(), weapon and weapon:getType() or "hands", tostring(character:isDoShove()),
        string.format("cs=%.4f", character:getCombatSpeed()), "near=" .. (#near > 0 and table.concat(near, ",") or "-"))
end)

-- Snapshots for replay (`zw-lab replay`): the moment as the survivor's controller saw it, when ZedWatch takes control and
-- every SNAP_EVERY ms after while it keeps it: where the survivor is and looks, its character and weapon, every zombie on
-- its floor within SNAP_RADIUS tiles (where, its walk, its health, whether it is after the survivor and what it is doing),
-- and the ground about it as the planner reads it (Sense.world): each square open ('.'), a tree's ('T') or not to be
-- walked on ('#'), and what lies between it and the squares east and south of it: nothing ('.'), a wall ('x'), a tall
-- fence ('w'), or a step that takes time on top (a digit: fifths of a second).
Lab.SNAP_EVERY, Lab.SNAP_RADIUS = 10000, 12
local function snapEdge(v, kind)
    if kind == "wall" then return "w" end
    if v == nil then return "x" end
    if v <= 0 then return "." end
    return tostring(math.max(1, math.min(9, math.floor(v * 5 + 0.5))))
end
function Lab.snapshot(p, ctl)
    local started = getTimestampMs()
    local okS, Sense = pcall(require, "ZedWatch/Sense")
    if not okS or not ctl or not ctl.snap then return end
    local snap = ctl.snap
    local me = snap.me
    local cx, cy, cz = math.floor(me.x), math.floor(me.y), math.floor(me.z or 0)
    local r = Lab.SNAP_RADIUS
    local world = Sense.world(p, true)
    local grid, east, south = {}, {}, {}
    for dy = -r, r do
        local g, e, so = {}, {}, {}
        for dx = -r, r do
            local x, y = cx + dx, cy + dy
            local open = world:walkable(x + 0.5, y + 0.5, cz)
            g[#g + 1] = not open and "#" or (world:cover(x + 0.5, y + 0.5, cz) >= 1 and "T" or ".")
            if open and world:walkable(x + 1.5, y + 0.5, cz) then e[#e + 1] = snapEdge(world:step(x, y, x + 1, y, cz)) else e[#e + 1] = "x" end
            if open and world:walkable(x + 0.5, y + 1.5, cz) then so[#so + 1] = snapEdge(world:step(x, y, x, y + 1, cz)) else so[#so + 1] = "x" end
        end
        grid[#grid + 1], east[#east + 1], south[#south + 1] = table.concat(g), table.concat(e), table.concat(so)
    end
    local zeds = {}
    for _, z in ipairs(snap.allZeds or snap.zeds or {}) do
        if (z.z == nil or math.floor(z.z) == cz) and z.dist and z.dist <= r and not z.dead then
            local flags = (z.targetsMe and "t" or "") .. (z.down and "d" or "") .. (z.crawling and "c" or "") .. (z.staggered and "s" or "")
                .. (z.climbing and "f" or "") .. (z.biting and "b" or "")
            zeds[#zeds + 1] = string.format("%.2f,%.2f,%d,%s,%.3f,%s", z.x - me.x, z.y - me.y, z.class or 2, tostring(z.walk or "-"), z.health or -1, flags ~= "" and flags or "-")
        end
    end
    local item = p:getPrimaryHandItem()
    local weapon = (item and instanceof(item, "HandWeapon") and not item:isRanged()) and item:getType() or "hands"
    local c = Sense.character(p, item) or {}
    say("SNAP", getTimestampMs(), string.format("me=%.2f,%.2f,%d,%.3f,%.3f", me.x, me.y, cz, me.fx or 1, me.fy or 0),
        string.format("end=%.3f", me.endurance or 1), "w=" .. weapon,
        string.format("ch=%d,%d,%d,%d,%d,%d", c.strength or 5, c.fitness or 5, c.nimble or 0, c.weaponLevel or 0, c.endurance or 0, c.heavy or 0),
        "level=" .. tostring(ctl.opts and ctl.opts.combatLevel or 2), "r=" .. r, "hunt=" .. ((Lab.aggroUntil or 0) > getTimestampMs() and "1" or "0"),
        "grid=" .. table.concat(grid, "/"), "east=" .. table.concat(east, "/"), "south=" .. table.concat(south, "/"),
        "zeds=" .. (#zeds > 0 and table.concat(zeds, ";") or "-"), "ms=" .. tostring(getTimestampMs() - started))
end
Events.OnTick.Add(function()
    if not ready or not ZedWatch or not ZedWatch.controllers then return end
    local p = Lab.player()
    if not p or p:isDead() then return end
    local ctl
    for _, c in pairs(ZedWatch.controllers) do ctl = c end
    local engaged = ctl and ctl.mode == "engaged"
    local now = getTimestampMs()
    if engaged and (not Lab.snapWas or now >= (Lab.nextSnap or 0)) then
        local ok, err = pcall(Lab.snapshot, p, ctl)
        if not ok then say("SNAPERROR", tostring(err)) end
        Lab.nextSnap = now + Lab.SNAP_EVERY
    end
    Lab.snapWas = engaged
end)

-- Damage is measured from body health: in multiplayer the damage events are not raised on
-- the client, but the replicated health and wound counts are authoritative for scoring.
Lab.BITE_MS = 1000
function Lab.trackHealth(p)
    local now = getTimestampMs()
    for _, z in ipairs(Lab.zombiesNear(2.5)) do
        if z:getCurrentStateName() == "AttackState" then Lab.biteT = now end
    end
    local body = p:getBodyDamage()
    local hp = body:getOverallBodyHealth()
    local wounds = body:getNumPartsScratched() + body:getNumPartsBitten() + body:getNumPartsBleeding()
    -- A new wound or a sudden drop is a zombie hit only with a zombie at hand that is biting, or just was (all 68
    -- traced ones came in the frame of a bite); slow bleeding is not, and other wounds are vegetation scratches
    -- (Build 42), whoever is near.
    if Lab.lastHp and (hp < Lab.lastHp - 3 or wounds > (Lab.lastWounds or 0)) then
        local bitten = Lab.biteT ~= nil and now - Lab.biteT <= Lab.BITE_MS
        local detail = string.format("hp=%.1f->%.1f wounds=%d->%d", Lab.lastHp, hp, Lab.lastWounds or 0, wounds)
        if bitten then
            Lab.hits = Lab.hits + 1
            say("DAMAGE", detail, Lab.status())
        else
            Lab.scratches = (Lab.scratches or 0) + 1
            say("SCRATCH", detail, Lab.status())
        end
    end
    Lab.lastHp, Lab.lastWounds = hp, wounds
end

Events.OnBeingHitByZombie.Add(function(character)
    if character == getSpecificPlayer(0) then say("ZOMBIEHIT", Lab.status()) end
end)

Events.OnPlayerDeath.Add(function(player)
    if player == getSpecificPlayer(0) then
        Lab.deaths = Lab.deaths + 1
        Lab.respawnAt = getTimestampMs() + 3000
        say("DEATH", Lab.status())
    end
end)

-- Commands are polled from OnTick so they still run while the player is dead.
Events.OnTick.Add(function()
    if not ready then return end
    local now = getTimestampMs()
    if now < (Lab.nextPoll or 0) then return end
    Lab.nextPoll = now + 100
    local lines = readLines("zwlab-client-cmd.txt")
    if lines and lines[1] then execute(lines[1]) end
end)

-- After a death, continue with a new random character so a run of scenarios can go on.
Events.OnTick.Add(function()
    if not Lab.respawnAt or getTimestampMs() < Lab.respawnAt then return end
    local post = ISPostDeathUI.instance[0]
    if post and post:isVisible() then post:onRespawn() end
    local creation = CoopCharacterCreation.instance
    if creation then
        if CoopMapSpawnSelect.instance and not CoopMapSpawnSelect.instance.selectedRegion
            and CoopMapSpawnSelect.instance.useDefaultSpawnRegion then
            CoopMapSpawnSelect.instance:useDefaultSpawnRegion()
        end
        creation:accept()
    end
    local p = getSpecificPlayer(0)
    if p and not p:isDead() then
        Lab.respawnAt = nil
        Lab.lastHp, Lab.lastWounds = nil, nil
        say("RESPAWNED", Lab.status())
    end
end)

if getCore().setOptionShowSurvivalGuide then getCore():setOptionShowSurvivalGuide(false) end
