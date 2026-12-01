-- ZedWatch lab server fixture. Development only: never shipped in the ZedWatch package.
-- Executes sequence-numbered commands from the server cache's Lua/zwlab-server-cmd.txt.
-- ZedWatch itself has no server code; this fixture only stages scenarios.

if not isServer() then return end

ZWLabServer = ZWLabServer or { lastSeq = 0, nextPoll = 0 }
local Lab = ZWLabServer

local function say(...)
    local parts = {}
    for i = 1, select("#", ...) do parts[#parts + 1] = tostring(select(i, ...)) end
    print("[ZWLAB-S] " .. table.concat(parts, " "))
end

-- The first living online player: after a death and respawn the list can still hold the
-- dead character, which would make spawns and heals land in the wrong place.
function Lab.player()
    local players = getOnlinePlayers()
    if not players then return nil end
    for i = 0, players:size() - 1 do
        local p = players:get(i)
        if p and not p:isDead() then return p end
    end
end

local speedSetters = {
    sprinter = function(z) z:doSprinter() end,
    fast = function(z) z:doFastShambler() end,
    shambler = function(z) z:doFakeShambler(3) end,
}

-- The health the engine gives a new zombie (IsoZombie.resetForReuse) under the sandbox's
-- toughness: addZombiesInOutfit sets the health it is given, whatever the zombie came with.
function Lab.health()
    local toughness = SandboxVars.ZombieLore and SandboxVars.ZombieLore.Toughness or 2
    if toughness == 1 then return 3.5 + ZombRandFloat(0, 0.3) end
    if toughness == 3 then return 0.5 + ZombRandFloat(0, 0.3) end
    if toughness == 4 then return ZombRandFloat(0.5, 3.5) + ZombRandFloat(0, 0.3) end
    return 1.8 + ZombRandFloat(0, 0.3)
end

-- An open square at (x, y) or the nearest to it in the same room (outdoors: outdoors), so that a zombie meant for the
-- far side of a wall is not made on the near one (run p37: two in the bedroom they were to be shut out of). A zombie
-- made in a tree's or a wall's square stands in it.
function Lab.openSquare(x, y, z)
    local target = getCell():getGridSquare(x, y, z)
    local room = target and target:getRoom()
    for r = 0, 4 do
        for dy = -r, r do
            for dx = -r, r do
                if math.max(math.abs(dx), math.abs(dy)) == r then
                    local sq = getCell():getGridSquare(x + dx, y + dy, z)
                    if sq and sq:isFree(false) and not sq:HasTree() and sq:getRoom() == room then return x + dx, y + dy end
                end
            end
        end
    end
    return x, y
end

-- spawn <dx> <dy> <count> <speed> [spread] [crawler]
-- Places zombies at an offset from the first online player, on that player's floor (or `dz` floors from it:
-- spawnz <dz> <dx> <dy> ...).
function Lab.spawn(dx, dy, count, speed, spread, crawler, dz)
    local p = Lab.player()
    if not p then return "no player" end
    local placed = 0
    local z = math.floor(p:getZ()) + (dz or 0)
    for _ = 1, count do
        local x = math.floor(p:getX() + dx + (spread > 0 and ZombRandFloat(-spread, spread) or 0))
        local y = math.floor(p:getY() + dy + (spread > 0 and ZombRandFloat(-spread, spread) or 0))
        x, y = Lab.openSquare(x, y, z)
        local list = addZombiesInOutfit(x, y, z, 1, nil, 50, crawler, false, false, false, false, false, Lab.health())
        if list then
            for i = 0, list:size() - 1 do
                local z = list:get(i)
                local setter = speedSetters[speed]
                if setter and not crawler then setter(z) end
                placed = placed + 1
            end
        end
    end
    return placed
end

function Lab.clear(radius)
    local p = Lab.player()
    local list = getCell():getZombieList()
    local removed = 0
    for i = list:size() - 1, 0, -1 do
        local z = list:get(i)
        if not p or IsoUtils.DistanceTo(z:getX(), z:getY(), p:getX(), p:getY()) <= radius then
            z:removeFromWorld()
            z:removeFromSquare()
            removed = removed + 1
        end
    end
    return removed
end

-- Body damage is server-authoritative in multiplayer: heal here, the client follows.
function Lab.heal()
    local p = Lab.player()
    if not p then return "no player" end
    local body = p:getBodyDamage()
    local parts = body:getBodyParts()
    for i = 0, parts:size() - 1 do parts:get(i):RestoreToFullHealth() end
    body:RestoreToFullHealth()
    p:getStats():set(CharacterStat.ENDURANCE, 1.0)
    return string.format("hp=%.1f", body:getOverallBodyHealth())
end

-- Items for the survivor: inventories are server-authoritative, so lab items are created
-- here and replicated; equipping then works through vanilla timed actions on the client.
Lab.LAB_ITEMS = { "Base.Axe", "Base.BaseballBat", "Base.Crowbar", "Base.KitchenKnife", "Base.SpearCrafted",
    "Base.Plank", "Base.HuntingKnife", "Base.Hammer", "Base.Bag_Schoolbag", "Base.Bandage", "Base.SheetRope", "Base.Rope", "Base.Nails",
    "Base.PipeBomb", "Base.Molotov", "Base.HandAxe", "Base.HandAxeHead", "Base.Handle" }

function Lab.give(fullType, count, condition)
    local p = Lab.player()
    if not p then return "no player" end
    local item
    for _ = 1, count or 1 do
        item = instanceItem(fullType)
        if not item then return "no such item" end
        if condition then item:setCondition(condition) end
        p:getInventory():AddItem(item)
        sendAddItemToContainer(p:getInventory(), item)
    end
    return string.format("%s x%d weight=%.1f", fullType, count or 1, p:getInventoryWeight())
end

-- drop <fullType>: the item laid on the floor at the survivor's feet, as the game lays one down (the square's
-- AddWorldInventoryItem, which tells the clients).
function Lab.drop(fullType)
    local p = Lab.player()
    if not p then return "no player" end
    local item = instanceItem(fullType)
    if not item then return "no such item" end
    local sq = p:getCurrentSquare()
    if not sq then return "no square" end
    sq:AddWorldInventoryItem(item, 0.5, 0.5, 0)
    return fullType .. " dropped"
end


function Lab.strip()
    local p = Lab.player()
    if not p then return "no player" end
    local inv, n = p:getInventory(), 0
    for _, kind in ipairs(Lab.LAB_ITEMS) do
        local items = inv:getAllTypeRecurse(kind)
        for i = items:size() - 1, 0, -1 do
            local item = items:get(i)
            if p:getPrimaryHandItem() == item then p:setPrimaryHandItem(nil) end
            if p:getSecondaryHandItem() == item then p:setSecondaryHandItem(nil) end
            if p:isEquippedClothing(item) then p:removeWornItem(item) end
            local c = item:getContainer()
            c:Remove(item)
            sendRemoveItemFromContainer(c, item)
            n = n + 1
        end
    end
    return n
end

local commands = {}

function commands.give(a) return Lab.give(a[1], tonumber(a[2] or 1), tonumber(a[3])) end

function commands.strip() return Lab.strip() end

local function windowAt(x, y, z)
    local sq = getCell():getGridSquare(x, y, z)
    if not sq then return nil end
    for i = 0, sq:getObjects():size() - 1 do
        local o = sq:getObjects():get(i)
        if instanceof(o, "IsoWindow") then return o end
    end
end

-- rope <x> <y> <z>: open the window there and hang a sheet rope from it (a window must be
-- open or broken to take a rope).
function commands.rope(a)
    local w = windowAt(tonumber(a[1]), tonumber(a[2]), tonumber(a[3]))
    if not w then return "no window" end
    if w:haveSheetRope() then return "already" end
    if not w:IsOpen() and not w:isSmashed() then w:ToggleWindow(Lab.player()) end
    return "added=" .. tostring(w:addSheetRope(Lab.player(), "SheetRope"))
end

-- unrope <x> <y> <z>: take a rope down again (the window stays open).
function commands.unrope(a)
    local w = windowAt(tonumber(a[1]), tonumber(a[2]), tonumber(a[3]))
    if not w then return "no window" end
    if not w:haveSheetRope() then return "none" end
    return "removed=" .. tostring(w:removeSheetRope(Lab.player()))
end

local function doorAt(x, y, z)
    local sq = getCell():getGridSquare(x, y, z)
    if not sq then return nil end
    for i = 0, sq:getObjects():size() - 1 do
        local o = sq:getObjects():get(i)
        if instanceof(o, "IsoDoor") or (instanceof(o, "IsoThumpable") and o:isDoor()) then return o end
    end
end

-- What a staged door or window was when the lab first saw it, shut and whole: put back as it was each round, since
-- zombies that break a door take it off its square, and the survivor opens, breaks or ropes windows.
Lab.kept = Lab.kept or {}

-- Take `o` off its square and put a new one of the same kind there, as the game places one (ISMoveableSpriteProps):
-- the clients get it whole, without what was done to the old one.
local function renew(sq, o, key, make)
    local kept = Lab.kept[key]
    if o and not kept then
        kept = { sprite = o:getSprite():getName(), north = o:getNorth() }
        Lab.kept[key] = kept
    end
    if not kept then return nil end
    if o then sq:transmitRemoveItemFromSquare(o) end
    local fresh = make(kept)
    sq:AddSpecialObject(fresh)
    fresh:transmitCompleteItemToClients()
    return fresh
end

-- door <x> <y> <z> <shut|lock|open>: the door there put back whole, then shut (and locked) or opened, by the door's own
-- toggle and lock, which send it to the clients.
function commands.door(a)
    local x, y, z = tonumber(a[1]), tonumber(a[2]), tonumber(a[3])
    local key = a[1] .. "," .. a[2] .. "," .. a[3]
    local sq = getCell():getGridSquare(x, y, z)
    local d = doorAt(x, y, z)
    -- Seen first, it is shut before it is kept, so that what is kept is a shut door.
    if d and d:IsOpen() and not Lab.kept[key] then d:ToggleDoor(Lab.player()) end
    d = sq and renew(sq, d, key, function(k) return IsoDoor.new(getCell(), sq, k.sprite, k.north) end)
    if not d then error(sq and "no door, and none seen there before" or "no square") end
    local want = a[4] or "shut"
    if (want == "open") ~= d:IsOpen() then d:ToggleDoor(Lab.player()) end
    d:setLockedByKey(want == "lock")
    return "open=" .. tostring(d:IsOpen()) .. " locked=" .. tostring(d:isLockedByKey()) .. " health=" .. tostring(d:getHealth())
end

-- window <x> <y> <z>: the window there put back shut and whole, any sheet rope taken down first.
function commands.window(a)
    local x, y, z = tonumber(a[1]), tonumber(a[2]), tonumber(a[3])
    local key = a[1] .. "," .. a[2] .. "," .. a[3]
    local sq = getCell():getGridSquare(x, y, z)
    local w = windowAt(x, y, z)
    if w and w:haveSheetRope() then w:removeSheetRope(Lab.player()) end
    if w and not Lab.kept[key] then
        if w:isSmashed() then error("broken when first seen") end
        if w:IsOpen() then w:ToggleWindow(Lab.player()) end
    end
    w = sq and renew(sq, w, key, function(k) return IsoWindow.new(getCell(), sq, getSprite(k.sprite), k.north) end)
    if not w then error(sq and "no window, and none seen there before" or "no square") end
    return "open=" .. tostring(w:IsOpen()) .. " smashed=" .. tostring(w:isSmashed())
end

-- alarm <x> <y> <z>: the house alarm of the building there goes off, as when an alarmed house is broken into
-- (AmbientSoundManager.doAlarm: while it rings, a world sound that zombies for hundreds of tiles come to).
function commands.alarm(a)
    local sq = getCell():getGridSquare(tonumber(a[1]), tonumber(a[2]), tonumber(a[3]))
    local room = sq and sq:getRoom()
    if not room then error("no room") end
    local def = room:getRoomDef()
    def:getBuilding():setAlarmed(true)
    getAmbientStreamManager():doAlarm(def)
    return "rang in " .. tostring(def:getName())
end

-- car <dx> <dy> [door|window] [seat]: a car (Base.CarNormal) the survivor's offset away, facing east, its engine off;
-- with `door`, the door of `seat` (0 the driver's, 1 the front passenger's: the default) left open, with `window` its
-- window broken (VehicleWindow.damage). The cars the lab made before are taken away first.
Lab.cars = Lab.cars or {}
function commands.car(a)
    local p = Lab.player()
    if not p then error("no player") end
    for _, old in ipairs(Lab.cars) do pcall(function() old:permanentlyRemove() end) end
    Lab.cars = {}
    local sq = getCell():getGridSquare(math.floor(p:getX() + tonumber(a[1])), math.floor(p:getY() + tonumber(a[2])), 0)
    if not sq then error("no square") end
    local car = addVehicleDebug("Base.CarNormal", IsoDirections.E, nil, sq)
    if not car then error("no car") end
    Lab.cars[1] = car
    car:repair()
    local seat = tonumber(a[4] or 1)
    local door = car:getPassengerDoor(seat)
    if a[3] == "door" and door then
        door:getDoor():setOpen(true)
        car:transmitPartDoor(door)
    elseif a[3] == "window" and door and door:findWindow() then
        door:findWindow():damage(10000)
    end
    return "car " .. tostring(car:getId()) .. " at " .. sq:getX() .. "," .. sq:getY()
end

-- uncar: the lab's cars taken away.
function commands.uncar()
    for _, old in ipairs(Lab.cars) do pcall(function() old:permanentlyRemove() end) end
    Lab.cars = {}
    return "no cars"
end

-- A bleeding cut on the left forearm (body damage is server-authoritative).
function commands.wound()
    local p = Lab.player()
    if not p then return "no player" end
    local part = p:getBodyDamage():getBodyPart(BodyPartType.ForeArm_L)
    part:setCut(true)
    return "cut bleeding=" .. tostring(part:bleeding())
end

-- injure <BodyPartType> <fracture|splint|deep|cut|scratch|glass|bandage> [value], or injure random <count>: the
-- survivor hurt with the game's own body-part setters (body damage is the server's in multiplayer; the game works out
-- from it how the survivor limps and swings). A deep wound comes bandaged and a cut stemmed, so that it does not bleed
-- the survivor to death over a round for reasons that are not the zombies'. Every setter is called guarded, and what
-- it did is said back.
Lab.INJURY_PARTS = { "Hand_R", "ForeArm_R", "UpperArm_R", "Hand_L", "ForeArm_L", "UpperArm_L", "Groin",
    "UpperLeg_R", "LowerLeg_R", "Foot_R", "UpperLeg_L", "LowerLeg_L", "Foot_L" }
Lab.INJURY_KINDS = { "fracture", "splint", "deep", "cut", "scratch", "glass" }
function Lab.injure(partName, kind, value)
    local p = Lab.player()
    if not p then return "no player" end
    local body = p:getBodyDamage()
    local function one(name, k, v)
        local part = body:getBodyPart(BodyPartType[name])
        if not part then return name .. ":none" end
        local ok, err = pcall(function()
            if k == "fracture" then part:setFractureTime(v or 25)
            elseif k == "splint" then
                if part:getFractureTime() <= 0 then part:setFractureTime(25) end
                part:setSplintFactor(v or 3)
            elseif k == "deep" then part:setDeepWounded(true); part:setDeepWoundTime(v or 15); part:setBandaged(true, 5)
            elseif k == "cut" then part:setCut(true); part:setCutTime(v or 15); part:setBleeding(false)
            elseif k == "scratch" then part:setScratched(true, true); part:setScratchTime(v or 10); part:setBleeding(false)
            elseif k == "glass" then part:setHaveGlass(true)
            elseif k == "bandage" then part:setBandaged(true, v or 5)
            else error("no kind " .. tostring(k)) end
        end)
        return name .. ":" .. k .. (ok and "" or ("!" .. tostring(err)))
    end
    if partName == "random" then
        local out = {}
        for _ = 1, math.max(1, tonumber(kind) or 2) do
            local name = Lab.INJURY_PARTS[ZombRand(#Lab.INJURY_PARTS) + 1]
            local k = Lab.INJURY_KINDS[ZombRand(#Lab.INJURY_KINDS) + 1]
            out[#out + 1] = one(name, k)
        end
        return table.concat(out, " ")
    end
    return one(partName, kind, value)
end

function commands.injure(a) return Lab.injure(a[1], a[2], tonumber(a[3])) end
function commands.drop(a) return Lab.drop(a[1]) end

-- The weapon in the survivor's hands worn down to `a[1]` condition, and every blow made to wear it, so that the next one
-- breaks it the game's own way: the server rolls each blow's wear (CombatManager.processMaintenanceCheck, a 1 in
-- ConditionLowerChance plus the Maintenance bonus, none for the lab's survivor), and the last point lost breaks the
-- server's copy and drops its head (setCondition, setBroken, OnBreak.HeadHandler).
function commands.wear(a)
    -- (Setup runs before the scenario's weapon is in the hands: worn down as soon as it is, within half a minute.)
    local to, waited = tonumber(a[1] or 1), 0
    local function wear()
        local p = Lab.player()
        local item = p and p:getPrimaryHandItem()
        -- (The scenario's own weapon, new: not what an earlier round left in the hands.)
        if item and (item:isBroken() or item:getCondition() <= to) then item = nil end
        waited = waited + 1
        if item or waited > 30 * 60 then Events.OnTick.Remove(wear) end
        if item then
            item:setCondition(to)
            if instanceof(item, "HandWeapon") then item:setConditionLowerChance(1) end
            if item.syncItemFields then item:syncItemFields() end
            print("[ZWLAB-S] worn " .. tostring(item:getFullType()) .. " to " .. tostring(item:getCondition())
                .. ", wear 1 in " .. tostring(item.getConditionLowerChance and item:getConditionLowerChance()))
        end
    end
    Events.OnTick.Add(wear)
    return "wearing the weapon in the hands down to " .. to
end

-- Endurance is server-authoritative in multiplayer: a client-side value is overwritten.
function commands.endurance(a)
    local p = Lab.player()
    if not p then return "no player" end
    p:getStats():set(CharacterStat.ENDURANCE, tonumber(a[1]))
    return a[1]
end

function commands.heal() return Lab.heal() end

function commands.ping() return "pong" end

function commands.spawn(a)
    return Lab.spawn(tonumber(a[1]), tonumber(a[2]), tonumber(a[3] or 1), a[4] or "shambler",
        tonumber(a[5] or 0), a[6] == "crawler")
end

function commands.spawnz(a)
    return Lab.spawn(tonumber(a[2]), tonumber(a[3]), tonumber(a[4] or 1), a[5] or "shambler",
        tonumber(a[6] or 0), a[7] == "crawler", tonumber(a[1]))
end

function commands.clear(a) return Lab.clear(tonumber(a[1] or 200)) end

function commands.lua(_, rest)
    local chunk, err = loadstring(rest)
    if not chunk then return "compile error: " .. tostring(err) end
    local ok, result = pcall(chunk)
    if not ok then return "error: " .. tostring(result) end
    return tostring(result)
end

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

Events.OnTick.Add(function()
    local now = getTimestampMs()
    if now < Lab.nextPoll then return end
    Lab.nextPoll = now + 100
    local reader = getFileReader("zwlab-server-cmd.txt", false)
    if not reader then return end
    local line = reader:readLine()
    reader:close()
    if line then execute(line) end
end)

say("LOADED")
